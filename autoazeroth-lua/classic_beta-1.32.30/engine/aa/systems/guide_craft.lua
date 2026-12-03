-- aa/systems/guide_craft.lua
-- AA.GuideCraft: crafting, cooking and first aid because the RestedXP guide
-- says so, profession skill-ups, and applying a stone / oil / poison to a
-- weapon slot.  RXP fix backlog Wave 4 package P4-D (RXP-36, RXP-37).
--
-- === THE INTERFACE (called by AA.QuestArms:Dispatch -- see quest_arms.lua) ==
--
--   GuideCraft:Handle(act, ctx) -> "running" | "done" | "pass", why
--
--   ctx.key == "craft"   (ACTION; RXP-37) act = { action = "craft",
--       recipeSpellId (may be the profession spell itself), itemId, itemName,
--       qty (how many more) }. "done" finishes the step.
--   ctx.key == "skillup" (ACTION; RXP-37) act = { action = "skillup", skill
--       (any skill but lockpicking: "firstaid", "herbalism", "cooking", ...),
--       target, have, objects }.
--   ctx.key == "useslot" (FIELD; RXP-36) act.action == "useitem" with
--       act.useOnSlot = 16 | 17 or act.useOnSlots = { 16, 17 } -- the item
--       (act.itemId / itemIds / itemName) goes ON the weapon: use it, then
--       PickupInventoryItem(slot), confirm the replace-enchant popup. "done" =
--       this tick's application is done; "pass" falls back to the old useitem
--       arm (which presses the item and picks no slot).
--   ctx = { idx, key, engine = QuestEngine, memo (per step+key episode),
--           first, since, now }
--
-- Client rules: read C_TradeSkillUI only while its window is open
-- ([CBAPI-31.3]); cooking needs a fire ([CBAPI-31.4]); never in combat.
--
-- === WHAT IS DECIDED HERE, AND WHAT IS NOT MEASURED ==========================
--
-- NOT BUYING. A craft whose reagents are not in the bags is PASSED with the
-- reason. Buying is the guide's own vendor step (shopping list), within
-- buy.reserve (owner default O-6); this module never opens a merchant.
--
-- WHICH CALL CRAFTS is not measured on classic_beta ([CBAPI-31.3]). Two are
-- tried in the order exploration.lua uses, each judged by its OUTCOME (the
-- product count in the bags rising), never by a return value: "cast" (the
-- recipe's own spell through the protected CastSpellByID, one item per call,
-- no window) then "tradeskill" (OpenTradeSkill + CraftRecipe(spell, n) once
-- IsTradeSkillReady()). A method that produces nothing in TRIES issues is
-- dropped; the one that worked is remembered for the session.
--
-- SKILL-UPS have no orange / yellow / grey data on this build (the recipe packs
-- carry `learnedAt` only), so a recipe is "grey" by trial: GRAY_AFTER crafts in
-- a row with the skill unchanged and it is set aside for the episode. Cheapest
-- = fewest reagent units; recipes whose learnedAt is within NEAR of the current
-- skill go first (further below it they are likely grey).
--
-- WEAPON ENCHANTS: the item is used (AA.Engine.protected.UseItemByName), the
-- client enters item-targeting, PickupInventoryItem(slot) applies it, the
-- confirmation popup is answered, and GetWeaponEnchantInfo() is the proof. A
-- slot that already reads enchanted is done. A nil is a question: an unreadable
-- enchant state is applied once, never confirmed, and never repeated.
--
-- LIVE (owed): the craft call; item-targeting state after UseItemByName
-- (SpellIsTargeting) and PickupInventoryItem under Unlock; the replace popup
-- name; whether a cooking fire is found by Exploration.PickFire; skill line
-- ids other than First Aid 129 / Cooking 185 (the rest are classic GUESSES).
local Host, AA = ...

local GuideCraft = { name = "GuideCraft" }

local LOG = "GuideCraft"

local METHODS = { "cast", "tradeskill" }
local TRIES = 3             -- issues with nothing to show before dropping a method
local ISSUE_GAP = 1.5       -- s between two issues
local CAST_GRACE = 1.0      -- s after a cast was last seen before issuing again
local DEADLINE_BASE = 30    -- s for an episode ...
local DEADLINE_EACH = 8     -- ... plus this per item
local DEADLINE_MAX = 240
local GRAY_AFTER = 4        -- crafts in a row with no skill gain
local SKILLUP_CRAFTS = 80   -- crafts in one skill-up episode
local NEAR = 25             -- learnedAt this far under the skill still counts as near
local READ_TICKS = 6        -- unreadable ticks before giving up
local FIRE_LIGHTS = 2       -- campfires lit per episode
local FIRE_WAIT = 20        -- s a lit fire is given to appear
local APPLY_TRIES = 3       -- weapon applications per slot
local TARGET_WAIT = 3       -- s for item-targeting to start after the use
local APPLY_WAIT = 5        -- s for the enchant to read after the pick

