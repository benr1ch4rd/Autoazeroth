-- aa/systems/destroying.lua
-- Auto Destroy: delete listed items when the bags run out of room.
--
-- === WHY THIS IS A SEPARATE FILE FROM selling.lua ========================
--
-- The destroy LIST lives in selling.lua, because it shares that file's list
-- plumbing (listArray/listSet/listWrite) and its settings UI block for free.
-- The ACTING on it lives here, because AA.Selling must never delete anything --
-- a module called Selling that destroys items is a lie, and the one place in
-- this project that permanently removes a player's property should be the file
-- named after doing it.
--
-- === WHAT MAY BE DESTROYED ===============================================
--
-- Owner, 2026-09-20, asked directly: "we should only destroy what is in the
-- destroy list...".
--
-- So the list is the WHOLE predicate. There is deliberately NO quality cap, no
-- Never Sell veto, no quest-item block and no sell-price rule -- all of which
-- selling.lua applies to vendoring, and all of which were offered and declined.
-- Adding an item id to the list IS the consent.
--
-- State the consequence plainly rather than quietly guard against it: a
-- mistyped id destroys whatever that id turns out to be, and there is no undo.
-- The protection is the list, so the list has to be right.
--
-- === WHEN IT RUNS ========================================================
--
-- AA.running AND auto_destroy AND free bag slots at or below the threshold.
--
-- The AA.running gate is the owner's call and is the one real difference from
-- Auto Sell, which deliberately dropped its equivalent gate (selling.lua:465-473
-- -- "the toggle IS the consent"). Destroying is not vendoring: a wrong sell
-- costs the buyback window, a wrong destroy costs the item. So this one stays
-- behind the bot actually running, and never fires during manual play.
--
-- Needs no merchant, which is the entire point -- bags fill up mid-farm with
-- no vendor in reach, and that is exactly when this is wanted.
local Host, AA = ...

local LOG = "Destroying"

local Destroying = {
    _destroyed = 0,
    _lastAt    = 0,
    _pending   = nil,    -- {bag, slot, id, label} awaiting the confirm popup
    -- === THE DRAIN LATCH (owner, 2026-09-21) =============================
    --
    -- "when fishing and the destroy kicks in, the casting of fishing
    -- interrupts the destroy, can we destroy all the filtered items before
    -- continuing to fish?"
    --
    -- Two changes fall out of that one sentence, and this latch is both.
    --
    -- 1. DESTROY ALL OF THEM, not just enough. The old loop re-tested
    --    `freeSlots() > threshold` every tick, so it stopped the instant it
    --    was one slot over the line -- ~10 items out of a bag holding 130
    --    listed ones, and the bags were full again a minute later. Once the
    --    threshold TRIGGERS, this latch holds until nothing listed is left.
    --    The free-slot test is the TRIGGER, not the continuation condition.
    --
    -- 2. SOMETHING TO ASK. `HasWork()` below is what lets another system
    --    stand down while this runs -- fishing holds its cast on it. Without
    --    a public predicate every caller would re-derive the gate and they
    --    would drift.
    _draining     = false,
    _noWorkUntil  = 0,   -- backoff when the trigger fires with nothing to destroy
}

-- AA.Config has no RegisterDefaults (see looting.lua:45) -- defaults live here
-- and every read goes through cfg().
--
-- OFF by default, and the threshold is deliberately TIGHT (2). This only ever
-- fires when the bags are genuinely nearly full, so a user who switches it on
-- and walks away does not come back to an empty bag they did not need emptied.
local DEFAULTS = {
    auto_destroy       = false,
    destroy_free_slots = 2,
}

local function cfg(key)
    return AA.Config:Get("inventory." .. key, DEFAULTS[key])
end

local DESTROY_INTERVAL = 0.3   -- s between deletes: one item per tick, never a burst
-- Runaway guard, not a policy -- and it has to clear a FULL bag set now that a
-- drain runs to completion (5 bags of 32 plus a 16-slot backpack is 176). Raised
-- from 50, which a real drain hit legitimately: the owner's bags held 130 listed
-- items. The protection against destroying the wrong thing has never been this
-- number, it is the list (see the header).
local MAX_PER_PASS     = 200
-- How long to wait before re-arming after a trigger that found nothing to
-- destroy. Without it, full bags holding NO listed items re-trigger a full
-- 176-slot scan every 0.3 s forever.
local NO_WORK_BACKOFF  = 30

