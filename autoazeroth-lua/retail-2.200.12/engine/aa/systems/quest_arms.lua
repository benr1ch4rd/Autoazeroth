-- aa/systems/quest_arms.lua
-- AA.QuestArms: the registry behind QuestEngine:_routeArm -- which module carries
-- out each RestedXP guide action the quest engine has no arm of its own for,
-- the owner switches in front of them, and the four arms that need no class
-- mechanic (abandon, destroy, farm, manual). RXP fix backlog Wave 3, RXP-23 /
-- RXP-26 / RXP-28 (2026-10-22).
--
-- === WHY A SEPARATE FILE =================================================
--
-- aa/systems/quest_engine.lua sits at PUC-Lua 5.1's 200-local cap (197 main-
-- chunk locals), and Wave 2 made the adapter name ten new actions. Every one
-- of them, with no arm, answered false; the false clock passed it after 30 s
-- and three in a row handed the route back (backlog fact 4). The engine now
-- has ONE door (_routeArm) that asks this file, and this file asks the module.
-- Wave 4 packages fill their own module in parallel and never touch the
-- engine.
--
-- === THE CONTRACT EVERY ARM MODULE IMPLEMENTS ===========================
--
--   AA.<Module>:Handle(act, ctx) -> verdict, why
--
--   act     the adapter's action table (RXP.StepAction), read-only by
--           convention. act.action is the action name.
--   ctx     { idx = route step, key = arm key (below), engine = the
--             QuestEngine, memo = a table kept for this (step, key) episode
--             and dropped when it ends, first = true on the episode's first
--             tick, since = when the episode began (GetTime), now = GetTime() }
--   verdict "running"  the module owns this tick; the step stays.
--           "done"     the directive is carried out. For an ACTION key the
--                      step is finished like a service errand; for a FIELD key
--                      (castOn, pickpocket, useslot, event) it means "this
--                      tick's work is done" -- the adapter says what is left.
--           "pass"     declined (cannot, should not, not built). For an ACTION
--                      key the step is PASSED with `why` in the log and on the
--                      panel; for a FIELD key the fallback below applies.
--           anything else, or a throw: treated as "pass".
--   why     one sentence, for the log / panel / Status().reason.
--
-- The engine bounds every episode: "running" for longer than
-- QuestEngine.ARM_MAX_SECS (fight time not counted) is passed (or falls back).
--
-- === THE ARM KEYS =========================================================
--
--   ACTION keys (act.action is the key)       module          off-switch
--     cast       {spellId, spellIds, unit,    QuestCast       none (always on)
--                 purpose, reagent}
--     stable     {names, npcId, withdraw,     HunterPet       none (always on)
--                 wx, wy}
--     petlearn   {spellId, beast, beasts}     HunterPet       none (always on)
--     skillup    {skill, target, have,        RogueQuest (lockpicking),
--                 objects}                    GuideCraft (every other skill)
--     craft      {recipeSpellId, itemId,      GuideCraft
--                 itemName, qty}
--     abandon    {questIds, title}            built in        quest.guide_abandon (ON)
--     destroy    {itemId, itemName, count}    built in        quest.guide_destroy (ON)
--     farm       {itemId, itemName, qty,      built in (pass)
--                 have, names, objects, human}
--     manual     {texts}                      built in (pass, never ticks RXP)
--     zonewalk   {toMap, wx, wy, zone}        the engine itself (_routeZoneWalk)
--   FIELD keys (an old action carrying a new field)            fallback
--     useslot    useitem + useOnSlot / useOnSlots   GuideCraft  PASS (the old useitem arm
--                                                               would press the stone or
--                                                               poison with no weapon and
--                                                               leave the cursor hanging);
--                                                               its "done" ENDS the step
--     castOn     work + castOn {spells, units}      QuestCast   the old work arm
--     pickpocket work/kill + pickpocket             RogueQuest  PASS (killing never
--                                                               drops the item, O-9)
--     event      work/kill that EventQuest:Wants    EventQuest  the old work arm
--
-- Observers (never own a tick): AA.WarlockQuest:Observe(act, idx, ctx), called
-- on every route action before the door (Wave 4 P4-F).
--
-- OWNER RULES BUILT IN HERE (backlog section 5, revised by the owner
-- 2026-10-22): O-1 abandon ON by default (off only for a literal false);
-- O-2 destroy ON by default (off only for a literal false), the Hearthstone
-- (6948) never, and only an item whose class reads definitely Quest; O-3 pet
-- learning always on (no switch); O-7 travel casts and stable steps always on
-- (no switch); O-10 nothing is ever written to RestedXP -- a `+text` box is
-- passed with a panel line, never ticked.
local Host, AA = ...

