-- aa/ui/lists_editor.lua
-- AA.ListEditor -- the modals that hang off a ListWindow: add/edit entry,
-- new profile, import, export.
--
-- Split out of aa/ui/lists_widget.lua for one reason: PUC-Lua 5.1 allows 200
-- locals and 60 upvalues per FUNCTION, and a single builder that lays out a
-- 12-field entry editor plus three dialogs blows straight through both. Every
-- builder here is deliberately small; if you add a control, add a function.
--
-- Keep the saved field format compatible with existing default lists:
--   * Store checked boxes as true and omit unchecked boxes.
--   * Omit dropdowns set to None and inputs with empty text. Store numeric inputs as numbers.
--   * Store an optional slider only when enabled.
--   * Evaluate save conditions against the config built so far, in parent-first
--     declaration order. Evaluate visibility against all current control values.
--   * Collapse capped, CapType, CapPercent and CapRaw into damageReductionCap.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local Editor = {}

local WHITE = "Interface\\Buttons\\WHITE8x8"

-- ===================== shared chrome =====================

local function makeModal(win, w, h, title)
    local m = CreateFrame("Frame", nil, win.frame, "BackdropTemplate")
    m:SetSize(w, h)
    m:SetPoint("CENTER", win.frame, "CENTER", 0, 0)
    m:SetFrameStrata("FULLSCREEN")
    m:SetFrameLevel(win.frame:GetFrameLevel() + 20)
    m:SetToplevel(true)
    m:EnableMouse(true)   -- swallow clicks meant for the window underneath
    m:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    m:SetBackdropColor(0.04, 0.055, 0.09, 1)
    m:SetBackdropBorderColor(1, 0.82, 0, 0.6)
    m:Hide()

    local t = m:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(t, 12, "gold")
    t:SetPoint("TOP", m, "TOP", 0, -12)
    t:SetText(title or "")
    m._title = t

    local close = Theme:CreateCloseButton(m)
    close:SetPoint("TOPRIGHT", m, "TOPRIGHT", -4, -4)
    return m
end

-- A multi-line, selectable text box for import/export payloads.
-- Theme:CreateInput is single-line and capped at 100 letters, which an export
-- string blows through immediately -- hence a raw EditBox here.
local function makeTextArea(parent, w, h)
    local holder = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    holder:SetSize(w, h)
    holder:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    holder:SetBackdropColor(0, 0, 0, 0.35)
    holder:SetBackdropBorderColor(c("border"))

    local scroll = CreateFrame("ScrollFrame", nil, holder)
    scroll:SetPoint("TOPLEFT", holder, "TOPLEFT", 6, -6)
    scroll:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -6, 6)

    local box = CreateFrame("EditBox", nil, scroll)
    box:SetMultiLine(true)
    box:SetAutoFocus(false)
    box:SetFont(Theme.FONT, 10, "")
    box:SetTextColor(c("text_primary"))
    box:SetWidth(w - 12)
    box:SetScript("OnEscapePressed", function(b) b:ClearFocus() end)
    scroll:SetScrollChild(box)

    holder.box = box
    return holder
end

function Editor:Attach(win)
    -- Modals are built on first use. A window for a list nobody opens the
    -- editor on should not create four extra frame trees.
    win.ed = win.ed or {}
end

-- ===================== entry editor =====================

local function labelFor(listType)
    if listType == "spell" then return "Spell ID" end
    if listType == "item" then return "Item ID" end
    if listType == "object" then return "Object ID" end
    if listType == "number" then return "Number" end
    return "Text"
end

-- A read-only field's value as text. Same rules as the row renderer in
-- aa/ui/lists_widget.lua (option label, then sentinel, then unit), kept here
-- rather than shared because the two files are split precisely so neither pulls
-- in the other's upvalues.
local function infoText(field, v)
    if v == nil then return "--" end
    if field.sentinels ~= nil and field.sentinels[v] ~= nil then
        return tostring(field.sentinels[v])
    end
    -- A declared `format` rule (money / quality / title, Professions) is the
    -- widget's single implementation; nil from it means "rule does not apply".
    if field.format then
        local LW = AA.ListWindow
        local f = LW and LW.FormatValue and LW.FormatValue(field.format, v)
        if f then return f end
        if field.format == "quality" then return "--" end
    end
    local shown = v
    if field.options then
        for _, o in ipairs(field.options) do
            if o.value == v then shown = o.label; break end
        end
    end
    if type(shown) == "boolean" then shown = shown and "yes" or "no" end
    if field.valueType then shown = tostring(shown) .. field.valueType end
    return tostring(shown)
end

-- Enable/disable one field control, visibly. Nothing here is pcall'd: if a
-- method is missing we want the error, not a control that looks live.
local function setEnabled(rec, on)
    -- Read-only text has no enabled state to toggle; it is already the greyed,
    -- uneditable thing that disabling would make it.
    if rec.kind == "info" then return end
    if rec.enable then
        if on then rec.enable:Enable() else rec.enable:Disable() end
    end
    if rec.kind == "checkbox" then
        if on then rec.ctrl:Enable() else rec.ctrl:Disable() end
    elseif rec.kind == "slider" then
        rec.ctrl:SetEnabled(on and (not rec.enable or rec.enable:GetChecked()))
    elseif rec.kind == "dropdown" then
        rec.ctrl:EnableMouse(on)
        rec.ctrl._label:SetTextColor(c(on and "text_primary" or "text_dim"))
    elseif rec.kind == "input" then
        rec.ctrl:EnableMouse(on)
        rec.ctrl:SetTextColor(c(on and "text_primary" or "text_dim"))
        if not on then rec.ctrl:ClearFocus() end
    end
