-- aa/systems/slave_trade.lua
-- AA.SlaveTrade -- the handover (spec section 5). A slave walks to its master,
-- opens a trade, places up to 6 WHITELISTED items and the money above its keep,
-- accepts, and repeats until nothing is left; then TD. A step that does not
-- happen in its time cancels the trade and says TF with the step's number.
--
-- Bag-item contract: { bag, slot, id, name, bound = bool, quest = bool }
-- Unknown flags (bound, quest) must be left nil and are never tradable.
-- Soulbound items (bound == true) and quest items (quest == true) are never traded.
-- The money path (_money) is measured on the live client before shipping --
-- SetTradeMoney is nil on classic_beta (Task 8).
local Host, AA = ...

local T = { name = "SlaveTrade" }
T.REASON = { NO_MASTER = 1, OPEN = 2, PLACE = 3, ACCEPT = 4, LEFT = 5, STOPPED = 6 }
T.cfg = { NEAR_YD = 5, WALK_SECS = 30, OPEN_SECS = 8, ACCEPT_SECS = 15, PLACE_GRACE = 1, ACCEPT_GRACE = 2, MAX_ITEMS = 6,
          REASK_YD = 3, REASK_SECS = 3 }
T.whitelist, T.keep = {}, 0

local logged_no_money = false

function T.Copper(g, s, c) return (tonumber(g) or 0) * 10000 + (tonumber(s) or 0) * 100 + (tonumber(c) or 0) end
function T.MoneyToGive(have, keep)
    have, keep = tonumber(have) or 0, tonumber(keep) or 0
    return have > keep and (have - keep) or 0
end
function T.Allowed(item, wl)
    if type(item) ~= "table" then return false end
    if item.bound ~= false or item.quest ~= false then return false end
    if type(wl) ~= "table" then return false end
    return wl[item.id] == true or (item.name ~= nil and wl[item.name] == true)
