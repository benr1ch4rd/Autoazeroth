-- aa/scripts/gear-codex/render.lua -- the six sections, in AA's own theme.
--
-- Everything is built from AA.Theme and AA.RowControls. NO ClassCodex media:
-- that addon is being uninstalled and its textures go with it.
--
-- Item icons and names come from the GAME CLIENT via the scraped itemId, not
-- from murlok's CDN -- which also gives us a live tooltip and a real ilvl,
-- neither of which murlok publishes. Measured live: GetItemInfo returns are
-- PLAIN, not secret, so they need no laundering.
--
-- THE `bag` ARGUMENT IS NOT OPTIONAL DECORATION. WoW frames cannot be
-- destroyed, only hidden, so the ONLY teardown available is "hide it and drop
-- the reference". Every renderer therefore takes an accumulator table and
-- appends every widget it creates to it; panel.lua's _draw hides and empties
-- that table before repainting. Without it a redraw stacks a second full set of
-- fontstrings and frames on top of the first, forever -- roughly 100
-- fontstrings and up to 90 unreleasable frames per dropdown change or hourly
-- tick. If you add a renderer here, it MUST take the bag and MUST use add().
--
-- DEFENCE AGAINST A WRONG-SHAPED BUILD. data.lua validates only that the
-- decoded response is a table, so any field below can be nil, a string, or a
-- number. A throw here escapes into an HTTP or C_Timer callback, which is
-- exactly the failure this plugin is forbidden to inflict on the active script
-- or the rotation. Hence list()/str()/joinList()/int() on every read.
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local Render = {}
GC.Render = Render

local Theme = AA.Theme
local RC = AA.RowControls
local ROW_H, ICON = 22, 18

local EMPTY = {}

-- A field that should be an array. Anything else becomes an empty list rather
-- than an "attempt to index/iterate" throw inside a callback.
local function list(v)
    if type(v) == "table" then return v end
    return EMPTY
end

local function str(v)
    if v == nil then return "" end
    if type(v) == "table" then return "?" end
    return tostring(v)
end

-- table.concat throws on a non-string element, so stringify first.
local function joinList(v, sep)
    local t = list(v)
    local out = {}
    for i = 1, #t do out[i] = str(t[i]) end
    return table.concat(out, sep)
end

local function int(v)
    return tonumber(v) or 0
end

local function add(bag, w)
    if bag then bag[#bag + 1] = w end
    return w
end

local function fs(parent, text, size, colour, bag)
    local f = parent:CreateFontString(nil, "OVERLAY")
    if Theme and Theme.SetFont then Theme:SetFont(f, size or 11, colour or "text_primary") end
    f:SetText(str(text))
    return add(bag, f)
end

-- FALLBACK ONLY colours, keyed by murlok's CSS word. Used ONLY when the
-- client has not cached the item yet (GetItemInfo returns nil) -- see
-- ItemRow below for why this table is not the primary source any more.
--
-- MEASURED (owner report, 2026-09-09): on murlok's SPEC pages this word is a
-- POPULARITY RANK, not item rarity -- the #1 pick is always "legendary", #2
-- "epic", #3-5 "common", regardless of the item's actual quality (item
-- 271483, a genuine epic, rendered legendary-orange because it was the #1
-- pick). On CHARACTER pages the word does appear to track real rarity, but
-- the SAME word carrying two different meanings on two page types is exactly
-- the kind of thing that rots silently if this table is trusted as ground
-- truth. Do not "simplify" ItemRow back to using this directly.
local QUALITY = {
    poor      = { 0.62, 0.62, 0.62 },
    common    = { 1.00, 1.00, 1.00 },
    uncommon  = { 0.12, 1.00, 0.00 },
    rare      = { 0.00, 0.44, 0.87 },
    epic      = { 0.64, 0.21, 0.93 },
    legendary = { 1.00, 0.50, 0.00 },
    artifact  = { 0.90, 0.80, 0.50 },
    heirloom  = { 0.00, 0.80, 1.00 },
}

