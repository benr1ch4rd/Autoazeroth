-- aa/systems/polestar_adapter.lua  (AA.Polestar, config id "alt_a")
-- INTERNAL NAME FILE: user-facing strings and Info+ logs must never say the
-- addon's name (sole exception: the provider label, owner-approved 2026-11-07) (label comes from the provider table; log tag is "GuideAlt").
--
-- Reads the leveling guide of a SECOND guide addon the user may have installed
-- (global `Polestar`, classic_beta only) at runtime and emits RXP-SHAPED
-- normalised steps, so AA.RXP.StepAction and the quest engine can consume them
-- unchanged. Nothing from the addon is copied into this project: every value is
-- read from the user's own install, in memory, and never persisted.
--
-- READ-ONLY toward the addon, with two owner-approved exceptions:
--   * SuppressAutomation(): switches the addon's own quest auto-accept /
--     auto-turn-in OFF through its settings setter (owner decision 2026-11-07),
--     only when they read ON, so it cannot race our dialog driver / reward pick.
--   * StartNext() / ChooseRoute(): guide chaining mutators, out of combat only.
--
-- Interface facts (observed, addon 0.3.4): Polestar.Engine.GetGuide() -> guide
-- table; GetLiveStep() -> step INDEX (number) or nil; GetStepView(i) ->
-- {status, goals={{status,...}}}; GetWaypoint(); GetProgress(); Applies(i[,g]);
-- GoalDone(i,g); Polestar.Compat.MapToWorld(map,x,y,f) -> continent, x, y (our
-- ObjectPosition x/y, live-verified: NOT swapped like RXP's wx/wy);
-- Polestar.Get/Set("behavior.autoAccept"); Engine.StartNext(id),
-- Engine.ChooseRoute(from,to). The API is unpublished and can change: every
-- call is pcall'd and a nil is a question, never a definite negative.
local Host, AA = ...

local P = {
    name = "PolestarAdapter",
    id = "alt_a",
    label = "Polestar", -- owner-approved: shown in the Questing guide dropdown
    internalName = "Polestar",
    flavours = { "classic_beta" },
    TESTED_VERSION = "0.3.4",
    FREE_TIMEOUT = 300,   -- seconds before a goal with no completion signal is let go
    ZONE_MAX_YD = 4500,   -- sanity bound: converted point vs player, same map
    GROUP_SKIP = { elite = false, group = true, raid = true, dungeon = true },
    -- Quests whose objective is an ITEM USED ON a unit, which the guide's steps
    -- do not say (no `use` directive). Read by AA.RXP.BorrowUse ONLY when the
    -- RestedXP guide data has no `.use` for the same quest. Explicit, measured
    -- entries only; never guessed. questId -> { itemId, onNames, asleep }.
    USE_FALLBACK = {
        [5441] = { itemId = 16114, onNames = { "Lazy Peon" }, asleep = true }, -- Lazy Peons: Foreman's Blackjack on sleeping peons (npc 10556)
    },
}

local LOG = "GuideAlt"
local function log(level, fmt, ...)
    local L = AA and AA.Log
    if L and L[level] then pcall(L[level], L, LOG, fmt, ...) end
end

-- === ENVIRONMENT (replaceable by tests) ==================================
local function realNow()
    if type(GetTime) == "function" then
        local ok, v = pcall(GetTime)
        if ok and type(v) == "number" then return v end
    end
    return os.clock()
end
local function safeCall(fn, ...)
    if type(fn) ~= "function" then return false end
    return pcall(fn, ...)
end
P.Env = {
    now = realNow,
    playerPos = function()
        local x, y
        pcall(function() x, y = AA.ObjectManager:GetPlayerPosition() end)
        if type(x) == "number" and type(y) == "number" then return x, y end
        return nil
    end,
    playerMap = function()
        local m
        pcall(function() m = C_Map.GetBestMapForUnit("player") end)
        return type(m) == "number" and m or nil
    end,
    faction = function()
        local f
        pcall(function() f = UnitFactionGroup("player") end)
        return type(f) == "string" and f or nil
    end,
    class = function()
        local c
        pcall(function() local _, t = UnitClass("player"); c = t end)
        return type(c) == "string" and c or nil
    end,
    combat = function()
        local c
        pcall(function() c = UnitAffectingCombat("player") end)
        if c == nil then return nil end
        return c and true or false
    end,
    -- The quest's REAL state (owner, 2026-11-10: "use IsQuestFlaggedCompleted
    -- to know it is completed, and scan the quest log to know it is accepted"):
    -- completed, inLog, each true / false / nil (unreadable). Never on retail.
    questReal = function(q)
        if type(q) ~= "number" then return nil, nil end
        local retail = true
        pcall(function() retail = not (AA.Flavour ~= nil and AA.Flavour:IsRetail() == false) end)
        if retail then return nil, nil end
        local QS = AA.QuestState
        if type(QS) ~= "table" then return nil, nil end
        local c, l
        pcall(function() c = QS.FlaggedDone and QS:FlaggedDone(q) end)
        pcall(function() l = QS.InLog and QS:InLog(q) end)
        if c ~= true and c ~= false then c = nil end
        if l ~= true and l ~= false then l = nil end
        return c, l
    end,
    -- The quest's WORK is done while it is still in the log: in the log, the
    -- client says complete, and at least one objective, every one finished.
    -- true, or nil (not done, or unreadable: a question). Never on retail. A
    -- quest with no objectives is never "done" here: its item may be what it
    -- hands in.
    questWorkDone = function(q)
        if type(q) ~= "number" then return nil end
        local retail = true
        pcall(function() retail = not (AA.Flavour ~= nil and AA.Flavour:IsRetail() == false) end)
        if retail then return nil end
        local QS = AA.QuestState
        if type(QS) ~= "table" then return nil end
        local inLog, done, objs
        pcall(function() inLog = QS.InLog and QS:InLog(q) end)
        if inLog ~= true then return nil end
        pcall(function() done = QS.IsComplete and QS:IsComplete(q) end)
        if done ~= true then return nil end
        pcall(function() objs = QS.Objectives and QS:Objectives(q) end)
        if type(objs) ~= "table" or #objs == 0 then return nil end
        for _, o in ipairs(objs) do
            local req, ful = type(o) == "table" and tonumber(o.required), type(o) == "table" and tonumber(o.fulfilled)
            if not (type(o) == "table" and (o.finished == true or (req and ful and req > 0 and ful >= req))) then return nil end
        end
        return true
    end,
    -- In the log AND the client says complete: true, or nil (no, or unreadable). Never on retail.
    questCompleteInLog = function(q)
        if type(q) ~= "number" then return nil end
        local retail = true
        pcall(function() retail = not (AA.Flavour ~= nil and AA.Flavour:IsRetail() == false) end)
        if retail then return nil end
        local QS = AA.QuestState
        if type(QS) ~= "table" then return nil end
        local inLog, done
        pcall(function() inLog = QS.InLog and QS:InLog(q) end)
        if inLog ~= true then return nil end
        pcall(function() done = QS.IsComplete and QS:IsComplete(q) end)
        return done == true or nil
    end,
    -- Objective oi of quest q: how many are done (numFulfilled), or nil.
    objCount = function(q, oi)
        if type(q) ~= "number" or type(oi) ~= "number" then return nil end
        local QS = AA.QuestState
        local v
        pcall(function()
            local list = QS and QS.Objectives and QS:Objectives(q)
            local o = type(list) == "table" and list[oi] or nil
            v = type(o) == "table" and tonumber(o.fulfilled) or nil
        end)
        return v
    end,
    -- Copper on hand, or nil (unreadable).
    money = function()
        local m
        pcall(function() m = AA.UnwrapNum and AA.UnwrapNum(GetMoney()) or tonumber(GetMoney()) end)
        return type(m) == "number" and m or nil
    end,
    -- The unit price (and the reserve it was judged against) of an item a
    -- merchant visit could not pay for (AA.Buying._purseShort), or nil.
    buyPrice = function(itemId)
        local B = AA.Buying
        local t = type(B) == "table" and type(B._purseShort) == "table" and B._purseShort[itemId] or nil
        if type(t) ~= "table" or type(t.unit) ~= "number" or t.unit <= 0 then return nil end
        return t.unit, tonumber(t.reserve) or 0
    end,
    -- The guide addon's own quest skip (Engine.IsQuestSkipped: the player's,
    -- or the owner's, "skip this quest"): true / false, or nil (unreadable).
    questSkipped = function(q)
        if type(q) ~= "number" then return nil end
        local e = Polestar
        e = type(e) == "table" and e.Engine or nil
        if type(e) ~= "table" or type(e.IsQuestSkipped) ~= "function" then return nil end
        local ok, v = pcall(e.IsQuestSkipped, q)
        if not ok then return nil end
        if v == true then return true end
        if v == false or v == nil then return false end
        return nil
    end,
    -- The route recorded that the training of step i is owed: the trainer
    -- refused (AA.Trainer.NoTrainingHere) or nothing was learned
    -- (QuestEngine._trainOwed[i], cleared by a learn). true or false.
    trainRefused = function(i)
        local QE = AA.QuestEngine
        local o = type(QE) == "table" and type(QE._trainOwed) == "table" and QE._trainOwed[i] or nil
        return type(o) == "table"
    end,
    -- The quest engine gave up obtaining quest q (QuestEngine._obtain; a
    -- deferred give-up ends by itself, so this is never for good).
    questGivenUp = function(q)
        local QE = AA.QuestEngine
        local O = type(QE) == "table" and QE._obtain or nil
        if type(q) ~= "number" or type(O) ~= "table" or O[q] == nil then return false end
        local v = false
        pcall(function() v = QE:_obtainLive(O[q]) == true end)
        return v
    end,
}

local function num(v) return type(v) == "number" and v == v and v or nil end
local function str(v) if type(v) ~= "string" or v == "" then return nil end return v end

-- === READING THE ADDON ===================================================
local function ps()
    local t = Polestar
    if type(t) == "table" then return t end
    return nil
end
local function eng()
    local t = ps()
    local e = t and t.Engine
    if type(e) == "table" then return e end
    return nil
end
local function call(name, ...)
    local e = eng()
    if not e or type(e[name]) ~= "function" then return nil, false end
    local ok, a, b = pcall(e[name], ...)
    if not ok then return nil, false end
    return a, true, b
end

local REQUIRED = { "GetGuide", "GetLiveStep", "Applies" }
local versionNoted

function P.Detect()
    local t = ps()
    if not (t and type(t.Engine) == "table") then return false end
    local v
    pcall(function() v = t.version end)
    return true, type(v) == "string" and v or nil
end

function P.RawGuide()
    local t = ps()
    if not t then return nil, "the guide addon is not loaded" end
    local e = eng()
    if not e then return nil, "the guide addon is not ready" end
    for _, n in ipairs(REQUIRED) do
        if type(e[n]) ~= "function" then
            return nil, "unsupported guide addon version (missing " .. n .. ")"
        end
    end
    local g, ok = call("GetGuide")
    if not ok then return nil, "the guide could not be read" end
    if type(g) ~= "table" then return nil, "no guide is loaded" end
    local okS, n = pcall(function() return type(g.steps) == "table" and #g.steps or 0 end)
    if not okS or n == 0 then return nil, "the loaded guide has no steps" end
    if not versionNoted then
        versionNoted = true
        local _, v = P.Detect()
        if v and v ~= P.TESTED_VERSION then
            log("Info", "guide addon version %s differs from the tested %s", v, P.TESTED_VERSION)
        end
    end
    return g
end

function P:Available()
    local g, why = P.RawGuide()
    if not g then return false, why end
    return true
end

-- === TEXT TOKENS =========================================================
-- Titles and notes carry {kind:id} tokens; the guide's own `names` map resolves
-- "kind:id" -> English name. Unresolved ones read "kind #id".
local function expand(s, names)
    if type(s) ~= "string" then return nil end
    local out = s:gsub("{(%a+):(%d+)}", function(k, id)
        local n = type(names) == "table" and names[k .. ":" .. id]
        if type(n) == "string" and n ~= "" then return n end
        return k .. " #" .. id
    end)
    return out
end

-- === COORDINATES =========================================================
-- Percent + frame -> world via the addon's own converter. A point that fails
-- the sanity check is DROPPED (never walk to a bad point).
local function convert(goal)
    local t = ps()
    local map, x, y = num(goal.map), num(goal.x), num(goal.y)
    if not (t and map and x and y) then return nil end
    local C = t.Compat
    if type(C) ~= "table" or type(C.MapToWorld) ~= "function" then return nil, nil, "no converter" end
    local ok, cont, wx, wy = pcall(C.MapToWorld, map, x, y, goal.f)
    if not ok or not (num(cont) and num(wx) and num(wy)) then return nil, nil, "conversion failed" end
    if math.abs(wx) > 20000 or math.abs(wy) > 20000 then return nil, nil, "out of range" end
    local px, py = P.Env.playerPos()
    if px and P.Env.playerMap() == map then
        local d = math.sqrt((wx - px) ^ 2 + (wy - py) ^ 2)
        if d > P.ZONE_MAX_YD then return nil, nil, "implausible distance" end
    end
    return wx, wy
end
P._convert = convert

local function decodeSpots(goal)
    local out = {}
    if type(goal.spots) == "table" then
        for _, s in ipairs(goal.spots) do
            if type(s) == "table" then
                local f = { map = goal.map, x = num(s.x), y = num(s.y), f = goal.f }
                local wx, wy = convert(f)
                if wx then out[#out + 1] = { wx = wx, wy = wy, radius = num(s.r) or num(s.radius), lvl = num(s.lvl) } end
            end
        end
    elseif type(goal.spotsPacked) == "string" then
        for rec in goal.spotsPacked:gmatch("[^;]+") do
            local x, y, z, r, n, alt, lvl = rec:match("^([^,]*),([^,]*),([^,]*),([^,]*),?([^,]*),?([^,]*),?([^,]*)$")
            x, y = tonumber(x), tonumber(y)
            if x and y then
                local wx, wy = convert({ map = goal.map, x = x, y = y, f = goal.f })
                if wx then out[#out + 1] = { wx = wx, wy = wy, radius = tonumber(r), lvl = tonumber(lvl) } end
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- === CANDIDATE PICKER (train / learn / buy / vendor) =====================
local function factionOk(c, faction)
    local code = c.faction
    if type(code) ~= "string" or code == "" or code == "AH" or not faction then return true end
    if code == "A" then return faction == "Alliance" end
    if code == "H" then return faction == "Horde" end
    return true
end
local function classOk(c, class)
    if type(c.classes) ~= "table" or not class then return true end
    for _, k in ipairs(c.classes) do if k == class then return true end end
    return false
end
-- Returns the chosen candidate, wx, wy (wx nil if its point is unusable).
function P.PickCandidate(list, mapGoalFields)
    if type(list) ~= "table" then return nil end
    local faction, class = P.Env.faction(), P.Env.class()
    local px, py = P.Env.playerPos()
    local best, bd, bx, by
    local firstValid
    for _, c in ipairs(list) do
        if type(c) == "table" and factionOk(c, faction) and classOk(c, class) then
            local wx, wy = convert(c)
            if not firstValid then firstValid = { c, wx, wy } end
            if wx then
                local d = px and ((wx - px) ^ 2 + (wy - py) ^ 2) or 0
                if not bd or d < bd then best, bd, bx, by = c, d, wx, wy end
            end
        end
    end
    if best then return best, bx, by end
    if firstValid then return firstValid[1], firstValid[2], firstValid[3] end
    return nil
end

-- === BOT-SIDE COMPLETION LATCHES (free-text goals) ======================
-- Polestar completes quest-less kill/interact/use/talk/task/die only on the
-- player's tick. We keep OUR OWN latch (in memory; never written to the addon)
-- set from evidence, or by timeout.
local latched, firstSeen, tally = {}, {}, {}
local function gkey(gid, i, g) return tostring(gid) .. "|" .. i .. "|" .. g end
function P.Latch(i, g)
    local guide = P.RawGuide()
    if guide then latched[gkey(guide.id, i, g)] = true end
end
function P._ResetLatches() latched, firstSeen, tally = {}, {}, {} end

local FREE_VERB = { kill = true, interact = true, use = true, talk = true, task = true, die = true }
local function isFree(goal)
    if type(goal) ~= "table" then return false end
    if goal.t == "task" or goal.t == "die" then return true end
    return FREE_VERB[goal.t] == true and not num(goal.quest)
end
P._isFree = isFree

local function isBlocking(goal)
    if goal.optional then return false end
    if goal.t == "note" then return false end
    return true
end

-- === A GOAL THAT IS REALLY DONE IS DONE (2026-11-10) =======================
-- Live, Dun Morogh step 3 (Sten Stoutarm): 179 handed in and 233 accepted, and
-- the step still listed "accept, accept, turnin, train" for ever. Polestar's
-- status lags the client; the client's own flags do not. An accept whose quest
-- is in the log or flagged completed, and a turnin flagged completed, are done.
-- Only a DEFINITE read ticks: an unreadable one keeps the goal (nil is a question).
-- A QUEST'S WORK GOALS TOO (2026-12-01, Daemonic, Mulgore step 27): Sparring
-- Match (99108) asks to BEAT three Novice Warriors; they yield, never die, so
-- Polestar's kill goal never counted them. The quest read complete in the log,
-- the bot had nothing to do, and Polestar's cursor sat on the kill for over four
-- hours with the step's other nine goals (a turn-in, seven accepts) behind it. A
-- work goal (kill / collect / interact / complete / use) of a quest that is
-- turned in, or whose work is done in the log (questWorkDone: complete, every
-- objective finished), is done.
local WORK_VERB = { kill = true, collect = true, interact = true, complete = true, use = true }
local function realDone(goal)
    if type(goal) ~= "table" then return false end
    local q = num(goal.quest)
    if not q then return false end
    if WORK_VERB[goal.t] then
        local c = P.Env.questReal(q)
        if c == true then return true end
        if P.Env.questWorkDone(q) == true then return true end
        -- A goal that names an objective (oi) proves the quest HAS objectives, so the
        -- client's own "complete" is definite even though Forever empties a finished
        -- quest's objective list (99108 read IsComplete true with no objectives).
        return num(goal.oi) ~= nil and P.Env.questCompleteInLog(q) == true
    end
    if goal.t ~= "accept" and goal.t ~= "turnin" then return false end
    local c, l = P.Env.questReal(q)
    if c == true then return true end
    return goal.t == "accept" and l == true
end
P._realDone = realDone

-- A goal whose quest the quest engine GAVE UP obtaining (never offered, no
-- closer to the giver): its accept, and any other goal of that quest while the
-- quest is definitely not in the log, cannot be done now. It does not hold the
-- focus group or the step; the give-up is a deferral, and the goal comes back
-- the moment it ends (owner rule: a guide quest is never skipped for good).
local function givenUp(goal)
    if type(goal) ~= "table" then return false end
    local q = num(goal.quest)
    if not q or P.Env.questGivenUp(q) ~= true then return false end
    if goal.t == "accept" then return true end
    local _, l = P.Env.questReal(q)
    return l == false
end
P._givenUp = givenUp

-- === A QUEST-LESS COLLECT IS DONE WHEN ITS QUEST USED THE ITEM (2026-11-22) ==
-- Pal, Deathknell: step 13 goal 2 collects Samuel's Remains (16333, no quest);
-- step 14's interact of Marla's Last Wish (6395) buries them. Buried, 6395 read
-- complete and the item was gone, so the collect read "not done" and the route
-- answered "step 13 -> kill (kill Samuel Fipps)" for ever. Polestar itself ties
-- such an item to its quest only within the step (Engine.lua Own.usedBy /
-- Own.starterTaken / Own.usedLaterDone) and closes it by latching the bag count
-- while the step is current -- which never happens when we route ahead of it.
-- The same rule, over the step's later goals and the next USED_AHEAD steps: a
-- quest goal (accept / interact / complete / turnin / use) that names the item
-- (its own `item`, an {item:I} token in its note or text) or whose quest the
-- quest database says works with it (Polestar.QuestDB.HandsOver, the field
-- Own.usedBy reads). Done when EVERY such quest found is DEFINITELY turned in or
-- has its work done in the log (an accept that the item starts: in the log). A
-- later quest-less collect of the same item ends the search (that one is for
-- what follows). Any unreadable link or state keeps the goal: never a skip.
P.USED_AHEAD = 3
local USE_VERBS = { accept = true, interact = true, complete = true, turnin = true, use = true }
local usedSaid = {}
local function handsOver(q, item)
    local t = ps()
    local Q = t and t.QuestDB
    if type(Q) ~= "table" or type(Q.HandsOver) ~= "function" then return nil end
    if type(Q.IsLoaded) == "function" then
        local okL, l = pcall(Q.IsLoaded)
        if not (okL and l) then return nil end
    end
    local ok, v = pcall(Q.HandsOver, q, item)
    if ok and v == true then return true end
    return nil
end
local function namesItem(a, item)
    if num(a.item) == item then return true end
    local tok = "{item:" .. item .. "}"
    for _, s in ipairs({ a.note, a.text }) do
        if type(s) == "string" and s:find(tok, 1, true) then return true end
    end
    return handsOver(num(a.quest), item) == true
end
local function questUsedIt(a)
    local q = num(a.quest)
    local c, l = P.Env.questReal(q)
    if c == true then return true end
    -- An item that starts the quest (accept with no giver) is used by taking it.
    if a.t == "accept" and num(a.item) and not num(a.npc) and not num(a.object) then return l == true end
    return P.Env.questWorkDone(q) == true
end
-- (guide, step index, goal index) -> the quest id that used the item, or nil.
local function usedUp(goal, guide, index, gi)
    if type(goal) ~= "table" or num(goal.quest) or not (goal.t == "collect" or goal.t == "use") then return nil end
    local item = num(goal.item)
    if not item or type(guide) ~= "table" or type(guide.steps) ~= "table" or type(index) ~= "number" then return nil end
    local found
    for s = index, math.min(index + P.USED_AHEAD, #guide.steps) do
        local st = guide.steps[s]
        local list = type(st) == "table" and type(st.goals) == "table" and st.goals or {}
        for j = (s == index) and ((gi or 0) + 1) or 1, #list do
            local a = list[j]
            if type(a) == "table" then
                if a.t == "collect" and not num(a.quest) and num(a.item) == item then
                    return found and found or nil
                end
                if num(a.quest) and USE_VERBS[a.t] and namesItem(a, item) then
                    if not questUsedIt(a) then return nil end
                    found = found or num(a.quest)
                end
            end
        end
    end
    if found then
        local k = tostring(guide.id) .. "|" .. index .. "|" .. tostring(gi)
        if not usedSaid[k] then
            usedSaid[k] = true
            log("Info", "step %d: the %s goal for %s is done: quest %d that uses it is complete or handed in, "
                .. "so the item is used up", index, tostring(goal.t), tostring(goal.itemName or item), found)
        end
    end
    return found
end
P._usedUp = usedUp

-- === A BUY THE PURSE CANNOT PAY FOR WAITS (2026-11-22, Hunt, Kharanos step 36) ==
-- buy Rhapsody Malt (50c) with 21c on hand, then train, three turn-ins and a
-- home on the same step. The merchant visit failed ("costs 50 each and there is
-- 21 to spend"), the guide's hold kept the step, and every retry handed the buy
-- back -- so the turn-ins that would pay for it never ran. A buy goal whose
-- item is short in the bags, whose price a visit has read (P.Env.buyPrice), and
-- whose purse is DEFINITELY below that price, is passed over while that holds:
-- it does not hold its focus group, and P.StepAction offers the step's other
-- goals first. It is never done: it still blocks the step (P:WaitingOn), and
-- when nothing else is left it is the step's action again. Price or purse
-- unreadable: the buy is offered as before.
local function buyShort(goal, itemCount)
    if type(goal) ~= "table" or goal.t ~= "buy" then return false end
    local item = num(goal.item)
    if not item then return false end
    local unit, reserve = P.Env.buyPrice(item)
    if type(unit) ~= "number" or unit <= 0 then return false end
    local money = P.Env.money()
    if type(money) ~= "number" or money - (reserve or 0) >= unit then return false end
    if type(itemCount) == "function" then
        local ok, n = pcall(itemCount, item)
        if ok and type(n) == "number" and n >= (num(goal.count) or 1) then return false end
    end
    return true
end
P._buyShort = buyShort

-- === A TRAIN GOAL THE TRAINER REFUSED WAITS THE SAME WAY (2026-11-22, Lock, step 32) ==
-- Cook Torka "answered with a quest page and no training option" (AA.Trainer.NoTrainingHere,
-- recorded by the route as AA.QuestEngine._trainOwed[step]), and every hold retry handed the
-- train back, so Innkeeper Grosk's turn-in, the home and the next accept never ran. While the
-- route's own record says the training at this step is owed, the train goal is passed over
-- like buyShort: the rest of the step first, the step still waits on it, never done.
local function trainRefused(goal, index)
    if type(goal) ~= "table" or goal.t ~= "train" or type(index) ~= "number" then return false end
    return P.Env.trainRefused(index) == true
end
P._trainRefused = trainRefused
local function waits(goal, index, itemCount)
    return buyShort(goal, itemCount) or trainRefused(goal, index)
end

-- === A TRAIN GOAL THAT IS FOR A QUEST GOES WITH THAT QUEST (2026-11-22, Lock / Prie) ==
-- Durotar step 32: { train Cooking at Cook Torka, note "Camping 101 asks you to learn it" }
-- with no quest field, beside complete / turnin 96655 "Camping 101: Cooking". The owner
-- skipped 96655 (Engine.SkipQuest, the Lost Journal chain is broken on Forever), Polestar
-- marked its goals skipped -- and the train stayed open, holding the step for ever. A
-- train goal is tied to a quest of its own step when its note carries a {quest:N} token,
-- or names that quest's title (whole, or the part before its ':' -- "Camping 101"). It
-- does not apply while that quest is DEFINITELY skipped (Engine.IsQuestSkipped) or handed
-- in. No tie, or an unreadable state: the train stays.
local function trainGone(goal, guide, index)
    if type(goal) ~= "table" or goal.t ~= "train" or num(goal.quest) then return nil end
    local note = str(goal.note)
    if not note or type(guide) ~= "table" or type(guide.steps) ~= "table" then return nil end
    local st = guide.steps[index]
    local list = type(st) == "table" and type(st.goals) == "table" and st.goals or {}
    local qs, seen = {}, {}
    for q in note:gmatch("{quest:(%d+)}") do q = tonumber(q); if q and not seen[q] then seen[q] = true; qs[#qs + 1] = q end end
    local low = note:lower()
    for _, a in ipairs(list) do
        local q, title = type(a) == "table" and num(a.quest), type(a) == "table" and str(a.title)
        if q and title and not seen[q] then
            local head = title:match("^(.-)%s*:") or title
            if (#title >= 6 and low:find(title:lower(), 1, true)) or (#head >= 6 and low:find(head:lower(), 1, true)) then
                seen[q] = true
                qs[#qs + 1] = q
            end
        end
    end
    -- Every quest it is tied to must be gone; one still open keeps the train.
    local first1, why1
    for _, q in ipairs(qs) do
        local why
        if P.Env.questSkipped(q) == true then why = "skipped"
        elseif P.Env.questReal(q) == true then why = "handed in" end
        if not why then return nil end
        first1, why1 = first1 or q, why1 or why
    end
    if first1 then
        local k = "gone|" .. tostring(guide.id) .. "|" .. tostring(index)
        if not usedSaid[k] then
            usedSaid[k] = true
            log("Info", "step %d: the %s training is for quest %d, which is %s: it does not hold the step",
                index, tostring(goal.skill or goal.spell or "class"), first1, why1)
        end
    end
    return first1, why1
end
P._trainGone = trainGone

-- Evidence: one kill of npc `npcId`. Counts toward quest-less kill goals of the
-- live step; latches the goal when its count is reached.
function P.NoteKill(npcId)
    local guide = P.RawGuide()
    local live = call("GetLiveStep")
    if not (guide and type(live) == "number" and num(npcId)) then return end
    local st = guide.steps[live]
    if type(st) ~= "table" or type(st.goals) ~= "table" then return end
    for gi, goal in ipairs(st.goals) do
        if type(goal) == "table" and goal.t == "kill" and isFree(goal) and goal.npc == npcId then
            local k = gkey(guide.id, live, gi)
            tally[k] = (tally[k] or 0) + 1
            if tally[k] >= (num(goal.count) or 1) then latched[k] = true end
        end
    end
end

-- === DIRECTIVE BUILDERS ==================================================
local D = {} -- verb -> function(ctx, goal) appends to ctx.ds

local function add(ctx, d)
    ctx.ds[#ctx.ds + 1] = d
    ctx.kinds[d.kind] = (ctx.kinds[d.kind] or 0) + 1
    return d
end
local function addGoto(ctx, goal, radius)
    local wx, wy, why = convert(goal)
    if wx then
        return add(ctx, { kind = "goto", wx = wx, wy = wy, mapX = num(goal.x), mapY = num(goal.y),
            zone = num(goal.map), radius = num(goal.r) or radius or 8 })
    end
    if num(goal.map) and why then
        ctx.unknown = ctx.unknown or {}
        ctx.unknown["coords"] = (ctx.unknown["coords"] or 0) + 1
    end
    return nil
end
-- === A GIVER WHO WALKS A ROUND: HIS SPOTS ARE POINTS TOO (2026-12-01) ======
-- Mulgore step 35, Morin Cloudstalker (749): "walks around here: look inside the
-- circle on the map", his round in the goal's spotsPacked. Only the goal's own
-- x/y became a goto, so the engine's giver sweep (QuestEngine:_routeGiverSweep,
-- which needs two or more of the step's points) had one, and the bot stood on
-- his spawn point for 20+ minutes while he walked his round. Each spot is added
-- as a goto AFTER the goal's own, tagged `patrol` and with NO radius: the
-- route's walk still aims at the first goto, and a lead-in (the run of radius
-- gotos before a later goal's goto) is broken by them, never extended.
local function addPatrol(ctx, goal)
    if not (num(goal.npc) and (goal.spots or goal.spotsPacked)) then return end
    local spots = decodeSpots(goal)
    for _, s in ipairs(spots or {}) do
        add(ctx, { kind = "goto", wx = s.wx, wy = s.wy, zone = num(goal.map), patrol = true })
    end
end
P._addPatrol = addPatrol

-- === NAMES IN THE CLIENT'S LANGUAGE (issue #65) ==========================
-- The guide names NPCs and objects in English; the client shows them in its
-- own language (deDE: npc 3649 "Thundris Windweaver" is "Thundris Windwirker"),
-- and the engine finds an NPC in the object manager BY NAME -- so on a German
-- client the giver was never found and the accept stood still. The addon's own
-- Names.Npc / Names.Object (id -> the client's name, nil on an English client
-- or an unknown id) comes FIRST; the English name stays as a second name.
-- A missing or throwing Names is a question: the English name alone, as before.
local function locName(kind, id)
    if not num(id) then return nil end
    local t = ps()
    local N = t and t.Names
    local f = type(N) == "table" and N[kind] or nil
    if type(f) ~= "function" then return nil end
    local ok, n = pcall(f, id)
    if ok then return str(n) end
    return nil
end
P._locName = locName
-- { localised, english } without duplicates, or nil.
local function locNames(kind, id, english)
    local l, e = locName(kind, id), str(english)
    if l and e and l ~= e then return { l, e } end
    if l or e then return { l or e } end
    return nil
end
local function addTarget(ctx, name, id, isObject)
    local names = locNames(isObject and "Object" or "Npc", id, name)
    if not names then return end
    add(ctx, { kind = "target", names = names, ids = id and { id } or nil })
end
local function ids1(v) return num(v) and { v } or nil end

D.accept = function(ctx, g)
    local q = num(g.quest)
    if not q then return end
    local isItem = num(g.item) and not num(g.npc) and not num(g.object)
    if isItem then
        add(ctx, { kind = "collect", itemId = g.item, itemName = str(g.itemName), qty = 1, optional = true })
        add(ctx, { kind = "use", itemId = g.item, itemIds = ids1(g.item) })
        ctx.text = (ctx.text or "") .. " Use it to accept the quest."
    end
    addTarget(ctx, g.npcName or g.objName, g.npc or g.object, not num(g.npc) and num(g.object) ~= nil)
    add(ctx, { kind = "accept", questId = q, title = str(g.title), npcId = num(g.npc),
        objectId = num(g.object), itemId = isItem and g.item or nil, pre = g.pre, closedBy = g.closedBy,
        minLevel = num(g.minLevel), escort = g.escort and true or nil,
        optional = g.optional and true or nil, profName = str(g.profName) })
    if g.object then ctx.objects[#ctx.objects + 1] = str(g.objName) end
    addGoto(ctx, g)
    addPatrol(ctx, g)
end

D.turnin = function(ctx, g)
    local q = num(g.quest)
    if not q then return end
    addTarget(ctx, g.npcName or g.objName, g.npc or g.object, not num(g.npc) and num(g.object) ~= nil)
    local choices
    if type(g.rewards) == "table" and type(g.rewards.choices) == "table" then
        choices = {}
        for _, c in ipairs(g.rewards.choices) do
            local id = type(c) == "table" and num(c.item) or num(c)
            if id then choices[#choices + 1] = id end
        end
    end
    add(ctx, { kind = "turnin", questId = q, title = str(g.title), npcId = num(g.npc),
        objectId = num(g.object), rewardChoices = choices, direct = g.direct and true or nil })
    if g.object then ctx.objects[#ctx.objects + 1] = str(g.objName) end
    addGoto(ctx, g)
    addPatrol(ctx, g)
end

-- === A "HEAL N <UNIT>" OBJECTIVE IS A CAST ON THAT FRIENDLY UNIT (2026-11-21) ===
-- The Undead paladin's Rediscovering the Light (90902, Polestar_Guides_Horde
-- Guides.lua:760 / :22188): a `complete` goal whose objective text is "Heal 5
-- Injured Deathguard", no target, the spell only in a note ("Heal 5 {npc:259377}
-- with {spell:635}" on the goal, "... Heal five of them with {spell:635}." on the
-- step). Nothing built a cast plan, so the work arm hunted the next step's mobs.
-- The plan is QuestCast's castOn shape { units = { names }, spells = { names } }
-- (names, no rank: QuestCast resolves each to the best known rank). Spell: the
-- goal note's {spell:N}, else the step note's, else "with <Spell>" in the words,
-- else the class's basic heal; a class with none gets no plan. Pure.
P.CLASS_HEAL = { PALADIN = "Holy Light", PRIEST = "Lesser Heal", DRUID = "Healing Touch", SHAMAN = "Healing Wave" }
local function trimPunct(s) return (s:gsub("^%s+", ""):gsub("[%s%.!,;:]+$", "")) end
-- ...AND "HEAL AND FORTIFY <UNIT>" (5648 Garments of Spirituality, troll priest,
-- 2026-11-22): a KILL goal (npc 12430, target "Grunt Kor'ja") whose text is the
-- heal, the spells in the step note's plain words -- "Cast Lesser Heal (Rank 2)
-- on her first, then Power Word: Fortitude." The unit is the goal's own target
-- when it names one; the spells are every {spell:N} token in order, else the
-- "Cast A ..., then B" words (ranks stripped), else "with <Spell>", else the
-- class's heal (and, for "and fortify", its fortify buff).
P.CLASS_FORTIFY = { PRIEST = "Power Word: Fortitude" }
local function castWords(n)
    local s = n:match("[Cc]ast%s+(.-)[%.!]%s") or n:match("[Cc]ast%s+(.-)[%.!]?%s*$")
    if not s then return nil end
    s = s:gsub("%s*%([Rr]ank%s*%d+%)", "")
    local out = {}
    s = s:gsub(",?%s+and then%s+", "|"):gsub(",?%s+then%s+", "|"):gsub(",%s+and%s+", "|")
    for part in (s .. "|"):gmatch("(.-)|") do
        part = trimPunct((part:gsub("%s+on%s+.*$", ""):gsub("%s+first$", "")))
        if part:match("^%u") and not part:find("#", 1, true) then out[#out + 1] = part end
    end
    return #out > 0 and out or nil
end
function P.HealPlan(ctx, g)
    if type(g) ~= "table" then return nil end
    local names = type(ctx) == "table" and ctx.names or nil
    local text = type(g.objs) == "table" and type(g.objs[1]) == "table" and str(g.objs[1].text) or nil
    text = text or str(g.text)
    text = text and expand(text, names)
    if not text then return nil end
    local unit = text:match("^[Hh]eal%s+%d+%s+(.+)$")
    local fortify = false
    if not unit then
        local verb, u2 = text:match("^[Hh]eal and (%a+)%s+(.+)$")
        if verb then unit, fortify = u2, verb:lower() == "fortify" end
    end
    -- A kill goal names its unit itself ("Grunt Kor'ja"): that, not the prose.
    -- The bare "Heal <words>" form only with such a target (the words alone
    -- can be a place: "Heal the injured druids in the Nightfang Den").
    local target = str(g.target) or str(g.npcName)
    if not unit and target then unit = text:match("^[Hh]eal%s+(.+)$") end
    if unit and target then unit = target end
    unit = unit and trimPunct((unit:gsub("^the%s+", "")))
    if not unit or unit == "" then return nil end
    local notes = { str(g.note), type(ctx) == "table" and ctx.stepNote or nil }
    -- The unit in the client's language first (#65): the note's {npc:N} naming
    -- it, or the kill goal's own npc id.
    local units
    if num(g.npc) and target then units = locNames("Npc", g.npc, unit) end
    for i = 1, 2 do
        local n = notes[i]
        if n and not units then
            for id in n:gmatch("{npc:(%d+)}") do
                local nm = type(names) == "table" and names["npc:" .. id]
                if type(nm) == "string" and nm:lower() == unit:lower() then
                    units = locNames("Npc", tonumber(id), unit)
                    break
                end
            end
        end
    end
    units = units or { unit }
    local spells
    for i = 1, 2 do
        local n = notes[i]
        if n and not spells then
            local seen = {}
            for id in n:gmatch("{spell:(%d+)}") do
                local nm = type(names) == "table" and names["spell:" .. id]
                if type(nm) == "string" and nm ~= "" and not seen[nm] then
                    seen[nm] = true
                    spells = spells or {}
                    spells[#spells + 1] = nm
                end
            end
        end
    end
    for i = 1, 2 do
        local n = notes[i] and expand(notes[i], names)
        if n and not spells then spells = castWords(n) end
    end
    for i = 1, 2 do
        local n = notes[i] and expand(notes[i], names)
        if n and not spells then
            local w = n:match("with%s+(%u[%a' :]-)%s*[%.!,;]") or n:match("with%s+(%u[%a' :]-)%s*$")
            if w and not w:find("#", 1, true) then spells = { trimPunct(w) } end
        end
    end
    if not spells then
        local cls
        pcall(function() cls = P.Env.class() end)
        local h = type(cls) == "string" and P.CLASS_HEAL[cls] or nil
        if h then
            spells = { h }
            local f = fortify and P.CLASS_FORTIFY[cls] or nil
            if f then spells[2] = f end
        end
    end
    if not spells or #spells == 0 then return nil end
    return { units = units, spells = spells }
end

-- "Speak with the Great Bear Spirit" (Droid, 5929, 2026-11-22) -> "Great Bear
-- Spirit", or nil. Pure. The engine talks to it only when the quest has no real
-- objective (QuestEngine:_routeSpeakWith).
function P.SpeakWithName(text)
    if type(text) ~= "string" then return nil end
    local n = text:match("^%s*[Ss]peak with%s+(.-)[%.!]?%s*$") or text:match("^%s*[Tt]alk to%s+(.-)[%.!]?%s*$")
    if not n then return nil end
    n = trimPunct((n:gsub("^[Tt]he%s+", "")))
    if n == "" or n:find("[#{|]") then return nil end
    return n
end

D.complete = function(ctx, g)
    local q = num(g.quest)
    if q then
        -- An ESCORT goal names its NPC only in the objective text ("Escort
        -- Pal'juh out of Kolkar Crag."); the accept goal of the same step has
        -- it as npcName (NormaliseStep fills that in when this finds nothing).
        local en
        if g.escort and type(g.objs) == "table" and type(g.objs[1]) == "table" then
            local t = str(g.objs[1].text)
            en = t and (t:match("^[Ee]scort%s+(.-)%s+out of") or t:match("^[Ee]scort%s+(.-)%s+to ")
                or t:match("^[Ee]scort%s+(.-)%s+back") or t:match("^[Ee]scort%s+(.-)%s+from ")
                or t:match("^[Ee]scort%s+(.-)[%.!]?$"))
        end
        add(ctx, { kind = "complete", questId = q, title = str(g.title), escort = g.escort and true or nil,
            escortNames = en and en ~= "" and { en } or nil, castOn = P.HealPlan(ctx, g),
            speakWith = P.SpeakWithName(expand(str(g.note), ctx.names) or expand(str(g.text), ctx.names)) })
    end
    if num(g.startItem) then add(ctx, { kind = "use", itemId = g.startItem, itemIds = ids1(g.startItem) }) end
    addGoto(ctx, g)
end

local function spotAreas(ctx, g)
    local sp = decodeSpots(g)
    if sp then
        ctx.spots = ctx.spots or {}
        for _, s in ipairs(sp) do ctx.spots[#ctx.spots + 1] = s end
    end
    return sp
end

-- === THE NEXT SPAWN SPOT WHEN THIS ONE IS STRUGGLING (owner, 2026-11-22) ===========
-- "there are 26 locations that shiny junk spawns. Polestar had a button to show you the
-- next spot, if we are struggling to get one at the current spot, move to the next?"
-- (War, 99143 Bottles and Baubles, 0/6 Shiny Junk: the goal's first spot is ringed by a
-- camp of 13 murlocs.) Polestar's own: a goal's `spots` are the places its target spawns;
-- Engine.CycleSpot(step, goal[, index]) moves its arrow to the nearest spot not visited
-- lately, Engine.SpotIndexOf(goal) reads the one it points at (Engine.lua ~15542-15586).
-- Ours, for a kill / collect / interact goal with two or more spots: the goal's goto is
-- its CURRENT spot (at first the goal's own point, as before). Struggling there moves it:
--   * NoteStruggle(i, why, x, y): the quest engine's pack refusal ("passing it over") at
--     once, or SPOTS.DEATHS deaths, within NEAR_YD of the current spot;
--   * no progress on the goal's objective for IDLE_SECS while within NEAR_YD of it.
-- Moving on leaves the current spot AND every spot within LEAVE_YD of it (the same camp),
-- and takes the nearest spot not left; with every spot left, the one left longest ago --
-- so all are cycled through, bounded, and the camp comes back last. LeftAreas(i) lists
-- the left spots (FORGET_SECS) so the object picker can pass their objects over. The
-- arrow follows (CycleSpot, out of combat). A goal is never skipped: only WHERE it is
-- worked changes.
P.SPOTS = { NEAR_YD = 40, LEAVE_YD = 35, DEATHS = 2, IDLE_SECS = 240, FORGET_SECS = 900 }
local SPOT_VERBS = { kill = true, collect = true, interact = true }
local spotSt = {}           -- gkey -> { k, left = { [k] = t }, deaths, sig, since }
local spotCache = setmetatable({}, { __mode = "k" })
function P._ResetSpots() spotSt = {}; spotCache = setmetatable({}, { __mode = "k" }) end
local function spotsOf(goal)
    if type(goal) ~= "table" or not SPOT_VERBS[goal.t] then return nil end
    local c = spotCache[goal]
    if c ~= nil then return c or nil end
    local sp = decodeSpots(goal)
    if not sp or #sp < 2 then spotCache[goal] = false; return nil end
    spotCache[goal] = sp
    return sp
end
local function d2(ax, ay, bx, by) return (ax - bx) ^ 2 + (ay - by) ^ 2 end
local function spotState(gid, i, gi, goal, sp)
    local k = gkey(gid, i, gi)
    local st = spotSt[k]
    if st then return st end
    -- At first: the spot nearest the goal's own point (its first spot, as before).
    local best, bd = 1, nil
    local gx, gy = convert(goal)
    if gx then
        for n, s in ipairs(sp) do
            local d = d2(s.wx, s.wy, gx, gy)
            if not bd or d < bd then best, bd = n, d end
        end
    end
    st = { k = best, left = {}, deaths = 0 }
    spotSt[k] = st
    return st
end
-- The step's goals with spots: { gi, goal, sp, st } for every goal of step i.
local function spotGoals(i)
    local g = P.RawGuide()
    local raw = g and type(g.steps) == "table" and g.steps[i]
    local out = {}
    if type(raw) ~= "table" or type(raw.goals) ~= "table" then return out, g end
    for gi, goal in ipairs(raw.goals) do
        local sp = spotsOf(goal)
        if sp then out[#out + 1] = { gi = gi, goal = goal, sp = sp, st = spotState(g.id, i, gi, goal, sp) } end
    end
    return out, g
end
local function moveSpot(i, e, why)
    local now, sp, st = P.Env.now(), e.sp, e.st
    local cur = sp[st.k]
    local r2 = P.SPOTS.LEAVE_YD ^ 2
    for n, s in ipairs(sp) do
        if n == st.k or (cur and d2(s.wx, s.wy, cur.wx, cur.wy) <= r2) then st.left[n] = now end
    end
    local px, py = P.Env.playerPos()
    px, py = px or (cur and cur.wx), py or (cur and cur.wy)
    local best, bd, oldest, ot
    for n, s in ipairs(sp) do
        local t = st.left[n]
        local d = px and d2(s.wx, s.wy, px, py) or n
        if not t or (now - t) >= P.SPOTS.FORGET_SECS then
            if not bd or d < bd then best, bd = n, d end
        elseif n ~= st.k and (not ot or t < ot or (t == ot and d < oldest.d)) then
            oldest, ot = { n = n, d = d }, t
        end
    end
    local was = st.k
    st.k = best or (oldest and oldest.n) or st.k
    st.deaths, st.sig, st.since = 0, nil, nil
    if st.k == was then return false end
    local s = sp[st.k]
    log("Info", "step %d: struggling at spot %d of %d (%s); moving on to the next spot, %d, %.0f yd away",
        i, was, #sp, tostring(why), st.k, px and math.sqrt(d2(s.wx, s.wy, px, py)) or 0)
    -- The arrow follows (Polestar's own "next spot", Engine.CycleSpot), out of combat.
    if P.Env.combat() == false then call("CycleSpot", i, e.gi, st.k) end
    return true
end
-- The quest engine reports trouble at (x, y) while working step i. true when a spot moved.
function P.NoteStruggle(i, why, x, y)
    if type(i) ~= "number" or not (num(x) and num(y)) then return false end
    local near2 = P.SPOTS.NEAR_YD ^ 2
    for _, e in ipairs((spotGoals(i))) do
        local cur = e.sp[e.st.k]
        if cur and d2(cur.wx, cur.wy, x, y) <= near2 then
            if why == "death" then
                e.st.deaths = (e.st.deaths or 0) + 1
                if e.st.deaths >= P.SPOTS.DEATHS then
                    return moveSpot(i, e, ("%d deaths there"):format(e.st.deaths))
                end
                return false
            end
            return moveSpot(i, e, why)
        end
    end
    return false
end
-- The spots of step i left lately, as { x, y, r } circles (r = LEAVE_YD), or nil.
function P.LeftAreas(i)
    if type(i) ~= "number" then return nil end
    local now, out = P.Env.now(), {}
    local r2 = P.SPOTS.LEAVE_YD ^ 2
    for _, e in ipairs((spotGoals(i))) do
        local cur = e.sp[e.st.k]
        for n, t in pairs(e.st.left) do
            local s = e.sp[n]
            -- Not one in the current spot's own camp: the camp back in turn is worked.
            if s and n ~= e.st.k and (now - t) < P.SPOTS.FORGET_SECS
                and not (cur and d2(s.wx, s.wy, cur.wx, cur.wy) <= r2) then
                out[#out + 1] = { x = s.wx, y = s.wy, r = P.SPOTS.LEAVE_YD }
            end
        end
    end
    return #out > 0 and out or nil
end
-- Point goal gi's goto directive (built in ds[n0+1..]) at its current spot.
local function applySpot(ctx, n0, gid, i, gi, goal)
    local sp = spotsOf(goal)
    if not sp then return end
    local st = spotState(gid, i, gi, goal, sp)
    local s = sp[st.k]
    if not s then return end
    for k = n0 + 1, #ctx.ds do
        local d = ctx.ds[k]
        if d.kind == "goto" then
            d.wx, d.wy = s.wx, s.wy
            d.spot = { k = st.k, n = #sp, gi = gi }
            return
        end
    end
end
-- (c) No progress while at the current spot for IDLE_SECS: move on.
local function spotWatch(step, w)
    local i = type(step) == "table" and tonumber(step.index) or nil
    if not i then return end
    local px, py = P.Env.playerPos()
    if not px then return end
    local near2, now = P.SPOTS.NEAR_YD ^ 2, P.Env.now()
    for _, e in ipairs((spotGoals(i))) do
        local cur, st = e.sp[e.st.k], e.st
        if cur and d2(cur.wx, cur.wy, px, py) <= near2 then
            local sig = P.Env.objCount(num(e.goal.quest), num(e.goal.oi))
            if sig == nil and num(e.goal.item) and type(w) == "table" and type(w.itemCount) == "function" then
                local ok, n = pcall(w.itemCount, e.goal.item)
                sig = ok and type(n) == "number" and n or nil
            end
            if sig ~= nil then
                if st.sig ~= sig or not st.since then
                    st.sig, st.since = sig, now
                elseif (now - st.since) >= P.SPOTS.IDLE_SECS then
                    moveSpot(i, e, ("no progress in %d s"):format(math.floor(now - st.since)))
                end
            end
        else
            st.since = nil
        end
    end
end
P._spotWatch = spotWatch

-- The hunter's taming quests (Thotar, Razor Hill): the kill goal's text is the
-- Taming Rod's spell ({spell:19681} Tame Dire Mottled Boar, 19682 Surf Crawler,
-- 19683 Armored Scorpid). The objective is a TAME with the rod, never a kill.
-- Value = the rod's item id when known (only the first, measured live: 15917);
-- the engine finds the rod by name + its use spell naming the beast (_rodFor).
P.TAME_SPELLS = { [19681] = 15917, [19682] = true, [19683] = true }

D.kill = function(ctx, g)
    if g.group and P.GROUP_SKIP[g.group.kind] then ctx.dungeon = ctx.dungeon or tostring(g.group.kind); return end
    local q = num(g.quest)
    local name = str(g.target) or str(g.npcName)
    if not num(g.npc) and not name then return end -- PvP honor: nothing to target
    -- A FRIENDLY CAST DRESSED AS A KILL ("Heal and fortify Grunt Kor'ja", 5648):
    -- the cast plan, never a mob to fight. See P.HealPlan.
    if q then
        local plan = P.HealPlan(ctx, g)
        if plan then
            add(ctx, { kind = "complete", questId = q, objective = num(g.oi), title = str(g.title), castOn = plan })
            addGoto(ctx, g)
            return
        end
    end
    if q then add(ctx, { kind = "complete", questId = q, objective = num(g.oi), title = str(g.title) }) end
    local sp = spotAreas(ctx, g)
    local mobNames = locNames("Npc", g.npc, name)   -- the client's name first (#65)
    add(ctx, { kind = "mob", names = mobNames, ids = ids1(g.npc),
        count = num(g.count), lvl = num(g.lvl), spots = sp, spread = g.spread and true or nil,
        free = (not q) or nil })
    local sid = type(g.text) == "string" and tonumber(g.text:match("^%s*{spell:(%d+)}%s*$")) or nil
    if q and name and sid and P.TAME_SPELLS[sid] then
        add(ctx, { kind = "tame", names = mobNames or { name }, ids = ids1(g.npc), spellId = sid, questId = q,
            itemId = type(P.TAME_SPELLS[sid]) == "number" and P.TAME_SPELLS[sid] or nil,
            itemName = "Taming Rod", spots = sp })
    end
    addGoto(ctx, g)
end

D.collect = function(ctx, g)
    if g.group and P.GROUP_SKIP[g.group.kind] then ctx.dungeon = ctx.dungeon or tostring(g.group.kind); return end
    local q = num(g.quest)
    local item = num(g.item)
    if not item then return end
    if type(g.note) == "string" and g.note:lower():find("auction", 1, true) then
        ctx.ah = true
        ctx.text = (ctx.text or "") .. " " .. g.note
    end
    if q and num(g.oi) then add(ctx, { kind = "complete", questId = q, objective = g.oi, title = str(g.title) }) end
    add(ctx, { kind = "collect", itemId = item, itemName = str(g.itemName), qty = num(g.count) or 1,
        questId = q, optional = g.optional and true or nil,
        fromObject = g.fromKind == "object" and str(g.from) or nil,
        fromObjectId = g.fromKind == "object" and num(g.fromId) or nil })
    local names
    if type(g.fromNpcs) == "table" then
        names, ctx._fromIds = {}, {}
        for _, f in ipairs(g.fromNpcs) do
            if type(f) == "table" then
                local ln = locName("Npc", f.npc)   -- the client's name first (#65)
                if ln and ln ~= f.npcName then names[#names + 1] = ln end
                if str(f.npcName) then names[#names + 1] = f.npcName end
                if num(f.npc) then ctx._fromIds[#ctx._fromIds + 1] = f.npc end
            end
        end
        if #names == 0 then names = nil end
    elseif g.fromKind == "object" and str(g.from) then
        ctx.lootNames = ctx.lootNames or {}
        ctx.lootNames[#ctx.lootNames + 1] = g.from
    elseif str(g.from) then
        names = { g.from }
    end
    if names or ctx._fromIds then
        add(ctx, { kind = "mob", names = names, ids = ctx._fromIds, spots = spotAreas(ctx, g), spread = g.spread and true or nil })
        ctx._fromIds = nil
    end
    addGoto(ctx, g)
end

-- The spell a goal's own words cast ("Cast Read Leyline at the Ley Line", Mag,
-- 92597, 2026-11-22), ranks stripped, or nil. Pure. The engine casts it at the
-- goal's point when the character knows it (QuestEngine:_routeCastAt).
function P.GoalCastName(text)
    if type(text) ~= "string" then return nil end
    local s = text:match("^%s*[Cc]ast%s+(.-)%s+at%s+") or text:match("^%s*[Cc]ast%s+(.-)%s+on%s+")
        or text:match("^%s*[Cc]ast%s+(.-)[%.!]?%s*$")
    if not s then return nil end
    s = trimPunct((s:gsub("%s*%([Rr]ank%s*%d+%)", "")))
    if s == "" or s:find("[{#|]") then return nil end
    return s
end

D.interact = function(ctx, g)
    local q = num(g.quest)
    if q then add(ctx, { kind = "complete", questId = q, objective = num(g.oi),
        castName = P.GoalCastName(expand(str(g.text), ctx.names)) }) end
    if str(g.objName) then ctx.lootNames = ctx.lootNames or {}; ctx.lootNames[#ctx.lootNames + 1] = g.objName end
    addGoto(ctx, g)
end

-- === THE UNIT A USE IS FOR, WHEN THE GOAL ONLY SAYS IT IN ITS NOTE (2026-12-01) ===
-- Mulgore step 40, Kyle's Gone Missing (99411): "Kyle the Frenzied runs around the
-- village: give him the Tender Strider Meat" -- a use goal with no npc / target, so
-- the route pressed the item with nothing targeted ("You have no target", every
-- 5 s for 12 minutes). The quest's credit NPC from the game-file claims (kn) names
-- him; it is taken only when there is exactly one and the note says its first word.
function P._useUnit(q, note)
    if not (num(q) and type(note) == "string") then return nil end
    local id, nm
    pcall(function()
        local QC = AA.QuestClaims
        local rec = QC and QC.Get and QC:Get(q)
        local kn = rec and rec.kn
        if type(kn) ~= "table" or #kn ~= 1 then return end
        id = num(kn[1])
        local NS = AA.NpcSpawnClaims
        local r = id and NS and NS.Get and NS:Get(id)
        nm = type(r) == "table" and r[1] and str(r[1].n) or nil
    end)
    if not nm then return nil end
    local first = nm:match("^(%S+)")
    if not (first and note:lower():find(first:lower(), 1, true)) then return nil end
    return nm, id
end

D.use = function(ctx, g)
    local q = num(g.quest)
    local item = num(g.item)
    if q then add(ctx, { kind = "complete", questId = q, objective = num(g.oi) }) end
    if q and item and not (num(g.npc) or g.target or g.npcName) then
        local nm, id = P._useUnit(q, str(g.note))
        if nm then addTarget(ctx, nm, id) end
    end
    -- `free`: no quest to work -- the use is the goal itself (P.FreeUse).
    if item then add(ctx, { kind = "use", itemId = item, itemIds = ids1(item), free = (not q) or nil,
        note = str(g.note) }) end
    if str(g.note) then ctx.text = (ctx.text or "") .. " " .. g.note end
    addGoto(ctx, g)
end

-- A QUEST-LESS TALK IS A CONVERSATION TO HAVE (2026-11-22, Pal, Deathknell step 10,
-- "Offer aid to the Frightened Paladin"): Polestar ticks it only on the player's act
-- at that NPC -- a gossip option picked (Engine.lua Own.talkAct, hooked on
-- C_GossipInfo.SelectOption / SelectOptionByIndex) -- never on the window opening
-- (#741). With only a target and a goto the route walked there, answered done and
-- never spoke; our own free-goal timeout then let the goal go while Polestar's live
-- step stayed on it. A gossip directive in RXP's `.skipgossip` shape (no args:
-- option 1) makes the route open the NPC and press it (QuestEngine:_routeInteract).
-- A talk WITH a quest is the quest's objective and keeps its own path.
D.talk = function(ctx, g)
    local q = num(g.quest)
    if q then add(ctx, { kind = "complete", questId = q, objective = num(g.oi) }) end
    if not q and num(g.npc) then add(ctx, { kind = "gossip", gossip = "skipgossip", npcId = nil }) end
    addTarget(ctx, g.npcName, g.npc)
    addGoto(ctx, g)
end

D["goto"] = function(ctx, g) addGoto(ctx, g, 8) end
D.explore = function(ctx, g)
    local d = addGoto(ctx, g, 30)
    if d then d.explore = true; d.radius = num(g.r) or 30 end
end
D.enter = function(ctx, g)
    if num(g.map) then add(ctx, { kind = "zone", map = g.map, text = str(g.text) }) end
end

local function serviceGoto(ctx, g)
    -- candidates list -> nearest valid; else the goal's own point
    local c, wx, wy = P.PickCandidate(g.candidates)
    if c then
        addTarget(ctx, c.npcName, c.npc)
        if wx then add(ctx, { kind = "goto", wx = wx, wy = wy, zone = num(c.map), radius = 8 }) end
        return c
    end
    addTarget(ctx, g.npcName, g.npc)
    addGoto(ctx, g)
    return nil
end

D.train = function(ctx, g)
    local text
    if g.class then text = "Train your class spells"
    elseif str(g.skill) then text = "Train [" .. g.skill .. "]"
    else text = str(g.note) or "Train" end
    local c = serviceGoto(ctx, g)
    -- A PROFESSION goal carries its skill, not a spell id: the skill name is the
    -- directive's title so AA.Trainer matches it by name (2026-11-08, Cook Torka's
    -- "Train Cooking" reached the trainer with no name at all).
    add(ctx, { kind = "train", spellId = num(g.spell), text = text, rank = num(g.rank),
        title = (not g.class) and str(g.skill) or nil,
        npcId = c and num(c.npc) or num(g.npc), textOnly = false, reverse = false })
end
D.learn = function(ctx, g)
    if num(g.item) then
        add(ctx, { kind = "use", itemId = g.item, itemIds = ids1(g.item) })
        ctx.text = (ctx.text or "") .. " Learn it from the recipe in your bags."
        return
    end
    local c = serviceGoto(ctx, g)
    add(ctx, { kind = "train", spellId = num(g.spell), text = "Learn the recipe",
        npcId = c and num(c.npc) or num(g.npc), textOnly = false, reverse = false })
end
D.craft = function(ctx, g)
    if not num(g.spell) then return end
    add(ctx, { kind = "usespell", spellIds = { g.spell }, spellId = g.spell })
    if type(g.reagents) == "table" then
        local ids = {}
        for _, r in ipairs(g.reagents) do if type(r) == "table" and num(r.item) then ids[#ids + 1] = r.item end end
        if #ids > 0 then add(ctx, { kind = "gate", gate = "itemcount", ids = ids, op = -1, total = 1 }) end
    end
    if num(g.item) then
        add(ctx, { kind = "collect", itemId = g.item, itemName = str(g.itemName), qty = num(g.count) or 1 })
    end
end
D.skill = function(ctx, g)
    if str(g.skill) and num(g.level) then
        add(ctx, { kind = "gate", gate = "skill", skill = g.skill:lower(), level = g.level })
    end
end

local function buyLike(ctx, g, withItem)
    if withItem then ctx.buy = true end
    local c = serviceGoto(ctx, g)
    local npc = c and num(c.npc) or num(g.npc)
    add(ctx, { kind = "vendor", npcId = npc })
    if withItem and num(g.item) then
        add(ctx, { kind = "collect", itemId = g.item, itemName = str(g.itemName), qty = num(g.count) or 1 })
    end
end
D.buy = function(ctx, g) buyLike(ctx, g, true) end
D.vendor = function(ctx, g) buyLike(ctx, g, false) end

D.sethome = function(ctx, g)
    addTarget(ctx, g.npcName, g.npc)
    if num(g.area) then add(ctx, { kind = "bindlocation", areaId = g.area, areaName = str(g.location), reverse = false })
    else add(ctx, { kind = "sethome" }) end
    addGoto(ctx, g)
end
D.hearth = function(ctx, g) add(ctx, { kind = "hearth", text = str(g.note) }) end
D.getfp = function(ctx, g)
    addTarget(ctx, g.npcName, g.npc)
    add(ctx, { kind = "flightpoint", node = num(g.node), location = str(g.location), npcId = num(g.npc) })
    addGoto(ctx, g)
end
D.fly = function(ctx, g)
    -- No coordinates: resolving the node to a flight master needs our taxi data
    -- (not wired); the node/location ride along for the engine.
    add(ctx, { kind = "fly", location = str(g.location), node = num(g.node), area = num(g.area) })
end
D.level = function(ctx, g)
    if num(g.level) then add(ctx, { kind = "gate", gate = "xp", level = g.level, xp = num(g.frac) or 0 }) end
end
D.money = function(ctx, g)
    if num(g.money) then add(ctx, { kind = "gate", gate = "money", money = g.money, greaterThan = true }) end
end
D.rep = function(ctx, g)
    if num(g.faction) and num(g.standing) then
        add(ctx, { kind = "repgoal", faction = g.faction, standing = g.standing, repValue = 0, operator = true })
    end
end
D.die = function(ctx, g)
    add(ctx, { kind = "deathskip" })
    addGoto(ctx, g)
end
D.task = function(ctx, g)
    add(ctx, { kind = "manual", text = str(g.text) or str(g.note) or "task" })
end
D.note = function(ctx, g) end -- informational, never blocks
-- Verbs with no machine reading: named, not silently dropped.
D.wait = function(ctx) ctx.unknown = ctx.unknown or {}; ctx.unknown.wait = (ctx.unknown.wait or 0) + 1 end
D.achieve = function(ctx) ctx.unknown = ctx.unknown or {}; ctx.unknown.achieve = (ctx.unknown.achieve or 0) + 1 end

local noted = {}
local function noteUnknown(guideId, tag)
    local k = tostring(guideId) .. "|" .. tag
    if noted[k] then return end
    noted[k] = true
    log("Warn", "guide step uses '%s', which is not supported; the step is skipped", tag)
end

-- === STEP NORMALISER =====================================================
local function describe(g, names)
    local t = g.t
    local what = str(g.title) or str(g.target) or str(g.itemName) or str(g.npcName) or str(g.objName)
        or str(g.text) or str(g.location) or str(g.skill)
    what = expand(what, names)
    return what and ((t or "?") .. ": " .. what) or tostring(t)
end

-- THE GOAL GROUP POLESTAR IS ON (its "focus"): the window shows one person's
-- tasks at a time, in authored order, and lists the rest as "Then:". Polestar's
-- own focus is the first group with a blocking goal still open; ours is the same
-- but a goal WE latched (a quest-less task no signal ever completes) no longer
-- holds the group, so a latched goal cannot wedge the groups behind it. Returns
-- a set of goal indexes, or nil when the view carries no groups (unreadable:
-- nil is a question, the whole step is kept).
local function focusSet(view, goals, gid, index, guide)
    local groups = type(view) == "table" and type(view.groups) == "table" and view.groups or nil
    local vgoals = type(view) == "table" and type(view.goals) == "table" and view.goals or nil
    if not (groups and vgoals) then return nil end
    for k = 1, #groups do
        local grp = groups[k]
        local list = type(grp) == "table" and type(grp.goals) == "table" and grp.goals or nil
        if not list then return nil end
        for _, gi in ipairs(list) do
            local raw, vg = goals[gi], vgoals[gi]
            local st = type(vg) == "table" and vg.status or nil
            if type(raw) == "table" and (st == "active" or st == "pending") and isBlocking(raw)
                and not latched[gkey(gid, index, gi)] and not realDone(raw) and not givenUp(raw)
                and not usedUp(raw, guide, index, gi) and not trainGone(raw, guide, index) and not waits(raw, index) then
                local set = {}
                for _, g2 in ipairs(list) do set[g2] = true end
                return set, k
            end
        end
    end
    return nil
end
P._focusSet = focusSet

-- Is this goal (of raw step `raw`) a CLASS quest's work: restricted by its own
-- or its step's `only.classes` to a handful of classes (the class-wide
-- "train" lists run to six or more and are not quests), and neither optional
-- nor a group/elite task? Such a directive carries `classOnly = true`; the
-- quest engine's class priority (QuestEngine:_classPriorityStep) treats every
-- quest that has one as a class quest. Pure.
local CLASS_ONLY_MAX = 4
local function narrowClasses(only)
    local c = type(only) == "table" and only.classes
    return type(c) == "table" and #c >= 1 and #c <= CLASS_ONLY_MAX
end
function P.ClassOnly(raw, goal)
    if type(goal) ~= "table" or goal.optional or goal.group then return false end
    return narrowClasses(goal.only) or narrowClasses(type(raw) == "table" and raw.only or nil)
end

-- `view`: optional GetStepView result (for goal statuses). Pure otherwise.
-- WITH a view the step is Polestar's own work list (owner, 2026-11-08: "do
-- EXACTLY the tasks Polestar shows for its current step"): a goal Polestar
-- reads na (not for this character), skipped (closed / prerequisite / skipped
-- by the player) or done is not ours to do, an `optional` accept is not
-- chased, and only the focus group's goals are emitted (see focusSet); the
-- later groups come back as Polestar's focus moves. A status that cannot be
-- read keeps the goal (never "done" on a nil). Nothing is dropped for good:
-- every dropped goal returns the moment Polestar's status says it is open.
function P.NormaliseStep(raw, index, guide, view)
    if type(raw) ~= "table" then return nil end
    local names = type(guide) == "table" and guide.names or nil
    local gid = type(guide) == "table" and guide.id or "?"
    local title = expand(str(raw.title), names)
    local note = expand(str(raw.note), names)
    -- names / stepNote: for builders that read the step's own words (D.complete's heal plan).
    local ctx = { ds = {}, kinds = {}, objects = {}, names = names, stepNote = str(raw.note) }
    local step = {
        index = index, src = "alt_a",
        label = str(raw.label),
        sticky = (raw.along ~= nil and raw.along ~= false) or nil,
        completewith = (raw.along ~= nil and raw.along ~= false) and tostring(raw.along) or nil,
        along = raw.along,
        lines = {}, directives = ctx.ds, kinds = ctx.kinds,
    }
    local goals = type(raw.goals) == "table" and raw.goals or {}
    local stepNa = false
    do
        local a, okA = nil, false
        local E = eng()
        if E and type(E.Applies) == "function" then
            local ok, v = pcall(E.Applies, index)
            if ok then a, okA = v, true end
        end
        if okA and a == false then stepNa = true end
    end
    step.na = stepNa or nil
    if stepNa then
        step.text = title
        step.lines[1] = title and { text = title } or nil
        return step
    end
    local vgoals = type(view) == "table" and type(view.goals) == "table" and view.goals or nil
    local focus, focusNo = focusSet(view, goals, gid, index, guide)
    if focus then
        -- A focus group with nothing we can build (every goal of a kind we do
        -- not know) would hold the step for ever: then the whole step stays.
        local any = false
        for gi in pairs(focus) do
            local g0 = goals[gi]
            if type(g0) == "table" and D[g0.t] then any = true break end
        end
        if not any then focus = nil end
    end
    step.focusGroup = focus and focusNo or nil
    for gi, goal in ipairs(goals) do
        if type(goal) == "table" then
            local drop = false
            local E = eng()
            if E and type(E.Applies) == "function" then
                local ok, v = pcall(E.Applies, index, gi)
                if ok and v == false then drop = true end
            end
            local vg = vgoals and vgoals[gi]
            local st = type(vg) == "table" and vg.status or nil
            if st == "na" or st == "skipped" or st == "done" then drop = true end
            if not drop and goal.optional and goal.t == "accept" then drop = true end
            if not drop and latched[gkey(gid, index, gi)] then drop = true end
            -- Live views only: the static (whole-guide QuestBook) build is cached
            -- and must keep every goal (see P:Step).
            if not drop and vgoals and (realDone(goal) or givenUp(goal) or usedUp(goal, guide, index, gi) or trainGone(goal, guide, index)) then drop = true end
            -- A buy the purse cannot pay for is kept OUTSIDE the focus too, tagged:
            -- P.StepAction offers it only when nothing else of the step is left.
            local short = not drop and waits(goal, index)
            if not drop and focus and not focus[gi] and not short then drop = true end
            if not drop then
                local fn = D[goal.t]
                local n0 = #ctx.ds
                if fn then
                    local ok = pcall(fn, ctx, goal)
                    if not ok then
                        ctx.unknown = ctx.unknown or {}
                        ctx.unknown[tostring(goal.t)] = (ctx.unknown[tostring(goal.t)] or 0) + 1
                    end
                elseif goal.t then
                    ctx.unknown = ctx.unknown or {}
                    ctx.unknown[tostring(goal.t)] = (ctx.unknown[tostring(goal.t)] or 0) + 1
                end
                -- The goal each directive came from, for the per-goal status
                -- lookup (P:GoalStatus) the missing-accept audit asks.
                -- A goal with spawn spots is worked at its CURRENT spot (P.NoteStruggle).
                pcall(applySpot, ctx, n0, gid, index, gi, goal)
                local cls = P.ClassOnly(raw, goal)
                for k = n0 + 1, #ctx.ds do
                    ctx.ds[k].gi = gi
                    if cls then ctx.ds[k].classOnly = true end
                    if short then ctx.ds[k].purseShort = true end
                end
                if goal.t ~= "note" then step.lines[#step.lines + 1] = { text = describe(goal, names) } end
            end
        end
    end
    -- An escort goal that read no NPC from its objective text takes the name of
    -- the same quest's accept goal (raw, so a done accept still names it).
    for _, d in ipairs(ctx.ds) do
        if d.kind == "complete" and d.escort and not d.escortNames then
            for _, g2 in ipairs(goals) do
                if type(g2) == "table" and g2.t == "accept" and num(g2.quest) == d.questId and str(g2.npcName) then
                    d.escortNames = { g2.npcName }
                    break
                end
            end
        end
    end
    local head = {}
    if title then head[#head + 1] = { text = title } end
    if note then head[#head + 1] = { text = note } end
    local lines = {}
    for _, l in ipairs(head) do lines[#lines + 1] = l end
    for _, l in ipairs(step.lines) do lines[#lines + 1] = l end
    step.lines = lines
    step.text = table.concat({ title or "", note and (" " .. note) or "", ctx.text or "" })
    if step.text == "" then step.text = nil end
    step.dungeon = ctx.dungeon
    step.ah = ctx.ah
    step.buy = ctx.buy
    step.lootNames = ctx.lootNames
    if #ctx.objects > 0 then step.objects = ctx.objects end
    step.unknown = ctx.unknown
    if ctx.unknown then
        for tag in pairs(ctx.unknown) do pcall(noteUnknown, gid, tag) end
    end
    return step
end

function P:GuideInfo()
    local g, why = P.RawGuide()
    if not g then return nil, why end
    local ok, info = pcall(function()
        return {
            id = str(g.id),
            name = str(g.zoneName) or str(g.id),
            group = str(g.category),
            subgroup = str(g.folder),
            nextGuides = str(g.next) and { g.next } or {},
            stepCount = #g.steps,
            minLevel = num(g.minLevel), maxLevel = num(g.maxLevel),
            faction = str(g.faction),
            races = type(g.races) == "table" and g.races or nil,
        }
    end)
    if not ok then return nil, "the guide could not be read" end
    return info
end

function P:StepCount()
    local g = P.RawGuide()
    return g and #g.steps or 0
end

-- THE NUMBERS THE ADDON SHOWS (Engine.StepNumber / Engine.StepTotal, read from
-- the addon's Core/Engine.lua, 0.3.4). Our step index is the RAW index into
-- guide.steps (88 for Durotar); the addon's window counts only the steps the
-- character sees (62: other classes' trainers and `along` steps are hidden). A
-- hidden step reads as the number of the next shown one. nil = unreadable.
function P:StepNo(i)
    if type(i) ~= "number" then return nil end
    local n, ok, hidden = call("StepNumber", i)
    if not ok or not num(n) then return nil end
    return n, hidden == true
end
function P:DisplayTotal()
    local n, ok = call("StepTotal")
    if not ok or not num(n) or n < 1 then return nil end
    return n
end
-- The addon's own cursor as a RAW index (Engine.GetLiveStep), or nil.
function P:LiveIndex()
    return num((call("GetLiveStep")))
end

-- === THE STEP AS THE ADDON'S WINDOW SHOWS IT ==============================
-- Built from Engine.GetStepView(i) (addon 0.3.4, probed live 2026-11-08): per
-- goal { t, text ("Turn in X"), status = "done"|"active"|"pending"|"na"|
-- "skipped", ticked (a manual tick flag), optional, quest, group, note,
-- progress = { cur, max } }, view.groups[n] = { name, kind = "npc"|"here",
-- done, pending }, view.note, view.title. A tick is shown ONLY for status
-- "done"; an unreadable status is an unticked row, never a ticked one.
-- Pure: P.BuildModel(raw, view, info) -> model | nil.
--   model = { index, no, total, title, zone, note, status, live, rows = { {
--     index, t, quest, text, ticked, optional, count, note, skipped } },
--     later = { {name, text} } }
-- rows are the tasks of the current group (and every group already done);
-- `later` are the "Then:" lines of the groups after it.
function P.BuildModel(raw, view, info)
    if type(view) ~= "table" or type(view.goals) ~= "table" then return nil end
    info = type(info) == "table" and info or {}
    raw = type(raw) == "table" and raw or {}
    local groups = type(view.groups) == "table" and view.groups or {}
    local cur
    for gi = 1, #groups do
        local gr = groups[gi]
        if type(gr) == "table" and gr.done ~= true then cur = gi break end
    end
    local m = { index = info.index, no = info.no, total = info.total, zone = info.zone,
        note = str(view.note) or str(raw.note), status = str(view.status),
        live = info.live == true, rows = {}, later = {} }
    local g1 = groups[1]
    m.title = (type(g1) == "table" and g1.kind == "npc" and str(g1.name)) or str(view.title) or str(raw.title)
    if str(view.title) and str(view.title) ~= m.title then m.place = str(view.title) end
    local laterBy, laterOrder = {}, {}
    for gi, vg in ipairs(view.goals) do
        if type(vg) == "table" and vg.status ~= "na" then
            local grp = num(vg.group)
            local text = str(vg.text) or str(vg.subject)
            if text then
                -- Ticked when the addon says done OR the client's own flags do
                -- (realDone: accept in the log / flagged, turnin flagged).
                local row = { index = gi, t = str(vg.t), quest = num(vg.quest), text = text,
                    ticked = vg.status == "done"
                        or (vg.status ~= "skipped" and realDone({ t = str(vg.t), quest = num(vg.quest) })),
                    optional = vg.optional == true,
                    skipped = vg.status == "skipped" or nil, note = str(vg.note) }
                local pr = vg.progress
                if type(pr) == "table" and num(pr.cur) and num(pr.max) then
                    row.count = ("%d/%d"):format(pr.cur, pr.max)
                end
                if cur and grp and grp > cur and #groups >= grp then
                    local l = laterBy[grp]
                    if not l then
                        local gr = groups[grp]
                        l = { name = type(gr) == "table" and gr.kind == "npc" and str(gr.name) or nil, texts = {} }
                        laterBy[grp] = l
                        laterOrder[#laterOrder + 1] = l
                    end
                    l.texts[#l.texts + 1] = text
                else
                    m.rows[#m.rows + 1] = row
                end
            end
        end
    end
    for _, l in ipairs(laterOrder) do
        m.later[#m.later + 1] = { name = l.name, text = table.concat(l.texts, "; ") }
    end
    return m
end

-- Step i's model, or nil (unreadable). `no` / `total` are the addon's numbers.
function P:StepModel(i)
    if type(i) ~= "number" then return nil end
    local g = P.RawGuide()
    if not g then return nil end
    local view = call("GetStepView", i)
    if type(view) ~= "table" then return nil end
    local no = P:StepNo(i)
    local live = call("GetLiveStep")
    local ok, m = pcall(P.BuildModel, g.steps[i], view,
        { index = i, no = no, total = P:DisplayTotal(), zone = str(g.zoneName), live = live == i })
    if not ok then return nil end
    return m
end

-- Which row of a model the bot is on: the first unticked row whose goal
-- matches the quest the engine is working (and, when given, its action word:
-- accept / turnin / complete / train). nil when nothing can be said.
function P.CurrentTask(model, questId, action)
    if type(model) ~= "table" then return nil end
    local want = action
    if want == "bind" then want = "sethome" end
    local firstUndone
    for n, row in ipairs(model.rows) do
        if not row.ticked and not row.optional then
            firstUndone = firstUndone or n
            if questId and row.quest == questId and (not want or row.t == want or want == "talk") then
                return n, row
            end
            if not questId and want and row.t == want then return n, row end
        end
    end
    if questId then
        for n, row in ipairs(model.rows) do
            if not row.ticked and row.quest == questId then return n, row end
        end
    end
    return nil
end

local function stepView(i)
    local v, ok = call("GetStepView", i)
    if ok and type(v) == "table" then return v end
    return nil
end

-- `static` (the QuestBook's whole-guide build): no live view. A step's view
-- marks a goal "na"/"skipped" for what is true RIGHT NOW (an optional hand-in
-- of a quest not yet picked up is "skipped" until it is), and the Book is
-- cached for the whole guide -- Troll step 28's "The Admiral's Orders" (830)
-- hand-in was missing from it for that reason ("unknown turn-in").
function P:Step(i, static)
    local g = P.RawGuide()
    if not g or type(i) ~= "number" then return nil end
    local raw = g.steps[i]
    if type(raw) ~= "table" then return nil end
    local live = call("GetLiveStep")
    local view
    if not static and type(live) == "number" and i >= live and i <= live + 3 then view = stepView(i) end
    local ok, step = pcall(P.NormaliseStep, raw, i, g, view)
    if not ok then return nil end
    return step
end

-- Polestar's own status of goal `gi` of step `i`: "done" | "active" | "pending" |
-- "na" | "skipped", or nil when it cannot be read (a question, not a verdict).
-- na = not for this character (class / race / faction `only`, profession,
-- another start); skipped = closed by another quest, prerequisite missing, or
-- skipped by the player.
function P:GoalStatus(i, gi)
    if type(i) ~= "number" or type(gi) ~= "number" then return nil end
    local v = stepView(i)
    local vg = v and type(v.goals) == "table" and v.goals[gi] or nil
    local st = type(vg) == "table" and vg.status or nil
    if st == "done" or st == "active" or st == "pending" or st == "na" or st == "skipped" then return st end
    return nil
end

function P:Steps(from, count)
    local g = P.RawGuide()
    if not g then return {} end
    from = num(from) or 1
    count = num(count) or 5
    if from < 1 then from = 1 end
    local out = {}
    for i = from, math.min(from + count - 1, #g.steps) do
        local s = self:Step(i)
        if s then out[#out + 1] = s end
    end
    return out
end

-- === CURSOR ==============================================================
-- Blocking goals of step i still unfinished by Polestar's own status AND not
-- latched by us. Returns a list of tags ({} = done), or nil when unreadable.
local function blockers(i, isLive)
    local g = P.RawGuide()
    if not g then return nil end
    local view = stepView(i)
    if not view or type(view.goals) ~= "table" then return nil end
    local raw = g.steps[i]
    if type(raw) ~= "table" or type(raw.goals) ~= "table" then return nil end
    local now = P.Env.now()
    local out, gone = {}, {}
    for gi, goal in ipairs(raw.goals) do
        local vg = view.goals[gi]
        local st = type(vg) == "table" and vg.status or nil
        if type(goal) == "table" and (st == "active" or st == "pending") and isBlocking(goal) then
            if realDone(goal) or usedUp(goal, g, i, gi) or trainGone(goal, g, i) then
                -- Really done by the client's own flags (or its item used up by
                -- its quest, see usedUp): not a blocker.
            elseif givenUp(goal) then
                gone[#gone + 1] = tostring(goal.t)
            else
                local key = gkey(g.id, i, gi)
                local free = isFree(goal)
                if free and isLive then
                    firstSeen[key] = firstSeen[key] or now
                    if not latched[key] and now - firstSeen[key] >= P.FREE_TIMEOUT then
                        latched[key] = true
                        log("Info", "step %d: no completion signal for '%s'; moving on", i, tostring(goal.t))
                    end
                end
                if not latched[key] then out[#out + 1] = tostring(goal.t) end
            end
        elseif st == nil and type(goal) == "table" and isBlocking(goal) then
            return nil -- a goal we cannot read: nil is a question
        end
    end
    -- Second value: goals left only because their quest was given up.
    return out, gone
end

-- Bot cursor = max(their live step, the first step from it we still have work
-- on). Never goes backward; nil when their cursor cannot be read.
function P:MainIndex()
    local g = P.RawGuide()
    if not g then return nil end
    local live = call("GetLiveStep")
    if type(live) ~= "number" then return nil end
    local i = live
    local guard = 0
    while i < #g.steps and guard < 40 do
        guard = guard + 1
        local b = blockers(i, i == live)
        if b and #b == 0 then i = i + 1 else break end
    end
    return i
end

-- Blocking tags of step i (nil = unreadable), and as a SECOND value the tags of
-- goals left only because the quest engine gave up their quest (they do not block).
function P:WaitingOn(i)
    if type(i) ~= "number" then return nil end
    local live = call("GetLiveStep")
    return blockers(i, live == i)
end

function P:IsActive(i)
    if type(i) ~= "number" then return nil end
    local main = self:MainIndex()
    if not main then return nil end
    if i == main then return true end
    local g = P.RawGuide()
    local raw = g and g.steps[i]
    if type(raw) ~= "table" then return nil end
    if i < main and raw.along ~= nil and raw.along ~= false then
        local v = stepView(i)
        if not v then return nil end
        return v.status ~= "done" and v.status ~= "na"
    end
    return false
end

-- CACHED FOR ONE SECOND PER MAIN STEP (owner, 2026-11-16: hitching): a call costs 50-100 ms and
-- ~4 MB of garbage -- up to 30 IsActive reads into the addon -- and the quest engine asks from
-- several places every tick (_hearthAhead, _vendorGate, the route cursor). Profiled live: the
-- slowest single calls in a minute of play. The answer only changes when a step is completed
-- or the cursor moves, and a cursor move changes `main`, which is part of the key.
local AI_CACHE_SECS = 1.0
function P:ActiveIndex()
    local main = self:MainIndex()
    if not main then self._aiCache = nil return nil end
    local now = (type(GetTime) == "function" and GetTime()) or 0
    local c = self._aiCache
    if c and c.main == main and c.v ~= nil and (now - c.at) < AI_CACHE_SECS then return c.v end
    local v = main
    for i = math.max(1, main - 30), main - 1 do
        if self:IsActive(i) == true then v = i break end
    end
    self._aiCache = { main = main, v = v, at = now }
    return v
end

function P:IsBehind(i)
    local main = self:MainIndex()
    if not (main and type(i) == "number" and i < main) then return false end
    return self:IsActive(i) == false
end

function P:Position()
    return self:ActiveIndex()
end

-- === STEP ACTION =========================================================
-- THE MOBS A STEP SAYS TO PICK POCKET, NEVER KILL (owner, 2026-11-19: "why did the bot just attack the
-- pick pocket target? the guide says pick pocket not kill"). A Polestar step carries no RXP-style
-- .pickpocket tag; the phrase is in the goal's own text ("Pick Pocket the Defias Dockmaster for the
-- Defias Shipping Schedule", t = collect, from = the mob). Without the flag the engine treated it as a
-- collect-by-killing and pulled the Dockmaster and his dock house. nil when the step has none.
function P.PickPocketNames(step)
    if type(step) ~= "table" then return nil end
    local g = P.RawGuide()
    local raw = g and type(g.steps) == "table" and g.steps[tonumber(step.index) or 0]
    if type(raw) ~= "table" or type(raw.goals) ~= "table" then return nil end
    local out, seen = {}, {}
    for _, goal in ipairs(raw.goals) do
        if type(goal) == "table" and goal.t == "collect" then
            local text, from = str(goal.text), str(goal.from)
            if text and from and not seen[from] and text:lower():find("^%s*pick%s*pocket") then
                seen[from] = true
                out[#out + 1] = from
            end
        end
    end
    return #out > 0 and out or nil
end

-- === A QUEST-LESS `use` GOAL IS AN ACTION OF ITS OWN (2026-11-21) =========
-- Tauren shaman, Mulgore step 11: { use 6635 (Earth Sapta) "beside Kodo Rock",
-- turnin 1520, accept 1521 }. Nothing pressed the Sapta: the engine stood on
-- the spot until the free goal timed out, then on the turn-in point for ever --
-- the giver only appears once the Sapta is used there. A `use` goal with an
-- item and no quest, still listed (not latched), whose item is DEFINITELY in
-- the bags, comes before the step's other goals: walk to its spot, then press
-- it (useitem, questless). The engine reports the press (P.NoteUsed), which
-- latches the goal; the step's next goal is then the turn-in. An unreadable
-- bag count or no item changes nothing (nil is a question). Pure but for w.
function P.FreeUse(step, w)
    if type(step) ~= "table" or type(step.directives) ~= "table" or type(w) ~= "table" then return nil end
    if type(w.itemCount) ~= "function" then return nil end
    for _, d in ipairs(step.directives) do
        -- Only a use the guide puts BEFORE the step's hand-ins and pick-ups.
        if d.kind == "turnin" or d.kind == "accept" then return nil end
        if d.kind == "use" and d.free and num(d.itemId) then
            local okN, n = pcall(w.itemCount, d.itemId)
            if okN and type(n) == "number" and n > 0 then
                local g
                for _, d2 in ipairs(step.directives) do
                    if d2.kind == "goto" and d2.gi ~= nil and d2.gi == d.gi then g = d2 break end
                end
                local what = d.note or ("item " .. tostring(d.itemId))
                if g and g.wx and g.wy and type(w.atPoint) == "function" then
                    local okA, there = pcall(w.atPoint, g.wx, g.wy, g.radius or 8)
                    if not (okA and there == true) then
                        return { action = "travel", wx = g.wx, wy = g.wy, radius = g.radius, zone = g.zone,
                                 mapX = g.mapX, mapY = g.mapY,
                                 why = ("travel to use the %s"):format(what) }
                    end
                end
                return { action = "useitem", itemId = d.itemId, itemIds = d.itemIds, guideItemId = d.itemId,
                         questless = true, polestarUse = { i = step.index, g = d.gi },
                         why = ("use the %s, as the guide says"):format(what) }
            end
        end
    end
    return nil
end

-- The engine pressed the item of step i's goal g (P.FreeUse): the goal is done.
function P.NoteUsed(i, g, gid)
    if type(i) ~= "number" or type(g) ~= "number" then return false end
    if gid == nil then
        local guide = P.RawGuide()
        gid = guide and guide.id
    end
    if gid == nil then return false end
    latched[gkey(gid, i, g)] = true
    log("Info", "step %d: the guide's '%s' goal %d was pressed; moving on to the step's next goal", i, "use", g)
    return true
end

-- THE STEP AS P.StepAction WORKS IT: the directives of goals that are done by
-- evidence the addon's view may not carry (no view past its live step + 3,
-- or a step it is not on) left out --
--   * a quest-less collect whose item is DEFINITELY held (the count it wants);
--   * a quest-less collect / use whose item its quest used up (usedUp);
--   * a buy the purse cannot pay for (buyShort) -- second value true: it is
--     not done, only waiting, and P.StepAction comes back to it.
-- The step itself is never changed; a copy is returned when anything was left
-- out. An unreadable count, link or purse leaves the goal in.
function P.WorkingStep(step, w)
    if type(step) ~= "table" or type(step.directives) ~= "table" then return step, false end
    local g = P.RawGuide()
    local raw = g and type(g.steps) == "table" and g.steps[tonumber(step.index) or 0]
    local goals = type(raw) == "table" and type(raw.goals) == "table" and raw.goals or nil
    if not goals then return step, false end
    local itemCount = type(w) == "table" and type(w.itemCount) == "function" and w.itemCount or nil
    local out, short, seen = {}, false, {}
    for _, d in ipairs(step.directives) do
        local gi = d.gi
        if gi ~= nil and seen[gi] == nil then
            local goal = goals[gi]
            local why = false
            if type(goal) == "table" then
                if goal.t == "collect" and not num(goal.quest) and num(goal.item) and itemCount then
                    local ok, n = pcall(itemCount, goal.item)
                    if ok and type(n) == "number" and n >= (num(goal.count) or 1) then why = "held" end
                end
                if not why and (usedUp(goal, g, step.index, gi) or trainGone(goal, g, step.index)) then why = "used" end
                if not why and waits(goal, step.index, itemCount) then why = "short" end
                local sk = tostring(g.id) .. "|" .. tostring(step.index) .. "|" .. tostring(gi)
                if why == "short" and goal.t == "train" and not usedSaid[sk] then
                    usedSaid[sk] = true
                    log("Info", "step %d: the trainer refused the %s training; the step's other goals first, "
                        .. "the training is still owed", step.index, tostring(goal.skill or goal.spell or "class"))
                elseif why == "short" and goal.t ~= "train" and not usedSaid[sk] then
                    usedSaid[sk] = true
                    local unit = P.Env.buyPrice(num(goal.item))
                    log("Info", "step %d: %s costs %s and there is %s on hand: the step's other goals first, "
                        .. "the buy waits for the purse", step.index, tostring(goal.itemName or goal.item),
                        tostring(unit), tostring(P.Env.money()))
                elseif why ~= "short" and (goal.t == "buy" or goal.t == "train") then
                    usedSaid[sk] = nil
                end
            end
            seen[gi] = why
            if why == "short" then short = true end
        end
        if not (gi ~= nil and seen[gi]) then out[#out + 1] = d end
    end
    if #out == #step.directives then return step, false end
    local copy = {}
    for k, v in pairs(step) do copy[k] = v end
    copy.directives = out
    local kinds = {}
    for _, d in ipairs(out) do kinds[d.kind] = (kinds[d.kind] or 0) + 1 end
    copy.kinds = kinds
    -- `buy` marks a shopping step (the vendor rung reads its collects as the list):
    -- it stays only while a buy goal is still in the copy.
    if copy.buy then
        local anyBuy = false
        for _, d in ipairs(out) do
            local goal = d.gi ~= nil and goals[d.gi] or nil
            if type(goal) == "table" and goal.t == "buy" then anyBuy = true break end
        end
        if not anyBuy then copy.buy = nil end
    end
    return copy, short
end

function P.StepAction(step, w)
    local R = AA and AA.RXP
    if type(step) ~= "table" then return nil end
    if step.na then return { action = "done", why = "not for this character" } end
    if not (R and R.StepAction) then return nil end
    do
        local fu = P.FreeUse(step, w)
        if fu then return fu end
    end
    pcall(spotWatch, step, w)
    local act
    do
        local work, short = P.WorkingStep(step, w)
        act = R.StepAction(work, w)
        -- Nothing else of the step is left: the buy the purse could not pay for
        -- is the step's action again -- never a "done" over an unbought item.
        if short and work ~= step and (type(act) ~= "table" or act.action == "done" or act.action == "skip") then
            act = R.StepAction(step, w)
        end
    end
    -- AA.QuestArms hands a work action carrying this field to AA.RogueQuest: Stealth, walk to the
    -- mob's back, cast Pick Pocket (921), never attack.
    if type(act) == "table" and (act.action == "work" or act.action == "kill") and not act.pickpocket then
        local names = P.PickPocketNames(step)
        if names then act.pickpocket, act.pickpocketNames = true, names end
    end
    return act
end
function P.Names(step, kind, qid) return AA.RXP and AA.RXP.Names and AA.RXP.Names(step, kind, qid) or nil end
function P.First(step, kind) return AA.RXP and AA.RXP.First and AA.RXP.First(step, kind) or nil end
function P.LiveReaders() return AA.RXP and AA.RXP.LiveReaders and AA.RXP.LiveReaders() or nil end
function P.Describe(step) return AA.RXP and AA.RXP.Describe and AA.RXP.Describe(step) or nil end
function P:Automation() return nil end
function P:QuestObjects() return nil end

-- === MUTATORS (owner-approved, out of combat only) =======================
local function outOfCombat()
    return P.Env.combat() == false -- nil (unreadable) is NOT "out of combat"
end

-- Switch the addon's own quest auto-accept / auto-turn-in OFF (owner decision).
-- Returns the number of settings changed, or nil if the setter is missing.
function P.SuppressAutomation()
    local t = ps()
    if not (t and type(t.Get) == "function" and type(t.Set) == "function") then return nil end
    local changed = 0
    for _, key in ipairs({ "behavior.autoAccept", "behavior.autoTurnin" }) do
        local ok, v = pcall(t.Get, key)
        if ok and v == true then
            if pcall(t.Set, key, false) then changed = changed + 1 end
        end
    end
    if changed > 0 then log("Info", "guide addon quest automation switched off (%d)", changed) end
    return changed
end
P.OnActivate = function() P.SuppressAutomation() end

function P.StartNext(fromId)
    if not outOfCombat() then return false, "in combat" end
    local g = fromId or (P.RawGuide() or {}).id
    if not g then return false, "no guide" end
    local r, ok = call("StartNext", g)
    return ok and r == true, ok and nil or "call failed"
end

-- The guide is finished and the addon's own cursor is pinned on a step the bot
-- passed (an elite / group step): StartNext refuses. Load the guide the addon
-- names as next, out of combat only. Returns true when the switch was made.
function P.SwitchToNext()
    if not outOfCombat() then return false, "in combat" end
    local g = P.RawGuide()
    -- WHAT THE PANEL'S CONTINUE BUTTON DOES (UI/GuideFrame.lua, kind "complete"): SetGuide(NextGuide(id)).
    -- NextGuide applies Polestar's own route rules (the remembered or only option offered, an option's
    -- `when`), which the raw `next` field does not; an addon without it falls back to `next`.
    local nextId = g and str((call("NextGuide", g.id))) or nil
    if not nextId then nextId = g and str(g.next) end
    if not nextId then
        local choice = call("PendingRouteChoice")
        return false, choice and "a route choice is waiting" or "no next guide"
    end
    local r, ok = call("SetGuide", nextId)
    if not ok then return false, "call failed" end
    log("Info", "guide finished, switched to the next guide %s", nextId)
    return true, nextId
end

-- === "GUIDE COMPLETE" -> CONTINUE (owner, 2026-11-20) ======================
-- "when polestar says we have completed a guide, we must then click continue to activate the next
-- guide". The panel's "Guide complete / Up next: X" state is: a guide is loaded, it has NO live step
-- (Engine.GetStepIndex() is nil) and it is not a guide the player skipped out of (Engine.SkippedOut,
-- which the panel shows as "skippedout" instead). The bot used to continue only once ITS OWN cursor ran
-- off the end of the steps, so a guide Polestar had already finished sat on that panel until then.
-- A nil index can also be a guide still loading, so it must read nil on two looks CONFIRM_SECS apart.
P.COMPLETE = { CONFIRM_SECS = 2 }
local completeSeen

function P.GuideComplete()
    local e = eng()
    if not e or type(e.GetStepIndex) ~= "function" or type(e.GetGuide) ~= "function" then return false end
    local okG, g = pcall(e.GetGuide)
    if not (okG and type(g) == "table" and g.id) then return false end
    local okI, idx = pcall(e.GetStepIndex)
    if not okI or idx ~= nil then return false end
    if type(e.SkippedOut) == "function" then
        local okS, out = pcall(e.SkippedOut)
        if not okS or out then return false end    -- a nil is a question: unreadable is not "complete"
    end
    return true, g.id
end

-- Click Continue once the guide has been complete for CONFIRM_SECS. true when it switched.
function P.ContinueIfComplete()
    local done, id = P.GuideComplete()
    if not done then completeSeen = nil; return false end
    local t = P.Env.now()
    if not (completeSeen and completeSeen.id == id) then completeSeen = { id = id, at = t }; return false end
    if t - completeSeen.at < P.COMPLETE.CONFIRM_SECS then return false end
    local did, why = P.SwitchToNext()
    if did then completeSeen = nil; return true end
    if why ~= completeSeen.said then
        completeSeen.said = why
        log("Info", "'%s' is complete in the guide addon but Continue was not clicked: %s", tostring(id), tostring(why))
    end
    return false
end

-- === THE CLASS TOAST, FOLLOWED (owner, 2026-11-14) ========================
-- "Blade of Cunning ready -- get it from Keryn Sylvius": Polestar's class heads-up
-- (UI/ClassToast.lua) names a class chain the character has reached the level for,
-- its reward not owned and none of its quests taken. Its "Open in a new tab" opens
-- that chain's Class guide at the right step and remembers the guide it came from
-- (CharState().classReturn). The bot follows whichever guide is active, so doing
-- what the button does IS following the toast -- the guide's own accept / go /
-- hand-in steps do the rest. When the class guide runs out, GuideFrame's own
-- CloseAndReturn goes back to the tab it came from.
--
-- Not the engine's class-quest detour (QuestEngine._classPriorityStep): strict mode
-- leaves that off, and this needs none of its own routing. A chain that cannot be
-- opened is tried CLASS.MAX_TRIES times, CLASS.RETRY_SECS apart, then left alone.
P.CLASS = { RETRY_SECS = 90, MAX_TRIES = 3 }
local classTried = {}
local classGated = {}    -- class guide id -> the level its current step waits for (P.ClassGateReturn)

local function classToast()
    local t = ps()
    local CT = t and t.UI and t.UI.ClassToast
    if type(CT) == "table" and type(CT.Candidates) == "function" and type(CT.Model) == "function"
        and type(CT.Show) == "function" and type(CT.Open) == "function" then return CT end
    return nil
end

-- Open the class guide the toast offers. Returns the quest id when one was opened.
function P.ClassToastTick()
    if not outOfCombat() then return nil end
    local CT = classToast()
    if not CT then return nil end
    local lvl = nil
    pcall(function() lvl = tonumber(UnitLevel("player")) end)
    if not lvl then return nil end
    local okC, list = pcall(CT.Candidates, lvl, "any")
    local q = okC and type(list) == "table" and list[1] or nil
    if not q then return nil end
    local now = P.Env.now()
    local e = classTried[q]
    if e and (e.n >= P.CLASS.MAX_TRIES or (now - e.at) < P.CLASS.RETRY_SECS) then return nil end
    local okM, m = pcall(CT.Model, q)
    if not (okM and type(m) == "table" and m.guideId) then return nil end
    local g = P.RawGuide()
    if g and g.id == m.guideId then return nil end   -- already in it
    -- Sent back from it for a level we do not have yet (P.ClassGateReturn): not reopened before then.
    local need = classGated[m.guideId]
    if need and lvl < need then return nil end
    classTried[q] = { n = (e and e.n or 0) + 1, at = now }
    local opened = false
    pcall(function() if CT.Show(q) then opened = CT.Open() == true end end)
    log(opened and "Info" or "Warn", "class toast: %s (quest %s, %s) -- %s", tostring(m.title), tostring(q),
        tostring(m.giver), opened and ("opened the class guide " .. tostring(m.guideId)) or "could not open its guide")
    return opened and q or nil
end

-- The active guide is a class guide opened from the toast and is finished: close
-- it and go back to the tab it came from. true when it did.
function P.ClassReturn()
    if not outOfCombat() then return false end
    local t = ps()
    local GF = t and t.UI and t.UI.GuideFrame
    if not (type(GF) == "table" and type(GF.ClassReturn) == "function" and type(GF.CloseAndReturn) == "function") then
        return false
    end
    local g = P.RawGuide()
    local id = g and g.id
    if not id then return false end
    local okR, back = pcall(GF.ClassReturn, id)
    if not (okR and type(back) == "table") then return false end
    local okX = pcall(GF.CloseAndReturn, id)
    if okX then log("Info", "class guide %s finished, back to %s", tostring(id), tostring(back.id)) end
    return okX
end

-- A CLASS GUIDE THAT WAITS ON A LEVEL WE DO NOT HAVE (owner, 2026-11-20, live): the heads-up
-- opened the rogue chain "Certificate of Thievery" at 16; its step 7 opens with "Reach level 19",
-- which the engine turned into "grind here" -- in Stormwind City, nothing to grind, waiting for a
-- respawn for ever. When the active guide is a class guide the heads-up opened (the addon's own
-- GuideFrame.ClassReturn answers its origin) and its live step has an unmet `level` goal above
-- ours, it is closed back to the guide it came from, and the heads-up does not reopen it before
-- that level. true when it went back.
function P.ClassGateReturn()
    if not outOfCombat() then return false end
    local t = ps()
    local GF = t and t.UI and t.UI.GuideFrame
    if not (type(GF) == "table" and type(GF.ClassReturn) == "function" and type(GF.CloseAndReturn) == "function") then
        return false
    end
    local g = P.RawGuide()
    local id = g and g.id
    if not id then return false end
    local okR, back = pcall(GF.ClassReturn, id)
    if not (okR and type(back) == "table") then return false end
    local live = call("GetLiveStep")
    local raw = type(live) == "number" and g.steps and g.steps[live]
    if type(raw) ~= "table" or type(raw.goals) ~= "table" then return false end
    local lvl
    pcall(function() lvl = tonumber(UnitLevel("player")) end)
    if not lvl then return false end
    local need
    for _, goal in ipairs(raw.goals) do
        if type(goal) == "table" and goal.t == "level" and num(goal.level) and goal.level > lvl then need = goal.level end
    end
    if not need then return false end
    local okX = pcall(GF.CloseAndReturn, id)
    if okX then
        classGated[id] = need
        log("Info", "class guide %s waits for level %d (we are %d): back to %s until then", tostring(id), need, lvl,
            tostring(back.id))
    end
    return okX
end

function P.ChooseRoute(fromId, toId)
    if not outOfCombat() then return false, "in combat" end
    local r, ok = call("ChooseRoute", fromId, toId)
    return ok and r == true, ok and nil or "call failed"
end

-- === FOLLOWING THE ADDON'S LINE (owner, 2026-11-14) ======================
-- The addon draws a path for the step it is on (Nav.GetRouteGeometry: legs,
-- each with pts = { {continent, x, y}, ... } in our ObjectPosition frame, a
-- COARSE ~21 yd grid that turns at right angles). Where it is walking to the
-- same place the quest engine wants to go, the engine's move is redirected to
-- a point a short way AHEAD on that line, and AANav still routes to that point
-- (collision, height and smoothing stay AANav's). If we make no net progress
-- for STALL_SECS the line is let go for RESCUE_SECS and the engine's own
-- direct route takes over, then the line is picked up again.
-- Every read is pcall'd; an unreadable line is a question, never a "no": the
-- engine's own move is left alone.
P.FOLLOW = {
    AHEAD = 28,         -- yards ahead along the line to aim at
    END_YD = 14,        -- this close (along the line) to its end: aim at the real target
    ENDMATCH_YD = 16,   -- the addon's leg must end this near the engine's destination
    OFF_YD = 120,       -- further than this from the line: not following it
    STALL_SECS = 12,    -- no progress for this long = stalled
    STALL_YD = 5,       -- progress is this many yards closer to the destination
    RESCUE_SECS = 45,   -- the line is let go this long after a stall
    HOLD_YD = 9,        -- keep asking for the SAME aim point until we are this near it
    HOLD_SECS = 12,     -- ...or this long, then aim afresh
}
local follow = { seg = 1, key = nil, rescueUntil = 0 }

local function d2(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return (dx * dx + dy * dy) ^ 0.5
end

-- Pure. pts = { {c, x, y}, ... }, (px, py) the player, hint = the segment
-- index to search from (never jump back past hint-1). Returns
--   nx, ny   the point `ahead` yards along the line from the player's
--            projection (the line's end when it is shorter than that)
--   left     yards of line left from the projection to the end
--   off      yards the player is from the line
--   seg      the segment the projection fell on (the next call's hint)
function P.LookAhead(pts, px, py, ahead, hint)
    local n = type(pts) == "table" and #pts or 0
    if n < 2 or type(px) ~= "number" or type(py) ~= "number" then return nil end
    local bestD, bestSeg, bestT = math.huge, nil, 0
    for i = math.max(1, (hint or 1) - 1), n - 1 do
        local a, b = pts[i], pts[i + 1]
        local ax, ay, bx, by = a[2], a[3], b[2], b[3]
        if type(ax) ~= "number" or type(ay) ~= "number" or type(bx) ~= "number" or type(by) ~= "number" then return nil end
        local sx, sy = bx - ax, by - ay
        local len2 = sx * sx + sy * sy
        local t = 0
        if len2 > 0 then
            t = ((px - ax) * sx + (py - ay) * sy) / len2
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
        end
        local d = d2(px, py, ax + t * sx, ay + t * sy)
        if d < bestD then bestD, bestSeg, bestT = d, i, t end
    end
    if not bestSeg then return nil end
    -- Walk `ahead` yards forward from the projection.
    local a, b = pts[bestSeg], pts[bestSeg + 1]
    local cx, cy = a[2] + bestT * (b[2] - a[2]), a[3] + bestT * (b[3] - a[3])
    local left = d2(cx, cy, b[2], b[3])
    for i = bestSeg + 1, n - 1 do left = left + d2(pts[i][2], pts[i][3], pts[i + 1][2], pts[i + 1][3]) end
    local want = ahead
    local sx, sy = cx, cy
    for i = bestSeg + 1, n do
        local q = pts[i]
        local seglen = d2(sx, sy, q[2], q[3])
        if want <= seglen and seglen > 0 then
            local f = want / seglen
            return sx + f * (q[2] - sx), sy + f * (q[3] - sy), left, bestD, bestSeg
        end
        want = want - seglen
        sx, sy = q[2], q[3]
    end
    return pts[n][2], pts[n][3], left, bestD, bestSeg
end

-- The addon's current walking leg: pts, and where it ends in world x, y.
local function currentWalk()
    local t = ps()
    local N = t and t.Nav
    if type(N) ~= "table" or type(N.GetRoute) ~= "function" or type(N.GetRouteGeometry) ~= "function" then return nil end
    local okR, legs, ci = pcall(N.GetRoute)
    if not okR or type(legs) ~= "table" or type(ci) ~= "number" then return nil end
    local leg = legs[ci]
    if type(leg) ~= "table" or leg.kind ~= "walk" or type(leg.to) ~= "table" then return nil end
    local tx, ty = num(leg.to.wx), num(leg.to.wy)
    if not (tx and ty) then return nil end
    local okG, geo = pcall(N.GetRouteGeometry)
    if not okG or type(geo) ~= "table" or type(geo.legs) ~= "table" then return nil end
    for _, g in ipairs(geo.legs) do
        if type(g) == "table" and g.current and type(g.pts) == "table" and #g.pts >= 2 then
            return g.pts, tx, ty
        end
    end
    return nil
end

-- STRICT: with this source selected, the guide decides what is done and in what
-- order, and the engine makes no errands of its own (the class-trainer stop, the
-- class-quest priority) -- the guide's own train/quest steps do those. Owner,
-- 2026-11-14. Not a setting: it is how this source works.
function P.StrictActive()
    local act
    pcall(function() local R = AA.GuideSource and AA.GuideSource:Active(); act = R and R.id == "alt_a" end)
    return act == true
end

-- The engine wants to walk to (x, y, z). Returns nx, ny, nz to walk to instead
-- (a point ahead on the addon's line), or nil to leave the move alone.
function P.Redirect(x, y, z)
    if not (num(x) and num(y)) then return nil end
    local F = P.FOLLOW
    local now = P.Env.now()
    if now < follow.rescueUntil then return nil, "rescue" end
    local pts, tx, ty = currentWalk()
    if not pts then return nil, "no line" end
    if d2(tx, ty, x, y) > F.ENDMATCH_YD then return nil, "elsewhere" end
    local px, py = P.Env.playerPos()
    if not px then return nil, "no position" end
    local key = ("%d|%d"):format(math.floor(tx), math.floor(ty))
    if follow.key ~= key then
        follow.key, follow.seg, follow.t0, follow.d0, follow.aim = key, 1, nil, nil, nil
    end
    local nx, ny, left, off, seg = P.LookAhead(pts, px, py, F.AHEAD, follow.seg)
    if not nx then return nil, "bad line" end
    if off > F.OFF_YD then return nil, "off the line" end
    follow.seg = seg
    -- Net progress toward the destination, not along the line.
    local dist = d2(px, py, x, y)
    if not follow.t0 or follow.d0 - dist >= F.STALL_YD then
        follow.t0, follow.d0 = now, dist
    elseif now - follow.t0 >= F.STALL_SECS then
        follow.rescueUntil = now + F.RESCUE_SECS
        follow.t0, follow.d0 = nil, nil
        log("Info", "no progress on the guide line for %ds, walking direct for %ds", F.STALL_SECS, F.RESCUE_SECS)
        return nil, "stalled"
    end
    if left <= F.END_YD then follow.aim = nil; return nil, "at the end" end
    -- ONE AIM POINT AT A TIME. Re-aiming every tick as the point slides along the
    -- line made AANav plan a fresh short route each second, and a fresh route's
    -- first point is its snap onto the mesh, behind a character already running:
    -- the walk stuttered and doubled back. The same point is asked for until we are
    -- near it (or HOLD_SECS), and only then the next stretch of the line.
    local aim = follow.aim
    if aim and d2(px, py, aim.x, aim.y) > F.HOLD_YD and (now - aim.at) < F.HOLD_SECS then
        return aim.x, aim.y, aim.z, left
    end
    local nz = z
    pcall(function()
        local MT = AA.MapTravel
        if MT and MT.GroundZNear then
            local _, _, pz = AA.ObjectManager:GetPlayerPosition()
            local g = MT.GroundZNear(nx, ny, pz or z)
            if num(g) then nz = g end
        end
    end)
    follow.aim = { x = nx, y = ny, z = nz, at = now }
    return nx, ny, nz, left
end

function P._ResetFollow() follow = { seg = 1, key = nil, rescueUntil = 0 } end

-- The first leg of the addon's own journey to its current step (Polestar.Nav.GetRoute(), addon
-- 0.4.1.1: { kind = "walk"|"fly"|"boat"|...|"teleport"|"hearth", label, seconds, item, to }).
-- nil when it will not read. See QuestEngine:_journeyHearth.
function P.JourneyFirstLeg()
    local leg
    pcall(function()
        local t = ps()
        local N = t and t.Nav
        if not (type(N) == "table" and type(N.GetRoute) == "function") then return end
        local legs = N.GetRoute()
        leg = type(legs) == "table" and legs[1] or nil
    end)
    return type(leg) == "table" and leg or nil
end

-- The arrow's point in WORLD x, y (+ the addon's z when it has one), or nil. Read from
-- Engine.GetWaypoint() (addon 0.4.1.1, Core/Engine.lua waypointOf: { map, x, y, f, z, label, ... },
-- x/y map percent -- read from source, not measured) and converted like every guide point. Used
-- by the movement recorder's route preview when no map pin is set.
function P.Waypoint()
    local wp
    pcall(function()
        local e = eng()
        if e and type(e.GetWaypoint) == "function" then wp = e.GetWaypoint() end
    end)
    if type(wp) ~= "table" then return nil end
    local wx, wy = convert(wp)
    if not (wx and wy) then return nil end
    -- convert() keeps only x, y; the continent says which map those are on.
    local cont
    pcall(function() cont = ps().Compat.MapToWorld(wp.map, wp.x, wp.y, wp.f) end)
    return { x = wx, y = wy, z = num(wp.z), mapId = num(cont) }
end

-- Registration: classic_beta only, and only once the registry exists.
function P.Register()
    local GS = AA.GuideSource
    if not GS then return false end
    local f
    pcall(function() f = AA.Flavour and AA.Flavour:Get() end)
    if f ~= "classic_beta" then return false end
    return GS:Register(P)
end

-- === A HOT LOAD MUST REPLACE THE REGISTERED TABLE (2026-11-22) ==============
-- Measured live on Pal and Hunt after Host:Require of this file: AA.Polestar was
-- the new table, but the guide registry (AA.GuideSource, which AA.Guide() and the
-- quest engine read) still held the table from the first load -- so the route
-- ran the OLD StepAction / WaitingOn and the fix never showed. load_engine calls
-- P.Register() only once, at boot; a reload of this file re-registers itself
-- when (and only when) an earlier table is registered under the same id.
do
    local GS = AA.GuideSource
    local had
    pcall(function() had = GS and GS.Get and GS:Get(P.id) end)
    if type(had) == "table" and had ~= P then
        local ok, r = pcall(P.Register)
        log("Info", "reloaded: the guide registry now holds this build of the adapter (%s)",
            tostring(ok and r))
    end
end

AA.Polestar = P
return P
