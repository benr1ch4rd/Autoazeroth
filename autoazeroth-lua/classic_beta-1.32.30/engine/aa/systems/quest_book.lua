-- aa/systems/quest_book.lua -- AA.QuestBook: one record per quest the bot knows.
--
-- Owner, 2026-10-20: "for every quest the bot should remember what step it came
-- from, so it could go back etc... the bot should know everything about the
-- quest tbh" -- and then: "every quest it picks up it should know 100%".
--
-- Until this file the quest engine GUESSED where a quest came from: the timed
-- quest retry scanned the guide for "a step that turns it in", the pick-up-first
-- rule looked back at most 80 steps for an accept, the area code rebuilt its own
-- quest -> goto table. Each guess was its own scan with its own blind spots.
-- This is the one place that knows, built once per guide:
--
--   STATIC (rebuilt from the loaded RXP guide, never saved)
--     id, title
--     accepts[]  { guide, step, how = npc|object|item|auto, giver, givers,
--                  wx, wy, radius, objects, item }   -- where it starts
--     work[]     { step, objectives[], mobs, targets, objects, use, unitscan, talkFirst,
--                  gotos[] }                            -- where it is worked
--     turnins[]  { guide, step, giver, givers, wx, wy, radius, objects }
--     prereq     the quest handed in on the step that gives this one
--     next[]     the quests given on the step that takes this one
--     circles[]  every goto of every step naming it (the quest's "blob")
--
--   LIVE (the quest log, read once a second, SAVED per character profile so a
--   /reload keeps it; dropped 12 h after it was last touched)
--     state      inlog | failed | done | gone
--     accepted   when, where, from whom (a target / npc name if one was up)
--     timed      C_QuestLog.GetTimeAllowed's total (measured: an untimed
--                quest answers nothing at all; 95805 answered 600)
--     progress   "3/8 1/1", each change noted
--     fails, retry phase (QuestEngine's timed-quest retry), deaths
--     history[]  { t, e, d } -- accepted, progress, failed, abandoned,
--                re-accepted, step passed, died, turned in (time spent)
--
-- A QUEST THE GUIDE DOES NOT KNOW (picked up by hand, or one this guide only
-- hands in) is filled from FOREVER data: RXP's own cross-guide index
-- (RXP.pickUpList / RXP.turnInList -- every loaded Forever guide's step that
-- gives / takes it, measured 2026-10-20: 62 of the 63 quests 06-12 Mulgore
-- names, with the raw step and its elements), then the log's own objectives
-- and the map pin. Never TrinityCore, never this repo's retail data. Whatever
-- is still unknown after that is said ONCE, in a Warn that names the fields.
--
-- A NIL IS A QUESTION. An unreadable log changes nothing; "not in the log" is
-- only ever concluded from a log that was read.
local Host, AA = ...

-- The active Guide Provider's reader; AA.RXP itself by default (and when AA.Guide is absent).
local function guide() return (AA.Guide and AA.Guide()) or AA.RXP end

local QB = {
    name = "QuestBook",
    CFG = "quest.book",        -- not quest.engine.*: that namespace is the Settings page's
    KEEP_SECS = 12 * 3600,     -- a finished / dropped quest's live record is kept this long
    POLL = 1,                  -- seconds between log reads
    SAVE_GAP = 5,              -- seconds between profile writes
    HIST_MAX = 40,             -- history lines kept per quest
    GOTO_YD = 40,              -- a goto with no radius of its own (QuestEngine.AREA.gotoYd)
    PIN_YD = 60,               -- the map pin's circle (QuestEngine.AREA.pinYd)
}

local function now()
    local t
    pcall(function() t = GetTime() end)
    return type(t) == "number" and t or 0
end

local function epoch()
    local t
    pcall(function() t = tonumber(time and time()) end)
    return t
end

local function unwrap(v)
    if AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
        return nil
    end
    return v
end

local function unum(v)
    local r = unwrap(v)
    return tonumber(r)
end

local function str(v)
    v = unwrap(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

-- "06-12 Mulgore" and RXP's index's "6-12 Mulgore" are the same guide.
function QB.SameGuide(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    local function n(s) return (s:gsub("^0+(%d)", "%1"):gsub("%-0+(%d)", "-%1"):lower()) end
    return n(a) == n(b)
end

-- === THE STATIC HALF: ONE GUIDE IN, RECORDS OUT (PURE) =====================

local function titleOf(d)
    local t = str(d.title)
    if t then return t end
    local x = str(d.text)
    if not x then return nil end
    x = x:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    return x:match("^Accept (.+)$") or x:match("^Turn in (.+)$")
end

local function names(step, kind)
    local out, seen = {}, {}
    for _, d in ipairs(step.directives or {}) do
        if d.kind == kind and type(d.names) == "table" then
            for _, n in ipairs(d.names) do
                if not seen[n] then seen[n] = true; out[#out + 1] = n end
            end
        end
    end
    return #out > 0 and out or nil
end

local function stepGotos(step)
    local out = {}
    for _, d in ipairs(step.directives or {}) do
        if (d.kind == "goto" or d.kind == "waypoint") and d.wx and d.wy then
            out[#out + 1] = { x = d.wx, y = d.wy, r = tonumber(d.radius) or QB.GOTO_YD }
        end
    end
    return out
end

-- Who / where for the directive at `k` of `step`, by the adapter's own pairing.
local function party(step, k, R)
    local out = {}
    pcall(function()
        if R and R.GiverFor then out.giver = R.GiverFor(step, k) end
        if R and R.GiversFor then out.givers = R.GiversFor(step, out.giver) end
        local g = R and R.GotoFor and R.GotoFor(step, k)
        if g then out.wx, out.wy, out.radius = g.wx, g.wy, g.radius end
    end)
    -- No `.target`: a patrolling NPC is named by `.unitscan` and the guide's
    -- FRIENDLY colour (06-12 Mulgore steps 113 / 129, "Talk to Morin -- he
    -- patrols along the eastern road").
    if not out.giver then
        out.giver = (names(step, "unitscan") or {})[1]
            or (type(step.friendlyNames) == "table" and step.friendlyNames[1]) or nil
        if out.giver then out.givers = { out.giver } end
    end
    if out.givers and #out.givers == 0 then out.givers = nil end
    if type(step.objects) == "table" then out.objects = step.objects end
    return out
end

local function newRec(recs, q)
    local r = recs[q]
    if not r then
        r = { id = q, accepts = {}, work = {}, turnins = {}, circles = {}, next = {} }
        recs[q] = r
    end
    return r
end

-- recs[qid] for one guide's NORMALISED steps (RXP.NormaliseStep). `R` is the
-- adapter (for its giver pairing); `steps` may have holes.
function QB.Build(steps, guideName, R, count)
    local recs = {}
    local n = count or #steps
    for i = 1, n do
        local s = steps[i]
        local ds = type(s) == "table" and s.directives
        if type(ds) == "table" then
            local gotos = stepGotos(s)
            local mobs = names(s, "mob") or s.enemyNames
            local targets = names(s, "target")
            local useId
            local gossip = false
            for _, d in ipairs(ds) do
                if d.kind == "use" and d.itemId and not useId then useId = d.itemId end
                if d.kind == "gossip" then gossip = true end
            end
            local turnHere, named = {}, {}
            for k, d in ipairs(ds) do
                local q = d.questId
                if q and d.kind == "turnin" then turnHere[#turnHere + 1] = q end
                if q and (d.kind == "accept" or d.kind == "turnin" or d.kind == "complete"
                          or d.kind == "collect") then
                    local r = newRec(recs, q)
                    r.title = r.title or titleOf(d)
                    named[q] = true
                    if d.kind == "accept" then
                        local a = party(s, k, R)
                        a.guide, a.step = guideName, i
                        -- A quest started by an item: the collect on the same
                        -- step names it (01-06 Mulgore step 25, Dirt-stained Map).
                        for _, c in ipairs(ds) do
                            if c.kind == "collect" and c.questId == q and (c.itemId or c.itemName) then
                                a.item = { id = c.itemId, name = c.itemName }
                                break
                            end
                        end
                        a.how = (a.giver and "npc") or (a.objects and "object")
                            or ((a.item or useId) and "item") or "auto"
                        if not a.item and useId and a.how == "item" then a.item = { id = useId } end
                        r.accepts[#r.accepts + 1] = a
                        -- The chain: a quest handed in on this step, earlier.
                        for _, tq in ipairs(turnHere) do
                            if tq ~= q then
                                r.prereq = r.prereq or tq
                                local tr = newRec(recs, tq)
                                local seen = false
                                for _, x in ipairs(tr.next) do if x == q then seen = true end end
                                if not seen then tr.next[#tr.next + 1] = q end
                            end
                        end
                    elseif d.kind == "turnin" then
                        local t = party(s, k, R)
                        t.guide, t.step = guideName, i
                        r.turnins[#r.turnins + 1] = t
                    else
                        -- complete / collect. A collect for a quest the SAME
                        -- step gives is the item that starts it, not work.
                        local startsIt = false
                        if d.kind == "collect" then
                            for _, a in ipairs(ds) do
                                if a.kind == "accept" and a.questId == q then startsIt = true end
                            end
                        end
                        if not startsIt then
                            local w = r.work[#r.work]
                            if not (w and w.step == i) then
                                w = { step = i, objectives = {}, mobs = mobs, targets = targets,
                                      objects = s.lootNames, use = useId, unitscan = names(s, "unitscan"),
                                      talkFirst = (gossip and targets) and true or nil, gotos = gotos }
                                r.work[#r.work + 1] = w
                            end
                            w.objectives[#w.objectives + 1] = { kind = d.kind, objective = d.objective,
                                itemId = d.itemId, itemName = d.itemName, qty = d.qty,
                                optional = d.optional }
                        end
                    end
                end
            end
            -- The quest's blob: every goto of every step that names it
            -- (the rule QuestEngine:_guideQuestCircles used, 57745fad).
            for q in pairs(named) do
                local r = recs[q]
                for _, c in ipairs(gotos) do r.circles[#r.circles + 1] = c end
            end
        end
    end
    return recs
end

-- === FOREVER'S CROSS-GUIDE INDEX ===========================================
--
-- RXP.pickUpList[qid] / RXP.turnInList[qid]: { { name = guide, group, step =
-- raw step with elements }, ... } -- every loaded Forever guide's step that
-- gives / takes the quest. Raw steps from guides RXP has not opened carry no
-- `index`, so `step` is nil there and the guide's NAME is what is known.
-- Replaceable for the offline test (the captured index).
function QB.IndexSource(kind)
    local G = AA.Host.RXP
    if type(G) ~= "table" then return nil end
    local t = G[kind == "accept" and "pickUpList" or "turnInList"]
    return type(t) == "table" and t or nil
end

-- The first index entry for `q` (kind accept | turnin) in a guide OTHER than
-- `curGuide`, as an accepts[] / turnins[] entry; nil when none.
function QB.FromIndex(q, kind, curGuide, R)
    local L = QB.IndexSource(kind)
    local ents = L and L[q]
    if type(ents) ~= "table" then return nil end
    for _, e in ipairs(ents) do
        local raw = type(e) == "table" and e.step
        if type(raw) == "table" and not QB.SameGuide(e.name, curGuide) then
            local s
            pcall(function() s = R and R.NormaliseStep and R.NormaliseStep(raw, tonumber(raw.index)) end)
            if type(s) == "table" and type(s.directives) == "table" then
                for k, d in ipairs(s.directives) do
                    if d.questId == q and d.kind == kind then
                        local p = party(s, k, R)
                        p.guide, p.step, p.source = e.name, tonumber(raw.index), "forever index"
                        p.title = titleOf(d)
                        if kind == "accept" then
                            p.how = (p.giver and "npc") or (p.objects and "object") or "auto"
                        end
                        return p
                    end
                end
            end
        end
    end
    return nil
end

-- === THE LIVE HALF ==========================================================

-- { [id] = { id, title, failed, total, elapsed, objectives } }, or nil when the
-- log cannot be read at all.
function QB._readLog()
    local C = C_QuestLog
    if not (C and C.GetNumQuestLogEntries and C.GetInfo) then return nil end
    local okN, n = pcall(function() return unum((C.GetNumQuestLogEntries())) end)
    if not (okN and type(n) == "number") then return nil end
    local out = {}
    for i = 1, n do
        pcall(function()
            local info = C.GetInfo(i)
            if type(info) ~= "table" or unwrap(info.isHeader) == true then return end
            local id = unum(info.questID)
            if not id or id == 0 then return end
            local e = { id = id, title = str(info.title) }
            pcall(function() e.failed = C.IsFailed and unwrap(C.IsFailed(id)) == true end)
            pcall(function()
                if C.GetTimeAllowed then
                    local total, elapsed = C.GetTimeAllowed(id)
                    e.total, e.elapsed = unum(total), unum(elapsed)
                end
            end)
            pcall(function()
                if AA.QuestState and AA.QuestState.Objectives then
                    e.objectives = AA.QuestState:Objectives(id)
                end
            end)
            out[id] = e
        end)
    end
    return out
end

-- true / false / nil (unreadable).
function QB._turnedIn(id)
    local v
    pcall(function()
        local C = C_QuestLog
        if C and C.IsQuestFlaggedCompleted then v = unwrap(C.IsQuestFlaggedCompleted(id)) end
    end)
    if v == true or v == false then return v end
    return nil
end

local function progressOf(objs)
    if type(objs) ~= "table" or #objs == 0 then return nil end
    local p = {}
    for i = 1, #objs do
        p[i] = string.format("%d/%d", tonumber(objs[i].fulfilled) or 0, tonumber(objs[i].required) or 0)
    end
    return table.concat(p, " ")
end

-- The guide: rebuilt when the loaded one changes.
function QB:_syncGuide()
    local R = guide()
    local g, name
    pcall(function()
        g = R and R.RawGuide and R.RawGuide()
        local gi = R and R.GuideInfo and R:GuideInfo()
        name = gi and gi.name
    end)
    if not g then return self._static end
    if self._guideRaw == g and self._static then return self._static end
    local steps, n = {}, 0
    pcall(function()
        n = R:StepCount() or 0
        for i = 1, n do steps[i] = R:Step(i, true) end
    end)
    self._static = QB.Build(steps, name, R, n)
    self._guideRaw, self._guideName = g, name
    return self._static
end

-- Saved live records, by id.
function QB:_dynAll()
    if self._dyn then return self._dyn end
    local d = {}
    pcall(function()
        local all = AA.Config and AA.Config:Get(QB.CFG, nil)
        if type(all) ~= "table" then return end
        local t = epoch()
        for k, v in pairs(all) do
            local id = tonumber(k)
            if id and type(v) == "table" then
                local stale = t and type(v.at) == "number" and (t - v.at) > QB.KEEP_SECS
                    and v.st ~= "inlog" and v.st ~= "failed"
                if not stale then d[id] = v end
            end
        end
    end)
    self._dyn = d
    return d
end

function QB:_save(force)
    if not self._dirty then return end
    local t = now()
    if not force and self._savedAt and (t - self._savedAt) < QB.SAVE_GAP then return end
    self._savedAt, self._dirty = t, false
    local out = {}
    for id, v in pairs(self:_dynAll()) do out[tostring(id)] = v end
    pcall(function() if AA.Config and AA.Config.Set then AA.Config:Set(QB.CFG, out) end end)
end

function QB:_dynFor(id)
    local all = self:_dynAll()
    local d = all[id]
    if not d then d = { h = {} }; all[id] = d end
    if type(d.h) ~= "table" then d.h = {} end
    return d
end

-- Write one history line for quest `id`. `ev` a short word, `detail` free text.
function QB:Note(id, ev, detail)
    id = tonumber(id)
    if not id then return end
    local d = self:_dynFor(id)
    local h = d.h
    h[#h + 1] = { t = epoch(), e = tostring(ev), d = detail ~= nil and tostring(detail) or nil }
    while #h > QB.HIST_MAX do table.remove(h, 1) end
    d.at = epoch()
    self._dirty = true
    if AA.Log and AA.Log.Debug then
        AA.Log:Debug("QuestBook", "quest %d: %s%s", id, tostring(ev), detail and (": " .. tostring(detail)) or "")
    end
end

-- Every quest a guide step names gets `ev` noted (the engine passing a step).
function QB:NoteStep(idx, ev, detail)
    local s = self:_syncGuide()
    if not s then return end
    for id, r in pairs(s) do
        local hit = false
        for _, l in ipairs({ r.accepts, r.work, r.turnins }) do
            for _, e in ipairs(l) do if e.step == idx then hit = true end end
        end
        if hit then self:Note(id, ev, ("step %d%s"):format(idx, detail and (": " .. detail) or "")) end
    end
end

-- === THE RECORD =============================================================

-- The merged record for `id`: guide, then Forever's index, then the log / pin.
-- Never nil for a number (an empty record says what is unknown).
function QB:Get(id)
    id = tonumber(id)
    if not id then return nil end
    local static = self:_syncGuide() or {}
    local s = static[id]
    local r = { id = id, accepts = {}, work = {}, turnins = {}, circles = {}, next = {}, src = {} }
    if s then
        for k, v in pairs(s) do r[k] = v end
        r.src.guide = self._guideName
    end
    local R = guide()
    -- Forever's index, memoised per guide (a raw step is normalised once).
    local memo = self._idx
    if not memo or memo.guide ~= self._guideName then
        memo = { guide = self._guideName }
        self._idx = memo
    end
    local function fromIndex(kind)
        local key = kind .. id
        if memo[key] == nil then memo[key] = QB.FromIndex(id, kind, self._guideName, R) or false end
        return memo[key] or nil
    end
    if #r.accepts == 0 then
        local a = fromIndex("accept")
        if a then r.accepts = { a }; r.src.accept = "forever index"; r.title = r.title or a.title end
    end
    if #r.turnins == 0 then
        local t = fromIndex("turnin")
        if t then r.turnins = { t }; r.src.turnin = "forever index"; r.title = r.title or t.title end
    end
    local d = (self._dyn or self:_dynAll())[id]
    r.live = d
    local L = self._log and self._log[id]
    if L then
        r.title = r.title or L.title
        r.objectivesLive = L.objectives
        r.timed = (L.total and L.total > 0) and L.total or false
    elseif d and d.timed then
        r.timed = d.timed
    end
    if not r.title then
        pcall(function()
            local C = C_QuestLog
            if C and C.GetTitleForQuestID then r.title = str(C.GetTitleForQuestID(id)) end
        end)
    end
    return r
end

-- The step of the CURRENT guide that gives `id`: the last pick-up before the
-- first step that works or hands it in (a quest re-offered later in the guide
-- is not the one to go back to), else the first. idx, entry -- or nil.
function QB:AcceptStep(id)
    local r = self:Get(id)
    if not r then return nil end
    local firstWork
    for _, w in ipairs(r.work) do if not firstWork or w.step < firstWork then firstWork = w.step end end
    for _, t in ipairs(r.turnins) do
        if QB.SameGuide(t.guide, self._guideName) and t.step and (not firstWork or t.step < firstWork) then
            firstWork = t.step
        end
    end
    local best, first
    for _, a in ipairs(r.accepts) do
        if a.step and QB.SameGuide(a.guide, self._guideName) then
            first = first or a
            if firstWork and a.step <= firstWork and (not best or a.step > best.step) then best = a end
        end
    end
    local a = best or first
    if a then return a.step, a end
    return nil, r.accepts[1]
end

-- The current guide's steps that work `id`, in order.
function QB:WorkSteps(id)
    local r = self:Get(id)
    local out = {}
    for _, w in ipairs(r and r.work or {}) do out[#out + 1] = w.step end
    return out
end

-- The current guide's step that hands `id` in (the first), and its entry.
function QB:TurnInStep(id)
    local r = self:Get(id)
    for _, t in ipairs(r and r.turnins or {}) do
        if t.step and QB.SameGuide(t.guide, self._guideName) then return t.step, t end
    end
    return nil, r and r.turnins[1]
end

-- The guide's circles for `id` (no pin). The area code's piece.
function QB:GuideCircles(id)
    local s = (self:_syncGuide() or {})[tonumber(id)]
    return s and s.circles or {}
end

-- The quest's area: the guide's circles, the map pin, and -- for a quest with
-- neither (a delivery) -- where it is handed in.
function QB:Area(id)
    local r = self:Get(id)
    local out = {}
    for _, c in ipairs(r.circles or {}) do out[#out + 1] = c end
    local wx, wy
    pcall(function()
        if AA.QuestData and AA.QuestData.WorldPos then wx, wy = AA.QuestData:WorldPos(id) end
    end)
    if type(wx) == "number" and type(wy) == "number" then
        out[#out + 1] = { x = wx, y = wy, r = QB.PIN_YD, pin = true }
    end
    if #out == 0 then
        local t = r.turnins[1]
        if t and t.wx then out[1] = { x = t.wx, y = t.wy, r = tonumber(t.radius) or QB.GOTO_YD } end
    end
    return out
end

-- The fields of the record that are UNKNOWN. `live` = the quest is in the log
-- (then the log's objectives and the timer are expected too).
function QB.Missing(r, live)
    local miss = {}
    if not r.title then miss[#miss + 1] = "title" end
    local a = r.accepts[1]
    local acceptKnown = a ~= nil or (r.live and r.live.from ~= nil)
    if not acceptKnown then miss[#miss + 1] = "accept (where it starts)" end
    if a and a.how == "npc" and not a.giver then miss[#miss + 1] = "accept giver" end
    if #r.turnins == 0 then miss[#miss + 1] = "turn-in (where it ends)"
    elseif not (r.turnins[1].giver or r.turnins[1].objects) then miss[#miss + 1] = "turn-in giver" end
    -- Objectives: the guide's work steps, or the log's list (empty is an
    -- answer: no objectives), or a guide that hands it in with nothing to do.
    local objKnown = #r.work > 0 or type(r.objectivesLive) == "table"
        or (not live and #r.turnins > 0)
    if not objKnown then miss[#miss + 1] = "objectives" end
    local hasArea = #(r.circles or {}) > 0 or (r.turnins[1] and r.turnins[1].wx) or (a and a.wx)
    if not hasArea then miss[#miss + 1] = "area" end
    if live and r.timed == nil then miss[#miss + 1] = "timer" end
    return miss
end

-- Said once per quest (saved): what of its record did not come from the guide,
-- and what is still unknown.
function QB:_audit(id)
    local r = self:Get(id)
    local d = self:_dynFor(id)
    if d.warned then return r end
    local miss = QB.Missing(r, true)
    local filled = {}
    if r.src.accept then filled[#filled + 1] = "accept from " .. r.src.accept end
    if r.src.turnin then filled[#filled + 1] = "turn-in from " .. r.src.turnin end
    if #r.work == 0 and type(r.objectivesLive) == "table" and #r.objectivesLive > 0 then
        filled[#filled + 1] = "objectives from the quest log"
    end
    if #(r.circles or {}) == 0 and #self:Area(id) > 0 then filled[#filled + 1] = "area from the map pin / turn-in" end
    if #miss > 0 or (not r.src.guide and #filled > 0) then
        d.warned = true
        self._dirty = true
        AA.Log:Warn("QuestBook", "quest %s (%d)%s: unknown %s%s.", tostring(r.title or "?"), id,
            r.src.guide and "" or " is not in the loaded guide",
            #miss > 0 and table.concat(miss, ", ") or "nothing",
            #filled > 0 and ("; filled: " .. table.concat(filled, "; ")) or "")
    end
    return r
end

-- === THE TICK ===============================================================

function QB:Tick()
    local t = now()
    if self._tickAt and (t - self._tickAt) < QB.POLL then return end
    self._tickAt = t
    self:_syncGuide()
    local log = QB._readLog()
    if not log then return end          -- unreadable: nothing concluded
    self._log = log
    local dyn = self:_dynAll()
    local primed = self._primed
    for id, e in pairs(log) do
        local d = dyn[id]
        local fresh = not d or (d.st ~= "inlog" and d.st ~= "failed")
        d = self:_dynFor(id)
        if fresh then
            local was = d.st
            d.st = "inlog"
            d.acc = epoch()
            if was == "gone" or was == "done" then
                self:Note(id, "re-accepted")
            elseif primed then
                local who
                pcall(function()
                    who = str(UnitName("npc")) or str(UnitName("target"))
                end)
                local x, y
                pcall(function() x, y = Host.ObjectPosition("player") end)
                d.from = { x = unum(x), y = unum(y), npc = who }
                self:Note(id, "accepted", who and ("from " .. who) or nil)
            else
                d.from = d.from or { atLoad = true }
                self:Note(id, "in the log at load")
            end
            self:_audit(id)
        end
        if e.total and e.total > 0 then d.timed = e.total end
        if e.failed and d.st ~= "failed" then
            d.st = "failed"
            self:Note(id, "failed", (e.total and e.total > 0) and "the timer ran out" or "the quest failed")
        end
        local p = progressOf(e.objectives)
        if p and p ~= d.p then
            if d.p then self:Note(id, "progress", p) end
            d.p = p
            self._dirty = true
        end
    end
    for id, d in pairs(dyn) do
        if (d.st == "inlog" or d.st == "failed") and not log[id] then
            local done = QB._turnedIn(id)
            if done == true then
                d.st = "done"
                local spent = (d.acc and epoch()) and (epoch() - d.acc) or nil
                self:Note(id, "turned in", spent and ("%d min after it was accepted"):format(math.floor(spent / 60)) or nil)
            elseif done == false then
                d.st = "gone"
                self:Note(id, "left the log", "abandoned")
            end
        end
    end
    local dead
    pcall(function() dead = AA.SafeBool and AA.SafeBool(nil, UnitIsDeadOrGhost, "player") end)
    if dead == true and not self._wasDead then
        for id, d in pairs(dyn) do
            if d.st == "inlog" or d.st == "failed" then
                d.deaths = (d.deaths or 0) + 1
                self:Note(id, "died")
            end
        end
    end
    if dead == true or dead == false then self._wasDead = dead end
    self._primed = true
    self:_save()
end

-- === THE TIMED-QUEST RETRY'S MEMORY (QuestEngine) ===========================

function QB:Fails(id) local d = (self:_dynAll())[tonumber(id)]; return d and d.fails or 0 end

function QB:AddFail(id, why)
    local d = self:_dynFor(tonumber(id))
    d.fails = (d.fails or 0) + 1
    self:Note(id, "failure counted", ("%d -- %s"):format(d.fails, tostring(why)))
    self:_save(true)
    return d.fails
end

-- The retry phase for `id` (nil | abandon | accept | work | held | stuck), or
-- set it when `phase` is given ("" clears).
function QB:Retry(id, phase)
    id = tonumber(id)
    if not id then return nil end
    if phase == nil then
        local d = (self:_dynAll())[id]
        return d and d.retry or nil
    end
    local d = self:_dynFor(id)
    if phase == "" then phase = nil end
    if d.retry ~= phase then
        d.retry = phase
        self:Note(id, "retry", phase or "cleared")
        self:_save(true)
    end
    return phase
end

-- Every quest with a retry phase, { [id] = phase }.
function QB:Retries()
    local out = {}
    for id, d in pairs(self:_dynAll()) do if d.retry then out[id] = d.retry end end
    return out
end

-- === /aa quest <id> =========================================================

local function fmtXY(x, y) return (x and y) and string.format("%.0f, %.0f", x, y) or "?" end

function QB:Describe(id)
    local r = self:Get(id)
    if not r then return { "usage: /aa quest <id>" } end
    local L = {}
    L[#L + 1] = string.format("quest %d: %s%s", r.id, tostring(r.title or "?"),
        r.timed and string.format(" [TIMED %ds]", r.timed) or "")
    for _, a in ipairs(r.accepts) do
        L[#L + 1] = string.format("  accept: %s step %s, %s %s at %s%s", tostring(a.guide),
            tostring(a.step or "?"), tostring(a.how), tostring(a.giver or (a.objects and a.objects[1])
            or (a.item and (a.item.name or a.item.id)) or ""), fmtXY(a.wx, a.wy),
            a.source and (" (" .. a.source .. ")") or "")
    end
    for _, w in ipairs(r.work) do
        local o = {}
        for _, x in ipairs(w.objectives) do
            o[#o + 1] = x.kind .. (x.itemName and (" " .. x.itemName) or "") .. (x.qty and ("x" .. x.qty) or "")
                .. (x.objective and ("#" .. x.objective) or "")
        end
        L[#L + 1] = string.format("  work: step %d -- %s%s%s, %d goto(s)", w.step, table.concat(o, ", "),
            w.mobs and (" | mobs " .. table.concat(w.mobs, "/")) or "",
            w.objects and (" | objects " .. table.concat(w.objects, "/")) or "", #(w.gotos or {}))
    end
    for _, t in ipairs(r.turnins) do
        L[#L + 1] = string.format("  turn in: %s step %s, %s at %s%s", tostring(t.guide), tostring(t.step or "?"),
            tostring(t.giver or (t.objects and t.objects[1]) or "?"), fmtXY(t.wx, t.wy),
            t.source and (" (" .. t.source .. ")") or "")
    end
    if r.prereq then L[#L + 1] = "  after: " .. r.prereq end
    if #r.next > 0 then L[#L + 1] = "  leads to: " .. table.concat(r.next, ", ") end
    L[#L + 1] = string.format("  area: %d circle(s)", #self:Area(id))
    local d = r.live
    if d then
        L[#L + 1] = string.format("  live: %s, fails %d, retry %s, deaths %d, progress %s", tostring(d.st),
            d.fails or 0, tostring(d.retry or "-"), d.deaths or 0, tostring(d.p or "-"))
        for _, h in ipairs(d.h or {}) do
            L[#L + 1] = string.format("    %s %s%s", h.t and date and date("%H:%M:%S", h.t) or "?",
                tostring(h.e), h.d and (" -- " .. h.d) or "")
        end
    end
    local miss = QB.Missing(r, d and (d.st == "inlog" or d.st == "failed"))
    L[#L + 1] = "  unknown: " .. (#miss > 0 and table.concat(miss, ", ") or "nothing")
    return L
end

local function command(input)
    local cmd, arg = tostring(input or ""):lower():match("^%s*(%S+)%s*(%S*)")
    if cmd ~= "quest" then return end
    local id = tonumber(arg)
    if not id then
        AA.Log:Info("QuestBook", "usage: /aa quest <id>")
        return
    end
    pcall(function() QB:Tick() end)
    for _, line in ipairs(QB:Describe(id)) do AA.Log:Info("QuestBook", "%s", line) end
end
QB.Command = command
if AA.Commands and AA.Commands.Register then
    pcall(function() AA.Commands:Register(command) end)
end

-- THE LIVE-RECORD CACHE BELONGS TO ONE PROFILE. _dynAll builds it lazily from
-- AA.Config and _save writes the WHOLE cache back, so a cache first read before
-- the character's profile finished loading (empty) was written over the real
-- saved records at the next _save -- and a profile switch kept the old
-- character's records. Dropped when the profile changes; the next read rebuilds
-- from the profile now in force. Unsaved notes made against the old profile are
-- dropped with it (they were about the old profile's quests).
function QB:_onProfileChanged()
    self._dyn = nil
    self._dirty = false
end
if AA.Events and AA.Events.On then
    AA.Events:On("CONFIG_PROFILE_CHANGED", function()
        pcall(function() QB:_onProfileChanged() end)
    end)
end

AA.QuestBook = QB
return QB