-- Rarity colour for an item's name. The GAME CLIENT is authoritative here --
-- measured: GetItemInfo's returns are PLAIN, not secret values, so this
-- needs no laundering, same as the GetItemIcon call above it. murlok's own
-- quality WORD is the fallback for an item the client has not cached yet
-- (GetItemInfo returns nil until then), and a later redraw picks up the real
-- value once it is. ITEM_QUALITY_COLORS is Blizzard's own table so the
-- colours stay canonically correct rather than a hardcoded hex.
local function itemNameColor(itemId, wordQuality)
    if itemId and itemId > 0 then
        local ok, quality = pcall(function()
            local _, _, q = GetItemInfo(itemId)
            return q
        end)
        if ok and quality ~= nil then
            local c = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
            if c then return c.r, c.g, c.b end
        end
    end
    local q = QUALITY[str(wordQuality or "common"):lower()]
    if q then return q[1], q[2], q[3] end
    return nil
end

function Render:ItemRow(parent, item, yOff, width, bag)
    if type(item) ~= "table" then return yOff end

    local row = CreateFrame("Frame", nil, parent)
    add(bag, row)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, yOff)
    row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, yOff)

    local tex = row:CreateTexture(nil, "ARTWORK")
    add(bag, tex)
    tex:SetSize(ICON, ICON)
    tex:SetPoint("LEFT", row, "LEFT", 2, 0)
    -- itemId 0 is a name-only enchant: most enchants are not items, so there
    -- is nothing to look up and murlok itself shows a generic glyph.
    local itemId = int(item.itemId)
    if itemId > 0 then
        local icon
        pcall(function() icon = ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemId)) or (GetItemIcon and GetItemIcon(itemId))) end)
        tex:SetTexture(icon or 134400)
    else
        tex:SetTexture(134400)
    end

    local label = str(item.name)
    if label == "" then label = "?" end
    local name = fs(row, label, 11, nil, bag)
    name:SetPoint("LEFT", tex, "RIGHT", 5, 0)
    local nr, ng, nb = itemNameColor(itemId, item.quality)
    if nr then name:SetTextColor(nr, ng, nb) end

    -- Right-hand chip. Two mutually exclusive sources, in priority order:
    --
    -- 1. ENRICHED player rows carry the character API's real per-item values:
    --    `iLevel` is the UPGRADED, scaled level (measured: 315 where the
    --    base item is 219) and `nameDescription` is its difficulty line
    --    ("Mythic+"). These are absent -- never zero, never invented -- when
    --    the API did not resolve that player, so the `if` means "this data
    --    exists", not "this value is non-zero".
    -- 2. murlok's OWN player count, on aggregate rows. Never a percentage we
    --    computed: the displayed roster is not the aggregate denominator (a
    --    17-player roster was measured carrying a gear chip of 23).
    local right
    if item.iLevel then
        local chip = tostring(item.iLevel)
        local desc = str(item.nameDescription)
        if desc ~= "" then chip = chip .. " " .. desc end
        right = fs(row, chip, 10, "gold", bag)
        right:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    elseif item.players then
        right = fs(row, item.players, 10, "text_secondary", bag)
        right:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    end
    local tags = list(item.tags)
    if #tags > 0 then
        local tag = fs(row, joinList(tags, " "), 10, "cyan", bag)
        tag:SetPoint("RIGHT", right or row, right and "LEFT" or "RIGHT", -6, 0)
    end

    local avail = int(width) - ICON - 60
    if avail <= 0 then avail = 300 - ICON - 60 end
    if RC and RC.TruncateName then pcall(function() RC.TruncateName(name, label, avail) end) end

    if itemId > 0 then
        row:EnableMouse(true)
        -- The tooltip is built from the SCRAPE, not SetItemByID -- see
        -- details.lua's ShowItemTooltip for why the client's own tooltip cannot
        -- show the upgraded item level.
        row:SetScript("OnEnter", function(self)
            if GC.Details and GC.Details.ShowItemTooltip then
                GC.Details.ShowItemTooltip(self, item)
            end
        end)
        row:SetScript("OnLeave", function()
            if GameTooltip then pcall(function() GameTooltip:Hide() end) end
        end)
        -- Shift-click links it into chat (owner, 2026-09-18). Shared helper so
        -- the dock and the Details window behave identically.
        if GC.Details and GC.Details.MakeLinkable then
            GC.Details.MakeLinkable(row, itemId, item.name, item)
        end
    end
    return yOff - ROW_H