local SLUGS = { "first_aid", "cooking", "blacksmithing", "leatherworking",
                "tailoring", "engineering", "alchemy", "enchanting" }
-- RXP's skill word -> pack slug and skill line. 129 / 185 are measured
-- ([CBAPI-31.1]); the rest are the classic line ids and a GUESS.
local SKILLS = {
    firstaid       = { slug = "first_aid",      line = 129 },
    cooking        = { slug = "cooking",        line = 185 },
    blacksmithing  = { slug = "blacksmithing",  line = 164 },
    leatherworking = { slug = "leatherworking", line = 165 },
    alchemy        = { slug = "alchemy",        line = 171 },
    tailoring      = { slug = "tailoring",      line = 197 },
    engineering    = { slug = "engineering",    line = 202 },
    enchanting     = { slug = "enchanting",     line = 333 },
}
local LINE_OF = { first_aid = 129, cooking = 185, blacksmithing = 164, leatherworking = 165,
                  alchemy = 171, tailoring = 197, engineering = 202, enchanting = 333 }
local GATHERED = { herbalism = true, mining = true, skinning = true, fishing = true }
local CAMPFIRE, CAMPFIRE_WOOD = 818, 4470

-- === THE CLIENT, BEHIND SEAMS (tools/test_guide_craft.lua replaces them) =====

local function unwrap(v) return AA and AA.Unwrap and AA.Unwrap(v) or v end
local function unwrapNum(v)
    local x = AA and AA.UnwrapNum and AA.UnwrapNum(v) or v
    if type(x) == "number" then return x end
    return nil
end

local function protected(name)
    local prot = AA and AA.Engine and AA.Engine.protected
    local fn = prot and prot[name]
    if type(fn) == "function" then return fn end
    return nil
end

-- Unlock(fn, ...) through the host proxy; refuses when the unlocker is absent.
local function unlocked(fn, ...)
    local H = AA and AA.Host
    if not (H and type(H.Unlock) == "function") then
        if AA and AA.Log then AA.Log:Debug("GuideCraft", "Unlock is unavailable; refusing a protected call.") end
        return false
    end
    return pcall(H.Unlock, fn, ...)
end

local io = {}
GuideCraft.io = io

function io.now() return (type(GetTime) == "function" and GetTime()) or 0 end

-- true / false; nil = cannot tell.
function io.combat()
    local fn = UnitAffectingCombat
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, "player")
    if not ok or type(v) ~= "boolean" then return nil end
    return v
end

function io.casting()
    local fn = UnitCastingInfo
    local ch = UnitChannelInfo
    local busy = false
    if type(fn) == "function" then
        local ok, name = pcall(fn, "player")
        if ok and name then busy = true end
    end
    if not busy and type(ch) == "function" then
        local ok, name = pcall(ch, "player")
        if ok and name then busy = true end
    end
    return busy
end

function io.moving()
    local fn = GetUnitSpeed
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, "player")
    if not ok then return nil end
    v = unwrapNum(v)
    if type(v) ~= "number" then return nil end
    return v > 0
end

-- item id -> count, nil when the bags cannot be read.
function io.counts()
    local C = C_Container
    if type(C) ~= "table" or not C.GetContainerNumSlots or not C.GetContainerItemInfo then return nil end
    local out, slots = {}, 0
    local ok = pcall(function()
        for bag = 0, 4 do
            local n = unwrapNum(C.GetContainerNumSlots(bag)) or 0
            slots = slots + n
            for slot = 1, n do
                local info = C.GetContainerItemInfo(bag, slot)
                if type(info) == "table" then
                    local id = unwrapNum(info.itemID)
                    if type(id) == "number" then
                        out[id] = (out[id] or 0) + (unwrapNum(info.stackCount) or 1)
                    end
                end
            end
        end
    end)
    if not ok or slots == 0 then return nil end
    return out
end

-- item name -> id from the bags (the guide's id can be stale), or nil.
function io.idByName(name)
    local fn = C_Item and C_Item.GetItemInfoInstant
    if type(name) ~= "string" or type(fn) ~= "function" then return nil end
    local ok, id = pcall(fn, name)
    id = ok and unwrapNum(id) or nil
    return id
end

-- true / false; nil = unreadable. Recipes are known by IsPlayerSpell only.
function io.known(spellId)
    local fn = IsPlayerSpell
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, spellId)
    if not ok or v == nil then return nil end
    local okB, b = pcall(function() return v and true or false end)
    if not okB then return nil end
    return b