-- Free slots through AA.Looting, the one definition of it in the project.
-- Returns 99 when it cannot read the bags (looting.lua), and that sentinel
-- needs no special case here: it is above every sane threshold, so an
-- unreadable read simply never triggers a destroy. Failing toward "do nothing"
-- is the only acceptable direction for this feature.
local function freeSlots()
    if not AA.Looting or not AA.Looting.FreeBagSlots then return 99 end
    local ok, n = pcall(function() return AA.Looting:FreeBagSlots() end)
    if not ok or type(n) ~= "number" then return 99 end
    return n
end

local function numBags()
    local n = NUM_BAG_SLOTS
    return (type(n) == "number" and n) or 4
end

local function bagSlots(bag)
    local n = 0
    pcall(function()
        local C = C_Container
        if C and C.GetContainerNumSlots then
            n = AA.UnwrapNum(C.GetContainerNumSlots(bag)) or 0
        end
    end)
    return n
end

-- itemID + locked state for one slot. Values can be SECRET under taint, so
-- every read is unwrapped rather than compared raw (MD: midnight-secret-taint).
local function slotItem(bag, slot)
    local id, locked
    pcall(function()
        local C = C_Container
        if not (C and C.GetContainerItemInfo) then return end
        local info = C.GetContainerItemInfo(bag, slot)
        if type(info) ~= "table" then return end
        id = AA.UnwrapNum(info.itemID)
        locked = AA.SafeBool(false, function() return info.isLocked end)
    end)
    return id, locked
end

-- === THE CONFIRM POPUP ===================================================
--
-- The client makes you TYPE "DELETE" for a high-quality item. Owner chose to
-- auto-fill and confirm it, which is what makes the list fully authoritative.
--
-- DELETE_ITEM_CONFIRM_STRING is the LOCALISED word the box expects -- hardcoding
-- "DELETE" would silently fail on a non-English client, and the popup would sit
-- there forever with the destroy loop retrying behind it.
--
-- Tried every tick while enabled rather than only after a delete: the popup is
-- asynchronous, so there is no tick on which it is reliably already up.
local function confirmPopup()
    local handled = false
    pcall(function()
        local find = StaticPopup_FindVisible
        if not find then return end
        local p = find("DELETE_GOOD_ITEM") or find("DELETE_ITEM")
        if not p then return end
        local eb = p.editBox or (p.GetName and Host[(p:GetName() or "") .. "EditBox"])
        if eb and eb.SetText then
            eb:SetText(DELETE_ITEM_CONFIRM_STRING or "DELETE")
        end
        local click = StaticPopup_OnClick
        if click then click(p, 1) end
        handled = true
    end)
    return handled
end

local function clearCursor()
    pcall(function() if ClearCursor then ClearCursor() end end)
end

-- What the cursor holds: "empty", the item id it holds (number), "other" (a
-- spell, money, a non-item), or nil when it cannot be read. DeleteCursorItem
-- destroys WHATEVER is on the cursor, so the delete below only runs when this
-- reads back exactly the listed id -- an unreadable answer is never a yes.
function Destroying._cursorRead()
    local fn = GetCursorInfo
    if type(fn) ~= "function" then return nil end
    local ok, kind, id = pcall(fn)
    if not ok then return nil end
    if AA.Unwrap then kind = AA.Unwrap(kind) end
    if kind == nil then return "empty" end
    if kind ~= "item" then return "other" end
    local n = AA.UnwrapNum and AA.UnwrapNum(id) or (type(id) == "number" and id or nil)
    return n
end

-- === THE LIST ============================================================
--
-- Read through AA.Selling, which owns it. Absent list, absent Selling and a
-- non-number id all answer "not listed", so this refuses rather than errors.
--
-- THE MAIL VETO (2026-10-18, fishing rare drops design): an item on the Mail
-- Items list, or one a running rare-drop script mails, is never destroyed --
-- even if it is also on the destroy list. A veto that cannot be ASKED (Selling
-- without MailVeto, or the call erroring) is not a "no": the item is kept.
local function listed(id)
    if not id or not AA.Selling or not AA.Selling.ListHas then return false end
    local ok, yes = pcall(function() return AA.Selling:ListHas("destroy", id) end)
    if not (ok and yes) then return false end
    if not AA.Selling.MailVeto then return false end
    local okV, veto = pcall(function() return AA.Selling:MailVeto(id) end)
    if not okV or veto then return false end
    -- A PROFESSION TOOL IS NEVER DESTROYED (owner, 2026-11-19), even if it sits on the destroy list.
    -- A veto that cannot be asked is not a "no": the item is kept.
    if not AA.Selling.IsProfessionTool then return false end
    local okT, tool = pcall(AA.Selling.IsProfessionTool, id)
    if not okT or tool then return false end
    return true
