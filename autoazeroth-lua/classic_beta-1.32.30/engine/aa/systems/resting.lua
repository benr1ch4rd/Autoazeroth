-- aa/systems/resting.lua
-- Eat, drink and bandage between fights.
--
-- === WHY THIS EXISTS =====================================================
--
-- Owner, 2026-09-28, specifying the new states: "heal - heal before the next
-- fight". There was NOTHING for this anywhere in the codebase -- no eating, no
-- drinking, no resting, no bandage. A levelling character that never sits down
-- pulls the next mob at 40% and dies to it.
--
-- === IT NEVER CASTS ======================================================
--
-- Owner's call, asked directly and answered: bandage and food only, the quest
-- engine does not cast. That keeps ONE owner for spells -- the rotation -- and
-- means this file cannot fight it for the global cooldown or double-heal.
--
-- === FOOD AND DRINK ARE THE SAME ITEM CLASS ==============================
--
-- MEASURED on the owner's bags, 2026-09-28, not assumed:
--
--   Ice Cold Milk           1179    [class 0, subclass 5]   a DRINK
--   Refreshing Spring Water  159    [class 0, subclass 5]   a DRINK
--   Tough Jerky              117    [class 0, subclass 5]   FOOD
--   Bean Soup              16166    [class 0, subclass 5]   FOOD
--   Healing Herb             961    [class 0, subclass 5]   neither, really
--   Mining for Dummies    247840    [class 0, subclass 8]   a book
--
-- So class 0 / subclass 5 is "Food & Drink" and correctly excludes the book --
-- but it does NOT tell food from drink. Nothing readable does, short of parsing
-- the item's spell effect.
--
-- SO WE LEARN IT BY OUTCOME. Use an item, watch which bar moved, remember. That
-- needs no item database, cannot go stale when the server changes a recipe, and
-- follows this project's own rule about protected calls: judge the OUTCOME,
-- never the return. An item that moves neither bar is remembered as useless and
-- not tried again -- which is what happens to Healing Herb, at the cost of one
-- wasted use, once.
--
-- === EVERY NUMBER IS A PERCENT ===========================================
--
-- `unit.hp` on this client is a PERCENTAGE (the warlock rotation gates on
-- `thp <= 25`), so everything here is in percent and nothing divides two client
-- reads -- which on this build can be Secret Values, where arithmetic THROWS.
local Host, AA = ...

local Resting = { name = "Resting" }

local LOG = "Resting"

local CFG = "rest."

-- Class 0 / subclass 5, measured above. Named rather than inlined so the
-- measurement and the constant cannot drift apart.
local ITEM_CLASS_CONSUMABLE = 0
local ITEM_SUBCLASS_FOOD_DRINK = 5

local DEF = {
    enabled     = true,
    healthPct   = 60,   -- sit down at or below this
    manaPct     = 50,
    targetPct   = 90,   -- and stand up at or above this
    maxSecs     = 45,   -- the episode cap
    stallSecs   = 6,    -- no gain for this long -> the item is not working
}

local function cfg(key)
    if not AA.Config then return DEF[key] end
    local v = AA.Config:Get(CFG .. key, DEF[key])
    if v == nil then return DEF[key] end
    return v
end

local function num(key)
    local v = tonumber(cfg(key))
    return v or DEF[key]
end

local function bool(key)
    local v = cfg(key)
    if v == nil then return DEF[key] and true or false end
    return v and true or false
end

-- === THE PURE CORE =======================================================
--
-- Separated so the RULES can be argued with offline. Everything below reads the
-- client; everything here is arithmetic on numbers the caller supplies.

-- Do we want to sit down? Returns a reason string, or nil.
--
-- A NIL PERCENT IS A QUESTION, not an emergency: an unreadable health bar must
-- not park the bot on the floor, so it answers "no".
function Resting._wants(hpPct, manaPct, usesMana, c)
    c = c or {}
    local hpFloor = c.healthPct or DEF.healthPct
    local mpFloor = c.manaPct or DEF.manaPct
    if type(hpPct) == "number" and hpPct <= hpFloor then
        return ("health %d%%"):format(hpPct)
    end
    if usesMana and type(manaPct) == "number" and manaPct <= mpFloor then
        return ("mana %d%%"):format(manaPct)
    end
    return nil
