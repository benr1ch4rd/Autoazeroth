-- aa/systems/session_report.lua -- AA.SessionReport: a play session that
-- diagnoses itself.
--
-- Owner, 2026-10-07, after a night of repeated deaths: the only way to find
-- out why was reading 9,000 log lines by hand, and the log did not even carry
-- the player's health. "do it all".
--
-- === THIS ADDS NO BEHAVIOUR ==============================================
--
-- It OBSERVES. Once a second, while the bot runs, it reads what the client and
-- the other systems already say about themselves -- through their public
-- accessors, never by wrapping or replacing their functions -- and keeps:
--
--   * the last 120 samples in a ring (two minutes; it does not grow)
--   * events it can see as TRANSITIONS between samples: a death, a level-up,
--     a fight (combat flag up -> down), a flee, a rest, a quest step change
--   * on a death, a DEATH REPORT written to the log at Info: the 60 s before
--     it, one line per 3 s, what the bot was doing, and a one-line verdict
--   * while in combat, a Debug line every 3 s that finally puts health and
--     the attackers in the ordinary log
--   * AA.SessionReport:Summary() -- logged at Info when the bot stops, and
--     readable from the agent bridge: `return AA.SessionReport:Summary()`
--
-- It never moves the character, presses anything, targets anything or writes
-- to another system. If a number here is wrong, the system that owns it is
-- wrong (or unreadable) -- same contract as aa/systems/state.lua.
--
-- === A NIL IS A QUESTION =================================================
--
-- Every field of a sample is nil when it could not be read. Nothing below
-- turns an unreadable value into 0 or false: an unknown attacker count prints
-- "?", an unreadable death flag is not a death and not a resurrection, and a
-- rule whose input is unknown does not fire.
--
-- === WHAT WAS MEASURED, AND WHERE ========================================
--
-- Agent bridge, classic_beta 1.13.2, level 18 warrior, out of combat,
-- 2026-10-07: AA.Engine.player.hp = 100 (a percentage), .manamax = 0,
-- UnitHealth/UnitHealthMax through AA.UnwrapNum = 518/518, UnitXP/UnitXPMax
-- through AA.UnwrapNum = 9969/19400, UnitLevel = 18, pcall(ObjectPosition,
-- "player") = ok, x, y, z, AA.Threat:AttackerCount() = 0,
-- AA.QuestEngine:Status().routeIndex = 17 (STALE: the engine was stopped --
-- which is why _read asks Running() first), AA.Rest:IsResting() = false.
-- NOT measured: an attacker's name/level/hp (nothing was attacking), anything
-- at all IN combat, and AA.Fleeing:Describe (absent on the deployed build).
-- The ticker runs in the host context, like the bridge; see client-api.md
-- [CBAPI-20] for why that is not the engine environment.
local Host, AA = ...

local SR = { name = "SessionReport" }
AA.SessionReport = SR

local LOG = "Session"
local floor, max, min = math.floor, math.max, math.min

-- Every threshold in one table: tune here, and the tests read the same numbers.
SR.RULES = {
    LOW_PULL_HP = 50,    -- a fight that began below this health
    LATE_FLEE_HP = 35,   -- a flee that began below this health began too late
    OVERPULL = 3,        -- this many attackers at once is an overpull
    RING = 120,          -- samples kept (1 Hz -> two minutes)
    MAX_NAMES = 6,       -- attackers described per sample
    STEP = 3,            -- seconds per timeline line, and per combat health line
    AFTER_SECS = 10,     -- "rested / fled after the fight" window
    LATE_DEATH = 3,      -- the dead flag may lag the combat flag by this long
    DEATHS = 5,          -- death reports kept
    MAX_DT = 5,          -- one sample is never charged more than this (hitch, pause)
    WINDOW = 60,         -- seconds of history in a death report
    FLEE_RECENT = 10,    -- a flee that ended this long before a death still counts
    MAX_STEPS = 400,     -- quest steps timed per session
}
local R = SR.RULES

local ORDER = { "fighting", "travelling", "resting", "fleeing", "dead", "idle" }

-- === PURE HELPERS ========================================================

local function isNum(v) return type(v) == "number" end

local function pctText(v)
    if not isNum(v) then return "?" end
    return tostring(floor(v + 0.5))
end

