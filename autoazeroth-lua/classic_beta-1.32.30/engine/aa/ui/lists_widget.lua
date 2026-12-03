-- aa/ui/lists_widget.lua
-- AA.ListWindow -- the per-list editor window opened from the Lists panel.
--
-- This is the engine's aa/interface/gui/list.lua rebuilt on AA.Theme. Same button
-- set, same profile semantics, same confirmations; none of their widget styling,
-- none of their globals. The modals (add/edit, import, export) live in
-- aa/ui/lists_editor.lua -- purely to keep both files well under the PUC-Lua
-- 200-locals / 60-upvalues ceilings, which a single builder for this many
-- controls does not stay under.
--
-- TWO RULES THIS FILE IS WRITTEN AROUND:
--   1. Every control either works or is VISIBLY disabled with the reason
--      printed next to it. There is no button here that looks live and no-ops.
--      That is why Master mode calls Disable() on Add/Delete/Default/Delete
--      Profile and swaps Edit to View, instead of letting the click fall into
--      an alert nobody reads.
--   2. Rows are sorted by id. The engine iterated the profile with pairs(), so the
--      list reshuffled on every repaint and you lost your place after an edit.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local ListWindow = {}
ListWindow.__index = ListWindow

-- One window per list var, reused. Rebuilding on each Open would leak frames
-- (WoW never destroys them) and lose scroll position.
local windows = {}

local ROW_H = 34
local WIN_W, WIN_H = 660, 560

-- Spell name + icon, asked on VALUE not on existence.
--
-- Copied deliberately from the pattern in aa/ui/panels/settings.lua:221 -- on
-- this build _G.GetSpellTexture EXISTS and returns nil while
-- C_Spell.GetSpellTexture works, so an `if fn then ... end` chain picks the
-- branch that cannot work. This asks "did I get anything?" instead.
local nameCache, iconCache = {}, {}
function ListWindow.SpellName(id)
    id = tonumber(id)
    if not id then return nil end
    if nameCache[id] ~= nil then return nameCache[id] or nil end
    local out
    local function try(fn, pick)
        if out then return end
        if type(fn) ~= "function" then return end
        local v
        pcall(function()
            v = fn(id)
            if pick and type(v) == "table" then v = v.name end
            if AA.Unwrap then v = AA.Unwrap(v) end
        end)
        if type(v) == "string" and v ~= "" then out = v end
    end
    try(C_Spell and C_Spell.GetSpellName)
    try(C_Spell and C_Spell.GetSpellInfo, true)
    try(GetSpellInfo)
    nameCache[id] = out or false
    return out
end

function ListWindow.SpellIcon(id)
    id = tonumber(id)
    if not id then return nil end
    if iconCache[id] ~= nil then return iconCache[id] or nil end
    local out
    local function try(fn)
        if out then return end
        if type(fn) ~= "function" then return end
        local v
        pcall(function()
            v = fn(id)
            if AA.Unwrap then v = AA.Unwrap(v) end
        end)
        if type(v) == "number" or (type(v) == "string" and v ~= "") then out = v end
    end
    try(C_Spell and C_Spell.GetSpellTexture)
    try(GetSpellTexture)
    iconCache[id] = out or false
    return out
end

