-- aa/systems/fishing_lure.lua -- AA.FishingLure
--
-- Tester suggestion 2026-11-09: "auto lure usage for fishing". When the fishing pole's
-- temporary lure has expired, put a lure from the bags on it again.
--
-- Classic only (fishing_classic.lua calls Tick before it casts). Pure rules at the top
-- (tools/test_fishing_lure.lua); the client side below goes through GuideCraft.io, the
-- seam that already applies weapon enchants (use the item, the client enters
-- item-targeting, PickupInventoryItem(16) applies it, the replace popup is refused).
--
-- NIL IS A QUESTION. GetWeaponEnchantInfo() answers a real false for an unenchanted
-- hand (CBAPI-5, measured on a warrior); only that false means "no lure". A nil, a
-- secret, or a missing function is "cannot tell" and applies NOTHING -- the opposite
-- error would re-apply a lure over a good one every tick. A lure that applied but
-- never reads back is tried at most TRIES times, then left alone for BACKOFF seconds.
--
-- Lure ids are the classic_beta item_names.lua ids (from the client files), and the
-- bags are matched by id first, by name second.
local Host, AA = ...

local Lure = { name = "FishingLure" }

-- Best bonus last. bonus = fishing skill, 10 minutes. (The item's own tooltip is the
-- authority on live numbers; the order is all the picker needs.)
Lure.LURES = {
    { key = "shiny bauble",             name = "Shiny Bauble",             id = 6529, bonus = 25 },
    { key = "nightcrawlers",            name = "Nightcrawlers",            id = 6530, bonus = 50 },
    { key = "aquadynamic fish lens",    name = "Aquadynamic Fish Lens",    id = 6811, bonus = 50 },
    { key = "bright baubles",           name = "Bright Baubles",           id = 6532, bonus = 75 },
    { key = "flesh eating worm",        name = "Flesh Eating Worm",        id = 7307, bonus = 75 },
    { key = "aquadynamic fish attractor", name = "Aquadynamic Fish Attractor", id = 6533, bonus = 100 },
}

Lure.SLOT      = 16     -- main hand
Lure.TRIES     = 3      -- applications that never read back before backing off
Lure.BACKOFF   = 120    -- s
Lure.GAP       = 2.5    -- s between two steps
Lure.APPLY_MAX = 12     -- s to wait for the application cast before judging it

