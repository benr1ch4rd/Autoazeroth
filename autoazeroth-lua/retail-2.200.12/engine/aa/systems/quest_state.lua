-- aa/systems/quest_state.lua
-- The single taint-safe read facade over the quest LOG for leveling questing.
-- "tables of functions in, tables of plain values out" -- every WoW-API read is
-- laundered, every getter has a fail-safe default, nothing here mutates state.
-- Spec: docs/superpowers/specs/2026-08-27-data-driven-questing-design.md sec 4.
local Host, AA = ...

local QuestState = { name = "QuestState" }

local function ql() return AA.Host.C_QuestLog end
local function cmap() return AA.Host.C_Map end

-- Enumerate accepted, non-header quests currently in the log. Empty list if the
-- API is absent -- callers never guard for nil.
function QuestState:Log()
    local out = {}
    local L = ql()
    if not (L and L.GetNumQuestLogEntries) then return out end
    local nok, nraw = pcall(L.GetNumQuestLogEntries)
    local n = (nok and AA.UnwrapNum(nraw)) or 0
    for i = 1, n do
        local info
        if L.GetInfo then local iok, ir = pcall(L.GetInfo, i); info = (iok and ir) or nil end
        if type(info) == "table"
            and not AA.SafeBool(false, function() return info.isHeader end) then
            local qid = AA.UnwrapNum(info.questID)
            if qid then
                local title = AA.Unwrap(info.title)
                if (not title or title == "") and L.GetTitleForQuestID then
                    local tok, t = pcall(L.GetTitleForQuestID, qid)
                    if tok then title = AA.Unwrap(t) end
                end
                out[#out + 1] = {
                    questID = qid,
                    title = title or "",
                    isComplete = AA.SafeBool(false, function()
                        return L.IsComplete and L.IsComplete(qid) end),
                    readyForTurnIn = AA.SafeBool(false, function()
                        return L.ReadyForTurnIn and L.ReadyForTurnIn(qid) end),
                }
            end
        end
    end
    return out
end

-- Per-objective read. type/text may be nil (unreadable); counts default 0;
-- finished defaults false (fail-safe: never report done on an unreadable flag).
-- The numeric compare (fulfilled/required) never touches the secret boolean.
function QuestState:Objectives(questID)
    local out = {}
    local L = ql()
    local fn = L and L.GetQuestObjectives
    if type(fn) ~= "function" then return out end
    local okc, objs = pcall(fn, questID)
    if not okc or type(objs) ~= "table" then return out end
    for i = 1, #objs do
        local o = objs[i]
        if type(o) == "table" then
            out[#out + 1] = {
                index = i,
                type = AA.Unwrap(o.type),
                text = AA.Unwrap(o.text),
                fulfilled = AA.UnwrapNum(o.numFulfilled) or 0,
                required = AA.UnwrapNum(o.numRequired) or 0,
                finished = AA.SafeBool(false, function() return o.finished end),
            }
        end
    end
    return out
end

-- A level-gated auto-quest ("Level 11") has no actionable objective: either no
-- objectives at all, or every objective is 0-required with no type. Such quests
-- must be recognized so the FSM skips WORK and only turns them in.
-- `objs` is an optional already-read objective list for this quest. The caller
-- that matters (quest_engine's _snapshot) has just read them, and without this
-- parameter this function read them a SECOND time -- one extra
-- C_QuestLog.GetQuestObjectives per quest per tick, for the identical answer.
function QuestState:IsAutoQuest(questID, objs)
    objs = (type(objs) == "table") and objs or self:Objectives(questID)
    if #objs == 0 then return true end
    for i = 1, #objs do
        local o = objs[i]
        if (o.required or 0) > 0 then return false end
        if o.type and o.type ~= "" then return false end
    end
    return true
end

-- Status predicates, each fail-safe to its SAFE polarity. SafeBool collapses
-- secret/nil/error/absent to the DEFAULT, so the default IS the fail-safe -- which
-- is why IsOnQuest's must be the OPPOSITE of the others, giving the FSM (spec
-- sec 6) a coherent single-oracle:
--   IsOnQuest -> default TRUE. Unknown -> assume STILL on quest, so an "advance,
--     left the log?" check reading `IsOnQuest(qid) == false` is a GENUINE gone
--     signal: a transient unreadable read yields true, not false, and can never
--     abandon a live quest (fail-CLOSED for advance).
--   IsComplete / IsReadyForTurnIn / IsFlaggedCompleted -> default FALSE. Unknown
--     -> not-done/not-flagged, so a "skip, already done?" check does NOT skip on
--     an unreadable read (fail-CLOSED for skip).
local function pred(L, name, qid, default)
    return AA.SafeBool(default, function()
        return L and L[name] and L[name](qid)
    end)