end

function Editor:_buildFieldRow(win, parent, field)
    local rec = { field = field, key = field.key }
    local row = CreateFrame("Frame", nil, parent)
    row:SetPoint("LEFT", parent, "LEFT", 0, 0)
    row:SetPoint("RIGHT", parent, "RIGHT", 0, 0)
    rec.row = row

    local labelW = 165
    local ctrlX = labelW + 22

    if field.type == "slider" and not field.readOnly then
        -- The slider draws its own label + value readout, so it takes the whole
        -- row width and no separate label is created.
        local left = 16
        if field.optional then
            local en = Theme:CreateCheckbox(row, "")
            en:SetPoint("TOPLEFT", row, "TOPLEFT", 16, -2)
            rec.enable = en
            left = 40
        end
        local s = Theme:CreateSlider(row, field.label, field.min or 0, field.max or 100, field.step or 1)
        s:SetPoint("TOPLEFT", row, "TOPLEFT", left, 0)
        s:SetPoint("RIGHT", row, "RIGHT", -16, 0)
        rec.ctrl, rec.kind = s, "slider"
        rec.baseH = 34
        s:OnChanged(function(v)
            -- Theme's default readout is math.floor(v), which is wrong for a
            -- 0.1-step slider and for anything with a unit.
            local shown = (field.step and field.step < 1)
                and string.format("%.1f", v) or tostring(math.floor(v + 0.5))
            s:SetValueText(shown .. (field.valueType or ""))
            self:_layout(win)
        end)
        if rec.enable then
            rec.enable:OnChanged(function() self:_layout(win) end)
        end
    else
        local lbl = row:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(lbl, 11, "text_secondary")
        lbl:SetPoint("TOPLEFT", row, "TOPLEFT", 16, -5)
        lbl:SetWidth(labelW)
        lbl:SetJustifyH("LEFT")
        lbl:SetText(field.label or field.key)
        rec.label = lbl
        rec.baseH = 26

        if field.readOnly then
            -- A SHIPPED FACT, NOT A SETTING. instance / boss / npc / duration /
            -- expansion come out of a generator; there is nothing a user could
            -- usefully set them to and the next regeneration would discard the
            -- edit anyway. Static text, not a control that writes nowhere.
            --
            -- The VALUE IS STILL CARRIED (rec.value, read back in _save),
            -- because Save rebuilds the config from the controls alone: a fact
            -- with no control would be silently DELETED the first time a human
            -- edited the row.
            local val = row:CreateFontString(nil, "OVERLAY")
            Theme:SetFont(val, 11, "text_dim")
            val:SetPoint("TOPLEFT", row, "TOPLEFT", ctrlX, -5)
            val:SetPoint("RIGHT", row, "RIGHT", -16, 0)
            val:SetJustifyH("LEFT")
            val:SetWordWrap(false)
            rec.ctrl, rec.kind = val, "info"
        elseif field.type == "checkbox" then
            local cb = Theme:CreateCheckbox(row, "")
            cb:SetPoint("TOPLEFT", row, "TOPLEFT", ctrlX, -4)
            cb:OnChanged(function() self:_layout(win) end)
            rec.ctrl, rec.kind = cb, "checkbox"
        elseif field.type == "dropdown" then
            local opts = {}
            for _, o in ipairs(field.options or {}) do
                -- key is ABSENT (not nil-valued) for the "None" option, which
                -- is exactly how Theme's dropdown represents "no selection".
                opts[#opts + 1] = { key = o.value, text = o.label }
            end
            local dd = Theme:CreateDropdown(row, 210, 20, { fontSize = 10, placeholder = "None" })
            dd:SetPoint("TOPLEFT", row, "TOPLEFT", ctrlX, -3)
            dd:SetOptions(opts)
            dd:SetOnChange(function() self:_layout(win) end)
            rec.ctrl, rec.kind = dd, "dropdown"
        else
            local box = Theme:CreateInput(row, 210, 22)
            box:SetPoint("TOPLEFT", row, "TOPLEFT", ctrlX, -2)
            box:SetMaxLetters(60)
            box:SetScript("OnTextChanged", function() self:_layout(win) end)
            box:SetScript("OnEscapePressed", function(b) b:ClearFocus() end)
            box:SetScript("OnEnterPressed", function(b) b:ClearFocus() end)
            rec.ctrl, rec.kind = box, "input"
            rec.inputMode = field.inputMode
        end
    end

    if field.description and field.description ~= "" then
        local d = row:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(d, 9, "text_dim")
        d:SetPoint("TOPLEFT", row, "TOPLEFT", 16, -(rec.baseH))
        d:SetPoint("RIGHT", row, "RIGHT", -16, 0)
        d:SetJustifyH("LEFT")
        d:SetWordWrap(true)
        d:SetText(field.description)
        rec.desc = d
    end
    return rec
end

-- ===================== full loot table (Gathering lists) =====================
--
-- Owner request 2026-09-14: opening a Fishing Pool / Herb Node / Mining Vein
-- entry shows, below its fields, the node's ENTIRE loot table -- every item's
-- icon, name and drop %, highest first -- not just the row's 6-item strip.
--
-- READ LIVE, NEVER COPIED. The full `contents` lives once, in the harvest
-- table the catalog names as `def.harvest` (AA.FishingPools / AA.HerbNodes /
-- AA.MiningNodes `.info[id].contents`). aa/data/lists_gather.lua deliberately
-- keeps it out of the list rows (a projection, not a copy), so this view goes
-- to the source. Icons come from the same file's baked `itemIcon` map, never
-- from C_Item (cold cache -> blank icons on first open).

local LOOT_ROW_H = 20
local LOOT_HEAD_H = 22
local LOOT_NOTE_H = 14
local LOOT_NO_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

-- "94%", "6%", "0.8%", "<0.1%" -- the row strip's rule (lists_widget.lua
-- pctText), duplicated because the two files are split to keep their upvalues
-- apart. nil for "no statistic", which paints as BLANK, never "0%".
local function lootPct(p)
    if type(p) ~= "number" then return nil end
    if p >= 1 then return string.format("%d%%", math.floor(p + 0.5)) end
    if p >= 0.1 then return string.format("%.1f%%", p) end
    return "<0.1%"