function SR.Dur(secs)
    secs = floor((tonumber(secs) or 0) + 0.5)
    if secs < 60 then return ("%ds"):format(secs) end
    if secs < 3600 then return ("%dm %02ds"):format(floor(secs / 60), secs % 60) end
    return ("%dh %02dm"):format(floor(secs / 3600), floor((secs % 3600) / 60))
end

-- { { name, level, hp }, ... } -> "Wolf L12 80%, Boar L? ?%"
function SR.Names(list)
    if type(list) ~= "table" then return "" end
    local out = {}
    for i = 1, #list do
        local a = list[i]
        out[#out + 1] = ("%s L%s %s%%"):format(
            type(a.name) == "string" and a.name or "?",
            isNum(a.level) and tostring(a.level) or "?", pctText(a.hp))
    end
    return table.concat(out, ", ")
end

-- One word for what a sample shows. Only a plain TRUE claims a state.
function SR.Activity(s)
    if s.dead == true then return "dead" end
    if s.fleeing == true then return "fleeing" end
    if s.combat == true then return "fighting" end
    if s.resting == true then return "resting" end
    if s.moving == true then return "travelling" end
    return "idle"
end

-- The same, with the flee's destination: "fleeing (running to Sentinel Hill)".
function SR.Doing(s)
    local a = SR.Activity(s)
    if a == "fleeing" and type(s.fleeDesc) == "string" then
        return a .. " (" .. s.fleeDesc .. ")"
    end
    return a
end

