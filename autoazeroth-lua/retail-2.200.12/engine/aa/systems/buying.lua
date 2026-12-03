-- aa/systems/buying.lua
-- Buy food, drink and ammo from a merchant that is already open.
--
-- === WHY THIS IS A SEPARATE FILE FROM selling.lua ========================
--
-- Same split, and the same reason, as destroying.lua: selling.lua must never
-- SPEND. A module called Selling that empties the character's purse is a lie,
-- and the one place in this project that parts with the player's money should be
-- the file named after doing it.
--
-- === MEASURED AT A REAL MERCHANT, 2026-09-28 =============================
--
-- Every number below came off a live merchant window in Dolanaar, not a wiki:
--
--   GetMerchantNumItems()           -> 14
--   GetMerchantItemLink(i)          -> a link; the id is item:(%d+)
--   C_MerchantFrame.GetItemInfo(i)  -> { name, price, stackCount, numAvailable,
--                                        isPurchasable, isUsable,
--                                        hasExtendedCost, isQuestStartItem }
--   GetMerchantItemInfo             -> DOES NOT EXIST on this build
--
-- THE PRICE IS FOR THE STACK, NOT THE ITEM, and that was proved by spending the
-- owner's money rather than assuming: Bean Soup read price=25 stackCount=5, and
-- BuyMerchantItem(1, 1) moved the bags 5 -> 6 and the purse 200 -> 195. So the
-- unit price is price/stackCount = 5, and BuyMerchantItem's second argument is a
-- COUNT OF ITEMS, not a count of stacks. Assuming otherwise overpays by 5x in
-- every affordability check, which on a levelling character is the difference
-- between buying food and buying nothing.
--
-- BuyMerchantItem is NOT in AA.Engine.protected (92 entries, no merchant calls)
-- and the BARE global works -- measured, the purchase above went through with no
-- Unlock. It is still judged by OUTCOME, because a refused protected call on
-- this build pcalls as ok=true and does nothing.
--
-- === WHAT COUNTS AS FOOD, DRINK AND AMMO =================================
--
-- Food and drink are class 0 / subclass 5, measured both in the bags and on the
-- merchant. That pair does NOT distinguish a drink from a steak -- see
-- aa/systems/resting.lua, which learns that by watching which bar moves.
--
-- Ammo is class 6 (Projectile); Rough Arrow 2512 read c6.2 on the owner's
-- hunter, whose Worn Shortbow 2504 reads c2.2.
--
-- === AMMO (rewritten for issue 20, 2026-11-06) ===========================
--
-- Tester, level 10 hunter at the Razor Hill Bowyer: "I was expecting it to
-- refill arrows (Sharp Arrow), I had 0. The bot interacted with him, nothing
-- happened, red text 'Internal bag error'. It does not recognise Sharp Arrows in
-- the bag, only Rough Arrows, even though I am level 10."
--
-- Three faults, one root: ammo was only ever whatever sat in the AMMO SLOT.
--   1. No ammo equipped (0 arrows, or Sharp Arrows in the bag that were never
--      put on) read as "nothing to restock": the hunter could never buy its first
--      stack, and bag ammo was invisible. Ammo is now counted across the slot and
--      EVERY bag and quiver, by ITEM CLASS 6 (Projectile) / SUBCLASS 2 (Arrow) or
--      3 (Bullet) from the client's own item info -- never by name.
--   2. The purchase was "the cheapest of the same subclass", i.e. Rough Arrow
--      forever. It is now the BEST ammo the character's level allows (item
--      required level <= UnitLevel) among what the merchant stocks and the
--      character can pay for, for the family the equipped RANGED WEAPON fires
--      (bow / crossbow -> arrows, gun -> bullets; the same mapping as
--      AutoGear.AmmoFamily, aa/systems/auto_gear.lua).
--   3. "Internal bag error" is the server refusing a purchase it cannot store.
--      The most likely trigger (UNVERIFIED live) is a COUNT ABOVE THE ITEM'S MAX
--      STACK: ammoKeep defaults to 500, a hunter at 3 arrows asked for 497 in one
--      BuyMerchantItem call and arrows stack to 200. One call is now at most ONE
--      STACK (the merchant's max stack, then the item's), at most what fits in
--      the free bag slots, and the next stack is a later tick. A refused purchase
--      is judged by the bags not changing (_settle) and is never re-asked.
--
-- An unreadable count is a question: a failed bag read or an item the client has
-- not cached yet makes the ammo state nil, and nil never sends us to town.
local Host, AA = ...

local Buying = { name = "Buying" }

-- Seconds. Defined here (not beside the visit bookkeeping) because EnsureAmmo
-- below reads it too.
local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return t
end

local LOG = "Buying"
local CFG = "buy."

-- Measured, and named so the measurement and the constant cannot drift.
local CLASS_CONSUMABLE   = 0
local SUBCLASS_FOOD_DRINK = 5
local CLASS_PROJECTILE   = 6

local DEF = {
    enabled   = true,
    foodKeep  = 20,    -- items, not stacks
    drinkKeep = 20,
    ammoKeep  = 500,
    -- Owner, 2026-10-20: "dont need to buy more food when weve only used 2. buy
    -- more food when only 3 left." A TRIP for food or drink is only wanted at
    -- or below this many; once at a merchant anyway we still top up to *Keep.
    foodLow   = 3,
    drinkLow  = 3,
    -- Issue 10 (owner, 2026-11-05): a hunter walked 545 yd to town for ONE arrow
    -- (349 of 350). A trip for ammo is only wanted at or below this share of
    -- ammoKeep; once at a merchant anyway we still top up to ammoKeep. 100 is
    -- the old behaviour (any shortfall sends us).
    ammoLowPct = 10,
    -- Never spend below this. A character with no money for a flight path is
    -- stranded, and food is not worth that.
    reserve   = 0,
    -- Healing potions (classic_beta, every class; 2026-11-09): hold this many, bought at a
    -- merchant we pass when there is money for them. 0 = off. Capped at POTION_MAX.
    potionKeep = 2,
    -- A trip is only wanted when there is at least this much to spend above the reserve
    -- (copper): a poor character does not walk for a potion it cannot pay for.
    potionMinCopper = 25,
    -- BAGS (2026-11-19): at a merchant that sells general-purpose bags, buy the best one the
    -- purse allows into an EMPTY bag slot. A character with no bags has 16 slots and the
    -- bot's own quest items fill them. Off = never.
    bags = true,
    -- At most this share of the purse above the reserve goes on one bag. 100: owner, 2026-11-19,
    -- "make this a priority ... when it is capable of buying bigger bags".
    bagBudgetPct = 100,
    -- Sell spare trade goods (cloth, ore, fish... never quest items, never the Never Sell
    -- list) to afford a bag the purse is just short of.
    bagSellSpares = true,
    -- Trade goods (cloth, leather, ore, herbs, fish) are crafting materials: OFF unless the owner
    -- switches it on (2026-11-19: the first version sold the character's leather and cloth).
    bagSellTradeGoods = false,
}

local function cfg(key)
    if not AA.Config then return DEF[key] end
    local v = AA.Config:Get(CFG .. key, DEF[key])
    if v == nil then return DEF[key] end
    return v
end
-- === MANA CASTERS DRINK FIRST (2026-11-21) ================================
--
-- Measured live on six caster/hybrid bots, levels 2-5: a priest with ~90c
-- bought 16 Tough Jerky and could then afford ONE water ("wanted drink ...
-- there is 4 to spend"). Casters barely eat (the priest ate once in an hour,
-- the mage never) and drink halves a rest. So for a class that lives on its
-- mana bar the purse goes on DRINK first, and the food it keeps is smaller.
-- Hunters use mana too but fight with a bow and eat for the pet: unchanged.
Buying.DRINK_FIRST_CLASS = { MAGE = true, PRIEST = true, WARLOCK = true,
                             DRUID = true, SHAMAN = true, PALADIN = true }
Buying.MANA_FOOD_KEEP = 5   -- food to keep for those classes when the user never set buy.foodKeep

-- The player's max mana: a number, or nil when it will not read (a question).
local function maxMana()
    if type(UnitPowerMax) ~= "function" then return nil end
    local ok, m = pcall(UnitPowerMax, "player", 0)
    if not ok then return nil end
    if AA.UnwrapNum then
        local okU, u = pcall(AA.UnwrapNum, m)
        m = okU and u or nil
    end
    return type(m) == "number" and m or nil
end

-- true / false, or nil when the bar cannot be read.
function Buying._manaUser()
    local m = maxMana()
    if m == nil then return nil end
    return m > 0
end

-- TRUE only when the bar DEFINITELY reads and the class is a caster/hybrid.
-- Anything unreadable is false here: today's order (food first) stands.
function Buying._drinkFirst()
    if Buying._manaUser() ~= true then return false end
    if type(UnitClass) ~= "function" then return false end
    local ok, _, token = pcall(UnitClass, "player")
    if not ok or type(token) ~= "string" then return false end
    local okL, hit = pcall(function() return Buying.DRINK_FIRST_CLASS[token:upper()] end)
    return (okL and hit) and true or false
end

local function num(key)
    -- A caster/hybrid who never stored buy.foodKeep keeps MANA_FOOD_KEEP food.
    if key == "foodKeep" and Buying._drinkFirst() then
        local stored
        if AA.Config and AA.Config.Get then
            pcall(function() stored = AA.Config:Get(CFG .. key, nil) end)
        end
        if tonumber(stored) == nil then return Buying.MANA_FOOD_KEEP end
    end
    -- food / drink / ammo to keep: a value the player never set reads the
    -- class suggestion (aa/systems/vendor_cfg.lua), not the global default.
    local VC = AA.VendorCfg
    if VC and VC.Keep and VC.GLOBAL_KEEP and VC.GLOBAL_KEEP[key] ~= nil then
        local okK, v = pcall(function() return VC:Keep(key) end)
        if okK and tonumber(v) then return tonumber(v) end
    end
    return tonumber(cfg(key)) or DEF[key]
end
-- Restocking food, drink and ammo is a classic-only feature (owner,
-- 2026-10-18). A client that says it is NOT classic never acts on a stale saved
-- "buy.enabled"; a missing/unreadable flavour is a question, not a no, so the
-- stored setting stands (tests and early boot have no AA.Flavour).
local function retailClient()
    local F = AA.Flavour
    if not (F and F.IsClassic) then return false end
    local ok, v = pcall(F.IsClassic, F)
    return ok and v == false
end
-- A DEFINITE classic client (retailClient is false for "cannot tell" too).
local function classicClient()
    local F = AA.Flavour
    if not (F and F.IsClassic) then return false end
    local ok, v = pcall(F.IsClassic, F)
    return ok and v == true
end

local function bool(key)
    if key == "enabled" and retailClient() then return false end
    local v = cfg(key)
    if v == nil then return DEF[key] and true or false end
    return v and true or false
end

-- === THE PURE CORE =======================================================

-- How many to buy, given what we have, what we want, and what one purchase
-- yields. Returns 0 when nothing is needed.
--
-- IN ITEMS, NOT STACKS, because BuyMerchantItem counts items -- measured.
-- Is a trip for this worth taking? Only when we are down to `low` or fewer.
function Buying._runningLow(have, low)
    have = tonumber(have)
    if have == nil then return false end
    return have <= (tonumber(low) or 0)
end

-- Is the ammo low enough to be worth a dedicated trip? have <= pct% of keep.
-- An unreadable count is not "low": a nil is a question, not a yes.
function Buying._ammoLow(have, keep, pct)
    have = tonumber(have)
    keep = tonumber(keep)
    if have == nil or keep == nil then return false end
    pct = tonumber(pct)
    if pct == nil then pct = DEF.ammoLowPct end
    if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end
    if have >= keep then return false end
    return have <= keep * pct / 100
end

function Buying._shortfall(have, keep)
    have = tonumber(have) or 0
    keep = tonumber(keep) or 0
    if have >= keep then return 0 end
    return keep - have
end

-- What we can afford, in items.
--
-- unitPrice is price/stackCount -- see the header. A zero or missing unit price
-- means we cannot reason about the cost, and the answer is 0 rather than "buy
-- everything": spending a purse on a misread price is not recoverable.
function Buying._affordable(money, unitPrice, reserve)
    money = tonumber(money) or 0
    unitPrice = tonumber(unitPrice) or 0
    reserve = tonumber(reserve) or 0
    if unitPrice <= 0 then return 0 end
    local spendable = money - reserve
    if spendable <= 0 then return 0 end
    return math.floor(spendable / unitPrice)
end

-- Pick the cheapest usable entry of a class from the merchant's stock.
--
-- CHEAPEST was the only rule until 2026-11-09. A levelling character is poor --
-- the owner's had 200 copper against a stock laddering 25 to 4000 -- so buying
-- the best thing outright would empty the purse. Food and drink are now picked
-- by Buying._bestFood below (the best the level allows WITHIN A BUDGET SHARE,
-- stepping down tiers); this stays as its fallback and as the 'cheapest' mode.
--
-- REFUSALS, each for its own reason:
--   hasExtendedCost  bought with tokens or currency, not money -- a different
--                    transaction, and BuyMerchantItem would not do what we mean
--   isPurchasable    the merchant says no
--   numAvailable 0   limited stock, none left (-1 means unlimited)
function Buying._cheapest(stock, classId, subclassId, wantSubclassMatch)
    if type(stock) ~= "table" then return nil end
    local best
    for i = 1, #stock do
        local e = stock[i]
        local classOk = (e.classId == classId)
        if classOk and wantSubclassMatch then
            classOk = (e.subclassId == subclassId)
        end
        if classOk and e.isPurchasable ~= false and not e.hasExtendedCost
            and (e.numAvailable == nil or e.numAvailable < 0 or e.numAvailable > 0) then
            local unit = Buying._unitPrice(e)
            if unit and unit > 0 and (not best or unit < best.unit) then
                best = { index = e.index, unit = unit, name = e.name, itemId = e.itemId,
                         maxStack = e.maxStack }
            end
        end
    end
    return best
end

-- === THE BEST FOOD THE LEVEL ALLOWS, WITHIN A BUDGET (2026-11-09) ========
--
-- Owner: buy the best food and drink the character can USE and AFFORD; "if the
-- budget does not allow the best, go down the tiers". The tiers are not a
-- hand-made table: they come from the client's own DB2 catalogue
-- (aa/data/classic_beta/consumables.lua, AA.ConsumablesData, generated by
-- tools/gen_consumables.py): each row's kind (food / drink / food+drink), the
-- amount it restores, its required level, and whether it is conjured.
--
-- An item the catalogue does not carry (fish, alcohol, holiday food: 81 of the
-- claimed food/drink ids) has an amount we cannot know, and a question is not
-- a ranking: it is never the 'best' pick. A conjured item is never bought.
Buying.FOOD_KINDS = {
    food  = { food = true, ["food+drink"] = true },
    drink = { drink = true, ["food+drink"] = true },
}
Buying.BUDGET_PCT_DEFAULT = 30

local function stockLeft(e)
    return e.numAvailable == nil or e.numAvailable < 0 or e.numAvailable > 0
end

-- Every stock entry this level may buy for `axis`, from the catalogue, ranked:
-- the most restored first, then the higher required level, then the cheaper,
-- then the lower id (only so a tie has one answer). The required level is the
-- item line's own (C_Item.GetItemInfo return 5) first, then the catalogue's;
-- an unreadable level is a question and so usable (Buying._usableAt).
function Buying._foodCandidates(stock, axis, level, catalogue)
    local out = {}
    local kinds = Buying.FOOD_KINDS[axis]
    if not kinds or type(stock) ~= "table" or type(catalogue) ~= "table" then return out end
    for i = 1, #stock do
        local e = stock[i]
        local row = type(e) == "table" and e.itemId and catalogue[e.itemId] or nil
        local amount = type(row) == "table" and tonumber(row.amount) or nil
        if amount and amount > 0 and kinds[row.kind] and not row.conjured
            and e.isPurchasable ~= false and not e.hasExtendedCost and stockLeft(e) then
            local req = tonumber(e.reqLevel)
            if req == nil then req = tonumber(row.reqLevel) end
            local unit = Buying._unitPrice(e)
            if unit and unit > 0 and Buying._usableAt(req, level) then
                out[#out + 1] = { index = e.index, unit = unit, name = e.name, itemId = e.itemId,
                                  maxStack = e.maxStack, reqLevel = req or 0, amount = amount }
            end
        end
    end
    table.sort(out, function(a, b)
        if a.amount ~= b.amount then return a.amount > b.amount end
        if a.reqLevel ~= b.reqLevel then return a.reqLevel > b.reqLevel end
        if a.unit ~= b.unit then return a.unit < b.unit end
        return (a.itemId or 0) < (b.itemId or 0)
    end)
    return out
end

-- The cheapest food (or drink) for `axis`: the cheapest catalogued candidate.
-- This is the 'cheapest' mode and the fallback of _bestFood.
--
-- AN AXIS IS ONLY EVER ANSWERED WITH THAT AXIS (review 2026-11-10). With a
-- catalogue and no candidate of the axis the answer is NOTHING: falling back to
-- _cheapest over class 0 / subclass 5 answered a drink shortfall at a bakery
-- with bread -- which never counts as drink, so the whole drink shortfall was
-- bought in bread on every visit. Only a flavour with NO catalogue (one combined
-- food/drink axis) keeps the old rule.
function Buying._cheapestFood(stock, axis, level, catalogue)
    local list = Buying._foodCandidates(stock, axis, level, catalogue)
    local best
    for i = 1, #list do
        if not best or list[i].unit < best.unit then best = list[i] end
    end
    if best then return best end
    if type(catalogue) == "table" and next(catalogue) ~= nil then return nil end
    return Buying._cheapest(stock, CLASS_CONSUMABLE, SUBCLASS_FOOD_DRINK, true)
end

-- Does this stock entry's catalogue row supply `axis` (a bought, flat-amount
-- food or drink)? The same rule _foodCandidates ranks by, without price/level.
local function rowSupplies(row, axis)
    local kinds = Buying.FOOD_KINDS[axis]
    if not kinds or type(row) ~= "table" then return false end
    local amount = tonumber(row.amount)
    return (amount and amount > 0 and kinds[row.kind] and not row.conjured) and true or false
