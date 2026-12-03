-- aa/scripts/gear-codex/details.lua -- the Details window's left column.
--
-- Everything the scrape actually carries for ONE player, rendered in full. The
-- dock's own panel is 340px and deliberately shows a summary; this is the
-- "as much detail as possible" view.
--
-- === WHAT IS HERE THAT THE DOCK NEVER SHOWED =============================
--
-- Verified on the wire (2026-09-18) against the cached builds, not from the
-- design doc:
--   player.stats[].bars[]   { value = "+823", label = "23% Critical Strike" }
--                           -- the dock renders only `priority`, so the actual
--                           numbers were fetched and thrown away. These are the
--                           bar charts.
--   gear item .iLevel       the UPGRADED level (334 where the base item is 219)
--   gear item .nameDescription  the track -- "Mythic", "Heroic", "Champion"
--   gear item .set          { id, name } tier set membership
--   gear item .stats[]      per-item stat breakdown
--   gear item .enchantments[] with a real enchant `id`, not just a name
--   player.race/.realm/.region/.ratingMM/.score/.heroTree
--
-- === THE BARS ARE PARSED, NOT COMPUTED ===================================
--
-- `value` is a STRING ("+823") and `label` carries the percentage ("23% Haste")
-- because murlok publishes them that way. The bar length uses the rating number
-- scaled against the largest rating in the same group -- a relative bar, which
-- is the only honest one available: there is no cap or budget in the payload to
-- scale against absolutely.
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local Details = {}
GC.Details = Details

local Theme = AA.Theme
local ROW_H, ICON = 20, 18

