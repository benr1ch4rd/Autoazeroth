-- aa/systems/vendor_items.lua -- AA.VendorItems: which NPCs sell the things the
-- bot buys (ammo, food and drink, reagents, bags, quivers, consumables), as
-- CLAIMS. Data: aa/data/classic_beta/vendor_items.lua (ids only), derived from
-- the ForeverVendors addon; owner approved 2026-11-08 (CBAPI-23 addendum).
-- classic_beta ONLY: on any other flavour every answer is empty and no data
-- file is touched.
--
-- CLAIMS, NOT FACTS. A seller listed here has not been seen selling the item.
-- A merchant WINDOW is the check: NoteWindow(npcId, itemIds) demotes every
-- (item, npc) pair the claim table makes for that npc and the window lacks, and
-- the demotion is kept across sessions. Only a window that was read in full
-- demotes (a nil is a question: an unread link never counts as "not sold").
--
-- LAZY: the data file loads on first use, through Host:Require, once.
-- Unknown or unreadable asks answer an EMPTY list, never false.
-- Positions come from AA.ServiceClaims: Candidates joins the two.
-- Runs offline: tools/test_vendor_items.lua.
local Host, AA = ...

local VI = {
    name = "VendorItems",
    FLAVOUR = "classic_beta",
    STATE = "vendor_items",
    _loaded = nil,       -- nil = not tried, false = tried and failed, true = loaded
    _demoted = {},       -- [itemId] = { [npcId] = 1 }
}
AA.VendorItems = VI

