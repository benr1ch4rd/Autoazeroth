-- aa/ui/slave_cards.lua
-- AA.SlaveCards -- the master's Slave panel: one member card per linked slave
-- (class icon, name, role, state, health / mana, a bag grid, money, buttons).
-- Pure helpers (Layout, BagSquares, Money, ClassColor, ClassIcon, ...) are
-- unit-tested offline (tools/test_slave_cards.lua). Cards.Create / card:Set
-- are frame code: every field may be nil (shown as "?"), and a value that is a
-- Secret number or fails arithmetic is treated as unreadable, never as 0.
local Host, AA = ...

local C = { name = "SlaveCards" }

C.CARD_W, C.CARD_H, C.GAP = 228, 150, 8
C.MAX_SQUARES = 32       -- the grid shows at most this many; the text says the true size
local ICON_PATH = "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES"
local GREY = { 0.6, 0.6, 0.6 }

-- === PURE =================================================================

-- Positions for n cards, two per row (one when the panel is too narrow), and
-- the total height.
function C.Layout(n, panelWidth)
    n = math.floor(tonumber(n) or 0)
    local out = {}
    if n <= 0 then return out, 0 end
    local perRow = ((tonumber(panelWidth) or 0) >= 2 * C.CARD_W + C.GAP) and 2 or 1
    for i = 1, n do
        local col, row = (i - 1) % perRow, math.floor((i - 1) / perRow)
        out[i] = { x = col * (C.CARD_W + C.GAP), y = row * (C.CARD_H + C.GAP) }
    end
    local rows = math.ceil(n / perRow)
    return out, rows * C.CARD_H + (rows - 1) * C.GAP
end

local QUALITY = { [0] = "junk", [1] = "common", [2] = "uncommon", [3] = "rare", [4] = "rare", [5] = "rare" }

-- The item quality / quest flag the master's client knows for an item id.
-- nil when the item is not cached (a nil is a question: shown as common).
local qcache = {}
function C.ItemQuality(id)
    local hit = qcache[id]
    if hit then return hit[1], hit[2] end
    local CI = C_Item
    local fn = type(CI) == "table" and CI.GetItemInfo or nil
    if type(fn) ~= "function" then return nil end
    local ok, q, isQuest = pcall(function()
        local r = { fn(id) }
        local quality = type(r[3]) == "number" and r[3] or nil
        return quality, r[12] == 12
    end)
    if ok and q ~= nil then qcache[id] = { q, isQuest } end
    if ok then return q, isQuest end
end