end

-- Highest pct first; rows with no pct after every row that has one, in the
-- order Wowhead listed them (`ord`). A stable total order, so a repaint never
-- shuffles equal rows.
local function lootLess(a, b)
    if (a.pct ~= nil) ~= (b.pct ~= nil) then return a.pct ~= nil end
    if a.pct ~= nil and a.pct ~= b.pct then return a.pct > b.pct end
    return a.ord < b.ord
end

-- A node's loot as display rows, or nil for a list that has none.
--   rows[i] = { id = itemId, name = string|nil, pct = number|nil,
--               icon = fileId|nil, ord = listed position }
--   note    = where the table came from when it is NOT the node's own page
--             ("Loot from twin 1732"), else nil.
-- PURE: reads AA[def.harvest] and cfg only (tools/check_lists_ui.lua runs it).
function Editor.LootRows(def, id, cfg)
    if type(def) ~= "table" or def.listType ~= "object" then return nil end
    local src = def.harvest and AA[def.harvest]
    if type(src) ~= "table" then src = {} end
    local info = type(src.info) == "table" and src.info[tonumber(id) or id] or nil
    if type(info) ~= "table" then info = {} end
    local icons = type(src.itemIcon) == "table" and src.itemIcon or {}
    local via = info.lootVia or (type(cfg) == "table" and cfg.lootVia) or nil
    local contents, note = info.contents, nil
    -- A twin-recovered node has no `contents` of its own: its loot IS the
    -- same-name twin's table, which lives in this same harvest file.
    if type(contents) ~= "table" and type(via) == "string" then
        local twin = tonumber(via:match("^twin (%d+)"))
        local t = twin and type(src.info) == "table" and src.info[twin]
        if type(t) == "table" and type(t.contents) == "table" then
            contents, note = t.contents, "Loot from twin " .. twin
        end
    end
    local rows = {}
    if type(contents) == "table" then
        for i, it in ipairs(contents) do
            local iid = type(it) == "table" and tonumber(it.id)
            if iid then
                rows[#rows + 1] = { id = iid, name = it.name, pct = tonumber(it.pct),
                                    icon = icons[iid], ord = i }
            end
        end
    else
        -- No full table anywhere (an "item <id>" recovery, or a hand-imported
        -- profile row): the strip is all that is known, so show exactly that.
        local loot = info.loot or (type(cfg) == "table" and cfg.loot) or nil
        local LW = AA.ListWindow
        for i, e in ipairs(type(loot) == "table" and loot or {}) do
            local iid = type(e) == "table" and tonumber(e.i)
            if iid then
                rows[#rows + 1] = { id = iid, pct = tonumber(e.p), ord = i,
                                    icon = tonumber(e.f) or icons[iid],
                                    name = LW and LW.ItemName and LW.ItemName(iid) or nil }
            end
        end
        if #rows > 0 and type(via) == "string" then note = "Loot from " .. via end
    end
    table.sort(rows, lootLess)
    return rows, note
end

function Editor:_buildLoot(win, content)
    local box = CreateFrame("Frame", nil, content)
    box:SetHeight(1)
    local head = box:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(head, 11, "gold")
    head:SetPoint("TOPLEFT", box, "TOPLEFT", 16, -6)
    head:SetPoint("RIGHT", box, "RIGHT", -16, 0)
    head:SetJustifyH("LEFT")
    local note = box:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(note, 9, "text_dim")
    note:SetPoint("TOPLEFT", box, "TOPLEFT", 16, -LOOT_HEAD_H)
    note:SetPoint("RIGHT", box, "RIGHT", -16, 0)
    note:SetJustifyH("LEFT")
    note:SetWordWrap(false)
    box._head, box._note, box._rows, box._n, box._h = head, note, {}, 0, 0
    box:Hide()
    return box
end

-- One pooled row: [icon 16] [item name ...............] [pct]
function Editor:_lootRow(box, i)
    local r = box._rows[i]
    if r then return r end
    r = CreateFrame("Frame", nil, box)
    r:SetHeight(LOOT_ROW_H)
    local ic = r:CreateTexture(nil, "ARTWORK")
    ic:SetSize(16, 16)
    ic:SetPoint("LEFT", r, "LEFT", 16, 0)
    ic:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local pct = r:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(pct, 10, "text_secondary")
    pct:SetPoint("RIGHT", r, "RIGHT", -16, 0)
    pct:SetWidth(60)
    pct:SetJustifyH("RIGHT")
    local nm = r:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(nm, 10, "text_primary")
    nm:SetPoint("LEFT", ic, "RIGHT", 6, 0)
    nm:SetPoint("RIGHT", pct, "LEFT", -8, 0)
    nm:SetJustifyH("LEFT")
    nm:SetWordWrap(false)
    r.icon, r.pct, r.name = ic, pct, nm
    box._rows[i] = r
    return r
end