end

local function header(parent, text, yOff, bag)
    local h = (Theme and Theme.SectionHeader and Theme:SectionHeader(parent, str(text), "gold"))
        or fs(parent, text, 13, "gold")
    add(bag, h)
    h:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, yOff)
    return yOff - 20
end

-- Name + rank, and the player's OVERALL item level shown PROMINENTLY beside
-- it -- real, published data, and the owner specifically asked for it. Its
-- source depends on enrichment: the character API's own EquippedItemLevel
-- when that resolved, else the roster row's "317 ilvl" text. Both are
-- published values; neither is computed here. Per-item levels live on the
-- gear rows themselves, and only for enriched players -- see Render:Gear.
function Render:PlayerHeader(parent, player, yOff, bag)
    if type(player) ~= "table" then return yOff end
    local label = "#" .. tostring(player.rank or "?") .. " " .. str(player.name or "?")
    local h = fs(parent, label, 14, "gold", bag)
    h:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, yOff)
    if player.ilvl ~= nil then
        local ilvl = fs(parent, "ilvl " .. tostring(player.ilvl), 14, "text_primary", bag)
        ilvl:SetPoint("LEFT", h, "RIGHT", 10, 0)
    end
    return yOff - 22
end

function Render:Stats(parent, player, yOff, bag)
    yOff = header(parent, "Stat Priority", yOff, bag)
    for _, g in ipairs(list(player and player.stats)) do
        if type(g) == "table" then
            local t = fs(parent, g.group, 11, "text_secondary", bag)
            t:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, yOff)
            yOff = yOff - 16
            local line = fs(parent, joinList(g.priority, "  >  "), 12, nil, bag)
            line:SetPoint("TOPLEFT", parent, "TOPLEFT", 10, yOff)
            yOff = yOff - 20
        end
    end
    return yOff - 6
end

-- TALENTS RENDER AS THE SELECTED PLAYER'S OWN PICKS, NAME-ONLY.
--
-- A previous change rendered a "[Click to copy]" import string sourced from
-- aa/systems/talent_builds.lua. That is now WRONG under a per-player view:
-- those 388 strings are a GENERIC build for the spec (the same one every
-- rotation's Build tab offers), not this particular player's actual talents,
-- and showing them here would misrepresent murlok's per-player data as if it
-- were this player's own pick. Owner (2026-09-09): "why are you mentioning
-- u.gg for talents?" -- same objection: a generic spec build standing in for
-- a specific player's choices. AA.TalentBuilds is no longer read here at all.
--
-- What we DO have is the player's own `talents` table -- class/spec/hero
-- node lists, each entry carrying `name` (and often `rank`) -- and that is
-- what renders: a compact grouped text list, names only, no player counts
-- (a per-player page has none of those to show).
--
-- FOLLOW-UP (deliberate, not an oversight): a richer talent-TREE view with
-- node highlighting is still on the list; this text list is the interim
-- per-player rendering until that lands.
local function noTalentData(parent, yOff, bag)
    local t = fs(parent, "No talent data for this player.", 11, "text_secondary", bag)
    t:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, yOff)
    return yOff - 20
end

local function talentGroup(parent, title, nodes, yOff, bag)
    nodes = list(nodes)
    if #nodes == 0 then return yOff end
    local t = fs(parent, title, 11, "text_secondary", bag)
    t:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, yOff)
    yOff = yOff - 16
    for i = 1, #nodes do
        local n = nodes[i]
        if type(n) == "table" then
            local label = str(n.name)
            if label == "" then label = "?" end
            local rank = int(n.rank)
            if rank > 1 then label = label .. " (" .. tostring(rank) .. ")" end
            local line = fs(parent, label, 11, nil, bag)
            line:SetPoint("TOPLEFT", parent, "TOPLEFT", 10, yOff)
            yOff = yOff - 15
        end
    end
    return yOff - 4
end