-- One entry per bag slot: { quality, count, link }. inv.items entries are
-- { bag, slot, id, count[, quality][, quest] }; the slave does not send quality,
-- so qualityFn(id) -> quality, isQuest fills it in. size is the slot count the
-- slave reported (the rest are "empty"); more items than size grows the list.
function C.BagSquares(inv, size, qualityFn)
    -- No inventory report is unknown, not empty: draw nothing.
    if type(inv) ~= "table" or type(inv.items) ~= "table" then return {} end
    local items = type(inv) == "table" and type(inv.items) == "table" and inv.items or {}
    local list = {}
    for _, it in ipairs(items) do if type(it) == "table" then list[#list + 1] = it end end
    table.sort(list, function(a, b)
        local ab, bb = tonumber(a.bag) or 0, tonumber(b.bag) or 0
        if ab ~= bb then return ab < bb end
        return (tonumber(a.slot) or 0) < (tonumber(b.slot) or 0)
    end)
    size = math.floor(tonumber(size) or #list)
    if size > 64 then size = 64 end
    local out = {}
    for _, it in ipairs(list) do
        if #out >= 64 then break end
        local q, isQuest = it.quality, it.quest == true
        if q == nil and qualityFn then
            local ok, a, b = pcall(qualityFn, it.id)
            if ok then q, isQuest = a, (b == true) end
        end
        local label = isQuest and "quest" or QUALITY[tonumber(q)] or "common"
        out[#out + 1] = { quality = label, count = tonumber(it.count) or 1,
                          link = it.id and ("item:" .. tostring(it.id)) or nil, id = it.id }
    end
    while #out < size do out[#out + 1] = { quality = "empty", count = 0 } end
    return out
end

-- copper -> { g, s, c }; nil for anything unreadable (a Secret number throws
-- on arithmetic: inside the pcall).
function C.Money(copper)
    if type(copper) ~= "number" then return nil end
    local ok, r = pcall(function()
        local v = copper + 0
        local txt = tostring(v):lower()
        if v ~= v or txt:find("nan", 1, true) or txt:find("inf", 1, true) then return nil end
        v = math.max(0, math.floor(v))
        return { g = math.floor(v / 10000), s = math.floor((v % 10000) / 100), c = v % 100 }
    end)
    if ok then return r end
end

function C.MoneyText(copper)
    local m = C.Money(copper)
    if not m then return "?" end
    return ("%dg %ds %dc"):format(m.g, m.s, m.c)
end

local COLORS = {
    WARRIOR = { 0.78, 0.61, 0.43 }, PALADIN = { 0.96, 0.55, 0.73 }, HUNTER = { 0.67, 0.83, 0.45 },
    ROGUE = { 1, 0.96, 0.41 }, PRIEST = { 1, 1, 1 }, SHAMAN = { 0, 0.44, 0.87 },
    MAGE = { 0.41, 0.8, 0.94 }, WARLOCK = { 0.58, 0.51, 0.79 }, DRUID = { 1, 0.49, 0.04 },
}
local COORDS = {
    WARRIOR = { 0, 0.25, 0, 0.25 }, MAGE = { 0.25, 0.5, 0, 0.25 }, ROGUE = { 0.5, 0.75, 0, 0.25 },
    DRUID = { 0.75, 1, 0, 0.25 }, HUNTER = { 0, 0.25, 0.25, 0.5 }, SHAMAN = { 0.25, 0.5, 0.25, 0.5 },
    PRIEST = { 0.5, 0.75, 0.25, 0.5 }, WARLOCK = { 0.75, 1, 0.25, 0.5 }, PALADIN = { 0, 0.25, 0.5, 0.75 },
}
local function key(token) return type(token) == "string" and token:upper() or nil end

function C.ClassColor(token)
    local c = COLORS[key(token)] or GREY
    return c[1], c[2], c[3]
end

-- One texture for every class; ClassTexCoords picks the cell.
function C.ClassIcon(token) return ICON_PATH end
function C.ClassTexCoords(token)
    local c = COORDS[key(token)]
    if c then return c[1], c[2], c[3], c[4] end
end
function C.ClassName(token)
    local k = key(token)
    if not k or k == "" then return "?" end
    return k:sub(1, 1) .. k:sub(2):lower()
end

local STATE_COLORS = {
    F = { 0.45, 0.85, 0.45 }, W = { 0.8, 0.8, 0.8 }, C = { 1, 0.35, 0.3 }, E = { 0.4, 0.7, 1 },
    T = { 1, 0.82, 0.3 }, D = { 0.5, 0.5, 0.5 }, G = { 1, 0.6, 0.2 }, X = { 0.7, 0.7, 0.7 },
}
function C.StateColor(code) return STATE_COLORS[code] or STATE_COLORS.X end

-- Text that came off the wire: control characters and pipes become spaces
-- (a pipe starts a colour escape), capped to `max` bytes (default 60).
function C.CleanText(s, max)
    if type(s) ~= "string" then return "" end
    s = s:gsub("[%c|]", " ")
    return s:sub(1, tonumber(max) or 60)
end

function C.PctText(v)
    if type(v) ~= "number" then return "?" end
    local ok, s = pcall(function() return ("%d%%"):format(math.floor(v + 0.5)) end)
    return ok and s or "?"
end

-- === FRAMES ================================================================

local QUALITY_RGB = {
    empty = { 0.16, 0.17, 0.2 }, junk = { 0.5, 0.5, 0.5 }, common = { 0.9, 0.9, 0.9 },
    uncommon = { 0.12, 1, 0 }, rare = { 0.64, 0.21, 0.93 }, quest = { 1, 0.82, 0 },
}
local ROLES = { { key = "TANK", label = "Tank" }, { key = "DPS", label = "DPS" }, { key = "HEAL", label = "Heal" } }
local BAR_W, SQ, SQ_GAP, PER_ROW = 212, 10, 2, 16

local function newText(parent, size, point, rel, x, y, width, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    local font = AA.Theme and AA.Theme.FONT or "Fonts\\FRIZQT__.TTF"
    pcall(fs.SetFont, fs, font, size, "")
    fs:SetPoint(point, rel or parent, point, x, y)
    if width then pcall(fs.SetWidth, fs, width) end
    pcall(fs.SetJustifyH, fs, justify or "LEFT")
    pcall(fs.SetWordWrap, fs, false)
    return fs
end

local function newBar(card, y, r, g, b)
    local back = card:CreateTexture(nil, "ARTWORK")
    back:SetPoint("TOPLEFT", card, "TOPLEFT", 8, y)
    back:SetSize(BAR_W, 8)
    back:SetColorTexture(0.1, 0.1, 0.12, 1)
    local fill = card:CreateTexture(nil, "OVERLAY")
    fill:SetPoint("TOPLEFT", card, "TOPLEFT", 8, y)
    fill:SetSize(BAR_W, 8)
    fill:SetColorTexture(r, g, b, 1)
    fill:Hide()
    return { back = back, fill = fill }
end

local function setBar(bar, pct, stale)
    if stale or type(pct) ~= "number" then bar.fill:Hide() return end
    local ok, w = pcall(function() return math.floor(BAR_W * math.max(0, math.min(100, pct)) / 100) end)
    if ok and w and w > 0 then bar.fill:SetWidth(w) bar.fill:Show() else bar.fill:Hide() end
end

local function itemName(id)
    local I = AA.SlaveInventory
    if I and I._itemName then
        local ok, n = pcall(I._itemName, id)
        if ok and n then return tostring(n) end
    end
    return "item " .. tostring(id)
end

function C.Create(parent, opts)
    opts = opts or {}
    local card = CreateFrame("Frame", nil, parent)
    card:SetSize(C.CARD_W, C.CARD_H)
    card._opts = opts
    local bg = card:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(card)
    bg:SetColorTexture(0.08, 0.09, 0.11, 0.95)

    card.icon = card:CreateTexture(nil, "ARTWORK")
    card.icon:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -8)
    card.icon:SetSize(28, 28)
    card.name = newText(card, 12, "TOPLEFT", card, 42, -8, 110)
    card.sub = newText(card, 10, "TOPLEFT", card, 42, -23, 110)
    card.state = newText(card, 10, "TOPLEFT", card, 8, -42, BAR_W)
    card.hp = newBar(card, -57, 0.25, 0.8, 0.3)
    card.mp = newBar(card, -68, 0.25, 0.45, 0.95)

    card.squares = {}
    for i = 1, C.MAX_SQUARES do
        local sq = CreateFrame("Frame", nil, card)
        sq:SetSize(SQ, SQ)
        sq:SetPoint("TOPLEFT", card, "TOPLEFT", 8 + ((i - 1) % PER_ROW) * (SQ + SQ_GAP),
            -82 - math.floor((i - 1) / PER_ROW) * (SQ + SQ_GAP))
        sq.tex = sq:CreateTexture(nil, "ARTWORK")
        sq.tex:SetAllPoints(sq)
        sq:EnableMouse(true)
        sq:SetScript("OnEnter", function(owner)
            local W = AA.Widgets
            local s = owner._sq
            if s and s.id and W and W.ShowTooltip then
                local n = itemName(s.id)
                if (s.count or 1) > 1 then n = n .. " x" .. s.count end
                W.ShowTooltip(owner, n, { width = 220 })
            end
        end)
        sq:SetScript("OnLeave", function()
            local W = AA.Widgets
            if W and W.HideTooltip then W.HideTooltip() end
        end)
        sq:Hide()
        card.squares[i] = sq
    end
    card.bags = newText(card, 10, "TOPLEFT", card, 8, -110, 100)
    card.money = newText(card, 10, "TOPRIGHT", card, -8, -110, 116, "RIGHT")

    local UI = AA.UI
    if UI then
        if UI.Button then
            card.tradeBtn = UI.Button(card, { label = "Trade", width = 64, height = 18,
                tooltip = "Start the handover. It runs for every linked slave, one after another.",
                onClick = function() if opts.onTrade then opts.onTrade(card.who) end end })
            card.tradeBtn:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 8, 6)
        end
        if UI.Dropdown then
            card.roleDd = UI.Dropdown(card, { width = 70, value = "DPS", options = ROLES,
                onChange = function(k) if card.who and opts.onRole then opts.onRole(card.who, k) end end })
            card.roleDd:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 78, 6)
        end
    end
    card.Set = C.Set
    card:Hide()
    return card