local function add(bag, o) if bag then bag[#bag + 1] = o end return o end

local function list(v) return type(v) == "table" and v or {} end
local function str(v) return type(v) == "string" and v or (type(v) == "number" and tostring(v) or "") end
local function int(v) return math.floor(tonumber(v) or 0) end

-- === SHIFT-CLICK TO LINK =================================================
--
-- Owner, 2026-09-18: every item must be linkable into chat. HandleModifiedItemClick
-- is Blizzard's own dispatcher -- it reads the modifier itself and does the right
-- thing for shift (chat link), ctrl (dressing room) and alt, so we must NOT
-- reimplement that logic or check IsShiftKeyDown ourselves.
--
-- It needs a real item LINK, not an id. GetItemInfo's link is nil until the item
-- is cached client-side, which for a scraped item the player has never seen is
-- the normal case -- hence the minimal constructed link as a fallback, which the
-- client expands on its own.
-- Builds the link from the item's OWN bonus ids when the payload carries them.
--
-- THIS IS THE FIX FOR "the linked item is the wrong item level", reported three
-- times. A bare `item:271486` link resolves to the BASE item -- 219 where the
-- player wears 334 -- because an item's real level lives in its BONUS IDS, and
-- murlok publishes none. They come from Blizzard's armory instead, added to the
-- payload site-side (autoazeroth-site/src/lib/murlok/armory.ts, 2026-09-19).
--
-- The field order is Blizzard's own:
--   item:id:enchant:g1:g2:g3:g4:suffix:unique:linkLevel:specID:modifiers
--        :itemContext:numBonusIDs:bonus1:bonus2:...
-- Measured example: chest 271486, enchant 7987, context 95,
-- bonuses {13334,6652,13846,13690,13698,12854}.
--
-- With no bonus ids we fall back to the client's cached link and then to a bare
-- one -- the right ITEM at the wrong level, which is the best obtainable and is
-- exactly what the old behaviour was.
function Details.LinkFor(itemId, name, item)
    local bonuses = item and list(item.bonusIds)
    if bonuses and #bonuses > 0 then
        local enchant = 0
        local ench = item and list(item.enchantments)[1]
        if ench and tonumber(ench.id) then enchant = tonumber(ench.id) end
        local ctx = tonumber(item.itemContext) or 0
        local parts = {}
        for i = 1, #bonuses do parts[i] = tostring(tonumber(bonuses[i]) or 0) end
        return string.format("|cffffffff|Hitem:%d:%d:0:0:0:0:0:0:0:0:0:%d:%d:%s|h[%s]|h|r",
            itemId, enchant, ctx, #parts, table.concat(parts, ":"), tostring(name or "item"))
    end

    local link
    pcall(function() link = select(2, GetItemInfo(itemId)) end)
    if type(link) == "string" and link ~= "" then return link end
    return string.format("|cffffffff|Hitem:%d|h[%s]|h|r", itemId, tostring(name or "item"))
end

-- === THE TOOLTIP IS OURS, NOT SetItemByID's =============================
--
-- Owner, twice (2026-09-18): "tooltips still show really low item level, not
-- the mythic track". The first fix APPENDED the true values under the client's
-- tooltip, and that was not good enough -- and re-reading it, rightly so: the
-- client's own "Item Level 219" still sat at the top in bigger text, so the
-- tooltip contradicted itself and the wrong number won the eye.
--
-- SetItemByID cannot be made to show the right number. It renders the BASE
-- item, and the upgraded one needs the item's BONUS IDS, which murlok does not
-- publish -- there is no bonus field anywhere in the payload. So the tooltip is
-- built from the scrape instead: every line is a value we actually have, and
-- there is no wrong number on it at all.
--
-- The item LINK is still real (see LinkFor), so shift-click and ctrl-click hand
-- the client a proper link and it shows its own full tooltip there.
local QUALITY_HEX = {
    poor = "9d9d9d", common = "ffffff", uncommon = "1eff00", rare = "0070dd",
    epic = "a335ee", legendary = "ff8000", artifact = "e6cc80", heirloom = "00ccff",
}

-- === ITEM NAME COLOUR: ASK THE CLIENT, NOT THE SCRAPE ====================
--
-- The owner reported every item in this window rendering WHITE. Two causes,
-- both fixed here:
--   1. the rows never coloured the name at all -- they used the plain text
--      colour, which is the white.
--   2. murlok's `quality` word is not usable as rarity on a character page.
--      MEASURED on the reference build: all 16 equipped items report "epic",
--      including the Mythic tier pieces. render.lua's header already records
--      that this word means POPULARITY RANK on spec pages; on character pages
--      it is simply flat. Either way it is not rarity.
--
-- So the colour comes from GetItemInfo + Blizzard's own ITEM_QUALITY_COLORS,
-- with the scraped word as a fallback only while the client has not cached the
-- item yet. Same approach render.lua:105 already uses, shared so the two views
-- cannot drift apart.
function Details.NameColour(itemId, wordQuality)
    if itemId and itemId > 0 then
        local ok, q = pcall(function() return select(3, GetItemInfo(itemId)) end)
        if ok and q ~= nil then
            local c = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
            if c then return c.r, c.g, c.b end
        end
    end
    local hex = QUALITY_HEX[str(wordQuality):lower()]
    if hex then
        return tonumber(hex:sub(1, 2), 16) / 255,
               tonumber(hex:sub(3, 4), 16) / 255,
               tonumber(hex:sub(5, 6), 16) / 255
    end
    return nil
end

function Details.ShowItemTooltip(owner, item)
    local tip = GameTooltip
    if not tip or type(item) ~= "table" then return end
    local itemId = tonumber(item.itemId) or 0

    pcall(function() tip:SetOwner(owner, "ANCHOR_RIGHT") end)

    -- THE CLIENT'S OWN TOOLTIP, via the link we build from the item's bonus
    -- ids. That is the whole reason the bonus ids were worth chasing: with
    -- them SetHyperlink renders the REAL item -- correct level, enchant,
    -- sockets, set bonus, everything -- so there is no longer any reason to
    -- hand-draw one.
    --
    -- The hand-built tooltip that used to live here existed only because a
    -- bare SetItemByID showed the BASE item (219 where the player wears 334)
    -- and nothing could correct it. It is gone.
    --
    -- FALLBACK, and it is honest about itself: an item whose payload has no
    -- bonus ids yet (a character the site has not re-enriched since the
    -- armory work) still resolves to the base item, so the true values are
    -- added underneath rather than left silently contradicting it.
    local shown = false
    local link = Details.LinkFor(itemId, item.name, item)
    local hasBonus = #list(item.bonusIds) > 0
    if link then
        shown = pcall(function() tip:SetHyperlink(link) end)
    end
    if not shown and itemId > 0 then
        shown = pcall(function() tip:SetItemByID(itemId) end)
    end
    if not shown then return end

    pcall(function()
        if not hasBonus then
            local lvl, track = item.iLevel, str(item.nameDescription)
            if lvl or track ~= "" then
                tip:AddLine(" ")
                tip:AddLine(("Actually %s%s"):format(
                    lvl and ("item level " .. tostring(lvl)) or "",
                    track ~= "" and ((lvl and "  |  " or "") .. track) or ""),
                    1, 0.82, 0)
            end
        end

        -- Kept whether or not the native tooltip rendered: the client never
        -- shows where an item drops. Encounter Journal, raid and dungeon only
        -- (aa/data/item_sources.lua).
        local srcLine
        if itemId > 0 and AA.ItemSources and AA.ItemSources.Lookup then
            local boss, inst = AA.ItemSources.Lookup(itemId)
            if boss and inst then srcLine = boss .. " -- " .. inst end
        end

        -- THE JOURNAL CANNOT ANSWER FOR EVERYTHING, and the gaps are knowable
        -- rather than mysterious, so they get named instead of left blank:
        --
        --   TIER: verified by walking all three current raids with the class
        --   AND slot filters cleared -- the Ophidian Oracle pieces appear under
        --   no boss at all, because in Midnight tier comes from the Catalyst
        --   and the Great Vault. The payload's own `set` is the honest answer.
        --
        --   CRAFTED: murlok's own track line says so ("Tidal Crafted"), and
        --   crafted gear is in no loot table by definition.
        if not srcLine then
            local setT = type(item.set) == "table" and str(item.set.name) or ""
            local track = str(item.nameDescription)
            if setT ~= "" then
                srcLine = setT .. " (tier -- vault or catalyst)"
            elseif track:lower():find("crafted", 1, true) then
                srcLine = "Crafted"
            end
        end

        if srcLine then
            tip:AddLine(" ")
            tip:AddLine(srcLine, 1, 0.65, 0.2)
        end
        tip:Show()
    end)
end

-- === HOW OLD IS THIS ====================================================
--
-- The payload's `generatedAt` is an ISO-8601 UTC stamp ("2026-09-17T10:04:05Z").
-- Owner, 2026-09-19: the window must say how stale it is. A build that is two
-- days old and a build from an hour ago look identical otherwise, and the
-- difference decides whether you trust what you are reading.
--
-- time() is UTC-based via os.time on a UTC table, so no local-offset guess is
-- involved -- the stamp is UTC and so is the comparison.
-- "murlok 3 days ago | fetched 20 min ago".
--
-- TWO CLOCKS, and the owner rightly asked which one the label meant. murlok's
-- generatedAt is when MURLOK regenerated the page -- its own <time datetime>,
-- which is the only reliable stamp it publishes (its visible "Updated N hours
-- ago" prose is frozen at render time and disagrees with the attribute). Our
-- crawledAt is when the site last fetched it. A build can be freshly fetched
-- and still be days old at source, and that is worth seeing.
function Details.Freshness(build)
    if type(build) ~= "table" then return nil end
    local src = Details.Ago(build.generatedAt)
    local got = Details.Ago(build.crawledAt)
    if src and got then return "murlok " .. src .. "  |  fetched " .. got end
    return src or got
end

function Details.Ago(iso)
    if type(iso) ~= "string" then return nil end
    local y, mo, d, h, mi, sec = iso:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    if not y then return nil end

    -- WoW's OWN time()/date(), not os.time/os.date. The first version used the
    -- os library and returned nil on every call: the client does not expose it
    -- the way a standalone Lua does. time(tbl) and date("!*t") are the
    -- supported pair, and "!" makes date() return UTC -- which is what the
    -- stamp is, so no local-offset guess is involved.
    local now, then_
    local ok = pcall(function()
        local T = time or os.time
        local D = date or os.date
        -- isdst PINNED FALSE. Without it time() applies the local DST
        -- correction to this table but not to date("!*t")'s (which carries
        -- isdst=false), and a stamp from one minute ago read as "60 min ago"
        -- during British Summer Time -- measured.
        then_ = T({ year = tonumber(y), month = tonumber(mo), day = tonumber(d),
                    hour = tonumber(h), min = tonumber(mi), sec = tonumber(sec),
                    isdst = false })
        -- Both sides go through the SAME conversion so the offset cancels.
        now = T(D("!*t"))
    end)
    if not ok or type(then_) ~= "number" or type(now) ~= "number" then return nil end

    local secs = now - then_
    if secs < 0 then secs = 0 end
    if secs < 90 then return "just now" end
    if secs < 5400 then return string.format("%d min ago", math.floor(secs / 60 + 0.5)) end
    if secs < 172800 then return string.format("%d hours ago", math.floor(secs / 3600 + 0.5)) end
    return string.format("%d days ago", math.floor(secs / 86400 + 0.5))
end

function Details.MakeLinkable(row, itemId, name, item)
    if not row or not itemId or itemId <= 0 then return end
    row:EnableMouse(true)
    row:SetScript("OnMouseUp", function()
        pcall(function()
            local link = Details.LinkFor(itemId, name, item)
            -- HandleModifiedItemClick is Blizzard's own dispatcher: shift puts
            -- the link in an open edit box (chat, or the AH search field when
            -- the auction house is open), ctrl opens the dressing room. Doing
            -- the modifier logic ourselves would only get it wrong.
            if HandleModifiedItemClick and HandleModifiedItemClick(link) then return end
            -- Nothing consumed it -- no edit box focused. Put it in the chat
            -- box so a plain shift-click still does something visible.
            if IsShiftKeyDown and IsShiftKeyDown() and ChatEdit_InsertLink then
                ChatEdit_InsertLink(link)
            end
        end)
    end)
    -- Ask the client to cache it, so the NEXT click gets the real link with its
    -- bonus ids rather than the constructed stub.
    pcall(function()
        if C_Item and C_Item.RequestLoadItemDataByID then
            C_Item.RequestLoadItemDataByID(itemId)
        end
    end)
end

-- An enchant is not an item, so it gets an enchant hyperlink. The client
-- expands it into the enchant's own tooltip in chat exactly like an item link.
function Details.MakeEnchantLinkable(row, enchantId, name)
    local id = tonumber(enchantId)
    if not row or not id or id <= 0 then return end
    row:EnableMouse(true)
    row:SetScript("OnMouseUp", function()
        pcall(function()
            local link = string.format("|cffffd000|Henchant:%d|h[%s]|h|r", id, tostring(name or "Enchant"))
            if ChatEdit_InsertLink then ChatEdit_InsertLink(link) end
        end)
    end)
end

local function fs(parent, text, size, colour, bag)
    local t = parent:CreateFontString(nil, "OVERLAY")
    add(bag, t)
    Theme:SetFont(t, size or 11, colour or "text_primary")
    t:SetText(tostring(text or ""))
    return t
end

local function header(parent, text, y, bag)
    local h = fs(parent, text, 12, "gold", bag)
    h:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, y)
    return y - 20
end

-- === STATS, WITH BARS ====================================================

-- "+823" -> 823. The sign is decorative; murlok always publishes a positive
-- rating here.
local function ratingOf(v)
    local n = tostring(v or ""):match("(%d+)")
    return tonumber(n) or 0
end

function Details:Stats(parent, player, y, width, bag)
    local groups = list(player.stats)
    if #groups == 0 then return y end
    y = header(parent, "Stats", y, bag)

    for _, g in ipairs(groups) do
        local gname = str(g.group)
        if gname ~= "" then
            local gl = fs(parent, gname, 11, "text_secondary", bag)
            gl:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
            y = y - 16
        end

        local bars = list(g.bars)
        local maxRating = 0
        for _, b in ipairs(bars) do
            local r = ratingOf(b.value)
            if r > maxRating then maxRating = r end
        end

        for _, b in ipairs(bars) do
            local label = str(b.label)
            local value = str(b.value)
            local rating = ratingOf(value)

            local row = CreateFrame("Frame", nil, parent)
            add(bag, row)
            row:SetHeight(ROW_H)
            row:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, y)
            row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, y)

            -- The bar itself, behind the text so the numbers stay readable.
            local track = row:CreateTexture(nil, "BACKGROUND")
            add(bag, track)
            track:SetPoint("LEFT", row, "LEFT", 0, 0)
            track:SetPoint("RIGHT", row, "RIGHT", 0, 0)
            track:SetHeight(ROW_H - 4)
            track:SetColorTexture(1, 1, 1, 0.04)

            local fill = row:CreateTexture(nil, "ARTWORK")
            add(bag, fill)
            fill:SetPoint("LEFT", row, "LEFT", 0, 0)
            fill:SetHeight(ROW_H - 4)
            local frac = maxRating > 0 and (rating / maxRating) or 0
            local w = math.max(2, math.floor((int(width) - 24) * frac))
            fill:SetWidth(w)
            fill:SetColorTexture(0.95, 0.80, 0.25, 0.30)

            local lt = fs(row, label, 11, "text_primary", bag)
            lt:SetPoint("LEFT", row, "LEFT", 6, 0)
            local vt = fs(row, value, 11, "gold", bag)
            vt:SetPoint("RIGHT", row, "RIGHT", -6, 0)

            y = y - ROW_H - 2
        end

        local prio = list(g.priority)
        if #prio > 0 then
            local p = fs(parent, table.concat(prio, "  >  "), 10, "cyan", bag)
            p:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, y)
            y = y - 16
        end
        y = y - 6
    end
    return y - 4