-- The verdict rules. ctx (every field optional):
--   fight = { startHp, maxAtt }          the fight we died in
--   flee  = { active, startHp, secs, attackers, endedAgo }
-- Every rule that fires is named, in a fixed order -- the pull first, because
-- a flee that began too late is usually the second mistake, not the first.
function SR.Verdict(ctx)
    ctx = ctx or {}
    local f, fl = ctx.fight, ctx.flee
    local out = {}
    if f and isNum(f.maxAtt) and f.maxAtt >= R.OVERPULL then
        out[#out + 1] = ("overpulled (max %d attackers)"):format(f.maxAtt)
    end
    if fl then
        local recent = fl.active == true
            or (isNum(fl.endedAgo) and fl.endedAgo <= R.FLEE_RECENT)
        local late = isNum(fl.startHp) and fl.startHp < R.LATE_FLEE_HP
        if recent and late then
            out[#out + 1] = ("fled too late (started at %s%%)"):format(pctText(fl.startHp))
        elseif fl.active == true then
            out[#out + 1] = ("died while fleeing (still %s attackers after %ds)"):format(
                isNum(fl.attackers) and tostring(fl.attackers) or "?",
                floor((tonumber(fl.secs) or 0) + 0.5))
        end
    end
    if f and isNum(f.startHp) and f.startHp < R.LOW_PULL_HP then
        out[#out + 1] = ("pulled at low health (fight began at %s%%)"):format(pctText(f.startHp))
    end
    if #out > 0 then return table.concat(out, "; ") end
    if not f then return "unknown (not in combat)" end
    return "unknown"
end

-- The `window` seconds up to endT, one line per `step` seconds, oldest first.
-- A bucket shows its WORST: lowest health, most attackers (named from the
-- sample that had them), and what the bot was doing at its end. A bucket with
-- no samples (a pause, a hitch) gets no line -- nothing is invented.
function SR.Timeline(samples, endT, window, step)
    window, step = window or R.WINDOW, step or R.STEP
    local buckets, top = {}, -1
    for i = 1, #(samples or {}) do
        local s = samples[i]
        local age = endT - s.t
        if age >= 0 and age <= window then
            local k = floor(age / step)
            local b = buckets[k]
            if not b then b = {}; buckets[k] = b end
            if k > top then top = k end
            if isNum(s.hp) and (not b.hp or s.hp < b.hp) then b.hp = s.hp end
            if isNum(s.attackers) and (not b.att or s.attackers >= b.att) then
                b.att, b.names = s.attackers, s.names
            end
            if not b.lastT or s.t >= b.lastT then b.lastT, b.doing = s.t, SR.Doing(s) end
        end
    end
    local lines = {}
    for k = top, 0, -1 do
        local b = buckets[k]
        if b then
            local hp = b.hp and ("hp %3d%%"):format(floor(b.hp + 0.5)) or "hp   ?"
            local att = b.att and ("att %d"):format(b.att) or "att ?"
            local names = SR.Names(b.names)
            if names ~= "" then att = att .. " [" .. names .. "]" end
            lines[#lines + 1] = ("%4ds  %s  %s  %s"):format(-(k * step), hp, att, b.doing or "?")
        end
    end
    return lines
end

-- Per-quest-step timing. A table keyed by step index, capped.
function SR.NewSteps() return { by = {}, count = 0, overflow = 0 } end

function SR.StepAdd(st, index, label, secs)
    if not isNum(index) then return end
    local e = st.by[index]
    if not e then
        if st.count >= R.MAX_STEPS then st.overflow = st.overflow + 1; return end
        e = { index = index, secs = 0, visits = 0 }
        st.by[index] = e
        st.count = st.count + 1
    end
    if st.last ~= index then e.visits = e.visits + 1; st.last = index end
    if label ~= nil then e.label = label end
    e.secs = e.secs + (tonumber(secs) or 0)
end

function SR.SlowestSteps(st, n)
    local all = {}
    for _, e in pairs(st and st.by or {}) do all[#all + 1] = e end
    table.sort(all, function(a, b)
        if a.secs ~= b.secs then return a.secs > b.secs end
        return a.index < b.index
    end)
    local out = {}
    for i = 1, min(n or 5, #all) do out[i] = all[i] end
    return out
end

-- { fighting = secs, ... } -> "fighting 30% (5m 00s), ...", total seconds.
function SR.TimeSplit(acc)
    acc = acc or {}
    local total = 0
    for i = 1, #ORDER do total = total + (tonumber(acc[ORDER[i]]) or 0) end
    local parts = {}
    for i = 1, #ORDER do
        local v = tonumber(acc[ORDER[i]]) or 0
        if v > 0 or ORDER[i] ~= "fleeing" then
            local share = total > 0 and floor(v * 100 / total + 0.5) or 0
            parts[#parts + 1] = ("%s %d%% (%s)"):format(ORDER[i], share, SR.Dur(v))
        end
    end
    return table.concat(parts, ", "), total
end

-- === THE SAMPLER =========================================================
--
-- One read of everything, each read on its own pcall: these are other
-- systems' fields and client APIs, and one of them refusing must cost one
-- field, not the sample.

local function try(fn, a, b)
    local ok, v = pcall(fn, a, b)
    if ok then return v end
    return nil
end

local function unwrapNum(v)
    if AA.UnwrapNum then
        local ok, n = pcall(AA.UnwrapNum, v)
        if ok and isNum(n) then return n end
        return nil
    end
    return isNum(v) and v or nil
end

local function unwrapStr(v)
    if AA.Unwrap then
        local ok, u = pcall(AA.Unwrap, v)
        v = ok and u or nil
    end
    return type(v) == "string" and v or nil
end

-- true / false / nil (could not tell). AA.SafeBool hands back its default for
-- a throw, a secret or a nil -- so a nil default IS the three-valued read.
local function flag(fn, unit)
    if type(fn) ~= "function" then return nil end
    if AA.SafeBool then return AA.SafeBool(nil, fn, unit) end
    local ok, v = pcall(fn, unit)
    if not ok or v == nil then return nil end
    return v and true or false
end

local function field(obj, k) return obj[k] end

-- A module's boolean accessor: true / false, or nil when the module or the
-- method is not there (an older build) or it threw.
local function ask(mod, method)
    if type(mod) ~= "table" or type(mod[method]) ~= "function" then return nil end
    local ok, v = pcall(mod[method], mod)
    if not ok then return nil end
    return v
end

-- The CLIENT first, the engine's cache only when the client gives nothing
-- (issue #67: the cache read hp 0% / mana 2% for a whole session after a
-- death, and the report said so on every combat line).
local function playerHp()
    local v = type(AA.HpPct) == "function" and unwrapNum(try(AA.HpPct, "player")) or nil
    if v then return v end
    local p = AA.Engine and try(field, AA.Engine, "player")
    if type(p) == "table" then
        local hp = unwrapNum(try(field, p, "hp"))
        if hp then return hp end
    end
    local cur = type(UnitHealth) == "function" and unwrapNum(try(UnitHealth, "player"))
    local mx = type(UnitHealthMax) == "function" and unwrapNum(try(UnitHealthMax, "player"))
    if cur and mx and mx > 0 then return cur / mx * 100 end
    return nil
end

local function playerMana()
    local p = AA.Engine and try(field, AA.Engine, "player")
    if type(p) ~= "table" then return nil end
    local mm = unwrapNum(try(field, p, "manamax"))
    if not mm or mm <= 0 then return nil end
    local R = AA.Rest
    local v = R and type(R.ClientManaPct) == "function" and unwrapNum(try(R.ClientManaPct)) or nil
    if v then return v end
    return unwrapNum(try(field, p, "manaPct"))
end

-- Where a unit stands: its own position() (a plain call, as aggro.lua and
-- fleeing.lua make it). Nothing when it will not read.
local function unitPos(u)
    local pos = try(field, u, "position")
    if type(pos) ~= "function" then return nil end
    local ok, x, y, z = pcall(pos)
    if not ok then return nil end
    x, y, z = unwrapNum(x), unwrapNum(y), unwrapNum(z)
    if x and y then return x, y, z end
    return nil
end

-- Who is on us, from the list AA.Threat already built this tick. A unit that
-- reads dead is left out; one that will not read at all is kept, as "?".
local function attackerNames()
    local T = AA.Threat
    if type(T) ~= "table" or type(T.GetEngagedUnits) ~= "function" then return nil end
    local ok, list = pcall(T.GetEngagedUnits, T)
    if not ok or type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, #list do
        local u = list[i]
        if type(u) == "table" and try(field, u, "dead") ~= true then
            local x, y, z = unitPos(u)
            out[#out + 1] = {
                name = unwrapStr(try(field, u, "name")),
                level = unwrapNum(try(field, u, "level")),
                hp = unwrapNum(try(field, u, "hp")),
                x = x, y = y, z = z,
            }
            if #out >= R.MAX_NAMES then break end
        end
    end
    return out
end

-- The same read for a caller with no sample to hand (AA.Notifications, for a
-- death while the bot is stopped and nothing here is sampling).
SR.Attackers = attackerNames

function SR._read(now)
    local s = { t = now }
    s.hp = playerHp()
    s.mana = playerMana()
    if type(UnitLevel) == "function" then s.level = unwrapNum(try(UnitLevel, "player")) end
    if type(UnitXP) == "function" then s.xp = unwrapNum(try(UnitXP, "player")) end
    if type(UnitXPMax) == "function" then s.xpMax = unwrapNum(try(UnitXPMax, "player")) end
    -- pcall(ObjectPosition, p) answers ok, x, y, z -- FOUR values
    -- (client-api.md [CBAPI-10]); capturing three takes `ok` for x.
    if type(Host.ObjectPosition) == "function" then
        local ok, x, y, z = pcall(Host.ObjectPosition, "player")
        if ok and isNum(x) and isNum(y) then s.x, s.y, s.z = x, y, z end
    end
    s.combat = flag(UnitAffectingCombat, "player")
    s.dead = flag(UnitIsDeadOrGhost, "player")

    local n = ask(AA.Threat, "AttackerCount")
    if isNum(n) then s.attackers = n end
    if s.combat == true or (s.attackers or 0) > 0 then
        local names = attackerNames()
        if names and #names > 0 then s.names = names end
    end

    local fleeing = ask(AA.Fleeing, "IsFleeing")
    if fleeing ~= nil then s.fleeing = fleeing and true or false end
    if s.fleeing then
        local d = ask(AA.Fleeing, "Describe")
        if type(d) == "string" then s.fleeDesc = d end
    end
    local resting = ask(AA.Rest, "IsResting")
    if resting ~= nil then s.resting = resting and true or false end
    local moving = ask(AA.Steering, "IsActive")
    if moving ~= nil then s.moving = moving and true or false end

    -- QuestEngine:Status() is a plain copy of what its last tick decided (the
    -- accessor the Quest Sequence window polls at this same cadence). It keeps
    -- answering after a Stop, with the last step -- so only while Running().
    local QE = AA.QuestEngine
    if ask(QE, "Running") == true then
        local st = ask(QE, "Status")
        if type(st) == "table" then
            s.qstate = type(st.state) == "string" and st.state or nil
            if isNum(st.routeIndex) then s.routeIndex = st.routeIndex end
            local act = type(st.routeAction) == "string" and st.routeAction or nil
            local why = (type(st.routeWhy) == "string" and st.routeWhy)
                or (type(st.questTitle) == "string" and st.questTitle) or nil
            if act and why then s.routeLabel = act .. ": " .. why
            else s.routeLabel = act or why end
            s.aim = type(st.aimName) == "string" and st.aimName or nil
        end
    end
    return s
end

-- === THE OBSERVER ========================================================

local function clockText()
    local ok, t = pcall(date or os.date, "%H:%M:%S")
    return (ok and type(t) == "string") and t or "--:--:--"
end

function SR:_reset(now)
    self._s = {
        startT = now, ring = {}, head = 0, n = 0, secs = 0,
        time = {}, steps = SR.NewSteps(), deaths = {}, xpGained = 0,
        counts = { fights = 0, kills = 0, fled = 0, deaths = 0, flees = 0, fleesDropped = 0,
                   fleesDied = 0, rests = 0, levelUps = 0 },
    }
end

function SR:_push(s)
    local S = self._s
    S.head = S.head % R.RING + 1
    S.ring[S.head] = s
    if S.n < R.RING then S.n = S.n + 1 end
end

-- The ring, oldest first, as a fresh list.
function SR:Samples()
    local S = self._s
    local out = {}
    if not S then return out end
    for i = S.n - 1, 0, -1 do
        out[#out + 1] = S.ring[(S.head - 1 - i) % R.RING + 1]
    end
    return out
end

function SR:Deaths()
    local out = {}
    local d = self._s and self._s.deaths or {}
    for i = 1, #d do out[i] = d[i] end
    return out
end

local function closeFight(S, f, t, died)
    f.endT, f.secs, f.died = t, t - f.startT, died and true or false
    S.counts.fights = S.counts.fights + 1
    if died then -- counted under deaths
    elseif f.fled then S.counts.fled = S.counts.fled + 1
    else S.counts.kills = S.counts.kills + 1 end
    S.fight, S.lastFight = nil, f
end

local function closeFlee(S, fl, s, died)
    fl.endT, fl.secs, fl.died = s.t, s.t - fl.startT, died and true or false
    fl.dropped = (not died) and s.combat == false
    if died then S.counts.fleesDied = S.counts.fleesDied + 1
    elseif fl.dropped then S.counts.fleesDropped = S.counts.fleesDropped + 1 end
    S.flee, S.lastFlee = nil, fl
end

function SR:_death(s, last)
    local S = self._s
    local c = S.counts
    c.deaths = c.deaths + 1

    -- The fight we died in. The dead flag can lag the combat flag by a sample,
    -- in which case that fight was just closed as survived: take it back.
    local f = S.fight
    if f then
        closeFight(S, f, s.t, true)
    else
        local lf = S.lastFight
        if lf and not lf.died and (s.t - lf.endT) <= R.LATE_DEATH then
            if lf.fled then c.fled = c.fled - 1 else c.kills = c.kills - 1 end
            lf.died = true
            f = lf
        end
    end
    local fl, flee = S.flee, nil
    if fl then
        flee = { active = true, startHp = fl.startHp, secs = s.t - fl.startT,
                 attackers = last and last.attackers or nil }
        closeFlee(S, fl, s, true)
    elseif S.lastFlee and not S.lastFlee.died then
        local lf = S.lastFlee
        flee = { active = false, startHp = lf.startHp, secs = lf.secs, endedAgo = s.t - lf.endT }
    end

    local verdict = SR.Verdict({ fight = f, flee = flee })
    local timeline = SR.Timeline(self:Samples(), s.t, R.WINDOW, R.STEP)
    local ref = last or s
    local doing = SR.Doing(ref)
    local step
    if isNum(ref.routeIndex) then
        step = tostring(ref.routeIndex)
        if ref.routeLabel then step = step .. " (" .. ref.routeLabel .. ")" end
    end
    -- Who was on us: the last LIVING sample when it is fresh (a pause leaves
    -- it minutes old), else the death sample itself -- a kill inside one
    -- second has no living sample that saw the attacker. Never further back:
    -- a mob from an earlier fight did not kill us.
    local attackers = (last and (s.t - last.t) <= R.MAX_DT and last.names) or s.names or nil
    local rep = {
        attackers = attackers,
        n = c.deaths, t = s.t, clock = clockText(), level = s.level or ref.level,
        x = s.x or ref.x, y = s.y or ref.y, z = s.z or ref.z,
        verdict = verdict, doing = doing, step = step, aim = ref.aim, qstate = ref.qstate,
        timeline = timeline,
        fight = f and { secs = f.secs, startHp = f.startHp, maxAtt = f.maxAtt, minHp = f.minHp } or nil,
    }
    S.deaths[#S.deaths + 1] = rep
    while #S.deaths > R.DEATHS do table.remove(S.deaths, 1) end

    -- === CHAT STAYS QUIET ================================================
    --
    -- Chat defaults to INFO (logging.lua: "would a paying customer want this
    -- line in their chat?"), so a death is ONE Info line with the verdict.
    -- Everything else is Debug: Log.fileLevel defaults to DEBUG and "Session"
    -- is not in Log.mutedDebug, so it reaches aa.log and AA.Log.records --
    -- the same road the combat health lines take -- and never the chat frame.
    local L = AA.Log
    L:Info(LOG, "Death report: %s (details in the log)", verdict)
    L:Debug(LOG, "Death report #%d: level %s, %s into the session", rep.n, tostring(rep.level or "?"),
        SR.Dur(S.secs))
    L:Debug(LOG, "  verdict: %s", verdict)
    local what = "  doing: " .. doing
    if step then what = what .. "; quest step " .. step
    else what = what .. "; quest step unknown (quest engine not running)" end
    if rep.qstate then what = what .. "; engine " .. rep.qstate end
    if rep.aim then what = what .. "; heading for " .. rep.aim end
    L:Debug(LOG, "%s", what)
    if f then
        L:Debug(LOG, "  fight: %s long, began at %s%% health, max %s attackers", SR.Dur(f.secs or 0),
            pctText(f.startHp), isNum(f.maxAtt) and tostring(f.maxAtt) or "?")
    end
    if isNum(rep.x) and isNum(rep.y) then
        L:Debug(LOG, "  at %.1f, %.1f, %.1f", rep.x, rep.y, tonumber(rep.z) or 0)
    end
    for i = 1, #(attackers or {}) do
        local a = attackers[i]
        if isNum(a.x) and isNum(a.y) then
            L:Debug(LOG, "  attacker %s L%s at %.1f, %.1f, %.1f", tostring(a.name or "?"),
                isNum(a.level) and tostring(a.level) or "?", a.x, a.y, tonumber(a.z) or 0)
        end
    end
    L:Debug(LOG, "  the %d s before it (lowest health / most attackers per %d s):", R.WINDOW, R.STEP)
    for i = 1, #timeline do L:Debug(LOG, "  %s", timeline[i]) end
end

-- One sample in. Everything below is a comparison between this sample and
-- the last one -- which is why the tests can drive it without a game.
function SR:_observe(s)
    local S = self._s
    local prev = S.prev
    local dt = prev and min(max(s.t - prev.t, 0), R.MAX_DT) or 0

    -- Moving, from the position itself when no mover claims it (click-to-move,
    -- a system that steers on its own).
    if s.moving ~= true and prev and dt > 0 and isNum(s.x) and isNum(prev.x)
        and isNum(s.y) and isNum(prev.y) then
        local dx, dy = s.x - prev.x, s.y - prev.y
        if (dx * dx + dy * dy) ^ 0.5 / dt >= 2 then s.moving = true end
    end

    self:_push(s)
    S.secs = S.secs + dt
    local act = SR.Activity(s)
    S.time[act] = (S.time[act] or 0) + dt
    if s.routeIndex ~= nil then SR.StepAdd(S.steps, s.routeIndex, s.routeLabel, dt) end

    -- XP and level. Same arithmetic as AA.Stats:_pollXP.
    if isNum(s.level) and isNum(s.xp) and isNum(s.xpMax) then
        if S.level == nil then
            S.startLevel = s.level
        elseif s.level > S.level then
            S.xpGained = S.xpGained + max(0, (S.xpMax or 0) - (S.xp or 0)) + s.xp
        elseif s.xp > S.xp then
            S.xpGained = S.xpGained + (s.xp - S.xp)
        end
        if S.level ~= nil and s.level > S.level then
            S.counts.levelUps = S.counts.levelUps + 1
            AA.Log:Info(LOG, "level up: %d -> %d, %s into the session", S.level, s.level, SR.Dur(S.secs))
        end
        S.level, S.xp, S.xpMax = s.level, s.xp, s.xpMax
    end

    -- Death: a KNOWN alive followed by a KNOWN dead. An unreadable flag
    -- changes nothing in either direction.
    if s.dead == true and S.alive == true then self:_death(s, S.lastAlive) end
    if s.dead ~= nil then S.alive = not s.dead end
    if s.dead == false then S.lastAlive = s end
    local dead = s.dead == true

    -- Fights: the player's combat flag, up -> down.
    local f = S.fight
    if not f and s.combat == true and not dead then
        f = { startT = s.t, startHp = s.hp, maxAtt = s.attackers, minHp = s.hp }
        S.fight = f
        S.combatLineAt = nil
    end
    if f then
        if isNum(s.hp) and (not f.minHp or s.hp < f.minHp) then f.minHp = s.hp end
        if isNum(s.attackers) and (not f.maxAtt or s.attackers > f.maxAtt) then f.maxAtt = s.attackers end
        if s.fleeing == true then f.fled = true end
        if s.combat == false then closeFight(S, f, s.t, false) end
    end
    local lf = S.lastFight
    if lf and not S.fight and (s.t - lf.endT) <= R.AFTER_SECS then
        if s.resting == true then lf.rested = true end
        if s.fleeing == true then lf.fledAfter = true end
    end

    -- Flees and rests: the owning system's own flag, as transitions.
    local fl = S.flee
    if not fl and s.fleeing == true and not dead then
        S.flee = { startT = s.t, startHp = s.hp, startAtt = s.attackers, desc = s.fleeDesc }
        S.counts.flees = S.counts.flees + 1
    elseif fl then
        if s.fleeDesc then fl.desc = s.fleeDesc end
        if s.fleeing == false then closeFlee(S, fl, s, false) end
    end
    if s.resting == true and S.resting ~= true then S.counts.rests = S.counts.rests + 1 end
    if s.resting ~= nil then S.resting = s.resting end

    -- The combat health line.
    if s.combat == true and not dead
        and (not S.combatLineAt or (s.t - S.combatLineAt) >= R.STEP) then
        S.combatLineAt = s.t
        local line = ("combat: hp %s%% attackers %s"):format(pctText(s.hp),
            isNum(s.attackers) and tostring(s.attackers) or "?")
        local names = SR.Names(s.names)
        if names ~= "" then line = line .. " [" .. names .. "]" end
        if isNum(s.mana) then line = line .. (" mana %s%%"):format(pctText(s.mana)) end
        if s.fleeing == true then line = line .. " " .. SR.Doing(s) end
        AA.Log:Debug(LOG, "%s", line)
    end

    S.prev = s
end

-- === THE SUMMARY =========================================================

-- The running counters as plain numbers, or nil before any session. For
-- AA.GrindStats (grinding v1), which keeps per-route deltas of them; a copy,
-- so nothing outside can write into the report.
function SR:Counts()
    local S = self._s
    if not (S and type(S.counts) == "table") then return nil end
    local c = S.counts
    return { kills = c.kills, deaths = c.deaths, flees = c.flees, fights = c.fights }
end

function SR:Summary()
    local S = self._s
    if not S then return "SESSION REPORT -- no session yet (the bot has not been started)." end
    local c = S.counts
    local L = {}
    local head = ("SESSION REPORT -- %s running"):format(SR.Dur(S.secs))
    if S.level then
        head = head .. (", level %d"):format(S.level)
        if S.startLevel and S.startLevel ~= S.level then
            head = head .. (" (started at %d)"):format(S.startLevel)
        end
    end
    if S.fight then head = head .. " -- in a fight now" end
    L[#L + 1] = head
    local hours = S.secs / 3600
    L[#L + 1] = ("XP: %d gained, %d/hour"):format(S.xpGained,
        hours > 0.0001 and floor(S.xpGained / hours + 0.5) or 0)
    L[#L + 1] = ("Fights: %d -- %d won, %d run from; %d deaths"):format(c.fights, c.kills, c.fled, c.deaths)
    local first = c.deaths - #S.deaths
    if first > 0 then L[#L + 1] = ("  (%d earlier death(s) not kept)"):format(first) end
    for i = 1, #S.deaths do
        local d = S.deaths[i]
        L[#L + 1] = ("  death %d at %s: %s"):format(d.n, tostring(d.clock), tostring(d.verdict))
    end
    L[#L + 1] = ("Flees: %d (%d ended with combat dropped, %d ended in a death)"):format(
        c.flees, c.fleesDropped, c.fleesDied)
    L[#L + 1] = ("Rests: %d (%s)"):format(c.rests, SR.Dur(S.time.resting or 0))
    local slow = SR.SlowestSteps(S.steps, 5)
    if #slow == 0 then
        L[#L + 1] = "Quest steps: none timed"
    else
        L[#L + 1] = "Slowest quest steps:"
        for i = 1, #slow do
            local e = slow[i]
            L[#L + 1] = ("  step %d (%s) -- %.1f min%s"):format(e.index, tostring(e.label or "?"),
                e.secs / 60, e.visits > 1 and (", %d visits"):format(e.visits) or "")
        end
        if S.steps.overflow > 0 then
            L[#L + 1] = ("  (%d sample(s) on steps beyond the %d timed)"):format(S.steps.overflow, R.MAX_STEPS)
        end
    end
    L[#L + 1] = "Time: " .. (SR.TimeSplit(S.time))
    return table.concat(L, "\n")
end

-- The whole session in ONE line -- what goes to chat when the bot stops.
-- A verdict is cut to its name here ("overpulled", not its numbers).
function SR:OneLine()
    local S = self._s
    if not S then return "session: no session yet" end
    local c = S.counts
    local hours = S.secs / 3600
    local rate = hours > 0.0001 and (S.xpGained / hours) or 0
    local xp
    if rate >= 10000 then xp = ("%dk"):format(floor(rate / 1000 + 0.5))
    elseif rate >= 1000 then xp = ("%.1fk"):format(rate / 1000)
    else xp = ("%d"):format(floor(rate + 0.5)) end
    local deaths = ("%d death%s"):format(c.deaths, c.deaths == 1 and "" or "s")
    if #S.deaths > 0 then
        local v = {}
        for i = 1, #S.deaths do
            local short = tostring(S.deaths[i].verdict):gsub("%s*%b()", ""):gsub("; ", " + ")
            v[#v + 1] = short
        end
        if c.deaths > #S.deaths then v[#v + 1] = "..." end
        deaths = deaths .. " (" .. table.concat(v, "; ") .. ")"
    end
    return ("session: %d min, %s xp/h, %d kill%s, %s, %d flee%s -- AA.SessionReport:Summary() for more"):format(
        floor(S.secs / 60 + 0.5), xp, c.kills, c.kills == 1 and "" or "s", deaths,
        c.flees, c.flees == 1 and "" or "s")
end

-- === THE TICKER ==========================================================

function SR:_tick()
    local running = AA.running == true
    if not running then
        if self._wasRunning and self._s then
            -- One line to chat; the full summary at Debug (file + record ring).
            AA.Log:Info(LOG, "%s", self:OneLine())
            for line in self:Summary():gmatch("[^\n]+") do AA.Log:Debug(LOG, "%s", line) end
        end
        self._wasRunning = false
        return
    end
    local now = (type(GetTime) == "function" and GetTime()) or 0
    if not self._wasRunning or not self._s then self:_reset(now) end
    self._wasRunning = true
    if AA.paused then return end
    self:_observe(SR._read(now))
end

function SR:_safeTick()
    local ok, err = pcall(self._tick, self)
    if ok then return end
    local now = (type(GetTime) == "function" and GetTime()) or 0
    if not self._errAt or (now - self._errAt) >= 60 then
        self._errAt = now
        AA.Log:Error(LOG, "tick error: %s", tostring(err))
    end
end

function SR:Init()
    if self._ticker then return end
    if type(C_Timer) ~= "table" or type(C_Timer.NewTicker) ~= "function" then return end
    self._ticker = C_Timer.NewTicker(1, function() SR:_safeTick() end)
    AA.Log:Debug(LOG, "ready (1 Hz sampler, observing only)")
end

-- Started here, as aggro.lua does, so wiring it is ONE req line in
-- load_engine.lua. Everything it reads is resolved at tick time, so load
-- order does not matter.
SR:Init()

return SR