end

-- Are we topped up enough to stand? Same nil rule, inverted: an unreadable bar
-- must not hold us down forever, so it answers "yes, we are done".
function Resting._satisfied(hpPct, manaPct, usesMana, c)
    c = c or {}
    local target = c.targetPct or DEF.targetPct
    local hpOk = (type(hpPct) ~= "number") or hpPct >= target
    local mpOk = (not usesMana) or (type(manaPct) ~= "number") or manaPct >= target
    return hpOk and mpOk
end

-- WHICH BAR MOVED. The whole food/drink question, answered by observation.
-- Returns "health", "mana", "both" or nil.
--
-- The threshold is 2 percentage points rather than "any change at all", because
-- health and mana regenerate on their own out of combat -- a 1% drift proves
-- nothing about the item we just ate.
function Resting._learn(hpBefore, hpAfter, mpBefore, mpAfter)
    local GAIN = 2
    local h = (type(hpBefore) == "number" and type(hpAfter) == "number")
        and (hpAfter - hpBefore) >= GAIN
    local m = (type(mpBefore) == "number" and type(mpAfter) == "number")
        and (mpAfter - mpBefore) >= GAIN
    if h and m then return "both" end
    if h then return "health" end
    if m then return "mana" end
    return nil
end

-- Choose an item for what we need. `learned` maps itemId -> "health"/"mana"/
-- "both"/false, where false means "tried it, it did nothing".
--
-- KNOWN-GOOD FIRST, then unknowns, and never a known-useless one. Trying an
-- unknown is how the table gets filled, so it must stay reachable -- but only
-- after everything we already trust.
function Resting._pick(candidates, need, learned)
    if type(candidates) ~= "table" then return nil end
    learned = learned or {}
    local unknown
    for i = 1, #candidates do
        local id = candidates[i]
        local k = learned[id]
        if k == nil then
            unknown = unknown or id
        elseif k ~= false then
            if k == "both" or k == need then return id end
        end
    end
    return unknown
end

-- === THE LIVE LAYER ======================================================

local function pct(cur, max)
    local c = AA.UnwrapNum and AA.UnwrapNum(cur) or tonumber(cur)
    local m = AA.UnwrapNum and AA.UnwrapNum(max) or tonumber(max)
    if not (c and m) or m <= 0 then return nil end
    return math.floor((c / m) * 100 + 0.5)
end

local function healthPct()
    local v
    pcall(function() v = pct(UnitHealth("player"), UnitHealthMax("player")) end)
    return v
end

local function manaPct()
    local v
    pcall(function()
        -- 0 is the mana power type on every flavour this project supports.
        v = pct(UnitPower("player", 0), UnitPowerMax("player", 0))
    end)
    return v
end

-- Does this character have a mana bar worth waiting on? A warrior's rage bar is
-- also power type 1, so asking for mana specifically is what keeps a rogue or a
-- warrior from sitting down to drink something they cannot use.
local function usesMana()
    local max
    pcall(function() max = AA.UnwrapNum and AA.UnwrapNum(UnitPowerMax("player", 0))
        or tonumber(UnitPowerMax("player", 0)) end)
    return (max or 0) > 0
end

-- Food & Drink in the bags, by item id, nearest-first is meaningless here so
-- bag order is fine. Cached briefly: this walks every slot and is called from a
-- tick.
-- IDS FOR MEMORY, NAMES FOR USE. AA.Actions:UseItem is NAME-based --
-- _FindItemInBags(name) under the hood, and its header records that contract --
-- so an item id handed to it would never match anything. The id is still what we
-- LEARN against, because a name is localised and a rank-up changes it.
local BAG_TTL = 2
local bagCache, bagNames, bagCacheAt = nil, nil, -1

