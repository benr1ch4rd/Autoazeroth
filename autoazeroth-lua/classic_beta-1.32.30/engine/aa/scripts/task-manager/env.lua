-- aa/scripts/task-manager/env.lua -- everything the Task Manager asks the GAME.
--
-- model.lua is pure; this installs TM.env with the live reads and actions.
-- Every read is pcall-guarded and laundered (AA.UnwrapNum / AA.Unwrap): an
-- unreadable value comes back nil and the condition simply does not fire.
--
-- Where each answer comes from (all existing V2 systems -- nothing re-invented):
--   script control   AA.ScriptManager:Load / GetActive + AA.StartBot / AA.StopBot
--                    (aa/systems/script_manager.lua, aa/core/halt.lua)
--   deaths           AA.Safety:DeathCount()   (PLAYER_DEAD since client load)
--   free bag slots   AA.Looting:FreeBagSlots()
--   travel+interact  AA.Interact:Run(target, done) -- finds the NPC within 500yd,
--                    walks there, interacts, confirms the frame opened
--   use an item      AA.Actions:UseItem(name)
--   bank deposit     C_Bank.AutoDepositItemsIntoBank(Enum.BankType.Character|
--                    Account) -- probed live 2026-09-15: C_Bank has it,
--                    Enum.BankType = { Character = 0, Guild = 1, Account = 2 }.
--                    It deposits what the bank tabs' own deposit settings allow
--                    (the in-game "deposit all reagents"/tab-filter behaviour).
local Host, AA = ...

local TM = AA.TaskManager
local LOG = "Task Manager"
local env = {}
TM.env = env

local function num(v)
    if AA.UnwrapNum then v = AA.UnwrapNum(v) end
    return type(v) == "number" and v or nil
end

-- A protected / hardware-gated global, the way the rest of the engine calls one:
-- the engine's protected table first, then the unlocker's Unlock, never bare.
local function protected(name, ...)
    local args = { ... }
    local done = false
    pcall(function()
        local prot = AA.Engine and AA.Engine.protected
        if prot and type(prot[name]) == "function" then
            prot[name](unpack(args))
            done = true
        end
    end)
    if done then return true end
    local H = AA.Host
    if not (H and type(H.Unlock) == "function" and type(H[name]) == "function") then
        if AA.Log then AA.Log:Debug(LOG, "%s refused: no Host.Unlock / Host.%s", tostring(name), tostring(name)) end
        return false
    end
    local ok = pcall(H.Unlock, H[name], unpack(args))
    return ok
end

-- ============================================================ clock + reads

function env.Now() return time() end
function env.Date(fmt, t) return date(fmt, t) end

function env.ItemCount(itemId)
    local n
    pcall(function()
        if C_Item and C_Item.GetItemCount then n = C_Item.GetItemCount(itemId)
        else n = GetItemCount(itemId) end
    end)
    return num(n) or 0
end

function env.Deaths()
    local d
    pcall(function() d = AA.Safety and AA.Safety:DeathCount() end)
    return num(d) or 0
end

function env.Gold()
    local g
    pcall(function() g = GetMoney() end)
    return num(g) or 0
end

function env.FreeBagSlots()
    local f
    pcall(function() f = AA.Looting and AA.Looting:FreeBagSlots() end)
    return num(f)
end

-- Lowest durability % across equipped items that have durability.
function env.DurabilityPct()
    local low
    for slot = 1, 19 do
        pcall(function()
            local cur, max = GetInventoryItemDurability(slot)
            cur, max = num(cur), num(max)
            if cur and max and max > 0 then
                local pct = 100 * cur / max
                if not low or pct < low then low = pct end
            end
        end)
    end
    return low
end

function env.Level()
    local l
    pcall(function() l = UnitLevel("player") end)
    return num(l)
end

function env.ScriptRunning() return AA.running == true end

-- ============================================================ scripts

