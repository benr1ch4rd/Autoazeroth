-- aa/systems/selling.lua
-- Auto Sell: vendor junk at a merchant, filtered by item quality.
--
-- Owner, 2026-08-05: "we also need 'Auto Sell' toggle on off, we need to look at
-- how V1 did this the Baneto way.... id also like to have a filter for rarity?
-- Grey, Green, Blue, Purple etc etc".
--
-- === WHAT WAS TAKEN FROM BANETO ==========================================
--
-- The reference is docs/b-src.lua (88,740 lines). Two things there are worth
-- copying exactly, and neither is obvious from the outside:
--
--   the predicate shape   :29218-29251  a BLACKLIST, one clause per rule,
--                                       `return true` meaning DO NOT SELL
--   the protected call    :12640-12646  Unlock("pcall", C_Container.UseContainerItem, i, z)
--
-- The blacklist shape matters because it is what makes this file extensible
-- without rewriting: every new exclusion is one more early return, never a
-- longer boolean. Baneto has about twenty of them (drinks, HP potions, MP
-- potions, ores, herbs, a user do-not-sell list keyed by itemLink); this has
-- the quality rules plus the four structural refusals below, and new ones drop
-- in beside them.
--
-- LEGENDARY IS REFUSED UNCONDITIONALLY, with no setting behind it, and Baneto
-- checks it BEFORE the epic gate (:29242 sits above :29247). That ordering is
-- deliberate, not accident: it means the purple toggle can never reach a
-- legendary. Kept, and widened -- artifact, heirloom and the WoW Token are on
-- the same side of the line here.
--
-- === UNREADABLE MEANS KEEP ===============================================
--
-- Every other system in V2 resolves an unreadable field as "allow" (see the
-- creature-type note in looting.lua:80). This one inverts that, and the inverse
-- is the correct default here: a corpse wrongly skipped costs one skin, while an
-- item wrongly sold is gone past the twelve buyback slots. Anything this file
-- cannot read, it does not sell.
local Host, AA = ...

local LOG = "Selling"

local Selling = {
    _active   = false,   -- a merchant is open and we are working through the bags
    _sold     = 0,       -- items vendored this visit
    _lastSell = 0,       -- GetTime() of the last UseContainerItem
    _startedAt = nil,
}