end

-- rank, max | false (the character has not got it) | nil (cannot tell).
function io.skill(lineId)
    local C = C_SkillInfo
    if type(C) ~= "table" or type(C.GetSkillLineInfoByID) ~= "function" then return nil end
    local ok, info = pcall(C.GetSkillLineInfoByID, lineId)
    if not ok then return nil end
    if info == nil then
        local n
        pcall(function() n = unwrapNum(C.GetNumSkillLines()) end)
        if type(n) == "number" and n > 0 then return false end
        return nil
    end
    if type(info) ~= "table" then return nil end
    local rank, max
    pcall(function() rank = unwrapNum(info.rank); max = unwrapNum(info.maxRank or info.max) end)
    if type(rank) ~= "number" then return nil end
    return rank, max
end

-- slug -> { recipes = {...}, itemName = {...} } from the game-file packs.
function io.pack(slug)
    local P = AA and AA.ProfessionPack
    if not (P and P.Load) then return nil end
    local ok, data = pcall(P.Load, P, slug)
    if not ok or type(data) ~= "table" or type(data.recipes) ~= "table" then return nil end
    return data
end

-- Quest objective words the bot must not cook / cut up; nil = cannot be asked.
function io.questWants()
    local E = AA and AA.Exploration
    if E and type(E._questWants) == "function" then
        local ok, v = pcall(E._questWants)
        if ok and type(v) == "table" then return v end
    end
    return nil
end

-- Is a cooking fire in range? true / false; nil = cannot tell.
function io.fireNear()
    local E = AA and AA.Exploration
    if not (E and E._objects and E._playerPos and E.PickFire) then return nil end
    local okp, px, py = pcall(E._playerPos)
    if not okp or type(px) ~= "number" then return nil end
    local oko, objects = pcall(E._objects)
    if not oko or type(objects) ~= "table" then return nil end
    local okf, fire = pcall(E.PickFire, objects, px, py)
    if not okf then return nil end
    return fire ~= nil
end

function io.cast(spellId)
    local fn = protected("CastSpellByID")
    if fn then return (pcall(fn, spellId)) end
    local H = AA and AA.Host
    if H and type(H.CastSpellByID) == "function" then return (unlocked(H.CastSpellByID, spellId)) end
    return false
end

function io.tradeReady()
    local C = C_TradeSkillUI
    if type(C) ~= "table" or type(C.IsTradeSkillReady) ~= "function" then return nil end
    local ok, v = pcall(C.IsTradeSkillReady)
    if not ok then return nil end
    return v and true or false
end

function io.openTrade(line)
    local C = C_TradeSkillUI
    if type(C) ~= "table" or type(C.OpenTradeSkill) ~= "function" then return false end
    return (unlocked(C.OpenTradeSkill, line))
end

function io.craftRecipe(spellId, n)
    local C = C_TradeSkillUI
    if type(C) ~= "table" or type(C.CraftRecipe) ~= "function" then return false end
    return (unlocked(C.CraftRecipe, spellId, n))
end

function io.closeTrade()
    local C = C_TradeSkillUI
    if type(C) ~= "table" or type(C.CloseTradeSkill) ~= "function" then return end
    unlocked(C.CloseTradeSkill)
end

function io.useItem(idOrName)
    local fn = protected("UseItemByName")
    if fn then return (pcall(fn, idOrName, "")) end
    local C = C_Item
    if type(C) == "table" and type(C.UseItemByName) == "function" then
        return (unlocked(C.UseItemByName, idOrName, ""))
    end
    return false
end

-- Is the cursor waiting for an item to be picked (item-targeting)?
function io.targeting()
    local fn = SpellIsTargeting
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn)
    if not ok then return nil end
    return v and true or false
end

function io.stopTargeting()
    local H = AA and AA.Host
    if H and type(H.SpellStopTargeting) == "function" then unlocked(H.SpellStopTargeting) end
end

function io.pickupSlot(slot)
    local fn = protected("PickupInventoryItem") or (AA and AA.Host and AA.Host.PickupInventoryItem)
    if type(fn) ~= "function" then return false end
    return (unlocked(fn, slot))
end