end
function T.Pick(items, wl)
    local out = {}
    for _, it in ipairs(items or {}) do
        if #out >= T.cfg.MAX_ITEMS then break end
        if T.Allowed(it, wl) then out[#out + 1] = it end
    end
    return out
end

local function countAllowed(items, wl)
    local count = 0
    for _, it in ipairs(items or {}) do
        if T.Allowed(it, wl) then count = count + 1 end
    end
    return count
end

-- === ONE CALL, THROUGH Unlock ===============================================
-- Unlock(fn, ...) returns fn's own returns, so `Unlock(f) or f()` called a
-- function with no return value (AcceptTrade) TWICE, the second time bare from
-- tainted code. Exactly one call: Unlock, or a refusal when there is none.
-- Returns true when the call did not throw.
function T.Call(fn, ...)
    if type(fn) ~= "function" then return false end
    local H = AA.Host
    local U = H and H.Unlock
    if type(U) == "function" then return (pcall(U, fn, ...)) end
    return false
end

local function unwrap(v) return (AA.Unwrap and AA.Unwrap(v)) or v end

-- === SEAMS (live versions) ================================================
function T._now() return (GetTime and GetTime()) or 0 end
function T._player() local ok, x, y, z = pcall(Host.ObjectPosition, "player") if ok then return x, y, z end end
-- Calls fn(unit) for each party1..4 / raid1..40 unit whose name (realm stripped) is `name`;
-- stops at the first non-nil result.
local function scanGroup(name, fn)
    for _, spec in ipairs({ { "party", 4 }, { "raid", 40 } }) do
        for i = 1, spec[2] do
            local u = spec[1] .. i
            local ok, n = pcall(UnitName, u)
            if ok and n and (n:match("^([^%-]+)") or n) == name then
                local r1, r2, r3 = fn(u)
                if r1 ~= nil then return r1, r2, r3 end
            end
        end
    end
end
function T._masterPos(name)
    return scanGroup(name, function(u)
        local ok, x, y, z = pcall(Host.ObjectPosition, u)
        if ok and x then return x, y, z end
    end)
end
function T._walk(x, y, z) pcall(function() AA.Navigation:MoveTo(x, y, z, function() end, nil, { owner = "slave" }) end) end
-- InitiateTrade takes a unit; the party token when the master is found, else the name.
function T._open(name)
    local unit = scanGroup(name, function(u) return u end)
    T.Call(InitiateTrade, unit or name)
end
function T._tradeOpen() local f = TradeFrame if f == nil then return nil end return (f.IsShown and f:IsShown()) and true or false end
-- What the cursor holds: "item", id -- or nil when it cannot be read.
function T._cursor()
    if type(GetCursorInfo) ~= "function" then return nil end
    local ok, kind, id = pcall(GetCursorInfo)
    if not ok then return nil end
    return unwrap(kind), unwrap(id)
end
function T._clearCursor() if type(ClearCursor) == "function" then T.Call(ClearCursor) end end
-- The cursor is cleared first, and the item goes into the slot only when the
-- cursor reads as THAT item: a failed pickup must never place whatever the
-- cursor already held (a non-whitelisted item). Unreadable cursor = no place.
function T._place(bag, slot, i, id)
    local CC = C_Container
    if type(CC) ~= "table" then return false end
    T._clearCursor()
    if not T.Call(CC.PickupContainerItem, bag, slot) then return false end
    local kind, held = T._cursor()
    if kind ~= "item" or held == nil or held ~= id then
        T._clearCursor()
        return false
    end
    return T.Call(ClickTradeButton, i)
end
function T._slotFilled(i)
    local ok, name = pcall(GetTradePlayerItemInfo, i)
    return ok and name and true or false
end
function T._moneyAvailable() return false end         -- Task 8 will measure availability and replace this
function T._money(copper) return nil end              -- nil: not available yet; false: tried and failed; true: success
function T._accept() return T.Call(AcceptTrade) end
function T._bag() return {} end                          -- filled by the script (bag scan) in Task 7
function T._have() local ok, m = pcall(GetMoney) return ok and m or 0 end
-- true: found in the group. false: we are definitely not grouped (the only LEFT evidence).
-- nil: grouped but name not found, or IsInGroup unreadable -- a question, not a no.
function T._inGroup(name)
    if scanGroup(name, function() return true end) then return true end
    local ok, inGroup = pcall(IsInGroup)
    if ok and inGroup == false then return false end
    return nil
end
function T._partner()
    local ok, name = pcall(function() return TradeFrameRecipientNameText:GetText() end)
    if ok and name then
        return (name and name:match("^([^%-]+)")) or name
    end
end
function T._cancel() T.Call(CancelTrade) end
-- Navigation's coalescer only absorbs a same-spot re-ask within 0.3 s, so a
-- 0.25 s tick opened a new nav leg every other call. Re-ask only when the
-- master has moved REASK_YD from the last ask, or REASK_SECS have passed.
local function walkTo(h, mx, my, mz, now)
    local a = h.ask
    if a and math.sqrt((a.x - mx) ^ 2 + (a.y - my) ^ 2) <= T.cfg.REASK_YD and now - a.t < T.cfg.REASK_SECS then
        return
    end
    T._walk(mx, my, mz)
    h.ask = { x = mx, y = my, t = now }
end

-- === THE SLAVE'S STEP MACHINE =============================================
local function say(code, arg) if AA.SlaveLink and AA.SlaveLink.Send then AA.SlaveLink:Send(code, arg) end end

local function clearPerRoundState(h)
    h.items_placed = nil
    h.placed_at = nil
    h.count_checked_at = nil
    h.before = nil
end

local function logNoMoneyOnce()
    if logged_no_money then return end
    logged_no_money = true
    AA.Log:Info("Slave", "money handover not available yet, items only")
end

function T:Begin(master)
    self._h = { master = master, phase = "walk", at = T._now() }
    -- Decided on every Begin: availability may change mid-session (Task 8).
    self._noMoney = not T._moneyAvailable()
    if self._noMoney then logNoMoneyOnce() end
end
function T:Active() return self._h ~= nil end

function T:Abort(reason)
    local h = self._h
    self._h = nil
    if T._tradeOpen() then T._cancel() end
    say("TF", tostring(reason))
    AA.Log:Warn("Slave", "trade with %s failed (step %s).", tostring(h and h.master), tostring(reason))
    return "failed"
end

function T:Tick()
    local h = self._h
    if not h then return nil end
    local now, c = T._now(), T.cfg
    local inGroup = T._inGroup(h.master)
    if inGroup == false then return self:Abort(T.REASON.LEFT) end
    local give = self._noMoney and 0 or T.MoneyToGive(T._have(), T.keep)
    local bag = T._bag()      -- ONE bag scan per tick, shared by every read below
    local items = T.Pick(bag, T.whitelist)
    if h.phase == "walk" then
        if #items == 0 and give == 0 then self._h = nil; say("TD"); return "done" end
        local mx, my, mz = T._masterPos(h.master)
        if mx == nil then
            if now - h.at > c.WALK_SECS then return self:Abort(T.REASON.NO_MASTER) end
            return "busy"
        end
        local px, py = T._player()
        if px == nil then return "busy" end
        if math.sqrt((px - mx) ^ 2 + (py - my) ^ 2) > c.NEAR_YD then
            if now - h.at > c.WALK_SECS then return self:Abort(T.REASON.NO_MASTER) end
            walkTo(h, mx, my, mz, now)
            return "busy"
        end
        T._open(h.master)
        h.phase, h.at = "open", now
        clearPerRoundState(h)
        return "busy"
    end
    if h.phase == "open" then
        local tradeOpen = T._tradeOpen()
        -- Window closed (false) or unreadable (nil): wait until OPEN_SECS, then abort
        if tradeOpen == false or tradeOpen == nil then
            if now - h.at > c.OPEN_SECS then return self:Abort(T.REASON.OPEN) end
            return "busy"
        end
        -- Window is open (true): check partner
        if tradeOpen == true then
            local partner = T._partner()
            if partner == nil then
                -- Partner not yet readable, wait until OPEN_SECS
                if now - h.at > c.OPEN_SECS then return self:Abort(T.REASON.OPEN) end
                return "busy"
            end
            if partner ~= h.master then
                -- Partner is someone else, cancel and abort immediately
                return self:Abort(T.REASON.OPEN)
            end
            -- Item i goes into trade slot i; place once per round.
            if not h.items_placed then
                for i, it in ipairs(items) do
                    if not T._place(it.bag, it.slot, i, it.id) then return self:Abort(T.REASON.PLACE) end
                end
                h.items_placed, h.placed_at = true, now
            end
            -- Every slot must read filled; the client may lag, so PLACE_GRACE before TF.
            local all_filled = true
            for i = 1, #items do
                if not T._slotFilled(i) then all_filled = false; break end
            end
            if not all_filled then
                if now - h.placed_at > c.PLACE_GRACE then return self:Abort(T.REASON.PLACE) end
                return "busy"
            end
            -- All slots filled: money. nil = no path (items only); false = tried and failed.
            if give > 0 then
                local money_result = T._money(give)
                if money_result == nil then
                    self._noMoney = true
                    logNoMoneyOnce()
                elseif money_result == false then
                    return self:Abort(T.REASON.PLACE)
                end
            end
            -- Snapshot BEFORE accepting: the evidence is a drop from this baseline,
            -- and a fast server may move the goods the instant we accept.
            h.before = { items = countAllowed(bag, T.whitelist), money = T._have() }
            T._accept()
            h.phase, h.at = "accept", now
            return "busy"
        end
    end
    if h.phase == "accept" then
        local tradeOpen = T._tradeOpen()
        if tradeOpen == false then
            local items_now = countAllowed(bag, T.whitelist)
            local money_now = T._have()
            if items_now < h.before.items or money_now < h.before.money then
                h.phase, h.at = "walk", now
                clearPerRoundState(h)
                return "busy"
            else
                -- Window closed but counts didn't change; allow grace period for slow updates
                if not h.count_checked_at then h.count_checked_at = now end
                if now - h.count_checked_at <= c.ACCEPT_GRACE then
                    return "busy"
                end
                return self:Abort(T.REASON.ACCEPT)
            end
        end
        if now - h.at > c.ACCEPT_SECS then return self:Abort(T.REASON.ACCEPT) end
        return "busy"
    end
    return "busy"
end

-- === THE MASTER'S SIDE ====================================================
function T:MasterAccept(sender, linked, active)
    return active == true and type(linked) == "table" and linked[sender] == true
end

function T:Init() end
AA.SlaveTrade = T
return T
