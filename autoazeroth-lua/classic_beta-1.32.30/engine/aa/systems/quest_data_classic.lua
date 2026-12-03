-- aa/systems/quest_data_classic.lua -- READ-ONLY quest data for Classic Beta.
--
-- Owner: "If we could automate questing that would be fucking sick. But we need
-- working rotations for that". Agreed on the ordering -- so this is the DATA
-- layer only. It reads. It never accepts, turns in, selects a gossip option,
-- targets, moves or acts on the world in any way, and it must stay that way
-- until the open question at the bottom of this header is settled.
--
-- === WHAT THE CLIENT ACTUALLY GIVES US ==================================
--
-- Measured live on Classic Beta 1.60.1.69913 (a level 8 Warlock in Elwynn with
-- 5 real quests in the log -- a positive control, not an empty log). Full
-- findings in MD/classic_beta/captures/questing.md.
--
-- The make-or-break for any quest engine is WHERE to go, and the answer is
-- better than expected: objective coordinates exist and convert exactly to
-- world space. The player's own position round-tripped through the same
-- conversion to -9473.18, 37.19, matching ObjectPosition to two decimals.
--
-- Cross-zone works: quest 61 reports mapID 1453 (Stormwind) while the player
-- stands on 1429 (Elwynn), so every entry is converted on ITS OWN map, never
-- the player's. Getting that wrong would put a Stormwind objective somewhere in
-- Elwynn and look like a pathing bug.
--
-- === THE CAVEAT, STATED UP FRONT ========================================
--
-- THIS IS ONE POINT PER QUEST -- the map pin -- NOT one per objective, and
-- there is NO z coordinate.
--
-- For "kill 8 boars" it is the centre of the intended area, not the location of
-- any particular boar. That is enough to TRAVEL to the right place and hand off
-- to the object-manager search; it is NOT enough to path to a specific
-- objective unit. Ground height must come from the navmesh.
--
-- Nobody reading this later should mistake it for per-objective pathing.
--
-- === NOT VERIFIED -- THE GATE ON THE WHOLE IDEA =========================
--
-- Whether AcceptQuest / CompleteQuest / GetQuestReward /
-- C_GossipInfo.SelectOption work under taint is UNKNOWN. They are NOT in the
-- unlocker's protected table (92 entries, enumerated in the capture doc), so if
-- they are hardware-event-gated there is no unlocker path to them and the bot
-- could travel to objectives and complete them but never pick one up or hand
-- one in -- which is most of the loop.
--
-- They are deliberately NOT called here. Settling it costs one call at a real
-- quest giver, and everything else is downstream of the answer.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function secretunwrap(...)
    local f = (AA and AA.Native and AA.Native.secretunwrap) or (AA and AA.Host and AA.Host.secretunwrap)
    return f(...)
end
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local QuestData = {}

-- === LAUNDERING =========================================================
--
-- MEASURED: quest ids and titles come back PLAIN on this client
-- (issecretvalue(GetInfo.questID) = false). Laundered anyway, at the boundary,
-- per the charter -- "not secret today" is not a guarantee, a secret throws on
-- ARITHMETIC and COMPARISON rather than on the read, and a secret used as a
-- table key poisons the whole table permanently. Doing it here means no caller
-- has to think about it.
local function clean(v)
    if issecretvalue and issecretvalue(v) then return secretunwrap(v) end
    return v
end

local function num(v)
    local u = clean(v)
    return type(u) == "number" and u or nil
end

local function str(v)
    local u = clean(v)
    return type(u) == "string" and u or nil
end