-- `player` is the SELECTED player's own entry (never the aggregate -- that
-- view no longer exists). Missing/empty talents says so plainly rather than
-- rendering an empty box.
function Render:Talents(parent, player, yOff, bag)
    yOff = header(parent, "Talents", yOff, bag)

    local talents = (type(player) == "table") and player.talents or nil
    if type(talents) ~= "table" then
        return noTalentData(parent, yOff, bag)
    end

    local before = yOff
    yOff = talentGroup(parent, "Class", talents.class, yOff, bag)
    yOff = talentGroup(parent, "Spec", talents.spec, yOff, bag)
    yOff = talentGroup(parent, "Hero", talents.hero, yOff, bag)
    if yOff == before then
        return noTalentData(parent, yOff, bag)
    end
    return yOff - 2
end

-- Body ONLY -- no header, so Gear can insert its base-version note between
-- the header and the slot rows. A slot's `items` list carries EVERY item in
-- it, not a fixed count: one for most slots, two for Rings and Trinkets
-- (their actual pair) -- never assume one and never cap it.
local function slotBody(self, parent, groups, yOff, width, bag)
    for _, g in ipairs(list(groups)) do
        if type(g) == "table" then
            local t = fs(parent, g.slot, 11, "text_secondary", bag)
            t:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, yOff)
            yOff = yOff - 16
            for _, item in ipairs(list(g.items)) do
                yOff = self:ItemRow(parent, item, yOff, width, bag)
            end
            yOff = yOff - 4
        end
    end
    return yOff
end

-- PRECISION NOTE (owner-facing honesty signal), and it differs per player.
--
-- ENRICHED: the character API resolved this player, so each row's chip is
-- their REAL upgraded item level and difficulty rank. The tooltip is still
-- built from a bare itemId and so still renders the base version -- murlok
-- publishes no bonus IDs at all (0 of 22 sampled wowhead hrefs carried a
-- parameter) -- so the note narrows to that one caveat instead of claiming
-- we have no per-item levels when we plainly do.
--
-- NOT ENRICHED: murlok's HTML alone carries no per-item ilvl, so there is no
-- chip and the original disclaimer stands in full. Measured: the API resolves
-- only a minority of roster players (6 of 30 across one spec's six content
-- pages), so this is the common case, not the edge case.
function Render:Gear(parent, player, yOff, width, bag)
    yOff = header(parent, "Gear", yOff, bag)
    local enriched = (type(player) == "table") and player.enriched and true or false
    local note = fs(parent,
        enriched
            and "Item levels are this player's own; tooltips show the base item (no bonus IDs published)."
            or "Item level shown is the base item; murlok does not publish per-item upgrade levels.",
        10, "text_secondary", bag)
    note:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, yOff)
    yOff = yOff - 14
    return slotBody(self, parent, player and player.gear, yOff, width, bag)
end

function Render:Enchants(parent, player, yOff, width, bag)
    yOff = header(parent, "Enchants", yOff, bag)
    return slotBody(self, parent, player and player.enchantments, yOff, width, bag)
end

function Render:Embellishments(parent, player, yOff, width, bag)
    yOff = header(parent, "Embellishments", yOff, bag)
    for _, item in ipairs(list(player and player.embellishments)) do
        yOff = self:ItemRow(parent, item, yOff, width, bag)
    end
    return yOff - 6
end

function Render:Gems(parent, player, yOff, width, bag)
    yOff = header(parent, "Gems", yOff, bag)
    for _, item in ipairs(list(player and player.gems)) do
        yOff = self:ItemRow(parent, item, yOff, width, bag)
    end
    return yOff - 6
end

function Render:Roster(parent, build, yOff, bag)
    -- Sample size is shown because it varies enormously -- 50 players for a
    -- popular spec, 2 for warrior/protection/solo. A list derived from two
    -- players is not the claim a list from fifty is, and hiding that would
    -- present them as equally authoritative.
    local n = int(build.rosterCount)
    yOff = header(parent, "Top Players (" .. tostring(n) .. ")", yOff, bag)
    for i, r in ipairs(list(build.roster)) do
        if i > 5 then break end
        if type(r) == "table" then
            local line = fs(parent, joinList(r.fields, "  "), 10, "text_secondary", bag)
            line:SetPoint("TOPLEFT", parent, "TOPLEFT", 6, yOff)
            yOff = yOff - 15
        end
    end
    return yOff - 6
end
