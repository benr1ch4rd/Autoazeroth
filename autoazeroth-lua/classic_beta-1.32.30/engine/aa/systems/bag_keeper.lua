-- aa/systems/bag_keeper.lua
-- AA.BagKeeper: two small pieces of bag housekeeping that cost the player slots.
--
--   1. AUTO EQUIP BAGS   a bag item sitting in the bags goes into an EMPTY bag
--                        slot, or over an equipped GENERAL bag that has strictly
--                        fewer slots.
--   2. AUTO OPEN         clams, crates, pouches, satchels, reward bags: openable
--                        items are opened (one per tick, with a gap) so the stack
--                        stops occupying a slot. Locked items are never touched.
--
-- Owner wishlist, 2026-10-12/13: "Auto equip new / bigger bags" and "Auto open
-- items to save on inventory space (clams etc)". classic_beta first.
--
-- === BUILT ON, NOT BESIDE =================================================
--
--   * the equip itself is AA.Equipping:EquipItem(itemId, invSlot): same
--     C_Item.EquipItemByName-through-Unlock path, same combat refusal, same
--     retry throttle and the same "judged by the outcome" rule (a refused
--     protected call pcalls as ok and does nothing). Bag inventory slots are
--     C_Container.ContainerIDToInventoryID(1..NUM_BAG_SLOTS) = 20..23.
--   * free space is AA.Looting:FreeBagSlots(), the one definition of it (it
--     already excludes quivers and returns 99 when the bags are unreadable).
--   * the open is C_Container.UseContainerItem through Unlock -- selling.lua's
--     measured path (a bare call does nothing under the unlocker).
--   * the gate mirrors destroying.lua: AA.running only, because both change the
--     bags and neither should fire during manual play.
--
-- === WHY A BIGGER BAG CAN REPLACE A FULL ONE ===============================
--
-- The only replacement made is by a bag with STRICTLY MORE slots than the one it
-- replaces, and only over a general-purpose bag (family 0). A bigger bag holds
-- every item of the smaller one by position, so there is nothing to move and no
-- "empty it first" step. If the server refuses anyway, the outcome check sees
-- the old id still in the slot, retries twice, then blacklists that bag id for
-- the session and logs ONCE. Not measured live yet: that a full-bag swap is
-- accepted on this build (see the report).
--
-- A candidate bag that sits INSIDE the bag it would replace is not used for that
-- slot (the old bag would have to be swapped into itself). It may still replace a
-- different, smaller bag.
--
-- Quivers, ammo pouches and profession bags are never equipped: a candidate must
-- be item class 1 / subclass 0 (general container), and an equipped bag is only
-- replaced when its own family reads 0. Anything unreadable is skipped -- a nil is
-- a question, never a "go ahead".
--
-- === HOW "OPENABLE" IS DECIDED =============================================
--
-- C_Container.GetContainerItemInfo(...).hasLoot == true (measured field, see
-- MD/classic_beta/captures/interaction-world.md section 6) AND the item's
-- tooltip (C_TooltipInfo.GetBagItem) was READ and carries no "Locked" line AND
-- GetContainerItemQuestInfo answered with isQuestItem false and no questID.
-- hasLoot alone is not enough: a lockbox has it too. Tooltip unreadable = skip --
-- EXCEPT the fishing clams in KNOWN_OPENABLE, which are never locked or quest
-- items. Stand-still fishing asks WantsOpen() before each recast and holds the
-- line so the open gets its gap (aa/systems/fishing_classic.lua).
local Host, AA = ...

local BagKeeper = { name = "BagKeeper" }

local LOG = "BagKeeper"

local DEFAULTS = {
    auto_equip_bags      = true,
    auto_open_containers = true,
}

local function cfg(key)
    if not AA.Config then return DEFAULTS[key] end
    local v = AA.Config:Get("inventory." .. key, DEFAULTS[key])
    if v == nil then return DEFAULTS[key] end
    return v and true or false
end

local TICK_INTERVAL = 0.5
local OPEN_GAP      = 1.2   -- s between two opens
local EQUIP_GAP     = 3.0   -- s between two equip attempts (Equipping retries at 2)
local MIN_FREE      = 1     -- free general slots an open needs
local VERDICT_TTL   = 120   -- s a locked/quest verdict is trusted
local GIVEUP_RETRY  = 600   -- s before a given-up id is tried again
local MAX_FAILS     = 3     -- attempts without effect before an id is given up on
local LOOT_PATIENCE = 4.0   -- s a loot window we caused may stay up

