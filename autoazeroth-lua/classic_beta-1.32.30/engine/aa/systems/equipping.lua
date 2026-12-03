-- aa/systems/equipping.lua
-- AA.Equipping -- put the right item in the right slot, for the RestedXP
-- directives `.equip` and `.itemStat`.
--
-- === WHY THIS FILE EXISTS ================================================
--
-- Counted across all 13 Forever guides (2026-09-28): `itemStat` 1128 uses and
-- `equip` 54. That makes itemStat the single biggest directive the bot did not
-- handle. A levelling character still swinging its starter weapon at 14 is a
-- slow character, and every one of those 1128 lines is the guide telling us so.
--
-- === RXP'S OWN IMPLEMENTATION IS THE AUTHORITY ===========================
--
-- D:/World of Warcraft/_classic_beta_/Interface/AddOns/RXPGuides/functions.lua
--
--   :7303-7364  addon.functions.itemStat
--   :7824-7862  addon.functions.equip
--   :506-512    addon.Round
--
-- itemStat IS A GATE, and the direction is the opposite of what the name
-- suggests. functions.lua:7359-7362:
--
--     if not completed then
--         element.step.completed = true
--         addon.updateSteps = true
--     end
--
-- Setting step.completed on a step that has not been done is RXP's way of
-- SKIPPING it. So `completed` means "the guide's condition HOLDS, run the
-- step". For `.itemStat 16,ITEM_MOD_DAMAGE_PER_SECOND_SHORT,<2.05` the
-- condition holds when the equipped main hand does LESS than 2.05 DPS -- i.e.
-- the following steps are the UPGRADE, and they are skipped when the weapon is
-- already good enough. Read the comparison at :7352-7357 with that in mind:
--
--     operator ">" and total < stat   -> holds
--     operator "<" and total > stat   -> holds     (total is the guide's number)
--     operator ""  and total == stat  -> holds
--
-- THE THIRD STATE MATTERS MORE THAN EITHER OF THOSE. functions.lua:7345:
--
--     if not stat then return end
--
-- An unreadable stat makes RXP do NOTHING -- it neither completes nor skips,
-- so the step stays and the guide's own steps run. A nil is a question. That is
-- mirrored exactly here: _compare returns nil, never false, when it cannot see.
--
-- === RXP'S OWN itemStat IS A NO-OP ON THIS BUILD =========================
--
-- functions.lua:7332-7333 reads the stat table through the BARE GLOBAL:
--
--     local stats = GetItemStats and
--                   GetItemStats(GetInventoryItemLink("player", element.slot)) or {}
--
-- and `_G.GetItemStats` DOES NOT EXIST here. Measured:
-- MD/classic_beta/captures/api-capture.md -- the 6094-entry global list has no
-- GetItemStats and no EquipItemByName; both live only on C_Item (:4310, :4263).
-- It is the same shape as the already-recorded finding that `_G.GetItemInfo`
-- is absent while `C_Item.GetItemInfo` is not.
--
-- So on WoW Forever the addon's own DPS gates silently never fire, and every
-- upgrade branch in every guide runs regardless. This file reads C_Item's copy
-- and therefore behaves BETTER than the addon it is following. If someone
-- "simplifies" these calls back to the bare globals, all 665 DPS gates and all
-- 451 QUALITY gates go dead again with no error in the log.
--
-- === WHAT THE GUIDES ACTUALLY ASK FOR ====================================
--
-- Every `.itemStat` line in the 13 Forever guides, counted:
--
--   ITEM_MOD_DAMAGE_PER_SECOND_SHORT  665     operator "<"  1111
--   QUALITY                           451     operator ""      7
--   ITEM_MOD_ARMOR_SHORT                8     operator ">"     0
--   LEVEL                               4
--
--   slots seen: 16 (main hand), 17 (off hand), 18 (ranged)
--
-- QUALITY and LEVEL are handled by RXP with their own reads rather than out of
-- the stat table (:7338-7344) -- GetInventoryItemQuality, and the 4th return of
-- GetItemInfo. Both are mirrored below.
--
-- === WHY BestInBags REFUSES QUALITY AND LEVEL ============================
--
-- `.itemStat 16,QUALITY,<7` is 451 of the 1128 uses, and it is a GUARD, not a
-- shopping list: quality 5 and up is Legendary / Artifact / Heirloom / WoW
-- Token (aa/systems/selling.lua:345 already records that grouping), so the line
-- means "unless you are wearing something far better than this guide expects".
-- Ranking bag items by QUALITY would happily swap a plate chest for a green
-- cloth robe. LEVEL has the same problem. Only ITEM_MOD_* tokens measure the
-- power of the thing in the slot, so only those are ranked -- and only for the
-- "<" operator, because for ">" the guide is asking for a stat to be LOW and
-- "better" would point the other way. 1111 of 1118 operators are "<", so this
-- covers what the guides actually use and guesses at nothing.
--
-- === REFUSING TO EQUIP IS THE DEFAULT ====================================
--
-- Owner's rule, and it is the right one: swapping a better weapon out for a
-- worse one because a read came back unreadable is WORSE than doing nothing,
-- and it costs the player real time. _isUpgrade therefore answers false for
-- every unknown -- unreadable candidate, unreadable current, unknown whether
-- the slot even holds anything. The only unconditional yes is a readable
-- candidate into a slot we positively know is empty.
--
-- An empty slot and an unreadable slot BOTH read nil from
-- GetInventoryItemID, and nothing on this build separates them for certain, so
-- SlotOccupied answers true or nil and NEVER false. The consequence, stated
-- plainly: the itemStat path will not fill an empty slot out of the bags.
-- `.equip <slot>,<id>` still does, because there the guide named the item and
-- that is an instruction rather than a judgement.
--
-- === HOW THE EQUIP IS MADE ===============================================
--
-- C_Item.EquipItemByName(itemId, slot), through Unlock. Measured facts behind
-- that choice:
--   * EquipItemByName is NOT one of the 92 entries of AA.Engine.protected
--     (MD/classic_beta/captures/interaction-world.md:51-90) and is not a bare
--     global either -- only C_Item has it. The protected table is still
--     consulted first, so a future unlocker build that adds it wins.
--   * PickupContainerItem + EquipCursorItem is deliberately NOT used.
--     MD/03-api/aa-api-reference.md:494 records that the UseContainerItem /
--     PickupContainerItem / RepairAllItems family SOFT-LOCKS this client and
--     that the soft-lock survives /reload and relog. That is not a price worth
--     paying for a weapon swap.
--   * AA.Actions:UseItem is NAME-based (actions.lua:191-193), so it cannot be
--     asked for an item id and is not used here.
--
-- JUDGED BY THE OUTCOME. A refused protected call still pcalls as ok=true and
-- does nothing, so the only evidence that anything happened is that
-- GetInventoryItemID for the slot now reads the id we asked for.
local Host, AA = ...

local Equipping = { name = "Equipping" }

local LOG = "Equipping"
local CFG = "equip."

local DEF = {
    enabled  = true,
    -- Pick an upgrade out of the bags when an itemStat gate says the slot is
    -- under the guide's bar. Off turns this file into `.equip` only.
    fromBags = true,
    -- Never swap gear in combat. A weapon swap mid-fight drops the swing timer
    -- and the client refuses it often enough that the retry would spam.
    inCombat = false,
    -- Seconds before the same equip is attempted again. The client does not
    -- move the item instantly, so the outcome check right after the call can
    -- read the OLD id on a swap that is going to succeed; this stops that
    -- honest "false" from turning into a call every tick.
    retry    = 2.0,
}

local function cfg(key)
    if not AA.Config then return DEF[key] end
    local v = AA.Config:Get(CFG .. key, DEF[key])
    if v == nil then return DEF[key] end
    return v
end
local function num(key) return tonumber(cfg(key)) or DEF[key] end
local function bool(key)
    local v = cfg(key)
    if v == nil then return DEF[key] and true or false end
    return v and true or false
end

-- === THE PURE CORE =======================================================
--
-- No client reads below this line and none above the LIVE LAYER banner. Same
-- split as aa/systems/buying.lua and aa/systems/resting.lua: the rules are the
-- part that can be wrong in an interesting way, so they are the part that is
-- tested offline.

-- addon.Round(number, 1), copied from functions.lua:506-512 rather than
-- reimplemented, because the gate compares against the ROUNDED stat and a
-- different rounding moves the boundary. A weapon reading 2.049 DPS against
-- `<2.05` is BELOW the bar raw and EQUAL to it rounded, and RXP rounds.
function Equipping._round1(n)
    if type(n) ~= "number" then return nil end
    local integer = math.floor(n)
    return integer + math.floor((n - integer) * 10 + 0.5) / 10
end

-- Does the guide's condition HOLD? true / false / nil, and the nil is the
-- point: it means "could not see", never "no".
--
-- functions.lua:7350 does `tonumber(element.total) or 0` on the guide's own
-- number. That `or 0` is the exact pattern this project has been burned by --
-- an unreadable value becoming a confident wrong one -- so a total that will
-- not parse answers nil here instead of silently comparing against zero. It
-- can only differ from RXP on a malformed guide line, where no answer beats a
-- wrong one.
function Equipping._compare(stat, op, value)
    if stat == nil then return nil end
    op = op or ""
    if op == "=" then op = "" end
    if type(stat) == "number" then
        local v = tonumber(value)
        if v == nil then return nil end
        local s = Equipping._round1(stat)
        if op == ">" then return v < s end
        if op == "<" then return v > s end
        if op == "" then return v == s end
        return nil
    end
    -- functions.lua:7365 -- a non-numeric stat is compared for EQUALITY
    -- whatever the operator says. Mirrored, not improved on.
    return tostring(value) == tostring(stat)
end

-- May we put `candidate` in this slot over `current`?
--
-- slotOccupied is a TRI-STATE on purpose: true, false, or nil for "unknown".
-- Everything that is not a verified improvement answers false.
function Equipping._isUpgrade(current, candidate, slotOccupied)
    if type(candidate) ~= "number" then return false end
    if slotOccupied == false then return true end
    if slotOccupied ~= true then return false end
    if type(current) ~= "number" then return false end
    return candidate > current
end

-- The best of the candidates, or nil when none of them is a verified upgrade.
-- Ties break on the lower item id so the same bags always give the same answer;
-- a picker that wobbles between two equal items would swap back and forth every
-- time the gate is evaluated.
function Equipping._pickBest(candidates, current, slotOccupied)
    if type(candidates) ~= "table" then return nil end
    local best
    for i = 1, #candidates do
        local c = candidates[i]
        if type(c) == "table" and type(c.itemId) == "number"
            and Equipping._isUpgrade(current, c.value, slotOccupied) then
            if not best or c.value > best.value
                or (c.value == best.value and c.itemId < best.itemId) then
                best = c
            end
        end
    end
    return best
end

-- Is this stat one we are willing to RANK bag items by? See the header: only
-- ITEM_MOD_* measures the power of the item in the slot, and only "<" points
-- "better" upwards.
function Equipping._rankable(statToken, op)
    if type(statToken) ~= "string" then return false end
    if op ~= "<" then return false end
    return statToken:sub(1, 9) == "ITEM_MOD_"
end

-- === THE LIVE LAYER ======================================================

local function unwrap(v)
    if AA.Unwrap then return AA.Unwrap(v) end
    return v
end
local function unwrapNum(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end

local function now()
    local t
    pcall(function() t = unwrapNum(GetTime and GetTime()) end)
    return t or 0
end

local function inCombat()
    -- A nil is a question. Unknown combat state counts as IN combat, because
    -- the refusal costs one delayed swap and the wrong guess costs a fight.
    local v
    local ok = pcall(function()
        v = UnitAffectingCombat and UnitAffectingCombat("player")
    end)
    if not ok then return true end
    if v == nil then return true end
    return v and true or false
end

function Equipping:SlotItemId(slot)
    local id
    pcall(function()
        id = unwrapNum(GetInventoryItemID and GetInventoryItemID("player", slot))
    end)
    return id
end

function Equipping:SlotLink(slot)
    local link
    pcall(function()
        local l = unwrap(GetInventoryItemLink and GetInventoryItemLink("player", slot))
        if type(l) == "string" then link = l end
    end)
    return link
end

-- true or nil, NEVER false -- see the header. Two independent reads, because
-- one of them coming back nil proves nothing on its own.
function Equipping:SlotOccupied(slot)
    if self:SlotItemId(slot) then return true end
    if self:SlotLink(slot) then return true end
    return nil
end

-- C_Item.GetItemStats, NOT the bare global, which is absent here -- see header.
local function statsOfLink(link)
    if type(link) ~= "string" then return nil end
    local t
    pcall(function()
        local P = AA.Engine and AA.Engine.protected
        local fn = (P and P.GetItemStats)
            or (C_Item and C_Item.GetItemStats)
            or GetItemStats
        if not fn then return end
        local r = fn(link)
        if type(r) == "table" then t = r end
    end)
    return t
end

local function statFromLink(link, statToken)
    local t = statsOfLink(link)
    if not t then return nil end
    local v
    -- The KEY is our own string so the lookup is safe; the VALUE can be a
    -- secret, and arithmetic or comparison on one throws. Unwrap inside a pcall.
    pcall(function() v = unwrapNum(t[statToken]) end)
    return v
end

-- The 4th return of GetItemInfo is the item level -- functions.lua:7341-7343
-- takes it from exactly there. _G.GetItemInfo does not exist on this build.
local function itemLevelOf(itemId)
    local lvl
    pcall(function()
        local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if not get then return end
        local r = { get(itemId) }
        lvl = unwrapNum(r[4])
    end)
    return lvl
end

-- How many of an item id are in the BAGS. Used to refuse an equip of something
-- we cannot see ourselves holding.
local function bagCount(itemId)
    local n
    pcall(function()
        local get = (C_Item and C_Item.GetItemCount) or GetItemCount
        if not get then return end
        n = unwrapNum(get(itemId))
    end)
    return n
end

-- The stat the guide is gating on, read off whatever is in the slot now.
-- nil means "could not see" and every caller treats it as a question.
function Equipping:SlotStat(slot, statToken)
    if type(statToken) ~= "string" then return nil end
    if statToken == "QUALITY" then
        local q
        pcall(function()
            q = unwrapNum(GetInventoryItemQuality
                and GetInventoryItemQuality("player", slot))
        end)
        return q
    end
    if statToken == "LEVEL" then
        local id = self:SlotItemId(slot)
        if not id then return nil end
        return itemLevelOf(id)
    end
    return statFromLink(self:SlotLink(slot), statToken)
end

-- === THE PUBLISHED SURFACE ===============================================

-- Does the guide's condition hold for what is equipped right now?
--   true  -- it holds, the steps behind this gate are meant to run
--   false -- it does not, RXP would SKIP them (functions.lua:7359-7362)
--   nil   -- unreadable. RXP does nothing at all in this case
--            (functions.lua:7345), so the caller must NOT skip.
--
-- THIS is the call the quest engine's `itemStat` gate wants -- StatShortfall
-- below folds "already good" and "cannot see" into the same nil, which is the
-- right answer for "should I go shopping" and the WRONG one for "should I skip
-- this step".
function Equipping:StatHolds(slot, statToken, op, value)
    return Equipping._compare(self:SlotStat(slot, statToken), op, value)
end

-- nil when nothing is wanted for this slot -- either the equipped item already
-- beats the guide's bar, or we cannot read it and therefore have no opinion.
-- Otherwise a table describing what is wanted.
function Equipping:StatShortfall(slot, statToken, op, value)
    if not bool("enabled") then return nil end
    local current = self:SlotStat(slot, statToken)
    if Equipping._compare(current, op, value) ~= true then return nil end
    return {
        slot    = slot,
        stat    = statToken,
        op      = op,
        value   = tonumber(value) or value,
        current = current,
        why     = ("slot %s %s %s%s (have %s)"):format(
            tostring(slot), tostring(statToken), tostring(op),
            tostring(value), tostring(current)),
    }
end

-- Everything in the bags that the CLIENT says fits this slot. The client is
-- asked rather than a hand-written INVTYPE -> slot map being invented here:
-- GetInventoryItemsForSlot is a global on this build (api-capture.md) and it
-- already knows which of a druid's staves may go in 16.
--
-- Only the VALUES are used. The keys are packed equipment locations and
-- decoding them would be guesswork; the link carries the item id, which is all
-- this needs. Bank contents come back too, hence the bag-count check.
function Equipping:_candidates(slot, statToken)
    local links = {}
    pcall(function()
        local fn = GetInventoryItemsForSlot
        if not fn then return end
        local t = {}
        fn(slot, t)
        if type(t) ~= "table" then return end
        for _, v in pairs(t) do
            local s = unwrap(v)
            if type(s) == "string" then links[#links + 1] = s end
        end
    end)

    local equipped = self:SlotItemId(slot)
    local out, seen = {}, {}
    for i = 1, #links do
        local link = links[i]
        local id = tonumber(link:match("item:(%d+)"))
        if id and id ~= equipped and not seen[id] then
            seen[id] = true
            -- In the BAGS, not the bank. A nil count is a question, so it is
            -- refused rather than assumed to be a held item.
            local held = bagCount(id)
            if held and held > 0 then
                local v = statFromLink(link, statToken)
                if v then out[#out + 1] = { itemId = id, value = v, link = link } end
            end
        end
    end
    return out
end

-- The best upgrade sitting in the bags for this slot, or nil for "no opinion".
function Equipping:BestInBags(slot, statToken, op, value)
    if not bool("enabled") or not bool("fromBags") then return nil end
    if not Equipping._rankable(statToken, op) then return nil end
    slot = tonumber(slot)
    if not slot then return nil end

    local cands = self:_candidates(slot, statToken)
    if #cands == 0 then return nil end

    local best = Equipping._pickBest(cands,
        self:SlotStat(slot, statToken), self:SlotOccupied(slot))
    return best and best.itemId or nil
end

-- true when the item is in the slot, false otherwise. Never "true because the
-- call returned" -- a refused protected call pcalls as ok=true and does
-- nothing, so the slot's item id is the only honest evidence.
function Equipping:EquipItem(itemId, slot)
    if not bool("enabled") then return false end
    itemId = tonumber(itemId)
    slot = tonumber(slot)
    if not itemId or not slot then return false end

    -- Already there. This is also how a swap that the client took a moment to
    -- apply is reported: the caller asks again next tick and gets true.
    if self:SlotItemId(slot) == itemId then
        self._pending = nil
        return true
    end

    if not bool("inCombat") and inCombat() then return false end

    local t = now()
    local p = self._pending
    if p and p.itemId == itemId and p.slot == slot and (t - p.at) < num("retry") then
        return false
    end

    local held = bagCount(itemId)
    if held == 0 then
        if not (p and p.itemId == itemId) then
            AA.Log:Debug(LOG, "asked to equip %d in slot %d and there is none in the bags.",
                itemId, slot)
        end
        self._pending = { itemId = itemId, slot = slot, at = t }
        return false
    end

    self._pending = { itemId = itemId, slot = slot, at = t }
    pcall(function()
        local P = AA.Engine and AA.Engine.protected
        local fn = (P and P.EquipItemByName)
            or (Host.C_Item and Host.C_Item.EquipItemByName)
            or Host.EquipItemByName
        if not fn then error("no C_Item.EquipItemByName", 0) end
        -- Classic: EquipItemByName refuses a bag inventory slot (31-34) as
        -- "Invalid inventory dstSlot"; the same call with no slot puts the bag
        -- in the first empty bag slot. Measured live on classic_beta 1.60.
        local bagSlot = slot >= 30 and AA.Flavour and AA.Flavour:IsClassic()
            and self:SlotItemId(slot) == nil
        if type(Host.Unlock) ~= "function" then error("Host.Unlock unavailable", 0) end
        if bagSlot then return Host.Unlock(fn, itemId) end
        return Host.Unlock(fn, itemId, slot)
    end)

    if self:SlotItemId(slot) == itemId then
        self._pending = nil
        AA.Log:Info(LOG, "equipped %d in slot %d.", itemId, slot)
        return true
    end
    return false
end

function Equipping:Init()
    AA.Log:Debug(LOG, "ready")
end

AA.Equipping = Equipping
return Equipping
