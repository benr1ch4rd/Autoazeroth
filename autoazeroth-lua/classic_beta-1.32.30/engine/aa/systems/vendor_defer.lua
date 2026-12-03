-- aa/systems/vendor_defer.lua
-- STAY FOR A STACK: full bags do not send a quester to the vendor while the
-- quest in hand only needs items that stack onto what it already carries.
--
-- Owner, 2026-10-21: "vendoring is happening too often when questing, can we
-- add a toggle in questing settings which basically does... if quest items can
-- stack and we already have an unfinished stack, stay and complete quest,
-- otherwise, vendor".
--
-- === THE RULE ============================================================
--
-- Asked by the quest engine's vendor gate only when a SELL trip is about to be
-- taken for full bags (aa/systems/quest_engine.lua, _vendorGate). Stay -- do
-- not walk -- when, for the quest the engine is working (its _status.questID):
--
--   * the toggle is on (Questing > Settings, quest.engine.vendorDeferStackable),
--   * at least one ITEM objective is unfinished, and
--   * EVERY unfinished item objective's item is already in the bags in a stack
--     below its max stack size -- a merge needs no free slot.
--
-- Anything else is the old behaviour (vendor): no quest in hand, objectives
-- done, an objective's item not in the bags yet, an item that does not stack
-- (max 1), a stack already full, or ANY read that does not answer. A nil is a
-- question, and the question's safe answer here is the one the bot gave
-- before this file existed.
--
-- Monster / event / object objectives need no slot and do not block a stay.
-- Ordinary loot that does not fit is left on the corpse while we stay -- that
-- is the trade the owner asked for. The partial stack is re-read every tick,
-- so the moment it fills the next tick vendors.
--
-- A repair or restock trip is never held by this: those go anyway, and sell
-- while they are there.
local Host, AA = ...

local D = { name = "VendorDefer" }

D.KEY = "quest.engine.vendorDeferStackable"
D.DEFAULT = true

local LOG = "QuestEngine"

local function unwrap(v)
    if AA.Unwrap then return AA.Unwrap(v) end
    return v
end
local function unwrapNum(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end

function D:Enabled()
    if not (AA.Config and AA.Config.Get) then return D.DEFAULT end
    local ok, v = pcall(function() return AA.Config:Get(D.KEY, D.DEFAULT) end)
    if not ok or v == nil then return D.DEFAULT end
    return v == true
end

-- The item an objective's text names. Classic writes "Scorpid Worker Tail:
-- 3/10", retail "3/10 Scorpid Worker Tail"; either may carry " (Complete)".
function D.ItemFromText(text)
    if type(text) ~= "string" or text == "" then return nil end
    local s = text:gsub("%s*%(Complete%)%s*$", "")
    s = s:gsub("^%s*%d+%s*/%s*%d+%s+", "")
    s = s:gsub("%s*:%s*%d+%s*/%s*%d+%s*$", "")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil end
    return s
end

local function nameFromLink(link)
    if type(link) ~= "string" then return nil end
    local n = link:match("|h%[(.-)%]|h") or link:match("%[(.-)%]")
    if type(n) == "string" and n ~= "" then return n end
    return nil
end

-- Max stack size for an item id, or nil when it cannot be read.
-- C_Item.GetItemInfo's 8th return is itemStackCount (18 returns on
-- classic_beta, MD/classic_beta/client-api.md CBAPI-24; bare GetItemInfo is
-- nil there). GetItemMaxStackByID is used first where a build has it.
function D.MaxStack(id)
    if type(id) ~= "number" then return nil end
    local CI = C_Item
    local n
    if CI and type(CI.GetItemMaxStackByID) == "function" then
        local ok, v = pcall(CI.GetItemMaxStackByID, id)
        if ok then n = unwrapNum(v) end
    end
    if not n then
        local f = (CI and CI.GetItemInfo) or GetItemInfo
        if type(f) == "function" then
            local ok, a = pcall(function() return { f(id) } end)
            if ok and type(a) == "table" then n = unwrapNum(a[8]) end
        end
    end
    if type(n) ~= "number" or n < 1 then return nil end
    return n
end

local function bagCount()
    local n = unwrapNum(NUM_BAG_SLOTS)
    return (type(n) == "number" and n >= 0) and n or 4
end