-- Non-plugin scripts, for the "Add script" dropdown.
function env.ListScripts()
    local out = {}
    local SM = AA.ScriptManager
    if not (SM and SM.Discover) then return out end
    local ok, list = pcall(function() return SM:Discover() end)
    if not ok or type(list) ~= "table" then return out end
    for _, e in ipairs(list) do
        local isPlugin = false
        pcall(function() isPlugin = SM:IsPlugin(e) or (SM.IsData and SM:IsData(e)) end)
        if not isPlugin and e.slug then
            out[#out + 1] = { slug = e.slug, name = e.name or e.slug }
        end
    end
    table.sort(out, function(a, b) return tostring(a.name):lower() < tostring(b.name):lower() end)
    return out
end

-- Make `slug` the active script and run it. -> ok, err
function env.StartScript(slug)
    local SM = AA.ScriptManager
    if not SM then return false, "no ScriptManager" end
    local active
    pcall(function() active = SM:GetActive() end)
    if not (active and active.slug == slug) then
        local ok, err = SM:Load(slug)
        if not ok then return false, err end
    end
    if not AA.running then
        if type(AA.StartBot) ~= "function" then return false, "no AA.StartBot" end
        AA.StartBot()
    end
    if not AA.running then
        local why
        pcall(function() why = SM:StartBlockedReason(SM:GetActive()) end)
        return false, why or "the bot did not start"
    end
    return true
end

function env.StopScript(slug)
    if AA.running and type(AA.StopBot) == "function" then
        AA.StopBot("task manager: step complete")
    end
end

-- ============================================================ items

-- Harvest tables already map item id -> name for every gathered drop; reversed
-- once so a typed herb/ore/fish name resolves without the item cache.
local harvestByName
local function harvestLookup(lname)
    if not harvestByName then
        harvestByName = {}
        for _, key in ipairs({ "HerbNodes", "MiningNodes", "FishingPools" }) do
            local names = AA[key] and AA[key].itemName
            if type(names) == "table" then
                for id, nm in pairs(names) do harvestByName[tostring(nm):lower()] = id end
            end
            local info = AA[key] and AA[key].info
            if type(info) == "table" then
                for _, rec in pairs(info) do
                    for _, it in ipairs(rec.contents or {}) do
                        if it.name then harvestByName[tostring(it.name):lower()] = it.id end
                    end
                end
            end
        end
    end
    return harvestByName[lname]
end

local function nameOf(id)
    local nm
    pcall(function()
        nm = C_Item.GetItemNameByID(id)
        if AA.Unwrap then nm = AA.Unwrap(nm) end
    end)
    if type(nm) ~= "string" or nm == "" then
        nm = AA.ListWindow and AA.ListWindow.ItemName and AA.ListWindow.ItemName(id)
    end
    return (type(nm) == "string" and nm ~= "") and nm or ("item " .. tostring(id))
end

-- Text the user typed -> itemId, itemName (or nil). Accepts an item LINK
-- (shift-click), a bare id, or a name: C_Item.GetItemInfoInstant (works for any
-- item the client knows), then an item in the bags, then the harvest tables.
function env.ResolveItem(text)
    text = tostring(text or "")
    local id = tonumber(text:match("item:(%d+)")) or tonumber(text:match("^%s*(%d+)%s*$"))
    if id then return id, nameOf(id) end
    local name = text:gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return nil end
    pcall(function()
        local v = C_Item.GetItemInfoInstant(name)
        id = num(v)
    end)
    if not id and AA.Actions and AA.Actions._FindItemInBags then
        pcall(function()
            local _, _, info = AA.Actions:_FindItemInBags(name)
            id = info and num(info.itemID)
        end)
    end
    if not id then id = harvestLookup(name:lower()) end
    if id then return id, nameOf(id) end
    return nil
end

-- ============================================================ actions

local pending = {}   -- action id -> token, so Cancel can drop a late callback

local function after(sec, fn)
    if C_Timer and C_Timer.After then C_Timer.After(sec, fn) end
end

-- Poll `check()` every second until it returns true or `limit` seconds pass.
local function waitFor(check, limit, onDone)
    local t0 = time()
    local function step()
        local ok, res = pcall(check)
        if ok and res then return onDone(true) end
        if time() - t0 >= limit then return onDone(false) end
        after(1, step)
    end
    step()
end

local function isCasting()
    local c = false
    pcall(function() c = UnitCastingInfo("player") and true or false end)
    return c
end

local function interactThen(target, then_, done)
    if not (AA.Interact and AA.Interact.Run) then return done(false, "AA.Interact unavailable") end
    AA.Interact:Run(target, function(ok, why)
        if not ok then return done(false, "could not reach/open " .. target .. ": " .. tostring(why)) end
        then_(done)
    end)
end

local RUNNERS = {}

RUNNERS.hearthstone = function(arg, done)
    local item = (type(arg) == "string" and arg ~= "") and arg or "Hearthstone"
    if not (AA.Actions and AA.Actions.UseItem) then return done(false, "AA.Actions unavailable") end
    if AA.Navigation and AA.Navigation.Stop then pcall(function() AA.Navigation:Stop() end) end
    if not AA.Actions:UseItem(item) then return done(false, item .. " could not be used (cooldown / not in bags)") end
    -- The cast is ~10 s; then a loading screen. Done once the cast has run and ended.
    after(2, function()
        waitFor(function() return not isCasting() end, 20, function()
            after(5, function() done(true, "used " .. item) end)
        end)
    end)
end

RUNNERS.repair = function(_, done)
    interactThen("repair", function(d)
        local can = false
        pcall(function() can = CanMerchantRepair() and true or false end)
        if not can then return d(false, "this vendor cannot repair") end
        local ok = protected("RepairAllItems")
        after(1, function() d(ok, ok and "repaired" or "repair call refused") end)
    end, done)
end

RUNNERS.sell_junk = function(_, done)
    interactThen("vendor", function(d)
        -- AA.Selling sells on its own while a merchant is open (inventory.auto_sell).
        after(2, function()
            waitFor(function() return not (AA.Selling and AA.Selling:IsSelling()) end, 60, function()
                local sold
                pcall(function() sold = AA.Selling:SoldThisVisit() end)
                d(true, "vendor visited" .. (sold and (", sold " .. tostring(sold)) or ""))
            end)
        end)
    end, done)
end

local function deposit(bankType, label)
    return function(_, done)
        interactThen("bank", function(d)
            -- The FUNCTION REFERENCE through Unlock (a dotted name is not a
            -- global Unlock can resolve); refused when there is no Host.Unlock.
            local H = AA.Host
            local ok = false
            if H and type(H.Unlock) == "function" then
                ok = pcall(H.Unlock, C_Bank.AutoDepositItemsIntoBank, bankType)
            end
            after(2, function() d(ok, ok and ("deposited into " .. label) or ("deposit into " .. label .. " failed")) end)
        end, done)
    end
end
RUNNERS.bank_deposit = deposit(0, "bank")        -- Enum.BankType.Character
RUNNERS.warband_deposit = deposit(2, "warband bank") -- Enum.BankType.Account

RUNNERS.auction_house = function(_, done)
    interactThen("auction", function(d)
        -- aa/scripts/auto-auctionhouse.lua is still a scaffold: the house is
        -- reached and opened, nothing is posted. Said plainly in the log.
        d(true, "auction house opened (Auto Auctionhouse does not post yet)")
    end, done)
end

-- SWAP TO CHARACTER (2026-09-15). Needs the glue file installed in /load_glue/
-- (aa/scripts/task-manager/glue/aa_swap.lua, "Install swap glue" in the
-- window). Writes the handoff (queue + next step) and the glue request, stops
-- the queue here, and logs out; the glue enters the named character and
-- AA.TaskHandoff resumes the queue there. See aa/systems/task_handoff.lua.
local function logoutForSwap(H)
    after(2, function()
        if not protected("Logout") then H.Cancel("the logout was refused") end
    end)
end

RUNNERS.swap_character = function(arg, done)
    local H = AA.TaskHandoff
    if not H then return done(false, "AA.TaskHandoff unavailable") end
    if not H.GlueInstalled() then
        return done(false, "the swap glue is not installed -- press 'Install swap glue' in the Task Manager")
    end
    if AA.running and type(AA.StopBot) == "function" then AA.StopBot("task manager: swapping character") end
    local cur = TM.current
    local ok, err = H.Begin(arg, { queue = TM.Copy(TM:Queue()), resumeStep = (cur and cur.index or 0) + 1,
                                   lap = TM.lap })
    if not ok then return done(false, err) end
    done(true, "logging out to swap to " .. tostring(arg))
    TM:Stop("swapping to " .. tostring(arg))
    logoutForSwap(H)
end

RUNNERS.logout = function(_, done)
    local ok = protected("Logout")
    if TM.Stop then TM:Stop("logout step") end
    done(ok, ok and "logging out" or "logout refused")
end

function env.RunAction(id, arg, done)
    local run = RUNNERS[id]
    if not run then return done(false, "no runner for " .. tostring(id)) end
    local token = {}
    pending[id] = token
    local fired = false
    run(arg, function(ok, msg)
        if fired or pending[id] ~= token then return end
        fired = true
        pending[id] = nil
        done(ok, msg)
    end)
end

function env.CancelAction(id)
    pending[id] = nil
    pcall(function() if AA.Interact then AA.Interact:Stop("task manager timeout") end end)
end

-- ============================================================ characters

function env.ListCharacters()
    local H = AA.TaskHandoff
    if not H then return {} end
    return (H.Characters())
end

function env.GlueInstalled()
    return AA.TaskHandoff and AA.TaskHandoff.GlueInstalled() or false
end

local GLUE_SOURCE = AA.ROOT .. "aa/scripts/task-manager/glue/"

function env.InstallGlue()
    if not AA.TaskHandoff then return false, "AA.TaskHandoff unavailable" end
    return AA.TaskHandoff.InstallGlue(GLUE_SOURCE)
end

function env.UpdateGlue()
    return AA.TaskHandoff and AA.TaskHandoff.UpdateGlue(GLUE_SOURCE) or false
end

function env.TakeSwapFailure()
    return AA.TaskHandoff and AA.TaskHandoff.TakeFailure() or nil
end

-- Swap straight away, no queue involved. Stops anything running here first.
-- -> ok, err
function env.SwapNow(target)
    local H = AA.TaskHandoff
    if not H then return false, "AA.TaskHandoff unavailable" end
    if not H.GlueInstalled() then return false, "press 'Install swap glue' first" end
    if AA.SafeBool(true, UnitAffectingCombat, "player") then
        return false, "not while in combat"
    end
    local ok, err = H.Begin(target, nil)
    if not ok then return false, err end
    if TM:IsRunning() then TM:Stop("swapping to " .. tostring(target)) end
    if AA.running and type(AA.StopBot) == "function" then AA.StopBot("task manager: swapping character") end
    logoutForSwap(H)
    return true
end

-- A queue handed over by a swap FROM another character: install it and resume
-- at the step after the swap once the world has settled. -> true when resuming.
function env.ResumeHandoff()
    local H = AA.TaskHandoff
    local h = H and H.PendingForMe and H.PendingForMe()
    if not (h and type(h.queue) == "table" and type(h.queue.steps) == "table") then return false end
    H.Consume()
    TM.queue = h.queue
    env.SaveQueue(TM.queue)
    local step = tonumber(h.resumeStep) or 1
    AA.Log:Info(LOG, "Handoff from %s: resuming the queue at step %d in 15 s.", tostring(h.from), step)
    after(15, function()
        if TM:IsRunning() then return end
        local n = #TM.queue.steps
        if step > n then
            if not TM.queue.loop then
                AA.Log:Info(LOG, "Handoff: the swap was the last step, so the queue is finished.")
                return
            end
            step = 1
        end
        local ok, err = TM:Start(step)
        if ok then TM.lap = tonumber(h.lap) or 1
        else AA.Log:Warn(LOG, "Resuming after the handoff failed: %s.", tostring(err)) end
    end)
    return true
end

-- ============================================================ persistence

local CFG_QUEUE = "taskmanager.queue"

function env.SaveQueue(q)
    if AA.Config then
        AA.Config:Set(CFG_QUEUE, TM.Copy(q))
        pcall(function() AA.Config:Save() end)
    end
end

function env.LoadQueue()
    local q = AA.Config and AA.Config:Get(CFG_QUEUE)
    if type(q) == "table" and type(q.steps) == "table" then return TM.Copy(q) end
    return nil
end

return env
