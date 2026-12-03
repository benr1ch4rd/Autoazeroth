-- aa/systems/consumables.lua -- AA.Consumables: what is this item, and which to use.
--
-- Spec: docs/superpowers/specs/2026-09-30-consumables-rest-design.md (C2, C3).
-- The catalogue is GENERATED from the client's own DB2s (tools/gen_consumables.py),
-- per flavour. reqFlavour falls back to the BASE (retail) file when a flavour has
-- none -- so a catalogue that is not for the running flavour is REFUSED, and the
-- runtime spell-name fallback (C3) carries on alone. Classic data never comes from
-- retail files (standing rule).
local Host, AA = ...
local LOG = "Consumables"

local Consumables = { _items = nil, _warned = false }

local HEALTH = { food = true, bandage = true, heal_potion = true }
local MANA = { drink = true, mana_potion = true }
-- Other kinds in the catalogue (rage_potion, energy_potion, free_action_potion,
-- swiftness_potion, invisibility_potion, protection_potion, restorative_potion,
-- buff_potion, elixir, flask) restore neither bar: Restores() answers nil for them.
local BY_SPELL_NAME = { Food = "food", Drink = "drink", Refreshment = "food+drink", ["First Aid"] = "bandage" }

function Consumables:Load(tbl)
    self._items = nil
    if type(tbl) ~= "table" or type(tbl.items) ~= "table" then return false end
    local mine = AA.Flavour and AA.Flavour.Get and AA.Flavour:Get() or nil
    if mine and tbl.flavour ~= mine then
        if not self._warned then
            self._warned = true
            AA.Log:Warn(LOG, "catalogue is for '%s', this client is '%s', so it was refused; "
                .. "using spell-name recognition only.", tostring(tbl.flavour), tostring(mine))
        end
        return false
    end
    self._items = tbl.items
    -- WoW: Forever only: the Well Fed auras that carry the XP bonus (generated,
    -- tools/gen_consumables.py well_fed_auras). Absent on other flavours.
    self._wellFed = type(tbl.wellFed) == "table" and tbl.wellFed or nil
    return true
end

-- The XP Well Fed aura ids, or nil when this flavour's catalogue has none.
function Consumables:WellFedIds()
    local t = self._wellFed
    if type(t) == "table" and #t > 0 then return t end
    return nil
end

-- The bag food whose meal applies an XP Well Fed (a catalogued `wrapper`), the
-- LEAST restoring first (then the lower level): every wrapper food gives the
-- same XP bonus, so the big ones are kept for health. bag, slot, itemID, row.
function Consumables:WellFedFood()
    local lvl = Consumables._level()
    local best
    for _, s in ipairs(Consumables._bags() or {}) do
        local row = self._items and self._items[s.itemID]
        if row and row.wrapper and (row.kind == "food" or row.kind == "food+drink")
           and (lvl == nil or (row.reqLevel or 0) <= lvl)
           and Consumables._usable(s.itemID, s.bag, s.slot) then
            local a, b = tonumber(row.amount) or math.huge, best and (tonumber(best.row.amount) or math.huge)
            if not best or a < b or (a == b and (row.reqLevel or 0) < (best.row.reqLevel or 0)) then
                best = { bag = s.bag, slot = s.slot, itemID = s.itemID, row = row }
            end
        end
    end
    if not best then return nil end
    return best.bag, best.slot, best.itemID, best.row
end

-- Seams (overridden by tools/test_consumables.lua).
function Consumables._itemSpell(itemId)
    local name, spellId
    pcall(function()
        local fn = (C_Item and C_Item.GetItemSpell) or GetItemSpell
        if fn then name, spellId = fn(itemId) end
    end)
    return AA.Unwrap and AA.Unwrap(name) or name, AA.UnwrapNum and AA.UnwrapNum(spellId) or spellId
end

function Consumables._level()
    local lv
    pcall(function() lv = UnitLevel("player") end)
    return AA.UnwrapNum and AA.UnwrapNum(lv) or tonumber(lv)
end