-- Paint the loot table for entry `id` (nil = a NEW entry: nothing to show).
-- Returns the number of item rows painted. Height is kept on box._h for
-- _layout, which stacks the box under the last visible field.
function Editor:_fillLoot(win, id, cfg)
    local box = win.ed and win.ed.loot
    if not box then return 0 end
    local rows, note
    -- A PROFESSION entry's rows are its reagents, built by the widget in this
    -- same row shape (ListWindow:EntryReagentRows) -- count instead of pct,
    -- and the note names the crafted item.
    local isRecipe = win.def.lazy == "profession" and type(win.EntryReagentRows) == "function"
    if id ~= nil then
        if isRecipe then
            rows, note = win:EntryReagentRows(id, cfg)
        else
            rows, note = Editor.LootRows(win.def, id, cfg)
        end
    end
    local n = rows and #rows or 0
    local anyPct = isRecipe
    for i = 1, n do if rows[i].pct ~= nil then anyPct = true; break end end
    local noteText = note or ""
    if n > 0 and not anyPct then
        -- Every fishing pool: Wowhead publishes no statistic, so the column
        -- is blank on purpose, and the reader is told why.
        noteText = (noteText ~= "" and (noteText .. ". ") or "")
            .. "No drop rates are published for this node."
    end
    local top = LOOT_HEAD_H + (noteText ~= "" and LOOT_NOTE_H or 0)
    for i = 1, n do
        local r, e = self:_lootRow(box, i), rows[i]
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", box, "TOPLEFT", 0, -(top + (i - 1) * LOOT_ROW_H))
        r:SetPoint("RIGHT", box, "RIGHT", 0, 0)
        r.icon:SetTexture(e.icon or LOOT_NO_ICON)
        r.name:SetText(e.name or ("item " .. tostring(e.id)))
        r.pct:SetText(e.countText or lootPct(e.pct) or "")
        r:Show()
    end
    for i = n + 1, #box._rows do box._rows[i]:Hide() end
    box._n = n
    -- A recipe with no reagents but a crafted item still shows its note.
    if n == 0 and not (isRecipe and noteText ~= "") then
        box._h = 0
        box:Hide()
        return 0
    end
    if isRecipe then
        box._head:SetText(n > 0 and string.format("Reagents  (%d item%s)", n, n == 1 and "" or "s")
            or "Reagents  (none)")
    else
        box._head:SetText(string.format("Loot table  (%d item%s)", n, n == 1 and "" or "s"))
    end
    box._note:SetText(noteText)
    box._h = top + n * LOOT_ROW_H + 6
    box:SetHeight(box._h)
    box:Show()
    return n
end

-- What to show beside the id box. "" for every list whose ids are not spells.
function Editor:_idEcho(win, text)
    if win.def.listType ~= "spell" then return "" end
    return AA.ListWindow.SpellName(text) or ""
end