local QA = { name = "QuestArms" }

-- === THE OWNER SWITCHES (Settings > Combat, aa/ui/panels/settings.lua) ===
-- default = the shipped value. A default-OFF switch is ON only for a literal
-- true; a default-ON switch is OFF only for a literal false; an unreadable
-- config answers the default. Owner decision 2026-10-22: both remaining
-- switches default ON. quest.cast_travel, quest.hunter_stable,
-- quest.hunter_pet_learning and quest.buy_mount are no longer switches --
-- travel casts, stable steps, pet-ability learning and mount buying always
-- run (each still behind its own safety gates), and no code reads those keys.
QA.SWITCHES = {
    abandon    = { key = "quest.guide_abandon",       default = true },
    destroy    = { key = "quest.guide_destroy",       default = true },
}

function QA.Setting(name)
    local sw = QA.SWITCHES[name]
    if not sw then return false end
    local v
    local ok = pcall(function() v = AA.Config:Get(sw.key, sw.default) end)
    if not ok then return sw.default end
    if sw.default then return v ~= false end
    return v == true
end

-- Never destroyed for a guide, whatever the switch (owner O-2).
QA.DESTROY_DENY = { [6948] = true }   -- Hearthstone

local function lockpicking(act)
    local s = type(act) == "table" and act.skill
    if type(s) == "string" and s:lower():find("lockpick", 1, true) then return "RogueQuest" end
    return "GuideCraft"
end

QA.ARMS = {
    cast       = { module = "QuestCast", fallback = "pass" },
    stable     = { module = "HunterPet", fallback = "pass" },
    petlearn   = { module = "HunterPet", fallback = "pass" },
    skillup    = { module = lockpicking, fallback = "pass" },
    craft      = { module = "GuideCraft", fallback = "pass" },
    abandon    = { builtin = "_abandon", fallback = "pass", switch = "abandon" },
    destroy    = { builtin = "_destroy", fallback = "pass", switch = "destroy" },
    farm       = { builtin = "_farm", fallback = "pass" },
    manual     = { builtin = "_manual", fallback = "pass" },
    -- FIELD keys.
    useslot    = { module = "GuideCraft", fallback = "pass", field = true, doneEnds = true },
    castOn     = { module = "QuestCast", fallback = "existing", field = true },
    pickpocket = { module = "RogueQuest", fallback = "pass", field = true },
    event      = { module = "EventQuest", fallback = "existing", field = true },
    -- QuestingV2 layer 2 (2026-11-12): the hand-guide objective types, each an
    -- ACTION key carried by AA.QuestObjectives (see its header for the act
    -- shapes). `quest` = uncapped when the act carries a questId.
    talk       = { module = "QuestObjectives", fallback = "pass", quest = true },
    emote      = { module = "QuestObjectives", fallback = "pass", quest = true },
    escort     = { module = "QuestObjectives", fallback = "pass", quest = true },
    duel       = { module = "QuestObjectives", fallback = "pass", quest = true },
    follow     = { module = "QuestObjectives", fallback = "pass", quest = true },
    wait       = { module = "QuestObjectives", fallback = "pass", quest = true },
    usespell   = { module = "QuestObjectives", fallback = "pass", quest = true },
    fly        = { module = "QuestObjectives", fallback = "pass", quest = true },
}

