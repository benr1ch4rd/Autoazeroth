-- aa/systems/mailer.lua
-- AA.Mailer -- send whitelisted bag items to one recipient. The first
-- mail-SEND code in V2 (fishing rare drops design, 2026-10-18:
-- docs/superpowers/specs/2026-10-18-fishing-rare-drops-design.md).
--
-- === MEASURED ONCE, ON RETAIL ============================================
--
-- MD/02-engine/engine-architecture.md [ENG-4.11] marks mail-send and cursor
-- attach as soft-lock risks (from V1). Live 2026-10-31, retail 12.1.5.70575: one
-- 10g mail through this module, global SendMail and SetSendMailMoney through
-- Unlock. MAIL_SEND_SUCCESS fired and 100,030 copper left (10g plus 30c postage).
-- Arrival on the alt was not checked, that mail attached no item, and classic is
-- unmeasured. The feature it serves is default-OFF.
--
-- === THE ORDER, ONE STEP PER TICK ========================================
--
--   tab      switch the open MailFrame to its Send tab; confirm SendMailFrame
--   check    the send frame must start EMPTY -- an attachment we did not put
--            there means this is not our mail, and nothing is sent
--   attach   one whitelisted stack per tick. The slot's item id is RE-READ
--            right before attaching; an unreadable id is not mailed. Primary:
--            Unlock(C_Container.UseContainerItem, bag, slot) -- right-click
--            attaches while the SEND frame is shown (checked before EVERY
--            call, because the same call on the inbox tab would USE the item).
--            Fallback: PickupContainerItem + cursor check + ClickSendMailItemButton.
--   verify   every attached item's id is on the whitelist, or nothing is sent
--            (the frame is closed, which hands the attachments back)
--   send     Unlock(SendMail, recipient, subject, ""), then WAIT for
--            MAIL_SEND_SUCCESS before the next mail. MAIL_FAILED, a UI error or
--            no answer in SEND_WAIT ends the run as a failure -- no answer is
--            a question, never "it went".
--   close    CloseMail once no whitelisted item is left.
--
-- === GOLD (grinding v1, 2026-10-21) =====================================
--
-- `money` (copper) is optional. It is put on the FIRST mail of the run only,
-- with Unlock(SetSendMailMoney, money), right after the empty-frame check;
-- verify reads GetSendMailMoney() back and sends nothing unless it equals
-- `money` exactly -- an unreadable or different amount aborts the run. A run
-- with no whitelisted items and money > 0 sends one money-only mail. The
-- caller decides HOW MUCH (GrindLogic.MoneyToSend); this file never computes
-- an amount from a balance.
--
-- Abort(reason) drops everything and closes the frame: a half-built mail is
-- never sent (closing the frame returns its attachments to the bags).
local Host, AA = ...

local LOG = "Mailer"

local Mailer = {
    _run = nil,     -- the run in hand, nil when idle
}

Mailer.cfg = {
    TICK = 0.35,          -- s between steps
    MAX_ATTACH = 12,      -- ATTACHMENTS_MAX_SEND on retail; read live when present
    ATTACH_WAIT = 1.5,    -- s for an attach to show up in the send frame
    ATTACH_TRIES = 2,     -- per slot, primary then fallback
    SEND_WAIT = 15,       -- s for MAIL_SEND_SUCCESS / MAIL_FAILED
    UI_ERROR_GRACE = 3,   -- s a UI error waits for the send's own answer (retail)
    TAB_WAIT = 3,         -- s for the Send tab to show
    RUN_MAX = 240,        -- s for the whole run
}