-- Settings choices for the panel: "best" first.
function Lure.Choices()
    local out = { { key = "best", label = "Best available" } }
    for i = #Lure.LURES, 1, -1 do
        local l = Lure.LURES[i]
        out[#out + 1] = { key = l.key, label = l.name }
    end
    return out
end

-- === PURE ===============================================================

-- available = { [lureKey] = true } for the lures that are in the bags.
-- preferred = "best"/nil or a lure key. -> lure entry | nil.
-- A preferred lure that is not in the bags falls back to the best one that is.
function Lure.Pick(available, preferred)
    if type(available) ~= "table" then return nil end
    if preferred and preferred ~= "best" then
        for _, l in ipairs(Lure.LURES) do
            if l.key == preferred and available[l.key] then return l end
        end
    end
    local best
    for _, l in ipairs(Lure.LURES) do
        if available[l.key] and (not best or l.bonus >= best.bonus) then best = l end
    end
    return best
end

-- enchant: "none" (a real false), "active", or nil = cannot tell.
-- s = { enabled, enchant, combat, casting, channelling, poleOk, lure, now, nextAt }
-- -> "apply" | "wait", reason
function Lure.Decide(s)
    if not s.enabled then return "wait", "off" end
    if s.enchant ~= "none" then return "wait", (s.enchant == "active") and "lure active" or "unreadable" end
    if s.poleOk ~= true then return "wait", "pole not confirmed" end
    if s.combat ~= false then return "wait", (s.combat == nil) and "combat unreadable" or "in combat" end
    if s.casting ~= false or s.channelling ~= false then return "wait", "mid-cast" end
    if not s.lure then return "wait", "no lure in bags" end
    if s.nextAt and s.now and s.now < s.nextAt then return "wait", "throttled" end
    return "apply", "lure expired"
end

-- Reading of GetWeaponEnchantInfo()'s first two returns: has (boolean), expiry ms.
-- Only a real false is "none"; true is "active"; anything else is a question.
function Lure.ReadEnchant(has)
    if has == false then return "none" end
    if has == true then return "active" end
    return nil
end

-- Is this item a fishing pole? classID 2 / subClassID 20 from GetItemInfoInstant, else
-- the name. unknown -> nil.
function Lure.IsPole(classID, subClassID, name)
    if classID == 2 and subClassID == 20 then return true end
    if type(name) == "string" and name ~= "" then
        local n = name:lower()
        if n:find("fishing pole", 1, true) or n:find("angler", 1, true) then return true end
        if classID ~= nil then return false end
        return nil
    end
    if classID ~= nil then return false end
    return nil
end

-- === CLIENT =============================================================

local function cfg(key, default)
    if AA and AA.Config and AA.Config.Get then return AA.Config:Get("fishing." .. key, default) end
    return default
end

local function unwrap(v) return AA and AA.Unwrap and AA.Unwrap(v) or v end

local function io() return AA and AA.GuideCraft and AA.GuideCraft.io end

function Lure.readEnchant()
    local fn = GetWeaponEnchantInfo
    if type(fn) ~= "function" then return nil end
    local ok, has = pcall(function() return (fn()) end)
    if not ok then return nil end
    has = unwrap(has)
    return Lure.ReadEnchant(has)
end

function Lure.poleOk()
    local id
    pcall(function()
        local f = GetInventoryItemID
        if f then id = AA.UnwrapNum and AA.UnwrapNum(f("player", Lure.SLOT)) or f("player", Lure.SLOT) end
    end)
    if type(id) ~= "number" then return nil end
    local classID, subClassID, name
    pcall(function()
        local f = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
        if f then
            local _, _, _, _, _, c, sc = f(id)
            classID, subClassID = tonumber(c), tonumber(sc)
        end
        local g = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if g then name = unwrap((g(id))) end
    end)
    return Lure.IsPole(classID, subClassID, name)
end

local function inBags()
    local A = AA and AA.Actions
    local avail = {}
    if not (A and A._FindItemInBags) then return avail end
    for _, l in ipairs(Lure.LURES) do
        local ok, bag = pcall(function() return A:_FindItemInBags(l.id) end)
        if ok and bag then avail[l.key] = true end
    end
    return avail
end

local function log(level, fmt, ...)
    if AA and AA.Log and AA.Log[level] then AA.Log[level](AA.Log, "FishingLure", fmt, ...) end
end

-- One step per call. Returns true while this module holds the tick (the caller must
-- not cast), false when fishing may go on.
--   phase nil   -> decide; "apply": use the lure, phase "target"
--   "target"    -> item-targeting up? pick the main hand, phase "settle"
--   "settle"    -> refuse a replace popup; wait for the application cast to end and
--                  the enchant to read back
function Lure:Tick(now)
    local st = self._st
    if not st then st = { tries = 0 }; self._st = st end
    local X = io()
    if not X then return false end

    if st.phase then
        local casting
        pcall(function() casting = UnitCastingInfo and (UnitCastingInfo("player") ~= nil) end)
        if st.phase == "target" then
            if now - st.at < 0.3 then return true end
            if X.targeting() == true then
                X.pickupSlot(Lure.SLOT)
                st.phase, st.at = "settle", now
                return true
            end
            -- The use did not enter targeting: the lure was not consumed.
            if X.cursorItem() == true then X.clearCursor() end
            st.phase, st.nextAt = nil, now + Lure.GAP
            st.tries = st.tries + 1
            log("Debug", "lure use did not enter item-targeting (try %d)", st.tries)
            return false
        end
        if st.phase == "settle" then
            if X.refuseReplace() then
                if X.targeting() == true then X.stopTargeting() end
                st.phase, st.nextAt = nil, now + Lure.BACKOFF
                log("Debug", "replace popup refused -- a lure is already on the pole")
                return false
            end
            if (now - st.at < 0.6 or casting) and now - st.at < Lure.APPLY_MAX then
                return true
            end
            st.phase = nil
            if Lure.readEnchant() == "active" then
                st.tries = 0
                log("Info", "applied %s to the fishing pole", tostring(st.lureName))
            else
                st.tries = st.tries + 1
                st.nextAt = now + Lure.GAP
                log("Debug", "lure did not read back (try %d)", st.tries)
            end
            return false
        end
        st.phase = nil
        return false
    end

    if st.tries >= Lure.TRIES then
        st.tries, st.nextAt = 0, now + Lure.BACKOFF
        log("Info", "lure never read back after %d tries -- backing off %ds", Lure.TRIES, Lure.BACKOFF)
        return false
    end

    -- Cheap guards first so a bag scan is not paid every tick.
    if not cfg("lure_enabled", true) then return false end
    if st.nextAt and now < st.nextAt then return false end
    local enchant = Lure.readEnchant()
    if enchant ~= "none" then return false end

    local combat, casting, channelling
    pcall(function()
        local v = UnitAffectingCombat and UnitAffectingCombat("player")
        v = unwrap(v)
        if type(v) == "boolean" then combat = v end
        local c = UnitCastingInfo and UnitCastingInfo("player")
        casting = (c ~= nil)
        local ch = UnitChannelInfo and UnitChannelInfo("player")
        channelling = (ch ~= nil)
    end)
    local lure = Lure.Pick(inBags(), cfg("lure_choice", "best"))
    local act, why = Lure.Decide({
        enabled = true, enchant = enchant, combat = combat, casting = casting,
        channelling = channelling, poleOk = Lure.poleOk(), lure = lure, now = now,
        nextAt = st.nextAt,
    })
    if act ~= "apply" then
        if why == "no lure in bags" and not st.warnedNone then
            st.warnedNone = true
            log("Info", "pole has no lure and none is in the bags")
        end
        return false
    end
    st.warnedNone = nil
    if X.useItem(lure.id) then
        st.phase, st.at, st.lureName = "target", now, lure.name
        return true
    end
    st.tries = st.tries + 1
    st.nextAt = now + Lure.GAP
    return false
end

function Lure:Reset() self._st = nil end

AA.FishingLure = Lure
return Lure