end

function QuestState:IsOnQuest(questID)        return pred(ql(), "IsOnQuest", questID, true) end
function QuestState:IsComplete(questID)       return pred(ql(), "IsComplete", questID, false) end
function QuestState:IsReadyForTurnIn(questID) return pred(ql(), "ReadyForTurnIn", questID, false) end
function QuestState:IsFlaggedCompleted(questID) return pred(ql(), "IsQuestFlaggedCompleted", questID, false) end

-- === THE REAL STATE OF ONE QUEST, THREE-VALUED (2026-11-10) ================
--
-- The predicates above collapse "cannot tell" into a safe default, which is
-- right for a skip check and wrong for a TICK: a guide goal ticked off on a
-- defaulted false is never ticked, and one ticked on a defaulted true is a quest
-- skipped. These answer true / false / nil (unreadable: a question, never "no").
-- Used to tick off guide goals the guide addon's own status lags on (classic
-- Polestar step 3, Sten Stoutarm: 233 accepted, still listed as owed).
local function u(v) return AA.Unwrap and AA.Unwrap(v) or v end
local function un(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return type(v) == "number" and v or nil
end

-- Has `qid` been handed in: C_QuestLog.IsQuestFlaggedCompleted.
function QuestState:FlaggedDone(qid)
    if type(qid) ~= "number" then return nil end
    local L = ql()
    local fn = L and L.IsQuestFlaggedCompleted
    if type(fn) ~= "function" then return nil end
    local okc, v = pcall(fn, qid)
    if not okc then return nil end
    v = u(v)
    if v == true then return true end
    if v == false then return false end
    return nil
end

-- One scan of the quest log per GetTime() value: { set = {qid=true}, clean }.
-- `clean` = every row read and no header collapsed, so a quest NOT in `set` is
-- definitely not in the log (a collapsed header hides its quests' rows).
-- GetNumQuestLogEntries counts header rows (questID 0) on classic.
function QuestState:_logScan()
    local L = ql()
    if not (L and type(L.GetNumQuestLogEntries) == "function" and type(L.GetInfo) == "function") then return nil end
    local t
    pcall(function() t = GetTime and GetTime() end)
    local m = self._scanMemo
    if m and t ~= nil and m.at == t and m.L == L then return m.scan end
    local nok, nraw = pcall(L.GetNumQuestLogEntries)
    local n = nok and un(nraw) or nil
    local scan
    if type(n) == "number" then
        scan = { set = {}, clean = true }
        for i = 1, n do
            local iok, info = pcall(L.GetInfo, i)
            if not iok or type(info) ~= "table" then
                scan.clean = false
            else
                local hdr = AA.SafeBool and AA.SafeBool(nil, function() return info.isHeader end)
                local col = AA.SafeBool and AA.SafeBool(false, function() return info.isCollapsed end)
                local q = un(info.questID)
                if hdr == true then
                    if col == true then scan.clean = false end
                elseif type(q) == "number" and q > 0 then
                    scan.set[q] = true
                elseif hdr == nil then
                    scan.clean = false
                end
            end
        end
    end
    self._scanMemo = { at = t, L = L, scan = scan }
    return scan
end

-- Is `qid` in the quest log: the log scan, then GetLogIndexForQuestID /
-- IsOnQuest as second opinions (a positive from any is true; a negative is
-- only definite from a clean scan or IsOnQuest's own false).
function QuestState:InLog(qid)
    if type(qid) ~= "number" or qid <= 0 then return nil end
    local L = ql()
    if not L then return nil end
    local scan = self:_logScan()
    if scan and scan.set[qid] then return true end
    if type(L.GetLogIndexForQuestID) == "function" then
        local okc, v = pcall(L.GetLogIndexForQuestID, qid)
        v = okc and un(v) or nil
        if type(v) == "number" and v > 0 then return true end
    end
    local on
    if type(L.IsOnQuest) == "function" then
        local okc, v = pcall(L.IsOnQuest, qid)
        if okc then v = u(v); if v == true or v == false then on = v end end
    end
    if on == true then return true end
    if scan and scan.clean then return false end
    if on == false then return false end
    return nil
end

-- Every quest POI on one map, as questID -> area, from ONE GetQuestsOnMap
-- call. This is the whole read; ObjectiveArea below is a lookup into it.
--
-- WHY THE WHOLE MAP AT ONCE: quest_engine's _snapshot asks "where is this
-- quest" once per quest per tick, and each ask used to re-run
-- GetBestMapForUnit + a whole-map GetQuestsOnMap and walk the returned array --
-- O(N^2) in log size for data that is identical across all N iterations. With
-- a 20-quest log that is 20 whole-map allocations every 0.4 s. The caller can
-- now take one table and index it.
--
-- Each entry is converted on ITS OWN mapID (see the note inside), so the
-- returned wx/wy are correct for a cross-zone objective.
function QuestState:ObjectiveAreas(uiMapId)
    local out = {}
    local L, M = ql(), cmap()
    if not (L and L.GetQuestsOnMap and M) then return out, nil end
    if not uiMapId then
        if M.GetBestMapForUnit then
            local mok, m = pcall(M.GetBestMapForUnit, "player")
            if mok then uiMapId = AA.UnwrapNum(m) end
        end
    end
    if not uiMapId then return out, nil end
    local okc, qs = pcall(L.GetQuestsOnMap, uiMapId)
    if not okc or type(qs) ~= "table" then return out, uiMapId end
    for i = 1, #qs do
        local q = qs[i]
        if type(q) == "table" then
            local qid = AA.UnwrapNum(q.questID)
            local nx, ny = AA.UnwrapNum(q.x), AA.UnwrapNum(q.y)
            -- EVERY read laundered and EVERY compare inside the launder. The
            -- copy of this lookup that used to live in quest_engine.lua closed
            -- its pcall before the `if q.questID == qid` compare, so a secret
            -- there threw out of _snapshot -> Tick, where the ticker's own
            -- pcall swallowed it with no message: the engine ticked 2.5 times a
            -- second and did nothing at all, forever, with not one line in the
            -- trace. That is why there is one facade and it is this one.
            if qid and nx and ny then
                -- === CONVERT ON THE ENTRY'S OWN MAP, NOT THE ONE WE ASKED ON
                --
                -- Each entry carries its OWN mapID and it is not always the map
                -- you are standing on. MEASURED on this client
                -- (MD/classic_beta/captures/questing.md): quest 61 reported
                -- mapID 1453 (Stormwind) while the player stood on 1429
                -- (Elwynn), and the doc says each entry "must be converted on
                -- THAT map, not the player's". A normalised coordinate means
                -- nothing without the map it belongs to: converted on the wrong
                -- one, a cross-zone objective comes back as a plausible-looking
                -- point in the CURRENT zone and the bot walks to an empty field.
                --
                -- The map we asked on stays the fallback -- it is the only list
                -- we get, and an entry with no mapID of its own belongs to it.
                local entryMap = AA.UnwrapNum(q.mapID)
                local useMap = entryMap or uiMapId
                local area = { uiMapId = uiMapId, entryMapId = entryMap, nx = nx, ny = ny }
                if M.GetWorldPosFromMapPos then
                    -- Returns TWO values: continentID, worldPos (a Vector2DMixin).
                    -- Capture the SECOND (measured live 2026-08-28: ret1=continentID
                    -- 2175, ret2:GetXY = the real world x,y). Both-or-neither so a
                    -- caller can never consume a half coordinate.
                    -- Through Unlock only: called directly it throws (Vector2DMixin).
                    local unlock = AA.Host and AA.Host.Unlock
                    local ok2, _cont, pos = pcall(unlock, M.GetWorldPosFromMapPos, useMap, { x = nx, y = ny })
                    if ok2 and type(pos) == "table" and pos.GetXY then
                        local gok, gx, gy = pcall(function() return pos:GetXY() end)
                        if gok then
                            local wx, wy = AA.UnwrapNum(gx), AA.UnwrapNum(gy)
                            if wx and wy then area.wx, area.wy = wx, wy end
                        end
                    end
                end
                out[qid] = area
            end
        end
    end
    return out, uiMapId
end

-- The objective AREA to travel to. GetNextWaypoint is dead on this build
-- (returns nil, measured 2026-08-28); GetQuestsOnMap is the live "where". Returns
-- normalized nx/ny always, plus world wx/wy when GetWorldPosFromMapPos resolves.
-- nil when the quest has no POI on the map or its coords are unreadable.
function QuestState:ObjectiveArea(questID, uiMapId)
    local areas = self:ObjectiveAreas(uiMapId)
    return areas[questID]
end

AA.QuestState = QuestState
return QuestState