local LOG = "VendorItems"
local function logf(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then L[level](L, LOG, fmt, ...) end
end

function VI:Wanted()
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    return flavour == VI.FLAVOUR
end

function VI:_data()
    if self._loaded == nil then
        self._loaded = false
        if self:Wanted() then
            local path = (AA.ROOT or "") .. "aa/data/" .. VI.FLAVOUR .. "/vendor_items.lua"
            local ok = pcall(function() return Host:Require(path, AA) end)
            if ok and type(AA.VendorItemsData) == "table" then
                self._loaded = true
                self:_load()
            end
        end
    end
    return self._loaded and AA.VendorItemsData or nil
end

function VI:Enabled() return self:Wanted() and self:_data() ~= nil end

-- The category of an item ("ammo", "food_drink", ...), or nil when unknown.
function VI:CategoryOf(itemId)
    local D = self:_data()
    return D and D.category and D.category[tonumber(itemId)] or nil
end

local function isDemoted(self, itemId, npcId)
    local d = self._demoted[itemId]
    return d ~= nil and d[npcId] ~= nil
end

-- Claimed sellers of one item, demoted pairs left out. {} when unknown.
function VI:SellersOfItem(itemId)
    local out = {}
    local D = self:_data()
    local id = tonumber(itemId)
    local row = D and id and D.items and D.items[id]
    if type(row) ~= "table" then return out end
    for i = 1, #row do
        if not isDemoted(self, id, row[i]) then out[#out + 1] = row[i] end
    end
    return out
end

-- Every claimed seller of any item of a category (ammo, food_drink, reagent,
-- bag, quiver, consumable_other), sorted, each once. {} when unknown.
function VI:SellersOfCategory(cat)
    local out = {}
    local D = self:_data()
    if not (D and type(cat) == "string" and D.category and D.items) then return out end
    local seen = {}
    for id, c in pairs(D.category) do
        if c == cat then
            local row = D.items[id]
            for i = 1, #(row or {}) do
                local n = row[i]
                if not seen[n] and not isDemoted(self, id, n) then
                    seen[n] = true
                    out[#out + 1] = n
                end
            end
        end
    end
    table.sort(out)
    return out
end

-- true when the seller has a vendor row in the service claims (can be walked
-- to), false when flagged unplaced, nil when we cannot say.
function VI:Placed(npcId)
    local D = self:_data()
    if not (D and D.unplaced) then return nil end
    for i = 1, #D.unplaced do if D.unplaced[i] == npcId then return false end end
    return true
end

-- The nearest vendor claims that sell something of `cat` (or the one item in
-- opts.item), best first. Same ctx and answer shape as
-- AA.ServiceClaims:Candidates("vendor", ctx); a vendor that is not a claimed
-- seller is passed over (counted in the second result). Empty when either side
-- is off.
function VI:Candidates(cat, ctx, opts)
    local SC = AA.ServiceClaims
    if not (self:Enabled() and SC and SC.Candidates and type(ctx) == "table") then return {}, 0 end
    local ids = {}
    local list = (opts and opts.item) and self:SellersOfItem(opts.item) or self:SellersOfCategory(cat)
    for i = 1, #list do ids[list[i]] = true end
    local inner = ctx.skip
    local c2 = {}
    for k, v in pairs(ctx) do c2[k] = v end
    c2.skip = function(rec, d)
        if not (rec and rec.id and ids[rec.id]) then return true end
        return inner and inner(rec, d) or false
    end
    return SC:Candidates("vendor", c2)
end

-- ----------------------------------------------------- demote from a window

-- Set of the item ids a merchant window lists, or nil when ANY line is
-- unreadable or the window is empty. Readers are injectable for tests.
function VI.ReadWindow(numFn, linkFn)
    numFn = numFn or GetMerchantNumItems
    linkFn = linkFn or GetMerchantItemLink
    if type(numFn) ~= "function" or type(linkFn) ~= "function" then return nil end
    local okN, n = pcall(numFn)
    if okN and AA.Unwrap then n = AA.Unwrap(n) end
    n = okN and tonumber(n) or nil
    if not n or n <= 0 then return nil end
    local ids = {}
    for i = 1, n do
        local okL, link = pcall(linkFn, i)
        if okL and AA.Unwrap then link = AA.Unwrap(link) end
        local id = okL and type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
        if not id then return nil end
        ids[id] = true
    end
    return ids
end

-- A merchant window for `npcId` listed exactly `ids` (a set). Every claimed
-- item of that npc missing from it is demoted. Returns how many pairs were.
function VI:NoteWindow(npcId, ids)
    local D = self:_data()
    npcId = tonumber(npcId)
    if not (D and npcId and npcId > 0 and type(ids) == "table" and next(ids) ~= nil) then return 0 end
    local n = 0
    for itemId, row in pairs(D.items or {}) do
        if not ids[itemId] and not isDemoted(self, itemId, npcId) then
            for i = 1, #row do
                if row[i] == npcId then
                    self._demoted[itemId] = self._demoted[itemId] or {}
                    self._demoted[itemId][npcId] = 1
                    n = n + 1
                    break
                end
            end
        end
    end
    if n > 0 then
        logf("Info", "npc %d does not sell %d item(s) the imported list says it does -- not offered for them again.", npcId, n)
        self:_save()
    end
    return n
end

-- Called from the merchant event handler (service_learn.lua OnMerchant).
function VI:OnMerchant(npcId)
    if not self:Enabled() then return 0 end
    local ids = VI.ReadWindow()
    if not ids then return 0 end
    return self:NoteWindow(npcId, ids)
end

-- ------------------------------------------------------------- persistence

function VI:_serialize()
    local NL = string.char(10)
    local out = { "-- aa user_npcs/_vendor_items.lua -- written by AA.VendorItems.",
                  "-- [itemId] = { npcId, ... } : pairs a merchant window did not show. Delete to forget.",
                  "return {" }
    local ks = {}
    for k in pairs(self._demoted) do ks[#ks + 1] = k end
    table.sort(ks)
    for _, k in ipairs(ks) do
        local ns = {}
        for n in pairs(self._demoted[k]) do ns[#ns + 1] = n end
        table.sort(ns)
        out[#out + 1] = ("  [%d]={%s},"):format(k, table.concat(ns, ","))
    end
    out[#out + 1] = "}"
    out[#out + 1] = ""
    return table.concat(out, NL)
end

function VI:_save()
    local NC = AA.NpcCapture
    if not (NC and NC.WriteAux) then return false end
    local ok = pcall(function() return NC:WriteAux(VI.STATE, self:_serialize()) end)
    return ok
end

function VI:_load()
    self._demoted = {}
    local NC = AA.NpcCapture
    if not (NC and NC.ReadAux) then return false end
    local ok, t = pcall(function() return NC:ReadAux(VI.STATE) end)
    if not (ok and type(t) == "table") then return false end
    for k, v in pairs(t) do
        if tonumber(k) and type(v) == "table" then
            for i = 1, #v do
                if tonumber(v[i]) then
                    self._demoted[tonumber(k)] = self._demoted[tonumber(k)] or {}
                    self._demoted[tonumber(k)][tonumber(v[i])] = 1
                end
            end
        end
    end
    return true
end

return VI