end

-- === GEAR ================================================================

-- Track colours follow the game's own difficulty language rather than item
-- quality, because that is what the owner asked to see at a glance.
local TRACK_COLOUR = {
    ["Myth"] = "gold", ["Mythic"] = "gold", ["Mythic+"] = "gold",
    ["Hero"] = "cyan", ["Heroic"] = "cyan",
    ["Champion"] = "green", ["Veteran"] = "text_secondary",
    ["Adventurer"] = "text_dim", ["Explorer"] = "text_dim",
}

function Details:Gear(parent, player, y, width, bag)
    local slots = list(player.gear)
    if #slots == 0 then return y end
    y = header(parent, "Gear", y, bag)

    for _, slot in ipairs(slots) do
        local items = list(slot.items)
        local item = items[1]
        if type(item) == "table" then
            local row = CreateFrame("Frame", nil, parent)
            add(bag, row)
            row:SetHeight(ROW_H + 2)
            row:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
            row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, y)

            local itemId = int(item.itemId)
            local tex = row:CreateTexture(nil, "ARTWORK")
            add(bag, tex)
            tex:SetSize(ICON, ICON)
            tex:SetPoint("LEFT", row, "LEFT", 0, 0)
            local icon
            if itemId > 0 then pcall(function() icon = ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemId)) or (GetItemIcon and GetItemIcon(itemId))) end) end
            tex:SetTexture(icon or 134400)

            local sl = fs(row, str(slot.slot), 10, "text_dim", bag)
            sl:SetPoint("LEFT", tex, "RIGHT", 4, 0)
            sl:SetWidth(58)
            sl:SetJustifyH("LEFT")

            local nm = fs(row, str(item.name), 11, "text_primary", bag)
            local cr, cg, cb = Details.NameColour(itemId, item.quality)
            if cr then nm:SetTextColor(cr, cg, cb) end
            nm:SetPoint("LEFT", sl, "RIGHT", 2, 0)

            -- The two things the dock's tooltip could not show.
            local lvl = item.iLevel
            local track = str(item.nameDescription)
            if lvl or track ~= "" then
                local colour = TRACK_COLOUR[track] or "gold"
                local chip = fs(row, (lvl and tostring(lvl) or "") ..
                    (track ~= "" and ("  " .. track) or ""), 10, colour, bag)
                chip:SetPoint("RIGHT", row, "RIGHT", -2, 0)
                nm:SetPoint("RIGHT", chip, "LEFT", -6, 0)
            else
                nm:SetPoint("RIGHT", row, "RIGHT", -2, 0)
            end
            nm:SetJustifyH("LEFT")
            nm:SetWordWrap(false)

            if itemId > 0 then
                row:EnableMouse(true)
                row:SetScript("OnEnter", function(self_)
                    Details.ShowItemTooltip(self_, item)
                end)
                row:SetScript("OnLeave", function()
                    if GameTooltip then pcall(function() GameTooltip:Hide() end) end
                end)
                Details.MakeLinkable(row, itemId, item.name, item)
            end
            y = y - ROW_H - 4
        end
    end
    return y - 4