function Consumables._bags()
    local out = {}
    pcall(function()
        local C = C_Container
        for bag = 0, 4 do
            local n = C.GetContainerNumSlots(bag) or 0
            for slot = 1, n do
                local info = C.GetContainerItemInfo(bag, slot)
                if type(info) == "table" and info.itemID and not info.isLocked then
                    out[#out + 1] = { bag = bag, slot = slot, itemID = info.itemID }
                end
            end
        end
    end)
    return out
end

function Consumables._usable(itemId, bag, slot)
    local usable, ready = false, false
    pcall(function()
        local fn = (C_Item and C_Item.IsUsableItem) or IsUsableItem
        -- A nil is a question: IsUsableItem answers nil for an item whose data
        -- the client has not loaded yet, and that is not "cannot be used". Only
        -- a definite false refuses (the level is checked on the catalogue row).
        if fn then
            local u = fn(itemId)
            usable = u ~= false
        end
        local start, dur = C_Container.GetContainerItemCooldown(bag, slot)
        ready = (tonumber(start) or 0) == 0 or (tonumber(dur) or 0) == 0
    end)
    return usable and ready
end

function Consumables:Entry(itemId)
    local row = self._items and self._items[itemId]
    if row then return row end
    local name, spellId = Consumables._itemSpell(itemId)
    local kind = type(name) == "string" and BY_SPELL_NAME[name] or nil
    if kind then return { kind = kind, spell = spellId, reqLevel = 0, ilvl = 0 } end
    return nil
end

function Consumables:Kind(itemId)
    local e = self:Entry(itemId)
    return e and e.kind or nil
end

function Consumables:Restores(itemId)
    local k = self:Kind(itemId)
    if not k then return nil end
    if k == "food+drink" or k == "rejuv_potion" then return "both" end
    if HEALTH[k] then return "health" end
    if MANA[k] then return "mana" end
    return nil
end

-- Rank: conjured first; then higher amount when BOTH are known; else higher
-- reqLevel; then higher ilvl. True when a beats b.
local function better(a, b)
    if (a.conjured and true or false) ~= (b.conjured and true or false) then return a.conjured and true or false end
    if a.amount and b.amount and a.amount ~= b.amount then return a.amount > b.amount end
    if (a.reqLevel or 0) ~= (b.reqLevel or 0) then return (a.reqLevel or 0) > (b.reqLevel or 0) end
    return (a.ilvl or 0) > (b.ilvl or 0)
end

function Consumables:Best(kinds)
    local lvl = Consumables._level()
    local best
    for _, s in ipairs(Consumables._bags() or {}) do
        local row = self:Entry(s.itemID)
        if row and kinds[row.kind]
           and (lvl == nil or (row.reqLevel or 0) <= lvl)
           and Consumables._usable(s.itemID, s.bag, s.slot) then
            if not best or better(row, best.row) then
                best = { bag = s.bag, slot = s.slot, itemID = s.itemID, row = row }
            end
        end
    end
    if not best then return nil end
    return best.bag, best.slot, best.itemID, best.row
end

-- WHY Best(kinds) FOUND NOTHING, in words, for a tester's log (issue #41: the
-- character sat to rest and ate nothing, and the log said nothing). Reads the
-- bags the way Best does and names what it passed over. Pure of side effects.
function Consumables:Why(kinds, label)
    label = label or "item"
    local lvl = Consumables._level()
    local bags = Consumables._bags() or {}
    if #bags == 0 then
        return "the bags read empty (or could not be read), so there is no " .. label .. " to use"
    end
    local held, high, locked = 0, {}, 0
    for _, s in ipairs(bags) do
        local row = self:Entry(s.itemID)
        if row and kinds[row.kind] then
            held = held + 1
            if lvl ~= nil and (row.reqLevel or 0) > lvl then
                high[#high + 1] = ("%s needs level %d"):format(tostring(row.name or s.itemID), row.reqLevel)
            elseif not Consumables._usable(s.itemID, s.bag, s.slot) then
                locked = locked + 1
            end
        end
    end
    if held == 0 then
        return ("no " .. label .. " in the bags (%d items read, none in the catalogue as one)"):format(#bags)
    end
    local parts = {}
    if #high > 0 then parts[#parts + 1] = table.concat(high, ", ") .. " (you are level " .. tostring(lvl) .. ")" end
    if locked > 0 then parts[#parts + 1] = locked .. " not usable right now (cooldown or not ready)" end
    if #parts == 0 then return ("%d %s item(s) held but none was chosen"):format(held, label) end
    return ("no " .. label .. " that this character can use now: ") .. table.concat(parts, "; ")
end

-- === POTIONS: THE COOLDOWN READ STRICTLY, AND THE SMALLEST THAT WILL DO ===
--
-- Owner, 2026-10-15: "we should be using mana potions if mana is low, health
-- potions if health is low". Potions share one cooldown on classic (heal,
-- mana, rage); Healthstones, mana gems and Thistle Tea keep their own. The
-- client reports whichever applies on the item's own slot, so the slot's
-- cooldown is the one read here -- STRICTLY: _usable above calls a nil start
-- "ready"; for a potion a nil is a question and the answer is "not now".
-- TRUE ready / FALSE cooling / NIL unreadable.
-- The 3rd return `enable` (LIVE Forever 2026-12-01: "0/0/1" ready, "95840.2/120/1"
-- cooling): 0 or false means the cooldown is pending until combat ends -- NOT
-- ready even with start 0. Any other type is unreadable (nil).
function Consumables._cooldown(bag, slot)
    local out
    pcall(function()
        local start, dur, en = C_Container.GetContainerItemCooldown(bag, slot)
        start = AA.UnwrapNum and AA.UnwrapNum(start) or tonumber(start)
        dur = AA.UnwrapNum and AA.UnwrapNum(dur) or tonumber(dur)
        if AA.Unwrap then en = AA.Unwrap(en) end
        if type(start) ~= "number" or type(dur) ~= "number" then return end
        if type(en) ~= "number" and type(en) ~= "boolean" then return end
        if en == 0 or en == false then out = false return end
        out = (start == 0 or dur == 0)
    end)
    return out
end

-- Every item of these kinds that can be used RIGHT NOW (level, usable, its
-- cooldown readably ready), one entry per item id. opts.conjured = false
-- leaves conjured items (Healthstones, mana gems) out; true keeps only them.
-- `bags` (optional): a Consumables._bags() list the caller already read this
-- tick, so several kinds share one scan.
function Consumables:Candidates(kinds, opts, bags)
    opts = opts or {}
    local lvl = Consumables._level()
    local out, seen = {}, {}
    for _, s in ipairs(bags or Consumables._bags() or {}) do
        local row = self:Entry(s.itemID)
        if row and kinds[row.kind] and not seen[s.itemID]
           and (opts.conjured == nil or (row.conjured and true or false) == opts.conjured)
           and (lvl == nil or (row.reqLevel or 0) <= lvl)
           and Consumables._usable(s.itemID, s.bag, s.slot)
           and Consumables._cooldown(s.bag, s.slot) == true then
            seen[s.itemID] = true
            out[#out + 1] = { bag = s.bag, slot = s.slot, itemID = s.itemID, row = row }
        end
    end
    return out
end

-- PURE. From Candidates(), the SMALLEST item whose amount covers `gap`; when
-- none covers it, the biggest there is. Keep the big ones for the big holes.
-- An unknown gap takes the smallest. Items without an amount come last.
function Consumables.PickFit(list, gap)
    if type(list) ~= "table" or #list == 0 then return nil end
    local fit, biggest, smallest, unknown
    for i = 1, #list do
        local c = list[i]
        local a = c.row and tonumber(c.row.amount)
        if a then
            if type(gap) == "number" and a >= gap and (not fit or a < tonumber(fit.row.amount)) then fit = c end
            if not biggest or a > tonumber(biggest.row.amount) then biggest = c end
            if not smallest or a < tonumber(smallest.row.amount) then smallest = c end
        else
            unknown = unknown or c
        end
    end
    if type(gap) ~= "number" then return smallest or unknown end
    return fit or biggest or unknown
end

-- Same protected call selling.lua:_sellSlot uses (UseContainerItem through Unlock).
function Consumables:Use(bag, slot)
    local ok, err = pcall(function()
        local fn = Host.C_Container and Host.C_Container.UseContainerItem
        if not fn then error("no C_Container.UseContainerItem", 0) end
        if type(Host.Unlock) ~= "function" then error("Host.Unlock unavailable", 0) end
        return Host.Unlock(fn, bag, slot)
    end)
    if not ok then AA.Log:Warn(LOG, "use failed at %d/%d: %s", bag, slot, tostring(err)) end
    return ok
end

AA.Consumables = Consumables
return Consumables