function Editor:_buildEdit(win)
    if win.ed.edit then return win.ed.edit end
    local m = makeModal(win, 560, 520, "Add Entry")
    win.ed.edit = m
    win.ed.inputs = {}
    win.ed.order = {}

    local idLbl = m:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(idLbl, 11, "text_secondary")
    idLbl:SetPoint("TOPLEFT", m, "TOPLEFT", 16, -40)
    idLbl:SetWidth(165); idLbl:SetJustifyH("LEFT")
    -- A profession row is keyed by the recipe's SPELL id, even though the list
    -- is object-typed (no spell API is ever asked about it).
    idLbl:SetText(win.def.lazy == "profession" and "Recipe Spell ID" or labelFor(win.def.listType))

    local idBox = Theme:CreateInput(m, 210, 22)
    idBox:SetPoint("TOPLEFT", m, "TOPLEFT", 187, -37)
    idBox:SetScript("OnEscapePressed", function(b) b:ClearFocus() end)
    m._idBox = idBox

    local idName = m:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(idName, 10, "gold")
    idName:SetPoint("LEFT", idBox, "RIGHT", 8, 0)
    idName:SetPoint("RIGHT", m, "RIGHT", -16, 0)
    idName:SetJustifyH("LEFT")
    m._idName = idName
    -- Live name echo: typing an id you cannot look up is the single easiest way
    -- to add a junk entry, so the resolved spell name is shown as you type.
    --
    -- SPELL LISTS ONLY. An object id or a creature id is not a spell id, and
    -- the numbers overlap -- echoing a spell name next to a fishing-pool id
    -- would confirm a junk entry rather than catch one.
    idBox:SetScript("OnTextChanged", function(b)
        idName:SetText(Editor:_idEcho(win, b:GetText()))
    end)

    local holder = CreateFrame("Frame", nil, m)
    holder:SetPoint("TOPLEFT", m, "TOPLEFT", 8, -68)
    holder:SetPoint("BOTTOMRIGHT", m, "BOTTOMRIGHT", -8, 44)
    -- The third return (setHeight: sets the height AND re-clamps + redraws the
    -- thumb) is used when present; guarded because theme.lua is in the
    -- pre-auth LOADER, and an older customer loader may predate it.
    local scroll, content, setHeight = Theme:CreateScrollFrame(holder)
    m._scroll, m._content, m._setHeight = scroll, content, setHeight

    for _, field in ipairs(win.def.fields or {}) do
        local rec = self:_buildFieldRow(win, content, field)
        rec.row:SetParent(content)
        win.ed.inputs[field.key] = rec
        win.ed.order[#win.ed.order + 1] = rec
    end
    -- Object lists get the full loot table under the fields (scrolls with them).
    if win.def.listType == "object" then
        win.ed.loot = self:_buildLoot(win, content)
    end

    local save = Theme:CreateButton(m, "Save", 84, 22)
    save:SetColor("green")
    save:SetPoint("BOTTOMRIGHT", m, "BOTTOMRIGHT", -14, 12)
    save:SetScript("OnClick", function() self:_save(win) end)
    m._save = save

    local cancel = Theme:CreateButton(m, "Cancel", 84, 22)
    cancel:SetPoint("RIGHT", save, "LEFT", -8, 0)
    cancel:SetScript("OnClick", function() m:Hide() end)

    local note = m:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(note, 10, "red")
    note:SetPoint("BOTTOMLEFT", m, "BOTTOMLEFT", 16, 18)
    note:SetPoint("RIGHT", cancel, "LEFT", -8, 0)
    note:SetJustifyH("LEFT")
    m._note = note

    -- A list with no fields at all (combat_exceptions, unit_blacklist) is just
    -- an id list; say so instead of showing an empty white box.
    if #win.ed.order == 0 then
        local empty = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(empty, 10, "text_dim")
        empty:SetPoint("TOPLEFT", content, "TOPLEFT", 16, -8)
        empty:SetText("This list stores ids only -- it has no per-entry fields.")
    end

    return m
end

-- Current value of every control, whether visible or not. Conditions are
-- written against the whole form (hasDamage gates damageInitial even while
-- damageInitial is hidden), so a visible-only snapshot would flicker.
function Editor:_collect(win)
    local values = {}
    for key, rec in pairs(win.ed.inputs or {}) do
        if rec.kind == "info" then
            -- Read-only, but still part of the form's state: a condition may be
            -- written against a shipped fact.
            values[key] = rec.value
        elseif rec.kind == "checkbox" then
            values[key] = rec.ctrl:GetChecked()
        elseif rec.kind == "slider" then
            if rec.enable and not rec.enable:GetChecked() then
                values[key] = nil
            else
                values[key] = rec.ctrl:GetValue()
            end
        elseif rec.kind == "dropdown" then
            values[key] = rec.ctrl:GetValue()
        else
            local t = rec.ctrl:GetText()
            if t == "" then
                values[key] = nil
            elseif rec.inputMode == "number" then
                values[key] = tonumber(t)
            else
                values[key] = t
            end
        end
    end
    return values
end

-- Show/hide by condition and re-stack the visible rows. Called on every control
-- change; cheap because it only moves frames.
function Editor:_layout(win)
    if not win.ed or not win.ed.edit then return end
    local values = self:_collect(win)
    local y = 4
    for _, rec in ipairs(win.ed.order) do
        local show = true
        if type(rec.field.condition) == "function" then
            local ok, res = pcall(rec.field.condition, values)
            -- A THROWING condition shows the field rather than hiding it. A
            -- hidden field is also a field that never saves, so failing closed
            -- here would silently drop data.
            show = (not ok) or (res and true or false)
        end
        if rec.field.hide then show = false end
        if show then
            local h = rec.baseH
            if rec.desc then h = h + (rec.desc:GetStringHeight() or 10) + 4 end
            if rec.kind == "slider" and rec.enable then
                rec.ctrl:SetEnabled(rec.enable:GetChecked() and true or false)
            end
            rec.row:SetHeight(h)
            rec.row:ClearAllPoints()
            rec.row:SetPoint("TOPLEFT", win.ed.edit._content, "TOPLEFT", 0, -y)
            rec.row:SetPoint("RIGHT", win.ed.edit._content, "RIGHT", 0, 0)
            rec.row:Show()
            y = y + h + 6
        else
            rec.row:Hide()
        end
    end
    local loot = win.ed.loot
    -- _h, not _n: a recipe with no reagents can still carry its crafted-item
    -- note. For every Gathering list _h > 0 exactly when _n > 0.
    if loot and (loot._h or 0) > 0 then
        loot:ClearAllPoints()
        loot:SetPoint("TOPLEFT", win.ed.edit._content, "TOPLEFT", 0, -y)
        loot:SetPoint("RIGHT", win.ed.edit._content, "RIGHT", 0, 0)
        y = y + loot._h + 6
    end
    local h = math.max(y + 8, 1)
    if type(win.ed.edit._setHeight) == "function" then
        win.ed.edit._setHeight(h)
    else
        win.ed.edit._content:SetHeight(h)
    end
end

-- Load `cfg` into the form. The four damageReductionCap* special cases are
-- the engine's (list.lua:2491-2548) and exist because the STORED shape is a single
-- `damageReductionCap` number while the FORM shape is type + percent + raw.
function Editor:_load(win, cfg)
    local isTable = type(cfg) == "table"
    for _, rec in ipairs(win.ed.order) do
        local field = rec.field
        local v = isTable and cfg[field.key] or nil

        if field.key == "capped" then
            local hasCap = v
            if not hasCap and isTable then
                hasCap = cfg.damageReductionCap ~= nil or cfg.damageReductionCapType ~= nil
            end
            rec.ctrl:SetChecked(hasCap and true or false)
        elseif field.key == "damageReductionCapType" then
            local sel = v
            if sel == nil and isTable then
                sel = cfg.damageReductionCapType
                if sel == nil and cfg.damageReductionCap ~= nil then
                    sel = (cfg.damageReductionCap <= 1) and "health_percentage" or "raw_amount"
                end
            end
            rec.ctrl:SetValue(sel == nil and field.default or sel)
        elseif field.key == "damageReductionCapPercent" then
            local pct = v
            if pct == nil and isTable then
                local ct, cv = cfg.damageReductionCapType, cfg.damageReductionCap
                if ct == nil and cv ~= nil and cv <= 1 then ct = "health_percentage" end
                if ct == "health_percentage" and cv then pct = cv * 100 end
            end
            rec.ctrl:SetValue(pct or field.default or field.min or 0)
        elseif field.key == "damageReductionCapRaw" then
            local raw = v
            if raw == nil and isTable then
                local ct, cv = cfg.damageReductionCapType, cfg.damageReductionCap
                if ct == nil and cv ~= nil and cv > 1 then ct = "raw_amount" end
                if ct == "raw_amount" and cv then raw = cv end
            end
            rec.ctrl:SetText(raw and tostring(raw) or "")
        elseif rec.kind == "info" then
            rec.value = v
            rec.ctrl:SetText(infoText(field, v))
        elseif rec.kind == "checkbox" then
            rec.ctrl:SetChecked(v and true or false)
        elseif rec.kind == "dropdown" then
            local hasNone = false
            for _, o in ipairs(field.options or {}) do
                if o.value == nil then hasNone = true; break end
            end
            if v == nil and hasNone then
                rec.ctrl:SetValue(nil)
            else
                rec.ctrl:SetValue(v == nil and field.default or v)
            end
        elseif rec.kind == "slider" then
            if rec.enable then
                rec.enable:SetChecked(v ~= nil)
                rec.ctrl:SetValue(v or field.default or field.min or 0)
            else
                rec.ctrl:SetValue(v or field.default or field.min or 0)
            end
        else
            local d = v
            if d == nil then d = field.default end
            rec.ctrl:SetText(d == nil and "" or tostring(d))
        end
    end
end

function Editor:_defaults(win)
    for _, rec in ipairs(win.ed.order) do
        local field = rec.field
        if rec.kind == "info" then
            -- A NEW entry has no shipped facts. Nothing is invented for it.
            rec.value = nil
            rec.ctrl:SetText(infoText(field, nil))
        elseif rec.kind == "checkbox" then
            rec.ctrl:SetChecked(field.default and true or false)
        elseif rec.kind == "dropdown" then
            rec.ctrl:SetValue(field.default)
        elseif rec.kind == "slider" then
            if rec.enable then rec.enable:SetChecked(false) end
            rec.ctrl:SetValue(field.default or field.min or 0)
        else
            rec.ctrl:SetText(field.default == nil and "" or tostring(field.default))
        end
    end
end

function Editor:Show(win, id, cfg)
    local m = self:_buildEdit(win)
    local master = win:IsMaster()
    win.ed.editingId = id

    m._title:SetText(master and "View Entry (read-only)"
        or (id and "Edit Entry" or "Add Entry"))
    m._note:SetText("")

    if id then
        m._idBox:SetText(tostring(id))
        m._idBox:EnableMouse(false)
        m._idBox:SetTextColor(c("text_dim"))
        self:_load(win, cfg)
    else
        m._idBox:SetText("")
        m._idBox:EnableMouse(true)
        m._idBox:SetTextColor(c("text_primary"))
        self:_defaults(win)
    end
    m._idName:SetText(self:_idEcho(win, m._idBox:GetText()))
    self:_fillLoot(win, id, cfg)
    -- A different entry starts at the top, not wherever the last one was left.
    if m._scroll and m._scroll.SetVerticalScroll then m._scroll:SetVerticalScroll(0) end

    for _, rec in ipairs(win.ed.order) do setEnabled(rec, not master) end
    if win.def.readOnly then
        -- Shipped browse data (Professions): there is no profile to create, so
        -- Save is not offered at all and the note says view-only, not "make a
        -- profile". IsMaster() is always true for these, so nothing can write.
        m._save:Disable()
        m._save:Hide()
        m._note:SetTextColor(c("text_dim"))
        m._note:SetText("Shipped data -- view only.")
    elseif master then
        m._save:Disable()
        m._note:SetText("Master is read-only. Create a profile to edit entries.")
    else
        m._save:Enable()
    end

    self:_layout(win)
    m:Show()
end

function Editor:_save(win)
    local m = win.ed.edit
    local def = win.def
    local raw = m._idBox:GetText()
    local id

    -- "object" joins the numeric family: a GameObject entry id is a number, and
    -- accepting free text here would write a key no lookup can ever match.
    if def.listType == "spell" or def.listType == "item"
        or def.listType == "number" or def.listType == "object" then
        id = tonumber(raw)
        if not id or id <= 0 then
            m._note:SetText("Enter a valid numeric " .. labelFor(def.listType) .. ".")
            return
        end
    else
        id = raw and raw:match("^%s*(.-)%s*$")
        if not id or id == "" then
            m._note:SetText("Enter a value.")
            return
        end
    end

    if not win.ed.editingId and AA.Lists:HasEntry(win.var, id) then
        m._note:SetText("Entry " .. tostring(id) .. " already exists in this profile.")
        return
    end

    -- Build the config in DECLARED order, evaluating each condition against
    -- what has been built so far. That is the engine's rule and the field order in
    -- the catalog is what makes it correct (parents precede dependants).
    local config = {}
    for _, rec in ipairs(win.ed.order) do
        local field = rec.field
        local met = true
        if type(field.condition) == "function" then
            local ok, res = pcall(field.condition, config)
            met = ok and (res and true or false)
        end
        if met then
            if rec.kind == "info" then
                -- Carried through UNCHANGED. See _buildFieldRow: without this
                -- the first edit of a generated row deletes its boss name.
                if rec.value ~= nil then config[field.key] = rec.value end
            elseif rec.kind == "checkbox" then
                if rec.ctrl:GetChecked() then config[field.key] = true end
            elseif rec.kind == "dropdown" then
                local v = rec.ctrl:GetValue()
                if v ~= nil then config[field.key] = v end
            elseif rec.kind == "slider" then
                if not rec.enable or rec.enable:GetChecked() then
                    config[field.key] = rec.ctrl:GetValue()
                end
            else
                local t = rec.ctrl:GetText()
                if t and t ~= "" then
                    if rec.inputMode == "number" then t = tonumber(t) end
                    if t ~= nil then config[field.key] = t end
                end
            end
        end
    end

    self:_normaliseCap(config)

    local ok, err = AA.Lists:SetEntry(win.var, id, config)
    if not ok then
        m._note:SetText(tostring(err))
        return
    end
    m:Hide()
    win:Say("Entry " .. tostring(id) .. " saved.", "green")
    win:Refresh()
end

-- Collapse the three cap controls into the single stored `damageReductionCap`.
-- Verbatim behaviour from list.lua:2711. Only defensives declares these keys,
-- so this is a no-op everywhere else.
function Editor:_normaliseCap(config)
    if config.capped then
        local capType = config.damageReductionCapType
        if capType == "health_percentage" and config.damageReductionCapPercent then
            config.damageReductionCap = config.damageReductionCapPercent / 100
        elseif capType == "raw_amount" and config.damageReductionCapRaw then
            config.damageReductionCap = config.damageReductionCapRaw
        end
        config.damageReductionCapPercent = nil
        config.damageReductionCapRaw = nil
        if not config.damageReductionCap or not capType then
            config.damageReductionCap = nil
            config.damageReductionCapType = nil
            config.capped = nil
        end
    else
        config.damageReductionCapPercent = nil
        config.damageReductionCapRaw = nil
        config.damageReductionCapType = nil
        config.damageReductionCap = nil
        config.capped = nil
    end
end

-- ===================== new profile =====================

-- Browse lists (lazy / readOnly) have no profiles. Second gate behind
-- ListWindow:ClickNewProfile / ClickImport, because a disabled Theme button
-- still fires OnClick. true = refused (and said so).
local function refuseProfileWrite(win)
    local d = win and win.def
    if not (d and (d.readOnly or d.lazy)) then return false end
    if type(win.Say) == "function" then
        win:Say("This list is shipped browse data -- it has no profiles to create or import.", "red")
    end
    return true
end

function Editor:ShowNewProfile(win)
    if refuseProfileWrite(win) then return end
    local m = win.ed.newProfile
    if not m then
        m = makeModal(win, 340, 190, "New Profile")
        win.ed.newProfile = m

        local box = Theme:CreateInput(m, 300, 24)
        box:SetPoint("TOP", m, "TOP", 0, -42)
        box:SetMaxLetters(40)
        box:SetScript("OnEscapePressed", function(b) b:ClearFocus() end)
        m._box = box

        local empty = Theme:CreateCheckbox(m, "Start with an empty list")
        empty:SetPoint("TOPLEFT", m, "TOPLEFT", 22, -78)
        m._empty = empty

        local hint = m:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(hint, 9, "text_dim")
        hint:SetPoint("TOPLEFT", m, "TOPLEFT", 22, -98)
        hint:SetPoint("RIGHT", m, "RIGHT", -16, 0)
        hint:SetJustifyH("LEFT")
        hint:SetWordWrap(true)
        hint:SetText("Unchecked, the new profile starts as a copy of the shipped defaults.")

        local note = m:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(note, 10, "red")
        note:SetPoint("BOTTOMLEFT", m, "BOTTOMLEFT", 16, 42)
        note:SetPoint("RIGHT", m, "RIGHT", -16, 0)
        note:SetJustifyH("LEFT")
        m._note = note

        local create = Theme:CreateButton(m, "Create", 84, 22)
        create:SetColor("green")
        create:SetPoint("BOTTOMRIGHT", m, "BOTTOMRIGHT", -14, 12)
        create:SetScript("OnClick", function()
            local ok, err = AA.Lists:CreateProfile(win.var, m._box:GetText(), m._empty:GetChecked())
            if not ok then m._note:SetText(tostring(err)); return end
            m:Hide()
            win:Say("Profile '" .. m._box:GetText() .. "' created.", "green")
            win:Refresh()
        end)

        local cancel = Theme:CreateButton(m, "Cancel", 84, 22)
        cancel:SetPoint("RIGHT", create, "LEFT", -8, 0)
        cancel:SetScript("OnClick", function() m:Hide() end)

        box:SetScript("OnEnterPressed", function() create:Click() end)
    end
    m._box:SetText("")
    m._empty:SetChecked(false)
    m._note:SetText("")
    m:Show()
    m._box:SetFocus()
end

-- ===================== import =====================

function Editor:ShowImport(win)
    if refuseProfileWrite(win) then return end
    local m = win.ed.importModal
    if not m then
        m = makeModal(win, 520, 380, "Import Profile")
        win.ed.importModal = m

        local nameLbl = m:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(nameLbl, 11, "text_secondary")
        nameLbl:SetPoint("TOPLEFT", m, "TOPLEFT", 16, -42)
        nameLbl:SetText("New profile name")

        local nameBox = Theme:CreateInput(m, 250, 22)
        nameBox:SetPoint("TOPLEFT", m, "TOPLEFT", 150, -39)
        nameBox:SetMaxLetters(40)
        nameBox:SetScript("OnEscapePressed", function(b) b:ClearFocus() end)
        m._name = nameBox

        local ta = makeTextArea(m, 488, 220)
        ta:SetPoint("TOPLEFT", m, "TOPLEFT", 16, -72)
        m._text = ta.box

        local hint = m:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(hint, 9, "text_dim")
        hint:SetPoint("TOPLEFT", m, "TOPLEFT", 16, -298)
        hint:SetPoint("RIGHT", m, "RIGHT", -16, 0)
        hint:SetJustifyH("LEFT")
        hint:SetWordWrap(true)
        hint:SetText("Paste an " .. AA.Lists.PREFIX .. " string from Export, or raw JSON "
            .. "of the form {\"12345\": {\"rank\": 1}}. Foreign engine export strings are a "
            .. "different, encrypted format and are not accepted.")

        local note = m:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(note, 10, "red")
        note:SetPoint("BOTTOMLEFT", m, "BOTTOMLEFT", 16, 42)
        note:SetPoint("RIGHT", m, "RIGHT", -16, 0)
        note:SetJustifyH("LEFT")
        note:SetWordWrap(true)
        m._note = note

        local go = Theme:CreateButton(m, "Import", 84, 22)
        go:SetColor("green")
        go:SetPoint("BOTTOMRIGHT", m, "BOTTOMRIGHT", -14, 12)
        go:SetScript("OnClick", function()
            local count, err = AA.Lists:Import(win.var, m._name:GetText(), m._text:GetText())
            if not count then m._note:SetText(tostring(err)); return end
            m:Hide()
            win:Say(string.format("Imported %d entries into '%s'.", count, m._name:GetText()), "green")
            win:Refresh()
        end)

        local cancel = Theme:CreateButton(m, "Cancel", 84, 22)
        cancel:SetPoint("RIGHT", go, "LEFT", -8, 0)
        cancel:SetScript("OnClick", function() m:Hide() end)
    end
    m._name:SetText("")
    m._text:SetText("")
    m._note:SetText("")
    m:Show()
    m._name:SetFocus()
end

-- ===================== export =====================

-- CopyToClipboard is a real, SECURE Blizzard global on this build (measured:
-- issecurevariable -> true), not an unlocker native as this comment used to
-- claim. That matters for the order: a bare call from our tainted stack is the
-- one most likely to be refused, so it must be LAST, not first. This function
-- used to return the bare global whenever it existed -- which is always -- so
-- the working Unlock branch below was unreachable.
--
-- AA.CopyBox.ToClipboard is the single implementation of that order (engine
-- protected -> Unlock -> bare). Kept behind a nil-check so the Copy button can
-- still DISABLE itself and say so, rather than pretending to have copied.
local function clipboardWriter()
    local CB = AA.CopyBox
    if CB and CB.ToClipboard then
        return function(text) return CB.ToClipboard(text) end
    end
    local H = AA.Host
    if H and type(H.Unlock) == "function" and type(H.CopyToClipboard) == "function" then
        return function(text) return H.Unlock(H.CopyToClipboard, text) end
    end
    return nil
end

function Editor:ShowExport(win)
    local m = win.ed.exportModal
    if not m then
        m = makeModal(win, 520, 360, "Export Profile")
        win.ed.exportModal = m

        local ta = makeTextArea(m, 488, 230)
        ta:SetPoint("TOPLEFT", m, "TOPLEFT", 16, -40)
        m._text = ta.box

        local note = m:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(note, 10, "text_dim")
        note:SetPoint("BOTTOMLEFT", m, "BOTTOMLEFT", 16, 40)
        note:SetPoint("RIGHT", m, "RIGHT", -16, 0)
        note:SetJustifyH("LEFT")
        note:SetWordWrap(true)
        m._note = note

        local copy = Theme:CreateButton(m, "Copy", 84, 22)
        copy:SetPoint("BOTTOMRIGHT", m, "BOTTOMRIGHT", -14, 12)
        m._copy = copy

        local close = Theme:CreateButton(m, "Close", 84, 22)
        close:SetPoint("RIGHT", copy, "LEFT", -8, 0)
        close:SetScript("OnClick", function() m:Hide() end)
    end

    local payload, err = AA.Lists:Export(win.var)
    if not payload then
        m._text:SetText("")
        m._note:SetText(tostring(err))
        m._copy:Disable()
        m._copy:SetScript("OnClick", nil)
        m:Show()
        return
    end

    m._text:SetText(payload)
    m._text:SetFocus()
    m._text:HighlightText()

    local writer = clipboardWriter()
    if writer then
        m._copy:Enable()
        m._note:SetText("The text is selected -- Ctrl+C also works.")
        m._copy:SetScript("OnClick", function()
            -- CHECK THE VALUE, NOT JUST THE pcall STATUS.
            --
            -- Copy.ToClipboard wraps its own attempts in pcall and returns
            -- FALSE on failure rather than throwing, so `ok` is now always true
            -- and the honest-failure branch below became unreachable -- the
            -- modal would have said "Copied to clipboard." in green while
            -- nothing was copied, which is precisely what the comment there
            -- promises never to do. `res ~= false` is the right test: the other
            -- two writers return a number, not a boolean.
            local ok, res = pcall(writer, payload)
            if ok and res ~= false then
                m._note:SetText("Copied to clipboard.")
                m._note:SetTextColor(c("green"))
            else
                -- Honest failure: the name resolved but the native refused.
                m._note:SetText("Clipboard write failed -- select the text and press Ctrl+C.")
                m._note:SetTextColor(c("red"))
                m._copy:Disable()
            end
        end)
    else
        m._copy:Disable()
        m._copy:SetScript("OnClick", nil)
        m._note:SetText("No clipboard function on this unlocker -- the text is "
            .. "selected, press Ctrl+C.")
    end
    m:Show()
end

AA.ListEditor = Editor
return Editor