end

-- === SIMPLE LISTS ========================================================

function Details:NameList(parent, title, entries, y, bag)
    local l = list(entries)
    if #l == 0 then return y end
    y = header(parent, title, y, bag)
    for _, e in ipairs(l) do
        -- Enchants arrive as { slot, items[] }; gems and embellishments are
        -- flat item tables. One renderer, both shapes.
        local label, extra, src
        if type(e) == "table" and e.items then
            local first = list(e.items)[1]
            label = str(e.slot) .. ": " .. (first and str(first.name) or "-")
            src = first
            if type(src) == "table" then src.slot = e.slot end
        else
            label = str(e.name)
            extra = e.players and ("x" .. tostring(e.players)) or nil
            src = e
        end
        if label ~= "" then
            -- A ROW, not a bare fontstring: gems, embellishments and enchants
            -- must be shift-clickable too (owner, 2026-09-19), and only a frame
            -- can take a click.
            local row = CreateFrame("Frame", nil, parent)
            add(bag, row)
            row:SetHeight(17)
            row:SetPoint("TOPLEFT", parent, "TOPLEFT", 10, y)
            row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, y)

            -- Real icons (owner, 2026-09-19). Gems, embellishments and the
            -- enchants that ARE items (spellthreads and the like) have an
            -- itemId; the rest are pure enchants with no item behind them, so
            -- they get the neutral glyph rather than a wrong one.
            local iid0 = int(src and src.itemId)

            -- ENCHANTS ARE NOT ITEMS. murlok sends itemId 0 for anything that
            -- is a pure enchant, so there is no icon and nothing to link from
            -- the payload alone. aa/data/enchant_data.lua (generated from the
            -- client's own DB2) supplies the real name, and the id -- joined
            -- in from the gear rows -- supplies a working enchant link.
            --
            -- ICONS: honestly not available for modern enchants.
            -- spellitemenchantment.IconFileDataID is 0 for all of them, and
            -- they no longer carry an ENCHANT_ITEM spell effect to borrow a
            -- spell icon from (checked: 848 such pairs exist, none current).
            -- So a pure enchant keeps the neutral glyph rather than a wrong
            -- one; gems, embellishments and item-based enchants (spellthreads)
            -- get their real icon below.
            local eid = src and tonumber(src.enchantId)
            if eid and AA.EnchantData and AA.EnchantData.Lookup then
                local enm, eicon = AA.EnchantData.Lookup(eid)
                if enm and enm ~= "" then
                    label = str(src.slot or "") ~= "" and (str(src.slot) .. ": " .. enm) or enm
                end
                if eicon and eicon > 0 then src = src or {}; src._icon = eicon end
            end

            local ic = row:CreateTexture(nil, "ARTWORK")
            add(bag, ic)
            ic:SetSize(14, 14)
            ic:SetPoint("LEFT", row, "LEFT", 0, 0)
            ic:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            local icon = src and src._icon
            if not icon and iid0 > 0 then pcall(function() icon = ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(iid0)) or (GetItemIcon and GetItemIcon(iid0))) end) end
            ic:SetTexture(icon or 134400)

            local t = fs(row, label, 11, "text_primary", bag)
            t:SetPoint("LEFT", ic, "RIGHT", 5, 0)
            local cr, cg, cb = Details.NameColour(int(src and src.itemId), src and src.quality)
            if cr then t:SetTextColor(cr, cg, cb) end
            if extra then
                local x = fs(row, extra, 10, "text_dim", bag)
                x:SetPoint("RIGHT", row, "RIGHT", 0, 0)
            end

            if src then
                local iid = int(src.itemId)
                if iid > 0 then
                    Details.MakeLinkable(row, iid, src.name, src)
                    row:SetScript("OnEnter", function(self_) Details.ShowItemTooltip(self_, src) end)
                    row:SetScript("OnLeave", function()
                        if GameTooltip then pcall(function() GameTooltip:Hide() end) end
                    end)
                elseif src.enchantId then
                    -- Hover was doing nothing for enchants: only item rows got
                    -- an OnEnter. SetHyperlink on an enchant link is what the
                    -- client itself uses for these.
                    local elink = string.format("|cffffd000|Henchant:%d|h[%s]|h|r",
                        tonumber(src.enchantId), tostring(src.name or label))
                    row:SetScript("OnEnter", function(self_)
                        pcall(function()
                            GameTooltip:SetOwner(self_, "ANCHOR_RIGHT")
                            if not pcall(function() GameTooltip:SetHyperlink(elink) end) then
                                GameTooltip:AddLine(tostring(src.name or label))
                            end
                            GameTooltip:AddLine(" ")
                            GameTooltip:AddLine("Shift-click to link", 0.5, 0.5, 0.5)
                            GameTooltip:Show()
                        end)
                    end)
                    row:SetScript("OnLeave", function()
                        if GameTooltip then pcall(function() GameTooltip:Hide() end) end
                    end)
                    -- Most enchants are NOT items (itemId 0), so they link as
                    -- an enchant hyperlink instead -- the client renders it the
                    -- same way in chat.
                    Details.MakeEnchantLinkable(row, src.enchantId, src.name or label)
                end
            end
            y = y - 16
        end
    end
    return y - 6