end
Destroying._listed = listed   -- exposed for tools/test_fishing_rare.lua

-- === THE HOLD LATCH (2026-10-18, fishing rare drops design) ===============
--
-- Rare-drop fishing must MAIL before anything is destroyed (owner's order:
-- mail, then vendor/destroy). Without a hold, this module's own 0.2 s ticker
-- arms the drain the moment the threshold is crossed -- in place, before the
-- trip to the mailbox even starts. Hold(owner) stops the drain from arming;
-- Release(owner) lets it run again. Several owners can hold at once; the drain
-- is held while ANY of them does. A stopped bot clears every hold (update()).
function Destroying:Hold(owner)
    self._holds = self._holds or {}
    self._holds[tostring(owner or "?")] = true
end

function Destroying:Release(owner)
    if self._holds then self._holds[tostring(owner or "?")] = nil end
end

function Destroying:IsHeld()
    if not self._holds then return false end
    return next(self._holds) ~= nil
end

function Destroying:_label(id)
    if AA.Selling and AA.Selling.ItemLabel then
        local ok, s = pcall(function() return AA.Selling:ItemLabel(id) end)
        if ok and type(s) == "string" then return s end
    end
    return tostring(id)
end

-- One item per call. Re-scans from the first bag every time rather than walking
-- an index -- deleting mutates the bags underneath us, so a cached position is
-- wrong the moment a stack collapses (same reasoning as Selling:_sellNext).
function Destroying:_destroyNext()
    for bag = 0, numBags() do
        for slot = 1, bagSlots(bag) do
            local id, locked = slotItem(bag, slot)
            if id and not locked and listed(id) then
                local label = self:_label(id)
                -- THE CURSOR MUST BE EMPTY BEFORE AND HOLD THIS ID AFTER. Anything
                -- else -- something already held, a different item picked up, an
                -- unreadable cursor -- clears it and destroys nothing.
                if Destroying._cursorRead() ~= "empty" then
                    clearCursor()
                    AA.Log:Warn(LOG, "Cursor not empty (or unreadable) before destroying %s: "
                        .. "cleared it, destroyed nothing.", label)
                    return false
                end
                local ok, err = pcall(function()
                    local C = Host.C_Container
                    local pick = C and C.PickupContainerItem
                    if not pick then error("no C_Container.PickupContainerItem", 0) end
                    if type(Host.Unlock) ~= "function" then error("Host.Unlock unavailable", 0) end
                    Host.Unlock(pick, bag, slot)
                    local held = Destroying._cursorRead()
                    if held ~= id then
                        error(("the cursor holds %s, not the listed item %d -- not deleting")
                            :format(tostring(held), id), 0)
                    end
                    local del = Host.DeleteCursorItem
                    if not del then error("no DeleteCursorItem", 0) end
                    Host.Unlock(del)
                end)
                if not ok then
                    AA.Log:Error(LOG, "destroy failed at %d/%d (%s): %s",
                        bag, slot, label, tostring(err))
                    clearCursor()
                    return false
                end
                self._destroyed = self._destroyed + 1
                -- INFO: this is destruction, and the log is the only record
                -- that it happened. Named, not counted.
                AA.Log:Info(LOG, "Destroyed %s (bag %d slot %d).", label, bag, slot)
                return true
            end
        end
    end
    return false
end

-- Is a drain running, or about to be? This is the public question, and the
-- ONLY one another system should ask -- see the latch comment on the table.
--
-- It is deliberately cheap: it reports the latch this module already
-- maintains rather than re-scanning the bags, so a caller can poll it every
-- frame. It answers false the moment the drain finds nothing left, which is
-- what stops a waiting caller waiting forever.
function Destroying:HasWork()
    return self._draining == true
