-- aa/systems/grind_errands.lua -- AA.GrindErrands: a grinding town trip's
-- MAILBOX and BANK stops, and which merchant the trip goes to.
--
-- docs/superpowers/specs/2026-10-21-grinding-v1-design.md, D5, with the
-- owner's rulings of 2026-10-21 (the spec's top section):
--
--   WHEN    the quest engine's own vendor gate / town stop decide, with
--           Settings > Inventory > Vendoring. Nothing here starts a trip.
--   WHERE   the route's Vendor / Repair slot (VendorSlot); unset = the
--           gate's own nearest-NPC errand.
--   BEFORE  the merchant, as the gate is about to set off (BeforeVendor) --
--           or, when the bags are at Vendoring's own free-slot count and the
--           gate will not go (nothing the sell filter would sell: a bag of
--           cloth), on their own (FullBagsCheck), so a full bag of trade
--           goods still reaches the bank:
--             mailbox  with the route's Mailbox slot, Settings > Inventory
--                      "Enable Mail Items" on and a valid recipient there --
--                      the Mail Items list, plus gold above the keep amount
--             bank     with the route's Bank slot -- trade goods (class 7)
--           Mailbox first, then bank, so nothing mailed or banked is sold.
--
-- One stop at a time, driven from the quest engine's errand rung
-- (QuestEngine:_grindErrandRung -> GrindMode:ErrandTick -> Tick):
--
--   leg        Travel:GoToPoint to the slot, interact on arrival
--   walking    until MailFrame / BankFrame shows; Travel idle with no frame
--              is a failed leg, tried LEG_TRIES times, then the stop is
--              skipped with a Warn
--   mailing    AA.Mailer:Begin{ recipient, whitelist, money } until it ends
--   depositing one stack per tick, proved by the slot emptying
--   next       the following stop; after the last, the route cursor goes to
--              the nearest point and the gate goes on to the merchant
--
-- A NIL IS A QUESTION. Unreadable bags plan no stop; an unreadable balance
-- sends no gold; an item whose id, class, bound or quest flag cannot be read
-- is neither mailed nor banked (GrindLogic's vetoes).
local Host, AA = ...

local E = { name = "GrindErrands" }
AA.GrindErrands = E

local LOG = "Grinding"

E.cfg = {
    PRESTOP_HOLD_S = 300,   -- after a trip, the gate goes straight to the merchant
    LEG_TRIES = 3,          -- walks per stop before it is skipped (a fight or a loot can cut one short)
    LEG_MAX_S = 240,        -- one walk, start to frame
    IDLE_GRACE_S = 4,       -- Travel idle with no frame this long = a failed walk
    DEPOSIT_WAIT_S = 1.5,   -- s for a deposited stack to leave its slot
    DEPOSIT_STUCK = 2,      -- deposits in a row that did not move = bank full
    MAIL_MAX_S = 300,
    TRIP_FAILS_STOP = 2,    -- whole trips failing in a row stop the bot
    POSTAGE_GUESS = 30,     -- copper per mail, for PLANNING only (the real price is read at the box)
    FULL_CHECK_S = 10,      -- s between full-bag looks while no trip runs
}

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

local function cfgGet(key, def)
    local v
    pcall(function() v = AA.Config:Get(key, def) end)
    if v == nil then return def end
    return v
end

local function shown(name)
    local s = false
    pcall(function()
        local f = AA.Host[name]
        s = f and f.IsShown and f:IsShown() and true or false
    end)
    return s
end

local function unlocked(fn, ...)
    if type(fn) ~= "function" then return false end
    local Host = AA.Host
    if not (Host and type(Host.Unlock) == "function") then
        AA.Log:Debug(LOG, "Unlock is unavailable; refusing a protected call.")
        return false
    end
    return pcall(Host.Unlock, fn, ...)
end

local function unum(v)
    if AA.UnwrapNum then
        local ok, u = pcall(AA.UnwrapNum, v)
        if ok then return tonumber(u) end
        return nil
    end
    return tonumber(v)
end

local function inCombat()
    return AA.SafeBool and AA.SafeBool(true, UnitAffectingCombat, "player") or false
end

local function busyElsewhere()
    if inCombat() then return "in combat" end
    local looting, resting = false, false
    pcall(function() looting = AA.Looting and AA.Looting.HasWork and AA.Looting:HasWork() and true or false end)
    pcall(function() resting = AA.Rest and AA.Rest.IsResting and AA.Rest:IsResting() and true or false end)
    if looting then return "looting" end
    if resting then return "resting" end
    if AA.ConsumableUpkeep and AA.ConsumableUpkeep.IsBusy and AA.ConsumableUpkeep:IsBusy() then return "putting a weapon stone on" end
    return nil
end

-- Every bag stack as a Destroying._readSlot shape. -> items, clean (false when
-- a slot or the bag count could not be read).
function E._bagItems()
    local D = AA.Destroying
    if not (D and D._readSlot) then return {}, false end
    local nb = unum(NUM_BAG_SLOTS)
    if not nb or nb < 0 then return {}, false end
    local out, clean = {}, true
    for bag = 0, nb do
        local n
        pcall(function() n = unum(C_Container.GetContainerNumSlots(bag)) end)
        if not n then clean = false
        else
            for slot = 1, n do
                local it = D._readSlot(bag, slot)
                if it then out[#out + 1] = it end
            end
        end
    end
    return out, clean
end

local function myNameRealm()
    local name, realm
    pcall(function()
        local n = UnitName("player")
        if AA.Unwrap then n = AA.Unwrap(n) end
        if type(n) == "string" then name = n end
    end)
    pcall(function()
        local f = GetNormalizedRealmName or GetRealmName
        local r = f and f()
        if AA.Unwrap then r = AA.Unwrap(r) end
        if type(r) == "string" then realm = r end
    end)
    return name, realm
end

-- The Settings > Inventory mail configuration (owner ruling 1). ->
-- { on, recipient, recipientOk, why, whitelist = {[id]=true}, keepCopper }.
function E._mailSettings()
    local m = { on = cfgGet("inventory.mail_items", false) == true }
    local r = cfgGet("inventory.mail_recipient", "")
    m.recipient = type(r) == "string" and r:gsub("^%s+", ""):gsub("%s+$", "") or ""
    local L = AA.FishingRareLogic
    if L and L.ValidRecipient then
        local myName, myRealm = myNameRealm()
        m.recipientOk, m.why = L.ValidRecipient(m.recipient, myName, myRealm)
    else
        m.recipientOk, m.why = false, "recipient check unavailable"
    end
    m.whitelist = {}
    pcall(function()
        for _, id in ipairs(AA.Selling:List("mail") or {}) do
            id = tonumber(id)
            if id then m.whitelist[id] = true end
        end
    end)
    local g = tonumber(cfgGet("inventory.mail_gold_above", 0)) or 0
    m.keepCopper = (g > 0) and math.floor(g * 10000) or nil   -- nil: send no gold
    return m
end

local function money()
    local c
    pcall(function() c = unum(GetMoney()) end)
    return c
end

-- The facts GrindLogic.PreStops plans from.
function E:_facts(gm)
    local st = gm and gm._st
    local G = AA.GrindLogic
    local items, clean = E._bagItems()
    local m = E._mailSettings()
    local f = { slots = st and st.slots or {}, mailOn = m.on, recipientOk = m.recipientOk == true }
    if clean then
        local n = 0
        for _ in pairs(G.MailPick(items, m.whitelist)) do n = n + 1 end
        f.mailItems = n
        f.bankItems = #G.BankPick(items)
    end
    f.gold = m.keepCopper and G.MoneyToSend(money(), m.keepCopper, self.cfg.POSTAGE_GUESS) or 0
    return f, m
end

-- ---------------------------------------------------------------- the hooks

function E:Active() return self._trip ~= nil end

-- The vendor gate is about to start a merchant errand. -> a reason when the
-- mailbox / bank stops were started (the gate holds), else nil.
function E:BeforeVendor(gm, qe)
    if self._trip then return "town trip: " .. tostring(self._trip.what or "on the way") end
    local t = now()
    if self._holdUntil and t < self._holdUntil then return nil end
    if busyElsewhere() then return nil end
    local G = AA.GrindLogic
    if not (G and gm and gm._st) then return nil end
    local facts, m = self:_facts(gm)
    local slots = facts.slots or {}
    if slots.mailbox and m.on and not facts.recipientOk and not self._saidRecipient then
        self._saidRecipient = true
        AA.Log:Warn(LOG, "The route has a Mailbox, but the mail recipient in Settings > Inventory is not usable (%s), so not mailing.",
            tostring(m.why))
    end
    local stops = G.PreStops(facts)
    if #stops == 0 then return nil end
    return self:Begin(gm, stops, m)
end

-- Bags at Settings > Inventory > Vendoring's free-slot count (the SAME
-- threshold the vendor gate uses -- grinding has none of its own, ruling 4),
-- and a mailbox / bank stop would do something about it: start those stops.
-- Throttled; an unreadable free count (Looting answers 99) never triggers.
-- -> a reason when a trip started, else nil.
function E:FullBagsCheck(gm)
    if self._trip then return nil end
    local t = now()
    if self._fullAt and t - self._fullAt < self.cfg.FULL_CHECK_S then return nil end
    self._fullAt = t
    if self._holdUntil and t < self._holdUntil then return nil end
    local free, at
    pcall(function() free = unum(AA.Looting:FreeBagSlots()) end)
    pcall(function() at = tonumber(AA.VendorCfg:Get("free_slots")) end)
    at = at or 2
    if not free or free > at then return nil end
    return self:BeforeVendor(gm)
end

-- The route's merchant for a vendor-gate preset. -> slot, interact, mapId | nil.
function E:VendorSlot(gm, preset)
    local st = gm and gm._st
    if not st then return nil end
    local function stocks(slot, p)
        local book = cfgGet("buy.stock", nil)
        local seen = type(book) == "table" and type(slot.name) == "string" and book[slot.name] or nil
        if type(seen) ~= "table" then return nil end
        if p == "foodvendor" then
            -- Not a merchant the book says has none of the short axis (a
            -- baker for a drink shortfall): the gate's own search runs instead.
            local B = AA.Buying
            if seen.food == true and B and B.CanSupply then
                local okC, can = pcall(B.CanSupply, B, slot.name)
                if okC and can == false then return false end
            end
            return seen.food == true
        end
        for k in pairs(seen) do
            if type(k) == "string" and k:match("^ammo:%d+$") then return true end
        end
        return false
    end
    local slot, interact = AA.GrindLogic.VendorSlot(preset, st.slots, stocks)
    if not slot then return nil end
    return slot, interact, st.map
end

-- ---------------------------------------------------------------- the trip

function E:Begin(gm, stops, mail)
    if self._trip or type(stops) ~= "table" or #stops == 0 then return nil end
    local kinds = {}
    for i, s in ipairs(stops) do kinds[i] = s.kind end
    self._trip = { stops = stops, i = 1, phase = "leg", tries = 0, mail = mail or E._mailSettings(),
                   failed = 0, done = 0, what = table.concat(kinds, ", ") }
    AA.Log:Info(LOG, "Town trip: %s first, then the merchant.", self._trip.what)
    return "town trip: " .. self._trip.what
end

function E:Abort(reason)
    local trip = self._trip
    if not trip then return false end
    self._trip = nil
    -- A walk of ours to the mailbox / bank would otherwise run on after the
    -- grind is gone (QuestEngine:Stop only stops its OWN vendor walk).
    if trip.phase == "walking" then pcall(function() AA.Travel:Stop() end) end
    if AA.Mailer and AA.Mailer.Busy and AA.Mailer:Busy() then pcall(AA.Mailer.Abort, AA.Mailer, reason) end
    AA.Log:Info(LOG, "Town trip dropped (%s).", tostring(reason))
    return true
end

local FRAME = { mailbox = "MailFrame", bank = "BankFrame" }

local function travelBusy()
    local busy = false
    pcall(function()
        busy = (AA.Travel and AA.Travel.Busy and AA.Travel:Busy())
            or (AA.Navigation and AA.Navigation.IsNavigating and AA.Navigation:IsNavigating())
            or (AA.Interact and AA.Interact._busy) or false
    end)
    return busy and true or false
end

function E:_next(trip, okStop, why)
    local stop = trip.stops[trip.i]
    if okStop then trip.done = trip.done + 1
    else
        trip.failed = trip.failed + 1
        AA.Log:Warn(LOG, "Town trip: the %s stop was skipped (%s).", tostring(stop and stop.kind), tostring(why))
        trip.lastWhy = why
    end
    trip.i = trip.i + 1
    trip.phase, trip.tries, trip.at, trip.idleAt = "leg", 0, nil, nil
end

function E:_finish(gm, trip)
    self._trip = nil
    self._holdUntil = now() + self.cfg.PRESTOP_HOLD_S
    -- Back to the route at the point nearest where the trip left us.
    pcall(function()
        local st = gm._st
        local px, py = AA.ObjectManager:GetPlayerPosition()
        local i = AA.GrindLogic.Nearest(st.points, px, py)
        if i then st.cursor = i end
    end)
    if trip.done == 0 and trip.failed > 0 then
        self._tripFails = (self._tripFails or 0) + 1
        if self._tripFails >= self.cfg.TRIP_FAILS_STOP then
            self._tripFails = 0
            local why = "two town trips failed: " .. tostring(trip.lastWhy)
            AA.Log:Warn(LOG, "%s. Stopping.", why)
            pcall(function() C_Timer.After(0, function() pcall(AA.StopBot, "Grinding: " .. why) end) end)
        end
    else
        self._tripFails = 0
    end
    AA.Log:Info(LOG, "Town trip: %d of %d stop(s) done, on to the merchant if one is still wanted.",
        trip.done, #trip.stops)
end

-- -> a reason while a stop is in progress, nil when idle (or just finished).
function E:Tick(gm, qe)
    local trip = self._trip
    if not trip then return nil end
    if not (gm and gm._st) then self._trip = nil return nil end
    local t = now()
    local stop = trip.stops[trip.i]
    if not stop then self:_finish(gm, trip) return nil end
    local kind, slot = stop.kind, stop.slot
    local frame = FRAME[kind]

    if trip.phase == "leg" then
        if shown(frame) then trip.phase = "work" return "at the " .. kind end
        if trip.tries >= self.cfg.LEG_TRIES then
            self:_next(trip, false, ("could not reach the route's %s"):format(kind))
            return "town trip: next stop"
        end
        trip.tries = trip.tries + 1
        local okT, went, why = pcall(AA.Travel.GoToPoint, AA.Travel, slot.x, slot.y, slot.z, {
            label = "Route " .. kind, name = slot.name or kind,
            interact = (kind == "bank") and "bank" or "mailbox",
            unitName = (kind == "bank") and slot.name or nil,
            mapId = gm._st.map, source = "route slot" })
        if not (okT and went) then
            self:_next(trip, false, tostring(okT and why or went))
            return "town trip: next stop"
        end
        trip.phase, trip.at, trip.idleAt = "walking", t, nil
        return ("town trip: walking to the route's %s"):format(kind)
    end

    if trip.phase == "walking" then
        if shown(frame) then trip.phase = "work" return "at the " .. kind end
        if t - (trip.at or t) > self.cfg.LEG_MAX_S then
            pcall(function() AA.Travel:Stop() end)
            trip.phase = "leg"
            return "town trip: the walk took too long -- trying again"
        end
        if travelBusy() then trip.idleAt = nil return ("town trip: walking to the route's %s"):format(kind) end
        trip.idleAt = trip.idleAt or t
        if t - trip.idleAt < self.cfg.IDLE_GRACE_S then return ("town trip: at the route's %s"):format(kind) end
        trip.phase = "leg"
        return "town trip: the walk ended short -- trying again"
    end

    if trip.phase == "work" then
        if kind == "mailbox" then return self:_startMail(gm, trip, t) end
        trip.phase, trip.picks, trip.pi, trip.stuck, trip.pending = "depositing", nil, 1, 0, nil
        return "town trip: depositing at the bank"
    end

    if trip.phase == "mailing" then
        if trip.mailDone then
            local r = trip.mailDone
            self:_next(trip, r.ok, r.why)
            return "town trip: mail done"
        end
        if t - (trip.at or t) > self.cfg.MAIL_MAX_S then
            pcall(AA.Mailer.Abort, AA.Mailer, "took too long")
            self:_next(trip, false, "mailing took too long")
            return "town trip: next stop"
        end
        return "town trip: mailing to " .. tostring(trip.mail.recipient)
    end

    if trip.phase == "depositing" then return self:DepositTick(trip, t) end
    self:_next(trip, false, "bad phase " .. tostring(trip.phase))
    return "town trip: next stop"
end

function E:_startMail(gm, trip, t)
    local G = AA.GrindLogic
    local M = AA.Mailer
    local m = trip.mail
    if not (M and M.Begin) then self:_next(trip, false, "AA.Mailer is not loaded") return "town trip: next stop" end
    local items = E._bagItems()
    local wl = G.MailPick(items, m.whitelist)
    local n = 0
    for _ in pairs(wl) do n = n + 1 end
    -- Postage is per MAIL and a mail holds 12 STACKS: count stacks, not ids
    -- (13 stacks of Linen are two mails). Mailer attaches every stack of a
    -- listed id, so it is every bag stack with an id in wl; Mailer's own
    -- count is taken when it is larger (more postage = less gold sent,
    -- never a balance under the keep).
    local stacks = 0
    for _, it in ipairs(items) do
        if it and it.id and wl[it.id] then stacks = stacks + 1 end
    end
    if M.CountWhitelisted then
        local okC, c = pcall(M.CountWhitelisted, M, wl)
        c = okC and tonumber(c) or nil
        if c and c > stacks then stacks = c end
    end
    local copper = 0
    if m.keepCopper then
        local price
        pcall(function() price = unum(GetSendMailPrice()) end)
        local mails = math.max(1, math.ceil(stacks / 12))
        copper = G.MoneyToSend(money(), m.keepCopper, price and price * mails or nil)
    end
    if n == 0 and copper <= 0 then
        self:_next(trip, true)
        return "town trip: nothing to mail"
    end
    trip.phase, trip.at, trip.mailDone = "mailing", t, nil
    local okB, started, why = pcall(M.Begin, M, {
        recipient = m.recipient, subject = "Grinding", whitelist = wl,
        money = (copper > 0) and copper or nil,
        onDone = function(okM, whyM, _, copperSent)
            trip.mailDone = { ok = okM, why = whyM }
            -- Gold mailed is a transfer, not a loss: GrindStats adds it back.
            copperSent = tonumber(copperSent)
            if copperSent and copperSent > 0 and AA.GrindStats and AA.GrindStats.Mailed then
                pcall(AA.GrindStats.Mailed, AA.GrindStats, copperSent)
            end
        end,
    })
    if not (okB and started) then
        self:_next(trip, false, "the mail could not start: " .. tostring(okB and why or started))
        return "town trip: next stop"
    end
    AA.Log:Info(LOG, "Mailing %d stack(s)%s to %s.", stacks,
        copper > 0 and (" and %d copper"):format(copper) or "", tostring(m.recipient))
    return "town trip: mailing to " .. tostring(m.recipient)
end

-- A bag slot's item id: a number, false (empty), or nil (could not tell).
local function slotId(bag, slot)
    local okI, info = pcall(function() return C_Container.GetContainerItemInfo(bag, slot) end)
    if not okI then return nil end
    if info == nil then return false end
    if type(info) ~= "table" then return nil end
    return unum(info.itemID)
end

local function closeBank()
    local B = C_Bank
    if B and B.CloseBankFrame then unlocked(B.CloseBankFrame)
    elseif AA.Host and AA.Host.CloseBankFrame then unlocked(AA.Host.CloseBankFrame)
    else
        -- HideUIPanel drives Blizzard's UIPanel layout; a bare call from our
        -- tainted code taints it. Through Unlock, refused when absent.
        local bf
        pcall(function() bf = BankFrame end)
        if bf and AA.Host then unlocked(AA.Host.HideUIPanel, bf) end
    end
end

-- One deposit per tick: right-click (UseContainerItem) with the BANK frame
-- shown -- checked right before every call, because the same call with it
-- closed would USE the item. Each stack is proved by its slot emptying.
-- -> a reason, or "next stop" once done.
function E:DepositTick(trip, t)
    local G = AA.GrindLogic
    local D = AA.Destroying
    if not shown("BankFrame") then
        self:_next(trip, trip.deposited and trip.deposited > 0 or false, "the bank closed")
        return "town trip: next stop"
    end
    trip.deposited = trip.deposited or 0
    local p = trip.pending
    if p then
        local id = slotId(p.bag, p.slot)
        if id == false or (id ~= nil and id ~= p.id) then
            trip.deposited, trip.stuck, trip.pending = trip.deposited + 1, 0, nil
        elseif t - p.at >= self.cfg.DEPOSIT_WAIT_S then
            trip.stuck, trip.pending = trip.stuck + 1, nil
            if trip.stuck >= self.cfg.DEPOSIT_STUCK then
                AA.Log:Warn(LOG, "Two deposits in a row did not move, the bank looks full.")
                closeBank()
                self:_next(trip, trip.deposited > 0, "the bank is full")
                return "town trip: next stop"
            end
        else
            return "town trip: depositing"
        end
    end
    if not trip.picks then trip.picks = G.BankPick(E._bagItems()) end
    while trip.pi <= #trip.picks do
        local pk = trip.picks[trip.pi]
        trip.pi = trip.pi + 1
        -- Re-read right before: the stack must still be the one picked, and
        -- still pass the vetoes.
        local it = D and D._readSlot and D._readSlot(pk.bag, pk.slot)
        if it and it.id == pk.id and #G.BankPick({ it }) == 1 then
            if not shown("BankFrame") then break end
            trip.pending = { bag = pk.bag, slot = pk.slot, id = pk.id, at = t }
            unlocked(C_Container and C_Container.UseContainerItem, pk.bag, pk.slot)
            return "town trip: depositing"
        end
    end
    AA.Log:Info(LOG, "Deposited %d stack(s) at the bank.", trip.deposited)
    closeBank()
    self:_next(trip, true)
    return "town trip: next stop"
end

return E