-- The engine decides ACTION vs FIELD by QuestEngine.ROUTE_ARM_PASS, a table
-- on the engine (quest_engine.lua is at the local cap, so no new local there):
-- the new action keys are added to it here, when this file loads.
QA.NEW_ACTIONS = { "talk", "emote", "escort", "duel", "follow", "wait", "usespell", "fly" }
function QA.RegisterActions()
    local E = AA.QuestEngine
    if type(E) ~= "table" or type(E.ROUTE_ARM_PASS) ~= "table" then return false end
    for i = 1, #QA.NEW_ACTIONS do E.ROUTE_ARM_PASS[QA.NEW_ACTIONS[i]] = true end
    return true
end
QA.RegisterActions()

-- A quest-scoped act (it carries a questId) is never timed out by the
-- engine's ARM_MAX_SECS: its arm holds, the quest log judges, and the
-- hand-guide provider's stuck clocks are the watchdog -- nothing is skipped.
function QA:Uncapped(key, act)
    local spec = QA.ARMS[key]
    return spec ~= nil and spec.quest == true and type(act) == "table" and tonumber(act.questId) ~= nil
end

-- Which arm key an action is, or nil (the engine's own arms carry it).
function QA:ArmKey(act, engine)
    if type(act) ~= "table" then return nil end
    local a = act.action
    local spec = QA.ARMS[a]
    if spec and not spec.field then return a end
    if a == "useitem" and (act.useOnSlot ~= nil or type(act.useOnSlots) == "table") then
        return "useslot"
    end
    if a == "work" or a == "kill" then
        if act.pickpocket then return "pickpocket" end
        if type(act.castOn) == "table" then return "castOn" end
        local E = AA.EventQuest
        if type(E) == "table" and type(E.Wants) == "function" then
            local ok, w = pcall(E.Wants, E, act, { engine = engine })
            if ok and w == true then return "event" end
        end
    end
    return nil
end

function QA:Fallback(key)
    local spec = QA.ARMS[key]
    return spec and spec.fallback or "pass"
end

-- Does this FIELD key's "done" finish the step (not just the tick)?
function QA:DoneEnds(key)
    local spec = QA.ARMS[key]
    return spec ~= nil and spec.doneEnds == true
end

-- Hold a destructive arm while a fight is on: the engine's own yield, or the
-- player in combat (a fight _doDefend declined is still a fight). nil reads
-- as no fight -- a hold is not a safety gate, the action's own checks are.
local function fighting(ctx)
    local E = ctx and ctx.engine
    if type(E) == "table" and E._yielding then return true end
    local v
    pcall(function()
        v = UnitAffectingCombat("player")
        if AA.Unwrap then v = AA.Unwrap(v) end
    end)
    return v == true
end
QA._fighting = fighting

local function switchOffWhy(key, act, sw)
    local cfgKey = QA.SWITCHES[sw] and QA.SWITCHES[sw].key or sw
    if key == "abandon" then
        local ids = type(act.questIds) == "table" and table.concat(act.questIds, ", ") or "?"
        return ("the guide says to abandon quest %s%s -- left to you (%s is off)")
            :format(ids, act.title and (" (" .. tostring(act.title) .. ")") or "", cfgKey)
    elseif key == "destroy" then
        return ("the guide says to destroy %s -- left to you (%s is off)")
            :format(tostring(act.itemName or act.itemId), cfgKey)
    end
    return ("%s -- switched off (%s)"):format(tostring(act.why or key), cfgKey)
end

-- A destroy that passes is said at Info, once: the engine's own line for a
-- passed step is Debug, which neither the chat nor the log file carries -- a
-- guide-named item left in the bags (Small Throwing Knife, 2026-11-05) looked
-- like nothing had been tried. A pass ends the step, so this is once per step.
local function sayDestroyPass(act, why)
    pcall(function()
        AA.Log:Info("QuestArms", "Guide destroy of %s passed: %s",
            tostring(act.itemName or act.itemId or "?"), tostring(why))
    end)
end

-- The door. verdict, why -- see the contract at the top.
function QA:Dispatch(key, act, ctx)
    local spec = QA.ARMS[key]
    if not spec then return "pass", ("no arm is registered for '%s'"):format(tostring(key)) end
    local sw = spec.switch
    if type(sw) == "function" then sw = sw(act) end
    if sw and not QA.Setting(sw) then
        local why = switchOffWhy(key, act, sw)
        if key == "destroy" then sayDestroyPass(act, why) end
        return "pass", why
    end
    if spec.builtin then
        local v, why = QA[spec.builtin](QA, act, ctx)
        if key == "destroy" and v == "pass" then sayDestroyPass(act, why) end
        return v, why
    end
    local name = spec.module
    if type(name) == "function" then name = name(act) end
    local M = AA[name]
    if not (type(M) == "table" and type(M.Handle) == "function") then
        return "pass", ("%s is not loaded"):format(tostring(name))
    end
    local v, why = M:Handle(act, ctx)
    if v == "running" or v == "done" or v == "pass" then return v, why end
    return "pass", ("%s answered %s"):format(tostring(name), tostring(v))
end

-- Called by the engine on every route action before the door. Observers see
-- it and own nothing; guide object aliases (Wave 4 P4-H) are applied to the
-- action's world-object names here.
QA.OBSERVERS = { "WarlockQuest" }
function QA:Prepare(act, idx, engine)
    if type(act) ~= "table" then return end
    local GA = AA.GuideObjectAliases
    if type(GA) == "table" and type(GA.Expand) == "function" then
        if type(act.objects) == "table" then
            local okE, out = pcall(GA.Expand, act.objects)
            if okE and type(out) == "table" then act.objects = out end
        end
        if type(act.useAtObject) == "table" then
            local okE, out = pcall(GA.Expand, act.useAtObject)
            if okE and type(out) == "table" then act.useAtObject = out end
        end
    end
    for i = 1, #QA.OBSERVERS do
        local M = AA[QA.OBSERVERS[i]]
        if type(M) == "table" and type(M.Observe) == "function" then
            pcall(M.Observe, M, act, idx, { engine = engine, idx = idx })
        end
    end
end

-- === manual: a `+text` checkbox only a human ticks (owner O-10) ==========
function QA:_manual(act, ctx)
    local t = type(act.texts) == "table" and act.texts[1] or act.why
    return "pass", ("RestedXP waits for you to tick step %s by hand: %s")
        :format(tostring(ctx and ctx.idx or "?"), tostring(t or "a checkbox"))
end

-- === farm: a quest-less `.collect` that is short =========================
-- No farming arm yet. Passed with the count; `human` when the guide names
-- nothing to get it from.
function QA:_farm(act, ctx)
    local what = tostring(act.itemName or ("item " .. tostring(act.itemId)))
    local count = ("%s/%s"):format(tostring(act.have or "?"), tostring(act.qty or "?"))
    if act.human then
        return "pass", ("collect %s (%s) -- left for a human: the guide names nothing to get it from")
            :format(what, count)
    end
    return "pass", ("collect %s (%s) -- the bot does not farm a guide's collect yet; the kills "
        .. "of the steps after it may bring it"):format(what, count)
end

-- === abandon (owner O-1; only reached with quest.guide_abandon ON, the default)
-- One quest per tick, through QuestEngine._abandonQuest (C_QuestLog's select /
-- mark / press, pressed only when GetAbandonQuest names THIS quest). The
-- outcome is read off the log by the adapter next tick: it stops naming the
-- quest once it is gone. A quest that reads ready to hand in is never thrown
-- away; two presses that leave it in the log pass the step.
QA.ABANDON_GAP_SECS = 3

-- Is quest q ready to hand in? true / false / nil, read THREE-valued from the
-- client itself (QuestState:IsReadyForTurnIn folds an unreadable answer into
-- false). False only when both reads that answer say definitely not.
function QA._readyState(q)
    local ready, complete
    pcall(function()
        local C = C_QuestLog
        local f = C and C.ReadyForTurnIn
        if type(f) ~= "function" then return end
        local v = f(q)
        if AA.Unwrap then v = AA.Unwrap(v) end
        if v == true or v == false then ready = v end
    end)
    pcall(function()
        local C = C_QuestLog
        local f = C and C.IsComplete
        if type(f) ~= "function" then return end
        local v = f(q)
        if AA.Unwrap then v = AA.Unwrap(v) end
        if v == 1 then v = true elseif v == 0 then v = false end
        if v == true or v == false then complete = v end
    end)
    if ready == true or complete == true then return true end
    if ready == false and complete ~= nil then return false end
    if ready == false and complete == nil then
        -- One read only: a definite false from ReadyForTurnIn stands when
        -- IsComplete does not exist on this client at all.
        local has
        pcall(function() has = type(C_QuestLog.IsComplete) == "function" end)
        if has == false then return false end
    end
    return nil
end
function QA:_abandon(act, ctx)
    local ids = act.questIds
    local q = type(ids) == "table" and tonumber(ids[1]) or nil
    if not q then return "pass", "the guide names no quest id to abandon" end
    local memo = ctx and ctx.memo or {}
    memo.pressed = memo.pressed or {}
    memo.at = memo.at or {}
    if fighting(ctx) then return "running", "in combat -- the abandon waits for the fight to end" end
    local ready = QA._readyState(q)
    if ready == true then
        return "pass", ("quest %d reads complete -- a quest that can be handed in is not abandoned"):format(q)
    end
    if ready ~= false then
        -- A nil is a question: an unreadable completion is never "not complete".
        return "pass", ("whether quest %d is complete could not be read -- not abandoned"):format(q)
    end
    local t = (ctx and ctx.now) or (GetTime and GetTime()) or 0
    if memo.at[q] and (t - memo.at[q]) < QA.ABANDON_GAP_SECS then
        return "running", ("abandoning quest %d, as the guide says"):format(q)
    end
    if (memo.pressed[q] or 0) >= 2 then
        return "pass", ("quest %d is still in the log after two abandons"):format(q)
    end
    local E = AA.QuestEngine
    local fn = type(E) == "table" and E._abandonQuest or nil
    if type(fn) ~= "function" then return "pass", "this build has no abandon call" end
    local okA, pressed = pcall(fn, q)
    if not (okA and pressed == true) then
        return "pass", ("the client did not abandon quest %d"):format(q)
    end
    memo.pressed[q] = (memo.pressed[q] or 0) + 1
    memo.at[q] = t
    AA.Log:Info("QuestArms", "Abandoned quest %d%s, as the guide says (quest.guide_abandon is on).",
        q, act.title and (" (" .. tostring(act.title) .. ")") or "")
    return "running", ("abandoning quest %d, as the guide says"):format(q)
end

-- === destroy (owner O-2; only reached with quest.guide_destroy ON, the default)
-- One stack per tick, the cursor discipline of aa/systems/destroying.lua:
-- the cursor must read empty before and exactly this item after, or nothing
-- is deleted. Never the Hearthstone; only an item whose class reads
-- DEFINITELY Quest (classID 12) -- unreadable is a question, and the step is
-- passed. At most DESTROY_MAX stacks per episode.
QA.DESTROY_MAX = 12
QA.ITEM_CLASS_QUEST = 12

function QA._itemClass(id)
    local cls
    pcall(function()
        local C = C_Item
        local f = (C and C.GetItemInfoInstant) or GetItemInfoInstant
        if not f then return end
        cls = select(6, f(id))
        cls = AA.UnwrapNum and AA.UnwrapNum(cls) or tonumber(cls)
    end)
    return cls
end

function QA._cursor()
    local D = AA.Destroying
    if type(D) == "table" and type(D._cursorRead) == "function" then
        local ok, v = pcall(D._cursorRead)
        if ok then return v end
        return nil
    end
    local fn = GetCursorInfo
    if type(fn) ~= "function" then return nil end
    local ok, kind, id = pcall(fn)
    if not ok then return nil end
    if AA.Unwrap then kind = AA.Unwrap(kind) end
    if kind == nil then return "empty" end
    if kind ~= "item" then return "other" end
    return AA.UnwrapNum and AA.UnwrapNum(id) or (type(id) == "number" and id or nil)
end

local function clearCursor()
    pcall(function() if ClearCursor then ClearCursor() end end)
end

-- === WHAT A GUIDE MAY HAVE DESTROYED (owner, 2026-11-05) ====================
--
-- "Delete Small Throwing Knife": step 26 of 6-11 Elwynn named it, this arm
-- answered "not a quest item -- left to you", and nothing said so anywhere above
-- Debug. A guide-named item is now destroyed when it is a QUEST item (as before)
-- OR a poor / common one that none of the bot's own keep rules protects
-- (AA.Destroying.Vetoes: Never Sell, Mail Items, Notable Loot, the Hearthstone and
-- profession tools, locked, openable, and a quest flag that cannot be read).
-- Bag slots only, so nothing worn is ever picked. Green and better are left to
-- the player. An unreadable class, quality or veto answer is a QUESTION: passed.
QA.DESTROY_MAX_QUALITY = 1   -- 0 poor, 1 common

-- bag, slot, liveId for the item a destroy step names. The guide's id first;
-- then its NAME, because Forever reissues ids (`.use 33009` is 287505 in the
-- bags) and the live id is the one the cursor must hold.
function QA._destroyFind(act, id)
    local E = AA.QuestEngine
    if type(E) ~= "table" then return nil end
    local bag, slot
    if id and type(E._bagSlotOf) == "function" then bag, slot = E._bagSlotOf(id) end
    if bag and slot then return bag, slot, id end
    if type(act.itemName) == "string" and type(E._bagSlotOfName) == "function" then
        local b, s, live = E._bagSlotOfName(act.itemName)
        if b and s then return b, s, live or id end
    end
    return nil
end

-- nil = this item may be destroyed for a guide; else why not.
function QA._destroyRefusal(id, bag, slot)
    local cls = QA._itemClass(id)
    if cls == QA.ITEM_CLASS_QUEST then return nil end
    -- CLASSIC ONLY: retail keeps destroying quest items and nothing else.
    local F = AA.Flavour
    if F and F.IsRetail then
        local okF, retail = pcall(F.IsRetail, F)
        if okF and retail == true then
            return "only a quest item is destroyed for a guide on this flavour"
        end
    end
    local D = AA.Destroying
    if not (type(D) == "table" and type(D._readSlot) == "function" and type(D.Vetoes) == "function") then
        return "the bag keep rules are not loaded, so only a quest item is destroyed for a guide"
    end
    local okR, it = pcall(D._readSlot, bag, slot)
    if not (okR and type(it) == "table") then return "the bag slot could not be read" end
    if it.classID == QA.ITEM_CLASS_QUEST then return nil end
    if type(it.classID) ~= "number" and cls == nil then
        return "what kind of item it is could not be read"
    end
    if type(it.quality) ~= "number" then return "its quality could not be read" end
    if it.quality > QA.DESTROY_MAX_QUALITY then
        return "it is uncommon or better, so it is left to you"
    end
    -- A keep list that cannot be READ is a question, never "nothing is kept".
    local lists
    if type(D._sacrificeLists) == "function" then
        local okL, l = pcall(D._sacrificeLists)
        if okL and type(l) == "table" then lists = l end
    end
    if not lists then return "the keep lists could not be read" end
    local okV, why = pcall(D.Vetoes, it, lists)
    if not okV then return "its keep rules could not be asked" end
    if why then return "kept: " .. tostring(why) end
    return nil
end

function QA:_destroy(act, ctx)
    local id = tonumber(act.itemId)
    local label = tostring(act.itemName or id or "the named item")
    if not id and type(act.itemName) ~= "string" then
        return "pass", "the guide names no item to destroy"
    end
    -- A SAFETY LIST, so RestedXP's own entries are always read, whichever guide is
    -- active: a source without the list must never mean 'nothing is denied'.
    local deny = AA.RXP and AA.RXP.DESTROY_DENY
    if id and (QA.DESTROY_DENY[id] or (type(deny) == "table" and deny[id])) then
        return "pass", ("%s is never destroyed for a guide"):format(label)
    end
    local memo = ctx and ctx.memo or {}
    memo.n = memo.n or 0
    if fighting(ctx) then return "running", "in combat -- the destroy waits for the fight to end" end
    if memo.n >= QA.DESTROY_MAX then
        return "pass", ("%d stacks of %s destroyed and the guide still counts some"):format(memo.n, label)
    end
    local bag, slot, live = QA._destroyFind(act, id)
    if not (bag and slot) then
        return "pass", ("%s was not found in the bags"):format(label)
    end
    id = live or id
    if not id then return "pass", ("%s: its item id could not be read"):format(label) end
    if QA.DESTROY_DENY[id] or (type(deny) == "table" and deny[id]) then
        return "pass", ("%s is never destroyed for a guide"):format(label)
    end
    local refusal = QA._destroyRefusal(id, bag, slot)
    if refusal then return "pass", ("%s was not destroyed: %s"):format(label, refusal) end
    if QA._cursor() ~= "empty" then
        clearCursor()
        return "pass", "the cursor was not empty -- nothing destroyed"
    end
    local ok, err = pcall(function()
        local C = C_Container
        local pick = C and C.PickupContainerItem
        if not pick then error("no C_Container.PickupContainerItem", 0) end
        local H = AA.Host
        if not (H and type(H.Unlock) == "function") then error("no Unlock", 0) end
        H.Unlock(pick, bag, slot)
        local held = QA._cursor()
        if held ~= id then
            error(("the cursor holds %s, not %s -- not deleting"):format(tostring(held), label), 0)
        end
        local del = H.DeleteCursorItem
        if not del then error("no DeleteCursorItem", 0) end
        H.Unlock(del)
    end)
    if not ok then
        clearCursor()
        return "pass", ("%s was not destroyed: %s"):format(label, tostring(err))
    end
    memo.n = memo.n + 1
    AA.Log:Info("QuestArms", "Destroyed %s (bag %d slot %d), as the guide says (quest.guide_destroy is on).",
        label, bag, slot)
    return "running", ("destroying %s, as the guide says"):format(label)
end

-- === RXP-26: RESTEDXP'S PROFILE, AS ONE LINE ==============================
-- The values that decide which guides and steps exist at all. Each unread
-- value is "?" (a nil is a question); nil when the profile itself is not
-- readable. A READ: nothing is written.
QA.PROFILE_FIELDS = {
    { "season", "season" }, { "xprate", "xprate" }, { "phase", "phase" },
    { "hardcore", "hardcore" }, { "soloSelfFound", "ssf" },
    { "enableBetaFeatures", "beta" }, { "enableGossipAutomation", "gossip auto" },
    { "enableFPAutomation", "flight auto" }, { "enableTrainerAutomation", "trainer auto" },
}
function QA.ProfileText()
    local out
    pcall(function()
        local G = RXP
        if type(G) ~= "table" or type(G.settings) ~= "table" then return end
        local p = G.settings.profile
        if type(p) ~= "table" then return end
        local function show(v)
            if AA.Unwrap then v = AA.Unwrap(v) end
            if v == true then return "on" end
            if v == false then return "off" end
            if type(v) == "number" or type(v) == "string" then return tostring(v) end
            return "?"
        end
        local parts = {}
        for i = 1, #QA.PROFILE_FIELDS do
            local f = QA.PROFILE_FIELDS[i]
            parts[#parts + 1] = f[2] .. " " .. show(p[f[1]])
        end
        local D = RXPCData
        parts[#parts + 1] = "skip dailies " .. show(type(D) == "table" and D.skipDailies or nil)
        out = "RestedXP profile: " .. table.concat(parts, ", ")
    end)
    return out
end

AA.QuestArms = QA
return QA