local function foodInBags()
    local now = (GetTime and GetTime()) or 0
    if bagCache and (now - bagCacheAt) < BAG_TTL then return bagCache, bagNames end
    local out, names = {}, {}
    local CC = C_Container
    -- _G.GetItemInfo DOES NOT EXIST on this build -- measured 2026-09-28, only
    -- C_Item.GetItemInfo does. aa/systems/selling.lua reads both for the same
    -- reason; anything assuming the bare global is dead here.
    local getInfo = GetItemInfo or (C_Item and C_Item.GetItemInfo)
    if CC and CC.GetContainerNumSlots and CC.GetContainerItemInfo and getInfo then
        for bag = 0, 4 do
            local okS, slots = pcall(CC.GetContainerNumSlots, bag)
            if okS and type(slots) == "number" then
                for slot = 1, slots do
                    local okI, info = pcall(CC.GetContainerItemInfo, bag, slot)
                    if okI and type(info) == "table" then
                        local id = AA.UnwrapNum and AA.UnwrapNum(info.itemID)
                            or tonumber(info.itemID)
                        if id then
                            pcall(function()
                                local _, _, _, _, _, _, _, _, _, _, _, cid, sub = getInfo(id)
                                cid = AA.UnwrapNum and AA.UnwrapNum(cid) or tonumber(cid)
                                sub = AA.UnwrapNum and AA.UnwrapNum(sub) or tonumber(sub)
                                if cid == ITEM_CLASS_CONSUMABLE
                                    and sub == ITEM_SUBCLASS_FOOD_DRINK then
                                    local nm = getInfo(id)
                                    nm = AA.Unwrap and AA.Unwrap(nm) or nm
                                    if type(nm) == "string" and nm ~= "" then
                                        out[#out + 1] = id
                                        names[id] = nm
                                    end
                                end
                            end)
                        end
                    end
                end
            end
        end
    end
    bagCache, bagNames, bagCacheAt = out, names, now
    return out, names
end

-- What this character has learned about its own consumables, kept in config so
-- it survives a reload -- the knowledge costs a wasted item to acquire and there
-- is no reason to pay for it twice.
local function learned()
    if not AA.Config then return {} end
    local t
    pcall(function() t = AA.Config:Get(CFG .. "learned", nil) end)
    return type(t) == "table" and t or {}
end

local function remember(itemId, kind)
    if not (AA.Config and itemId) then return end
    local t = learned()
    t[tostring(itemId)] = kind or false
    pcall(function() AA.Config:Set(CFG .. "learned", t) end)
end

local function learnedFor(id)
    local t = learned()
    local v = t[tostring(id)]
    if v == nil then return nil end
    return v
end

-- Anything hostile close enough to make sitting down a bad idea.
local function enemyNear(yards)
    local OM = AA.ObjectManager
    if not OM then return false end
    local near = false
    pcall(function()
        for _, u in ipairs(OM:List("enemies")) do
            local d = u.distance
            if type(d) == "number" and d <= yards and not u.dead then
                near = true
                return
            end
        end
    end)
    return near
end

-- === PUBLIC ==============================================================

-- === ONE RESTING SYSTEM (owner's call, 2026-09-30) ======================
--
-- aa/systems/rest.lua (AA.Rest) now owns eating, drinking and bandaging
-- EVERYWHERE -- questing, gathering, after a resurrect -- from the client-data
-- consumables catalogue. Two systems would have used items in the same second
-- while questing and shared the rest.* prefix. This file is kept as the quest
-- engine's stand-down hook (quest_engine.lua calls Resting:Tick and enters its
-- REST state on a non-nil answer), and its pure helpers above stay for
-- tools/test_resting.lua. Its old keys (rest.healthPct / manaPct / targetPct /
-- maxSecs) now seed AA.Rest's defaults -- see Rest._cfg.

function Resting:IsResting()
    return (AA.Rest and AA.Rest.IsResting and AA.Rest:IsResting()) and true or false
end

function Resting:Wants() return nil end
function Resting:HasWork() return self:IsResting() end
function Resting:Stop(why)
    if AA.Rest and AA.Rest.Stop then AA.Rest:Stop(why) end
end

-- Non-nil = questing stands down in REST. Never uses an item itself.
function Resting:Tick()
    if AA.ConsumableUpkeep and AA.ConsumableUpkeep.IsBusy and AA.ConsumableUpkeep:IsBusy() then return "putting a weapon stone on" end
    if not self:IsResting() then return nil end
    local why = AA.Rest.Reason and AA.Rest:Reason() or nil
    return "resting -- " .. tostring(why or "regenerating")
end

function Resting:Init()
    AA.Log:Debug(LOG, "ready")
end

AA.Resting = Resting
return Resting
