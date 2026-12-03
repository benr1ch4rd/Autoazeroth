-- aa/systems/guide_sync.lua  (AA.GuideSync)
-- Is the quester on the same guide step as the guide addon's own window?
--
-- WHY (owner, 2026-11-08): the quest panel said "step 19 / 88" while the guide
-- addon's window said "step 19 / 62" and showed a LATER block. Our step index is
-- the raw index into guide.steps; the addon numbers only the steps its player
-- sees (Engine.StepNumber / StepTotal), and nothing compared the two.
--
-- ADVICE ONLY. This never moves the bot's cursor and never skips a step (owner:
-- never skip a guide quest). It compares, logs ONE line per change of state and
-- exposes the state for the panel.
--
--   GuideSync.Compare(botRaw, liveRaw, noOf, total) -> verdict   (pure)
--       verdict = { state = "sync" | "drift" | "unknown", dir = "ahead" |
--       "behind" | nil, botRaw, liveRaw, botNo, liveNo, total }
--       noOf(raw) -> displayNumber | nil. Any unreadable input = "unknown":
--       a nil is a question, never a drift.
--   GuideSync.Poll(botRaw, detour)  throttled; reads the active reader, updates State.
--       detour = { quest, step, resume, title } while the quester is on a class
--       quest's step ahead of its cursor (QuestEngine:_classPriorityStep): that is
--       state "detour", said once, never drift -- the cursor is not lost, it is
--       resumed (reorder only, nothing dropped).
--   GuideSync.State()         last verdict (+ .label, .at) or nil
--   GuideSync.Line()          -> text, kind ("ok" | "warn") for the panel, or nil
local Host, AA = ...

local G = { name = "GuideSync" }
local LOG = "GuideSync"

G.POLL_SECS = 3      -- cheap: two addon calls per poll
G.DEBOUNCE = 8       -- seconds a drift must last before it is WARNED about
G.STALE_SECS = 30    -- a verdict older than this reads as unknown (bot stopped)

G.Env = {
    now = function()
        if type(GetTime) == "function" then
            local ok, v = pcall(GetTime)
            if ok and type(v) == "number" then return v end
        end
        return os.clock()
    end,
    reader = function()
        if AA and AA.Guide then
            local ok, r = pcall(AA.Guide)
            if ok then return r end
        end
        return nil
    end,
}

local function log(level, fmt, ...)
    local L = AA and AA.Log
    if L and L[level] then pcall(L[level], L, LOG, fmt, ...) end
end

local function num(v) return type(v) == "number" and v == v and v or nil end

function G.Compare(botRaw, liveRaw, noOf, total)
    local v = { state = "unknown", botRaw = num(botRaw), liveRaw = num(liveRaw), total = num(total) }
    if not (v.botRaw and v.liveRaw and type(noOf) == "function") then return v end
    local okB, b = pcall(noOf, v.botRaw)
    local okL, l = pcall(noOf, v.liveRaw)
    v.botNo, v.liveNo = okB and num(b) or nil, okL and num(l) or nil
    if not (v.botNo and v.liveNo) then return v end
    if v.botNo == v.liveNo then
        v.state = "sync"
    else
        v.state = "drift"
        v.dir = v.botNo > v.liveNo and "ahead" or "behind"
    end
    return v
end

local cur            -- last verdict
local lastPoll = -1e9
local driftSince     -- time the current drift began
local warned         -- true once the current drift has been warned about

function G._Reset() cur, lastPoll, driftSince, warned = nil, -1e9, nil, nil end

local function describe(v, label)
    local tot = v.total and ("/" .. v.total) or ""
    return ("bot at guide step %d%s (AA step %s) but the guide window shows step %d%s (AA step %s) - drift, %s")
        :format(v.botNo, tot, tostring(v.botRaw), v.liveNo, tot, tostring(v.liveRaw),
            v.dir == "behind" and "the bot is BEHIND the guide" or "the bot is AHEAD of the guide")
end

-- botRaw: the engine's current route step (a raw index), or nil when idle.
-- detour: see the header; polled un-throttled, it is a plain table read.
function G.Poll(botRaw, detour)
    local now = G.Env.now()
    if type(detour) == "table" then
        local R0 = G.Env.reader()
        local noOf = type(R0) == "table" and R0.StepNo or nil
        local function no(i)
            if not (noOf and num(i)) then return nil end
            local ok, v = pcall(noOf, R0, i)
            return ok and num(v) or nil
        end
        local v = { state = "detour", botRaw = num(botRaw), resumeRaw = num(detour.resume),
            quest = detour.quest, title = detour.title, label = type(R0) == "table" and R0.label or "guide", at = now }
        v.botNo, v.resumeNo = no(v.botRaw), no(v.resumeRaw)
        v.total = type(R0) == "table" and R0.DisplayTotal and (function()
            local ok, t = pcall(R0.DisplayTotal, R0)
            return ok and num(t) or nil
        end)() or nil
        if not (cur and cur.state == "detour" and cur.quest == v.quest) then
            log("Info", "class quest detour: quest %s (%s) at guide step %s, ahead of step %s -- resumes there",
                tostring(v.quest), tostring(v.title), tostring(v.botNo or v.botRaw), tostring(v.resumeNo or v.resumeRaw))
        end
        cur, driftSince, warned = v, nil, nil
        lastPoll = now
        return cur
    end
    if cur and cur.state == "detour" then
        log("Info", "class quest detour over: back on the guide's own step")
        cur, lastPoll = nil, -1e9
    end
    if now - lastPoll < G.POLL_SECS then return cur end
    lastPoll = now
    local R = G.Env.reader()
    -- Only a source that can number its steps (Polestar). RXP numbers steps the
    -- way we do, so there is nothing to compare.
    if not (type(R) == "table" and R.id == "alt_a" and R.StepNo and R.LiveIndex) then
        cur, driftSince, warned = nil, nil, nil
        return nil
    end
    local v = G.Compare(botRaw, R:LiveIndex(), function(i) return (R:StepNo(i)) end, R:DisplayTotal())
    v.label, v.at = R.label or "guide", now
    local prev = cur and cur.state
    cur = v
    if v.state == "drift" then
        driftSince = driftSince or now
        if not warned and now - driftSince >= G.DEBOUNCE then
            warned = true
            log("Warn", "%s", describe(v, v.label))
        end
    else
        if v.state == "sync" and warned then
            log("Info", "back in sync with the guide at step %d", v.botNo)
        end
        if v.state ~= "unknown" or prev ~= "drift" then
            -- An unreadable poll in the middle of a drift does not reset it.
            driftSince, warned = nil, nil
        end
    end
    return cur
end

function G.State()
    if cur and G.Env.now() - (cur.at or 0) > G.STALE_SECS then return nil end
    return cur
end

function G.Line()
    local v = G.State()
    if not v or v.state == "unknown" then return nil end
    local tot = v.total and ("/" .. v.total) or ""
    if v.state == "detour" then
        return ("Guide sync: class quest first - %s (quest %s, guide step %s%s), then back to step %s")
            :format(tostring(v.title or "?"), tostring(v.quest), tostring(v.botNo or v.botRaw or "?"), tot,
                tostring(v.resumeNo or v.resumeRaw or "?")), "ok"
    end
    if v.state == "sync" then
        return ("Guide sync: in sync (step %d%s)"):format(v.botNo, tot), "ok"
    end
    return ("Guide sync: DRIFT - the guide shows step %d%s, the bot is on step %d (%s)")
        :format(v.liveNo, tot, v.botNo, v.dir == "behind" and "behind" or "ahead"), "warn"
end

AA.GuideSync = G
return G