end

-- Arm the drain if the bags have crossed the threshold. Split out so `update`
-- reads as trigger -> drain and the two cannot be confused for each other.
function Destroying:_shouldArm(now)
    if self._draining then return true end
    if now < (self._noWorkUntil or 0) then return false end
    local threshold = tonumber(cfg("destroy_free_slots")) or DEFAULTS.destroy_free_slots
    return freeSlots() <= threshold
end

function Destroying:update()
    if cfg("auto_destroy") ~= true then
        self._draining = false
        return
    end
    -- Bot-running only (owner). Unlike Auto Sell, the toggle alone is not
    -- consent enough for something with no undo.
    if AA.running ~= true then
        -- Drop the latch too: a stopped bot must not leave another system
        -- (fishing) holding for a drain that can no longer run.
        self._draining = false
        self._holds = nil
        return
    end

    -- Held by a caller that has to act first (rare-drop fishing's mail trip).
    -- Drop the latch so HasWork() answers false and nobody waits on a drain
    -- that is not allowed to run.
    if self:IsHeld() then
        self._draining = false
        return
    end

    -- Before anything else: a popup left up would block every later delete.
    if confirmPopup() then return end

    local now = GetTime()

    if not self:_shouldArm(now) then
        self._draining = false
        self._destroyed = 0
        return
    end

    if not self._draining then
        self._draining = true
        self._destroyed = 0
        AA.Log:Info(LOG, "Bags at %d free, destroying every listed item before carrying on.",
            freeSlots())
    end

    -- Runaway guard. Ends the drain rather than merely pausing it, so a caller
    -- waiting on HasWork() is released instead of hanging on a capped pass.
    if self._destroyed >= MAX_PER_PASS then
        AA.Log:Warn(LOG, "Stopped at the %d-item guard. Run it again if more remain.",
            MAX_PER_PASS)
        self._draining = false
        self._noWorkUntil = now + NO_WORK_BACKOFF
        return
    end

    if now - self._lastAt < DESTROY_INTERVAL then return end
    self._lastAt = now

    -- DRAIN TO EMPTY. _destroyNext answers false when no listed item is left
    -- in the bags, and that -- not the free-slot count -- is what ends it.
    -- It also answers false when a delete ERRORED, and ending the drain is the
    -- right response to that too: the backoff below stops it retrying a
    -- failing delete in a hot loop, and the error is already logged by name.
    if not self:_destroyNext() then
        if self._destroyed > 0 then
            AA.Log:Info(LOG, "Destroyed %d item(s); %d bag slots free.",
                self._destroyed, freeSlots())
        end
        self._draining = false
        -- Back off even on a successful drain: if the bags are still at or
        -- below the threshold (all the remaining items are unlisted) the
        -- trigger is still true and would re-scan every tick.
        self._noWorkUntil = now + NO_WORK_BACKOFF
        self._destroyed = 0
    end
end

-- === MAKING ROOM FOR A QUEST ITEM (owner, 2026-10-20) ====================
--
-- "the bot just killed Benedict, all good, but it didnt loot the key due to
-- full bags, at this point the bot should defo sacrifice a junk item for a
-- quest item lol!"
--
-- THE ONE EXCEPTION TO "ONLY THE DESTROY LIST" (header), asked for by name and
-- deliberately narrow: it runs ONLY when a loot window that is open right now
-- holds a quest item and the bags have no free slot (AA.Looting decides that
-- and calls SacrificeForQuestLoot), it removes ONE item per call, and what it
-- may pick is far tighter than the destroy list is:
--
--   tier 1   grey (quality 0), or anything already on the destroy list
--   tier 2   white (quality 1) with a real vendor price, that is none of the
--            things a bot needs (below)
--   tier 3   white trade goods -- cloth, meat, leather: a profession may want
--            them, so they go only after every other white
--
-- Lowest tier first, then the lowest TOTAL vendor value (price x count).
--
-- NEVER picked, whatever its quality: a quest item (the item's own quest flag,
-- its quest id, or item class 12 Quest / 13 Key), anything on the Never Sell,
-- Mail Items or Notable Loot lists, the Hearthstone and profession tools, food,
-- drink, potions and every other consumable (class 0, or anything
-- AA.Consumables says restores health or mana), ammo and quivers, bags,
-- reagents (totems, reagent class), recipes, miscellaneous whites, soulbound
-- gear, fishing poles, openable containers, a locked slot, and quality 2+.
-- An unreadable quality, class or quest flag is a QUESTION, so it keeps the
-- item -- a nil is never a yes for something with no undo.

local SACRIFICE_NEVER_IDS = {
    [6948] = true,                                   -- Hearthstone
    [2901] = true, [5956] = true, [7005] = true,     -- Mining Pick, Blacksmith Hammer, Skinning Knife
    [6218] = true, [6339] = true, [11130] = true,    -- runed enchanting rods
    [11145] = true, [16207] = true,
    [6219] = true, [10498] = true,                   -- Arclight Spanner, Gyromatic Micro-Adjustor
    [4471] = true, [5060] = true,                    -- Flint and Tinder, Thieves' Tools
    [20815] = true, [20824] = true,                  -- Jeweler's Kit, Simple Grinder
    [5175] = true, [5176] = true,                    -- shaman Earth / Fire Totem
    [5177] = true, [5178] = true,                    -- shaman Water / Air Totem
}
Destroying.SACRIFICE_NEVER_IDS = SACRIFICE_NEVER_IDS

local CLASS_CONSUMABLE, CLASS_CONTAINER, CLASS_WEAPON, CLASS_ARMOR = 0, 1, 2, 4
local CLASS_REAGENT, CLASS_PROJECTILE, CLASS_TRADE, CLASS_RECIPE = 5, 6, 7, 9
local CLASS_QUIVER, CLASS_QUEST, CLASS_KEY, CLASS_MISC = 11, 12, 13, 15
local SUBCLASS_FISHING_POLE = 20

-- One list question. A missing function reads as "no" (nil); one that ERRORS
-- reads as "unknown", which is truthy -- so a veto that could not be asked keeps.
local function asker(lists)
    return function(name, arg)
        local f = lists[name]
        if type(f) ~= "function" then return nil end
        local ok, v = pcall(f, arg)
        if not ok then return "unknown" end
        return v
    end
end

-- The vetoes that apply to an item of ANY quality. nil = no veto, else the
-- reason it is kept. `lists.questNamed` (optional, function(name) -> true /
-- false / nil) is the quest-LOG check: named by an objective of a quest in the
-- log. Only a definite false passes it; nil (log unreadable) keeps.
local function vetoes(it, ask, lists)
    if type(it) ~= "table" or type(it.id) ~= "number" then return "unreadable id" end
    if it.locked then return "locked" end
    if it.quest == nil then return "quest flag unreadable" end
    if it.quest == true or (type(it.questID) == "number" and it.questID > 0) then
        return "quest item"
    end
    if it.classID == CLASS_QUEST or it.classID == CLASS_KEY then return "quest item" end
    if SACRIFICE_NEVER_IDS[it.id] then return "hearthstone / profession tool / totem" end
    if ask("never", it.id) then return "on the Never Sell list" end
    if ask("mail", it.id) then return "on the Mail Items list" end
    if ask("notable", it.id) then return "on the Notable Loot list" end
    if it.hasLoot then return "openable" end
    if type(lists.questNamed) == "function" then
        if type(it.name) ~= "string" or it.name == "" then return "unreadable name" end
        local v = ask("questNamed", it.name)
        if v == true then return "named by a quest in the log" end
        if v ~= false then return "quest log unreadable" end
    end
    return nil
end

-- The vetoes alone, for a caller with its own quality rule (aa/systems/
-- quest_arms.lua: a guide-named destroy). nil = no veto, else the reason.
function Destroying.Vetoes(it, lists)
    lists = lists or {}
    return vetoes(it, asker(lists), lists)
end

-- The white-only rules: kind ("gear" / "trade" / "other") or nil, reason.
-- Assumes vetoes() already passed and the item IS white (quality 1).
local function whiteKind(it, ask)
    if type(it.price) ~= "number" or it.price <= 0 then return nil, "no vendor value" end
    if type(it.classID) ~= "number" then return nil, "unreadable class" end
    local r = ask("restores", it.id)
    if r ~= nil and r ~= false then return nil, "food / drink / potion" end
    local c = it.classID
    if c == CLASS_CONSUMABLE then return nil, "consumable" end
    if c == CLASS_CONTAINER then return nil, "bag" end
    if c == CLASS_PROJECTILE or c == CLASS_QUIVER then return nil, "ammo" end
    if c == CLASS_REAGENT or c == CLASS_MISC then return nil, "reagent / misc" end
    if c == CLASS_RECIPE then return nil, "recipe" end
    if c == CLASS_WEAPON or c == CLASS_ARMOR then
        if it.bound ~= false then return nil, "soulbound (or unreadable) gear" end
        if c == CLASS_WEAPON and it.subclassID == SUBCLASS_FISHING_POLE then
            return nil, "fishing pole"
        end
        return "gear"
    end
    if c == CLASS_TRADE then return "trade" end
    return "other"
end

-- PURE, SHARED with aa/systems/selling.lua (owner, 2026-10-20: sell white
-- vendor trash "but NOT quest items!"). Is this WHITE item expendable -- none
-- of the things a bot needs? Returns kind ("gear" | "trade" | "other") or nil
-- plus the reason it is kept. The CALLER decides which kinds it acts on:
-- a sacrifice takes all three (trade last), a sale takes far fewer.
-- An item that is not white (or whose quality is unreadable) is kept.
function Destroying.ExpendableWhite(it, lists)
    lists = lists or {}
    local ask = asker(lists)
    local why = vetoes(it, ask, lists)
    if why then return nil, why end
    if type(it.quality) ~= "number" then return nil, "unreadable quality" end
    if it.quality ~= 1 then return nil, "not white" end
    return whiteKind(it, ask)
end

-- PURE. One bag item's facts -> tier (1..3) or nil, plus the reason it is kept.
-- `it` = { id, quality, count, price, classID, subclassID, bound, locked,
-- quest (true/false/nil), questID, hasLoot, name }. `lists` = { never, mail,
-- notable, destroy, restores, questNamed? } -- each a function; a missing one
-- reads as "no".
function Destroying.SacrificeTier(it, lists)
    lists = lists or {}
    local ask = asker(lists)
    local why = vetoes(it, ask, lists)
    if why then return nil, why end
    if type(it.quality) ~= "number" then return nil, "unreadable quality" end
    if it.quality >= 2 then return nil, "uncommon or better" end
    if ask("destroy", it.id) == true then return 1 end
    if it.quality == 0 then return 1 end
    -- White from here on: the shared rules.
    local kind, wwhy = whiteKind(it, ask)
    if not kind then return nil, wwhy end
    if kind == "trade" then return 3 end
    return 2
end

-- PURE. The item to sacrifice from a list of read bag items, or nil (plus the
-- per-item keep reasons, for the log). Lowest tier, then lowest total value,
-- then the earliest bag/slot so the answer is stable.
function Destroying.PickSacrifice(items, lists)
    local best, bestTier, bestValue
    for i = 1, #(items or {}) do
        local it = items[i]
        local tier = Destroying.SacrificeTier(it, lists)
        if tier then
            local value = (tonumber(it.price) or 0) * (tonumber(it.count) or 1)
            if not best or tier < bestTier or (tier == bestTier and value < bestValue) then
                best, bestTier, bestValue = it, tier, value
            end
        end
    end
    return best, bestTier, bestValue
end

-- === REPLACE WITH A QUEST ITEM, LOWEST VALUE (owner, 2026-11-07) ==========
--
-- Questing > Settings "Replace items with quest items (lowest value)", key
-- quest.engine.replaceLowestValue, default OFF. When ON and PickSacrifice found
-- no junk, the cheapest holding goes instead of the quest item being left on the
-- corpse. Value = vendor price x stack (the LOF addon's approach; AA has no
-- auction source). Everything vetoes() keeps stays kept, plus: epic+ quality,
-- anything whose price or class could not be read or is 0, consumables, bags,
-- ammo, reagents, miscellaneous (pets, mounts, keys), recipes, soulbound or
-- bound-unreadable gear, fishing poles, and gear unless opts.isUpgrade(it)
-- answers a definite false (no answer, or nil, keeps it). A nil is a question.
Destroying.REPLACE_KEY = "quest.engine.replaceLowestValue"

function Destroying.ReplaceEnabled()
    if not (AA.Config and AA.Config.Get) then return false end
    local ok, v = pcall(function() return AA.Config:Get(Destroying.REPLACE_KEY, false) end)
    return ok and v == true
end

-- PURE. The cheapest replaceable item, or nil. Items in PickSacrifice's shape.
function Destroying.PickLowestValue(items, lists, opts)
    lists = lists or {}
    local ask = asker(lists)
    local isUpgrade = type(opts) == "table" and opts.isUpgrade or nil
    local best, bestValue
    for i = 1, #(items or {}) do
        local it = items[i]
        local keep = vetoes(it, ask, lists)
        if not keep then
            local q, c, p = it.quality, it.classID, it.price
            if type(q) ~= "number" or q >= 4 then keep = true
            elseif type(p) ~= "number" or p <= 0 then keep = true
            elseif type(c) ~= "number" then keep = true
            elseif c == CLASS_CONSUMABLE or c == CLASS_CONTAINER or c == CLASS_PROJECTILE
                or c == CLASS_QUIVER or c == CLASS_REAGENT or c == CLASS_MISC
                or c == CLASS_RECIPE then keep = true
            else
                local r = ask("restores", it.id)
                if r ~= nil and r ~= false then keep = true end
            end
            if not keep and (c == CLASS_WEAPON or c == CLASS_ARMOR) then
                if it.bound ~= false then keep = true
                elseif c == CLASS_WEAPON and it.subclassID == SUBCLASS_FISHING_POLE then keep = true
                else
                    local okU, up = false, nil
                    if type(isUpgrade) == "function" then okU, up = pcall(isUpgrade, it) end
                    if not (okU and up == false) then keep = true end
                end
            end
        end
        if not keep then
            local value = it.price * (tonumber(it.count) or 1)
            if not best or value < bestValue then best, bestValue = it, value end
        end
    end
    return best, bestValue
end

-- Live read of ONE bag slot into PickSacrifice's shape, or nil (empty or
-- unreadable). Shared with aa/systems/selling.lua's white-trash rule.
function Destroying._readSlot(bag, slot)
    local C = C_Container
    if not C then return nil end
    local out
    pcall(function()
        local info = C.GetContainerItemInfo and C.GetContainerItemInfo(bag, slot)
        if type(info) ~= "table" then return end
        local it = {
            bag = bag, slot = slot,
            id = AA.UnwrapNum(info.itemID),
            quality = AA.UnwrapNum(info.quality),
            count = AA.UnwrapNum(info.stackCount) or 1,
            locked = AA.SafeBool(true, function() return info.isLocked end),
            hasLoot = AA.SafeBool(false, function() return info.hasLoot end),
            link = AA.Unwrap(info.hyperlink),
        }
        if type(it.link) ~= "string" then it.link = nil end
        local okB, b = pcall(function() return AA.Unwrap(info.isBound) end)
        if okB and type(b) == "boolean" then it.bound = b end
        if C.GetContainerItemQuestInfo then
            local okQ, q, qid = pcall(C.GetContainerItemQuestInfo, bag, slot)
            if okQ then
                if type(q) == "table" then q, qid = q.isQuestItem, q.questID end
                q, qid = AA.Unwrap(q), AA.UnwrapNum(qid)
                it.quest = (q == true)
                it.questID = qid
            end
        end
        if it.id then
            local I = C_Item
            local get = I and I.GetItemInfo
            if get then
                local r = { get(it.id) }
                it.name = AA.Unwrap(r[1])
                local loc = AA.Unwrap(r[9])
                if type(loc) == "string" then it.equipLoc = loc end
                it.price = AA.UnwrapNum(r[11])
                it.classID = AA.UnwrapNum(r[12])
                it.subclassID = AA.UnwrapNum(r[13])
            end
            if (it.classID == nil) and I and I.GetItemInfoInstant then
                local r = { I.GetItemInfoInstant(it.id) }
                it.classID = AA.UnwrapNum(r[6])
                it.subclassID = AA.UnwrapNum(r[7])
            end
        end
        if type(it.name) ~= "string" and type(it.link) == "string" then
            it.name = it.link:match("%[(.-)%]")
        end
        if type(it.name) ~= "string" then it.name = nil end
        out = it
    end)
    return out