end

-- model: a Roster row (name, class, level, role, state, stateLabel, hp, mp, free,
-- size, money, guide, stale) plus optional guideWhy (text) and inv (AA.SlaveInventory:Get).
-- Never errors on a missing field; a nil shows "?".
function C.Set(card, model)
    card.who = nil
    local ok, err = pcall(function()
        model = type(model) == "table" and model or {}
        card.who = type(model.name) == "string" and model.name or nil
        local stale = model.stale == true
        local r, g, b = C.ClassColor(model.class)
        local l, rr, t, bb = C.ClassTexCoords(model.class)
        card.icon:SetTexture(C.ClassIcon(model.class))
        if l then card.icon:SetTexCoord(l, rr, t, bb) else card.icon:SetTexCoord(0, 1, 0, 1) end
        card.name:SetText(card.who or "?")
        card.name:SetTextColor(r, g, b, 1)
        local lvl = type(model.level) == "number" and ("L" .. tostring(math.floor(model.level))) or "L?"
        card.sub:SetText(lvl .. " " .. C.ClassName(model.class))
        card.sub:SetTextColor(r, g, b, 1)

        local sc = C.StateColor(model.state)
        local line
        if model.legacy == true then
            line, sc = "Legacy client", STATE_COLORS.X
        elseif stale then
            line, sc = "No report lately", STATE_COLORS.D
        else
            line = type(model.stateLabel) == "string" and model.stateLabel or "?"
            if model.guide == false then
                local why = C.CleanText(model.guideWhy, 60)
                line = line .. " - no guide" .. (why ~= "" and (" (" .. why .. ")") or "")
            end
        end
        card.state:SetText(line)
        card.state:SetTextColor(sc[1], sc[2], sc[3], 1)
        setBar(card.hp, model.hp, stale)
        setBar(card.mp, model.mp, stale)

        local squares = C.BagSquares(model.inv, model.size, C.ItemQuality)
        for i, sq in ipairs(card.squares) do
            local s = squares[i]
            if s then
                local col = QUALITY_RGB[s.quality] or QUALITY_RGB.common
                sq.tex:SetColorTexture(col[1], col[2], col[3], s.quality == "empty" and 1 or 0.9)
                sq._sq = s
                sq:Show()
            else
                sq._sq = nil
                sq:Hide()
            end
        end
        if type(model.free) == "number" and type(model.size) == "number" then
            card.bags:SetText(("%d free of %d"):format(model.free, model.size))
        else
            card.bags:SetText("? free of ?")
        end

        local m = model.money
        if type(m) == "table" and type(m.g) == "number" and type(m.s) == "number" and type(m.c) == "number" then
            card.money:SetText(("|cffffd700%dg|r |cffc7c7cf%ds|r |cffeda55f%dc|r"):format(m.g, m.s, m.c))
        else
            card.money:SetText("?")
        end

        if card.roleDd and card.roleDd.SetValue then
            local role = (model.role == "TANK" or model.role == "HEAL" or model.role == "DPS") and model.role or nil
            pcall(card.roleDd.SetValue, card.roleDd, role)
        end
        card:Show()
    end)
    if not ok then pcall(card.Hide, card) end
    if not ok and AA.Log then AA.Log:Warn("SlaveCards", "card Set failed: %s", tostring(err)) end
    return ok
end

-- A pool of cards in `parent`, shown for `models` (an array of Roster rows) and
-- placed with Layout. Returns the height used.
function C.Fill(pool, parent, models, panelWidth, opts)
    models = type(models) == "table" and models or {}
    local pos, height = C.Layout(#models, panelWidth)
    for i, model in ipairs(models) do
        local card = pool[i]
        if not card then
            local ok, made = pcall(C.Create, parent, opts)
            if ok and made then card = made pool[i] = made end
        end
        if card then
            card._opts = opts or card._opts
            card:ClearAllPoints()
            card:SetPoint("TOPLEFT", parent, "TOPLEFT", pos[i].x, -pos[i].y)
            card:Set(model)
        end
    end
    for i = #models + 1, #pool do pool[i]:Hide() end
    return height
end

AA.SlaveCards = C
return C