end

-- Enchant rows joined to the gear's own enchantment ids, by slot.
function Details:_enchantsWithIds(player)
    local bySlot = {}
    for _, g in ipairs(list(player.gear)) do
        local item = list(g.items)[1]
        for _, e in ipairs(list(item and item.enchantments)) do
            local id = tonumber(e.id)
            if id and id > 0 then
                bySlot[str(g.slot):lower()] = id
                break
            end
        end
    end
    local out = {}
    for _, grp in ipairs(list(player.enchantments)) do
        local first = list(grp.items)[1]
        local id = bySlot[str(grp.slot):lower()]
        out[#out + 1] = {
            slot = grp.slot,
            items = { first and {
                name = first.name, itemId = first.itemId, quality = first.quality,
                tags = first.tags, enchantId = id,
            } or nil },
        }
    end
    return out
end

-- THE EMBELLISHMENT'S itemId IS THE ITEM IT IS ON, not the embellishment.
-- MEASURED: "Arcanoweave Lining" carries 244582, which is the player's
-- "Farstrider's Reinforced Faulds". The owner saw the host item's tooltip and
-- reported it, rightly -- the row was showing a real tooltip for the wrong
-- thing.
--
-- murlok publishes no id for the embellishment itself, so there is nothing to
-- link it to. The row therefore names the embellishment and says which piece
-- carries it, and the icon/tooltip belong to that piece, which the label now
-- makes explicit instead of implying.
function Details:_embellishments(player)
    local byId = {}
    for _, g in ipairs(list(player.gear)) do
        for _, it in ipairs(list(g.items)) do
            local id = int(it.itemId)
            if id > 0 and not byId[id] then byId[id] = str(it.name) end
        end
    end
    local out = {}
    for _, e in ipairs(list(player.embellishments)) do
        local host = byId[int(e.itemId)]
        -- THE EMBELLISHMENT'S OWN ITEM, found by name. murlok's itemId here is
        -- the GEAR it sits on, so using it gave a real tooltip for the wrong
        -- thing. aa/data/item_names.lua resolves the actual item, which is what
        -- makes the tooltip, the chat link and the AH search correct.
        local ownId = AA.ItemNames and AA.ItemNames.Lookup and AA.ItemNames.Lookup(e.name)
        out[#out + 1] = {
            name = str(e.name) .. (host and ("   (on " .. host .. ")") or ""),
            itemId = ownId or 0,
            quality = e.quality, tags = e.tags, players = e.players,
            _hostName = host,
        }
    end
    return out