-- Call a client API and launder the first return. A throw reads as nil --
-- never as a value -- so an API that is refused cannot masquerade as an answer.
local function safe(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return clean(v)
end

local function boolOf(v)
    local u = clean(v)
    if u == true then return true end
    if u == false then return false end
    return nil          -- unreadable stays UNREADABLE, never a default
end

-- === THE QUEST LOG ======================================================
--
-- GetNumQuestLogEntries counts HEADER rows too (measured 6 entries for 5
-- quests; entry 1 was the "Elwynn Forest" header). Header rows carry
-- questID = 0, so an id is only trustworthy once isHeader is false.
function QuestData:Log()
    local out = {}
    local Q = C_QuestLog
    if type(Q) ~= "table" then return out end

    local n = num(safe(Q.GetNumQuestLogEntries))
    if not n then return out end

    for i = 1, n do
        local info = safe(Q.GetInfo, i)
        if type(info) == "table" then
            local isHeader = boolOf(info.isHeader)
            local id = num(info.questID)
            -- Both conditions matter: isHeader marks the row, and id 0 is what
            -- a header actually carries. Either alone has let a 0 through.
            if isHeader ~= true and id and id ~= 0 then
                out[#out + 1] = {
                    id             = id,
                    title          = str(info.title),
                    level          = num(info.level),
                    questLogIndex  = num(info.questLogIndex) or i,
                    isComplete     = boolOf(safe(Q.IsComplete, id)),
                    isFailed       = boolOf(safe(Q.IsFailed, id)),
                    -- The call a turn-in step should gate on, per the capture.
                    readyForTurnIn = boolOf(safe(Q.ReadyForTurnIn, id)),
                }
            end
        end
    end
    return out
end

-- === OBJECTIVES =========================================================
--
-- Progress is MACHINE-READABLE here -- numFulfilled / numRequired / finished --
-- so nothing parses the objective text. Text parsing is the usual tax on quest
-- bots and it is not needed on this client.
--
-- Measured shapes: type "item" (objectiveType 1), "event" (10), and "log"
-- (objectiveType nil). A COMPLETED quest can return an EMPTY table -- quest 35
-- did -- so an empty result means "no objectives to track", NOT a failure.
function QuestData:Objectives(questID)
    local out = {}
    local id = num(questID)
    local Q = C_QuestLog
    if not id or type(Q) ~= "table" then return out end

    local objs = safe(Q.GetQuestObjectives, id)
    if type(objs) ~= "table" then return out end

    for i = 1, #objs do
        local ob = objs[i]
        if type(ob) == "table" then
            out[#out + 1] = {
                text          = str(ob.text),
                type          = str(ob.type),
                objectiveType = num(ob.objectiveType),
                numFulfilled  = num(ob.numFulfilled),
                numRequired   = num(ob.numRequired),
                finished      = boolOf(ob.finished),
            }
        end
    end
    return out
end

-- === POSITIONS ==========================================================
--
-- GetQuestsOnMap returns every log quest with its OWN mapID, including ones
-- whose objective is on another map -- measured: asking for map 1429 returned
-- all 5 quests, one of them carrying mapID 1453. So the map passed in acts as
-- the query context, and each entry must then be converted on the map it names.
local function questMapEntries()
    local Q, M = C_QuestLog, C_Map
    if type(Q) ~= "table" or type(M) ~= "table" then return nil end
    local map = num(safe(M.GetBestMapForUnit, "player"))
    if not map then return nil end
    local list = safe(Q.GetQuestsOnMap, map)
    if type(list) ~= "table" then return nil end
    return list
end

-- World x, y and the map the point came from -- or nil.
--
-- NIL MEANS UNKNOWN, NOT ORIGIN. Returning 0,0 would send the bot to the map's
-- corner and look like a navigation failure rather than missing data.
--
-- GetWorldPosFromMapPos returns TWO values, continent FIRST and the position
-- SECOND. Capturing one variable silently gets the continent id instead of a
-- point, which reads as a plausible small number and is completely wrong.
function QuestData:WorldPos(questID)
    local want = num(questID)
    if not want then return nil end

    local list = questMapEntries()
    if not list then return nil end

    for i = 1, #list do
        local e = list[i]
        if type(e) == "table" and num(e.questID) == want then
            local mapID = num(e.mapID)
            local x, y = num(e.x), num(e.y)
            if not (mapID and x and y) then return nil end

            local wx, wy
            pcall(function()
                -- Through Unlock only: called directly it throws (Vector2DMixin).
                local unlock = AA.Host and AA.Host.Unlock
                local _, pos = unlock(C_Map.GetWorldPosFromMapPos, mapID, { x = x, y = y })
                if pos and pos.GetXY then
                    local a, b = pos:GetXY()
                    wx, wy = num(a), num(b)
                end
            end)
            if not (wx and wy) then return nil end
            return wx, wy, mapID
        end
    end
    return nil
end

-- Squared distance to a quest, as the client reckons it. Diagnostic only --
-- it is not a navmesh distance and says nothing about reachability.
function QuestData:DistanceSq(questID)
    local id = num(questID)
    if not id or type(C_QuestLog) ~= "table" then return nil end
    return num(safe(C_QuestLog.GetDistanceSqToQuest, id))
end

-- === DIAGNOSTIC =========================================================
--
-- Named for the question it exists to answer: "what does the bot think it is
-- supposed to be doing, and does it know where to go?"
function QuestData:Describe()
    local log = self:Log()
    if #log == 0 then return "quest log: empty (or unreadable)" end

    local o = { ("quest log: %d quest(s)"):format(#log) }
    for i = 1, #log do
        local q = log[i]
        local wx, wy, map = self:WorldPos(q.id)
        o[#o + 1] = ("  [%s] %s (lvl %s) complete=%s turnIn=%s"):format(
            tostring(q.id), tostring(q.title), tostring(q.level),
            tostring(q.isComplete), tostring(q.readyForTurnIn))
        if wx then
            o[#o + 1] = ("      at %.1f, %.1f on map %s (one point per QUEST, no z)")
                :format(wx, wy, tostring(map))
        else
            o[#o + 1] = "      no position available"
        end
        local objs = self:Objectives(q.id)
        for j = 1, #objs do
            local ob = objs[j]
            o[#o + 1] = ("      obj%d %s %s/%s finished=%s -- %s"):format(
                j, tostring(ob.type), tostring(ob.numFulfilled),
                tostring(ob.numRequired), tostring(ob.finished), tostring(ob.text))
        end
    end
    return table.concat(o, "\n")
end

AA.QuestDataClassic = QuestData
return QuestData