local function logf(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then L[level](L, LOG, fmt, ...) end
end

local function isRetail()
    return AA.Flavour and AA.Flavour:IsRetail() or false
end

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return t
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
    if type(fn) ~= "function" then return false, "missing function" end
    local H = AA.Host
    if not (H and type(H.Unlock) == "function") then
        AA.Log:Debug("Mailer", "Unlock is unavailable; refusing a protected call.")
        return false, "Unlock unavailable"
    end
    return pcall(H.Unlock, fn, ...)
end

local function maxAttach()
    local n = AA.UnwrapNum and AA.UnwrapNum(ATTACHMENTS_MAX_SEND) or ATTACHMENTS_MAX_SEND
    n = tonumber(n)
    if n and n >= 1 and n <= 16 then return n end
    return Mailer.cfg.MAX_ATTACH
end

-- The item id in a send attachment slot: a number, false (empty), or nil
-- (could not tell).
local function attachedId(i)
    local id, empty
    pcall(function()
        local has = HasSendMailItem
        if type(has) == "function" then
            local h = has(i)
            if AA.Unwrap then h = AA.Unwrap(h) end
            if h == false or h == nil then empty = true return end
        end
        local get = GetSendMailItem
        if type(get) ~= "function" then return end
        local _, itemID = get(i)
        itemID = AA.UnwrapNum and AA.UnwrapNum(itemID) or itemID
        if type(itemID) == "number" then id = itemID end
    end)
    if empty then return false end
    return id
end

-- How many attachment slots are filled, and whether every reading was clean.
local function attachedCount()
    local n, clean = 0, true
    for i = 1, maxAttach() do
        local a = attachedId(i)
        if a == nil then clean = false elseif a ~= false then n = n + 1 end
    end
    return n, clean
end

local function freeAttachSlot()
    for i = 1, maxAttach() do
        if attachedId(i) == false then return i end
    end
    return nil
end

local function numBags()
    local n = AA.UnwrapNum and AA.UnwrapNum(NUM_BAG_SLOTS) or NUM_BAG_SLOTS
    return (type(n) == "number" and n >= 0) and n or 4
end

local function bagSlots(bag)
    local n = 0
    pcall(function()
        n = AA.UnwrapNum(C_Container.GetContainerNumSlots(bag)) or 0
    end)
    return n
end

-- id, locked for a bag slot. id nil = empty OR unreadable; either way it is
-- not mailed.
local function slotItem(bag, slot)
    local id, locked
    pcall(function()
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if type(info) ~= "table" then return end
        id = AA.UnwrapNum(info.itemID)
        locked = AA.SafeBool(true, function() return info.isLocked end)
    end)
    if type(id) ~= "number" then id = nil end
    return id, locked
end

local function cursorItem()
    local f = GetCursorInfo
    if type(f) ~= "function" then return nil end
    local ok, kind, id = pcall(f)
    if not ok then return nil end
    if AA.Unwrap then kind = AA.Unwrap(kind) end
    if kind == nil then return "empty" end
    if kind ~= "item" then return "other" end
    return AA.UnwrapNum and AA.UnwrapNum(id) or id
end

-- The first whitelisted, unlocked stack in the bags that this run has not
-- already tried and given up on. -> bag, slot, id or nil.
function Mailer:_nextItem(run)
    for bag = 0, numBags() do
        for slot = 1, bagSlots(bag) do
            local id, locked = slotItem(bag, slot)
            if id and run.whitelist[id] and not locked and not run.skip[bag .. ":" .. slot] then
                return bag, slot, id
            end
        end
    end
    return nil
end

-- Count of whitelisted stacks still in the bags (the caller's "is there
-- anything left to mail").
function Mailer:CountWhitelisted(whitelist)
    local n = 0
    if type(whitelist) ~= "table" then return 0 end
    for bag = 0, numBags() do
        for slot = 1, bagSlots(bag) do
            local id = slotItem(bag, slot)
            if id and whitelist[id] then n = n + 1 end
        end
    end
    return n
end

-- === EVENTS ==============================================================

local events = Host.CreateEventFrame("Frame")
pcall(function()
    events:RegisterEvent("MAIL_SEND_SUCCESS")
    events:RegisterEvent("MAIL_FAILED")
    events:RegisterEvent("MAIL_CLOSED")
    events:RegisterEvent("UI_ERROR_MESSAGE")
end)
events:SetScript("OnEvent", function(_, event, a1, a2)
    local run = Mailer._run
    if not run then return end
    if event == "MAIL_SEND_SUCCESS" then
        if run.step == "sending" then run.sentOk = true end
    elseif event == "MAIL_FAILED" then
        if run.step == "sending" then run.sendFailed = "the server refused the mail" end
    elseif event == "MAIL_CLOSED" then
        run.closedByClient = true
    elseif event == "UI_ERROR_MESSAGE" then
        if run.step == "sending" then
            local msg = a2
            if AA.Unwrap then pcall(function() msg = AA.Unwrap(msg) end) end
            if type(msg) == "string" and msg ~= "" then
                run.uiError = msg
                run.uiErrorAt = run.uiErrorAt or now()
            end
        end
    end
end)

-- === API =================================================================

-- opts = { recipient, subject, whitelist = { [id] = true }, money = copper | nil,
--          onDone = fn(ok, why, sent, copperSent) }
-- copperSent: the gold that actually left with a sent mail (0 when none did),
-- so a caller counting income can tell mailed gold from gold lost.
-- The caller must already have the MailFrame open (AA.Interact:Mailbox()).
function Mailer:Begin(opts)
    if self._run then return false, "already mailing" end
    opts = type(opts) == "table" and opts or {}
    if type(opts.recipient) ~= "string" or opts.recipient == "" then
        return false, "no recipient"
    end
    local money = tonumber(opts.money)
    if money and (money <= 0 or money ~= math.floor(money)) then money = nil end
    if type(opts.whitelist) ~= "table" then opts.whitelist = {} end
    if next(opts.whitelist) == nil and not money then
        return false, "empty whitelist"
    end
    if not shown("MailFrame") then return false, "the mailbox is not open" end
    local t = now()
    self._run = {
        recipient = opts.recipient,
        subject = (type(opts.subject) == "string" and opts.subject ~= "") and opts.subject or "Items",
        whitelist = opts.whitelist, onDone = opts.onDone,
        step = "tab", at = t, startedAt = t, nextAt = 0,
        sent = 0, attachedThisMail = 0, skip = {},
        money = money, moneySet = false, moneyPending = false,
    }
    logf("Info", "mailing whitelisted items to %s.", opts.recipient)
    return true
end

function Mailer:Busy() return self._run ~= nil end

local function closeMail()
    pcall(function()
        if AA.Host and AA.Host.CloseMail then unlocked(AA.Host.CloseMail) end
    end)
end

function Mailer:_finish(ok, why)
    local run = self._run
    if not run then return end
    self._run = nil
    closeMail()
    if ok then
        logf("Info", "done -- %d mail(s) sent to %s.", run.sent, run.recipient)
    else
        logf("Warn", "stopped after %d mail(s): %s", run.sent, tostring(why))
    end
    if run.onDone then
        local okC, err = pcall(run.onDone, ok and true or false, why, run.sent, run.copperSent or 0)
        if not okC then logf("Error", "onDone error: %s", tostring(err)) end
    end
end

-- Drop the run and close the frame. A half-built mail is never sent.
function Mailer:Abort(reason)
    if not self._run then return false end
    self:_finish(false, "aborted: " .. tostring(reason or "stopped"))
    return true
end

-- === THE STEPS ===========================================================

local STEP = {}

function STEP.tab(self, run, t)
    if shown("SendMailFrame") then run.step = "check" run.at = t return end
    if not run.tabTried then
        run.tabTried = true
        local ok = pcall(function()
            local f = AA.Host and AA.Host.MailFrameTab_OnClick
            if type(f) == "function" then f(nil, 2) end
        end)
        if not ok then unlocked(AA.Host and AA.Host.MailFrameTab_OnClick, nil, 2) end
        return
    end
    if t - run.at > self.cfg.TAB_WAIT then
        return self:_finish(false, "the Send tab never opened")
    end
end

function STEP.check(self, run, t)
    local n, clean = attachedCount()
    if not clean then return self:_finish(false, "the send attachments could not be read") end
    if n > 0 then
        return self:_finish(false, "the send frame already holds attachments that are not ours")
    end
    -- The gold goes on the first mail only (see GOLD above).
    if run.money and not run.moneySet then
        run.moneySet = true
        local okM = unlocked(AA.Host and AA.Host.SetSendMailMoney, run.money)
        if not okM then return self:_finish(false, "SetSendMailMoney could not be called") end
        run.moneyPending = true
    end
    run.step = "attach"
    run.attachedThisMail = 0
    run.at = t
end

function STEP.attach(self, run, t)
    if not shown("SendMailFrame") then
        return self:_finish(false, "the Send tab closed")
    end
    -- Waiting on the last attach to land.
    if run.pending then
        local p = run.pending
        local n = attachedCount()
        if n > p.before then
            run.pending = nil
            run.attachedThisMail = n
            return
        end
        if t - p.at < self.cfg.ATTACH_WAIT then return end
        -- Did not attach. Clear anything the fallback left on the cursor.
        if cursorItem() ~= "empty" then pcall(function() if ClearCursor then ClearCursor() end end) end
        p.tries = p.tries + 1
        if p.tries >= self.cfg.ATTACH_TRIES then
            logf("Warn", "could not attach the item in bag %d slot %d -- skipping it.", p.bag, p.slot)
            run.skip[p.bag .. ":" .. p.slot] = true
            run.pending = nil
            return
        end
        -- Fallback: pick up, prove the cursor holds THIS id, click a free slot.
        local id = slotItem(p.bag, p.slot)
        if id ~= p.id or not run.whitelist[id] then run.pending = nil return end
        if cursorItem() ~= "empty" then run.pending = nil return end
        local free = freeAttachSlot()
        if not free then run.pending = nil return end
        unlocked(C_Container and C_Container.PickupContainerItem, p.bag, p.slot)
        if cursorItem() ~= p.id then
            pcall(function() if ClearCursor then ClearCursor() end end)
            run.skip[p.bag .. ":" .. p.slot] = true
            run.pending = nil
            return
        end
        unlocked(AA.Host and AA.Host.ClickSendMailItemButton, free)
        p.at = t
        return
    end

    local n = attachedCount()
    run.attachedThisMail = n
    local bag, slot, id
    if n < maxAttach() then bag, slot, id = self:_nextItem(run) end
    if not bag then
        if n > 0 or run.moneyPending then run.step = "verify" run.at = t return end
        run.step = "close"
        return
    end
    -- RE-READ just before attaching (anti-goal: never mail an unlisted item).
    local again = slotItem(bag, slot)
    if again ~= id or not run.whitelist[again] then return end
    if not shown("SendMailFrame") then return self:_finish(false, "the Send tab closed") end
    run.pending = { bag = bag, slot = slot, id = id, before = n, at = t, tries = 0 }
    unlocked(C_Container and C_Container.UseContainerItem, bag, slot)
end

function STEP.verify(self, run, t)
    for i = 1, maxAttach() do
        local a = attachedId(i)
        if a == nil then return self:_finish(false, "an attachment could not be read -- not sending") end
        if a ~= false and not run.whitelist[a] then
            return self:_finish(false, ("attachment %d is item %d, which is not on the whitelist -- not sending"):format(i, a))
        end
    end
    -- Postage. Unreadable is left for the server to judge (it answers MAIL_FAILED).
    local price, money
    pcall(function() price = AA.UnwrapNum(GetSendMailPrice()) end)
    pcall(function() money = AA.UnwrapNum(GetMoney()) end)
    if type(price) == "number" and type(money) == "number" and money < price then
        return self:_finish(false, "cannot afford postage")
    end
    if run.moneyPending then
        local onFrame
        pcall(function() onFrame = AA.UnwrapNum(GetSendMailMoney()) end)
        if type(onFrame) ~= "number" then
            return self:_finish(false, "the gold on the send frame could not be read -- not sending")
        end
        if onFrame ~= run.money then
            return self:_finish(false, ("the send frame holds %d copper, not the %d asked for -- not sending")
                :format(onFrame, run.money))
        end
        -- Gold AND postage must be on hand; an unreadable balance is left to
        -- the server, as postage is above.
        if type(price) == "number" and type(money) == "number" and money < run.money + price then
            return self:_finish(false, "cannot afford the gold plus postage")
        end
    end
    run.step = "sending"
    run.at = t
    run.sentOk, run.sendFailed, run.uiError, run.uiErrorAt = nil, nil, nil, nil
    local ok = unlocked(AA.Host and AA.Host.SendMail, run.recipient, run.subject, "")
    if not ok then return self:_finish(false, "SendMail could not be called") end
end

function STEP.sending(self, run, t)
    if run.sentOk then
        run.sent = run.sent + 1
        if run.moneyPending then run.copperSent = (run.copperSent or 0) + run.money end
        run.moneyPending = false
        logf("Info", "mail %d sent to %s (%d attachment(s)).", run.sent, run.recipient, run.attachedThisMail)
        run.attachedThisMail = 0
        run.step = "attach"
        run.at = t
        return
    end
    -- Any red text on screen raises UI_ERROR_MESSAGE, and it says nothing about
    -- this mail. On retail the server's own answer gets a moment to arrive.
    local uiFailed = run.uiError
        and (not isRetail() or t - (run.uiErrorAt or t) >= self.cfg.UI_ERROR_GRACE)
    if run.sendFailed or uiFailed then
        return self:_finish(false, run.uiError or run.sendFailed)
    end
    if t - run.at > self.cfg.SEND_WAIT then
        return self:_finish(false, "no answer to the send")
    end
end

function STEP.close(self, run, t)
    self:_finish(true, "nothing left to mail")
end

function Mailer:Tick()
    local run = self._run
    if not run then return end
    local t = now()
    if t < (run.nextAt or 0) then return end
    run.nextAt = t + self.cfg.TICK
    -- Counted ahead of the gates: a mail that went must not be lost to a stop,
    -- combat or the frame closing in the same tick.
    if run.step == "sending" and run.sentOk and isRetail() then STEP.sending(self, run, t) end
    if AA.running ~= true then return self:Abort("bot stopped") end
    if AA.SafeBool(true, UnitAffectingCombat, "player") then return self:Abort("combat") end
    if not shown("MailFrame") or run.closedByClient then
        -- Mid-send the frame going away loses nothing: the server has the mail
        -- or it does not, and MAIL_SEND_SUCCESS has already been counted.
        return self:_finish(false, "the mailbox closed")
    end
    if t - run.startedAt > self.cfg.RUN_MAX then
        return self:_finish(false, "took longer than " .. self.cfg.RUN_MAX .. "s")
    end
    local step = STEP[run.step]
    if not step then return self:_finish(false, "bad step " .. tostring(run.step)) end
    step(self, run, t)
end

AA.Mailer = Mailer

do
    local okF, ticker = pcall(function() return CreateFrame("Frame") end)
    if okF and ticker and ticker.SetScript then
        ticker:SetScript("OnUpdate", function()
            if not Mailer._run then return end
            local ok, err = pcall(Mailer.Tick, Mailer)
            if not ok then
                logf("Error", "tick error: %s", tostring(err))
                pcall(function() Mailer:Abort("error") end)
            end
        end)
    end
end

return Mailer