end

-- Live read of every general-bag item into PickSacrifice's shape.
function Destroying:_readBagsForSacrifice()
    local out = {}
    for bag = 0, numBags() do
        for slot = 1, bagSlots(bag) do
            local it = Destroying._readSlot(bag, slot)
            if it then out[#out + 1] = it end
        end
    end
    return out
end

function Destroying._sacrificeLists()
    local S = AA.Selling
    local function has(which)
        return function(id)
            if not (S and S.ListHas) then return false end
            return S:ListHas(which, id) == true
        end
    end
    return {
        never = has("never"), notable = has("notable"), destroy = has("destroy"),
        mail = function(id)
            if not (S and S.MailVeto) then return false end
            return S:MailVeto(id) and true or false
        end,
        restores = function(id)
            local Cn = AA.Consumables
            if not (Cn and Cn.Restores) then return nil end
            return Cn:Restores(id)
        end,
    }
end

-- What WOULD be sacrificed right now, without touching anything. nil = nothing
-- qualifies. Safe to call from the agent bridge:
--   /run local it = AA.Destroying:PlanSacrifice() print(it and it.name)
function Destroying:PlanSacrifice()
    local items, lists = self:_readBagsForSacrifice(), Destroying._sacrificeLists()
    local junk = Destroying.PickSacrifice(items, lists)
    if junk or not Destroying.ReplaceEnabled() then return junk end
    -- No upgrade comparison exists in AA yet, so isUpgrade is not passed and
    -- gear is never taken (PickLowestValue keeps it on a missing answer).
    return (Destroying.PickLowestValue(items, lists))
end

-- Destroy ONE item to make room for `forWhat` (a quest item's name, for the
-- log). Returns true and the destroyed item's name, or false and why not.
-- Same cursor discipline as _destroyNext: the cursor must be empty before, and
-- hold exactly the picked id after, or nothing is deleted.
function Destroying:SacrificeForQuestLoot(forWhat)
    if AA.running ~= true then return false, "the bot is not running" end
    local it = self:PlanSacrifice()
    if not it then return false, "nothing in the bags may be destroyed" end
    local label = (type(it.name) == "string" and it.name) or tostring(it.id)
    if Destroying._cursorRead() ~= "empty" then
        clearCursor()
        return false, "the cursor was not empty"
    end
    local ok, err = pcall(function()
        local C = Host.C_Container
        local pick = C and C.PickupContainerItem
        if not pick then error("no C_Container.PickupContainerItem", 0) end
        if type(Host.Unlock) ~= "function" then error("Host.Unlock unavailable", 0) end
        Host.Unlock(pick, it.bag, it.slot)
        local held = Destroying._cursorRead()
        if held ~= it.id then
            error(("the cursor holds %s, not %s -- not deleting"):format(tostring(held), label), 0)
        end
        local del = Host.DeleteCursorItem
        if not del then error("no DeleteCursorItem", 0) end
        Host.Unlock(del)
    end)
    if not ok then
        clearCursor()
        AA.Log:Error(LOG, "could not make room for %s: %s", tostring(forWhat), tostring(err))
        return false, tostring(err)
    end
    confirmPopup()
    local count = tonumber(it.count) or 1
    AA.Log:Info(LOG, "Destroyed %s%s (bag %d slot %d) to make room for quest item %s.",
        (count > 1) and (count .. "x ") or "", label, it.bag, it.slot, tostring(forWhat))
    return true, label
end

AA.Destroying = Destroying

if AA.State then
    -- Reports the LATCH, not a second copy of the trigger. It used to re-derive
    -- `freeSlots() > threshold` itself, which now says something different from
    -- what the module is doing: a drain keeps running after the bags come back
    -- above the threshold, and that is the whole point of it.
    AA.State:Register("DESTROY", 55, function()
        if not Destroying:HasWork() then return nil end
        if Destroying._destroyed > 0 then
            return ("destroying, %d gone"):format(Destroying._destroyed)
        end
        return "destroying"
    end)
end

-- Own ticker; V2 has no central loop over AA.systems (see looting.lua:446).
do
    local last = GetTime()
    local ticker = CreateFrame("Frame")
    ticker:SetScript("OnUpdate", function()
        local now = GetTime()
        if now - last < 0.2 then return end
        last = now
        if not AA.Destroying then return end
        local ok, err = pcall(Destroying.update, Destroying)
        if not ok then AA.Log:Error(LOG, "tick error: %s", tostring(err)) end
    end)
end

return Destroying