-- The name an entry carries in its OWN record.
--
-- GAMEOBJECT lists (fishing pools, herb nodes, mining veins) key on object ids,
-- and no spell API resolves one: C_Spell.GetSpellName(<object id>) answers nil,
-- which is why those rows render as a bare number today. Worse than nil is the
-- id that happens to also BE a spell -- then a spell call returns a confident,
-- unrelated name. So object rows never touch a spell API; the generated data
-- carries `name` and that is what is shown.
--
-- `cfg` may be a table, or the literal `true` (the store's "entry present, no
-- fields" shape, see aa/systems/lists.lua:SetEntry), or nil.
function ListWindow.EntryName(cfg)
    if type(cfg) ~= "table" then return nil end
    local n = cfg.name
    if type(n) == "string" and n ~= "" then return n end
    return nil
end

-- The config for an id, whichever key spelling the entry map happens to use.
--
-- Shipped defaults use NUMERIC keys ([14466] = {...}); a profile that has been
-- through JSON uses STRING keys ("14466"), because only strings survive a JSON
-- round-trip as a map. Callers that already HAVE the cfg must pass it; this is
-- for the two that hold nothing but an id.
function ListWindow.CfgFor(entries, id)
    if type(entries) ~= "table" then return nil end
    local v = entries[id]
    if v ~= nil then return v end
    v = entries[tostring(id)]
    if v ~= nil then return v end
    local n = tonumber(id)
    if n ~= nil then return entries[n] end
    return nil
end

-- The display label for one entry, by list type.
--
-- `cfg` IS PASSED IN, NEVER RE-LOOKED-UP -- see CfgFor above for why the key
-- type cannot be assumed.
function ListWindow:EntryLabel(id, cfg)
    local t = self.def.listType
    if t == "object" then
        -- NO SPELL API ON AN OBJECT ID. See EntryName.
        local n = ListWindow.EntryName(cfg)
        local qty = self:_createsQty(cfg)
        return tostring(id) .. (n and ("  -  " .. n) or "") .. ((qty ~= "") and ("   " .. qty) or "")
    elseif t == "spell" then
        -- The record's own name is the FALLBACK, not the first choice: the
        -- client is authoritative for a spell and a generated name can be
        -- stale. It matters for the instance-trigger browse list, whose rows
        -- carry a name and whose ids may not be cached client-side yet.
        local n = ListWindow.SpellName(id) or ListWindow.EntryName(cfg)
        return tostring(id) .. (n and ("  -  " .. n) or "")
    elseif t == "number" then
        -- "number" lists carry an optional `spell` field naming the object, the
        -- way pvp_totems does. Show it when present -- an ID on its own is
        -- unreadable.
        local sp = type(cfg) == "table" and tonumber(cfg.spell)
        local n = (sp and ListWindow.SpellName(sp)) or ListWindow.EntryName(cfg)
        return tostring(id) .. (n and ("  -  " .. n) or "")
    end
    return tostring(id)
end

function ListWindow:IconFor(id, cfg)
    local t = self.def.listType
    if t == "spell" then return ListWindow.SpellIcon(id) end
    if t == "number" then
        local sp = type(cfg) == "table" and tonumber(cfg.spell)
        return sp and ListWindow.SpellIcon(sp) or nil
    end
    if t == "object" then
        -- THE ITEM THE NODE IS GATHERED FOR (owner request 2026-09-13, fishing
        -- pools too since 2026-09-14): rows carry `icon`, the texture FILE ID
        -- of their main drop (for a pool: the fish named after it),
        -- baked offline by tools/gen_gather_nodes.py from DB2 item.csv. Never a
        -- C_Item lookup: the item cache is cold for most of these ids and would
        -- paint blanks on first open. Only a positive NUMBER is accepted.
        local own = type(cfg) == "table" and cfg.icon
        if type(own) == "number" and own > 0 then return own end
        -- Otherwise ONE STATIC TEXTURE PER LIST, declared in the catalog
        -- (`icon`), or nothing. That is every node or pool whose loot is
        -- unknown (a loot-less pool is kept in its list by owner ruling
        -- 2026-09-14 and shows the fishing texture). There is no
        -- per-object icon to ask the client for: GameObjectDisplayInfo is not
        -- exposed to Lua, and the spell texture calls would either answer nil
        -- or hand back the art of an unrelated spell that shares the number.
        local tex = self.def.icon
        return (type(tex) == "string" and tex ~= "") and tex or nil
    end
    return nil
end

-- An item's display name for the loot strip.
--
-- The generated harvest files carry `itemName` for every item in a strip, so
-- the answer is local, deterministic and needs no server round-trip. C_Item is
-- only the LAST resort (a hand-imported profile naming an item no harvest
-- knows), and is asked once per id -- a cold-cache nil is cached as "no name",
-- because re-asking on every repaint of 900 rows is a query storm.
local itemNameCache = {}
function ListWindow.ItemName(itemId)
    itemId = tonumber(itemId)
    if not itemId then return nil end
    local hit = itemNameCache[itemId]
    if hit ~= nil then return hit or nil end
    local out
    for _, key in ipairs({ "HerbNodes", "MiningNodes", "FishingPools" }) do
        local src = AA[key]
        local names = type(src) == "table" and src.itemName
        local v = type(names) == "table" and names[itemId]
        if type(v) == "string" and v ~= "" then out = v; break end
    end
    if not out then
        local CI = C_Item
        if CI and type(CI.GetItemNameByID) == "function" then
            pcall(function()
                local v = CI.GetItemNameByID(itemId)
                if AA.Unwrap then v = AA.Unwrap(v) end
                if type(v) == "string" and v ~= "" then out = v end
            end)
        end
    end
    itemNameCache[itemId] = out or false
    return out
end

-- "94%", "6%", "0.8%", "<0.1%". Wowhead's count/outof can exceed 100 when a
-- node yields several at once; that is the data and is printed as-is.
local function pctText(p)
    if type(p) ~= "number" then return nil end
    if p >= 1 then return string.format("%d%%", math.floor(p + 0.5)) end
    if p >= 0.1 then return string.format("%.1f%%", p) end
    return "<0.1%"
end

local LOOT_COLOR = "|cffb8b8b8"

-- THE STRIP RENDERER, shared by the Gathering loot strip and the Professions
-- reagent strip: `entries[k] = { i = itemId, f = fileId|nil, tail = text|nil }`
-- painted as ONE grey line of "|T<f>:14:14|t Name tail" bits. `nameOf(ctx, i)`
-- resolves the item name (each list type knows its own name map); an unknown
-- item reads "item <id>", never blank. "" when there is nothing to paint.
local function stripText(entries, nameOf, ctx, more)
    local parts = {}
    for k = 1, #entries do
        local e = entries[k]
        local bit = ""
        if type(e.f) == "number" and e.f > 0 then
            bit = "|T" .. e.f .. ":14:14|t "
        end
        bit = bit .. (nameOf(ctx, e.i) or ("item " .. tostring(e.i)))
        if e.tail then bit = bit .. " " .. e.tail end
        parts[#parts + 1] = bit
    end
    if #parts == 0 then return "" end
    return LOOT_COLOR .. table.concat(parts, "   ") .. (more or "") .. "|r"
end

local function harvestItemName(_, itemId) return ListWindow.ItemName(itemId) end

-- The loot strip: every drop's icon, name and drop %, highest first, as ONE
-- line of text with inline |T<fileID>|t textures. Text rather than a row of
-- Texture widgets because rows are pooled and resized off GetStringHeight: a
-- long strip word-wraps and the row grows, with no extra frames per row.
--
-- OBJECT LISTS ONLY, and only rows that carry `loot` (all three Gathering
-- lists). Entries with no `p` (no Wowhead statistic -- EVERY fishing pool item)
-- show no percentage rather than "0%". A PROFESSION list paints its reagent
-- strip in this same slot (see _reagentText).
function ListWindow:_lootText(cfg)
    if self.def.listType ~= "object" then return "" end
    if self.def.lazy == "profession" then return self:_reagentText(cfg) end
    local loot = type(cfg) == "table" and cfg.loot
    if type(loot) ~= "table" or #loot == 0 then return "" end
    local shown = {}
    for i = 1, #loot do
        local e = loot[i]
        if type(e) == "table" and tonumber(e.i) then
            shown[#shown + 1] = { i = e.i, f = e.f, tail = pctText(e.p) }
        end
    end
    local more = ""
    local total = tonumber(cfg.lootTotal)
    if total and total > #loot then
        more = "  +" .. (total - #loot) .. " more"
    end
    return stripText(shown, harvestItemName, nil, more)
end

-- ===================== store shims =====================

function ListWindow:Entries()
    if self.def.lazy then
        local rows, why = self:_lazyEntries()
        self._notLoaded = why
        return rows or {}
    end
    self._notLoaded = self:_missingDataReason()
    return AA.Lists:Entries(self.var)
end

-- A readOnly list (the Professions browse lists) is ALWAYS Master: every path
-- that could write -- Add, Delete, the editor's Save -- already refuses on
-- Master, so this one answer locks all of them.
function ListWindow:IsMaster()
    if self.def.readOnly then return true end
    return AA.Lists:IsMaster(self.var)
end

-- ===================== data that may not be here =====================
--
-- A list whose defaults live in a SEPARATELY GENERATED data file
-- (aa/data/fishing_pools.lua and friends, the per-instance area-trigger files)
-- can legitimately be absent from an older bundle. AA.FishingPools being nil
-- must not break the panel -- and, just as importantly, must not render as an
-- empty list, because an empty list is a positive statement: it says "there are
-- no fishing pools". "Not loaded" is a different claim and the only true one.
--
-- Returns a REASON STRING when the data is missing, nil when it is present.
function ListWindow:_missingDataReason()
    local d = self.def
    if not (d.dataOptional and d.defaults) then return nil end
    if not AA.Lists:IsMaster(self.var) then return nil end   -- a user profile is its own data
    local t = AA.ListDefaults and AA.ListDefaults[d.defaults]
    if type(t) == "table" then return nil end
    return "Not loaded -- this bundle carries no '" .. tostring(d.defaults)
        .. "' data file. The list is empty because the data is missing, not "
        .. "because there is nothing in it."
end

-- ===================== lazy per-instance data =====================
--
-- The dungeon + raid area-trigger catalog is thousands of rows over a hundred
-- instances and megabytes on disk. It is split into
-- aa/data/areatriggers/<mapId>.lua with an index (AA.AreaTriggerIndex) and a
-- loader (AA.AreaTriggers:LoadForMap), so ONE instance can be browsed without
-- the rest being resident.
--
-- EVERY READ IS GUARDED. An older bundle has no index, no loader and no files.

-- Is this a MAP of rows, or one flat row?
--
-- AA.AreaTriggerCatalog has TWO shapes in this tree: the shipped
-- aa/data/areatriggers_pve_catalog.lua keys it FLAT by spell id
-- (C[1287798] = { name = ... }), and the split per-map files key it by map id
-- with a rows table underneath. Map ids are small and spell ids are seven
-- digits, so they do not actually collide -- but a flat row must never be
-- rendered as if it were an instance's worth of triggers, so the shape is
-- checked rather than assumed. A rows table's first VALUE is a table; a flat
-- row's first value is a name string.
local function isRowsTable(t)
    if type(t) ~= "table" then return false end
    local _, v = next(t)
    return type(v) == "table"
end

function ListWindow:_lazyIndex()
    local idx = AA.AreaTriggerIndex
    return (type(idx) == "table") and idx or nil
end

function ListWindow:_lazyRows(mapId)
    local cat = AA.AreaTriggerCatalog
    local rows = (type(cat) == "table") and cat[mapId] or nil
    return isRowsTable(rows) and rows or nil
end

-- Returns rows, or nil + the reason to PRINT. Never nil + nil.
function ListWindow:_lazyEntries()
    if self.def.lazy == "profession" then return self:_professionEntries() end
    local mapId = self.lazyMapId
    if mapId == nil then
        if not self:_lazyIndex() then
            return nil, "Not loaded -- this bundle carries no instance index "
                .. "(AA.AreaTriggerIndex). Nothing can be browsed here."
        end
        return nil, "Pick an instance above to load its triggers."
    end

    local rows = self:_lazyRows(mapId)
    if rows then return rows end

    local ATs = AA.AreaTriggers
    if ATs and type(ATs.LoadForMap) == "function" then
        -- pcall: a data file that fails to parse must show as "not loaded", not
        -- as an error thrown out of a dropdown handler.
        pcall(function() ATs:LoadForMap(mapId) end)
        rows = self:_lazyRows(mapId)
        if rows then return rows end
    end

    return nil, "Not loaded -- no data file for map " .. tostring(mapId)
        .. " in this bundle."
end

-- A transient one-line result message. Replaces the engine's AA.Engine.alert (a
-- floating toast we do not have). Every mutator routes through here so that
-- "it did nothing" and "it refused, because X" are visibly different.
function ListWindow:Say(msg, colorKey)
    if not self.status then return end
    self.status:SetText(msg or "")
    self.status:SetTextColor(c(colorKey or "text_secondary"))
    self._sayAt = GetTime()
    local at = self._sayAt
    C_Timer.After(6, function()
        if self.status and self._sayAt == at then self.status:SetText("") end
    end)
end

-- ===================== construction =====================

function ListWindow:Open(def)
    local win = windows[def.var]
    if not win then
        win = setmetatable({ def = def, var = def.var, filters = {}, rows = {} }, ListWindow)
        win:_buildFrame()
        win:_buildProfileRow()
        win:_buildToolRow()
        win:_buildFilters()
        win:_buildList()
        AA.ListEditor:Attach(win)
        windows[def.var] = win
    end
    win.frame:Show()
    win:Refresh()
    return win
end

function ListWindow:_buildFrame()
    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    f:SetSize(WIN_W, WIN_H)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 1,
    })
    f:SetBackdropColor(c("bg_deep"))
    Theme:RegisterDeepFrame(f)   -- follows Settings > Interface opacity
    f:SetBackdropBorderColor(1, 0.82, 0, 0.6)
    f:Hide()
    self.frame = f

    local title = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(title, 14, "gold")
    title:SetPoint("TOP", f, "TOP", 0, -12)
    title:SetText(self.def.text or "List")

    if self.def.lastUpdated then
        local lu = f:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(lu, 10, "text_dim")
        lu:SetPoint("TOP", title, "BOTTOM", 0, -2)
        lu:SetText("Last updated: " .. self.def.lastUpdated)
    end

    local close = Theme:CreateCloseButton(f)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)

    -- Footer status line + entry counter.
    local status = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(status, 10, "text_secondary")
    status:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
    status:SetPoint("RIGHT", f, "RIGHT", -140, 0)
    status:SetJustifyH("LEFT")
    self.status = status

    local counter = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(counter, 10, "text_dim")
    counter:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
    counter:SetJustifyH("RIGHT")
    self.counter = counter