-- The replace-enchant popup is NEVER accepted: the arm only applies to a
-- weapon whose enchant read definitely ABSENT, so the popup means that read
-- was wrong and a better enchant may be on it -- which enchant an item gives
-- cannot be read to compare. When it shows it is cancelled; true then.
function io.refuseReplace()
    local shown = false
    if type(StaticPopup_Visible) == "function" then
        for _, which in ipairs({ "REPLACE_ENCHANT", "TRADE_REPLACE_ENCHANT" }) do
            local ok, v = pcall(StaticPopup_Visible, which)
            if ok and v then shown = true end
        end
    end
    if not shown then return false end
    -- Through Unlock with the raw function, refused when Unlock is absent: a
    -- bare StaticPopup_Hide from our tainted code runs the popup's OnCancel /
    -- OnHide chain tainted (taint audit 2026-11-30).
    local H = AA and AA.Host
    local hide = H and H.StaticPopup_Hide
    if type(hide) == "function" then
        unlocked(hide, "REPLACE_ENCHANT")
        unlocked(hide, "TRADE_REPLACE_ENCHANT")
    end
    return true
end

-- Does the cursor hold an item? true / false; nil = cannot tell.
function io.cursorItem()
    local fn = GetCursorInfo
    if type(fn) ~= "function" then return nil end
    local ok, kind = pcall(fn)
    if not ok then return nil end
    if AA and AA.Unwrap then kind = AA.Unwrap(kind) end
    return kind == "item"
end

-- Put whatever the cursor holds back where it came from.
function io.clearCursor()
    if type(ClearCursor) == "function" then pcall(ClearCursor) end
end

-- { [16] = bool|nil, [17] = bool|nil } from GetWeaponEnchantInfo (main hand is
-- the 1st return, off hand the 5th -- measured as `false, nil, nil, nil, false`).
function io.enchant()
    local fn = GetWeaponEnchantInfo
    if type(fn) ~= "function" then return { [16] = nil, [17] = nil } end
    local ok, a, _, _, _, e = pcall(fn)
    if not ok then return { [16] = nil, [17] = nil } end
    local main, off
    if type(a) == "boolean" then main = a end
    if type(e) == "boolean" then off = e end
    return { [16] = main, [17] = off }
end

-- Is anything equipped in the slot? true / false; nil = cannot tell.
function io.equipped(slot)
    local fn = GetInventoryItemID
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, "player", slot)
    if not ok then return nil end
    return v ~= nil
end

local function note(fmt, ...)
    local L = AA and AA.Log
    if L and L.Info then pcall(L.Info, L, LOG, fmt, ...) end
end

-- === RECIPES =================================================================

local function normSkill(s)
    if type(s) ~= "string" then return nil end
    return (s:lower():gsub("[%s_%-]", ""))
end

local function craftable(entry, counts)
    local rs = entry.reagents
    if type(rs) ~= "table" or #rs == 0 then return 0 end
    local n
    for i = 1, #rs do
        local item, need = rs[i][1], tonumber(rs[i][2]) or 1
        local k = math.floor((counts[item] or 0) / math.max(need, 1))
        if n == nil or k < n then n = k end
    end
    return n or 0
end