local FRAME_BLOCKERS = {
    "MerchantFrame", "TradeFrame", "SendMailFrame", "MailFrame", "AuctionFrame",
    "AuctionHouseFrame", "BankFrame", "GuildBankFrame", "TradeSkillFrame", "CraftFrame",
    "ProfessionsFrame", "ItemSocketingFrame", "ScrappingMachineFrame",
    "ItemUpgradeFrame", "TransmogrifyFrame", "QuestFrame", "GossipFrame",
}
BagKeeper.FRAME_BLOCKERS = FRAME_BLOCKERS

-- === THE PURE CORE =========================================================
--
-- No client reads in this block. Everything the rules need arrives as plain
-- tables, so tools/test_bag_keeper.lua can run them without a game.

-- equipped: array of { container = 1..4, empty = true|false|nil,
--                      slots = number|nil, family = number|nil }
--   empty == true   confirmed empty slot (target of size 0)
--   empty == false  holds a bag; usable as a target only if slots and family == 0
--   empty == nil    unreadable: never a target
-- cands: array of { bag = n, slot = n, id = n, slots = number|nil, general = bool|nil }
-- bad:   set of item ids already given up on
-- Returns { cand = <cand>, container = n } or nil.
function BagKeeper.PickBagEquip(equipped, cands, bad)
    if type(equipped) ~= "table" or type(cands) ~= "table" then return nil end
    bad = bad or {}

    local targets = {}
    for _, e in ipairs(equipped) do
        if e.empty == true then
            targets[#targets + 1] = { container = e.container, size = 0 }
        elseif e.empty == false and type(e.slots) == "number" and e.slots > 0
            and e.family == 0 then
            targets[#targets + 1] = { container = e.container, size = e.slots }
        end
    end
    table.sort(targets, function(a, b)
        if a.size ~= b.size then return a.size < b.size end
        return a.container < b.container
    end)

    for _, t in ipairs(targets) do
        local best
        for _, c in ipairs(cands) do
            if c.general == true and type(c.slots) == "number" and c.slots > t.size
                and c.boe == false and not bad[c.id] and c.bag ~= t.container then
                if not best or c.slots > best.slots then best = c end
            end
        end
        if best then return { cand = best, container = t.container } end
    end
    return nil
end

-- items: array of { bag, slot, id, hasLoot = bool|nil, locked = bool|nil,
--                   quest = bool|nil, cursorLocked = bool|nil }
--   locked  true = tooltip says Locked, false = tooltip READ and has no such line,
--           nil = tooltip unreadable
-- Returns the first openable item or nil.
function BagKeeper.PickOpen(items, bad)
    if type(items) ~= "table" then return nil end
    bad = bad or {}
    for _, it in ipairs(items) do
        if it.hasLoot == true and it.locked == false and it.quest == false
            and not it.cursorLocked and not bad[it.id] then
            return it
        end
    end
    return nil
end

-- ctx: { running, combat, casting, dead, busyFrame, looting, cursor, destroying,
--        selling, now, lastAt, gap, needFree, free }
-- combat/casting/dead are tri-state: nil (unreadable) blocks, like true.
-- Returns true, or false plus the reason (a short word).
function BagKeeper.Gate(ctx)
    if ctx.running ~= true then return false, "stopped" end
    if ctx.combat ~= false then return false, "combat" end
    if ctx.casting ~= false then return false, "casting" end
    if ctx.dead ~= false then return false, "dead" end
    if ctx.busyFrame then return false, "frame" end
    if ctx.looting then return false, "looting" end
    if ctx.cursor then return false, "cursor" end
    -- A spell waiting for a target would take the click meant for the item.
    if ctx.targeting ~= false then return false, "targeting" end
    if ctx.destroying then return false, "destroying" end
    if ctx.selling then return false, "selling" end
    if (ctx.now - (ctx.lastAt or 0)) < (ctx.gap or 0) then return false, "gap" end
    if ctx.needFree then
        -- 99 is Looting's "bags unreadable" sentinel: not an answer.
        if type(ctx.free) ~= "number" or ctx.free >= 99 or ctx.free < ctx.needFree then
            return false, "space"
        end
    end
    return true
end

-- Pull "N" out of the bag tooltip's slot line. CONTAINER_SLOTS is "%d Slot %s" on
-- enUS; the pattern is built from the client's own string so other locales work,
-- with a plain English fallback.
function BagKeeper.SlotsFromText(text, fmt)
    if type(text) ~= "string" then return nil end
    if type(fmt) == "string" and fmt:find("%%d") then
        local pat = fmt:gsub("([%^%$%(%)%.%[%]%*%+%-%?])", "%%%1")
        pat = pat:gsub("%%d", "(%%d+)"):gsub("%%s", ".+")
        local n = text:match("^" .. pat .. "$")
        if n then return tonumber(n) end
    end
    local n = text:match("^(%d+)%s+[Ss]lot")
    return n and tonumber(n) or nil
end

-- === LIVE READS ============================================================

local function unwrapNum(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return type(v) == "number" and v or nil
end

local function unwrap(v)
    if AA.Unwrap then return AA.Unwrap(v) end
    return v
end

local function safeBool(default, fn, ...)
    if AA.SafeBool then return AA.SafeBool(default, fn, ...) end
    local ok, v = pcall(fn, ...)
    if not ok then return default end
    return v and true or false
end

local function nowT()
    local t
    pcall(function() t = unwrapNum(GetTime()) end)
    return t or 0
end

local function numBagSlots()
    local n = unwrapNum(NUM_BAG_SLOTS)
    return (type(n) == "number" and n >= 0) and n or 4
end

local function containerNumSlots(bag)
    local n
    pcall(function() n = unwrapNum(C_Container.GetContainerNumSlots(bag)) end)
    return n
end

local function slotInfo(bag, slot)
    local info
    pcall(function() info = C_Container.GetContainerItemInfo(bag, slot) end)
    if type(info) ~= "table" then return nil end
    return info
end

-- Tooltip lines of a bag item as an array of strings, or nil when unreadable.
local function bagTooltipLines(bag, slot)
    local lines
    pcall(function()
        local T = C_TooltipInfo
        if not (T and T.GetBagItem) then return end
        local data = T.GetBagItem(bag, slot)
        if type(data) ~= "table" or type(data.lines) ~= "table" then return end
        local out = {}
        for _, ln in ipairs(data.lines) do
            local t = unwrap(ln.leftText)
            if type(t) == "string" then out[#out + 1] = t end
        end
        lines = out
    end)
    return lines
end

local function isInCombat()
    -- nil (unreadable) is returned as nil; Gate treats it as blocked.
    local v
    local ok = pcall(function() v = UnitAffectingCombat("player") end)
    if not ok then return nil end
    if v == nil then return nil end
    return safeBool(true, function() return v end)
end

local function isCasting()
    if safeBool(false, UnitCastingInfo, "player") then return true end
    if safeBool(false, UnitChannelInfo, "player") then return true end
    return false
end

local function frameShown(name)
    local shown
    pcall(function()
        local f = Host[name]
        shown = f and f.IsShown and f:IsShown()
    end)
    return shown and true or false
end

local function anyBusyFrame()
    for _, n in ipairs(FRAME_BLOCKERS) do
        if frameShown(n) then return true end
    end
    return false
end

local function lootItemCount()
    local n = 0
    pcall(function() n = unwrapNum(GetNumLootItems()) or 0 end)
    return n
end

local function cursorHasItem()
    local has = false
    pcall(function()
        local t = GetCursorInfo and GetCursorInfo()
        has = unwrap(t) ~= nil
    end)
    return has
end

local function freeSlots()
    if not AA.Looting or not AA.Looting.FreeBagSlots then return nil end
    local ok, n = pcall(function() return AA.Looting:FreeBagSlots() end)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

local function itemCount(id)
    local n
    pcall(function()
        local fn = (C_Item and C_Item.GetItemCount) or GetItemCount
        n = unwrapNum(fn(id))
    end)
    return n
end

function BagKeeper:_ctx(gap, needFree)
    return {
        running    = AA.running == true,
        combat     = isInCombat(),
        casting    = isCasting(),
        dead       = safeBool(true, UnitIsDeadOrGhost, "player"),
        busyFrame  = anyBusyFrame(),
        looting    = lootItemCount() > 0,
        cursor     = cursorHasItem(),
        targeting  = (function()
            local fn = SpellIsTargeting
            -- A missing API is not a reading: nothing to wait on.
            if type(fn) ~= "function" then return false end
            local v
            local ok = pcall(function() v = fn() end)
            if not ok or v == nil then return nil end
            return safeBool(nil, function() return v end)
        end)(),
        destroying = AA.Destroying and AA.Destroying.HasWork and AA.Destroying:HasWork() or false,
        selling    = AA.Selling and AA.Selling.IsSelling and AA.Selling:IsSelling() or false,
        now        = nowT(),
        gap        = gap,
        needFree   = needFree,
        free       = needFree and freeSlots() or nil,
    }
end

-- === BAGS ==================================================================

function BagKeeper:_equippedBags()
    local out = {}
    local C = C_Container
    for i = 1, numBagSlots() do
        local e = { container = i }
        pcall(function()
            e.inv = unwrapNum(C.ContainerIDToInventoryID(i))
            local id = e.inv and unwrapNum(GetInventoryItemID("player", e.inv))
            local n = containerNumSlots(i)
            e.slots = n
            if n == 0 and id == nil then
                e.empty = true
            elseif type(n) == "number" and n > 0 and id ~= nil then
                e.empty = false
                local _, fam = C.GetContainerNumFreeSlots(i)
                e.family = unwrapNum(fam)
            end
            e.id = id
        end)
        out[#out + 1] = e
    end
    return out
end

-- Item class/subclass by id, cached: they never change for an id.
local classCache = {}
local function itemClass(id)
    local c = classCache[id]
    if c then return c.class, c.sub end
    local class, sub
    pcall(function()
        local fn = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
        local _, _, _, _, _, cid, sid = fn(id)
        class, sub = unwrapNum(cid), unwrapNum(sid)
    end)
    if class ~= nil and sub ~= nil then classCache[id] = { class = class, sub = sub } end
    return class, sub
end

-- slotsCache[id] = { n = slots|nil, at = time }. A nil answer is remembered for
-- NEG_TTL so an unreadable tooltip is not re-read every scan.
local NEG_TTL = 60
local slotsCache = {}
BagKeeper._slotsCache = slotsCache

local function stripColour(t)
    t = t:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    return t
end

-- true = an unbound BoE/BoU line is present; false = readable and none (a
-- bound bag shows "Soulbound" instead).
local function hasBindLine(lines)
    local words = { ITEM_BIND_ON_EQUIP or "Binds when equipped",
                    ITEM_BIND_ON_USE or "Binds when used" }
    for _, t in ipairs(lines) do
        local plain = stripColour(t)
        for _, w in ipairs(words) do
            if plain:find(w, 1, true) then return true end
        end
    end
    return false
end
BagKeeper._hasBindLine = hasBindLine

-- THE TOOLTIP CAN BE UNREADABLE (2026-11-19: on one unlocker C_TooltipInfo.GetBagItem throws "unable to find
-- mixin (ColorMixin)"), and every candidate then read slots=nil and was refused -- four spare bags sat in the
-- backpack, two bag slots stayed empty and the bot made vendor trips because its bags were "full". Nothing here
-- depends on which unlocker that is: when the tooltip cannot be read, these early general bags (measured / well
-- known) are used by their known size, and are not bind-on-equip.
BagKeeper.KNOWN_SLOTS = {
    [4496] = 6,    -- Small Brown Pouch (measured: equipped, 6 slots)
    [5572] = 6,    -- Small Green Pouch
    [4238] = 6,    -- Linen Bag
    [4240] = 8,    -- Woolen Bag
    [4241] = 10,   -- Green Woolen Bag
}

-- Returns slots|nil, boe (true = still unbound BoE/BoU, nil = unreadable).
-- No bind popup handler exists in this codebase, so an unbound bag is skipped.
local function bagItemSlots(id, bag, slot)
    local t = nowT()
    local c = slotsCache[id]
    local lines
    if c and (c.n or (t - c.at) < NEG_TTL) then
        if not c.n then
            local known = BagKeeper.KNOWN_SLOTS[id]
            if known and not bagTooltipLines(bag, slot) then return known, false end
            return nil, nil
        end
    else
        lines = bagTooltipLines(bag, slot)
        local n
        if lines then
            local fmt = CONTAINER_SLOTS
            for _, ln in ipairs(lines) do
                n = BagKeeper.SlotsFromText(ln, type(fmt) == "string" and fmt or nil)
                if n then break end
            end
        end
        c = { n = n, at = t }
        slotsCache[id] = c
        if not n then
            local known = BagKeeper.KNOWN_SLOTS[id]
            if known and not lines then return known, false end
            return nil, nil
        end
    end
    -- bound state is per item instance: read it fresh
    lines = lines or bagTooltipLines(bag, slot)
    if not lines then return c.n, nil end
    return c.n, hasBindLine(lines)
end

function BagKeeper:_bagCandidates()
    local out = {}
    for bag = 0, numBagSlots() do
        for slot = 1, containerNumSlots(bag) or 0 do
            local info = slotInfo(bag, slot)
            local id = info and unwrapNum(info.itemID)
            if id then
                local class, sub = itemClass(id)
                if class == 1 then
                    local c = { bag = bag, slot = slot, id = id,
                                general = (sub == 0) and true or (sub ~= nil and false or nil) }
                    if c.general then c.slots, c.boe = bagItemSlots(id, bag, slot) end
                    out[#out + 1] = c
                end
            end
        end
    end
    return out
end

function BagKeeper:_equipTick()
    local ctx = self:_ctx(EQUIP_GAP, nil)
    ctx.lastAt = self._lastEquipAt or 0
    if not BagKeeper.Gate(ctx) then return false end
    if not (AA.Equipping and AA.Equipping.EquipItem) then return false end

    -- A swap started earlier: judge it by what the slot holds now.
    local p = self._pendingBag
    if p then
        local cur
        pcall(function() cur = unwrapNum(GetInventoryItemID("player", p.inv)) end)
        if cur == p.id then
            AA.Log:Info(LOG, "Equipped bag %d in bag slot %d.", p.id, p.container)
            self._pendingBag = nil
            self._bagFails[p.id] = nil
            return true
        end
        if ctx.now - p.at < EQUIP_GAP then return false end
        self._bagFails[p.id] = (self._bagFails[p.id] or 0) + 1
        self._pendingBag = nil
        if self._bagFails[p.id] >= MAX_FAILS then
            self._badBags[p.id] = true
            AA.Log:Warn(LOG, "Bag %d would not go into bag slot %d after %d tries, leaving it alone.",
                p.id, p.container, MAX_FAILS)
        end
    end

    local cands = self:_bagCandidates()
    for _, c in ipairs(cands) do
        if c.boe == true and c.general and not self._warnedBoe[c.id] then
            self._warnedBoe[c.id] = true
            AA.Log:Info(LOG, "Bag %d binds when equipped, so it is not equipped automatically.", c.id)
        end
    end
    local pick = BagKeeper.PickBagEquip(self:_equippedBags(), cands, self._badBags)
    if not pick then return false end

    local inv
    pcall(function() inv = unwrapNum(C_Container.ContainerIDToInventoryID(pick.container)) end)
    if not inv then return false end

    self._pendingBag = { id = pick.cand.id, inv = inv, container = pick.container, at = ctx.now }
    self._lastEquipAt = ctx.now
    AA.Log:Debug(LOG, "equipping bag %d (%d slots) into bag slot %d.",
        pick.cand.id, pick.cand.slots, pick.container)
    pcall(function() AA.Equipping:EquipItem(pick.cand.id, inv) end)
    return true
end

-- === OPEN ==================================================================

-- FISHING CLAMS ARE KNOWN OPENABLE (owner 2026-11-25: "when users get big-mouth clams in their
-- bags we need to open them"). Ids from aa/data/classic_beta/item_names.lua. A clam is never
-- locked and never a quest item, so for THESE ids an unreadable tooltip or quest read is not a
-- question that needs answering -- the 2026-11-19 unlocker whose C_TooltipInfo throws would
-- otherwise leave every clam unopened (locked = nil -> skipped). A READ "Locked" line still wins,
-- and hasLoot reading false is still a no. Every other item keeps the strict rule.
BagKeeper.KNOWN_OPENABLE = {
    [5523]  = true,   -- Small Barnacled Clam
    [5524]  = true,   -- Thick-shelled Clam
    [7973]  = true,   -- Big-mouth Clam
    [15874] = true,   -- Soft-shelled Clam
}

local function isLockedLine(lines)
    local word = type(LOCKED) == "string" and LOCKED or "Locked"
    for _, t in ipairs(lines) do
        if t == word then return true end
    end
    return false
end

local function questState(bag, slot)
    local q
    pcall(function()
        local fn = C_Container.GetContainerItemQuestInfo
        local r = fn(bag, slot)
        if type(r) ~= "table" then return end
        local isQ = safeBool(nil, function() return r.isQuestItem end)
        local qid = unwrapNum(r.questID)
        if isQ == nil then return end
        q = (isQ == true) or (qid ~= nil and qid ~= 0)
    end)
    return q
end

function BagKeeper:_giveUp(id)
    self._badOpen[id] = true
    self._badOpenAt[id] = nowT()
end

-- Forget give-ups older than GIVEUP_RETRY so a transient fault is not permanent.
function BagKeeper:_expireGiveUps(now)
    for id, at in pairs(self._badOpenAt) do
        if (now - at) >= GIVEUP_RETRY then
            self._badOpen[id] = nil
            self._badOpenAt[id] = nil
            self._openFails[id] = nil
            local prefix = id .. ":"
            for k in pairs(self._attempts) do
                if k:sub(1, #prefix) == prefix then self._attempts[k] = nil end
            end
        end
    end
end

function BagKeeper:_openItems()
    local out = {}
    for bag = 0, numBagSlots() do
        for slot = 1, containerNumSlots(bag) or 0 do
            local info = slotInfo(bag, slot)
            local id = info and unwrapNum(info.itemID)
            if id and not self._badOpen[id] then
                local known = BagKeeper.KNOWN_OPENABLE[id] == true
                -- A missing field is unreadable (nil), not false. pcall'd: the compare must not
                -- throw on a protected value.
                local absent = false
                pcall(function() absent = (info.hasLoot == nil) end)
                local hasLoot = nil
                if not absent then hasLoot = safeBool(nil, function() return info.hasLoot end) end
                if hasLoot == true or (hasLoot == nil and known) then
                    local it = { bag = bag, slot = slot, id = id, hasLoot = true,
                                 cursorLocked = safeBool(true, function() return info.isLocked end) }
                    local v = self._verdict[id]
                    if v and (nowT() - v.at) >= VERDICT_TTL then v = nil; self._verdict[id] = nil end
                    if v then
                        it.locked, it.quest = v.locked, v.quest
                    else
                        local lines = bagTooltipLines(bag, slot)
                        if lines then it.locked = isLockedLine(lines) end
                        it.quest = questState(bag, slot)
                        if it.locked ~= nil and it.quest ~= nil then
                            self._verdict[id] = { locked = it.locked, quest = it.quest, at = nowT() }
                        end
                    end
                    if known then
                        if it.locked == nil then it.locked = false end
                        if it.quest == nil then it.quest = false end
                    end
                    out[#out + 1] = it
                end
            end
        end
    end
    return out
end

-- The loot window of an open we caused, when the client's auto-loot is off and
-- nothing took the items. Bounded: after LOOT_PATIENCE it is closed and logged.
function BagKeeper:_drainOwnLoot(now)
    local o = self._opened
    if not o or (now - o.at) > LOOT_PATIENCE + 1 then return end
    local n = lootItemCount()
    if n <= 0 then return end
    if (now - o.at) < LOOT_PATIENCE then
        for i = n, 1, -1 do
            pcall(function()
                if not (type(Host.Unlock) == "function" and type(Host.LootSlot) == "function") then
                    error("Host.Unlock/LootSlot unavailable")
                end
                Host.Unlock(Host.LootSlot, i)
            end)
        end
    else
        pcall(function()
            if not (type(Host.Unlock) == "function" and type(Host.CloseLoot) == "function") then
                error("Host.Unlock/CloseLoot unavailable")
            end
            Host.Unlock(Host.CloseLoot)
        end)
        AA.Log:Warn(LOG, "The loot window of item %d stayed up, so it was closed.", o.id)
        self._opened = nil
    end
end

function BagKeeper:_openTick()
    local now = nowT()
    -- Judge the previous open first: did the stack shrink?
    local o = self._opened
    if o and (now - o.at) >= OPEN_GAP then
        local c = itemCount(o.id)
        if c ~= nil and o.count ~= nil then
            if c >= o.count then
                self._openFails[o.id] = (self._openFails[o.id] or 0) + 1
                if self._openFails[o.id] >= MAX_FAILS then
                    self:_giveUp(o.id)
                    AA.Log:Warn(LOG, "Item %d did not open after %d tries, leaving it alone.",
                        o.id, MAX_FAILS)
                end
            else
                self._openFails[o.id] = nil
                self._attempts[o.key] = nil
            end
            self._opened = nil
        elseif c ~= nil or (now - o.at) >= OPEN_GAP * 2 then
            self._opened = nil   -- unreadable: the attempt counter is the backstop
        end
    end

    local ctx = self:_ctx(OPEN_GAP, MIN_FREE)
    ctx.lastAt = self._lastOpenAt or 0
    if not BagKeeper.Gate(ctx) then return false end

    if (ctx.now - self._lastOpenScan) < 2.0 then return false end
    self._lastOpenScan = ctx.now
    self:_expireGiveUps(ctx.now)
    local it = BagKeeper.PickOpen(self:_openItems(), self._badOpen)
    if not it then return false end

    -- Hard cap per item+position, whatever the count reads say. A confirmed
    -- decrease resets it, so a big stack with readable counts is not capped.
    local key = it.id .. ":" .. it.bag .. ":" .. it.slot
    if (self._attempts[key] or 0) >= MAX_FAILS then
        self:_giveUp(it.id)
        AA.Log:Warn(LOG, "Item %d: %d opens without a confirmed effect, leaving it alone.",
            it.id, MAX_FAILS)
        return false
    end
    self._attempts[key] = (self._attempts[key] or 0) + 1

    local before = itemCount(it.id)
    local ok, err = pcall(function()
        local fn = Host.C_Container and Host.C_Container.UseContainerItem
        if not fn then error("no C_Container.UseContainerItem", 0) end
        if type(Host.Unlock) ~= "function" then error("Host.Unlock unavailable", 0) end
        return Host.Unlock(fn, it.bag, it.slot)
    end)
    self._lastOpenAt = ctx.now
    if not ok then
        AA.Log:Error(LOG, "Open failed at %d/%d: %s", it.bag, it.slot, tostring(err))
        self:_giveUp(it.id)
        return false
    end
    self._opened = { id = it.id, key = key, count = before, at = ctx.now }
    AA.Log:Info(LOG, "Opened item %d (bag %d slot %d).", it.id, it.bag, it.slot)
    return true
end

-- Is there something to open right now? Asked by stand-still fishing before every recast
-- (aa/systems/fishing_classic.lua): fishing channels almost without a break, and the open gate
-- refuses while channelling, so without fishing holding its recast a clam is never opened.
-- Deliberately NOT the full Gate: casting is exactly what the caller is about to stop doing.
-- Cached for half a second because fishing asks on every frame.
local WANTS_TTL = 0.5
function BagKeeper:WantsOpen()
    if AA.running ~= true or not cfg("auto_open_containers") then return false end
    local now = nowT()
    if self._wantsAt and (now - self._wantsAt) < WANTS_TTL then return self._wants end
    self._wantsAt = now
    local want = false
    local free = freeSlots()
    if type(free) == "number" and free < 99 and free >= MIN_FREE then
        want = BagKeeper.PickOpen(self:_openItems(), self._badOpen) ~= nil
    end
    self._wants = want
    return want
end

-- === TICK ==================================================================

function BagKeeper:Reset()
    self._pendingBag = nil
    self._bagFails   = {}
    self._badBags    = {}
    self._openFails  = {}
    self._badOpen    = {}
    self._badOpenAt  = {}
    self._verdict    = {}
    self._attempts   = {}
    self._warnedBoe  = {}
    self._lastOpenScan = 0
    self._opened     = nil
    self._lastOpenAt = 0
    self._lastEquipAt = 0
    self._wants, self._wantsAt = false, nil
end
BagKeeper:Reset()

function BagKeeper:update()
    if AA.running ~= true then return end
    if cfg("auto_equip_bags") then
        -- Rate-limit the equip scan; it walks every bag slot.
        local t = nowT()
        if (t - (self._lastEquipScan or 0)) >= 2.0 or self._pendingBag then
            self._lastEquipScan = t
            if self:_equipTick() then return end
        end
    end
    if cfg("auto_open_containers") then
        self:_drainOwnLoot(nowT())
        self:_openTick()
    end
end

AA.BagKeeper = BagKeeper

do
    local last = GetTime()
    local ticker = CreateFrame("Frame")
    ticker:SetScript("OnUpdate", function()
        local now = GetTime()
        if now - last < TICK_INTERVAL then return end
        last = now
        if not AA.BagKeeper then return end
        local ok, err = pcall(BagKeeper.update, BagKeeper)
        if not ok then AA.Log:Error(LOG, "Tick error: %s", tostring(err)) end
    end)
end

return BagKeeper