end

-- Row 1: profile selector + New / Delete / Import / Export.
function ListWindow:_buildProfileRow()
    local f = self.frame

    local dd = Theme:CreateDropdown(f, 190, 22, { placeholder = "Master" })
    dd:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -46)
    dd:SetOnChange(function(key)
        local ok, err = AA.Lists:SetActiveProfile(self.var, key)
        if not ok then self:Say(tostring(err), "red") end
        self:Refresh()
    end)
    self.profileDD = dd

    local newBtn = Theme:CreateButton(f, "New", 52, 22)
    newBtn:SetColor("green")
    newBtn:SetPoint("LEFT", dd, "RIGHT", 8, 0)
    newBtn:SetScript("OnClick", function() self:ClickNewProfile() end)
    self.newBtn = newBtn

    local delBtn = Theme:CreateButton(f, "Delete", 62, 22)
    delBtn:SetColor("red")
    delBtn:SetPoint("LEFT", newBtn, "RIGHT", 6, 0)
    delBtn:SetScript("OnClick", function() self:ConfirmDeleteProfile() end)
    self.delProfileBtn = delBtn

    local impBtn = Theme:CreateButton(f, "Import", 62, 22)
    impBtn:SetPoint("LEFT", delBtn, "RIGHT", 6, 0)
    impBtn:SetScript("OnClick", function() self:ClickImport() end)
    self.importBtn = impBtn

    local expBtn = Theme:CreateButton(f, "Export", 62, 22)
    expBtn:SetPoint("LEFT", impBtn, "RIGHT", 6, 0)
    expBtn:SetScript("OnClick", function() AA.ListEditor:ShowExport(self) end)
    self.exportBtn = expBtn

    -- Says WHY the greyed buttons are greyed. Without this the Master profile
    -- just looks broken.
    local note = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(note, 10, "yellow")
    note:SetPoint("LEFT", expBtn, "RIGHT", 10, 0)
    note:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    note:SetJustifyH("LEFT")
    self.masterNote = note
end

-- THE WRITE GATE FOR PROFILE CREATION. Theme:CreateButton's Disable() only
-- REPAINTS (aa/ui/theme.lua btn:Disable) -- OnClick still fires -- so a greyed
-- New or Import on a browse list would still create lists.<var>, switch the
-- active profile off Master and make Delete Profile a live write path. A lazy
-- list (instance triggers) or a readOnly list (Professions) has no profiles to
-- make, so both handlers refuse HERE, and aa/ui/lists_editor.lua refuses again
-- in ShowNewProfile / ShowImport. Returns the reason, or nil when allowed.
function ListWindow:_profileWriteRefusal()
    if self.def.readOnly or self.def.lazy then
        return "This list is shipped browse data -- it has no profiles to create or import."
    end
    return nil
end

function ListWindow:ClickNewProfile()
    local why = self:_profileWriteRefusal()
    if why then self:Say(why, "red"); return end
    AA.ListEditor:ShowNewProfile(self)
end

function ListWindow:ClickImport()
    local why = self:_profileWriteRefusal()
    if why then self:Say(why, "red"); return end
    AA.ListEditor:ShowImport(self)
end

-- Row 2: search + Default + Add Entry.
function ListWindow:_buildToolRow()
    local f = self.frame

    local search = Theme:CreateInput(f, 220, 22)
    search:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -76)
    search:SetScript("OnTextChanged", function() self:Refresh() end)
    search:SetScript("OnEscapePressed", function(box) box:SetText(""); box:ClearFocus() end)
    search:SetScript("OnEnterPressed", function(box) box:ClearFocus() end)
    self.search = search

    local hint = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(hint, 10, "text_dim")
    hint:SetPoint("LEFT", search, "LEFT", 8, 0)
    hint:SetText("Search id, name or value...")
    self.searchHint = hint
    search:SetScript("OnEditFocusGained", function() hint:Hide() end)
    search:SetScript("OnEditFocusLost", function(box)
        if (box:GetText() or "") == "" then hint:Show() end
    end)

    local addBtn = Theme:CreateButton(f, "Add Entry", 84, 22)
    addBtn:SetColor("green")
    addBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -76)
    addBtn:SetScript("OnClick", function()
        if self:IsMaster() then
            self:Say(AA.Lists.ERR_MASTER_ADD, "red")
            return
        end
        AA.ListEditor:Show(self, nil, nil)
    end)
    self.addBtn = addBtn

    local defBtn = Theme:CreateButton(f, "Default", 66, 22)
    defBtn:SetColor("yellow")
    defBtn:SetPoint("RIGHT", addBtn, "LEFT", -6, 0)
    defBtn:SetScript("OnClick", function() self:ConfirmReset() end)
    self.defaultBtn = defBtn
end