-- Stacks of an item (by name, case-insensitive) in the general bags:
-- answers { count = total held, room = free stack space, max = max stack,
-- stacks = n }, or nil when the bags cannot be read. stacks == 0 means none
-- held. room is nil when the max stack could not be read.
function D.Stacks(itemName)
    if type(itemName) ~= "string" or itemName == "" then return nil end
    local C = C_Container
    if not (C and C.GetContainerNumSlots and C.GetContainerItemInfo) then return nil end
    local want = itemName:lower()
    local out = { count = 0, room = 0, stacks = 0 }
    local read = false
    for bag = 0, bagCount() do
        local okS, slots = pcall(C.GetContainerNumSlots, bag)
        slots = okS and unwrapNum(slots) or nil
        if slots then
            read = true
            for slot = 1, slots do
                local okI, info = pcall(C.GetContainerItemInfo, bag, slot)
                if okI and type(info) == "table" then
                    local name = unwrap(info.itemName)
                    if type(name) ~= "string" or name == "" then
                        name = nameFromLink(unwrap(info.hyperlink))
                    end
                    if type(name) == "string" and name:lower() == want then
                        local id = unwrapNum(info.itemID)
                        local cnt = unwrapNum(info.stackCount) or 1
                        local max = D.MaxStack(id)
                        out.stacks = out.stacks + 1
                        out.count = out.count + cnt
                        if max and out.room then
                            out.max = max
                            if max > cnt then out.room = out.room + (max - cnt) end
                        else
                            out.room = nil
                        end
                    end
                end
            end
        end
    end
    if not read then return nil end
    return out
end

-- Free stack space for an item already in the bags (0 when none / full /
-- unreadable). Looting uses it to take a quest item onto its stack with no
-- free slot.
function D.StackRoom(itemName)
    local s = D.Stacks(itemName)
    if not s or s.stacks == 0 or not s.room then return 0 end
    return s.room
end

-- The decision. Answers stay (true/false) and, when staying, a list of
-- { item, count, max } for the log; when not, a short reason.
function D:Decide(questID)
    if not self:Enabled() then return false, "off" end
    if questID == nil then return false, "no quest in hand" end
    local QS = AA.QuestState
    if not (QS and QS.Objectives) then return false, "quest log unreadable" end
    local okO, objs = pcall(function() return QS:Objectives(questID) end)
    if not okO or type(objs) ~= "table" or #objs == 0 then
        return false, "objectives unreadable"
    end
    local need = {}
    for i = 1, #objs do
        local o = objs[i]
        if type(o) == "table" and o.finished ~= true and o.type == "item" then
            local item = D.ItemFromText(o.text)
            if not item then return false, "objective item unreadable" end
            local s = D.Stacks(item)
            if not s then return false, "bags unreadable" end
            if s.stacks == 0 then return false, item .. " not in the bags yet" end
            if not s.max then return false, item .. ": stack size unreadable" end
            if s.max <= 1 then return false, item .. " does not stack" end
            if not s.room or s.room < 1 then return false, item .. " stack is full" end
            need[#need + 1] = { item = item, count = s.count, max = s.max }
        end
    end
    if #need == 0 then return false, "no item objective left" end
    return true, need
end

-- The quest engine's call. `qe` is the QuestEngine (its _status names the
-- quest in hand). Says so ONCE per deferral at Info; a new quest or item set
-- is a new deferral.
function D:Stay(qe)
    local st = type(qe) == "table" and qe._status or nil
    local qid = st and st.questID
    local stay, info = self:Decide(qid)
    if not stay then
        self._said = nil
        return false
    end
    local parts, keyParts = {}, {}
    for i = 1, #info do
        local n = info[i]
        parts[#parts + 1] = ("%s (stack %d/%d)"):format(n.item, n.count, n.max)
        keyParts[#keyParts + 1] = n.item
    end
    local key = tostring(qid) .. "|" .. table.concat(keyParts, "|")
    if self._said ~= key then
        self._said = key
        local title = (st and st.questTitle) or ("quest " .. tostring(qid))
        if AA.Log and AA.Log.Info then
            AA.Log:Info(LOG, "bags full, staying: %s needs only %s, vendoring when it is done.",
                tostring(title), table.concat(parts, " and "))
        end
    end
    return true
end

AA.VendorDefer = D
return D
