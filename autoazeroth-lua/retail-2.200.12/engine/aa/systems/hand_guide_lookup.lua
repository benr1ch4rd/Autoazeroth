-- aa/systems/hand_guide_lookup.lua
-- AA.HandGuideLookup: quest titles and objective text for the hand-guide
-- tooling (QuestingV2, Task 4). Reads only standard C_QuestLog calls, each in
-- a pcall, and degrades to nil when one is missing, so it assumes no flavour.
-- Tests: tools/test_hand_guide_lookup.lua.
--
--   L.Title(questID)      -> title|nil, pending   (nil asks the client to load it,
--                                                  once per id per 10 s)
--   L.Objectives(questID) -> {text, numRequired, numFulfilled}[]|nil
--                            nil = unknown (quest not in the log), NOT "none"
--   L.Line(questID)       -> "783 . Title . objective text" (never blocks)
--   L.Mismatch(norm, logObjectives) -> nil|string
local Host, AA = ...
local L = {}
if type(AA) == "table" then AA.HandGuideLookup = L end

local REQUEST_GAP = 10          -- seconds between load requests for one id
local DOT = " \194\183 "        -- middle dot, written as bytes (ASCII source)

-- questID -> { [clock source] = clock value of the baseline }. Values from
-- different sources are never compared with each other.
local lastAsk = {}

local function ql() return C_QuestLog end
-- Throttle clock: GetTime, then _G.time, then os.time (os.* has been nil in the
-- client, so it is guarded), then a per-call counter so the throttle still
-- lapses (as a last resort a window of 10 means 10 counter calls). Every step
-- is pcall'd and only accepted if it returns a number. Returns value, source.
local ticks = 0
local function try(fn)
    if type(fn) ~= "function" then return nil end
    local ok, t = pcall(fn)
    if ok and type(t) == "number" then return t end
    return nil
end
local function now()
    local t = try(GetTime)
    if t then return t, "GetTime" end
    t = try(time)
    if t then return t, "time" end
    if type(os) == "table" then t = try(os.time) end
    if t then return t, "os.time" end
    ticks = ticks + 1
    return ticks, "counter"
end

-- Any non-boolean the client returns can be a Secret Value; launder when the
-- engine helpers exist (they do not in the offline harness).
local function unwrap(v)
    if type(AA) == "table" and type(AA.Unwrap) == "function" then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
        return nil
    end
    return v
end

local function call(name, ...)
    local q = ql()
    local fn = type(q) == "table" and q[name]
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if not ok then return false end
    return true, a
end

function L.Title(questID)
    local ok, t = call("GetTitleForQuestID", questID)
    t = ok and unwrap(t) or nil
    if type(t) == "string" and t ~= "" then return t, false end
    local n, src = now()
    local ask = lastAsk[questID]
    local due
    if ask == nil then
        due = true                               -- never asked for this id
    else
        local last = ask[src]
        if last == nil or n < last then
            -- Clock changed source or went backwards: never wedge, never storm.
            -- Reset the baseline on this clock and ask nothing now; the next
            -- request waits one full REQUEST_GAP on the new clock.
            ask[src] = n
        elseif n - last >= REQUEST_GAP then
            due = true
        end
    end
    if due then
        -- Fresh entry: other sources' baselines are dropped, so a flipping
        -- clock re-baselines instead of firing on every flip.
        lastAsk[questID] = { [src] = n }
        for id, a in pairs(lastAsk) do           -- keep the table bounded
            local at = a[src]
            if at and n - at > 60 then lastAsk[id] = nil end
        end
        call("RequestLoadQuestByID", questID)
    end
    return nil, true
end

function L.Objectives(questID)
    -- In the log? AA.QuestState:InLog is the verified gate (true/false/nil);
    -- anything but true is "unknown" here. Without it, a pcall'd, unwrapped
    -- GetLogIndexForQuestID that must be a positive number.
    local inLog
    local QS = type(AA) == "table" and AA.QuestState
    if type(QS) == "table" and type(QS.InLog) == "function" then
        local ok, r = pcall(QS.InLog, QS, questID)
        inLog = ok and r == true
    else
        local ok, idx = call("GetLogIndexForQuestID", questID)
        idx = ok and unwrap(idx) or nil
        inLog = type(idx) == "number" and idx > 0
    end
    if not inLog then return nil end
    local ok2, raw = call("GetQuestObjectives", questID)
    if not ok2 or type(raw) ~= "table" then return nil end
    local out = {}
    for i = 1, #raw do
        local o = raw[i]
        if type(o) == "table" then
            out[#out + 1] = {
                text         = unwrap(o.text),
                numRequired  = tonumber(unwrap(o.numRequired)),    -- nil stays nil
                numFulfilled = tonumber(unwrap(o.numFulfilled)),
            }
        end
    end
    return out
end

function L.Line(questID)
    local title = L.Title(questID)
    local line = tostring(questID) .. DOT .. (title or ("Quest " .. tostring(questID)))
    local objs = L.Objectives(questID)
    -- Only the first log objective is shown; later ones are not shown yet.
    if objs and objs[1] and type(objs[1].text) == "string" and objs[1].text ~= "" then
        line = line .. DOT .. objs[1].text
    end
    return line
end

-- File objectives that correspond to a log entry are the log-type ones (the
-- spec's table; goto and level / hearth / sethome / flightpoint / fly / vendor
-- are waypoints), in order. A count is compared for kill, collect, buy and
-- interact with a count; the others carry none. A log we could not read (nil,
-- empty, or an objective whose numRequired is unreadable) is a question, not
-- a disagreement.
local NONLOG = { ["goto"] = true, level = true, hearth = true, sethome = true,
                 flightpoint = true, fly = true, vendor = true }
L.NONLOG = NONLOG   -- a copy of HandGuideFile.TYPES (this file loads without it)
local COUNTED = { kill = "kill", collect = "collect", buy = "buy", interact = "interact", talk = "talk" }

function L.Mismatch(norm, logObjectives)
    if type(norm) ~= "table" or type(logObjectives) ~= "table" then return nil end
    -- An empty list can be a complete/turned-in or not-yet-loaded quest: unknown.
    if #logObjectives == 0 then return nil end
    local file = {}
    for _, o in ipairs(norm.objectives or {}) do
        if type(o) == "table" and not NONLOG[o.type] then file[#file + 1] = o end
    end
    if #file ~= #logObjectives then
        return ("file has %d objective(s) but the quest log has %d"):format(#file, #logObjectives)
    end
    for i, o in ipairs(file) do
        local verb = COUNTED[o.type]
        -- interact and talk count only when the file says how many. A `sequence`
        -- is ONE log objective whatever its steps are: nothing to compare.
        if verb and ((o.type ~= "interact" and o.type ~= "talk") or o.count ~= nil) then
            local want = logObjectives[i] and logObjectives[i].numRequired
            if type(want) == "number" and want ~= o.count then
                return ("objective %d: file says %s %s but the quest log says %s"):format(
                    i, verb, tostring(o.count), tostring(want))
            end
        end
    end
    return nil
end

return L