-- Row 3: one dropdown per field that declared `filter = true`.
--
-- Option KEYS are integer indexes, not the values themselves. The values
-- include nil, booleans and numbers, and a dropdown keyed on those cannot tell
-- "field is nil" from "no filter" -- which is exactly the sentinel dance the engine
-- needed ("__NO_FILTER__" / "__FILTER_NIL__"). Indexing sidesteps it.
function ListWindow:_buildFilters()
    local f = self.frame
    self.filterDDs = {}
    self.filterSpecs = {}

    local x = 12
    -- The lazy instance picker sits FIRST on this row: it is not a filter over
    -- rows that are already here, it is what decides which rows exist at all.
    -- A PROFESSION list is lazy too, but its one file is fixed by the catalog
    -- entry: there is nothing to pick.
    if self.def.lazy and self.def.lazy ~= "profession" then
        x = self:_buildLazyPicker(self.frame, x)
    end
    for _, field in ipairs(self.def.fields or {}) do
        if field.filter then
            local specs = { { label = "All " .. field.label } }
            for _, opt in ipairs(field.options or {}) do
                specs[#specs + 1] = {
                    label = opt.label,
                    value = opt.value,
                    isNil = (opt.value == nil),
                }
            end
            -- A filterable field with no STATIC option list can still get a
            -- dropdown if it declares `dynamicFilter` -- the options are built
            -- from the distinct values actually present in the list. This is how
            -- the free-text `instance` field becomes a real Instance filter that
            -- always matches whatever content is loaded, without hard-coding a
            -- dungeon list. Values compare by equality in _matchesFilters.
            if #specs == 1 and field.dynamicFilter then
                for _, v in ipairs(self:_dynamicFilterValues(field.key, nil, nil, field.order)) do
                    -- The LABEL may be formatted ("trainer" -> "Trainer"); the
                    -- VALUE stays raw, because _matchesFilters compares it.
                    local label = field.format and ListWindow.FormatValue(field.format, v) or v
                    specs[#specs + 1] = { label = label, value = v, isNil = false }
                end
            end
            -- A filterable field still with no options (free-text, no
            -- dynamicFilter) gets no dropdown -- the search box already covers it.
            if #specs > 1 then
                -- field.noAll: the "All <label>" entry is NOT OFFERED. Its spec
                -- stays at index 1 so every index-keyed read (_matchesFilters,
                -- _anyFilterActive, _rescopeFilter's scope lookup) keeps its
                -- meaning; it simply can never be selected. Owner, 2026-09-14,
                -- for the profession Expansion filter: an unfiltered profession
                -- is 68-99k px of rows and renders blank ([PROF-10.6]).
                local options = {}
                for i = 1, #specs do
                    if not (i == 1 and field.noAll) then
                        options[#options + 1] = { key = i, text = specs[i].label }
                    end
                end
                local dd = Theme:CreateDropdown(f, 130, 20, { fontSize = 10 })
                dd:SetPoint("TOPLEFT", f, "TOPLEFT", x, -104)
                dd:SetOptions(options)
                -- field.defaultFirst: open on the first REAL value instead of
                -- "All". With order = "expansion" that is the newest expansion
                -- present in the data -- Midnight today -- so a profession list
                -- opens on current content (owner, 2026-09-14), and a future
                -- expansion becomes the default the day its recipes ship,
                -- with no edit here. noAll implies it: there is no "All" to sit on.
                dd:SetValue(((field.defaultFirst or field.noAll) and #specs > 1) and 2 or 1)
                dd:SetOnChange(function() self:Refresh() end)
                self.filterDDs[field.key] = dd
                self.filterSpecs[field.key] = specs
                x = x + 136
            end
        end
    end
    -- x only advances when a control was actually created, so this is "is there
    -- a second row of controls", not "did a field ask for one".
    self.hasFilters = x > 12
    self:_rescopeFilters()
end

-- The distinct non-empty STRING values of `key` across the current entries,
-- sorted. A field no row carries (archaeology recipes have no expansion or
-- category) yields {} -- so no dropdown, and never a "nil" option.
-- With `scopeKey`, only rows whose cfg[scopeKey] == scopeValue are counted
-- (scopeValue nil = every row).
function ListWindow:_dynamicFilterValues(key, scopeKey, scopeValue, order)
    local seen, vals = {}, {}
    for _id, cfg in pairs(self:Entries() or {}) do
        local inScope = type(cfg) == "table"
            and (scopeKey == nil or scopeValue == nil or cfg[scopeKey] == scopeValue)
        local v = inScope and cfg[key] or nil
        if type(v) == "string" and v ~= "" and not seen[v] then
            seen[v] = true
            vals[#vals + 1] = v
        end
    end
    if order == "expansion" then
        table.sort(vals, ListWindow.ExpansionLess)
    else
        table.sort(vals)
    end
    return vals
end

-- Release order, NEWEST FIRST (owner, 2026-09-14: "can we have them in
-- expansion order lol!"). Alphabetical put Battle for Azeroth first and
-- Midnight in the middle. A value not in this list (a future expansion before
-- this table learns it, or a typo in data) sorts AFTER the known ones,
-- alphabetically among themselves -- visible, never dropped.
ListWindow.EXPANSION_ORDER = {
    "Midnight", "The War Within", "Dragonflight", "Shadowlands",
    "Battle for Azeroth", "Legion", "Warlords of Draenor", "Mists of Pandaria",
    "Cataclysm", "Wrath of the Lich King", "The Burning Crusade", "Classic",
}
local EXPANSION_RANK = {}
for i, name in ipairs(ListWindow.EXPANSION_ORDER) do EXPANSION_RANK[name] = i end

function ListWindow.ExpansionLess(a, b)
    local ra, rb = EXPANSION_RANK[a] or 1000, EXPANSION_RANK[b] or 1000
    if ra ~= rb then return ra < rb end
    return tostring(a) < tostring(b)
end

-- ===================== scoped filters (field.filterScope) =====================
--
-- Theme:CreateDropdown's popup does not scroll, and a profession's Category
-- list is up to 83 values (jewelcrafting) -- a ~1500px popup running off the
-- screen. Scoped to one expansion it is at most 25 (inscription, measured on
-- build 69587 data). So a field declaring `filterScope = "<key>"` offers only
-- the values present under the scope filter's current selection, and with no
-- selection and more than SCOPE_CAP values it offers a greyed "Pick <scope>
-- first" instead of an unusable popup. Theme is LOADER_SET, so this is solved
-- here rather than by giving the shared dropdown a scroll frame.
local SCOPE_CAP = 30

function ListWindow:_rescopeFilters()
    for _, field in ipairs(self.def.fields or {}) do
        local dd = field.filterScope and self.filterDDs and self.filterDDs[field.key]
        if dd then self:_rescopeFilter(field, dd) end
    end
end

function ListWindow:_rescopeFilter(field, dd)
    local scopeKey = field.filterScope
    local scopeDD = self.filterDDs[scopeKey]
    local scopeSpecs = self.filterSpecs[scopeKey]
    local scopeIdx = scopeDD and scopeDD:GetValue() or 1
    local scopeSpec = (scopeIdx ~= 1 and scopeSpecs) and scopeSpecs[scopeIdx] or nil
    local scopeValue = scopeSpec and scopeSpec.value or nil
    -- Rebuilt only when the scope CHANGED: this runs on every Refresh.
    self._scopeSig = self._scopeSig or {}
    local sig = tostring(scopeValue)
    if self._scopeSig[field.key] == sig then return end
    self._scopeSig[field.key] = sig

    local vals = self:_dynamicFilterValues(field.key, scopeKey, scopeValue)
    local old = self.filterSpecs[field.key]
    local prev = old and old[dd:GetValue() or 1]
    local specs = { { label = "All " .. field.label } }
    local options = { { key = 1, text = specs[1].label } }
    -- The cap applies only when a scope dropdown EXISTS to pick from: a
    -- profession with many categories but no expansion values would otherwise
    -- be left with a Category filter nothing can ever unlock.
    if scopeDD and scopeValue == nil and #vals > SCOPE_CAP then
        local scopeLabel = scopeKey
        for _, f in ipairs(self.def.fields) do
            if f.key == scopeKey then scopeLabel = f.label end
        end
        -- Disabled, so it can never be selected; the spec exists only so the
        -- option keys and specs stay index-aligned.
        specs[2] = { label = "", value = nil, isNil = false }
        options[2] = { key = 2, disabled = true,
                       text = "Pick " .. tostring(scopeLabel) .. " first (" .. #vals .. ")" }
    else
        for _, v in ipairs(vals) do
            specs[#specs + 1] = { label = v, value = v, isNil = false }
            options[#options + 1] = { key = #specs, text = v }
        end
    end
    self.filterSpecs[field.key] = specs
    dd:SetOptions(options)
    -- Keep the chosen value when the new scope still has it; else "All".
    local keep = 1
    if prev and prev.value ~= nil then
        for i = 2, #specs do
            if specs[i].value == prev.value then keep = i end
        end
    end
    dd:SetValue(keep)
end

-- The instance picker for a lazy list. Returns the new x.
--
-- The options ARE AA.AreaTriggerIndex. When the index is missing the dropdown
-- is left empty and DISABLED with the reason beside it, rather than offered as
-- a control that opens an empty popup.
function ListWindow:_buildLazyPicker(f, x)
    local dd = Theme:CreateDropdown(f, 230, 20,
        { fontSize = 10, placeholder = "Pick an instance..." })
    dd:SetPoint("TOPLEFT", f, "TOPLEFT", x, -104)
    self.lazyDD = dd

    local idx = self:_lazyIndex()
    local options = {}
    if idx then
        local ids = {}
        for mapId, meta in pairs(idx) do
            if type(meta) == "table" then ids[#ids + 1] = mapId end
        end
        -- Sorted by INSTANCE NAME. pairs() order over a map-id-keyed table is
        -- unspecified, and "the dungeon list reshuffles every reload" is the
        -- same complaint that made the row list sorted.
        table.sort(ids, function(a, b)
            local na = tostring(idx[a].instance or a)
            local nb = tostring(idx[b].instance or b)
            if na ~= nb then return na < nb end
            return tostring(a) < tostring(b)
        end)
        for _, mapId in ipairs(ids) do
            local meta = idx[mapId]
            local rows = tonumber(meta.rows)
            options[#options + 1] = {
                key = mapId,
                text = tostring(meta.instance or mapId)
                    .. (rows and string.format("  (%d)", rows) or ""),
            }
        end
    end
    dd:SetOptions(options)
    dd:SetOnChange(function(key)
        self.lazyMapId = key
        self:Refresh()
    end)

    if #options == 0 then
        dd:EnableMouse(false)
        dd._label:SetTextColor(c("text_dim"))
        dd._label:SetText("No instance index")
    end
    return x + 236
end

function ListWindow:_buildList()
    local f = self.frame
    local top = self.hasFilters and -130 or -104

    local holder = CreateFrame("Frame", nil, f)
    holder:SetPoint("TOPLEFT", f, "TOPLEFT", 10, top)
    holder:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 30)
    local bg = holder:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.20)
    self.holder = holder

    local scroll, content, setHeight = Theme:CreateScrollFrame(holder)
    self.scroll, self.content, self.setHeight = scroll, content, setHeight
end

-- ===================== filtering =====================

function ListWindow:_searchText()
    if not self.search then return nil end
    local t = self.search:GetText()
    if not t or t == "" then return nil end
    return t:lower()
end

function ListWindow:_matchesSearch(id, cfg, q)
    if not q then return true end
    if self.def.lazy == "profession" then return self:_recipeMatches(id, cfg, q) end
    if tostring(id):find(q, 1, true) then return true end
    local label = self:EntryLabel(id, cfg)
    if label and label:lower():find(q, 1, true) then return true end
    if type(cfg) ~= "table" then return false end
    for _, field in ipairs(self.def.fields or {}) do
        local v = cfg[field.key]
        -- TABLE values (the loot strip) are never tostring()ed: "table: 0x..."
        -- would match a search for "table" or a hex fragment on every row.
        if v ~= nil and type(v) ~= "table" then
            if field.label:lower():find(q, 1, true) then return true end
            if tostring(v):lower():find(q, 1, true) then return true end
        end
    end
    -- A loot item's NAME is searchable: "Phoenix Plume" finds every node that
    -- drops it.
    if type(cfg.loot) == "table" then
        for i = 1, #cfg.loot do
            local e = cfg.loot[i]
            local n = type(e) == "table" and ListWindow.ItemName(e.i)
            if n and n:lower():find(q, 1, true) then return true end
        end
    end
    return false
end

function ListWindow:_matchesFilters(cfg)
    for key, dd in pairs(self.filterDDs or {}) do
        local idx = dd:GetValue() or 1
        if idx ~= 1 then
            local spec = self.filterSpecs[key][idx]
            local v = (type(cfg) == "table") and cfg[key] or nil
            if spec.isNil then
                if v ~= nil then return false end
            elseif v ~= spec.value then
                return false
            end
        end
    end
    return true
end

-- ===================== rendering =====================

-- One row. Rows are POOLED -- a 178-entry list rebuilt from scratch on every
-- keystroke in the search box would create thousands of frames that WoW never
-- frees.
function ListWindow:_row(i)
    local row = self.rows[i]
    if row then return row end

    row = CreateFrame("Frame", nil, self.content, "BackdropTemplate")
    row:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8" })
    row:SetBackdropColor(1, 1, 1, 0.03)

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(22, 22)
    row.icon:SetPoint("TOPLEFT", row, "TOPLEFT", 6, -5)
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    row.name = row:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(row.name, 11, "text_primary")
    row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 34, -6)
    row.name:SetPoint("RIGHT", row, "RIGHT", -120, 0)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.badges = row:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(row.badges, 10, "text_dim")
    row.badges:SetPoint("TOPLEFT", row, "TOPLEFT", 34, -21)
    row.badges:SetPoint("RIGHT", row, "RIGHT", -120, 0)
    row.badges:SetJustifyH("LEFT")
    row.badges:SetWordWrap(true)
    row.badges:SetSpacing(2)

    row.edit = Theme:CreateButton(row, "Edit", 48, 18)
    row.edit:SetPoint("TOPRIGHT", row, "TOPRIGHT", -58, -6)

    row.del = Theme:CreateButton(row, "Delete", 52, 18)
    row.del:SetColor("red")
    row.del:SetPoint("TOPRIGHT", row, "TOPRIGHT", -4, -6)

    self.rows[i] = row
    return row
end

-- One field's value as TEXT: the option label rather than the raw value (so a
-- class id reads "Mage"), a declared sentinel rather than its number (so a
-- duration of -1 reads "permanent", never "-1s"), then the unit suffix.
local function shownValue(field, v)
    local shown = v
    if field.sentinels ~= nil and field.sentinels[v] ~= nil then
        -- A sentinel is NOT a measurement and never takes the unit suffix.
        return tostring(field.sentinels[v])
    end
    if field.format then
        local f = ListWindow.FormatValue(field.format, v)
        if f then return f end
    end
    if field.options then
        for _, opt in ipairs(field.options) do
            if opt.value == v then shown = opt.label; break end
        end
    end
    if type(shown) == "boolean" then shown = shown and "yes" or "no" end
    if field.valueType then shown = tostring(shown) .. field.valueType end
    return tostring(shown)
end

-- "school: magic   rank: 1   type: defensive". WHAT THE USER SET.
--
-- readOnly fields are deliberately absent from this line: they are shipped
-- facts, not decisions, and _infoText paints them separately. Mixing the two
-- makes a generated value look like a curated one, which is the confusion the
-- _derivedText block below was written to avoid.
function ListWindow:_badgeText(cfg)
    if type(cfg) ~= "table" then return "" end
    local parts = {}
    for _, field in ipairs(self.def.fields or {}) do
        local v = cfg[field.key]
        if v ~= nil and not field.hide and not field.readOnly then
            parts[#parts + 1] = field.label .. ": " .. shownValue(field, v)
        end
    end
    return table.concat(parts, "   ")
end

-- WHAT THE DATA SAYS -- instance, boss, npc, duration, expansion, zones.
--
-- Its own line and its own colour, for the same reason _derivedText has one:
-- these are shipped facts with no control behind them, and a reader must be
-- able to tell at a glance which values a human chose and which a generator
-- produced. The editor shows them as static text (aa/ui/lists_editor.lua) so
-- the two halves of the UI agree about what is editable.
local INFO_COLOR = "|cff7f9fc0"   -- muted blue, distinct from the gold derived line

function ListWindow:_infoText(cfg)
    if type(cfg) ~= "table" then return "" end
    if self.def.lazy == "profession" then return self:_recipeInfoText(cfg) end
    local parts = {}
    for _, field in ipairs(self.def.fields or {}) do
        if field.readOnly and not field.hide then
            local v = cfg[field.key]
            if v ~= nil then
                parts[#parts + 1] = field.label .. ": " .. shownValue(field, v)
            end
        end
    end
    if #parts == 0 then return "" end
    return INFO_COLOR .. table.concat(parts, "   ") .. "|r"
end

-- ===================== Professions (lazy == "profession") =====================
--
-- One read-only list per profession (aa/data/lists_catalog.lua). Rows are the
-- recipes of aa/data/professions/<slug>.lua, AS GENERATED:
--   recipe = { name, icon?, creates? = {item, min, max},
--              reagents = { {itemId, count}, ... }, rank? (display string),
--              quality? (tier COUNT), source, trainingCost? (copper),
--              learnedAt?, expansion?, category? }
-- Item names/icons live ONCE on the profession table (P.itemName / P.itemIcon),
-- never on rows. ABSENT MEANS UNKNOWN: every segment below is painted only when
-- its value is present, and nothing is ever rendered as 0 or "nil".

-- Copper as "1g 23s 45c", zero units dropped ("10s", "10c"); nil for non-numbers.
function ListWindow.MoneyText(copper)
    copper = tonumber(copper)
    if not copper or copper < 0 then return nil end
    copper = math.floor(copper)
    local g = math.floor(copper / 10000)
    local s = math.floor(copper / 100) % 100
    local cp = copper % 100
    local parts = {}
    if g > 0 then parts[#parts + 1] = g .. "g" end
    if s > 0 then parts[#parts + 1] = s .. "s" end
    if cp > 0 or #parts == 0 then parts[#parts + 1] = cp .. "c" end
    return table.concat(parts, " ")
end

-- A field's declared `format` rule, or nil when the rule does not apply (the
-- caller then falls back to the plain value). Shared with aa/ui/lists_editor.lua.
--   money   -> MoneyText
--   quality -> "1-N" for a tier count N >= 2; nil for 1 (no tiers to show)
--   title   -> "trainer" -> "Trainer"
function ListWindow.FormatValue(kind, v)
    if kind == "money" then return ListWindow.MoneyText(v) end
    if kind == "quality" then
        local n = tonumber(v)
        if n and n >= 2 then return "1-" .. math.floor(n) end
        return nil
    end
    if kind == "title" then
        if type(v) ~= "string" or v == "" then return nil end
        return v:sub(1, 1):upper() .. v:sub(2)
    end
    return nil
end

-- The loaded profession table, or nil. Loaded ON FIRST ASK (never at catalog
-- load) and kept on the window, so a repaint of 1900 rows does not re-enter the
-- pack. pcall'd: a data file that fails must read as "not loaded", not throw
-- out of a button handler. A miss is not kept here (the pack caches its own).
function ListWindow:_professionData()
    if self._profData then return self._profData end
    local Pack = AA.ProfessionPack
    if type(Pack) ~= "table" or type(Pack.Load) ~= "function" then return nil end
    local ok, data = pcall(Pack.Load, Pack, self.def.profession)
    if ok and type(data) == "table" and type(data.recipes) == "table" then
        self._profData = data
        return data
    end
    return nil
end

-- Rows, or nil + the reason to PRINT (same contract as _lazyEntries).
function ListWindow:_professionEntries()
    local P = self:_professionData()
    if P then return P.recipes end
    return nil, "Not loaded -- this bundle has no "
        .. tostring(self.def.professionName or self.def.profession) .. " data."
end

-- An item's name from the profession's own map; the harvest/C_Item resolver
-- only as the last resort.
function ListWindow:_profItemName(itemId)
    local P = self:_professionData()
    local names = P and P.itemName
    local n = type(names) == "table" and names[tonumber(itemId)]
    if type(n) == "string" and n ~= "" then return n end
    return ListWindow.ItemName(itemId)
end

local function profItemName(win, itemId) return win:_profItemName(itemId) end

-- { {i = itemId, n = count|nil, f = fileId|nil}, ... } in the recipe's order.
function ListWindow:ReagentStrip(cfg)
    local out = {}
    local reagents = type(cfg) == "table" and cfg.reagents
    if type(reagents) ~= "table" then return out end
    local P = self:_professionData()
    local icons = P and type(P.itemIcon) == "table" and P.itemIcon or {}
    for k = 1, #reagents do
        local r = reagents[k]
        local itemId = type(r) == "table" and tonumber(r[1])
        if itemId then
            local f = icons[itemId]
            out[#out + 1] = { i = itemId, n = tonumber(r[2]),
                              f = (type(f) == "number" and f > 0) and f or nil }
        end
    end
    return out
end

-- The row's reagent strip: the shared strip renderer with "xN" where the loot
-- strip prints a drop %.
function ListWindow:_reagentText(cfg)
    local strip = self:ReagentStrip(cfg)
    local shown = {}
    for k = 1, #strip do
        local e = strip[k]
        shown[k] = { i = e.i, f = e.f, tail = e.n and ("x" .. e.n) or nil }
    end
    return stripText(shown, profItemName, self)
end

-- "x1" / "x2-4" for the crafted item; "" otherwise (and on every
-- non-profession list, which shares EntryLabel's object branch).
function ListWindow:_createsQty(cfg)
    if self.def.lazy ~= "profession" or type(cfg) ~= "table" then return "" end
    local cr = cfg.creates
    local lo = type(cr) == "table" and tonumber(cr[2])
    if not lo then return "" end
    local hi = tonumber(cr[3]) or lo
    return "x" .. lo .. ((hi ~= lo) and ("-" .. hi) or "")
end

-- "Classic | Potions | Rank 3 | Quality 1-3 | Trainer (10s)", each segment only
-- when present. `rank` is shown VERBATIM (it is a display string: "Rank 3",
-- "Tier 1", "Apprentice"), never "Rank " .. n.
function ListWindow:_recipeInfoText(cfg)
    local parts = {}
    for _, key in ipairs({ "expansion", "category", "rank" }) do
        local v = cfg[key]
        if type(v) == "string" and v ~= "" then parts[#parts + 1] = v end
    end
    local q = ListWindow.FormatValue("quality", cfg.quality)
    if q then parts[#parts + 1] = "Quality " .. q end
    local src = ListWindow.FormatValue("title", cfg.source)
    if src then
        local cost = ListWindow.MoneyText(cfg.trainingCost)
        parts[#parts + 1] = cost and (src .. " (" .. cost .. ")") or src
    end
    if #parts == 0 then return "" end
    return INFO_COLOR .. table.concat(parts, " | ") .. "|r"
end

-- Search on a profession list: id, recipe name, crafted item name, or ANY
-- reagent name ("silverleaf" finds every recipe using it). `q` is lowercased.
-- Field labels and raw numbers are deliberately NOT searched here: "learned"
-- would otherwise match every recipe that has a Learned At.
function ListWindow:_recipeMatches(id, cfg, q)
    if tostring(id):find(q, 1, true) then return true end
    if type(cfg) ~= "table" then return false end
    if type(cfg.name) == "string" and cfg.name:lower():find(q, 1, true) then return true end
    local cr = type(cfg.creates) == "table" and tonumber(cfg.creates[1])
    local cn = cr and self:_profItemName(cr)
    if cn and cn:lower():find(q, 1, true) then return true end
    local reagents = type(cfg.reagents) == "table" and cfg.reagents or {}
    for k = 1, #reagents do
        local r = reagents[k]
        local rn = type(r) == "table" and self:_profItemName(r[1])
        if rn and rn:lower():find(q, 1, true) then return true end
    end
    return false
end

-- Public: case-insensitive plain-text search, empty text matches everything.
function ListWindow:MatchesSearch(id, cfg, text)
    if type(text) ~= "string" or text == "" then return true end
    return self:_matchesSearch(id, cfg, text:lower())
end

-- The entry view's reagent table, in lists_editor.lua's loot-row shape so the
-- landed full-loot-table builder (Editor:_fillLoot) paints it unchanged:
--   rows[k] = { id, name, icon, ord, count, countText = "xN" }
-- plus the note line naming the crafted item ("Creates |T..|t Name x1-3"), or
-- nil for a recipe that creates no item (enchants).
function ListWindow:EntryReagentRows(id, cfg)
    local rows = {}
    local strip = self:ReagentStrip(cfg)
    for k = 1, #strip do
        local e = strip[k]
        rows[k] = { id = e.i, name = self:_profItemName(e.i), icon = e.f, ord = k,
                    count = e.n, countText = e.n and ("x" .. e.n) or nil }
    end
    local note
    local cr = type(cfg) == "table" and type(cfg.creates) == "table" and tonumber(cfg.creates[1])
    if cr then
        local P = self:_professionData()
        local f = P and type(P.itemIcon) == "table" and P.itemIcon[cr]
        local ico = (type(f) == "number" and f > 0) and ("|T" .. f .. ":12:12|t ") or ""
        note = "Creates " .. ico .. (self:_profItemName(cr) or ("item " .. cr))
            .. " " .. self:_createsQty(cfg)
    end
    return rows, note
end

-- Derived facts for a row, or "" when there are none.
--
-- WHY THIS IS A SEPARATE LINE FROM _badgeText. The badge line is what the USER
-- TYPED; this line is what the CLIENT KNOWS. Owner, 2026-09-05: "we need the
-- name, the location, the size radius, the damage value per tick, the length of
-- time it lasts, GUID for friend or foe creator, and if it's a frontal cone or
-- a circle ... We need to get all this info then add it into our Lists". The
-- two must stay visually distinct or a derived guess reads as a curated
-- decision -- the exact confusion that cost this session several hours.
--
-- Painted in gold at 45% against the badge line's text_dim (aa/ui/theme.lua:72,
-- :79), so "typed" and "derived" are separable at a glance.
--
-- NOT SHOWN HERE: position and creator GUID. They are per-INSTANCE and only
-- exist on a live object, so they can never belong to a list row. Profile()
-- fills them only when handed a live trigger.
local DERIVED_COLOR = "|cff735e00"   -- gold (1, 0.82, 0) at ~0.45

function ListWindow:_derivedText(id)
    -- SPELL LISTS ONLY. Danger:Profile takes a SPELL id; handing it an object id
    -- (fishing pool) or a creature id (pvp_totems, unit_blacklist) does not
    -- return nothing, it returns whatever spell happens to own that number --
    -- a confident, unrelated line of facts painted in the same gold as a real
    -- one. That is the exact failure this whole two-line split exists to stop.
    if self.def.listType ~= "spell" then return "" end
    local D = AA.Danger
    if not (D and D.Profile) then return "" end
    local spellId = tonumber(id)
    if not spellId then return "" end

    local ok, p = pcall(function() return D:Profile(spellId, { var = self.var }) end)
    if not ok or type(p) ~= "table" then return "" end

    local parts = {}

    -- Shape first: it decides HOW you leave, not just how far.
    if p.shape == "cone" then
        local deg = p.half and math.floor(math.deg(p.half) * 2 + 0.5)
        parts[#parts + 1] = deg and ("cone " .. deg .. "deg") or "cone"
    elseif p.shape == "rect" then
        parts[#parts + 1] = "rect"
    end

    -- Radius: only when it is NOT the user's own number, otherwise this line
    -- would just echo the badge above it.
    if p.radius and p.source and p.source.radius ~= "user" then
        parts[#parts + 1] = string.format("r%.0fyd", p.radius)
    end

    -- Damage. `desc?` is the un-anchored largest number in the tooltip and may
    -- be a duration or a percentage (aa/systems/danger.lua descriptionAmount),
    -- so it is marked rather than shown as a fact.
    if p.dmg then
        local src = p.source and p.source.dmg
        local mark = (src == "desc?") and "?" or ""
        -- Printed with %g and no thousands separator on purpose. These are
        -- pre-scaling base points or a tooltip number, NOT HP (see the honesty
        -- block in aa/systems/danger.lua), and comma-grouping a value that may
        -- turn out to be a duration would dress a guess up as a measurement.
        parts[#parts + 1] = string.format("%g%s/tick", p.dmg, mark)
    end
    if p.period then parts[#parts + 1] = string.format("every %.3gs", p.period) end

    -- Duration. -1 is the client's NEVER EXPIRES sentinel and must never be
    -- printed as a number (aa/systems/danger.lua:57-62).
    if p.dur then
        parts[#parts + 1] = D.DurationText and D.DurationText(p.dur)
            or (D.IsPermanent(p.dur) and "permanent" or (p.dur .. "s"))
    end

    if p.school and D.SchoolText then
        local s = D.SchoolText(p.school)
        if s and s ~= "" then parts[#parts + 1] = s end
    end

    -- ABSENT MEANS UNKNOWN, NOT SAFE. The data never emits harmful=false, so
    -- only a positive flag is shown; nothing is rendered as "harmless".
    if p.harmful == true then parts[#parts + 1] = "harmful" end

    -- WHY. The classification tags straight off the DB2 extract -- "cc",
    -- "snare", "damage dot root". Shown as the generator's own short tags
    -- rather than Danger.ClassText's prose: this line is a dense strip of
    -- facts, and "crowd control, root" would cost three tokens' worth of width
    -- to say what "cc root" already says. The tooltip carries the prose.
    -- ABSENT when the client data says nothing, like every other value here.
    local friendly, pickup = false, false
    if type(p.class) == "string" then
        for tagName in string.gmatch(p.class, "%S+") do
            -- `pickup` and `friendly` INVERT the action -- the bot should walk
            -- ONTO these -- so they are pulled out of the gold strip of hazard
            -- words instead of sitting in it looking like one more reason to
            -- keep away. `pickup` is the stronger of the two: it is the client
            -- saying "walking into it collects it", where `friendly` only says
            -- the zone benefits whoever cast it.
            if tagName == "pickup" then
                pickup = true
            elseif tagName == "friendly" then
                friendly = true
            else
                parts[#parts + 1] = tagName
            end
        end
    end

    if #parts == 0 and not (friendly or pickup) then return "" end
    local out = ""
    if #parts > 0 then
        out = DERIVED_COLOR .. table.concat(parts, "  ") .. "|r"
    end
    if pickup or friendly then
        out = out .. ((out ~= "") and "  " or "")
            .. "|cff40c040" .. (pickup and "walk onto it" or "friendly") .. "|r"
    end
    return out
end

function ListWindow:Refresh()
    if not self.frame or not self.frame:IsShown() then return end
    self:_refreshProfileDD()
    -- Entries() FIRST: it is what discovers whether the data is loaded, and
    -- _refreshMasterState prints that reason.
    local entries = self:Entries()
    self:_refreshMasterState()
    -- A scope filter (Expansion) may just have changed: re-offer its dependants.
    self:_rescopeFilters()

    local q = self:_searchText()

    -- SORTED. pairs() order is unspecified and changes as the table rehashes,
    -- so an unsorted render reshuffles the whole list every time you type.
    local ids, total = {}, 0
    for id in pairs(entries) do
        total = total + 1
        ids[#ids + 1] = id
    end
    table.sort(ids, function(a, b)
        local na, nb = tonumber(a), tonumber(b)
        if na and nb then return na < nb end
        return tostring(a) < tostring(b)
    end)

    local shown, y = 0, 0
    local master = self:IsMaster()
    for _, id in ipairs(ids) do
        local cfg = entries[id]
        if self:_matchesSearch(id, cfg, q) and self:_matchesFilters(cfg) then
            shown = shown + 1
            local row = self:_row(shown)
            self:_fillRow(row, id, cfg, master)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", self.content, "TOPLEFT", 4, -y)
            row:SetPoint("RIGHT", self.content, "RIGHT", -4, 0)
            row:Show()
            y = y + row:GetHeight() + 3
        end
    end
    for i = shown + 1, #self.rows do self.rows[i]:Hide() end

    self.setHeight(y + 6)

    -- "0 entries" is a CLAIM ABOUT THE DATA and it would be a false one here:
    -- the list is empty because the file is not in this bundle, or because no
    -- instance has been chosen yet. Say which.
    if self._notLoaded then
        self.counter:SetText("not loaded")
        self.counter:SetTextColor(c("yellow"))
    elseif q or self:_anyFilterActive() then
        self.counter:SetText(string.format("%d of %d entries", shown, total))
        self.counter:SetTextColor(c("text_dim"))
    else
        self.counter:SetText(string.format("%d %s", total, total == 1 and "entry" or "entries"))
        self.counter:SetTextColor(c("text_dim"))
    end
end

function ListWindow:_anyFilterActive()
    for _, dd in pairs(self.filterDDs or {}) do
        if (dd:GetValue() or 1) ~= 1 then return true end
    end
    return false
end

function ListWindow:_fillRow(row, id, cfg, master)
    -- cfg IS PASSED DOWN. It used not to be, and the "number" branch of
    -- EntryLabel/IconFor -- the one that reads cfg.spell to name a totem -- could
    -- therefore never fire: it was handed nil on every row. Object lists read
    -- their name out of cfg, so this is load-bearing now rather than merely
    -- correct.
    local icon = self:IconFor(id, cfg)
    if icon then
        row.icon:SetTexture(icon)
        row.icon:Show()
        row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 34, -6)
        row.badges:SetPoint("TOPLEFT", row, "TOPLEFT", 34, -21)
    else
        row.icon:Hide()
        row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -6)
        row.badges:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -21)
    end
    row.name:SetText(self:EntryLabel(id, cfg))

    -- Up to four stacked lines in one FontString, so the existing
    -- GetStringHeight sizing keeps working: what the USER SET (plain), what the
    -- DATA SAYS (blue), what the CLIENT KNOWS right now (gold), and for
    -- gathering rows what the node DROPS (grey, with inline item icons).
    -- Built through a table rather than a closure: this runs once per visible
    -- row on every keystroke in the search box, and a per-row closure is
    -- garbage the repaint does not need to make.
    -- A fourth line on gathering rows: the loot strip (icons + drop %).
    local lines = { self:_badgeText(cfg), self:_infoText(cfg), self:_derivedText(id),
                    self:_lootText(cfg) }
    local kept = {}
    for i = 1, 4 do
        if lines[i] ~= "" then kept[#kept + 1] = lines[i] end
    end
    local badges = table.concat(kept, "\n")
    row.badges:SetText(badges)
    local bh = (badges ~= "") and (row.badges:GetStringHeight() or 10) or 0
    row:SetHeight(math.max(ROW_H, 24 + bh))

    -- Master: Edit becomes a read-only View and Delete goes inert. The alert
    -- the engine showed here is replaced by making the control say so up front.
    row.edit:SetLabel(master and "View" or "Edit")
    row.edit:SetScript("OnClick", function() AA.ListEditor:Show(self, id, cfg) end)

    -- A readOnly list has no Delete at all: there is no profile it could ever
    -- be enabled on, so a permanently greyed button is just noise.
    if self.def.readOnly then row.del:Hide() else row.del:Show() end
    if master then
        row.del:Disable()
        row.del:SetScript("OnClick", function()
            self:Say(AA.Lists.ERR_MASTER_DELETE_ENTRY, "red")
        end)
    else
        row.del:Enable()
        row.del:SetScript("OnClick", function() self:ConfirmDeleteEntry(id) end)
    end
end

function ListWindow:_refreshProfileDD()
    local options = { { key = AA.Lists.MASTER, text = "Master (read-only)" } }
    for _, name in ipairs(AA.Lists:ProfileNames(self.var)) do
        options[#options + 1] = { key = name, text = name }
    end
    self.profileDD:SetOptions(options)
    self.profileDD:SetValue(AA.Lists:ActiveProfile(self.var))
end

-- Gate every control that cannot work on Master, and SAY why.
function ListWindow:_refreshMasterState()
    -- A LAZY list is a VIEW over shipped per-instance files, not a profile.
    -- There is nothing to copy, reset or add to, so every profile control is
    -- disabled outright rather than left looking live.
    if self.def.lazy or self.def.readOnly then
        self.addBtn:Disable()
        self.defaultBtn:Disable()
        self.delProfileBtn:Disable()
        self.newBtn:Disable()
        -- The profile picker too: a profile of this list would be a copy of
        -- nothing, and a picker that changes no rows is a dead control.
        self.profileDD:EnableMouse(false)
        self.profileDD._label:SetTextColor(c("text_dim"))
        -- readOnly (Professions) goes further: Import would create a profile
        -- and Export would serialise one, and there is neither.
        if self.def.readOnly then
            if self.importBtn then self.importBtn:Disable() end
            if self.exportBtn then self.exportBtn:Disable() end
        end
        self.masterNote:SetText(self._notLoaded
            or (self.def.lazy == "profession" and "Browsing shipped recipe data -- read-only.")
            or "Browsing shipped instance data -- read-only.")
        return
    end

    local master = self:IsMaster()
    if master then
        self.addBtn:Disable()
        self.defaultBtn:Disable()
        self.delProfileBtn:Disable()
        self.masterNote:SetText(self._notLoaded
            or "Master is read-only. Press New to make an editable profile.")
    else
        self.addBtn:Enable()
        self.defaultBtn:Enable()
        self.delProfileBtn:Enable()
        self.masterNote:SetText("")
    end
end

-- ===================== confirmations =====================

function ListWindow:ConfirmDeleteEntry(id)
    -- CfgFor, not entries[id]: the confirmation is the one place that holds an
    -- id and not its config, and the key spelling differs between Master
    -- (numeric) and a saved profile (string).
    local name = self:EntryLabel(id, ListWindow.CfgFor(self:Entries(), id))
    Theme:ShowPopup("Delete Entry",
        "Are you sure you want to delete:\n\n" .. name .. "\n\nThis action cannot be undone.",
        {
            button = "Delete",
            onAccept = function()
                local ok, err = AA.Lists:DeleteEntry(self.var, id)
                if ok then
                    self:Say("Entry deleted.", "green")
                else
                    self:Say(tostring(err), "red")
                end
                self:Refresh()
            end,
        })
end

function ListWindow:ConfirmReset()
    local name = AA.Lists:ActiveProfile(self.var)
    if self:IsMaster() then
        self:Say(AA.Lists.ERR_MASTER_RESET, "red")
        return
    end
    Theme:ShowPopup("Reset Profile",
        "Are you sure you want to reset '" .. tostring(name) .. "' to default values?\n\n"
        .. "All current entries will be lost. This action cannot be undone.",
        {
            button = "Reset",
            onAccept = function()
                local ok, err = AA.Lists:ResetProfile(self.var)
                if ok then
                    self:Say("Profile '" .. tostring(name) .. "' reset to defaults.", "green")
                else
                    self:Say(tostring(err), "red")
                end
                self:Refresh()
            end,
        })
end

function ListWindow:ConfirmDeleteProfile()
    local name = AA.Lists:ActiveProfile(self.var)
    if name == AA.Lists.MASTER then
        self:Say(AA.Lists.ERR_MASTER_DELETE, "red")
        return
    end
    Theme:ShowPopup("Delete Profile",
        "Are you sure you want to delete the profile '" .. tostring(name) .. "'?\n\n"
        .. "All its entries will be lost. This action cannot be undone.",
        {
            button = "Delete",
            onAccept = function()
                local ok, err = AA.Lists:DeleteProfile(self.var, name)
                if ok then
                    self:Say("Profile '" .. tostring(name) .. "' deleted.", "green")
                else
                    self:Say(tostring(err), "red")
                end
                self:Refresh()
            end,
        })
end

AA.ListWindow = ListWindow
return ListWindow