-- AA.Config has no RegisterDefaults (see looting.lua:45) -- defaults live here
-- and every read goes through cfg().
--
-- DEFAULT IS GREY ONLY, plus the narrow white-trash rule below (sell_white_trash).
-- Anything else vendors real value the first time the
-- feature is switched on, before the user has looked at the filter: white
-- includes crafting reagents, green includes everything the character is
-- wearing that is not soulbound-protected. Grey is the one quality that exists
-- to be sold.
local DEFAULTS = {
    auto_sell = false,
    sell_poor     = true,    -- 0  Poor       (grey)
    sell_common   = false,   -- 1  Common     (white)
    sell_uncommon = false,   -- 2  Uncommon   (green)
    sell_rare     = false,   -- 3  Rare       (blue)
    sell_epic     = false,   -- 4  Epic       (purple)
    -- Regen protection (owner, 2026-09-30). ON by default: vendoring the food
    -- a resting bot is about to need is the expensive mistake. See _keep.
    never_sell_health_regen = true,   -- food, bandages, healing potions, healthstones
    never_sell_mana_regen   = true,   -- drink, mana potions
    -- WHITE VENDOR TRASH (owner, 2026-10-20: sell whites too, "but NOT quest
    -- items!"). ON by default because the owner asked for it. Narrower than
    -- sell_common, which sells EVERY white: this sells only a white that
    -- AA.Destroying.ExpendableWhite clears (the same rules the loot agent uses
    -- to pick a quest-loot sacrifice) AND that is either gear the AutoGear
    -- evaluator calls useless, or meat / leather. See _whiteTrash.
    sell_white_trash = true,
    -- White CLOTH too (First Aid wants it). OFF by default.
    sell_white_trade = false,
}

-- WoW: Forever (any flavour but retail) reads some defaults of its own (owner, 2026-11-22,
-- "make tonight's settings the defaults"). An unreadable flavour is a question: the retail
-- default stands. tools/test_forever_defaults.lua.
-- Auto Sell is ON there; the one default every reader of inventory.auto_sell asks.
function Selling.AutoSellDefault()
    local ok, retail = pcall(function() return AA.Flavour:IsRetail() end)
    return ok and retail == false
end

local function cfg(key)
    if key == "auto_sell" then return AA.Config:Get("inventory.auto_sell", Selling.AutoSellDefault()) end
    return AA.Config:Get("inventory." .. key, DEFAULTS[key])
end

-- Quality index -> the config key that gates it, and a name for the log line.
-- Indices 5 and up are absent on purpose: absence IS the refusal, so a future
-- quality the client adds is refused by default rather than silently allowed.
local QUALITY = {
    [0] = { key = "sell_poor",     name = "Poor" },
    [1] = { key = "sell_common",   name = "Common" },
    [2] = { key = "sell_uncommon", name = "Uncommon" },
    [3] = { key = "sell_rare",     name = "Rare" },
    [4] = { key = "sell_epic",     name = "Epic" },
}

-- === THE TWO OVERRIDE LISTS ==============================================
--
-- Owner, 2026-08-05: a "Never Sell" list and an "Always Sell" list, both by
-- itemID -- "so they can never auto sell purples, but we can say a specific
-- purple should always sell".
--
-- Baneto has the first of these (:29202-29217) and NOT the second, and it keys
-- its version by comparing itemLink to itemLink after two GetItemInfo calls per
-- entry per item. These are keyed by ITEM ID instead, which is both cheaper
-- (one table lookup, no API call) and more correct: two items can share a name,
-- and a link carries the specific instance's level and bonus IDs, so the same
-- item at a different level does not compare equal to itself.
--
-- Stored as ARRAYS, not sets, so the UI can show them in the order the user
-- added them. The set is derived and memoised, and invalidated on every write.
-- DESTROY is a THIRD list here rather than in its own file purely so it shares
-- this plumbing and the settings UI block. The list is data; the acting on it
-- lives in aa/systems/destroying.lua, because Selling must never delete
-- anything and a module called Selling that destroys items is a lie.
--
-- Owner, 2026-09-20, on what may be destroyed: "we should only destroy what is
-- in the destroy list...". So there is no quality cap, no Never Sell veto and
-- no sell-price rule -- adding an id to this list IS the consent, and nothing
-- second-guesses it. Note the consequence: a mistyped id destroys whatever that
-- id turns out to be.
-- MAIL is the FOURTH list (2026-10-18, docs/superpowers/specs/2026-10-18-
-- fishing-rare-drops-design.md): the Mail Items whitelist. Only items on it
-- (plus a running rare-drop script's own @itemid) are ever mailed, and being
-- on it VETOES selling and destroying -- see MailVeto below.
-- NOTABLE is the FIFTH (owner, 2026-10-18: "can we add Strange Goop to notable
-- loot? ... the notable loot should have its own list"). It is NOT an inventory
-- list -- nothing here sells, keeps or mails by it; AA.Notifications reads it to
-- send a Discord message when a listed item enters the bags. It shares this
-- plumbing purely for the settings list editor, and its key is a FULL config
-- path (it lives with the other notification settings), which is what a key
-- containing a "." means below.
local LIST_KEYS = { never = "never_sell", always = "always_sell", destroy = "destroy_list",
                    mail = "mail_list", notable = "notifications.notable_items" }

-- A list nobody has ever written. Only Notable has one: Strange Goop (187662)
-- on RETAIL, because the owner asked for it; every Classic flavour starts empty
-- (it is a Shadowlands item). The default is never written back on its own --
-- the first add or delete stores a real array, after which an EMPTY array is
-- the user's answer and the default does not return. A client whose flavour
-- did not read gets the empty list this time and is asked again next read.
-- === PROFESSION TOOLS ARE NEVER SOLD OR DESTROYED (owner, 2026-11-19) =====
--
-- "add all the profession tools like skinning knife, pickaxe etc to the do not sell list ... and do
-- not destroy list ... fishing rod too". Two layers:
--   * IDS: the tools named in the repo (Destroying's sacrifice list carried the same ones) plus the
--     basic Fishing Pole. These are also the DEFAULT content of the Never Sell list, so they show in
--     the editor.
--   * KIND: on this client the Mining Pick, Blacksmith Hammer and Skinning Knife read as weapon
--     subclass 14 (Miscellaneous) and every fishing pole as weapon subclass 20 (measured live
--     2026-11-19), so any item of those kinds is a tool, known by id or not.
-- IsProfessionTool is a veto applied on top of the lists (_keep, and Destroying's destroy list): once a
-- user edits the list the stored array replaces the default, which must not un-protect a pickaxe.
Selling.TOOL_IDS = {
    2901, 5956, 7005,            -- Mining Pick, Blacksmith Hammer, Skinning Knife
    6256,                        -- Fishing Pole
    6218, 6339, 11130, 11145, 16207,   -- runed enchanting rods
    6219, 10498,                 -- Arclight Spanner, Gyromatic Micro-Adjustor
    4471, 5060,                  -- Flint and Tinder, Thieves' Tools
}
local TOOL_SET = {}
for _, id in ipairs(Selling.TOOL_IDS) do TOOL_SET[id] = true end
local TOOL_WEAPON_SUBCLASSES = { [14] = true, [20] = true }   -- Miscellaneous (tools), Fishing Poles

function Selling.IsProfessionTool(id)
    id = tonumber(id)
    if not id then return false end
    if TOOL_SET[id] then return true end
    local isTool = false
    pcall(function()
        local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if not get then return end
        local r = { get(id) }
        local class, sub = tonumber(AA.Unwrap and AA.Unwrap(r[12]) or r[12]), tonumber(AA.Unwrap and AA.Unwrap(r[13]) or r[13])
        if class == 2 and sub and TOOL_WEAPON_SUBCLASSES[sub] then isTool = true end
    end)
    return isTool
end

local function listDefault(which)
    if which == "never" then
        local out = {}
        for i, id in ipairs(Selling.TOOL_IDS) do out[i] = id end
        return out
    end
    if which ~= "notable" then return {} end
    local ok, retail = pcall(function()
        local F = AA.Flavour
        return F and F.IsRetail and F:IsRetail()
    end)
    if ok and retail == true then return { 187662 } end
    return {}
end

local listSets = {}     -- [which] = { [id] = true }, rebuilt lazily

local function fullKey(key)
    if key:find(".", 1, true) then return key end
    return "inventory." .. key
end

local function listArray(which)
    local key = LIST_KEYS[which]
    if not key then return {} end
    local v = AA.Config:Get(fullKey(key), nil)
    if type(v) ~= "table" then return listDefault(which) end
    return v
end

-- The cached set is only good while the stored list is the one it was built
-- from. Built before the character's profile finished loading (or kept across
-- a profile switch) it stayed the EMPTY set for the whole session, and Never
-- Sell vetoed nothing (issue 17: Linen Cloth sold from the Never Sell tab).
local function listSet(which)
    local arr = listArray(which)
    local c = listSets[which]
    if c and c.src == arr and c.n == #arr and c.last == arr[#arr] then return c.set end
    local set = {}
    for i = 1, #arr do
        local id = tonumber(arr[i])
        if id then set[id] = true end
    end
    listSets[which] = { set = set, src = arr, n = #arr, last = arr[#arr] }
    return set
end

local function listWrite(which, arr)
    local key = LIST_KEYS[which]
    if not key then return end
    AA.Config:Set(fullKey(key), arr)
    AA.Config:Save()
    listSets[which] = nil    -- invalidate; the next read rebuilds it
end

-- Item classes that are never merchandise regardless of quality. 12 is Quest.
-- Most quest items also carry a zero sell price and would be caught by that
-- rule, but not all of them do, and a vendored quest item can mean re-running
-- the quest chain to get it back.
local CLASS_QUEST = 12
local CLASS_KEY   = 13

-- The slot's own quest flag / quest id: true only on a definite yes.
local function questFlag(bag, slot)
    local yes = false
    pcall(function()
        local C = C_Container
        if not (C and C.GetContainerItemQuestInfo) then return end
        local q, qid = C.GetContainerItemQuestInfo(bag, slot)
        if type(q) == "table" then q, qid = q.isQuestItem, q.questID end
        q, qid = AA.Unwrap(q), AA.UnwrapNum(qid)
        if q == true or (type(qid) == "number" and qid > 0) then yes = true end
    end)
    return yes
end

local SELL_INTERVAL = 0.2    -- s between sells: one item per tick, never a burst
local MAX_PER_VISIT = 200    -- runaway guard, not a policy; bags cannot hold this many

-- === READS ===============================================================

-- Everything C_Container hands back can be a Secret Value under
-- ForceTaint_Strong, and a Secret throws on comparison rather than on read --
-- so each field is laundered inside the pcall, before anything looks at it.
local function slotInfo(bag, slot)
    local out
    pcall(function()
        local C = C_Container
        if not (C and C.GetContainerItemInfo) then return end
        local info = C.GetContainerItemInfo(bag, slot)
        if type(info) ~= "table" then return end
        out = {
            itemID  = AA.UnwrapNum(info.itemID),
            quality = AA.UnwrapNum(info.quality),
            count   = AA.UnwrapNum(info.stackCount),
            locked  = AA.SafeBool(false, function() return info.isLocked end),
            link    = AA.Unwrap(info.hyperlink),
        }
        if type(out.link) ~= "string" then out.link = nil end
    end)
    return out
end

-- Sell price and item class, off GetItemInfo. Returns nil for either field it
-- cannot read -- and nil is refused by the caller, so an item still loading from
-- the server is skipped this pass and reconsidered on the next one.
local function itemFacts(itemID)
    local price, classID, name
    pcall(function()
        local get = GetItemInfo or (C_Item and C_Item.GetItemInfo)
        if not get then return end
        local n, _, _, _, _, _, _, _, _, _, sellPrice, cID = get(itemID)
        name    = AA.Unwrap(n)
        price   = AA.UnwrapNum(sellPrice)
        classID = AA.UnwrapNum(cID)
    end)
    if type(name) ~= "string" then name = nil end
    return price, classID, name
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

local function merchantOpen()
    local ok, shown = pcall(function()
        return MerchantFrame and MerchantFrame:IsShown()
    end)
    return (ok and shown) and true or false
end

-- === LIST API ============================================================
--
-- `which` is "never" or "always". Every one of these is safe to call before the
-- keys exist -- an absent list reads as empty rather than as an error.

function Selling:List(which)
    return listArray(which)
end

function Selling:ListHas(which, id)
    id = tonumber(id)
    if not id then return false end
    return listSet(which)[id] == true
end

-- THE MAIL VETO. An item that is to be MAILED must never be sold or destroyed
-- (design anti-goal). True when the id is on the Mail Items list -- whether or
-- not mailing is switched on, because keeping is the safe direction -- or is
-- one of the running rare-drop script's @itemid (AA.FishingRare, which adds
-- them at run time and never writes them into the user's list).
-- Destroying's listed() asks this too, so an item on BOTH the mail list and the
-- destroy list is kept.
function Selling:MailVeto(id)
    id = tonumber(id)
    if not id then return false end
    if listSet("mail")[id] == true then return true end
    local R = AA.FishingRare
    if R and R.ScriptItemSet then
        local ok, set = pcall(R.ScriptItemSet, R)
        -- Could not ask is not "no": keep the item.
        if not ok or type(set) ~= "table" then return true end
        if set[id] then return true end
    end
    return false
end

-- Pulls item IDs out of arbitrary text: bare numbers, "item:12345", and full
-- item links all parse. This is what makes one code path serve typing an ID,
-- alt-clicking an item in, and pasting a whole list at once.
--
-- Order is preserved and duplicates within the text collapse, so pasting a list
-- that repeats an entry does not produce two rows.
function Selling:ParseIDs(text)
    local ids, seen = {}, {}
    if type(text) ~= "string" then return ids end
    -- Links first: "item:12345:..." -- taking the number after "item:" rather
    -- than the first number in the string, which for a link is the colour code.
    for id in text:gmatch("item:(%d+)") do
        local n = tonumber(id)
        if n and not seen[n] then seen[n] = true ids[#ids + 1] = n end
    end
    -- Then bare numbers, but only from text with no link in it -- otherwise a
    -- link's level and bonus IDs would each be read as an item.
    if not text:find("item:") then
        for id in text:gmatch("%d+") do
            local n = tonumber(id)
            if n and n > 0 and not seen[n] then seen[n] = true ids[#ids + 1] = n end
        end
    end
    return ids
end

-- Returns added(boolean), reason. Refuses a duplicate rather than growing the
-- list with it, so the UI can say why nothing appeared.
function Selling:ListAdd(which, id)
    id = tonumber(id)
    if not id or id <= 0 then return false, "not an item id" end
    if not LIST_KEYS[which] then return false, "no such list" end
    if self:ListHas(which, id) then return false, "already on the list" end
    local arr = listArray(which)
    -- COPY, never append in place: Config:Get can hand back the live stored
    -- table, and mutating it would change the saved state before Set is called
    -- -- which makes a refused write look like it succeeded.
    local out = {}
    for i = 1, #arr do out[i] = arr[i] end
    out[#out + 1] = id
    listWrite(which, out)
    return true
end

function Selling:ListRemove(which, id)
    id = tonumber(id)
    if not id or not LIST_KEYS[which] then return false end
    local arr = listArray(which)
    local out, found = {}, false
    for i = 1, #arr do
        if tonumber(arr[i]) == id then found = true else out[#out + 1] = arr[i] end
    end
    if not found then return false end
    listWrite(which, out)
    return true
end

-- Bulk add from pasted text. Returns added, skipped.
function Selling:ListImport(which, text)
    local ids = self:ParseIDs(text)
    local added, skipped = 0, 0
    for i = 1, #ids do
        if self:ListAdd(which, ids[i]) then added = added + 1 else skipped = skipped + 1 end
    end
    return added, skipped
end

-- Name for a row, falling back to the bare ID while the client is still
-- fetching the item. Never returns nil, so a row cannot render blank.
function Selling:ItemLabel(id)
    local _, _, name = itemFacts(tonumber(id) or 0)
    if type(name) == "string" and name ~= "" then
        return ("%d  %s"):format(id, name)
    end
    return ("%d  (loading...)"):format(id)
end

-- === THE PREDICATE =======================================================
--
-- Baneto's shape, one clause per rule, `true` meaning DO NOT SELL. Returns a
-- second value naming the clause that refused, which is what makes Preview()
-- readable and a mis-sell diagnosable after the fact.
--
-- THE ORDER IS THE POLICY. Reading top to bottom:
--
--   1-2  physical facts    nothing is there, or the client has it locked
--   3    NEVER SELL        the user's explicit veto, above every preference
--   4    no vendor value   a fact, not a preference: the merchant will not buy
--   5    ALWAYS SELL       the user's explicit yes -- skips the quality gate
--                          ENTIRELY, legendary included
--   6-7  quality           unreadable, then 5+
--   8    quest item        class 12 / 13 or the slot's quest flag, any quality;
--                          a preference, so an explicit Always Sell beats it
--   9    white             every white (sell_common) or only vendor trash
--                          (sell_white_trash, see _whiteTrash)
--   10   the per-quality toggles for everything else
--
-- Always Sell sits BELOW Never Sell so an item on both lists is kept. That is
-- the safe direction and the only defensible one: the two lists disagreeing is
-- a user mistake, and the recoverable reading of a mistake is "don't sell it".
function Selling:_keep(bag, slot)
    local info = slotInfo(bag, slot)
    if not info then return true, "empty" end
    if not info.itemID then return true, "unreadable id" end
    if info.locked then return true, "locked" end

    if self:ListHas("never", info.itemID) then
        return true, "on the Never Sell list"
    end
    if Selling.IsProfessionTool(info.itemID) then
        return true, "profession tool"
    end

    -- Above Always Sell: an item to be mailed is never vendored, even if the
    -- user also put it on Always Sell (the two disagreeing is a mistake, and
    -- the recoverable reading is keep).
    if self:MailVeto(info.itemID) then
        return true, "on the Mail Items list"
    end

    local price, classID, name = itemFacts(info.itemID)

    -- A zero or unreadable sell price means the merchant will not buy it, so
    -- the call would be a silent no-op. Above the Always Sell check on purpose:
    -- an explicit yes cannot conjure vendor value, and Preview() saying "no
    -- vendor value" is the honest answer to "why is my entry not selling".
    if not price or price <= 0 then return true, "no vendor value" end

    local facts = { name = name, count = info.count, price = price,
                    quality = info.quality, link = info.link }

    if self:ListHas("always", info.itemID) then
        return false, nil, facts
    end

    -- REGEN PROTECTION (owner, 2026-09-30): "never sell health regen (unless item
    -- added to always sell), never sell mana regen (unless item added to always
    -- sell)". Below Always Sell on purpose -- that list is the override. What an
    -- item restores comes from AA.Consumables (the client-data catalogue).
    local r = AA.Consumables and AA.Consumables:Restores(info.itemID)
    if (r == "health" or r == "both") and cfg("never_sell_health_regen") then
        return true, "health regen (protected)"
    end
    if (r == "mana" or r == "both") and cfg("never_sell_mana_regen") then
        return true, "mana regen (protected)"
    end

    if info.quality == nil then return true, "unreadable quality" end

    local q = QUALITY[info.quality]
    if not q then
        -- 5+ : Legendary, Artifact, Heirloom, WoW Token, and anything Blizzard
        -- adds later. Unconditional, exactly as Baneto refuses rarity 5 with no
        -- setting behind it (:29242) -- and still unconditional here for
        -- anything the user has NOT named on the Always Sell list above.
        return true, ("quality %d never sold"):format(info.quality)
    end
    -- QUEST ITEMS, any quality (owner, 2026-10-20: "but NOT quest items!"):
    -- class 12 Quest, 13 Key, or the slot's own quest flag / quest id. Only a
    -- definite yes refuses here; the white-trash rule below also refuses an
    -- UNREADABLE flag.
    if classID == CLASS_QUEST or classID == CLASS_KEY then return true, "quest item" end
    if questFlag(bag, slot) then return true, "quest item" end

    -- SAVING FOR A BAG (owner, 2026-11-19: "vendor as much of the loot as possible" to afford
    -- bigger bags): while a bag is wanted, the stacks Buying calls SPARE (trade goods, greys, gear
    -- this character can never use) are sold too. After the Never Sell / quest / regen protections
    -- above, so none of those is ever overridden. Off the moment every bag slot is filled.
    local BU = AA.Buying
    if BU and BU._saving and BU._spareAt and BU._saving() and BU._spareAt(bag, slot) then
        return false, nil, facts
    end

    -- White: "every white" (sell_common) is the user's explicit choice; else
    -- only the vendor trash that _whiteTrash clears.
    if info.quality == 1 and cfg("sell_common") ~= true then
        if cfg("sell_white_trash") ~= true then
            return true, (q.name .. " not selected")
        end
        local sell, why = self:_whiteTrash(bag, slot)
        if not sell then return true, why end
        return false, nil, facts
    end

    if cfg(q.key) ~= true then
        return true, (q.name .. " not selected")
    end

    return false, nil, facts
end

-- === WHITE VENDOR TRASH ==================================================
--
-- Owner, 2026-10-20. A white sells only when ALL of these hold:
--   * AA.Destroying.ExpendableWhite clears it -- the loot agent's sacrifice
--     rules, shared rather than copied: not a quest item (flag, quest id, class
--     12 / 13; an unreadable flag keeps), not named by any objective of a quest
--     in the log (an unreadable log keeps), not on Never Sell / Mail / Notable,
--     not the Hearthstone, a profession tool or a totem, not food / drink /
--     potions or anything AA.Consumables says restores, not ammo / quiver /
--     bag / reagent / misc / recipe / consumable, not soulbound gear, not a
--     fishing pole, not openable, and it has a vendor price;
--   * and it is one of the kinds a sale takes:
--       gear   only when AA.AutoGear says it is no use (class cannot wear it,
--              or no upgrade over what is worn). Unjudgeable gear keeps.
--       trade  meat and leather; cloth only with sell_white_trade (First Aid).
--              Every other trade good (ore, herbs, parts, elemental...) keeps.
--       other  keeps: nothing says it is trash.
-- Returns sell (bool), reason.
local SUB_CLOTH, SUB_LEATHER, SUB_MEAT = 5, 6, 8

function Selling._questNamed(name)
    local L = AA.Looting
    if not (L and L._questNames) then return nil end
    local okc, names = pcall(L._questNames, L)
    if not okc or type(names) ~= "table" then return nil end
    local n = name:lower()
    for i = 1, #names do
        local t = names[i]
        if type(t) == "string" and t:find(n, 1, true) then return true end
    end
    return false
end

function Selling:_whiteTrash(bag, slot)
    local D = AA.Destroying
    if not (D and D._readSlot and D.ExpendableWhite and D._sacrificeLists) then
        return false, "white rules unavailable"
    end
    local it = D._readSlot(bag, slot)
    if type(it) ~= "table" then return false, "unreadable" end
    local lists = D._sacrificeLists()
    lists.questNamed = Selling._questNamed
    local kind, why = D.ExpendableWhite(it, lists)
    if not kind then return false, why end
    if kind == "gear" then
        local G = AA.AutoGear
        if not (G and G.SellableGearLink) then return false, "gear: no evaluator" end
        if type(it.link) ~= "string" then return false, "gear: no link" end
        return G:SellableGearLink(it.link)
    end
    if kind == "trade" then
        local s = it.subclassID
        if s == SUB_MEAT or s == SUB_LEATHER then return true, "meat / leather" end
        if s == SUB_CLOTH then
            if cfg("sell_white_trade") == true then return true, "cloth" end
            return false, "cloth (kept for First Aid)"
        end
        return false, "trade good (profession material)"
    end
    return false, "white, not known vendor trash"
end

-- Public, and the one to reach for when checking behaviour: it decides without
-- selling, so the filter can be verified against real bags with nothing at risk.
--
--   /run print(AA.Selling:Preview())
--
-- Returns a list of { bag, slot, name, count, price } for what WOULD be sold,
-- and a second list of { bag, slot, reason } for what would not.
function Selling:Preview()
    local sell, keep = {}, {}
    for bag = 0, 4 do
        for slot = 1, bagSlots(bag) do
            local kept, reason, facts = self:_keep(bag, slot)
            if kept then
                if reason ~= "empty" then
                    keep[#keep + 1] = { bag = bag, slot = slot, reason = reason }
                end
            else
                sell[#sell + 1] = {
                    bag = bag, slot = slot,
                    name = (facts and facts.name) or "?",
                    count = (facts and facts.count) or 1,
                    price = (facts and facts.price) or 0,
                }
            end
        end
    end
    return sell, keep
end

-- Preview(), printed. The settings page points the user at this, so it has to
-- produce lines rather than the two table addresses that print(Preview())
-- would give them.
function Selling:Report()
    local sell, keep = self:Preview()
    AA.Log:Info(LOG, "would sell %d item(s), keeping %d:", #sell, #keep)
    for i = 1, #sell do
        local s = sell[i]
        -- print on purpose: Report() is the user's requested preview, meant for chat.
        print(("  SELL  %d/%-2d  %s x%d"):format(s.bag, s.slot, tostring(s.name), s.count))
    end
    for i = 1, #keep do
        local k = keep[i]
        print(("  keep  %d/%-2d  %s"):format(k.bag, k.slot, tostring(k.reason)))
    end
    return #sell, #keep
end

-- === SELLING =============================================================

-- The protected call, in Baneto's form (:12640-12646). A bare
-- C_Container.UseContainerItem does nothing under the unlocker -- the call has
-- to go through Unlock, and with none the sale is refused rather than
-- called directly.
function Selling:_sellSlot(bag, slot)
    local ok, err = pcall(function()
        local C = C_Container
        local fn = C and C.UseContainerItem
        if not fn then error("no C_Container.UseContainerItem", 0) end
        local H = AA.Host
        if not (H and type(H.Unlock) == "function") then error("no Unlock", 0) end
        return H.Unlock(fn, bag, slot)
    end)
    if not ok then
        AA.Log:Error(LOG, "sell failed at %d/%d: %s", bag, slot, tostring(err))
        return false
    end
    return true
end

-- One item per call. Re-scans from the first bag every time rather than walking
-- an index: selling mutates the bags underneath us, and a cached position is
-- wrong the moment a stack collapses.
function Selling:_sellNext()
    for bag = 0, 4 do
        for slot = 1, bagSlots(bag) do
            local kept, _, facts = self:_keep(bag, slot)
            if not kept then
                if self:_sellSlot(bag, slot) then
                    self._sold = self._sold + 1
                    -- self._sold is PER VISIT (reset on each merchant open, see
                    -- _reset below), so the Stats panel cannot read it for a
                    -- session total -- it would show the last vendor trip and
                    -- call it the session. Report each sale as it happens
                    -- instead and let Stats keep the running count.
                    if AA.Stats then pcall(function() AA.Stats:CountSold(1) end) end
                    AA.Log:Info(LOG, "sold %s x%d (%s)",
                        tostring(facts and facts.name or "?"),
                        tonumber(facts and facts.count) or 1,
                        tostring(QUALITY[facts and facts.quality] and
                                 QUALITY[facts.quality].name or "?"))
                end
                return true
            end
        end
    end
    return false
end

function Selling:_finish()
    if not self._active then return end
    self._active = false
    local n = self._sold
    self._sold = 0
    self._startedAt = nil
    -- Kept for whoever reports the visit AFTER the window has closed -- the
    -- quest engine's "vendor run finished (sold N)" is written then, and it
    -- used to read the zero just assigned above. See SoldThisVisit.
    self._lastSold = n
    -- LOG ONLY, no toast (owner, 2026-08-05: toasts are for combat and load
    -- notifications only). The toast that was here would be refused by the
    -- allowlist in toasts.lua anyway; removing the call means it does not even
    -- reach the gate.
    if n > 0 then
        AA.Log:Info(LOG, "vendored %d item(s).", n)
    end
end

-- === TICK ================================================================
--
-- THE RUNNING GATE IS GONE (owner, 2026-08-05: "whenever a vendor window opens
-- where we can sell.... we sell").
--
-- 2.106.0 also required AA.running, so a vendor opened by hand during manual
-- play would not sell. That was my caution, not a requirement, and the owner has
-- overridden it. The reasoning holds up: `inventory.auto_sell` is off by default
-- and the user has to switch it on, so the toggle IS the consent -- a second
-- gate behind it only made the feature look broken when tested at a vendor with
-- the bot stopped.
--
-- The safety that matters is not the gate, it is the predicate: Never Sell,
-- quality 5+, quest items and the per-quality toggles all still refuse before
-- anything is clicked.
function Selling:update()
    if cfg("auto_sell") ~= true then
        if self._active then self:_finish() end
        return
    end
    if not merchantOpen() then
        if self._active then self:_finish() end
        return
    end

    if not self._active then
        self._active = true
        self._sold = 0
        self._startedAt = GetTime()
        self._lastSell = 0
        self._drained = false
        self._lastSold = nil
        -- HUMAN TIMING (classic_beta; 0 elsewhere): one 1-3s pause before the
        -- first sell of a visit, then 0.3-1.2s between items.
        local Hm = AA.Humanise
        self._sellHoldUntil = (Hm and Hm.InteractDelay) and (GetTime() + Hm:InteractDelay(false)) or nil
        self._sellGap = nil
    end

    if self._sold >= MAX_PER_VISIT then
        self._drained = true
        return
    end

    local now = GetTime()
    if self._sellHoldUntil and now < self._sellHoldUntil then return end
    if now - self._lastSell < (self._sellGap or SELL_INTERVAL) then return end
    self._lastSell = now
    do
        local Hm = AA.Humanise
        local g = Hm and Hm.LootGap and Hm:LootGap() or 0
        self._sellGap = g > 0 and g or nil
    end

    -- The scan still runs on every pass for as long as the window is open (an
    -- item whose info was loading is reconsidered, exactly as before); what
    -- changed is that its ANSWER is kept. See IsSelling.
    self._drained = not self:_sellNext()
end

-- True while a merchant is open and there is still something to sell.
--
-- IT USED TO ANSWER `_active`, which is "a merchant is open" and nothing more
-- (tester, 2026-10-09: "Repair not being clicked"). The quest engine's vendor
-- run returns "selling at the vendor" on this ABOVE its buy and repair blocks,
-- so with Auto Sell on it never reached either: it stood at the open window
-- until the 180 s episode cap and walked off unrepaired. The task manager's
-- sell_junk runner waits on it the same way. `_drained` is the last scan
-- finding nothing left to sell.
function Selling:IsSelling()
    return (self._active and not self._drained) and true or false
end

-- Items vendored this visit; once the window has closed, the visit just ended.
function Selling:SoldThisVisit()
    if self._active then return self._sold end
    return self._lastSold or 0
end

-- A new merchant errand is setting off: the last visit's count is not its.
function Selling:ForgetVisit()
    if not self._active then self._lastSold = nil end
end

AA.Selling = Selling

if AA.systems then table.insert(AA.systems, Selling) end

-- Priority 56, ABOVE the intent-only SELL provider in state.lua (54) and above
-- MAIL (55). Two providers can share a name: the ordering is what decides which
-- one gets to speak, and "actually vendoring right now" is more specific than
-- "bags are full enough that selling is due".
if AA.State then
    AA.State:Register("SELL", 56, function()
        if not Selling._active then return nil end
        if Selling._sold > 0 then
            return ("vendoring, %d sold"):format(Selling._sold)
        end
        return "vendoring"
    end)
end

-- Own ticker; V2 has no central loop over AA.systems (see looting.lua:446).
-- 0.2s is the sell cadence itself, so the tick and the throttle are the same
-- number and nothing waits on a slower clock.
do
    local last = GetTime()
    local ticker = CreateFrame("Frame")
    ticker:SetScript("OnUpdate", function()
        local now = GetTime()
        if now - last < 0.2 then return end
        last = now
        if not AA.Selling then return end
        local ok, err = pcall(Selling.update, Selling)
        if not ok then AA.Log:Error(LOG, "tick error: %s", tostring(err)) end
    end)
end

return Selling