local function missingText(entry, counts, names)
    local out = {}
    for i = 1, #(entry.reagents or {}) do
        local item, need = entry.reagents[i][1], tonumber(entry.reagents[i][2]) or 1
        local have = counts[item] or 0
        if have < need then
            out[#out + 1] = ("%d/%d %s"):format(have, need, (names and names[item]) or ("item " .. tostring(item)))
        end
    end
    return table.concat(out, ", ")
end

local function reagentUnits(entry)
    local n = 0
    for i = 1, #(entry.reagents or {}) do n = n + (tonumber(entry.reagents[i][2]) or 1) end
    return n
end

-- A recipe a quest is collecting the reagent of is not ours to use.
local function reserved(entry, names, wants)
    if type(wants) ~= "table" or #wants == 0 then return false end
    for i = 1, #(entry.reagents or {}) do
        local nm = names and names[entry.reagents[i][1]]
        if type(nm) ~= "string" or nm == "" then return true end
        local lower = nm:lower()
        for k = 1, #wants do
            if type(wants[k]) == "string" and wants[k]:lower():find(lower, 1, true) then return true end
        end
    end
    return false
end

-- Public for AA.ConsumableUpkeep (stone crafting, final review 2026-12-01 M4):
-- true when a quest is collecting one of the recipe's reagents.
GuideCraft.Reserved = reserved

-- Which KNOWN recipe makes `itemId`? Returns spell, entry, slug, names | nil, why.
local function recipeFor(itemId, hint)
    local sawAny, unreadable = false, false
    local best
    for _, slug in ipairs(SLUGS) do
        local data = io.pack(slug)
        if data then
            for spell, r in pairs(data.recipes) do
                if type(r) == "table" and type(r.creates) == "table" and r.creates[1] == itemId
                    and type(r.reagents) == "table" and #r.reagents > 0 then
                    sawAny = true
                    local k = io.known(spell)
                    if k == nil then unreadable = true end
                    if k == true then
                        local better = (not best) or (spell == hint)
                            or (best.spell ~= hint and spell < best.spell)
                        if better then
                            best = { spell = spell, entry = r, slug = slug, names = data.itemName }
                        end
                    end
                end
            end
        end
    end
    if best then return best.spell, best.entry, best.slug, best.names end
    if unreadable then return nil, "the recipe book could not be read" end
    if sawAny then return nil, "the recipe is not known yet" end
    return nil, "no recipe in the game-file data makes this item"
end

-- === ISSUING A CRAFT ========================================================

local function resetIssue(memo)
    memo.tries, memo.nextIssue, memo.opens = 0, 0, 0
end

-- One craft call, bounded. Returns "issued" | "wait" | "fail", why.
local function issue(memo, t, spell, slug, n)
    if io.casting() then memo.castSeen = t; return "wait" end
    if memo.castSeen and t - memo.castSeen < CAST_GRACE then return "wait" end
    if t < (memo.nextIssue or 0) then return "wait" end
    if not memo.m then
        memo.m = 1
        for i, name in ipairs(METHODS) do
            if name == GuideCraft.method then memo.m = i end
        end
    end
    if (memo.tries or 0) >= TRIES then
        memo.m, memo.tries = memo.m + 1, 0
        io.closeTrade()
    end
    local method = METHODS[memo.m]
    if not method then return "fail", "neither the spell cast nor the profession window produced anything" end
    if method == "cast" then
        io.cast(spell)
    else
        local ready = io.tradeReady()
        if not ready then
            memo.opens = (memo.opens or 0) + 1
            if memo.opens > 6 then return "fail", "the profession window would not open" end
            io.openTrade(LINE_OF[slug])
            memo.nextIssue = t + 1.0
            return "wait"
        end
        io.craftRecipe(spell, n)
    end
    memo.tries = (memo.tries or 0) + 1
    memo.nextIssue = t + ISSUE_GAP
    memo.method = method
    return "issued"
end

-- The cooking fire: true = ok to cook; "running" while one is lit; nil, why.
local function fire(memo, t, counts)
    local near = io.fireNear()
    if near ~= false then return true end          -- there, or a question: let the client refuse
    if memo.fireAt and t - memo.fireAt < FIRE_WAIT then return "running", "waiting for the campfire to appear" end
    if (memo.lights or 0) >= FIRE_LIGHTS then return nil, "no cooking fire appeared" end
    if io.known(CAMPFIRE) == true and (counts[CAMPFIRE_WOOD] or 0) >= 1 then
        if io.casting() then return "running", "lighting a campfire" end
        memo.lights = (memo.lights or 0) + 1
        memo.fireAt = t
        io.cast(CAMPFIRE)
        note("lighting a Basic Campfire to cook")
        return "running", "lighting a campfire"
    end
    return nil, "no cooking fire in range and no Basic Campfire / Simple Wood to make one"
end

local function needsFire(slug, entry)
    return slug == "cooking" and entry.category ~= "Camping"
end

-- === CRAFT ==================================================================

local function craftTick(act, ctx)
    local memo, t = ctx.memo, io.now()
    if not memo.init then
        memo.init = true
        memo.t0 = t
        local qty = tonumber(act.qty) or 1
        if qty < 1 then qty = 1 end
        memo.qty = qty
        memo.deadline = t + math.min(DEADLINE_MAX, DEADLINE_BASE + DEADLINE_EACH * qty)
        resetIssue(memo)
    end
    if type(act.itemId) ~= "number" then return "pass", "the guide names no item to craft" end

    if not memo.spell then
        local spell, entry, slug, names = recipeFor(act.itemId, act.recipeSpellId)
        if not spell then
            return "pass", ("cannot craft %s: %s"):format(tostring(act.itemName or act.itemId), tostring(entry))
        end
        memo.spell, memo.entry, memo.slug, memo.names = spell, entry, slug, names
    end

    local counts = io.counts()
    if not counts then
        memo.unread = (memo.unread or 0) + 1
        if memo.unread > READ_TICKS then return "pass", "the bags could not be read" end
        return "running", "reading the bags"
    end
    memo.unread = 0
    local have = counts[act.itemId] or 0
    if not memo.target then memo.target, memo.last = have + memo.qty, have end
    if have > memo.last then memo.last = have; memo.tries = 0; GuideCraft.method = memo.method end
    if have >= memo.target then
        if memo.method == "tradeskill" then io.closeTrade() end
        return "done", ("crafted %s (%d in the bags)"):format(tostring(act.itemName or act.itemId), have)
    end

    if t > memo.deadline then
        if memo.method == "tradeskill" then io.closeTrade() end
        return "pass", ("crafting %s ran out of time at %d of %d"):format(
            tostring(act.itemName or act.itemId), have, memo.target)
    end
    if io.combat() == true then return "running", "waiting for combat to end" end
    if io.moving() == true then return "running", "standing still to craft" end

    local n = craftable(memo.entry, counts)
    if n < 1 then
        if memo.method == "tradeskill" then io.closeTrade() end
        return "pass", ("out of reagents for %s (%s) -- buying is the guide's vendor step"):format(
            tostring(act.itemName or act.itemId), missingText(memo.entry, counts, memo.names))
    end

    if needsFire(memo.slug, memo.entry) then
        local ok, why = fire(memo, t, counts)
        if ok == "running" then return "running", why end
        if not ok then return "pass", why end
    end

    local want = math.min(n, memo.target - have)
    local verdict, why = issue(memo, t, memo.spell, memo.slug, want)
    if verdict == "fail" then return "pass", why end
    return "running", ("crafting %s (%d of %d)"):format(tostring(act.itemName or act.itemId), have, memo.target)
end

-- === SKILL-UP ===============================================================

local function pickRecipe(memo, counts, rank)
    local data = memo.data
    local names = data.itemName
    local wants = io.questWants()
    -- A nil is a question: cooking with the quest log unreadable might eat a
    -- quest's own reagents, so it waits for an answer (and the caller passes).
    if wants == nil and memo.slug == "cooking" then return nil, "the quest log could not be read" end
    local cands = {}
    for spell, r in pairs(data.recipes) do
        if type(r) == "table" and type(r.creates) == "table" and type(r.reagents) == "table"
            and #r.reagents > 0 and r.category ~= "Camping" and not memo.gray[spell]
            and (tonumber(r.learnedAt) or 1) <= rank and craftable(r, counts) >= 1
            and io.known(spell) == true and reserved(r, names, wants) == false then
            cands[#cands + 1] = { spell = spell, entry = r,
                                  near = (tonumber(r.learnedAt) or 1) >= rank - NEAR,
                                  cost = reagentUnits(r), at = tonumber(r.learnedAt) or 1 }
        end
    end
    table.sort(cands, function(a, b)
        if a.near ~= b.near then return a.near end
        if a.cost ~= b.cost then return a.cost < b.cost end
        if a.at ~= b.at then return a.at > b.at end
        return a.spell < b.spell
    end)
    return cands[1]
end

local function skillTick(act, ctx)
    local memo, t = ctx.memo, io.now()
    local word = normSkill(act.skill)
    if not memo.init then
        memo.init = true
        memo.t0 = t
        memo.deadline = t + DEADLINE_MAX
        memo.gray, memo.crafts, memo.noGain, memo.slug = {}, 0, 0, SKILLS[word] and SKILLS[word].slug
        resetIssue(memo)
    end
    if not word then return "pass", "the guide names no skill" end
    if GATHERED[word] then
        return "pass", ("%s is raised by gathering, not crafting -- left to the gatherer"):format(word)
    end
    local info = SKILLS[word]
    if not info then return "pass", ("no recipe data for the skill '%s'"):format(word) end
    local target = tonumber(act.target)
    if not target then return "pass", "the guide gives no skill target" end

    if not memo.data then
        memo.data = io.pack(info.slug)
        if not memo.data then return "pass", ("no %s recipe data for this flavour"):format(info.slug) end
    end

    local rank, max = io.skill(info.line)
    if rank == false then return "pass", ("the character has no %s skill"):format(word) end
    if rank == nil then
        memo.unread = (memo.unread or 0) + 1
        if memo.unread > READ_TICKS then return "pass", ("the %s skill could not be read"):format(word) end
        return "running", "reading the skill"
    end
    memo.unread = 0
    if rank >= target then
        if memo.method == "tradeskill" then io.closeTrade() end
        return "done", ("%s is %d (target %d)"):format(word, rank, target)
    end
    if type(max) == "number" and rank >= max then
        return "pass", ("%s is at its cap %d -- the trainer must raise it before %d"):format(word, max, target)
    end
    if t > memo.deadline or memo.crafts >= SKILLUP_CRAFTS then
        if memo.method == "tradeskill" then io.closeTrade() end
        return "pass", ("raising %s stopped at %d of %d after %d crafts"):format(word, rank, target, memo.crafts)
    end

    local counts = io.counts()
    if not counts then
        memo.unread = (memo.unread or 0) + 1
        if memo.unread > READ_TICKS then return "pass", "the bags could not be read" end
        return "running", "reading the bags"
    end

    -- The craft in hand finished? Judge it by the skill, then choose again.
    local job = memo.job
    if job then
        local made = counts[job.item] or 0
        if made > job.base then
            memo.crafts = memo.crafts + 1
            memo.tries = 0
            GuideCraft.method = memo.method
            if rank > job.rank then
                memo.noGain = 0
            else
                memo.noGain = memo.noGain + 1
                if memo.noGain >= GRAY_AFTER then
                    memo.gray[job.spell] = true
                    note("%s no longer raises %s -- trying the next recipe", tostring(job.entry.name), word)
                    memo.noGain = 0
                end
            end
            memo.job = nil
            job = nil
        elseif craftable(job.entry, counts) < 1 then
            memo.job = nil
            job = nil
        end
    end
    if not job then
        local pick = pickRecipe(memo, counts, rank)
        if not pick then
            if memo.method == "tradeskill" then io.closeTrade() end
            return "pass", ("raising %s: no known recipe the bags can make that still raises it (not buying)"):format(word)
        end
        job = { spell = pick.spell, entry = pick.entry, item = pick.entry.creates[1],
                base = counts[pick.entry.creates[1]] or 0, rank = rank }
        memo.job = job
    end

    if io.combat() == true then return "running", "waiting for combat to end" end
    if io.moving() == true then return "running", "standing still to craft" end

    if needsFire(info.slug, job.entry) then
        local ok, why = fire(memo, t, counts)
        if ok == "running" then return "running", why end
        if not ok then return "pass", why end
    end
    local verdict, why = issue(memo, t, job.spell, info.slug, 1)
    if verdict == "fail" then return "pass", why end
    return "running", ("raising %s: %d of %d (%s)"):format(word, rank, target, tostring(job.entry.name))
end

-- === WEAPON SLOT ============================================================

local function itemInBags(act, counts)
    local ids = {}
    if type(act.itemIds) == "table" then for _, id in ipairs(act.itemIds) do ids[#ids + 1] = id end end
    if type(act.itemId) == "number" then ids[#ids + 1] = act.itemId end
    for _, id in ipairs(ids) do
        if (counts[id] or 0) > 0 then return id end
    end
    if type(act.itemName) == "string" then
        local id = io.idByName(act.itemName)
        if type(id) == "number" and (counts[id] or 0) > 0 then return id end
    end
    return nil
end

local function useSlotTick(act, ctx)
    local memo, t = ctx.memo, io.now()
    if memo.finished then return "done", memo.finished end
    if not memo.us then
        memo.us = { slots = {}, ok = {}, phase = "start", attempts = 0 }
        local list = act.useOnSlots
        if type(list) ~= "table" then list = { act.useOnSlot } end
        for _, s in ipairs(list) do
            if s == 16 or s == 17 then memo.us.slots[#memo.us.slots + 1] = s end
        end
        memo.us.i = 1
        memo.deadline = t + 90
    end
    local us = memo.us
    if #us.slots == 0 then return "pass", "no weapon slot named" end
    if t > memo.deadline then
        io.stopTargeting()
        if io.cursorItem() ~= false then io.clearCursor() end
        return "pass", "putting the item on the weapon ran out of time"
    end
    if io.combat() == true then return "running", "waiting for combat to end" end

    local function leave(verdict, why)
        if io.targeting() == true then io.stopTargeting() end
        if io.cursorItem() ~= false then io.clearCursor() end
        if verdict == "done" then memo.finished = why end
        return verdict, why
    end

    while us.i <= #us.slots do
        local slot = us.slots[us.i]
        local state = io.enchant()
        local eq = io.equipped(slot)
        if eq == false then
            -- Nothing wielded there (an empty off hand): skipped, not failed.
            us.i, us.phase, us.attempts = us.i + 1, "start", 0
        elseif state[slot] == true and us.phase ~= "applying" then
            us.ok[slot] = true
            us.i, us.phase, us.attempts = us.i + 1, "start", 0
        elseif state[slot] == nil and us.phase ~= "applying" then
            -- A nil is a question: an enchant that cannot be read may be a
            -- better one. Nothing is applied over it (a use already pressed
            -- is withdrawn).
            if io.targeting() == true then io.stopTargeting() end
            us.unread = true
            us.i, us.phase, us.attempts = us.i + 1, "start", 0
        elseif io.refuseReplace() then
            -- The client asks to REPLACE an enchant: the "absent" read was
            -- wrong. Cancelled, the cursor emptied, the slot left alone.
            io.stopTargeting()
            if io.cursorItem() ~= false then io.clearCursor() end
            us.refused = true
            us.i, us.phase, us.attempts = us.i + 1, "start", 0
        else
            local counts = io.counts()
            if us.phase == "start" then
                if not counts then return "running", "reading the bags" end
                local id = itemInBags(act, counts)
                if not id then
                    if next(us.ok) then us.i = us.i + 1; us.phase, us.attempts = "start", 0
                    else return leave("pass", ("no %s in the bags to put on the weapon"):format(
                        tostring(act.itemName or act.itemId))) end
                else
                    if io.targeting() ~= true then io.useItem(id) end
                    us.phase, us.until_ = "target", t + TARGET_WAIT
                    return "running", "using the item"
                end
            elseif us.phase == "target" then
                if io.targeting() == true then
                    io.pickupSlot(slot)
                    -- Targeting may have ended a moment before: then the
                    -- pickup lifted the WEAPON. Never left on the cursor.
                    if io.cursorItem() == true then io.clearCursor() end
                    us.phase, us.at = "applying", t
                    return "running", ("applying to slot %d"):format(slot)
                end
                if state[slot] == true then
                    -- Applied without a targeting step (the use itself did it).
                    us.ok[slot] = true
                    us.i, us.phase, us.attempts = us.i + 1, "start", 0
                elseif t > us.until_ then
                    us.attempts = us.attempts + 1
                    us.phase = "start"
                    if us.attempts >= APPLY_TRIES then
                        us.i, us.attempts = us.i + 1, 0
                    end
                    return "running", "the item did not ask for a weapon -- retrying"
                else
                    return "running", "waiting for the weapon pick"
                end
            else -- applying
                if io.casting() then return "running", "applying" end
                if state[slot] == true then
                    us.ok[slot] = true
                    us.i, us.phase, us.attempts = us.i + 1, "start", 0
                elseif state[slot] == nil then
                    -- Unreadable: applied once, never confirmed, never repeated.
                    if t - us.at < 1.5 then return "running", "applying" end
                    us.i, us.phase, us.attempts = us.i + 1, "start", 0
                    us.unconfirmed = true
                elseif t - us.at < 0.8 then
                    return "running", "waiting for the enchant to show"
                elseif t - us.at > APPLY_WAIT then
                    io.stopTargeting()
                    us.attempts = us.attempts + 1
                    us.phase = "start"
                    if us.attempts >= APPLY_TRIES then
                        us.i, us.attempts = us.i + 1, 0
                    end
                    return "running", "the enchant did not show -- retrying"
                else
                    return "running", "waiting for the enchant to show"
                end
            end
        end
    end

    local any = next(us.ok) ~= nil
    if any then return leave("done", "the weapon is enchanted") end
    if us.unconfirmed then return leave("done", "applied; the enchant state is not readable so it is not confirmed") end
    if us.refused then
        return leave("pass", "the weapon already carries an enchant -- it is not replaced")
    end
    if us.unread then
        return leave("pass", "the weapon's enchant could not be read -- nothing applied over it")
    end
    return leave("pass", "the item could not be put on the weapon")
end

-- === ENTRY ==================================================================

function GuideCraft:Handle(act, ctx)
    if type(act) ~= "table" or type(ctx) ~= "table" then return "pass", "no action" end
    ctx.memo = ctx.memo or {}
    local key = ctx.key
    local ok, verdict, why
    if key == "useslot" then
        ok, verdict, why = pcall(useSlotTick, act, ctx)
    elseif key == "skillup" then
        ok, verdict, why = pcall(skillTick, act, ctx)
    elseif key == "craft" then
        ok, verdict, why = pcall(craftTick, act, ctx)
    else
        return "pass", ("GuideCraft has no arm for '%s'"):format(tostring(key))
    end
    if not ok then
        pcall(io.stopTargeting)
        pcall(function() if io.cursorItem() ~= false then io.clearCursor() end end)
        return "pass", "GuideCraft error: " .. tostring(verdict)
    end
    if verdict ~= "running" and verdict ~= "done" then verdict = "pass" end
    return verdict, why
end

AA.GuideCraft = GuideCraft
return GuideCraft
