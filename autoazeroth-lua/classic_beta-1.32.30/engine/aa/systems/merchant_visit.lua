-- aa/systems/merchant_visit.lua
-- What the bot does at a merchant window IT opened: sell, repair, buy, close.
--
-- Tester, 2026-10-09:
--   1. "Repair not being clicked (I have plugins where it just clicks if
--      available, this needs to be handled by the bot.)"
--   2. "Close vendors after task complete (sale, repair, purchase)"
--
-- === WHY THIS IS ITS OWN SYSTEM ==========================================
--
-- Three callers reach a merchant -- the quest engine's vendor run (which the
-- Resurrection Sickness chore also uses), a guide's vendor step, and Travel's
-- "Vendor" / "Repair" trips -- and each did a different part of the job:
--
--   quest engine vendor run   sold (Selling's own ticker), bought, repaired
--   guide vendor step         sold, bought                    -- never repaired
--   Travel trip               sold                            -- never repaired
--
-- and NONE of them closed the window. All three open it through AA.Interact,
-- so Interact starts a visit here when a merchant frame confirms and the work
-- is the same whoever asked.
--
-- === THE ORDER ===========================================================
--
--   SELL    wait for AA.Selling to run out of things to sell. First, so the
--           money from the sale can pay for the repair.
--   REPAIR  RepairAllItems, when the NPC repairs, the bill is readable, above
--           zero and affordable. Verified by the bill reading zero afterwards.
--   BUY     AA.Buying:Tick, pumped until it has nothing left to buy.
--   CLOSE   CloseMerchant, once, and wait (bounded) for the frame to go.
--
-- === A NIL IS A QUESTION =================================================
--
-- CanMerchantRepair, GetRepairAllCost and GetMoney are Blizzard reads and any
-- of them can answer nil or a Secret Value. An unreadable bill or purse is NOT
-- "free" and NOT "broke": nothing is called, and it is said once at Warn.
--
-- === ONLY VISITS THE BOT STARTED =========================================
--
-- A visit exists only between Begin (called by AA.Interact at the confirm) and
-- its own end. A merchant the user opened by hand has no visit, so nothing here
-- repairs at it or closes it. A window that disappears mid-visit (the user
-- pressed Escape, or walked off) ends the visit with nothing further done.
--
-- === NOT MEASURED ========================================================
--
-- client-api.md [CBAPI-24]: RepairAllItems is a bare global function on
-- classic_beta, is absent from AA.Engine.protected, and a bare call with no
-- merchant open raised no forbidden event. It has NOT been called with an
-- effect, and CloseMerchant has not been called at all. Both go through Unlock
-- here ([CBAPI-1]: "routing through Unlock is correct either way") and both are
-- judged by their OUTCOME, never by the call returning.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local LOG = "MerchantVisit"

local MV = {
    name = "MerchantVisit",
    _v = nil,          -- the visit in hand, nil when there is none
    _last = nil,       -- what the last finished visit did
    _warned = {},      -- once-per-session latches for the "unreadable" warnings
}

MV.cfg = {
    -- How long AA.Selling must have had nothing to sell before we move on. Its
    -- ticker runs at 0.2 s, so this is three of its passes -- and it is also
    -- the time the purse is given to catch up with the last sale.
    SELL_SETTLE = 0.6,
    -- A sale that never ends does not hold the visit. Selling's own runaway
    -- guard is 200 items at 0.2 s = 40 s.
    SELL_MAX = 60,
    REPAIR_ATTEMPTS = 3,
    REPAIR_GAP = 1.0,
    -- Same bound and reasoning as the quest engine's BUY_MAX_PER_VISIT.
    BUY_MAX = 6,
    BUY_GAP = 0.3,
    -- How long to wait for the frame to go after CloseMerchant.
    CLOSE_WAIT = 2.0,
    -- The whole visit. Past this it stops working and closes.
    VISIT_MAX = 90,
}

-- === READS ===============================================================

local function logf(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then L[level](L, LOG, fmt, ...) end
end

local function isSecret(v)
    local f = issecretvalue
    if type(f) ~= "function" then return false end
    local okS, s = pcall(f, v)
    return okS and s and true or false
end

-- A Blizzard number as a number, or nil when it cannot be read.
local function num(v)
    if v == nil then return nil end
    if AA.UnwrapNum then
        local okU, u = pcall(AA.UnwrapNum, v)
        if okU then v = u end
    end
    if isSecret(v) then return nil end
    return tonumber(v)
end

-- A Blizzard boolean as true / false / nil. nil is "could not tell".
local function tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local okC, v = pcall(fn, ...)
    if not okC or v == nil or isSecret(v) then return nil end
    local out
    pcall(function()
        if v == true or v == 1 then out = true elseif v == false then out = false end
    end)
    return out
end

local function frameShown(name)
    local shown = false
    pcall(function()
        local f = AA.Host[name]
        if f and f.IsShown then shown = (tri(f.IsShown, f) == true) end
    end)
    return shown
end

local function merchantOpen() return frameShown("MerchantFrame") end
local function gossipOpen() return frameShown("GossipFrame") end

local function readCost()
    local f = GetRepairAllCost
    if type(f) ~= "function" then return nil end
    local okC, cost = pcall(f)
    if not okC then return nil end
    return num(cost)
end

local function readMoney()
    local f = GetMoney
    if type(f) ~= "function" then return nil end
    local okC, m = pcall(f)
    if not okC then return nil end
    return num(m)
end

-- "12s 40c". Zero parts are left out; nothing at all reads "0c".
function MV._money(copper)
    copper = math.floor((tonumber(copper) or 0) + 0.5)
    if copper <= 0 then return "0c" end
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local parts = {}
    if g > 0 then parts[#parts + 1] = g .. "g" end
    if s > 0 then parts[#parts + 1] = s .. "s" end
    if c > 0 then parts[#parts + 1] = c .. "c" end
    return table.concat(parts, " ")
end

-- === ACTS ================================================================

-- A protected call, in the form this client takes: the FUNCTION through
-- Unlock, refused when Unlock is absent. Returns false only when nothing could
-- be called at all.
local function unlocked(name, ...)
    local H = AA.Host
    local fn = H and H[name]
    if type(fn) ~= "function" then return false end
    local prot = AA.Engine and AA.Engine.protected
    local viaEngine = prot and type(prot[name]) == "function"
    if not viaEngine and type(H.Unlock) ~= "function" then
        AA.Log:Debug("MerchantVisit", "Unlock is unavailable; refusing %s.", tostring(name))
        return false
    end
    local n, args = select("#", ...), { ... }
    pcall(function()
        if viaEngine then
            prot[name](unpack(args, 1, n))
        else
            H.Unlock(fn, unpack(args, 1, n))
        end
    end)
    return true
end

local function warnOnce(key, fmt, ...)
    if MV._warned[key] then return end
    MV._warned[key] = true
    logf("Warn", fmt, ...)
end

-- Is repairing wanted at this window? Yes when the errand was a repair errand
-- (the quest engine asked for the `repair` preset because the gear is damaged;
-- the user pressed Travel > Repair), and yes at any other merchant the bot
-- opened while the one Repair switch (Settings > Inventory > Vendoring) is on:
-- the window is open and the walk is already paid for.
local function repairWanted(v)
    if v.service == "repair" then return true end
    local on = true
    pcall(function()
        if AA.VendorCfg then on = AA.VendorCfg:Get("repair") ~= false end
    end)
    return on
end

-- === THE PHASES ==========================================================
--
-- Each returns true to run the next phase in the SAME tick, false to wait.

local PHASE = {}

function PHASE.sell(v, t)
    local selling = false
    pcall(function()
        selling = AA.Selling and AA.Selling.IsSelling and AA.Selling:IsSelling() and true or false
    end)
    if selling then
        v.idleSince = nil
        if (t - v.at) < MV.cfg.SELL_MAX then return false end
        logf("Warn", "still selling after %ds -- moving on to the rest of the visit.",
            MV.cfg.SELL_MAX)
    else
        v.idleSince = v.idleSince or t
        if (t - v.idleSince) < MV.cfg.SELL_SETTLE then return false end
    end
    v.phase = "repair"
    return true
end

function PHASE.repair(v, t)
    v.phase = "buy"
    if not repairWanted(v) then
        logf("Debug", "repair is switched off (Settings > Inventory > Vendoring) -- not repairing here.")
        return true
    end
    -- Only a repair errand is owed an explanation; a food run that happens to
    -- be at a merchant who cannot repair is not a problem worth a Warn.
    local came = (v.service == "repair")
    if type(RepairAllItems) ~= "function" or type(CanMerchantRepair) ~= "function"
        or type(GetRepairAllCost) ~= "function" then
        warnOnce("nocall", "not repaired: the repair call is not available on this client "
            .. "(RepairAllItems=%s CanMerchantRepair=%s GetRepairAllCost=%s).",
            type(RepairAllItems), type(CanMerchantRepair), type(GetRepairAllCost))
        return true
    end
    local can = tri(CanMerchantRepair)
    if can == false then
        if came then
            -- A repair errand that ended at somebody who cannot: the errand is
            -- not over. _finish hands it on once the window is closed.
            v.noRepair = true
            logf("Warn", "not repaired: %s does not repair.", tostring(v.who or "this NPC"))
        else
            logf("Debug", "%s does not repair.", tostring(v.who or "this NPC"))
        end
        return true
    end
    if can == nil then
        warnOnce("can", "not repaired: whether this NPC repairs could not be read "
            .. "(CanMerchantRepair) -- not calling repair on a guess.")
        return true
    end
    local cost = readCost()
    if cost == nil then
        warnOnce("cost", "not repaired: the repair cost could not be read "
            .. "(GetRepairAllCost) -- not calling repair on a guess.")
        return true
    end
    if cost <= 0 then
        -- Nothing damaged, or the user's own auto-repair addon got there first.
        logf("Debug", "already repaired (the cost reads 0) -- nothing to do.")
        MV._short = nil
        return true
    end
    local money = readMoney()
    if money == nil then
        warnOnce("money", "not repaired: the character's money could not be read "
            .. "(GetMoney) -- not calling repair on a guess.")
        return true
    end
    -- The reserve (buy.reserve, "never spend below this") holds for repair too.
    if cost > money - MV._reserve() then
        -- PARTIAL REPAIR: what the purse can pay for, one item at a time.
        v.part = { cost0 = cost, money0 = money, tried = {}, done = {}, failed = {} }
        v.phase = "slot"
        return true
    end
    v.repairCost, v.repairTries = cost, 1
    unlocked("RepairAllItems")
    v.repairAt = t
    v.phase = "verify"
    return false
end

-- Every equipped slot that has durability reads full. nil when none could be
-- read. The second witness, for a client that stops answering the cost.
local function durabilityFull()
    local f = GetInventoryItemDurability
    if type(f) ~= "function" then return nil end
    local seen = 0
    for slot = 0, 18 do
        local okD, cur, max = pcall(f, slot)
        if okD and cur ~= nil then
            local c, m = num(cur), num(max)
            if c and m and m > 0 then
                seen = seen + 1
                if c < m then return false end
            end
        end
    end
    if seen == 0 then return nil end
    return true
end

function PHASE.verify(v, t)
    if (t - v.repairAt) < MV.cfg.REPAIR_GAP then return false end
    local cost = readCost()
    if cost == 0 or (cost == nil and durabilityFull() == true) then
        v.repaired = true
        MV._short = nil
        logf("Info", "repaired for %s.", MV._money(v.repairCost))
        v.phase = "buy"
        return true
    end
    if v.repairTries < MV.cfg.REPAIR_ATTEMPTS then
        v.repairTries = v.repairTries + 1
        unlocked("RepairAllItems")
        v.repairAt = t
        return false
    end
    logf("Warn", "not repaired: asked %d times and it did not take -- the cost still "
        .. "reads %s.", v.repairTries, cost and MV._money(cost) or "unreadable")
    v.phase = "buy"
    return true
end

-- === PARTIAL REPAIR (owner, 2026-11-22) ===================================
--
-- "why does the bot never repair whilst questing? the quester should ALWAYS
-- yield to sell, repair, buy ammo/food/water etc". Measured on War (warrior,
-- L9) that day: every worn item at 0%, the bill 3s 97c, 3s 18c in the purse.
-- The visit said "not repaired: cannot afford it" and went back to questing in
-- broken gear -- no armour, more deaths, a bigger bill -- and the quest engine
-- walked back to the vendor on its next cooldown to repair nothing again.
--
-- When the purse (less the buy.reserve) cannot pay Repair All, it pays for
-- single items, the most valuable slots first: main hand, chest, legs, head,
-- shoulders, then off hand (a warrior's shield), hands, feet, wrists, waist,
-- ranged. A slot whose share does not fit is passed over for a cheaper one
-- further down, so the money left buys armour rather than sitting there.
--
-- HOW ONE ITEM IS REPAIRED: ShowRepairCursor, PickupInventoryItem(slot),
-- HideRepairCursor -- the click a player makes on the paper doll in repair
-- mode. All three are functions on classic_beta (measured on War, 2026-11-22),
-- none is in AA.Engine.protected, so all three go through Unlock. NOT measured
-- with a merchant open: each click is judged by its OUTCOME (that slot's
-- durability reads full afterwards), never by the call returning.
--
-- WHAT ONE ITEM COSTS IS NOT READABLE HERE (measured on War, 2026-11-22):
-- C_TooltipInfo.GetInventoryItem throws "unable to find mixin or metatable
-- (ColorMixin)", and GameTooltip:SetInventoryItem answers ONE value (hasItem),
-- not the old classic hasItem, hasCooldown, repairCost. So each slot's cost is
-- ESTIMATED as its share of GetRepairAllCost, by missing durability x item
-- level (classic's repair price per point rises with item level). After every
-- click the bill is read again, so the next estimate is a share of what is
-- really left. A click the purse could not cover is refused by the game and
-- charges nothing; that slot is then known to cost more than the purse held.

MV.SLOT_ORDER = { 16, 5, 7, 1, 3, 17, 10, 8, 9, 6, 18 }
MV.SLOT_NAME = {
    [1] = "head", [2] = "neck", [3] = "shoulders", [4] = "shirt", [5] = "chest",
    [6] = "waist", [7] = "legs", [8] = "feet", [9] = "wrists", [10] = "hands",
    [11] = "ring", [12] = "ring", [13] = "trinket", [14] = "trinket", [15] = "back",
    [16] = "main hand", [17] = "off hand", [18] = "ranged",
}

-- Copper never to spend: the buy.reserve setting (aa/systems/buying.lua's
-- "never spend below this"), 0 when unset or unreadable.
function MV._reserve()
    local r
    pcall(function() r = AA.Config and AA.Config:Get("buy.reserve", 0) end)
    return tonumber(r) or 0
end

-- The damaged slots in repair order: SLOT_ORDER first, then any other damaged
-- slot by number. `items` is a list of { slot, ... }.
function MV._ordered(items)
    local have, out, placed = {}, {}, {}
    for i = 1, #items do have[items[i].slot] = true end
    for i = 1, #MV.SLOT_ORDER do
        local s = MV.SLOT_ORDER[i]
        if have[s] then out[#out + 1] = s; placed[s] = true end
    end
    local rest = {}
    for s in pairs(have) do if not placed[s] then rest[#rest + 1] = s end end
    table.sort(rest)
    for i = 1, #rest do out[#out + 1] = rest[i] end
    return out
end

-- THE PLAN (pure). items = { { slot, cur, max, ilvl }, ... } (damaged slots);
-- total = the bill for all of them; budget = copper that may be spent;
-- skip = { [slot] = true } already tried this visit; floor = { [slot] = copper }
-- the least a refused slot is known to cost. Returns
--   pick      { slot, est } -- the first slot in repair order whose estimate
--             fits the budget -- or nil
--   est       slot -> estimated copper
--   cheapest  the smallest estimate over the slots not skipped, or nil
-- An unreadable item level anywhere drops the level from every weight (equal
-- price per point) rather than mixing the two.
function MV.PlanPartial(items, total, budget, skip, floor)
    skip, floor = skip or {}, floor or {}
    total, budget = tonumber(total), tonumber(budget)
    if type(items) ~= "table" or #items == 0 or not (total and total > 0) then
        return nil, {}, nil
    end
    local useLvl = true
    for i = 1, #items do
        local l = tonumber(items[i].ilvl)
        if not (l and l > 0) then useLvl = false end
    end
    local w, sumW = {}, 0
    for i = 1, #items do
        local it = items[i]
        local wi = (it.max - it.cur) * (useLvl and tonumber(it.ilvl) or 1)
        if wi > 0 then w[it.slot] = wi; sumW = sumW + wi end
    end
    if sumW <= 0 then return nil, {}, nil end
    local est, cheapest = {}, nil
    for slot, wi in pairs(w) do
        local e = math.ceil(total * wi / sumW)
        if floor[slot] and floor[slot] > e then e = floor[slot] end
        est[slot] = e
        if not skip[slot] and (not cheapest or e < cheapest) then cheapest = e end
    end
    local order = MV._ordered(items)
    for i = 1, #order do
        local s = order[i]
        if est[s] and not skip[s] and budget and est[s] <= budget then
            return { slot = s, est = est[s] }, est, cheapest
        end
    end
    return nil, est, cheapest
end

local function itemLevel(slot)
    local lvl
    pcall(function()
        local id = GetInventoryItemID and GetInventoryItemID("player", slot)
        local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if id and get then lvl = num((select(4, get(id)))) end
    end)
    return lvl
end

local function slotDurability(slot)
    local f = GetInventoryItemDurability
    if type(f) ~= "function" then return nil end
    local okD, cur, max = pcall(f, slot)
    if not okD then return nil end
    return num(cur), num(max)
end

-- The damaged worn items, or nil when durability cannot be read at all.
local function damagedItems()
    if type(GetInventoryItemDurability) ~= "function" then return nil end
    local out = {}
    for slot = 1, 18 do
        local c, m = slotDurability(slot)
        if c and m and m > 0 and c < m then
            out[#out + 1] = { slot = slot, cur = c, max = m, ilvl = itemLevel(slot) }
        end
    end
    return out
end

local function slotNames(list)
    local n = {}
    for i = 1, #list do n[#n + 1] = MV.SLOT_NAME[list[i]] or ("slot " .. tostring(list[i])) end
    return table.concat(n, ", ")
end

-- The partial repair is over: say what was repaired and what was left, and
-- leave the next try waiting for the money the cheapest remaining item needs.
local function partEnd(v, items, cost, money)
    local p = v.part
    v.phase = "buy"
    local leftSlots, cheapest = {}, nil
    if items and #items > 0 and cost and cost > 0 then
        local _, _, ch = MV.PlanPartial(items, cost, nil, nil, p.floor)
        cheapest = ch
        leftSlots = MV._ordered(items)
    end
    if cheapest then
        MV._short = { need = cheapest, left = cost }
    elseif cost and cost > 0 then
        MV._short = { need = cost, left = cost }   -- no slot readable: wait for the whole bill
    else
        MV._short = nil
    end
    local nextTry = MV._short
        and (" The next repair trip waits until there is %s to spend."):format(MV._money(MV._short.need))
        or ""
    if #p.done > 0 then
        v.partRepaired = #p.done
        logf("Info", "partly repaired %s for %s; left: %s (%s still to pay, %s in the purse).%s",
            slotNames(p.done), MV._money(p.spent or 0),
            #leftSlots > 0 and slotNames(leftSlots) or "nothing",
            MV._money(cost or 0), MV._money(money or 0), nextTry)
    else
        logf("Warn", "not repaired: cannot afford it -- the repair is %s and there is %s%s; "
            .. "no single item fits either.%s",
            MV._money(p.cost0), MV._money(p.money0),
            MV._reserve() > 0 and (" (%s kept in reserve)"):format(MV._money(MV._reserve())) or "",
            nextTry)
    end
    return true
end

function PHASE.slot(v, t)
    local p = v.part
    p.floor = p.floor or {}
    local cost, money, items = readCost(), readMoney(), damagedItems()
    local pick
    if cost and cost > 0 and money and items and #items > 0 then
        pick = MV.PlanPartial(items, cost, money - MV._reserve(), p.tried, p.floor)
    end
    if not pick then return partEnd(v, items, cost, money) end
    p.tried[pick.slot] = true
    p.slot, p.est, p.before, p.budget = pick.slot, pick.est, cost, money - MV._reserve()
    if not unlocked("ShowRepairCursor") then
        warnOnce("noslot", "not repaired: the single-item repair (ShowRepairCursor) is not "
            .. "available on this client.")
        return partEnd(v, items, cost, money)
    end
    unlocked("PickupInventoryItem", pick.slot)
    unlocked("HideRepairCursor")
    v.repairAt = t
    v.phase = "slotcheck"
    return false
end

function PHASE.slotcheck(v, t)
    if (t - v.repairAt) < MV.cfg.REPAIR_GAP then return false end
    local p = v.part
    local c, m = slotDurability(p.slot)
    if c and m and c >= m then
        local after = readCost()
        p.done[#p.done + 1] = p.slot
        local paid = (after and p.before and p.before > after) and (p.before - after) or p.est
        p.spent = (p.spent or 0) + paid
    else
        -- Refused: it costs more than the purse held. Known from now on.
        p.failed[#p.failed + 1] = p.slot
        p.floor[p.slot] = math.max(p.est or 0, (p.budget or 0) + 1)
        logf("Debug", "repairing the %s did not take (estimated %s, %s to spend).",
            MV.SLOT_NAME[p.slot] or tostring(p.slot), MV._money(p.est), MV._money(p.budget))
    end
    v.phase = "slot"
    return true
end

-- A reason string while the last visit could not pay for the cheapest damaged
-- item and the purse has not grown to it since; nil otherwise. The quest engine
-- and the town stop ask this before walking anywhere to repair. Unreadable
-- money is a question: not held (the walk goes, as before).
function MV:RepairHeld()
    local s = MV._short
    if not s then return nil end
    local money = readMoney()
    if money == nil then return nil end
    local spend = money - MV._reserve()
    if spend >= s.need then
        MV._short = nil
        logf("Info", "there is %s to spend now, enough for the next item (about %s) -- "
            .. "repair trips are back on.", MV._money(spend), MV._money(s.need))
        return nil
    end
    return ("repair waits for money (%s more)"):format(MV._money(s.need - spend))
end

function PHASE.buy(v, t)
    if v.buyAt and (t - v.buyAt) < MV.cfg.BUY_GAP then return false end
    local why
    pcall(function()
        if AA.Buying and AA.Buying.Tick then why = AA.Buying:Tick() end
    end)
    if type(why) == "string" then
        v.bought = (v.bought or 0) + 1
        v.buyAt, v.status = t, why
        if v.bought < MV.cfg.BUY_MAX then return false end
        logf("Warn", "stopped buying after %d purchases -- the want was still not "
            .. "satisfied.", v.bought)
    end
    v.phase = "close"
    return true
end

function PHASE.close(v, t)
    v.phase = "closing"
    v.closeAt = t
    if not unlocked("CloseMerchant") then
        warnOnce("noclose", "the merchant window was left open: CloseMerchant is not "
            .. "available on this client.")
        MV:_finish("close unavailable")
        return false
    end
    return true
end

function PHASE.closing(v, t)
    if not merchantOpen() then
        v.closed = true
        MV:_finish("closed")
        return false
    end
    if (t - v.closeAt) >= MV.cfg.CLOSE_WAIT then
        logf("Warn", "asked the merchant window to close and it is still open after "
            .. "%ds -- carrying on.", MV.cfg.CLOSE_WAIT)
        MV:_finish("close did not take")
    end
    return false
end

local STATUS = {
    sell = "selling at the vendor",
    repair = "repairing at the merchant",
    verify = "repairing at the merchant",
    slot = "repairing at the merchant, one item at a time",
    slotcheck = "repairing at the merchant, one item at a time",
    buy = "buying at the merchant",
    close = "closing the merchant window",
    closing = "closing the merchant window",
}

-- === THE VISIT ===========================================================

-- Called by AA.Interact BEFORE it walks to a merchant: the last visit's report
-- must not be read as this one's if this one never arrives.
function MV:Prepare()
    self._last = nil
    pcall(function()
        if AA.Selling and AA.Selling.ForgetVisit then AA.Selling:ForgetVisit() end
    end)
    pcall(function()
        if AA.Buying and AA.Buying.NewVisit then AA.Buying:NewVisit() end
    end)
end

-- Called by AA.Interact when a merchant frame it was asked for is confirmed.
--   opts.service       the Interact preset's service ("repair", "vendor", ...)
--   opts.who           the NPC's name, for the log
--   opts.gossipBefore  a gossip menu was ALREADY up before the errand began
function MV:Begin(opts)
    opts = (type(opts) == "table") and opts or {}
    local t = 0
    pcall(function() t = GetTime() end)
    self._v = {
        phase = "sell", at = t,
        service = opts.service, who = opts.who,
        gossipBefore = opts.gossipBefore and true or false,
    }
    logf("Debug", "visit started at %s (%s).", tostring(opts.who or "a merchant"),
        tostring(opts.service or "?"))
    return true
end

function MV:_finish(how)
    local v = self._v
    if not v then return end
    self._v = nil
    -- A gossip menu the errand opened on the way to the merchant frame. One
    -- that was up before the errand began is somebody else's.
    if not v.gossipBefore and gossipOpen() then
        pcall(function()
            local G = C_GossipInfo
            if G and G.CloseGossip then G.CloseGossip()
            elseif CloseGossip then CloseGossip() end
        end)
    end
    self._last = { repaired = v.repaired and true or false, cost = v.repairCost,
                   bought = v.bought or 0, closed = v.closed and true or false, how = how,
                   noRepair = v.noRepair and true or false,
                   partial = v.partRepaired or 0 }
    logf("Debug", "visit over (%s): repaired=%s bought=%d closed=%s.", tostring(how),
        tostring(self._last.repaired), self._last.bought, tostring(self._last.closed))
    -- === THE REPAIRER DID NOT REPAIR: THE NEXT CANDIDATE (2026-10-13) =====
    --
    -- Whoever was chosen as a repairer -- by its title, by a guide, or out of
    -- the imported service list -- answered CanMerchantRepair() false. Selling
    -- and buying were still done here; the repair still is not. AA.Travel
    -- picks the next candidate from the same lookup (three per errand, then it
    -- says so once). Not when the window went away under us: somebody else has
    -- the character, and nothing further is started over the top of them.
    if v.noRepair and how ~= "window gone" then
        pcall(function()
            local T = AA.Travel
            if T and T.VisitFailed then T:VisitFailed("repair", v.who, "does not repair") end
        end)
    end
end

-- Drop the visit and DO NOTHING ELSE. This is STOP and the anti-AFK switch
-- (through Interact:Stop): no repair, no purchase, no close after it.
function MV:Abort(reason)
    if not self._v then return false end
    self._v = nil
    logf("Debug", "visit abandoned (%s).", tostring(reason or "stopped"))
    return true
end

-- A reason string while a visit is in hand, nil otherwise. Callers hold their
-- own tick on it and must not buy or repair over the top of it.
function MV:Hold()
    local v = self._v
    if not v then return nil end
    if v.phase == "buy" and v.status then return v.status end
    return STATUS[v.phase] or "at the merchant"
end

function MV:Active() return self._v ~= nil end
function MV:Last() return self._last end

function MV:Tick(t)
    local v = self._v
    if not v then return end
    if type(t) ~= "number" then
        t = v.at
        pcall(function() t = GetTime() end)
    end
    local closing = (v.phase == "close" or v.phase == "closing")
    if not closing then
        -- The window went away under us: the user closed it, or something
        -- walked the character off. Nothing left to do, and nothing to close.
        if not merchantOpen() then
            logf("Debug", "the merchant window closed during the visit -- ending it.")
            return self:_finish("window gone")
        end
        if (t - v.at) > self.cfg.VISIT_MAX then
            logf("Warn", "merchant visit gave up after %ds -- closing the window.",
                self.cfg.VISIT_MAX)
            v.phase = "close"
        end
    end
    -- At most one pass through each phase per tick.
    for _ = 1, 6 do
        v = self._v
        if not v then return end
        local step = PHASE[v.phase]
        if not step or not step(v, t) then return end
    end
end

function MV:Init()
    logf("Debug", "ready")
end

AA.MerchantVisit = MV
if AA.systems then table.insert(AA.systems, MV) end

-- Own ticker, like selling.lua: V2 has no central loop over AA.systems.
do
    local okF, ticker = pcall(function() return CreateFrame("Frame") end)
    if okF and ticker and ticker.SetScript then
        local last = 0
        ticker:SetScript("OnUpdate", function()
            if not MV._v then return end
            local now = GetTime()
            if now - last < 0.2 then return end
            last = now
            local ok, err = pcall(MV.Tick, MV, now)
            if not ok then logf("Error", "tick error: %s", tostring(err)) end
        end)
    end
end

return MV