end

-- === THE WHOLE COLUMN ====================================================

function Details:Paint(parent, player, build, width, bag)
    local y = -4

    -- Identity line: realm, race, hero tree and rating are all on the wire and
    -- none of them appear in the dock.
    local bits = {}
    for _, k in ipairs({ "realm", "region", "race", "heroTree" }) do
        local v = str(player[k])
        if v ~= "" then bits[#bits + 1] = v end
    end
    if player.ilvl then bits[#bits + 1] = tostring(player.ilvl) .. " ilvl" end
    if player.score then bits[#bits + 1] = tostring(player.score) .. " score" end
    if player.ratingMM then bits[#bits + 1] = tostring(player.ratingMM) .. " mmr" end
    if #bits > 0 then
        local t = fs(parent, table.concat(bits, "  |  "), 10, "text_secondary", bag)
        t:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, y)
        y = y - 20
    end

    y = self:Stats(parent, player, y, width, bag)
    y = self:Gear(parent, player, y, width, bag)
    -- The Enchants list carries itemId 0 (an enchant is not an item) and no
    -- id of its own -- but the GEAR rows do, per slot. Joining them by slot is
    -- what makes an enchant row linkable at all.
    y = self:NameList(parent, "Enchants", self:_enchantsWithIds(player), y, bag)
    y = self:NameList(parent, "Gems", player.gems, y, bag)
    y = self:NameList(parent, "Embellishments", self:_embellishments(player), y, bag)

    return -y + 10
end

return Details