end
Buying._rowSupplies = rowSupplies

local function catalogueItems()
    local C = AA.Consumables
    local items = C and C._items
    if type(items) == "table" and next(items) ~= nil then return items end
    return nil
end

-- A claims skip for a food_drink seller search narrowed to the short axes
-- (Wants' keys.axes): a seller is passed over unless it is claimed to sell a
-- catalogued item of one of them (AA.VendorItems:SellersOfItem). nil -- keep the
-- caller's own skip -- with no axes, a pet want, no catalogue or no per-item claims.
function Buying._axisSkip(VI, axes, inner)
    if type(axes) ~= "table" or next(axes) == nil or axes.pet then return nil end
    local cat = catalogueItems()
    if not (cat and VI and VI.SellersOfItem) then return nil end
    local ok = {}
    for id, row in pairs(cat) do
        if (axes.food and rowSupplies(row, "food")) or (axes.drink and rowSupplies(row, "drink")) then
            local okS, list = pcall(VI.SellersOfItem, VI, id)
            if okS and type(list) == "table" then
                for i = 1, #list do ok[list[i]] = true end
            end
        end
    end
    return function(rec, d)
        if not (rec and rec.id ~= nil and ok[rec.id]) then return true end
        return inner and inner(rec, d) or false
    end
end

-- PURE. The food (axis "food") or drink ("drink") to buy:
--   money    the purse at the first tick of this merchant visit (nil = unreadable)
--   reserve  never spend below this
--   short    how many items are wanted
--   pct      the budget, a share of (money - reserve), shared by food and drink
--   spent    what this visit has already committed to the other axis
-- The best ranked candidate whose unit price * short fits the budget left,
-- stepping down a tier at a time until one fits. When none fits, there is no
-- catalogued candidate, or the purse is unreadable (a question), it is the
-- cheapest (_cheapestFood), bought as before against the whole spendable purse:
-- never zero when the cheapest is affordable.
-- -> pick, how ("best" | "step" | "cheapest")
function Buying._bestFood(stock, axis, level, money, reserve, short, pct, catalogue, spent)
    local list = Buying._foodCandidates(stock, axis, level, catalogue)
    money, short = tonumber(money), tonumber(short)
    if money and short and short > 0 and #list > 0 then
        pct = tonumber(pct) or Buying.BUDGET_PCT_DEFAULT
        if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end
        local budget = (money - (tonumber(reserve) or 0)) * pct / 100 - (tonumber(spent) or 0)
        for i = 1, #list do
            if list[i].unit * short <= budget then
                return list[i], (list[i].amount == list[1].amount) and "best" or "step"
            end
        end
    end
    return Buying._cheapestFood(stock, axis, level, catalogue), "cheapest"
end

-- price is for stackCount items. Measured; see the header.
function Buying._unitPrice(e)
    if type(e) ~= "table" then return nil end
    local p, n = tonumber(e.price), tonumber(e.stackCount)
    if not p or p <= 0 then return nil end
    if not n or n <= 0 then n = 1 end
    return p / n
end

-- === AMMO: THE PURE CORE (issue 20) ======================================

Buying.SUB_ARROW, Buying.SUB_BULLET = 2, 3     -- ItemSubClass of class 6, classic
Buying.INV_AMMO, Buying.INV_RANGED = 0, 18     -- inventory slots (equipping.lua / town_stop.lua)
Buying.DEFAULT_MAX_STACK = 20                  -- when no max stack will read: food and drink stack 20

-- Is this item class/subclass ammunition? By the CLIENT'S item info, never a
-- name: Rough / Sharp / Razor / Jagged / Ice Threaded Arrow and every bullet.
function Buying._isAmmo(classId, subclassId)
    return classId == CLASS_PROJECTILE
        and (subclassId == Buying.SUB_ARROW or subclassId == Buying.SUB_BULLET)
end

-- Which ammo a ranged weapon fires (weapon class 2: sub 2 bow, 18 crossbow ->
-- arrows; sub 3 gun -> bullets; thrown 16 and wands 19 take none). Same mapping
-- as AutoGear.AmmoFamily (aa/systems/auto_gear.lua). nil = no ammo family.
function Buying._ammoSubFor(weaponClass, weaponSub)
    if weaponClass ~= 2 then return nil end
    if weaponSub == 2 or weaponSub == 18 then return Buying.SUB_ARROW end
    if weaponSub == 3 then return Buying.SUB_BULLET end
    return nil
end

-- May a level `level` character use an item needing `req`? An unreadable level
-- or requirement is a question, and a question is "usable" (never strand a
-- hunter without ammo over a failed read).
function Buying._usableAt(req, level)
    req, level = tonumber(req), tonumber(level)
    if req == nil or level == nil then return true end
    return req <= level
end

-- The best of `cands` ({ itemId, classId, subclassId, reqLevel, count, equipped })
-- for family `sub` at `level`: the highest required level the character may
-- use, then the larger stack, then the higher id. nil when none qualifies.
function Buying._bestAmmo(cands, sub, level)
    if type(cands) ~= "table" then return nil end
    local best
    for i = 1, #cands do
        local c = cands[i]
        if Buying._isAmmo(c.classId, c.subclassId) and c.subclassId == sub
            and Buying._usableAt(c.reqLevel, level) then
            local better = false
            if not best then
                better = true
            else
                local cr, br = tonumber(c.reqLevel) or 0, tonumber(best.reqLevel) or 0
                if cr ~= br then
                    better = cr > br
                else
                    local cc, bc = tonumber(c.count) or 0, tonumber(best.count) or 0
                    if cc ~= bc then better = cc > bc else better = (c.itemId or 0) > (best.itemId or 0) end
                end
            end
            if better then best = c end
        end
    end
    return best
end

-- How much usable ammo of family `sub` is held, slot and every bag together.
function Buying._totalAmmo(cands, sub, level)
    local n = 0
    if type(cands) ~= "table" then return 0 end
    for i = 1, #cands do
        local c = cands[i]
        if Buying._isAmmo(c.classId, c.subclassId) and c.subclassId == sub
            and Buying._usableAt(c.reqLevel, level) then
            n = n + (tonumber(c.count) or 0)
        end
    end
    return n
end

-- Should the best ammo be put into the ammo slot? `equipped` is the slot's
-- candidate (nil = empty), `best` from _bestAmmo.
function Buying._needsEquip(equipped, best)
    if type(best) ~= "table" or best.equipped then return false end
    if type(equipped) ~= "table" then return true end
    if equipped.itemId == best.itemId then return false end
    if equipped.subclassId ~= best.subclassId then return true end
    return (tonumber(best.reqLevel) or 0) > (tonumber(equipped.reqLevel) or 0)
end

-- The merchant's best ammo for `sub` at `level` that we can pay one of: highest
-- required level first, the cheaper on a tie. A pick, or nil.
function Buying._pickStocked(stock, sub, level, money, reserve)
    if type(stock) ~= "table" then return nil end
    local spendable = (tonumber(money) or 0) - (tonumber(reserve) or 0)
    local best
    for i = 1, #stock do
        local e = stock[i]
        if Buying._isAmmo(e.classId, e.subclassId) and e.subclassId == sub
            and e.isPurchasable ~= false and not e.hasExtendedCost
            and (e.numAvailable == nil or e.numAvailable < 0 or e.numAvailable > 0)
            and Buying._usableAt(e.reqLevel, level) then
            local unit = Buying._unitPrice(e)
            if unit and unit > 0 and unit <= spendable then
                local req = tonumber(e.reqLevel) or 0
                if not best or req > best.reqLevel or (req == best.reqLevel and unit < best.unit) then
                    best = { index = e.index, unit = unit, name = e.name, itemId = e.itemId,
                             maxStack = e.maxStack, reqLevel = req }
                end
            end
        end
    end
    return best
end

-- === THE BEST AMMO THE LEVEL ALLOWS, WITHIN A BUDGET (2026-11-10) ========
--
-- Owner, 2026-11-10: "ammo buying should work like the new best-food rule: buy
-- the BEST ammo within a BUDGET and within the character's LEVEL RANGE, stepping
-- down tiers when the budget does not allow the best." The ranking is the one
-- _pickStocked and _bestAmmo already use (the highest required level the
-- character may use, nothing invented: ammo has no catalogue of amounts); the
-- budget is the food rule's (Buying._bestFood): buy.budgetPct of the purse
-- above the reserve, shared with food and drink through the visit's commit.
--
-- Every stock line of family `sub` this level may buy, best first: the higher
-- required level, then the cheaper unit, then the lower id (only so a tie has
-- one answer). An unreadable level is usable (Buying._usableAt). No family
-- (nil) is a question and lists nothing: a bow user is never sold bullets.
function Buying._ammoCandidates(stock, sub, level)
    local out = {}
    if type(stock) ~= "table" or sub == nil then return out end
    for i = 1, #stock do
        local e = stock[i]
        if type(e) == "table" and Buying._isAmmo(e.classId, e.subclassId) and e.subclassId == sub
            and e.isPurchasable ~= false and not e.hasExtendedCost and stockLeft(e)
            and Buying._usableAt(e.reqLevel, level) then
            local unit = Buying._unitPrice(e)
            if unit and unit > 0 then
                out[#out + 1] = { index = e.index, unit = unit, name = e.name, itemId = e.itemId,
                                  maxStack = e.maxStack, reqLevel = tonumber(e.reqLevel) or 0,
                                  subclassId = e.subclassId }
            end
        end
    end
    table.sort(out, function(a, b)
        if a.reqLevel ~= b.reqLevel then return a.reqLevel > b.reqLevel end
        if a.unit ~= b.unit then return a.unit < b.unit end
        return (a.itemId or 0) < (b.itemId or 0)
    end)
    return out
end

-- PURE. The ammo to buy for family `sub`: the best candidate whose unit price *
-- short fits (money - reserve) * pct / 100 - spent, else the next tier down,
-- else the cheapest candidate (never zero when the cheapest is affordable).
-- An unreadable purse (money nil) is a question: today's pick (_pickStocked).
-- -> pick, how ("best" | "step" | "cheapest" | "today")
function Buying._bestAmmoBuy(stock, sub, level, money, reserve, short, pct, spent)
    money, short = tonumber(money), tonumber(short)
    if not money then return Buying._pickStocked(stock, sub, level, money, reserve), "today" end
    local list = Buying._ammoCandidates(stock, sub, level)
    if #list == 0 then return nil, "none" end
    if short and short > 0 then
        pct = tonumber(pct) or Buying.BUDGET_PCT_DEFAULT
        if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end
        local budget = (money - (tonumber(reserve) or 0)) * pct / 100 - (tonumber(spent) or 0)
        for i = 1, #list do
            if list[i].unit * short <= budget then
                return list[i], (i == 1) and "best" or "step"
            end
        end
    end
    local cheap = list[1]
    for i = 2, #list do if list[i].unit < cheap.unit then cheap = list[i] end end
    return cheap, "cheapest"
end

-- How many to ask ONE BuyMerchantItem call for. Never more than one stack (a
-- count above the max stack is what the server answers "Internal bag error" to),
-- never more than we want or can pay, and never more than the free bag slots
-- (or the room left in held partial stacks) take. 0 = do not call.
function Buying._buyQty(want, affordable, maxStack, freeSlots, held)
    local q = math.min(tonumber(want) or 0, tonumber(affordable) or 0)
    local stack = tonumber(maxStack)
    if not stack or stack < 1 then stack = Buying.DEFAULT_MAX_STACK end
    if q > stack then q = stack end
    local free = tonumber(freeSlots)
    if free ~= nil and free <= 0 then
        held = tonumber(held) or 0
        local room = 0
        if held > 0 and held % stack ~= 0 then room = stack - (held % stack) end
        if q > room then q = room end
    end
    q = math.floor(q)
    if q < 0 then q = 0 end
    return q
end

-- === THE LIVE LAYER ======================================================

local function unwrapNum(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end

-- name, classId, subclassId, requiredLevel (return 5), maxStack (return 8).
-- The last two are nil when they will not read; callers treat nil as a question.
local function itemFacts(id)
    local name, classId, subclassId, reqLevel, maxStack
    pcall(function()
        -- _G.GetItemInfo DOES NOT EXIST on this build -- only C_Item's. Measured.
        local get = GetItemInfo or (C_Item and C_Item.GetItemInfo)
        if not get then return end
        local r = { get(id) }
        name       = AA.Unwrap and AA.Unwrap(r[1]) or r[1]
        classId    = unwrapNum(r[12])
        subclassId = unwrapNum(r[13])
        reqLevel   = unwrapNum(r[5])
        maxStack   = unwrapNum(r[8])
    end)
    if type(name) ~= "string" then name = nil end
    return name, classId, subclassId, reqLevel, maxStack
end

-- The merchant's stock, normalised. Empty when no merchant is open.
function Buying:Stock()
    local out = {}
    local n = 0
    pcall(function() n = unwrapNum(GetMerchantNumItems and GetMerchantNumItems()) or 0 end)
    if n <= 0 then return out end
    local MF = C_MerchantFrame
    for i = 1, n do
        local e = { index = i }
        pcall(function()
            local link = GetMerchantItemLink and GetMerchantItemLink(i)
            link = AA.Unwrap and AA.Unwrap(link) or link
            if type(link) == "string" then
                e.itemId = tonumber(link:match("item:(%d+)"))
            end
        end)
        if e.itemId then
            e.name, e.classId, e.subclassId, e.reqLevel, e.itemStack = itemFacts(e.itemId)
            -- The MERCHANT's own max stack for the line when it answers; the item's
            -- otherwise. One BuyMerchantItem call never asks for more (issue 20).
            pcall(function()
                if GetMerchantItemMaxStack then
                    local m = unwrapNum(GetMerchantItemMaxStack(i))
                    if m and m >= 1 then e.maxStack = m end
                end
            end)
            e.maxStack = e.maxStack or e.itemStack
            pcall(function()
                if MF and MF.GetItemInfo then
                    local info = MF.GetItemInfo(i)
                    if type(info) == "table" then
                        e.price          = unwrapNum(info.price)
                        e.stackCount     = unwrapNum(info.stackCount)
                        e.numAvailable   = unwrapNum(info.numAvailable)
                        e.isPurchasable  = info.isPurchasable
                        e.hasExtendedCost = info.hasExtendedCost and true or false
                    end
                end
            end)
            out[#out + 1] = e
        end
    end
    return out
end

-- === WHICH MERCHANTS ACTUALLY SELL WHAT ==================================
--
-- Owner, 2026-09-28: "not all vendors sell food and drink, so we need to check
-- that before we commit to go to that vendor to buy food or drink lol".
--
-- Exactly right, and the gap was in the DECISION rather than the purchase:
-- Buying:Tick already copes with a merchant that stocks nothing we want (the
-- picker answers nil and nothing is bought). What it could not do was stop the
-- quest engine committing to the walk in the first place -- so a poison seller
-- or a reagent vendor would be walked to, bought nothing from, and walked to
-- again on the next stand-down.
--
-- There is no way to know a merchant's stock without opening it, so this is
-- LEARNED: every time a merchant frame is open its inventory is recorded
-- against its name, and after that the engine can ask whether any merchant we
-- have ever opened sells food, or sells the ammo we shoot.
--
-- Kept in config like Resting's consumable knowledge, and for the same reason:
-- the knowledge costs a walk to acquire and there is no reason to pay twice.
--
-- NAME, NOT ID. The merchant is identified by the name on its own frame, which
-- is readable on this build; a creature id is not, without a guid parse we do
-- not need. Two merchants sharing a name sell the same things in practice, and
-- being wrong about that costs one wasted walk -- the same cost as not knowing.
local function stockBook()
    if not AA.Config then return {} end
    local t
    pcall(function() t = AA.Config:Get(CFG .. "stock", nil) end)
    return type(t) == "table" and t or {}
end

-- What a merchant is worth walking to, as a set of plain keys: "food", and
-- "ammo:<subclass>" so a bow user is not sent to a bullet vendor.
function Buying:LearnStock(name, stock)
    if type(name) ~= "string" or name == "" then return nil end
    if type(stock) ~= "table" then return nil end
    local sells = {}
    for i = 1, #stock do
        local e = stock[i]
        if e.classId == CLASS_CONSUMABLE and e.subclassId == SUBCLASS_FOOD_DRINK then
            sells.food = true
        elseif e.classId == CLASS_PROJECTILE then
            sells["ammo:" .. tostring(e.subclassId)] = true
        end
    end
    -- BAGS: the cheapest general bag, in copper, so a trip can be made once it is affordable.
    for i = 1, #stock do
        local e = stock[i]
        if e.classId == Buying.BAG_CLASS and e.subclassId == Buying.BAG_GENERAL
            and e.isPurchasable ~= false and not e.hasExtendedCost then
            local u = Buying._unitPrice(e)
            if u and u > 0 and (not sells.bag or u < sells.bag) then sells.bag = u end
        end
    end
    do
        local pids = classicClient() and Buying._kindIds("heal_potion") or nil
        if pids then
            for i = 1, #stock do
                if stock[i].itemId and pids[stock[i].itemId] then sells.potion = true end
            end
        end
    end
    -- WHICH AXIS (review 2026-11-10): "food" above is class 0 / subclass 5,
    -- food OR drink. With the catalogue, also which of the two this merchant can
    -- actually supply (`eat`, `drink`), so a drink shortfall is never walked to
    -- a bakery again. `axes` marks a record that knows; an old record without it
    -- is a question per axis (KnownSource / CanSupply).
    do
        local cat = catalogueItems()
        if cat and sells.food then
            sells.axes = true
            for i = 1, #stock do
                local row = stock[i].itemId and cat[stock[i].itemId]
                if rowSupplies(row, "food") then sells.eat = true end
                if rowSupplies(row, "drink") then sells.drink = true end
            end
        end
    end
    -- RECORDED EVEN WHEN EMPTY, and that is the useful half: "we have opened
    -- this one and it sells nothing we buy" is what stops us going back.
    local book = stockBook()
    book[name] = sells
    pcall(function() AA.Config:Set(CFG .. "stock", book) end)
    return sells
end

-- Does one book record supply the "food" key for these wanted axes
-- ({ food, drink, pet })? true / false; a record without `axes` (learned with
-- no catalogue) sold class 0/5 and so may hold either: true.
local function recordSupplies(sells, axes)
    if type(sells) ~= "table" or not sells.food then return false end
    if type(axes) ~= "table" or next(axes) == nil or not sells.axes or axes.pet then return true end
    return ((axes.food and sells.eat) or (axes.drink and sells.drink)) and true or false
end

-- Has any merchant we have ever opened sold this? nil means we have never
-- looked -- a QUESTION, not a no, and the caller treats it as such. `axes`
-- (Wants' keys.axes) narrows the "food" key to the axis that is short.
function Buying:KnownSource(key, axes)
    local book = stockBook()
    local looked = false
    for _, sells in pairs(book) do
        looked = true
        if key == "food" and axes ~= nil then
            if recordSupplies(sells, axes) then return true end
        elseif type(sells) == "table" and sells[key] then return true end
    end
    if not looked then return nil end
    return false
end

-- Can the merchant called `name` supply the short axes (Wants' keys.axes; nil
-- reads Wants now)? false only when its record definitely holds none of them;
-- nil for a merchant never opened, an old record, or nothing short to ask.
function Buying:CanSupply(name, axes)
    if axes == nil then
        local okW, _, keys = pcall(self.Wants, self)
        axes = okW and type(keys) == "table" and keys.axes or nil
    end
    if type(axes) ~= "table" or next(axes) == nil then return nil end
    local sells = type(name) == "string" and stockBook()[name] or nil
    if type(sells) ~= "table" then return nil end
    if sells.food and not sells.axes then return nil end
    return recordSupplies(sells, axes)
end

-- How many of an item id are in the bags, counting stacks properly.
local function bagCount(itemId)
    local CC = C_Container
    if not (CC and CC.GetContainerNumSlots and CC.GetContainerItemInfo) then return nil end
    local n = 0
    for bag = 0, 4 do
        local okS, slots = pcall(CC.GetContainerNumSlots, bag)
        if okS and type(slots) == "number" then
            for slot = 1, slots do
                local okI, info = pcall(CC.GetContainerItemInfo, bag, slot)
                if okI and type(info) == "table" then
                    if unwrapNum(info.itemID) == itemId then
                        -- A STACK IS NOT ONE ITEM. The warlock rotation shipped
                        -- that exact bug: tonumber(secret) is nil, so `or 1`
                        -- turned a stack of five into one and every reader
                        -- downstream worked from a number far below the truth.
                        n = n + (unwrapNum(info.stackCount) or 1)
                    end
                end
            end
        end
    end
    return n
end

-- Everything in the bags of a class, summed. Used for "do we have enough food",
-- where any food counts rather than one specific item.
local function bagCountOfClass(classId, subclassId)
    local CC = C_Container
    if not (CC and CC.GetContainerNumSlots and CC.GetContainerItemInfo) then return nil end
    local n = 0
    for bag = 0, 4 do
        local okS, slots = pcall(CC.GetContainerNumSlots, bag)
        if okS and type(slots) == "number" then
            for slot = 1, slots do
                local okI, info = pcall(CC.GetContainerItemInfo, bag, slot)
                if okI and type(info) == "table" then
                    local id = unwrapNum(info.itemID)
                    if id then
                        local _, c, s = itemFacts(id)
                        if c == classId and (subclassId == nil or s == subclassId) then
                            n = n + (unwrapNum(info.stackCount) or 1)
                        end
                    end
                end
            end
        end
    end
    return n
end

-- The ammo currently equipped, so we buy MORE OF THE SAME rather than guessing
-- from the weapon type. Returns id, count.
-- === FOOD AND DRINK ARE ONE SUBCLASS, AND WE NEEDED TWO COUNTS ==========
--
-- Owner, 2026-09-29: "how much food to hold, how much drink to hold, how much
-- ammo to hold". `foodKeep` and `ammoKeep` already worked. `drinkKeep` was in
-- DEF above and NEVER READ, because on this client food and drink are BOTH
-- ClassID 0 / SubclassID 5, so bagCountOfClass returns one combined number and
-- only one knob could ever gate it.
--
-- The split comes from the client's own DB2 rather than a hand-written list --
-- two gather features shipped on guessed ids and were reverted twice. Since
-- 2026-11-09 it is built from the consumables catalogue (tools/gen_consumables.py,
-- Buying._splitFromCatalogue below); originally tools/gen_consumables_flavour.py,
-- which classifies on the item's spell
-- effect aura (84 restores health = food, 85 restores power = drink), a
-- discriminator MEASURED against nine named anchors rather than remembered, and
-- re-checked on every run.
--
-- A MISSING TABLE IS A QUESTION, NOT AN EMPTY ONE. Only classic_beta has been
-- generated; on any flavour without the file we must not report "0 drink" and
-- send the bot shopping for something it cannot count. countConsumables answers
-- nil for the axis it cannot see and Wants() skips that axis entirely, falling
-- back to the old combined check on foodKeep so nothing regresses.
-- === ONLY WHAT THIS CHARACTER CAN ACTUALLY EAT ==========================
--
-- `ids` maps itemID -> requiredLevel, and the level half is load-bearing: food
-- the character cannot use yet must NOT count towards being stocked. Twenty
-- level-35 drinks on a level 4 read as "stocked" while it has nothing it can
-- drink, and no restock is ever triggered -- the shortfall is zero and the bags
-- are full of things it cannot touch.
--
-- The level test comes from watching how a competitor engine picks a consumable
-- (`requiredLevel <= UnitLevel("player")`, reference only -- the fact that the
-- check is needed, not any of its code). Our table already carried the field
-- from the generator; nothing was reading it.
--
-- AN UNREADABLE LEVEL IS A QUESTION, so it counts: refusing to count on a failed
-- read would report a false shortfall and send the bot shopping forever.
local function bagCountOfIds(ids)
    local CC = C_Container
    if not (CC and CC.GetContainerNumSlots and CC.GetContainerItemInfo) then return nil end
    if type(ids) ~= "table" then return nil end
    local lvl = unwrapNum(UnitLevel and UnitLevel("player"))
    local n = 0
    for bag = 0, 4 do
        local okS, slots = pcall(CC.GetContainerNumSlots, bag)
        if okS and type(slots) == "number" then
            for slot = 1, slots do
                local okI, info = pcall(CC.GetContainerItemInfo, bag, slot)
                if okI and type(info) == "table" then
                    local id = unwrapNum(info.itemID)
                    local req = id and ids[id]
                    if req and (not lvl or (tonumber(req) or 0) <= lvl) then
                        n = n + (unwrapNum(info.stackCount) or 1)
                    end
                end
            end
        end
    end
    return n
end

-- The food and drink id lists (itemId -> required level) built from the
-- flavour's catalogue (AA.Consumables._items, which AA.Consumables:Load only
-- accepts for the running flavour). 2026-11-09: NOTHING ever set
-- AA.Consumables.food / .drink -- the generated file defines AA.ConsumablesData
-- -- so the split below never ran live and drinkKeep did nothing. Conjured
-- items count: a mage's water in the bags is water held. nil, nil when there
-- is no catalogue (a question).
local splitCache = { src = nil }
function Buying._splitFromCatalogue(items)
    if type(items) ~= "table" then return nil, nil end
    if splitCache.src == items then return splitCache.food, splitCache.drink end
    local food, drink = {}, {}
    for id, row in pairs(items) do
        if type(row) == "table" then
            local req = tonumber(row.reqLevel) or 0
            if Buying.FOOD_KINDS.food[row.kind] then food[id] = req end
            if Buying.FOOD_KINDS.drink[row.kind] then drink[id] = req end
        end
    end
    splitCache.src, splitCache.food, splitCache.drink = items, food, drink
    return food, drink
end

-- food, drink -- either may be nil meaning "cannot tell on this flavour".
local function countConsumables()
    local C = AA.Consumables
    if not C then return nil, nil end
    if not (type(C.food) == "table" and type(C.drink) == "table") then
        local f, d = Buying._splitFromCatalogue(C._items)
        if not (f and d) then return nil, nil end
        C = { food = f, drink = d }
    end
    -- AN EMPTY TABLE IS ABSENCE WEARING A TABLE'S CLOTHES. A present-but-empty
    -- food list would count 0 in every bag and report a permanent shortfall, so
    -- the bot would walk to a merchant, buy nothing, and take the walk again --
    -- the "unavailable beats confidently wrong" rule, one layer down. Only the
    -- loader is supposed to be able to produce this (it deliberately creates no
    -- base stub), so treat it as the question it is.
    if next(C.food) == nil or next(C.drink) == nil then return nil, nil end
    return bagCountOfIds(C.food), bagCountOfIds(C.drink)
end
Buying._countConsumables = countConsumables

-- A mana user holding DEFINITELY 0 drink (2026-11-21). Travel:GoToSeller widens
-- a drink trip's reach for it: with none at all, a merchant 600 yd off is worth
-- the walk ("short of drink 0 of 20, but no merchant in reach is known to sell
-- it", measured on four casters at 250 yd). Unreadable anything is false.
function Buying:DrinkStarved()
    if Buying._manaUser() ~= true then return false end
    if num("drinkKeep") <= 0 then return false end
    local _, d = countConsumables()
    return d == 0
end

-- Free bag slots over the backpack and four bags (a quiver's count too: a
-- slight over-count for food, none for ammo). nil when nothing will read.
local function freeBagSlots()
    local CC = C_Container
    if not (CC and CC.GetContainerNumFreeSlots) then return nil end
    local n, any = 0, false
    for bag = 0, 4 do
        local ok, free = pcall(CC.GetContainerNumFreeSlots, bag)
        free = ok and unwrapNum(free) or nil
        if type(free) == "number" then n = n + free; any = true end
    end
    if not any then return nil end
    return n
end
Buying._freeBagSlots = freeBagSlots

-- Every ammunition stack in the bags and quivers, by item class 6 from the
-- client's item info. -> list ({ itemId, classId, subclassId, reqLevel, count }),
-- unsure (an item whose class would not read: a question, not "not ammo");
-- nil when the bags cannot be read at all.
function Buying._bagAmmo()
    local CC = C_Container
    if not (CC and CC.GetContainerNumSlots and CC.GetContainerItemInfo) then return nil end
    local byId, order, unsure, facts, readable = {}, {}, false, {}, false
    for bag = 0, 4 do
        local okS, slots = pcall(CC.GetContainerNumSlots, bag)
        slots = okS and unwrapNum(slots) or nil
        if type(slots) == "number" then
            readable = true
            for slot = 1, slots do
                local okI, info = pcall(CC.GetContainerItemInfo, bag, slot)
                if okI and type(info) == "table" then
                    local id = unwrapNum(info.itemID)
                    if id then
                        local f = facts[id]
                        if not f then
                            local _, c, sub, req = itemFacts(id)
                            f = { c = c, sub = sub, req = req }
                            facts[id] = f
                        end
                        if f.c == nil then
                            unsure = true
                        elseif f.c == CLASS_PROJECTILE then
                            local e = byId[id]
                            if not e then
                                e = { itemId = id, classId = f.c, subclassId = f.sub, reqLevel = f.req, count = 0 }
                                byId[id] = e
                                order[#order + 1] = e
                            end
                            e.count = e.count + (unwrapNum(info.stackCount) or 1)
                        end
                    end
                end
            end
        end
    end
    if not readable then return nil end
    return order, unsure
end

-- What the character shoots and holds. nil = cannot tell (a question: nothing is
-- bought or walked to on it); { none = true } = the ranged weapon takes no ammo;
-- otherwise { sub, level, total, best, equipped, unsure } -- see _bestAmmo and
-- _totalAmmo. Counts the ammo slot AND every bag and quiver.
function Buying:AmmoState()
    local eqId, eqCount, wId, level
    pcall(function()
        eqId = unwrapNum(GetInventoryItemID and GetInventoryItemID("player", Buying.INV_AMMO))
        eqCount = unwrapNum(GetInventoryItemCount and GetInventoryItemCount("player", Buying.INV_AMMO))
        wId = unwrapNum(GetInventoryItemID and GetInventoryItemID("player", Buying.INV_RANGED))
        level = unwrapNum(UnitLevel and UnitLevel("player"))
    end)
    local sub
    if wId and wId > 0 then
        local _, wc, ws = itemFacts(wId)
        if wc == nil then return nil end
        sub = Buying._ammoSubFor(wc, ws)
        if sub == nil then return { none = true } end
    end
    local eq
    if eqId and eqId > 0 then
        local _, ec, es, er = itemFacts(eqId)
        if ec == nil then return nil end
        if Buying._isAmmo(ec, es) then
            eq = { itemId = eqId, classId = ec, subclassId = es, reqLevel = er,
                   count = eqCount or 0, equipped = true }
            if sub == nil then sub = es end
        end
    end
    if sub == nil then return nil end
    local items, unsure = Buying._bagAmmo()
    if items == nil then return nil end
    local cands = {}
    if eq then cands[1] = eq end
    for i = 1, #items do cands[#cands + 1] = items[i] end
    return { sub = sub, level = level, equipped = eq, unsure = unsure and true or false,
             total = Buying._totalAmmo(cands, sub, level),
             best = Buying._bestAmmo(cands, sub, level) }
end

-- For callers that only need the count: count, subclass; false = no ammo user;
-- nil = cannot tell. An unsure state that LOOKS low is a question too.
function Buying:AmmoFacts()
    local ok, st = pcall(self.AmmoState, self)
    if not ok or st == nil then return nil end
    if st.none then return false end
    if st.unsure and Buying._ammoLow(st.total, num("ammoKeep"), cfg("ammoLowPct")) then return nil end
    return st.total, st.sub
end

-- The ammo family the character shoots: Buying.SUB_ARROW / SUB_BULLET, false =
-- definitely no ammo weapon (a wand, thrown, nothing in the ranged slot and no
-- ammo in the ammo slot), nil = cannot tell (the slot will not read, or the
-- weapon's item info will not: a question). Lighter than AmmoState: no bags.
-- Used by Travel's "Ammo Vendor" (2026-11-10).
function Buying:AmmoFamily()
    local get = GetInventoryItemID
    if type(get) ~= "function" then return nil end
    local wId, eqId
    local okR = pcall(function()
        wId = unwrapNum(get("player", Buying.INV_RANGED))
        eqId = unwrapNum(get("player", Buying.INV_AMMO))
    end)
    if not okR then return nil end
    if wId and wId > 0 then
        local _, wc, ws = itemFacts(wId)
        if wc == nil then return nil end
        return Buying._ammoSubFor(wc, ws) or false
    end
    if eqId and eqId > 0 then
        local _, ec, es = itemFacts(eqId)
        if ec == nil then return nil end
        if Buying._isAmmo(ec, es) then return es end
    end
    return false
end

-- Put the best ammo the character may use into the ammo slot, out of combat,
-- at most every EQUIP_GAP seconds and EQUIP_TRIES times per item per session.
-- THE CALL IS UNMEASURED LIVE: C_Item.EquipItemByName(itemId) through Unlock
-- with NO slot, the path equipping.lua measured for a bag (a slot argument was
-- refused as "Invalid inventory dstSlot" there); the ammo slot may or may not
-- accept it. Judged by the slot afterwards, never retried past EQUIP_TRIES.
Buying.EQUIP_GAP, Buying.EQUIP_TRIES = 5, 3
function Buying:EnsureAmmo()
    if retailClient() then return false end
    local t = now()
    if self._equipAt and (t - self._equipAt) < Buying.EQUIP_GAP then return false end
    local inCombat = false
    pcall(function() inCombat = UnitAffectingCombat and UnitAffectingCombat("player") and true or false end)
    if inCombat then return false end
    local okS, st = pcall(self.AmmoState, self)
    if not okS or type(st) ~= "table" or st.none then return false end
    if not Buying._needsEquip(st.equipped, st.best) then return false end
    self._equipTries = self._equipTries or {}
    local id = st.best.itemId
    if (self._equipTries[id] or 0) >= Buying.EQUIP_TRIES then return false end
    self._equipTries[id] = (self._equipTries[id] or 0) + 1
    self._equipAt = t
    pcall(function()
        local P = AA.Engine and AA.Engine.protected
        local fn = (P and P.EquipItemByName) or (Host.C_Item and Host.C_Item.EquipItemByName)
            or Host.EquipItemByName
        if not fn then return end
        if type(Host.Unlock) ~= "function" then return end
        Host.Unlock(fn, id)
    end)
    local slotNow = unwrapNum(GetInventoryItemID and GetInventoryItemID("player", Buying.INV_AMMO))
    if slotNow == id then
        AA.Log:Info(LOG, "equipped ammo %d.", id)
        return true
    end
    AA.Log:Debug(LOG, "asked to equip ammo %d and the slot still reads %s.", id, tostring(slotNow))
    return false
end

-- === A SKINNING KNIFE (owner, 2026-11-05) ===============================
--
-- "we have skinning but no knife ... when we go to a vendor, we buy a knife."
-- A classic skinner with no Skinning Knife cannot skin: the bot walked to each
-- corpse and timed out every 10 s (aa/systems/looting.lua now ignores skinnable
-- corpses while no knife is held). This is the other half: at ANY merchant the
-- visit opens, one Skinning Knife is bought when the character knows Skinning,
-- holds no knife, and the merchant stocks one. It never makes a trip of its own
-- (Wants() does not mention it), and the Keen Skinning Knife only COUNTS as held
-- -- it is never the one bought.
--
-- A nil is a question: an unreadable profession list or item count is not "knows
-- Skinning, holds none", so nothing is bought on a failed read.
Buying.KNIFE_ID    = 7005                 -- Skinning Knife (aa/data/classic_beta/item_names.lua)
Buying.KNIFE_IDS   = { 7005, 269716 }     -- ...and the Keen Skinning Knife, which also skins
Buying.SKILL_SKINNING = 393               -- skill line id, not a localised name
local KNIFE_KEY = "item:" .. Buying.KNIFE_ID

-- true / false, or nil when the profession list cannot be read.
function Buying._skinningKnown()
    local found, readable = false, false
    pcall(function()
        if type(GetProfessions) ~= "function" or type(GetProfessionInfo) ~= "function" then return end
        local slots = { GetProfessions() }
        for i = 1, #slots do
            local idx = AA.Unwrap and AA.Unwrap(slots[i]) or slots[i]
            if type(idx) == "number" then
                -- name, icon, rank, maxRank, numSpells, spelloffset, skillLine
                local _, _, _, _, _, _, line = GetProfessionInfo(idx)
                if unwrapNum(line) == Buying.SKILL_SKINNING then found = true end
            end
        end
        readable = true   -- LAST: only reaching here proves the enumeration completed
    end)
    if not readable then return nil end
    return found
end

-- How many skinning knives are held, bags and worn alike. nil when unreadable.
function Buying._knivesHeld()
    local count = (C_Item and C_Item.GetItemCount) or GetItemCount
    if type(count) ~= "function" then return nil end
    local n = 0
    for i = 1, #Buying.KNIFE_IDS do
        local ok, c = pcall(count, Buying.KNIFE_IDS[i])
        c = ok and unwrapNum(c) or nil
        if type(c) ~= "number" then return nil end
        n = n + c
    end
    return n
end

-- Is a knife wanted? Only on a definite "knows Skinning" AND a definite "holds
-- none", and not when the player has switched skinning off.
function Buying._wantsKnife()
    if retailClient() then return false end
    local on = true
    pcall(function() if AA.Config and AA.Config:Get("looting.skinning", true) == false then on = false end end)
    if not on then return false end
    if Buying._skinningKnown() ~= true then return false end
    return Buying._knivesHeld() == 0
end

-- The merchant's Skinning Knife as a purchase pick, or nil when it is not
-- stocked here or cannot be bought for money.
function Buying._stockedKnife(stock)
    if type(stock) ~= "table" then return nil end
    for i = 1, #stock do
        local e = stock[i]
        if e.itemId == Buying.KNIFE_ID and e.isPurchasable ~= false and not e.hasExtendedCost
            and (e.numAvailable == nil or e.numAvailable < 0 or e.numAvailable > 0) then
            local unit = Buying._unitPrice(e)
            if unit and unit > 0 then
                return { index = e.index, unit = unit, name = e.name, itemId = e.itemId,
                         maxStack = e.maxStack }
            end
        end
    end
    return nil
end

-- === HEALING POTIONS AND BANDAGES (classic_beta, 2026-11-09) ===============
--
-- Live: a L13 hunter died at 22-30% health with nothing in the bags to drink or bind.
-- Cheap health potions are bought when a merchant is open and there is money for them:
-- the ids come from the client-generated AA.ConsumablesData (kind heal_potion, NAME
-- "... Healing Potion": the table's heal_potion kind also holds teas, healthstones and
-- roots that no merchant sells), at most potionKeep (2, cap POTION_MAX) held. Bandages
-- only when First Aid is known. Never below the reserve; unreadable counts / levels /
-- prices buy nothing (a nil is a question).
local POTION_MAX = 5
local BANDAGE_KEEP = 5
local FIRST_AID = { 3273, 3274, 7924, 10846 }

-- { [itemId] = reqLevel } for a kind; potions also need a "Healing Potion" name.
function Buying._kindIds(kind)
    local D = AA.ConsumablesData
    local items = D and D.items
    if type(items) ~= "table" then return nil end
    local out, any = {}, false
    for id, row in pairs(items) do
        if type(row) == "table" and row.kind == kind then
            local nm = tostring(row.name or "")
            local ok = true
            if kind == "heal_potion" then
                ok = nm:find("Healing Potion$") ~= nil and not nm:find("Discolored")
            end
            if ok then out[id] = row.reqLevel or 0; any = true end
        end
    end
    if not any then return nil end
    return out
end

function Buying._potionKeep()
    local k = tonumber(cfg("potionKeep")) or DEF.potionKeep
    if k > POTION_MAX then k = POTION_MAX end
    if k < 0 then k = 0 end
    return math.floor(k)
end

function Buying._firstAidKnown()
    for i = 1, #FIRST_AID do
        local id = FIRST_AID[i]
        local known = false
        pcall(function()
            if IsPlayerSpell then known = IsPlayerSpell(id) == true
            elseif IsSpellKnown then known = IsSpellKnown(id) == true end
        end)
        if known then return true end
    end
    return false
end

-- PURE. The stock entry to buy for a set of ids: `best` = the most powerful affordable
-- for `want` of them (a healing potion), else the cheapest affordable for one. nil when
-- nothing fits. amounts: { [itemId] = healing } (nil for bandages: cheapest).
function Buying._pickConsumable(stock, ids, level, money, reserve, want, amounts)
    if type(stock) ~= "table" or type(ids) ~= "table" then return nil end
    local lvl = tonumber(level)
    local cheapest, best
    for i = 1, #stock do
        local e = stock[i]
        local req = e.itemId and ids[e.itemId]
        if req and (not lvl or (tonumber(req) or 0) <= lvl)
            and e.isPurchasable ~= false and not e.hasExtendedCost
            and (e.numAvailable == nil or e.numAvailable < 0 or e.numAvailable > 0) then
            local unit = Buying._unitPrice(e)
            if unit and unit > 0 and Buying._affordable(money, unit, reserve) >= 1 then
                local c = { index = e.index, unit = unit, name = e.name, itemId = e.itemId,
                            maxStack = e.maxStack }
                if not cheapest or unit < cheapest.unit then cheapest = c end
                if amounts and Buying._affordable(money, unit, reserve) >= (tonumber(want) or 1) then
                    local a = tonumber(amounts[e.itemId]) or 0
                    if not best or a > best.a then best = c; best.a = a end
                end
            end
        end
    end
    return best or cheapest
end

-- A trip/stop is wanted: nothing (definitely) held, money to spend, a seller known.
function Buying:_potionWant()
    if not classicClient() then return nil end
    local keep = Buying._potionKeep()
    if keep <= 0 then return nil end
    local ids = Buying._kindIds("heal_potion")
    if not ids then return nil end
    local have = bagCountOfIds(ids)
    if have == nil or have >= keep then return nil end
    local money = unwrapNum(GetMoney and GetMoney())
    if money == nil or (money - num("reserve")) < (tonumber(cfg("potionMinCopper")) or 0) then return nil end
    -- Only a merchant we KNOW sells it is worth a stop (no exploratory walk for a potion).
    if self:KnownSource("potion") ~= true then return nil end
    return ("healing potion %d of %d"):format(have, keep)
end

-- === WANTS ===============================================================
--
-- What we would buy if a merchant were in front of us. Read by the quest
-- engine's vendor gate to decide whether a trip is worth taking at all.
-- What we are short of, and -- second return -- the stock keys that would fix
-- it, so a caller deciding whether to WALK somewhere can ask whether any
-- merchant it has met actually sells the stuff.
function Buying:Wants()
    if not bool("enabled") then return nil end
    local wants, keys = {}, {}

    -- BAGS FIRST (owner, 2026-11-19): a character with no bags cannot hold its quest items.
    do
        local okG, bw = pcall(self._bagWant, self)
        if okG and type(bw) == "string" then
            wants[#wants + 1] = bw
            keys[#keys + 1] = "bag"
        end
    end

    -- Separate counts where the flavour's consumables table exists; the old
    -- combined check where it does not. Both paths keep the same rule: a nil is
    -- a QUESTION, and unreadable bags must not send us shopping.
    local fCount, dCount = countConsumables()
    if fCount or dCount then
        if fCount and num("foodKeep") > 0 and Buying._runningLow(fCount, cfg("foodLow")) then
            wants[#wants + 1] = ("food %d of %d"):format(fCount, num("foodKeep"))
            keys[#keys + 1] = "food"
            keys.axes = keys.axes or {}
            keys.axes.food = true
        end
        if dCount and num("drinkKeep") > 0 and Buying._runningLow(dCount, cfg("drinkLow")) then
            wants[#wants + 1] = ("drink %d of %d"):format(dCount, num("drinkKeep"))
            -- SAME vendor key as food: they share ClassID 0 / SubclassID 5, so a
            -- merchant that sells one is recorded as selling the other. Splitting
            -- the key would make a known-good vendor read as "does not sell it".
            if keys[#keys] ~= "food" then keys[#keys + 1] = "food" end
            -- ...but WHICH axis is short rides along (keys.axes), so the book and
            -- the claims answer for drink, not for any class 0/5 (review 2026-11-10).
            keys.axes = keys.axes or {}
            keys.axes.drink = true
        end
    else
        local food = bagCountOfClass(CLASS_CONSUMABLE, SUBCLASS_FOOD_DRINK)
        if food and num("foodKeep") > 0 and Buying._runningLow(food, cfg("foodLow")) then
            wants[#wants + 1] = ("food/drink %d of %d"):format(food, num("foodKeep"))
            keys[#keys + 1] = "food"
        end
    end

    -- PET FOOD (classic hunter): the pet's diet, asked of the client. Only a
    -- definite "nothing in the bags suits the pet" asks (aa/systems/hunter_pet_care.lua).
    local HPC = AA.HunterPetCare
    if HPC and HPC.FoodWanted then
        local okP, petWant = pcall(HPC.FoodWanted, HPC)
        if okP and type(petWant) == "string" then
            wants[#wants + 1] = petWant
            local have = false
            for i = 1, #keys do if keys[i] == "food" then have = true end end
            if not have then keys[#keys + 1] = "food" end
            if keys.axes then keys.axes.pet = true end   -- any class 0/5 seller may suit the pet
        end
    end

    -- AMMO: the slot AND the bags, by item class (issue 20). A nil from
    -- AmmoFacts (unreadable, or an unsure item class) is a question: no trip.
    if num("ammoKeep") > 0 then
        local ammoCount, ammoSub = self:AmmoFacts()
        if ammoCount and Buying._ammoLow(ammoCount, num("ammoKeep"), cfg("ammoLowPct")) then
            wants[#wants + 1] = ("ammo %d of %d"):format(ammoCount, num("ammoKeep"))
            -- The ammo SUBCLASS, so a bow user is not sent to a bullet vendor.
            keys[#keys + 1] = "ammo:" .. tostring(ammoSub)
        end
    end

    -- HEALING POTIONS (classic_beta): a stop at a merchant we know sells them.
    do
        local okQ, pw = pcall(self._potionWant, self)
        if okQ and type(pw) == "string" then
            wants[#wants + 1] = pw
            keys[#keys + 1] = "potion"
        end
    end

    if #wants == 0 then return nil end
    return table.concat(wants, ", "), keys
end

-- Is a dedicated walk to a merchant worth taking for these wants?
--
--   true   a merchant we have opened sells it -- go
--   false  we have opened merchants and NONE of them sells it -- do not go,
--          the walk would buy nothing and we would take it again next time
--   nil    we have never opened a merchant, so we do not know. A question, not
--          a no: refusing here would mean a hunter never buys his first arrow,
--          so one exploratory trip is allowed and it is what teaches us.
function Buying:WorthTheTrip(keys)
    if type(keys) ~= "table" or #keys == 0 then return false end
    local anyUnknown = false
    for i = 1, #keys do
        local k = self:KnownSource(keys[i], keys.axes)
        if k == true then return true end
        if k == nil then anyUnknown = true end
    end
    -- classic_beta: an imported seller (AA.VendorItems) is a claim a trip can be
    -- made for, even before any merchant has been opened.
    if self:ClaimedSeller(keys) then return true end
    if anyUnknown then return nil end
    return false
end

-- === WHO SELLS IT, FROM THE IMPORTED LIST (classic_beta) =================
--
-- AA.VendorItems holds CLAIMS of which NPCs sell food/drink and ammo (ids only;
-- a merchant window demotes a claim that is wrong). A buy key maps to one of its
-- categories; keys with none (a guide item) are not asked.
function Buying.SellerCategory(key)
    if key == "food" then return "food_drink" end
    if type(key) == "string" and key:sub(1, 5) == "ammo:" then return "ammo" end
    return nil
end

-- === WHO SELLS THIS AMMO FAMILY (2026-11-10) ============================
--
-- Owner: Travel > Go to nearest > "Ammo Vendor", specific to the character's
-- ammo (arrows for a bow, bullets for a gun). The imported seller list files all
-- ten ammo items under ONE category ("ammo") with no arrow / bullet split, so
-- the split is read from the CLIENT'S OWN item info (class 6, subclass 2 / 3 --
-- GetItemInfoInstant answers from the local DB2, no server round trip) and never
-- from a name. An item whose class or subclass will not read is a question, not
-- a "no": it stays in. `sub` nil (family unreadable) lists every ammo seller.
local function ammoClassSub(itemId)
    local cls, sub
    pcall(function()
        local fn = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
        if fn then
            local r = { fn(itemId) }
            cls, sub = unwrapNum(r[6]), unwrapNum(r[7])
        end
    end)
    if cls == nil then
        local _, c, s = itemFacts(itemId)
        cls, sub = c, s
    end
    return cls, sub
end

-- The ammo item ids (VendorItems category "ammo") a `sub` shooter can use.
function Buying.AmmoItemIds(sub)
    local VI = AA.VendorItems
    local D = VI and VI.Enabled and VI:Enabled() and AA.VendorItemsData or nil
    local out = {}
    if not (D and type(D.category) == "table") then return out end
    for itemId, cat in pairs(D.category) do
        if cat == "ammo" then
            local cls, s = ammoClassSub(itemId)
            local ruledOut = sub ~= nil and ((cls ~= nil and cls ~= CLASS_PROJECTILE)
                or (s ~= nil and s ~= sub))
            if not ruledOut then out[#out + 1] = itemId end
        end
    end
    table.sort(out)
    return out
end

-- Claimed sellers of that family, nearest first (VendorItems:Candidates shape:
-- { rec, d, eff }), each seller once. ctx is VendorItems:Candidates' own.
-- -> list, passedOver. Empty when VendorItems is off.
function Buying:AmmoSellers(sub, ctx)
    local VI = AA.VendorItems
    if not (VI and VI.Candidates and VI.Enabled and VI:Enabled()) then return {}, 0 end
    if sub == nil then return VI:Candidates("ammo", ctx) end
    local seen, out, passed = {}, {}, 0
    for _, itemId in ipairs(Buying.AmmoItemIds(sub)) do
        local okC, list, p = pcall(VI.Candidates, VI, "ammo", ctx, { item = itemId })
        if okC and type(list) == "table" then
            passed = math.max(passed, tonumber(p) or 0)
            for i = 1, #list do
                local k = list[i].rec and (list[i].rec.key or list[i].rec.id)
                if k ~= nil and not seen[k] then
                    seen[k] = true
                    out[#out + 1] = list[i]
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.eff ~= b.eff then return a.eff < b.eff end
        return a.d < b.d
    end)
    return out, passed
end

-- The nearest claimed seller for the first key that has one, as
-- { rec, d, eff, cat } -- captures first (VendorItems:Candidates). nil when
-- VendorItems is off (every flavour but classic_beta), the position or map is
-- unreadable, or nobody is claimed: callers keep what they did before.
-- opts = { reach, skip }.
function Buying:ClaimedSeller(keys, opts)
    local VI = AA.VendorItems
    if not (VI and VI.Candidates and VI.Enabled and VI:Enabled()) then return nil end
    if type(keys) ~= "table" then return nil end
    opts = opts or {}
    local px, py, map
    pcall(function() px, py = AA.ObjectManager:GetPlayerPosition() end)
    pcall(function() map = AA.Travel:PlayerMapID() end)
    px, py, map = tonumber(px), tonumber(py), tonumber(map)
    if not (px and py and map) then return nil end
    local seen = {}
    for i = 1, #keys do
        -- BAGS: a merchant we have OPENED and recorded selling a general bag, at a position we
        -- captured (NpcCapture "vendor" rows). Not the nearest vendor of any kind: an innkeeper
        -- or a cheese seller sells no bags (2026-11-19: the first bag trip went to Innkeeper Farley).
        if keys[i] == "bag" and not seen.bag then
            seen.bag = true
            local best
            pcall(function()
                local NC = AA.NpcCapture
                local rows = NC and NC.List and NC:List("vendor")
                local book = stockBook()
                if type(rows) ~= "table" then return end
                for _, r in ipairs(rows) do
                    local sells = type(r) == "table" and r.n and book[r.n]
                    local rx, ry = tonumber(r and r.x), tonumber(r and r.y)
                    if type(sells) == "table" and type(sells.bag) == "number" and rx and ry
                        and (r.map == nil or tonumber(r.map) == map) then
                        local d = math.sqrt((rx - px) ^ 2 + (ry - py) ^ 2)
                        if d <= (opts.reach or 1500) and not (opts.skip and opts.skip(r, d)) then
                            if not best or d < best.d then best = { rec = r, d = d, eff = d, cat = "bag" } end
                        end
                    end
                end
            end)
            if best then return best end
        end
        local cat = Buying.SellerCategory(keys[i])
        if cat and not seen[cat] then
            seen[cat] = true
            local ctx = { x = px, y = py, map = map, captured = true,
                reach = opts.reach or 1500,
                skip = (cat == "food_drink") and Buying._axisSkip(VI, keys.axes, opts.skip) or opts.skip }
            local okC, list = pcall(function()
                if cat == "ammo" then
                    -- 2026-11-10 owner: "a bow user must not be sent to a bullet
                    -- seller". The key's own subclass, else the worn weapon's;
                    -- unreadable = the whole category, as before. No seller known
                    -- for the family also falls back to the whole category.
                    local sub = tonumber(tostring(keys[i]):match("^ammo:(%d+)"))
                    if sub == nil and self.AmmoFamily then
                        local fam = self:AmmoFamily()
                        if type(fam) == "number" then sub = fam end
                    end
                    if sub ~= nil then
                        local fl = self:AmmoSellers(sub, ctx)
                        if type(fl) == "table" and fl[1] then return fl end
                    end
                end
                return VI:Candidates(cat, ctx)
            end)
            if okC and type(list) == "table" and list[1] then
                return { rec = list[1].rec, d = list[1].d, eff = list[1].eff, cat = cat }
            end
        end
    end
    return nil
end

-- === WHAT THE GUIDE SENT US TO BUY (2026-10-14) ==========================
--
-- Owner: "RXP told us to speak to Trak'gen and buy a sharp throwing axe and
-- vendor. it vendored but did not buy the required item ... the NPC's shop has
-- 4 pages, axe is on page 3." Pages are the frame's; GetMerchantNumItems and
-- GetMerchantItemLink index the whole stock (Stock() above), so page 3 is no
-- harder to buy from than page 1. What was missing is that nobody told this
-- module about the axe: it only ever bought food, drink and ammo.
--
-- The quest engine puts a vendor step's `.collect` items here before the walk
-- (QuestEngine route vendor arm); MerchantVisit pumps Tick, which buys these
-- FIRST. NOT gated by buy.enabled -- that switch is the restock of food, drink
-- and ammo ("only when toggled"), and this is the guide naming an item. Bounded
-- by `untilAt`, so an order whose step was given up on never buys at the next
-- merchant some other errand opens.
--   items   { { itemId, name, qty }, ... }
function Buying:Order(items, untilAt)
    if type(items) ~= "table" or #items == 0 then self._order = nil return end
    self._order = { items = items, untilAt = untilAt, tried = {} }
end
function Buying:ClearOrder() self._order = nil end

-- === A PURCHASE LANDS LATE (2026-10-19) =================================
--
-- Owner: "ammo to hold, buys more than the settings are set. user set to buy
-- 100, it bought 500." BuyMerchantItem RETURNS BEFORE THE ITEMS ARRIVE: the bag
-- count read straight after it is still the old one. _buy judged that as "the
-- bags did not change -- not buying it again this visit" but recorded nothing,
-- so the next tick read the same stale shortfall and bought the same 100 again,
-- until the first purchase finally showed -- five ticks, 500 arrows.
--
-- So a purchase that has not shown yet is PENDING: its axis (ammo, food, a
-- guide item) is not bought again until the bag count rises above where it
-- stood (bought -- logged then) or SETTLE passes with no rise (a genuine
-- refusal -- that item is not asked for again this visit). And a visit never
-- buys more of an axis than the shortfall it measured first, so a count that
-- stays stale for longer still cannot buy twice.
--
-- A VISIT is a run of Tick calls with no gap longer than VISIT_GAP, or
-- NewVisit() (MerchantVisit:Prepare, before each walk to a merchant).
local SETTLE    = 3     -- s a purchase is given to reach the bags
local VISIT_GAP = 10    -- s without a Tick and the merchant visit is over

-- Judge the purchases still in flight. Logs the ones that landed.
function Buying:_settle(v)
    local t = now()
    for key, p in pairs(v.pending) do
        local have = bagCount(p.itemId)
        if have and have > p.base then
            AA.Log:Info(LOG, "bought %d x %s (%d each).",
                have - p.base, tostring(p.name), math.floor(p.unit + 0.5))
            v.pending[key] = nil
        elseif (t - p.at) >= SETTLE then
            AA.Log:Warn(LOG, "asked to buy %d x %s and the bags did not change, so not buying it again this "
                .. "visit.", p.qty, tostring(p.name))
            v.refused[p.itemId] = true
            v.bought[key] = math.max(0, (v.bought[key] or 0) - p.qty)
            v.pending[key] = nil
        end
    end
end

function Buying:NewVisit() self._visit = nil end

-- This merchant visit's bookkeeping, starting a new one after a long gap.
function Buying:_visitNow()
    local t = now()
    local v = self._visit
    if v and (t - v.last) > VISIT_GAP then
        pcall(function() self:_settle(v) end)   -- log what landed meanwhile
        v = nil
    end
    if not v then
        v = { cap = {}, bought = {}, pending = {}, refused = {}, last = t }
        self._visit = v
    end
    v.last = t
    self:_settle(v)
    return v
end

-- How many more of an axis this visit may buy: none while one is in flight,
-- and never past the shortfall first measured this visit.
local function room(v, key, short)
    if v.pending[key] then return 0 end
    if short <= 0 then return 0 end
    if v.cap[key] == nil then v.cap[key] = short end
    return math.max(0, math.min(short, v.cap[key] - (v.bought[key] or 0)))
end

-- One purchase off the guide's list, or nil when nothing on it is left to buy
-- here. Each item is tried ONCE a visit: a refused purchase is not re-asked.
function Buying:_orderTick(stock, money, reserve)
    local o = self._order
    if not o then return nil end
    if o.untilAt and now() > o.untilAt then self._order = nil return nil end
    for i = 1, #o.items do
        local it = o.items[i]
        if not o.tried[i] then
            local have = bagCount(it.itemId)
            local short = (have ~= nil) and Buying._shortfall(have, it.qty or 1) or (it.qty or 1)
            if short > 0 then
                local e
                for j = 1, #stock do
                    if stock[j].itemId == it.itemId then e = stock[j] break end
                end
                o.tried[i] = true
                if e and e.isPurchasable ~= false and not e.hasExtendedCost then
                    local pick = { index = e.index, unit = Buying._unitPrice(e),
                                   name = e.name or it.name, itemId = e.itemId,
                                   maxStack = e.maxStack }
                    -- The broke warning is said once per run for food; a guide
                    -- item we could not afford is said every time.
                    self._warnedBroke = nil
                    local why = self:_buy(pick, short, money, reserve, tostring(pick.name),
                        "item:" .. tostring(pick.itemId))
                    if why then return why end
                elseif e then
                    AA.Log:Warn(LOG, "the guide sent us to buy %s and this merchant "
                        .. "will not sell it for money.", tostring(it.name or e.name))
                else
                    AA.Log:Warn(LOG, "the guide sent us to buy %s and this merchant "
                        .. "does not sell it (%d item(s) in stock).",
                        tostring(it.name or ("item " .. it.itemId)), #stock)
                end
            end
        end
    end
    return nil
end

-- === FOOD AND DRINK AT AN OPEN MERCHANT (2026-11-09) =====================
--
-- Two axes, food and drink, each counted by the catalogue's kinds and topped
-- up to its own keep amount; where no catalogue exists (a flavour without one)
-- it is the old single combined count against foodKeep, cheapest as before.
-- Settings > Inventory > Vendoring: buy.foodQuality ("best" | "cheapest",
-- default best) and buy.budgetPct (default 30).
--
-- THE PICK IS PINNED PER VISIT AND AXIS (v.pick): the purchase is one stack a
-- tick, and re-ranking against a purse that shrinks with each stack would step
-- the tier down half way through. What a pick may cost (unit * shortfall) is
-- COMMITTED on the visit (v.commit) the moment it is chosen, so the drink axis
-- sees the food axis's share as spent even while food stacks are still landing.
local FOOD_CFG = { foodQuality = "best", budgetPct = Buying.BUDGET_PCT_DEFAULT }
-- Saving for a bag (an empty bag slot and a known bag price): fancier food is not worth the
-- copper (2026-11-19: 47c of cheese, 29c short of the bag).
function Buying._saving()
    if not bool("bags") then return false end
    local E = Buying._emptyBagSlots
    if not (E and #E() > 0) then return false end
    return Buying._knownBagPrice and Buying:_knownBagPrice() ~= nil
end

local function foodCfg(key)
    if key == "foodQuality" and Buying._saving() then return "cheapest" end
    local v
    if AA.Config then pcall(function() v = AA.Config:Get(CFG .. key, FOOD_CFG[key]) end) end
    if v == nil then return FOOD_CFG[key] end
    return v
end

function Buying:_foodPick(v, stock, axis, short, level, purse, reserve)
    v.pick = v.pick or {}
    v.commit = v.commit or {}
    local held = v.pick[axis]
    if held then
        for i = 1, #stock do
            if stock[i].index == held.index and stock[i].itemId == held.itemId then return held end
        end
        v.pick[axis], v.commit[axis] = nil, nil   -- another merchant: choose again
    end
    local C = AA.Consumables
    local cat = C and C._items or nil
    local pick, how, rank
    if foodCfg("foodQuality") == "cheapest" then
        pick, how = Buying._cheapestFood(stock, axis, level, cat), "cheapest"
    else
        local spent, pct = 0, tonumber(foodCfg("budgetPct"))
        for k, c in pairs(v.commit) do if k ~= axis then spent = spent + c end end
        pick, how = Buying._bestFood(stock, axis, level, purse, reserve, short, pct, cat, spent)
        rank = function(sub)
            return (Buying._bestFood(sub, axis, level, purse, reserve, short, pct, cat, spent))
        end
    end
    -- A hunter with a pet out: food the pet eats too wins (hunters only). With
    -- `rank` it is the same best-within-budget ranking over the foods BOTH eat;
    -- without it (cheapest mode, or an older hunter_pet_care) the cheapest of them.
    local HPC = AA.HunterPetCare
    if axis == "food" and HPC and HPC.PreferFood then
        local okF, alt = pcall(HPC.PreferFood, HPC, stock, pick, rank)
        if okF and alt then pick = alt end
    end
    if not pick then
        -- This merchant stocks nothing of the axis: buy nothing for it, said
        -- once per visit (the tick asks again every frame).
        v.noAxis = v.noAxis or {}
        if not v.noAxis[axis] then
            v.noAxis[axis] = true
            AA.Log:Info(LOG, "this vendor has no %s; none bought here.", axis)
        end
        return nil
    end
    v.pick[axis] = pick
    v.commit[axis] = (tonumber(pick.unit) or 0) * short
    AA.Log:Info(LOG, "%s: %s at %d each for %d (%s%s).", axis, tostring(pick.name),
        math.floor((tonumber(pick.unit) or 0) + 0.5), short, tostring(how),
        pick.amount and (", restores " .. tostring(pick.amount)) or "")
    return pick
end

-- AMMO, THE SAME WAY (2026-11-10). Pinned per visit under v.pick.ammo and its
-- cost committed under v.commit.ammo, so _foodPick (which sums every OTHER
-- axis's commit) sees the ammo share as spent, and ammo picked after food sees
-- food's. Same settings as food: buy.foodQuality ('cheapest' keeps today's
-- _pickStocked) and buy.budgetPct. `purse` nil (unreadable) is today's pick.
function Buying:_ammoPick(v, stock, sub, short, level, purse, reserve)
    v.pick = v.pick or {}
    v.commit = v.commit or {}
    local held = v.pick.ammo
    if held then
        for i = 1, #stock do
            if stock[i].index == held.index and stock[i].itemId == held.itemId then return held end
        end
        v.pick.ammo, v.commit.ammo = nil, nil   -- another merchant: choose again
    end
    local pick, how
    if foodCfg("foodQuality") == "cheapest" then
        pick, how = Buying._pickStocked(stock, sub, level, purse, reserve), "today"
    else
        local spent, pct = 0, tonumber(foodCfg("budgetPct"))
        for k, c in pairs(v.commit) do if k ~= "ammo" then spent = spent + c end end
        pick, how = Buying._bestAmmoBuy(stock, sub, level, purse, reserve, short, pct, spent)
    end
    if not pick then return nil end
    v.pick.ammo = pick
    v.commit.ammo = (tonumber(pick.unit) or 0) * (tonumber(short) or 0)
    AA.Log:Info(LOG, "ammo: %s at %.2f each for %d (%s, needs level %s).", tostring(pick.name),
        tonumber(pick.unit) or 0, tonumber(short) or 0, tostring(how), tostring(pick.reqLevel))
    return pick
end

function Buying:_foodTick(v, stock, money, reserve)
    local fCount, dCount = countConsumables()
    local axes
    if fCount or dCount then
        axes = { { "food", fCount, num("foodKeep") }, { "drink", dCount, num("drinkKeep") } }
        -- A mana caster's purse goes on drink first (see DRINK_FIRST_CLASS).
        if Buying._drinkFirst() then axes[1], axes[2] = axes[2], axes[1] end
        -- NO MANA BAR, NO WATER (owner, 2026-11-22: "classes that have no manna do not need to buy
        -- water"). Only a bar that DEFINITELY reads 0; an unreadable one keeps the drink axis.
        if Buying._manaUser() == false then axes = { axes[1][1] == "food" and axes[1] or axes[2] } end
    else
        axes = { { "food", bagCountOfClass(CLASS_CONSUMABLE, SUBCLASS_FOOD_DRINK), num("foodKeep") } }
    end
    local level = unwrapNum(UnitLevel and UnitLevel("player"))
    if v.purse == nil then v.purse = unwrapNum(GetMoney and GetMoney()) end
    for i = 1, #axes do
        local axis, have, keep = axes[i][1], axes[i][2], axes[i][3]
        -- An unreadable count (nil) is a question: nothing is bought for it.
        local short = have and Buying._shortfall(have, keep) or 0
        if short > 0 then
            local want = room(v, axis, short)
            if want > 0 then
                local pick = self:_foodPick(v, stock, axis, v.cap[axis] or short, level, v.purse, reserve)
                if pick and not v.refused[pick.itemId] then
                    local why = self:_buy(pick, want, money, reserve, axis, axis)
                    if why then return why end
                end
            end
        end
    end
    return nil
end

-- === BUYING ==============================================================

-- One purchase attempt against the open merchant. Returns a reason string when
-- it bought something, nil when there is nothing to do.
--
-- ONE ITEM CLASS PER CALL, so each purchase can be judged on its own outcome
-- before the next is attempted.
-- === BAGS (2026-11-19) ===================================================
--
-- Owner, 2026-11-19, a level 8 rogue with 16 slots and no bags: "if we can afford a bigger
-- bag we should definitely get one". Nothing bought bags; BagKeeper only equips one that is
-- already in the bags.
--
-- A FULL BACKPACK CANNOT RECEIVE A PURCHASE ("Inventory is full"), so with no free slot the
-- bag goes from the merchant window straight into an empty bag slot through the cursor
-- (PickupMerchantItem, then PutItemInBag(inventory slot)), both through Unlock. With a free
-- slot the already-measured BuyMerchantItem path is used and BagKeeper equips it.
-- JUDGED BY OUTCOME: success is an empty bag slot that is no longer empty (or the bag
-- arriving in the bags); a refused protected call pcalls as ok and does nothing.
--
-- THE BEST BAG IS THE DEAREST ONE WITHIN BUDGET. The merchant's slot count is not on the
-- item line this build gives us, and within one merchant's general bags a bigger bag costs
-- more. A bag with an extended cost, or that is not purchasable, is never picked.
Buying.BAG_CLASS = 1        -- Enum.ItemClass.Container
Buying.BAG_GENERAL = 0      -- subclass 0: a general-purpose bag (quivers, herb bags... are others)

-- PURE. stock: Buying:Stock() rows. -> the row to buy, or nil.
function Buying._bestBag(stock, money, reserve, pct)
    if type(stock) ~= "table" or type(money) ~= "number" then return nil end
    local budget = (money - (reserve or 0)) * ((tonumber(pct) or 80) / 100)
    local best
    for i = 1, #stock do
        local e = stock[i]
        local price = Buying._unitPrice(e)
        if e.classId == Buying.BAG_CLASS and e.subclassId == Buying.BAG_GENERAL
            and e.isPurchasable ~= false and not e.hasExtendedCost
            and type(price) == "number" and price > 0 and price <= budget
            and (e.numAvailable == nil or e.numAvailable ~= 0)
            and (not best or price > best.price) then
            best = { entry = e, price = price }
        end
    end
    return best and best.entry or nil, best and best.price or nil
end

-- The bag slots that hold no bag: { { id = 1..4, inv = inventory slot } }. nil from the
-- client is a question, not "empty": an unreadable slot is skipped.
local function emptyBagSlots()
    local out = {}
    local CC = C_Container
    if not (CC and CC.GetContainerNumSlots) then return out end
    for id = 1, (NUM_BAG_SLOTS or 4) do
        local okS, slots = pcall(CC.GetContainerNumSlots, id)
        slots = okS and unwrapNum(slots) or nil
        if slots == 0 then
            local inv
            pcall(function() if CC.ContainerIDToInventoryID then inv = unwrapNum(CC.ContainerIDToInventoryID(id)) end end)
            out[#out + 1] = { id = id, inv = inv or (19 + id) }
        end
    end
    return out
end
Buying._emptyBagSlots = emptyBagSlots

local function clearCursor()
    pcall(function()
        if CursorHasItem and CursorHasItem() and ClearCursor then ClearCursor() end
    end)
end

-- SPARE TRADE GOODS: stacks that can be vendored to afford a bag. Trade goods (class 7) and
-- grey items only; never a quest item (class 12), never the Never Sell list, never anything
-- an open quest names (Selling._questNamed). -> { { bag, slot, value, name } ... } dearest first, total.
function Buying._spares()
    local out, total = {}, 0
    local CC = C_Container
    if not (CC and CC.GetContainerNumSlots and CC.GetContainerItemInfo) then return out, 0 end
    local S = AA.Selling
    for bag = 0, 4 do
        local okS, slots = pcall(CC.GetContainerNumSlots, bag)
        slots = okS and unwrapNum(slots) or 0
        for slot = 1, slots do
            local okI, info = pcall(CC.GetContainerItemInfo, bag, slot)
            if okI and type(info) == "table" and not info.isLocked then
                local id = unwrapNum(info.itemID)
                local count = unwrapNum(info.stackCount) or 1
                if id then
                    local r = {}
                    pcall(function() r = { (C_Item and C_Item.GetItemInfo or GetItemInfo)(id) } end)
                    local name, quality, price, classId = r[1], unwrapNum(r[3]), unwrapNum(r[11]), unwrapNum(r[12])
                    local ok = type(price) == "number" and price > 0 and classId ~= 12
                        and ((classId == 7 and cfg("bagSellTradeGoods") == true) or quality == 0)
                    if ok and S and S.IsProfessionTool and S.IsProfessionTool(id) then ok = false end
                    -- No "gear the game says we can never use" arm (issue #90): C_Item.IsUsableItem
                    -- is false for plain armour and weapons the character is WEARING (measured
                    -- 2026-11-21, Forever 1.60.1.71037), so it sold every weapon and armour piece in
                    -- the bags, upgrades included, to afford a bag.
                    if ok and S then
                        if S.ListHas and S:ListHas("never", id) then ok = false end
                        if ok and S._questNamed and type(name) == "string" and S._questNamed(name) then ok = false end
                    end
                    if ok then
                        local v = price * count
                        out[#out + 1] = { bag = bag, slot = slot, value = v, name = name }
                        total = total + v
                    end
                end
            end
        end
    end
    table.sort(out, function(a, c) return a.value > c.value end)
    return out, total
end

-- Is the stack at bag/slot a SPARE (see _spares)? Cached for a second: Selling asks per slot.
function Buying._spareAt(bag, slot)
    local t = now()
    local c = Buying._spareCache
    if not c or (t - c.at) > 1 then
        local set = {}
        for _, s in ipairs((Buying._spares())) do set[s.bag .. ":" .. s.slot] = true end
        c = { at = t, set = set }
        Buying._spareCache = c
    end
    return c.set[bag .. ":" .. slot] == true
end

-- The cheapest general bag any merchant we have opened sells (copper), or nil.
function Buying:_knownBagPrice()
    local best
    for _, sells in pairs(stockBook()) do
        if type(sells) == "table" and type(sells.bag) == "number" and (not best or sells.bag < best) then
            best = sells.bag
        end
    end
    return best
end

-- WANTED: an empty bag slot, a merchant we know sells a bag, and a purse (plus spare trade goods)
-- that pays for it. Read by Wants(), so the vendor gate walks to a merchant for it.
function Buying:_bagWant()
    if not bool("bags") then return nil end
    if #emptyBagSlots() == 0 then return nil end
    local price = self:_knownBagPrice()
    if not price then return nil end
    local money = unwrapNum(GetMoney and GetMoney())
    if money == nil then return nil end
    local have = money - num("reserve")
    if have < price and bool("bagSellSpares") then
        local _, total = Buying._spares()
        have = have + (total or 0)
    end
    if have < price then return nil end
    return ("a bag (%d copper, %d empty bag slot(s))"):format(math.floor(price + 0.5), #emptyBagSlots())
end

-- One tick of the bag step at an open merchant. -> a "what we are doing" string while it
-- is in flight or has just acted, nil when it has nothing to do (the caller carries on).
function Buying:_bagTick(stock, money, reserve)
    if not bool("bags") then return nil end
    local v = self._visit
    if not v then return nil end
    local B = v.bagStep
    if not B then B = { tried = {} }; v.bagStep = B end

    local empties = emptyBagSlots()
    if B.flight then
        local f = B.flight
        -- landed: a bag slot filled, or (bought into the bags) the bag arrived
        local landed = #empties < f.empties or (bagCount(f.itemId) or 0) > f.held
        if landed then
            B.flight, B.done = nil, true
            AA.Log:Info(LOG, "bought a bag: %s (%d copper). %d empty bag slot(s) left.",
                tostring(f.name), math.floor(f.price + 0.5), #empties)
            return nil
        end
        if now() - f.at < 4 then return "buying a bag" end
        clearCursor()
        B.flight = nil
        AA.Log:Warn(LOG, "asked for %s but no bag slot filled, so not buying a bag here again.",
            tostring(f.name))
        return nil
    end
    if B.done or #empties == 0 then return nil end

    local pick, price = Buying._bestBag(stock, money, reserve, cfg("bagBudgetPct"))
    if not pick and not B.said then
        -- Said once a visit: a merchant with no bag, or none we can pay for, is not a silent miss.
        B.said = true
        local nb, cheapest = 0, nil
        for i = 1, #stock do
            local e = stock[i]
            if e.classId == Buying.BAG_CLASS and e.subclassId == Buying.BAG_GENERAL then
                nb = nb + 1
                local u = Buying._unitPrice(e)
                if u and (not cheapest or u < cheapest) then cheapest = u end
            end
        end
        AA.Log:Info(LOG, "bags: %d empty bag slot(s), %d general bag(s) for sale here%s (purse %d copper).",
            #empties, nb, nb > 0 and cheapest and (", the cheapest costs " .. math.floor(cheapest + 0.5)
            .. " against a budget of " .. math.floor((money - (reserve or 0)) * ((tonumber(cfg("bagBudgetPct")) or 80) / 100))) or "",
            math.floor(money))
    end
    -- A bag the purse is just short of: vendor spare trade goods until it is not.
    if not pick and bool("bagSellSpares") and B.sellLeft ~= 0 then
        local cheapest
        for i = 1, #stock do
            local e = stock[i]
            if e.classId == Buying.BAG_CLASS and e.subclassId == Buying.BAG_GENERAL
                and e.isPurchasable ~= false and not e.hasExtendedCost then
                local u = Buying._unitPrice(e)
                if u and u > 0 and (not cheapest or u < cheapest) then cheapest = u end
            end
        end
        local avail = money - (reserve or 0)
        if cheapest and cheapest > avail then
            if not B.plan then
                local list, total = Buying._spares()
                if total >= (cheapest - avail) then
                    -- only as many stacks as it takes, dearest first
                    local need, take, sum = cheapest - avail, {}, 0
                    for i = 1, #list do
                        take[#take + 1] = list[i]; sum = sum + list[i].value
                        if sum >= need then break end
                    end
                    B.plan = take
                    AA.Log:Info(LOG, "bags: a bag costs %d and there is %d; selling %d spare stack(s) (about %d) to afford it.",
                        math.floor(cheapest), math.floor(avail), #take, math.floor(sum))
                else
                    B.sellLeft = 0
                    AA.Log:Info(LOG, "bags: a bag costs %d, there is %d and the spare trade goods are worth %d: not enough.",
                        math.floor(cheapest), math.floor(avail), math.floor(total or 0))
                end
            end
            if B.plan and #B.plan > 0 and (not B.sellAt or now() - B.sellAt >= 0.6) then
                local s = table.remove(B.plan, 1)
                B.sellAt = now()
                local S = AA.Selling
                if S and S._sellSlot and S:_sellSlot(s.bag, s.slot) then
                    AA.Log:Info(LOG, "bags: sold %s for a bag.", tostring(s.name))
                end
                return "selling spares for a bag"
            end
            if B.plan and #B.plan > 0 then return "selling spares for a bag" end
            -- the plan is spent: the sales are still landing, look again shortly
            if B.plan and not B.sellDone then B.sellDone = now() end
            if B.sellDone and now() - B.sellDone < 3 then return "selling spares for a bag" end
            B.plan, B.sellLeft = nil, 0
        end
    end
    if not pick or B.tried[pick.itemId] then return nil end
    B.tried[pick.itemId] = true

    local held = bagCount(pick.itemId) or 0
    local free = freeBagSlots()
    local acted = false
    if type(free) == "number" and free > 0 and BuyMerchantItem then
        pcall(function() BuyMerchantItem(pick.index, 1) end)
        acted = true
    elseif PickupMerchantItem and PutItemInBag and Host and type(Host.Unlock) == "function" then
        clearCursor()
        pcall(Host.Unlock, PickupMerchantItem, pick.index)
        pcall(Host.Unlock, PutItemInBag, empties[1].inv)
        clearCursor()
        acted = true
    end
    if not acted then
        AA.Log:Warn(LOG, "a bag (%s) is for sale but this client has no way to place it "
            .. "(no free slot, no PickupMerchantItem / PutItemInBag).", tostring(pick.name))
        return nil
    end
    B.flight = { at = now(), empties = #empties, itemId = pick.itemId, held = held,
                 name = pick.name, price = price }
    AA.Log:Info(LOG, "buying a bag: %s for %d copper (%d empty bag slot(s)).",
        tostring(pick.name), math.floor(price + 0.5), #empties)
    return "buying a bag"
end

function Buying:Tick()
    local v = self:_visitNow()
    if self._order then
        local stock = self:Stock()
        if #stock > 0 then
            local why = self:_orderTick(stock,
                unwrapNum(GetMoney and GetMoney()) or 0, num("reserve"))
            if why then return why end
        end
    end
    if not bool("enabled") then return nil end
    local stock = self:Stock()
    if #stock == 0 then return nil end

    -- A bag first: it is the one purchase that makes room for everything else.
    do
        local okB, whyBag = pcall(self._bagTick, self, stock,
            unwrapNum(GetMoney and GetMoney()) or 0, num("reserve"))
        if okB and whyBag then return whyBag end
    end

    -- LEARN WHILE WE ARE HERE. The frame is open and the inventory is already
    -- read, so this costs nothing -- and it is the only moment the answer to
    -- "does this merchant sell food" can be had at all.
    local who
    pcall(function()
        who = AA.Unwrap and AA.Unwrap(UnitName("npc")) or UnitName("npc")
    end)
    if type(who) ~= "string" or who == "" then
        pcall(function()
            local t = MerchantFrameTitleText
            who = t and t.GetText and (AA.Unwrap and AA.Unwrap(t:GetText()) or t:GetText())
        end)
    end
    if type(who) == "string" and who ~= "" then self:LearnStock(who, stock) end

    -- === REMEMBER WHERE THIS MERCHANT STANDS ============================
    --
    -- Owner, 2026-09-29: "also auto sell is turned on.... nothing is being
    -- sold?". Measured live the same minute, and it was not a selling fault at
    -- all -- Auto Sell was on, the bags were genuinely full (20/20 in the
    -- backpack; the 5 free slots were in a family-1 bag that cannot hold loot),
    -- and the quester correctly decided to go:
    --
    --   [QuestEngine] vendor run failed: not found
    --   [Interact]    vendor: none found nearby.
    --
    -- `Interact` can only find a merchant that is ALREADY in the object manager,
    -- so out in the field there is nothing to walk to, the errand fails, and the
    -- gate cools down 300 s before failing again. Nothing sells for as long as
    -- the character is away from a town.
    --
    -- AND THE TABLE CANNOT HELP. aa/data/classic_beta/service_npcs.lua is
    -- generated from client files and has ZERO vendor rows -- npcFlags are
    -- server state, so no scraper run will ever add one (its own header says so
    -- of `repair`, and the same applies here). The only thing that knows where a
    -- merchant stands is having stood in front of it.
    --
    -- WE ARE STANDING IN FRONT OF ONE RIGHT NOW. AA.NpcCapture already exists
    -- for exactly this and already merges into AA.ServiceNPCData so Travel picks
    -- the nearest -- it was simply MANUAL, a button the user had to press per
    -- NPC. Every merchant the bot opens is a merchant it can be sent back to, so
    -- capture it here and the problem solves itself as the character plays.
    --
    -- REPAIR TOO, WHEN THE MERCHANT CAN. That is the category the scraper
    -- explicitly cannot ever fill, and CanMerchantRepair() is the live answer to
    -- it -- available only while this frame is open.
    --
    -- Add() dedupes on id+map, so re-opening the same vendor updates the row
    -- rather than growing the file. Wrapped whole: a capture failure must never
    -- cost the purchase we came here to make.
    pcall(function()
        local NC = AA.NpcCapture
        if not (NC and NC.FromTarget and NC.Add) then return end
        local row = NC.FromTarget()
        if not row then return end          -- not targeted, or unreadable
        -- === THE TARGET MUST BE THE MERCHANT (2026-10-13) ================
        --
        -- Owner: "the bot ran to Master Vornal, that is NOT a vendor at all???"
        -- user_npcs/vendor.lua AND repair.lua both held
        --   {n="Master Vornal",id=3304,x=-813.99,y=-4920.57,...}
        -- -- a quest NPC, at his own spot, 50 yd from the merchants of Sen'jin.
        -- FromTarget reads the TARGET, and the target was still the quest NPC
        -- just talked to when a merchant's window came up: his name and
        -- position were saved as the merchant's, and as a repairer because the
        -- window that was open could repair.
        --
        -- "npc" is the unit the open window belongs to. Only a plain true from
        -- UnitIsUnit, or the same name as the window's owner, is that merchant;
        -- anything else is not captured -- AA.ServiceLearn records a window's
        -- owner by its own means.
        local same = AA.SafeBool and AA.SafeBool(false, UnitIsUnit, "npc", "target") or false
        if not same and not (type(who) == "string" and who ~= "" and row.n == who) then return end
        NC:Add("vendor", row)
        local canRepair = false
        pcall(function()
            canRepair = CanMerchantRepair and CanMerchantRepair() and true or false
        end)
        if canRepair then NC:Add("repair", row) end
    end)

    local money = unwrapNum(GetMoney and GetMoney()) or 0
    local reserve = num("reserve")

    -- --- ammo first: a hunter with no arrows does nothing at all -----------
    -- The count is the slot plus every bag, the pick the BEST ammo this level may
    -- use for the weapon's family (issue 20). An unsure or unreadable state buys
    -- nothing: a question is not a shortage.
    local okA, st = pcall(self.AmmoState, self)
    if okA and type(st) == "table" and not st.none and not st.unsure and num("ammoKeep") > 0 then
        local short = Buying._shortfall(st.total, num("ammoKeep"))
        if short > 0 then
            -- 2026-11-10: the best tier the level and the budget allow (_ammoPick),
            -- pinned for the visit; the old pick is its 'cheapest' mode.
            local want = room(v, "ammo", short)
            local pick
            if want > 0 then
                if v.purse == nil then v.purse = unwrapNum(GetMoney and GetMoney()) end
                pick = self:_ammoPick(v, stock, st.sub, v.cap.ammo or short, st.level, v.purse, reserve)
            end
            if pick and want > 0 and not v.refused[pick.itemId] then
                -- A purchase that did not happen (too poor) leaves the rest of
                -- the list to be looked at, not the whole visit unbought.
                local why = self:_buy(pick, want, money, reserve, "ammo", "ammo")
                if why then return why end
            end
        end
    end

    -- --- then food and drink (two axes, the best within a budget: _foodTick) --
    do
        local why = self:_foodTick(v, stock, money, reserve)
        if why then return why end
    end

    -- --- food the hunter's PET eats (its diet, not ours) ---------------------
    do
        local HPC = AA.HunterPetCare
        if HPC and HPC.BuyPick then
            local okP, pick, short = pcall(HPC.BuyPick, HPC, stock, v.bought.food or 0)
            if okP and pick and short and short > 0 then
                local want = room(v, "petfood", short)
                if want > 0 and not v.refused[pick.itemId] then
                    local why = self:_buy(pick, want, money, reserve, "pet food", "petfood")
                    if why then return why end
                end
            end
        end
    end

    -- --- healing potions (classic_beta, any class), then bandages if First Aid is known ---
    -- After food, drink, ammo and pet food: those get the money first. Bought from FRESH
    -- money, to the cheapest-affordable rule in _pickConsumable; never below the reserve.
    if classicClient() then
        local keep = Buying._potionKeep()
        local pids = keep > 0 and Buying._kindIds("heal_potion") or nil
        local lvl = unwrapNum(UnitLevel and UnitLevel("player"))
        if pids then
            local have = bagCountOfIds(pids)
            local short = have and Buying._shortfall(have, keep) or 0
            if short > 0 then
                local m = unwrapNum(GetMoney and GetMoney()) or 0
                local amounts = {}
                for id in pairs(pids) do
                    local row = AA.ConsumablesData.items[id]
                    amounts[id] = row and row.amount or 0
                end
                local pick = Buying._pickConsumable(stock, pids, lvl, m, reserve, short, amounts)
                local want = room(v, "potion", short)
                if pick and want > 0 and not v.refused[pick.itemId] then
                    local why = self:_buy(pick, want, m, reserve, "healing potions", "potion")
                    if why then return why end
                end
            end
        end
        if Buying._firstAidKnown() then
            local bids = Buying._kindIds("bandage")
            local have = bids and bagCountOfIds(bids) or nil
            local short = have and Buying._shortfall(have, BANDAGE_KEEP) or 0
            if short > 0 then
                local m = unwrapNum(GetMoney and GetMoney()) or 0
                local pick = Buying._pickConsumable(stock, bids, lvl, m, reserve, short, nil)
                local want = room(v, "bandage", short)
                if pick and want > 0 and not v.refused[pick.itemId] then
                    local why = self:_buy(pick, want, m, reserve, "bandages", "bandage")
                    if why then return why end
                end
            end
        end
    end

    -- --- a Skinning Knife, when the character skins and holds none ----------
    if Buying._wantsKnife() then
        local pick = Buying._stockedKnife(stock)
        if pick and not v.refused[pick.itemId] and room(v, KNIFE_KEY, 1) > 0 then
            if Buying._affordable(money, pick.unit, reserve) < 1 then
                -- Too poor for it: said once a visit, at Debug, nothing bought.
                if not v.knifeSaid then
                    v.knifeSaid = true
                    AA.Log:Debug(LOG, "a Skinning Knife is stocked here for %d and there is %d to spend, "
                        .. "so not buying it.", math.floor(pick.unit + 0.5), money - reserve)
                end
            else
                return self:_buy(pick, 1, money, reserve, "a Skinning Knife", KNIFE_KEY)
            end
        end
    end

    -- Ammo that has landed goes on, so the next stack is not "in the bags only".
    pcall(self.EnsureAmmo, self)
    return nil
end

-- `key` is the axis ("ammo", "food", "item:<id>") the purchase counts against
-- this visit -- see A PURCHASE LANDS LATE above.
function Buying:_buy(pick, want, money, reserve, what, key)
    -- A PRICE THAT CANNOT BE READ IS NOT A PRICE. _unitPrice answers nil for an
    -- unreadable or zero price (the guide-order path hands it through as is), and
    -- the "cannot afford" line below did arithmetic on it -- an error that the
    -- merchant visit's pcall swallowed, so the order was dropped with no word said.
    if type(pick.unit) ~= "number" or pick.unit <= 0 then
        AA.Log:Warn(LOG, "wanted %s but %s has no readable price, so not buying it.",
            what, tostring(pick.name))
        return nil
    end
    local can = Buying._affordable(money, pick.unit, reserve)
    -- THE PRICE OF WHAT THE PURSE COULD NOT PAY FOR (2026-11-22, Hunt, Rhapsody Malt 50c with 21c):
    -- remembered per item, so the guide adapter can pass the buy over until the purse reaches it
    -- (AA.Polestar's buyShort) and work the step's other goals -- the turn-ins that pay for it.
    -- Forgotten the moment one is bought. Read only, never a reason to skip: the buy comes back.
    if pick.itemId then
        Buying._purseShort = Buying._purseShort or {}
        Buying._purseShort[pick.itemId] = (can <= 0) and { unit = pick.unit, reserve = reserve or 0 } or nil
    end
    if can <= 0 then
        if not self._warnedBroke then
            self._warnedBroke = true
            AA.Log:Warn(LOG, "wanted %s but %s costs %d each and there is %d to spend.",
                what, tostring(pick.name), math.floor(pick.unit + 0.5), money - reserve)
        end
        return nil
    end
    self._warnedBroke = nil
    local before = pick.itemId and bagCount(pick.itemId)
    -- ONE STACK AT A TIME, AND ONLY WHAT FITS (issue 20, "Internal bag error"):
    -- the next stack is a later tick, once this one has landed.
    local qty = Buying._buyQty(want, can, pick.maxStack, freeBagSlots(), before)
    if qty <= 0 then
        local v0 = key and self._visit
        if v0 and pick.itemId then v0.refused[pick.itemId] = true end
        AA.Log:Warn(LOG, "wanted %s but there is no room in the bags for %s, so not buying it.",
            what, tostring(pick.name))
        return nil
    end

    pcall(function()
        -- BuyMerchantItem's second argument is a COUNT OF ITEMS, not of stacks
        -- -- measured by spending the owner's money: BuyMerchantItem(1, 1) moved
        -- the bags by one and the purse by the UNIT price.
        if BuyMerchantItem then BuyMerchantItem(pick.index, qty) end
    end)
    local after = pick.itemId and bagCount(pick.itemId)
    local v = key and self._visit
    if v then v.bought[key] = (v.bought[key] or 0) + qty end

    -- JUDGED BY THE OUTCOME. A refused call still pcalls as ok=true here, so the
    -- bag count is the only honest evidence that anything happened.
    if before and after and after > before then
        AA.Log:Info(LOG, "bought %d x %s (%d each).",
            after - before, tostring(pick.name), math.floor(pick.unit + 0.5))
        return ("buying %s"):format(tostring(pick.name))
    end
    -- NOT YET IS NOT NO: the items may still be on their way. Pending until the
    -- count rises or SETTLE passes (_settle), and not bought again meanwhile.
    if v and before then
        v.pending[key] = { itemId = pick.itemId, qty = qty, at = now(), base = before,
                           name = pick.name, unit = pick.unit }
        return ("buying %s"):format(tostring(pick.name))
    end
    -- No count to judge by at all: cannot tell, so do not ask again here.
    if v and pick.itemId then v.refused[pick.itemId] = true end
    AA.Log:Warn(LOG, "asked to buy %d x %s and the bags did not change, so not buying it again this "
        .. "visit.", qty, tostring(pick.name))
    return nil
end

function Buying:Init()
    AA.Log:Debug(LOG, "ready")
end

AA.Buying = Buying
return Buying
