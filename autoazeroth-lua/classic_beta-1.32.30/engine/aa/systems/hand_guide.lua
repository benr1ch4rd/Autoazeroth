-- aa/systems/hand_guide.lua  (AA.HandGuide, config id "questingv2")
-- The QuestingV2 guide PROVIDER (Task 5): hands the quest engine a guide made
-- of hand-authored quest files (AA.HandGuideFolder), one quest = one step, so
-- the engine runs them 1 -> 2 -> 3 with no input between quests.
-- Tests: tools/test_hand_guide_provider.lua.
--
-- At runtime it reads ONLY the guide files (once, at Select) and the game. It
-- never calls AA.RXP, AA.Polestar or any addon -- which is why StepAction,
-- Names and First are this file's own and not RXP's: a hand step is small
-- (pick up, objectives, hand in) and its action is decided here, in the
-- action shapes the engine's arms already take (accept / work / travel /
-- turnin / skip, field names copied from rxp_adapter's stepAction rungs).
--
-- THE CURSOR IS THE GAME'S, never a saved number (spec "Resumable"):
-- ActiveIndex() is the first file whose quest the client does NOT report
-- handed in (IsQuestFlaggedCompleted, through AA.QuestState:FlaggedDone).
-- A nil there is a question, not "done": the cursor stays on that quest. A
-- quest already in the log is resumed at its objectives (no second accept).
--
-- NOTHING IS EVER SKIPPED OR MARKED PASSED (spec anti-goals):
--   stuck     while the bot runs: no quest-log progress and no movement for
--             StuckLimit (300 s), OR no quest-log progress at all for
--             HardStuckLimit (900 s) however much the character moves:
--             stage "stuck", logged once, shown by Status(). The quest is
--             still retried; the cursor does not move. Stopping the run is
--             the script's call (it reads Status()).
--   mismatch  the log's objectives disagree with the file (L.Mismatch):
--             stage "mismatch", a WARN, and the quest is not run (its step
--             answers a DEFERRED skip, which the engine walks past without
--             remembering it as passed). Fixed log or file -> running again.
--   later     a step after the cursor is never worked out of order: it also
--             answers a deferred skip.
-- In both stuck and mismatch WaitingOn(active) is non-empty ("stuck..." /
-- "mismatch"), so the engine's guide hold keeps the route on the quest.
-- LIMIT: the engine's QUEST-LOG path can still work a quest that is already
-- in the log while the route pauses; the provider cannot stop that. The
-- QuestingV2 script (Task 6) is responsible for calling QuestEngine:Stop()
-- when Status().stage is "stuck" or "mismatch".
-- Progress (soft clock) = the cursor, in-log, ready, objective counts, or the
-- player moving to another 25-yard cell (an unreadable position is no claim);
-- the hard clock counts the same without the cell.
-- Only a CONFIRMED IsQuestFlaggedCompleted passes a step; anything less is a
-- deferred skip.
--
-- OBJECTIVE TYPES THE ENGINE ALREADY RUNS (2026-11-12): buy -> vendor{buy},
-- train -> train, vendor, flightpoint, sethome (the engine's service arms),
-- hearth -> hearth, level -> grind, fly -> layer 2's fly arm (quest_objectives).
-- Each has a judge (judgeNonLog / judgeLogType, above nextObjective). NOT
-- VERIFIED LIVE: any of it. Known limits: a fly needs the character AT a flight
-- master (the file has no point for it: put a goto before it); the arm finds the
-- node by the destination NAME, so a numeric `to` is held, never guessed;
-- sethome's arm finds the NEAREST innkeeper (it ignores the NPC id); a vendor
-- step finds the nearest vendor when the NPC's name is not yet learnt; hearth
-- is judged by the Hearthstone's cooldown start, so with no stone in the bags it
-- is held (stuck clock), never passed. A collect from an object or from
-- anything has no source arm: the work act's click-by-name / log-text click.
--
-- Surface (see aa/systems/guide_source.lua): Detect, Available, GuideInfo,
-- StepCount, Step, Steps, MainIndex, ActiveIndex, IsActive, IsBehind,
-- WaitingOn, Position, StepAction, Names, First, Describe, LiveReaders,
-- Automation, QuestObjects, OnActivate. Extras: HGP.Select(guide|nil),
-- HGP.Status() -> { guide, index, total, stage, stuckFor, why, ... },
-- HGP.StuckLimit, HGP.HardStuckLimit, HGP.GiveBackSource(cfg). Every method
-- is pcall'd and never throws.
--
-- A crash or /reload mid-run leaves quest.guide_source = "questingv2", which
-- would hand the EXISTING Questing script the inert provider (the quest-log
-- path) instead of the user's RXP / Polestar guide. No run can be live at
-- engine load, so the borrowed value is given back here at load (and on a
-- profile change while nothing runs), not only when Questing V2 next loads.
local Host, AA = ...

local HGP = {
    name = "HandGuide",
    id = "questingv2",
    label = "Hand guides",
    flavours = { "classic_beta" },
    autoEligible = false, -- "auto" never picks it: a hand guide is chosen by the user
    StuckLimit = 300,     -- seconds with no quest-log progress AND no movement -> stage "stuck"
    HardStuckLimit = 900, -- seconds with no quest-log progress, moving or not -> stage "stuck"
    -- The guide-source borrow (aa/scripts/questing-v2/control.lua uses the same
    -- keys): quest.guide_source, and the value it held before a run took it.
    SOURCE_KEY = "quest.guide_source",
    PREV_KEY = "questingv2.prev_source",
}

local LOG = "HandGuide"
local function log(level, fmt, ...)
    local L = AA and AA.Log
    if L and L[level] then pcall(L[level], L, LOG, fmt, ...) end
end

local unpack = unpack or table.unpack
local function num(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge and v or nil end
local function str(v) return type(v) == "string" and v ~= "" and v or nil end

-- A method that can never throw: on an error it answers its defaults.
local function settle(defaults, ok, ...)
    if ok then return ... end
    log("Debug", "provider call failed: %s", tostring((...)))
    return unpack(defaults, 1, defaults.n)
end
local function safe(fn, ...)
    local defaults = { n = select("#", ...), ... }
    return function(...) return settle(defaults, pcall(fn, ...)) end
end

-- === CLOCK ===============================================================
-- GetTime, then _G.time, then os.time (os.* is nil in the client, so it is
-- guarded), then a per-call counter. Every step is pcall'd and only taken if
-- it gives a number. Returns value, source; values from different sources are
-- never compared (hand_guide_lookup.lua now()).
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

-- === READS (three-valued: true / false / nil = cannot tell) ===============
local function QS()
    local q = AA and AA.QuestState
    return type(q) == "table" and q or nil
end
local function three(v) if v == true or v == false then return v end return nil end

-- Handed in: AA.QuestState:FlaggedDone (C_QuestLog.IsQuestFlaggedCompleted).
local function handedIn(q)
    local S = QS()
    if not (S and S.FlaggedDone) then return nil end
    local ok, v = pcall(S.FlaggedDone, S, q)
    return ok and three(v) or nil
end
local function inLog(q)
    local S = QS()
    if not (S and S.InLog) then return nil end
    local ok, v = pcall(S.InLog, S, q)
    return ok and three(v) or nil
end
-- Ready to hand in: only a definite true counts (the predicate defaults false).
local function ready(q)
    local S = QS()
    if not (S and S.IsReadyForTurnIn) then return nil end
    local ok, v = pcall(S.IsReadyForTurnIn, S, q)
    return ok and v == true
end
-- The log's objectives: { fulfilled, required, finished }[] (finished defaults false).
local function logObjectives(q)
    local S = QS()
    if not (S and S.Objectives) then return nil end
    local ok, v = pcall(S.Objectives, S, q)
    return ok and type(v) == "table" and v or nil
end
-- === ENVIRONMENT (replaceable by tests) ==================================
HGP.Env = {
    -- The player's x, y, or nil (the polestar_adapter reader).
    playerPos = function()
        local x, y
        pcall(function() x, y = AA.ObjectManager:GetPlayerPosition() end)
        if num(x) and num(y) then return x, y end
        return nil
    end,
}
-- Movement is progress (a long walk, a rest's walk back, a death run-back are
-- not "stuck"): the player's 25-yard cell is part of the progress signature.
-- An unreadable position contributes nothing: the last readable cell stands,
-- so a read that comes and goes is neither progress nor no-progress.
local CELL_YD = 25
local lastCell
local function cell()
    local okP, x, y = pcall(HGP.Env.playerPos)
    if okP and num(x) and num(y) then
        lastCell = math.floor(x / CELL_YD) .. ":" .. math.floor(y / CELL_YD)
    end
    return lastCell or ""
end

local function title(q)
    local L = AA and AA.HandGuideLookup
    if not (L and L.Title) then return nil end
    local ok, t = pcall(L.Title, q)
    return ok and str(t) or nil
end

-- === NAMES BY ID (the object manager, never an addon) ======================
-- The engine finds NPCs and objects by NAME; a quest file gives IDs. A unit
-- or object in the object manager carries its id in its GUID
-- ("Creature-0-s-i-z-<id>-<spawn>", QuestEngine._npcIdOf), so a name is
-- learnt once the thing has been in range. Only the current guide's ids are
-- kept (bounded); the scan runs at most once a second, and only while one is
-- still unknown. Unknown = nil: the engine walks to the file's point, where
-- the next scan sees it.
local wanted, names = {}, {}
local scanAt, scanSrc
local function guidKey(g)
    if type(g) ~= "string" then return nil end
    local kind, id = g:match("^(%a+)%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
    if not id then return nil end
    if kind == "GameObject" then return "obj" .. id end
    return "npc" .. id
end
local function unwrap(v)
    if AA and type(AA.Unwrap) == "function" then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
        return nil
    end
    return v
end
local function scanNames()
    local missing = false
    for k in pairs(wanted) do if not names[k] then missing = true break end end
    if not missing then return end
    local t, src = now()
    if scanAt and scanSrc == src and t >= scanAt and t - scanAt < 1 then return end
    scanAt, scanSrc = t, src
    local OM = AA and AA.ObjectManager
    if not (OM and OM.List) then return end
    for _, kind in ipairs({ "units", "objects" }) do
        local okL, list = pcall(OM.List, OM, kind)
        if okL and type(list) == "table" then
            for i = 1, #list do
                pcall(function()
                    local u = list[i]
                    local key = guidKey(unwrap(u.guid))
                    if key and wanted[key] then
                        local nm = str(unwrap(u.name))
                        if nm then names[key] = nm end
                    end
                end)
            end
        end
    end
end
local function npcName(id, given)
    if str(given) then return given end
    if not num(id) then return nil end
    local key = "npc" .. id
    if not names[key] then scanNames() end
    return names[key]
end
local function objName(id)
    if not num(id) then return nil end
    local key = "obj" .. id
    if not names[key] then scanNames() end
    return names[key]
end
local function want(kind, id) if num(id) then wanted[kind .. id] = true end end

-- === THE SELECTED GUIDE ===================================================
-- sel = { guide, quests = {n, file, quest(norm)}[], warnings, blocked, steps }
-- Loaded ONCE per Select (the folder is listed only on user action).
local sel
local gen = 0
local cur                 -- the last refresh (memo per clock value)
local prog = {}           -- soft progress clock (movement counts): { sig, at, src }
local hprog = {}          -- hard progress clock (quest log only): { sig, at, src }
local said = {}           -- log-once memo
local reached = {}        -- [questID][key] = true: a point of that quest already reached

local function sayOnce(key, level, fmt, ...)
    if said[key] then return end
    said[key] = true
    log(level, fmt, ...)
end

local function mark(q, key) reached[q] = reached[q] or {}; reached[q][key] = true end
local function isReached(q, key) return reached[q] ~= nil and reached[q][key] == true end

local function label(e)
    return ("[%s] %s"):format(tostring(e.n), tostring(e.file))
end

-- === REFRESH: cursor, stage, progress ======================================
-- Recomputed at most once per clock value (the engine asks several methods per
-- tick); the counter clock never memoises.
local function refresh()
    local t, src = now()
    local c = cur
    if c and src ~= "counter" and c.src == src and c.at == t and c.gen == gen then return c end
    local r = { at = t, src = src, gen = gen, total = 0, stuckFor = 0 }
    cur = r
    if not sel then
        r.stage, r.why = "idle", "no hand guide selected"
        return r
    end
    r.guide = sel.guide
    r.total = #sel.quests
    if sel.blocked then
        r.stage, r.why = "blocked", sel.blocked
        return r
    end
    if r.total == 0 then
        r.stage, r.why = "empty", "the guide has no valid quest files"
        return r
    end
    local idx, doneState
    for k, e in ipairs(sel.quests) do
        local d = handedIn(e.quest.questID)
        if d ~= true then idx, doneState = k, d break end
    end
    if not idx then
        r.stage, r.why = "finished", "every quest in the guide is handed in"
        prog, hprog = {}, {}
        sayOnce("finished", "Info", "hand guide '%s' finished: all %d quest(s) are handed in.", sel.guide, r.total)
        return r
    end
    local e = sel.quests[idx]
    local q = e.quest.questID
    r.index, r.questID, r.n, r.file, r.norm = idx, q, e.n, e.file, e.quest
    r.handedIn = doneState
    r.inLog = inLog(q)
    local objs
    if r.inLog == true then
        objs = logObjectives(q)
        r.ready = ready(q)
        -- THE FILE AGAINST THE LOG (spec "Runtime mismatch check"). Unknown /
        -- empty is no mismatch (L.Mismatch's own rule).
        local L = AA and AA.HandGuideLookup
        if L and L.Objectives and L.Mismatch then
            local okO, lo = pcall(L.Objectives, q)
            local okM, mm = pcall(L.Mismatch, e.quest, okO and lo or nil)
            if okM and type(mm) == "string" then
                r.stage = "mismatch"
                r.why = ("quest %d (%s) does not match the quest log: %s"):format(q, label(e), mm)
                sayOnce("mm|" .. q .. "|" .. mm, "Warn", "HAND GUIDE MISMATCH, not running quest %d (%s): %s. "
                    .. "Fix the quest file; nothing is skipped.", q, label(e), mm)
            end
        end
    end
    -- PROGRESS, TWO CLOCKS. The clocks only run while the bot runs
    -- (AA.running); a stopped bot is not stuck.
    --   soft  the cursor, in-log, ready, every objective's count AND the
    --         player's 25-yd cell: standing still StuckLimit (300 s) -> stuck.
    --   hard  the same WITHOUT the cell: HardStuckLimit (900 s) of moving with
    --         no quest-log change -> stuck. The engine can walk for ever with no
    --         log progress (a hunt's search and walk back, a never-offered
    --         accept while the quest-log path works other quests), and the soft
    --         clock alone would never stop that.
    local parts = { tostring(idx), tostring(q), tostring(r.inLog), tostring(r.ready) }
    for _, o in ipairs(objs or {}) do
        parts[#parts + 1] = tostring(o.fulfilled) .. "/" .. tostring(o.required) .. (o.finished == true and "f" or "")
    end
    local hsig = table.concat(parts, "|")
    local sig = hsig .. "|" .. cell()
    local running = AA and AA.running == true
    local function clock(p, s)
        if p.sig ~= s or p.src ~= src or not p.at or t < p.at or not running then
            p.sig, p.at, p.src = s, t, src
        end
        return (src ~= "counter") and (t - p.at) or 0
    end
    r.softStuckFor = clock(prog, sig)
    r.hardStuckFor = clock(hprog, hsig)
    -- The hard clock never resets less often than the soft one, so the larger
    -- value is the time since the quest log last changed.
    r.stuckFor = math.max(r.softStuckFor, r.hardStuckFor)
    if not r.stage then
        local hard = src ~= "counter" and r.hardStuckFor >= HGP.HardStuckLimit
        local soft = src ~= "counter" and r.softStuckFor >= HGP.StuckLimit
        if hard or soft then
            r.stage = "stuck"
            r.stuckBy = hard and "hard" or "soft"
            if hard then
                r.why = ("no quest-log progress on quest %d (%s) for %d s, though the character kept moving"):format(
                    q, label(e), math.floor(r.hardStuckFor))
            else
                r.why = ("no quest-log progress and no movement on quest %d (%s) for %d s"):format(
                    q, label(e), math.floor(r.softStuckFor))
            end
            sayOnce("stuck|" .. r.stuckBy .. "|" .. hsig, "Warn", "HAND GUIDE STUCK: %s. "
                .. "Still retrying; it is never skipped.", r.why)
        else
            r.stage = "running"
        end
    end
    return r
end

-- === THE QUEST'S NEXT THING TO DO =========================================
-- The first unfinished file objective of quest q (in the log, not ready):
-- returns fi, o, li (file index, objective, quest-LOG index), or nil when
-- every one reads done. A goto has no log entry: it is done once reached.
-- done(li) answers the log's own objective state (nil = cannot tell = not done).
-- Types with no quest-log entry (a copy of HandGuideFile.TYPES, which this file
-- does not load; tools/test_hand_guide_file.lua keeps them equal). goto is a
-- waypoint, done once reached. The other non-log types (level, hearth, sethome,
-- flightpoint, fly, vendor) are judged below (judgeNonLog); until a judge says
-- true they are the next thing, never silently passed.
local NONLOG = { ["goto"] = true, level = true, hearth = true, sethome = true,
                 flightpoint = true, fly = true, vendor = true }

-- === THE ENGINE'S OWN JUDGES FOR THE TYPES IT ALREADY RUNS ===================
-- buy, train (log types: the log judges, a live read may also say done), and
-- vendor, sethome, flightpoint, hearth, level, fly (no log entry: the judge is
-- here). Every judge answers true / false / nil -- nil is a QUESTION, never
-- done and never a definite not-done. A true on a non-log objective is latched
-- in `reached` ("n<fi>") so a later read cannot un-do it.
--   buy         the bag count of the item reaches the count (w.itemCount)
--   train       the spell is known (w.knowsSpell, the engine's RXP-24 read); a
--               skill is known when the skill cache reads a positive level
--   level       UnitLevel >= level
--   vendor / sethome / flightpoint
--               the engine's own service-errand done condition: the errand ran
--               (w.serviceDone(kind, step.index), _routeServiceFinished) --
--               kind vendor / innkeeper / flightpoint
--   hearth      the Hearthstone's cooldown START moved after the first ask
--   fly         arrived: the character was seen on the taxi and is off it, or
--               stands in the destination's zone / sub-zone (the node name's
--               first part, "Razor Hill, Durotar" -> "Razor Hill")
-- An errand the engine ran that the live state does not credit (a buy or train
-- that learned nothing) is NOT latched: the provider waits for the engine's own
-- retry (the guide hold clears the memo every 30 s), never repeats it per tick.
local flyMem, hearthMem = {}, {}
local SVC_KIND = { vendor = "vendor", buy = "vendor", train = "train",
                   flightpoint = "flightpoint", sethome = "innkeeper" }
local HEARTH_ID = 6948

local function stepK(q)
    for k, e in ipairs(sel and sel.quests or {}) do
        if e.quest.questID == q then return k end
    end
    return nil
end
-- Did the engine's errand of this kind finish on this quest's step? true / false,
-- nil with no reader (no world).
local function svcRan(w, q, kind)
    local k = stepK(q)
    if not (k and type(w) == "table" and type(w.serviceDone) == "function") then return nil end
    local okS, v = pcall(w.serviceDone, kind, k)
    if not okS then return nil end
    return v == true
end
-- One errand's memo is spent once the provider has credited it, so the next
-- objective of the same kind runs (the engine's memo is per step, per kind).
local function clearSvc(kind)
    pcall(function()
        local E = AA and AA.QuestEngine
        local m = type(E) == "table" and E._svcDone or nil
        if type(m) == "table" and type(m.kinds) == "table" then m.kinds[kind] = nil end
    end)
end
local function readNum(fn, ...)
    if type(fn) ~= "function" then return nil end
    local args = { ... }
    local v
    local okR = pcall(function() v = fn(unpack(args)) end)
    if not okR then return nil end
    return num(unwrap(v))
end
local function playerLevel(w)
    if type(w) == "table" and num(w.level) then return w.level end
    return readNum(UnitLevel, "player")
end
local function bagCount(id, w)
    if type(w) == "table" and type(w.itemCount) == "function" then
        local okC, n = pcall(w.itemCount, id, false)
        if okC and num(n) then return n end
    end
    local f = GetItemCount or (type(C_Item) == "table" and C_Item.GetItemCount) or nil
    return readNum(f, id)
end
local function spellKnown(id, w)
    if type(w) == "table" and type(w.knowsSpell) == "function" then
        local okK, v = pcall(w.knowsSpell, id)
        if okK and (v == true or v == false) then return v end
        return nil
    end
    local a, b
    pcall(function() if IsPlayerSpell then a = unwrap(IsPlayerSpell(id)) end end)
    pcall(function() if IsSpellKnown then b = unwrap(IsSpellKnown(id)) end end)
    if a == true or b == true then return true end
    if a == false and (b == false or b == nil) then return false end
    return nil
end
-- On the taxi: true / false, nil when UnitOnTaxi does not exist (a nil RETURN
-- from the call is "not on a taxi" on this client, as quest_objectives reads it).
local function onTaxi()
    if type(UnitOnTaxi) ~= "function" then return nil end
    local v
    local okT = pcall(function() v = unwrap(UnitOnTaxi("player")) end)
    if not okT then return nil end
    if v == true or v == 1 then return true end
    return false
end
local function zoneTexts()
    local out = {}
    for _, name in ipairs({ "GetZoneText", "GetRealZoneText", "GetSubZoneText", "GetMinimapZoneText" }) do
        local f = AA.Host[name]
        if type(f) == "function" then
            local okZ, v = pcall(f)
            v = okZ and unwrap(v) or nil
            if str(v) then out[#out + 1] = v:lower() end
        end
    end
    return out
end
-- An item's cooldown start (0 = no cooldown running), or nil (unreadable).
local function itemCdStart(id)
    local f = (type(C_Container) == "table" and C_Container.GetItemCooldown)
        or (type(C_Item) == "table" and C_Item.GetItemCooldown) or GetItemCooldown
    local start, dur
    pcall(function() start, dur = f(id) end)
    start, dur = num(unwrap(start)), num(unwrap(dur))
    if start == nil or dur == nil then return nil end
    if start <= 0 or dur <= 0 then return 0 end
    return start
end
local function hearthStart() return itemCdStart(HEARTH_ID) end

local function flyJudge(q, fi, o)
    local key = q .. ":f" .. fi
    local rec = flyMem[key]
    if not rec then rec = {}; flyMem[key] = rec end
    local taxi = onTaxi()
    if taxi == true then rec.boarded = true; return false end
    if rec.boarded and taxi == false then return true end
    local city = str(o.to) and o.to:match("^%s*([^,]+)") or nil
    city = city and city:lower():gsub("%s+$", "") or nil
    if city then
        local names = zoneTexts()
        for _, z in ipairs(names) do if z == city then return true end end
        if #names > 0 then return false end
    end
    return nil
end
local function hearthJudge(q, fi)
    local rec = hearthMem[q .. ":h" .. fi]
    if not rec then return false end            -- not asked yet
    if rec.start0 == nil then return nil end    -- the cooldown could not be read when asked
    local s = hearthStart()
    if s == nil then return nil end
    return s > 0 and s ~= rec.start0
end

-- A non-log objective's verdict (true / false / nil); a true is latched.
local function judgeNonLog(q, fi, o, w)
    local key = "n" .. fi
    if isReached(q, key) then return true end
    local v
    if o.type == "level" then
        local lvl = playerLevel(w)
        if lvl ~= nil and num(o.level) then v = lvl >= o.level end
    elseif o.type == "hearth" then v = hearthJudge(q, fi)
    elseif o.type == "fly" then v = flyJudge(q, fi, o)
    elseif SVC_KIND[o.type] then
        v = svcRan(w, q, SVC_KIND[o.type])
        if v == true then clearSvc(SVC_KIND[o.type]) end
    end
    if v == true then mark(q, key) end
    return v
end
-- A log-type objective the engine runs as an errand: the live state's verdict.
local function judgeLogType(q, o, w)
    if o.type == "buy" then
        local n = bagCount(o.item, w)
        if n ~= nil and num(o.count) then return n >= o.count end
    elseif o.type == "train" then
        if num(o.spell) then return spellKnown(o.spell, w) end
        if str(o.skill) and type(w) == "table" and type(w.skillLevel) == "function" then
            local okS, lv = pcall(w.skillLevel, o.skill, false)
            if okS and num(lv) and lv > 0 then return true end
        end
    end
    return nil
end

-- === SEQUENCES: ONE LOG OBJECTIVE, SEVERAL ORDERED ACTIONS =================
-- A `sequence` objective (and a cast with `spells`, which is a sequence of
-- casts) is one quest-log objective. Its steps run in order. Each step BEFORE
-- the last is judged from live state where the client lets us -- never from a
-- nil -- and latched in `reached` ("q<fi>_<j>"); the LAST step, and the
-- sequence as a whole, are judged by the quest log (nextObjective's done(li)).
--   use_item   the item left the bags (count below the count seen at the first
--              ask) or its cooldown start moved. A reader that gives nothing is
--              nil: the step is NOT latched and is simply asked again.
--   cast / summon  QuestCast's UNIT_SPELLCAST_SUCCEEDED watch saw the spell
--              land after the first ask (nil when the watch is not installed)
--   goto / explore  the point is reached      wait  the seconds have passed
--   collect / buy / train  the bag count / the spell or skill is known
--   level / hearth / sethome / flightpoint / fly / vendor  judgeNonLog
-- Any other type has no live judge (the validator refuses it mid-sequence); a
-- file that slips one in is held on it, never passed. NOT VERIFIED LIVE.
-- LIMIT: the latches live in memory; a /reload mid-sequence restarts it at
-- step 1 (the log still ends it the moment it reads complete).
local SEQ = { mem = {} }
function SEQ.subs(o)
    if type(o) ~= "table" then return nil end
    if o.type == "sequence" then
        return (type(o.steps) == "table" and #o.steps > 0) and o.steps or nil
    end
    if o.type == "cast" and type(o.spells) == "table" and #o.spells > 0 then
        local out = {}
        for _, sp in ipairs(o.spells) do
            out[#out + 1] = { type = "cast", spell = sp, on = o.on, x = o.x, y = o.y, z = o.z }
        end
        return out
    end
    return nil
end
local function qcast()
    local QC = AA and AA.QuestCast
    return type(QC) == "table" and QC or nil
end
function SEQ.judge(q, key, st, w, at)
    local rkey = "q" .. key
    if isReached(q, rkey) then return true end
    local mk = q .. ":" .. key
    local rec = SEQ.mem[mk]
    local ty = st.type
    if not rec then
        rec = {}
        rec.t, rec.src = now()
        local QC = qcast()
        if QC then
            pcall(QC.installWatch)
            rec.castAt = QC._now and QC._now() or 0
        end
        if ty == "use_item" then rec.bag0, rec.cd0 = bagCount(st.item, w), itemCdStart(st.item) end
        SEQ.mem[mk] = rec
    end
    local v
    if ty == "goto" or ty == "explore" then
        if at then v = at(st.x, st.y, num(st.radius) or (ty == "explore" and 30 or 8)) end
    elseif ty == "use_item" then
        local n, cd = bagCount(st.item, w), itemCdStart(st.item)
        if rec.bag0 == nil then rec.bag0 = n end
        if rec.cd0 == nil then rec.cd0 = cd end
        if n ~= nil and rec.bag0 ~= nil and n < rec.bag0 then v = true
        elseif cd ~= nil and rec.cd0 ~= nil and cd > 0 and cd ~= rec.cd0 then v = true
        elseif (n ~= nil and rec.bag0 ~= nil) or (cd ~= nil and rec.cd0 ~= nil) then v = false end
    elseif ty == "cast" or ty == "summon" then
        local QC = qcast()
        if QC and QC.cast and QC.cast.installed then
            v = QC._succeededSince(num(st.spell), rec.castAt or 0) == true
        end
    elseif ty == "wait" then
        local t, src = now()
        if num(st.seconds) and src == rec.src and src ~= "counter" and t >= rec.t then v = (t - rec.t) >= st.seconds end
    elseif ty == "collect" then
        local n = bagCount(st.item, w)
        if n ~= nil and num(st.count) then v = n >= st.count end
    elseif ty == "buy" or ty == "train" then
        v = judgeLogType(q, st, w)
    elseif NONLOG[ty] then
        v = judgeNonLog(q, key, st, w)
    end
    if v == true then mark(q, rkey) end
    return v
end
-- Index of the step to work now (steps before it are judged done). judge=false
-- reads the latches only (no live read): for the stage point.
function SEQ.current(q, subs, fi, w, at, judge)
    for j = 1, #subs - 1 do
        local key = fi .. "_" .. j
        if judge then
            if SEQ.judge(q, key, subs[j], w, at) ~= true then return j end
        elseif not isReached(q, "q" .. key) then
            return j
        end
    end
    return #subs
end

local function nextObjective(q, norm, done, at, w)
    local li = 0
    for fi, o in ipairs(norm.objectives or {}) do
        if NONLOG[o.type] then
            if o.type ~= "goto" then
                if judgeNonLog(q, fi, o, w) ~= true then return fi, o, nil end
            elseif not isReached(q, "g" .. fi) then
                if at and at(o.x, o.y, num(o.radius) or 8) == true then mark(q, "g" .. fi)
                else return fi, o, nil end
            end
        else
            li = li + 1
            local d = done(li)
            if d ~= true and (o.type == "buy" or o.type == "train") then d = judgeLogType(q, o, w) end
            if d == true and SVC_KIND[o.type] then clearSvc(SVC_KIND[o.type]) end
            if d ~= true then return fi, o, li end
        end
    end
    return nil
end

-- Where the quest's current stage happens: { wx, wy, radius } or nil.
local function stagePoint(k)
    if not sel then return nil end
    local e = sel.quests[k]
    if not e then return nil end
    local norm = e.quest
    local r = refresh()
    local function pt(p, radius)
        if type(p) ~= "table" or not (num(p.x) and num(p.y)) then return nil end
        return { kind = "goto", wx = p.x, wy = p.y, radius = num(p.radius) or radius or 8 }
    end
    if r.index ~= k or r.inLog ~= true then return pt(norm.pickup) end
    if r.ready == true then return pt(norm.handin) end
    local objs = logObjectives(norm.questID) or {}
    local fi, o = nextObjective(norm.questID, norm, function(li)
        local ob = objs[li]
        return type(ob) == "table" and ob.finished == true or nil
    end, nil)
    if not o then return pt(norm.handin) end
    local subs = SEQ.subs(o)
    if subs then o = subs[SEQ.current(norm.questID, subs, fi, nil, nil, false)] end
    if o.type == "kill" then
        -- A kill with NO spots has no point: nil, so the engine's own search
        -- runs near the player. Never the hand-in NPC's spot (spots are
        -- optional, and walking to the hand-in to kill wolves is wrong).
        local s = type(o.spots) == "table" and o.spots[1] or nil
        return pt(s, 20)
    elseif o.type == "use_item" or o.type == "cast" then
        local on = type(o.on) == "table" and o.on or {}
        return pt((num(o.x) and num(o.y)) and o or on)
    end
    return pt(o)
end

-- === SELECT / STATUS ======================================================
local function selectGuide(guide)
    gen = gen + 1
    cur, prog, hprog, said, reached, wanted, names = nil, {}, {}, {}, {}, {}, {}
    flyMem, hearthMem = {}, {}
    SEQ.mem = {}
    lastCell = nil
    if guide == nil then
        if sel then log("Info", "hand guide '%s' cleared.", tostring(sel.guide)) end
        sel = nil
        return true
    end
    local name = tostring(guide)
    local F = AA and AA.HandGuideFolder
    local res
    if F and type(F.Load) == "function" then
        local okL, r = pcall(F.Load, guide)
        if okL and type(r) == "table" then res = r
        else res = { quests = {}, warnings = {}, blocked = "the guide could not be read: " .. tostring(r) } end
    else
        res = { quests = {}, warnings = {}, blocked = "the guide folder reader is not loaded" }
    end
    local quests = {}
    for _, e in ipairs(type(res.quests) == "table" and res.quests or {}) do
        local qn = type(e) == "table" and type(e.quest) == "table" and num(e.quest.questID)
        if qn then quests[#quests + 1] = e end
    end
    sel = { guide = name, quests = quests, warnings = type(res.warnings) == "table" and res.warnings or {},
            blocked = str(res.blocked), steps = {} }
    for _, e in ipairs(quests) do
        local nq = e.quest
        want("npc", type(nq.pickup) == "table" and nq.pickup.npc)
        want("npc", type(nq.handin) == "table" and nq.handin.npc)
        want("obj", type(nq.pickup) == "table" and nq.pickup.object)
        want("obj", type(nq.handin) == "table" and nq.handin.object)
        local function wantObj(o)
            if type(o) ~= "table" then return end
            -- Every id a type can name, so the object manager scan resolves
            -- its name (kill/collect/talk/... npc, npcs, object, on, from, near).
            want("npc", o.npc); want("obj", o.object)
            for _, id in ipairs(type(o.npcs) == "table" and o.npcs or {}) do
                want("npc", type(id) == "table" and id.npc or id)
            end
            for _, k in ipairs({ "on", "from", "near" }) do
                if type(o[k]) == "table" then
                    want("npc", o[k].npc); want("obj", o[k].object)
                end
            end
            if num(o.from) then want("npc", o.from) end
            if num(o.to) then want("npc", o.to) end
            for _, st in ipairs(type(o.steps) == "table" and o.steps or {}) do wantObj(st) end
        end
        for _, o in ipairs(nq.objectives or {}) do wantObj(o) end
    end
    for _, w in ipairs(sel.warnings) do log("Info", "hand guide '%s': %s", name, tostring(w)) end
    if sel.blocked then
        log("Warn", "hand guide '%s' is blocked: %s", name, sel.blocked)
        return false, sel.blocked
    end
    log("Info", "hand guide '%s' selected: %d quest file(s).", name, #quests)
    return true
end
-- Select(guide) loads the folder ONCE and caches it; Select(nil) clears it.
-- -> true, or false, why (blocked / unreadable).
HGP.Select = safe(selectGuide, false, "the guide could not be selected")

HGP.Status = safe(function()
    local r = refresh()
    return { guide = r.guide, index = r.index, total = r.total, stage = r.stage,
             stuckFor = r.stuckFor, softStuckFor = r.softStuckFor, hardStuckFor = r.hardStuckFor,
             stuckBy = r.stuckBy, why = r.why, questID = r.questID, n = r.n, file = r.file,
             inLog = r.inLog, warnings = sel and sel.warnings or nil }
end, { stage = "unknown", why = "status could not be read", total = 0, stuckFor = 0 })

-- === THE PROVIDER SURFACE =================================================
HGP.Detect = safe(function() return sel ~= nil, nil end, false)

HGP.Available = safe(function()
    local r = refresh()
    if r.stage == "idle" or r.stage == "blocked" or r.stage == "empty" then return false, r.why end
    return true
end, false, "read failed")

HGP.GuideInfo = safe(function()
    if not sel then return nil, "no hand guide selected" end
    return { id = "hand:" .. sel.guide, name = sel.guide, group = HGP.label,
             nextGuides = {}, stepCount = #sel.quests }
end, nil, "the guide could not be read")

HGP.StepCount = safe(function() return sel and #sel.quests or 0 end, 0)

-- Step i: the compiled quest (AA.HandGuideCompile, cached per Select) with
-- `hand` naming which file it is. `static` is accepted and ignored: a hand
-- step does not depend on live state.
HGP.Step = safe(function(_, i)
    if not sel or type(i) ~= "number" then return nil end
    local e = sel.quests[i]
    if not e then return nil end
    local st = sel.steps[i]
    if not st then
        local C = AA and AA.HandGuideCompile
        if not (C and C.Step) then return nil end
        st = C.Step(e.quest, i)
        if type(st) ~= "table" then return nil end
        st.hand = { k = i, questID = e.quest.questID, n = e.n, file = e.file }
        sel.steps[i] = st
    end
    return st
end, nil)

HGP.Steps = safe(function(self, from, count)
    if not sel then return {} end
    from = num(from) or 1
    count = num(count) or 5
    if from < 1 then from = 1 end
    local out = {}
    for i = from, math.min(from + count - 1, #sel.quests) do
        local s = HGP.Step(self, i)
        if s then out[#out + 1] = s end
    end
    return out
end, {})

HGP.ActiveIndex = safe(function() return refresh().index end, nil)
HGP.MainIndex = safe(function() return refresh().index end, nil)
-- The engine's guide hold (QuestEngine:_polestarHold, enabled for this id)
-- asks R:LiveIndex() and holds the route on that step while WaitingOn(it) is
-- non-empty -- which it always is while the quest is unfinished. That is what
-- undoes the engine's anti-wedge pass (_routeStepPast) of the active quest.
HGP.LiveIndex = HGP.ActiveIndex

HGP.IsActive = safe(function(_, i)
    if not sel or type(i) ~= "number" then return nil end
    local r = refresh()
    if r.index == nil then
        if r.stage == "finished" then return false end
        return nil
    end
    return i == r.index and r.stage ~= "mismatch"
end, nil)

-- Behind = handed in (every step before the cursor, all of them once finished).
HGP.IsBehind = safe(function(_, i)
    if not sel or type(i) ~= "number" then return false end
    local r = refresh()
    if r.index then return i < r.index end
    return r.stage == "finished" and i >= 1 and i <= r.total
end, false)

-- What step i still waits on, as short tags ({} = nothing), nil = cannot tell.
HGP.WaitingOn = safe(function(_, i)
    if not sel or type(i) ~= "number" then return nil end
    local r = refresh()
    if r.stage == "finished" or (r.index and i < r.index) then return {} end
    if not r.index then return nil end
    if i > r.index then return { "earlier quest" } end
    local tags = {}
    if r.stage == "mismatch" then return { "mismatch" } end
    if r.stage == "stuck" then tags[#tags + 1] = "stuck" end
    if r.inLog ~= true then tags[#tags + 1] = "accept"; return tags end
    if r.ready == true then tags[#tags + 1] = "turnin"; return tags end
    local objs = logObjectives(r.questID) or {}
    local li = 0
    for fi, o in ipairs(r.norm.objectives or {}) do
        if NONLOG[o.type] then
            if o.type == "goto" then
                if not isReached(r.questID, "g" .. fi) then tags[#tags + 1] = "goto" end
            elseif judgeNonLog(r.questID, fi, o, nil) ~= true then
                tags[#tags + 1] = tostring(o.type)
            end
        else
            li = li + 1
            local ob = objs[li]
            local fin = type(ob) == "table" and ob.finished == true
            if not fin and (o.type == "buy" or o.type == "train") then fin = judgeLogType(r.questID, o, nil) == true end
            if not fin then tags[#tags + 1] = tostring(o.type) end
        end
    end
    tags[#tags + 1] = "turnin"
    return tags
end, nil)

-- Past the end once finished, so the engine's Step() answers nil there (its
-- "guide finished" path); nil when there is no cursor to give.
HGP.Position = safe(function()
    local r = refresh()
    if r.index then return r.index end
    if r.stage == "finished" then return r.total + 1 end
    return nil
end, nil)

-- === STEP ACTION ==========================================================
-- One hand step and the engine's world (QuestEngine:_routeWorld: hasQuest,
-- isTurnedIn, isComplete, objectiveDone, atPoint) in, one action out.
local function travel(p, radius, why)
    return { action = "travel", wx = p.x, wy = p.y, radius = num(p.radius) or radius or 8, why = why }
end

-- WAIT ON THE SPOT: the step's own action is "done" but DEFERRED, so the
-- engine's guide hold (QuestEngine:_polestarHold, enabled for "questingv2";
-- WaitingOn(active) is never empty) turns it into WAIT and owns the tick. A
-- deferred done is never remembered as passed, even if the hold did not apply.
local function waitHere(why)
    return { action = "done", deferred = true, wait = true, why = why }
end

-- "Reached" latches, with HYSTERESIS: set inside radius r, cleared only once
-- the player is outside r + leave (a death run-back, a combat drag), so the
-- provider never answers "use it here" from somewhere else, and a player on
-- the edge does not flap. An unreadable atPoint (nil) changes nothing.
local LEAVE_YD = { u = 12, i = 12, s = 80 }
local function latch(q, key, kind, x, y, r, at)
    if isReached(q, key) then
        if at(x, y, r + LEAVE_YD[kind]) == false then reached[q][key] = nil end
    end
    if not isReached(q, key) and at(x, y, r) == true then mark(q, key) end
    return isReached(q, key)
end

-- The acts AA.QuestObjectives carries (field names from its header). Built
-- from the quest FILE objective; a name that cannot be read yet is left out
-- (the arm finds the unit by id), never invented.
local function pos2(o) return num(o.x) and num(o.y) and o.x or nil, num(o.x) and num(o.y) and o.y or nil end
local function qa(act, q, li, o, why)
    act.questId, act.objective = q, li
    act.wx, act.wy = pos2(o)
    act.why = why
    return act
end
local function nm1(n) return n and { n } or nil end
local P_ACTS = {}
-- `npcs` (several NPCs, one log credit): the act carries the list as
-- { npcId, names, wx, wy }[] and the count; the arm clicks each one the log has
-- not credited yet and stops when the log objective is complete.
P_ACTS.talk = function(q, o, li)
    local list
    if type(o.npcs) == "table" and #o.npcs > 0 then
        list = {}
        for _, e in ipairs(o.npcs) do
            local pt = type(e) == "table" and e or nil
            local id = pt and num(pt.npc) or num(e)
            local wx, wy
            if pt then wx, wy = pos2(pt) end
            list[#list + 1] = { npcId = id, names = nm1(npcName(id, pt and pt.name or nil)), wx = wx, wy = wy }
        end
    end
    local id = num(o.npc) or (list and list[1].npcId) or nil
    return qa({ action = "talk", npcId = id, names = nm1(npcName(o.npc, o.name)), gossip = num(o.gossip),
                npcs = list, count = num(o.count) },
        q, li, o, ("work %d: talk to npc #%s%s"):format(q, tostring(id), list and (" and " .. (#list - 1) .. " more") or ""))
end
P_ACTS.emote = function(q, o, li)
    local nr = type(o.near) == "table" and o.near or nil
    local near, nearNames
    if nr then
        near = { npc = num(nr.npc), object = num(nr.object), x = num(nr.x), y = num(nr.y), z = num(nr.z) }
        local n = num(nr.npc) and npcName(nr.npc) or num(nr.object) and objName(nr.object) or nil
        nearNames = nm1(n)
    end
    return qa({ action = "emote", emote = o.emote, near = near, nearNames = nearNames, buff = num(o.buff) },
        q, li, o, ("work %d: emote %s"):format(q, tostring(o.emote)))
end
P_ACTS.escort = function(q, o, li)
    local to = type(o.to) == "table" and { x = num(o.to.x), y = num(o.to.y), z = num(o.to.z) } or nil
    return qa({ action = "escort", npcId = num(o.npc), names = nm1(npcName(o.npc, o.name)), to = to },
        q, li, o, ("work %d: escort npc #%s"):format(q, tostring(o.npc)))
end
P_ACTS.duel = function(q, o, li)
    return qa({ action = "duel", npcId = num(o.npc), names = nm1(npcName(o.npc, o.name)) },
        q, li, o, ("work %d: duel npc #%s"):format(q, tostring(o.npc)))
end
P_ACTS.follow = function(q, o, li)
    return qa({ action = "follow", npcId = num(o.npc), names = nm1(npcName(o.npc, o.name)) },
        q, li, o, ("work %d: follow npc #%s"):format(q, tostring(o.npc)))
end
P_ACTS.wait = function(q, o, li)
    return qa({ action = "wait", seconds = num(o.seconds), aura = num(o.aura) },
        q, li, o, ("work %d: wait"):format(q))
end
P_ACTS.cast = function(q, o, li)
    local on = type(o.on) == "table" and o.on or {}
    local a = { action = "usespell", spellId = num(o.spell),
        on = { npc = num(on.npc), names = nm1(num(on.npc) and npcName(on.npc, on.name) or nil),
               object = num(on.object), objectNames = nm1(num(on.object) and objName(on.object) or nil),
               x = num(on.x), y = num(on.y), z = num(on.z),
               self = (on.self == true or next(on) == nil) and true or nil } }
    local p = (num(o.x) and num(o.y)) and o or on
    return qa(a, q, li, p, ("work %d: cast spell #%s"):format(q, tostring(o.spell)))
end
P_ACTS.summon = function(q, o, li)
    return qa({ action = "usespell", spellId = num(o.spell), on = { self = true } },
        q, li, o, ("work %d: summon with spell #%s"):format(q, tostring(o.spell)))
end

local function objectiveAction(q, o, fi, li, w, at)
    local subs = SEQ.subs(o)
    if subs then return SEQ.action(q, subs, fi, li, w, at) end
    if o.type == "goto" then
        return travel(o, 8, ("travel to %.0f, %.0f (quest %d)"):format(o.x, o.y, q))
    end
    if o.type == "kill" or o.type == "collect" then
        -- Names of every source (npc, npcs, a collect's from.npc); a collect
        -- from an object (or from anything) has none and is the log's to judge.
        local ids = {}
        local from = type(o.from) == "table" and o.from or {}
        for _, v in ipairs({ o.npc or false, from.npc or false }) do if num(v) then ids[#ids + 1] = v end end
        for _, v in ipairs(type(o.npcs) == "table" and o.npcs or {}) do if num(v) then ids[#ids + 1] = v end end
        local names, seen = {}, {}
        if str(o.name) then names[1] = o.name; seen[o.name] = true end
        for _, id in ipairs(ids) do
            local n = npcName(id)
            if n and not seen[n] then seen[n] = true; names[#names + 1] = n end
        end
        local nm = names[1]
        local what = o.type == "kill" and ("kill " .. (nm or ("npc #" .. tostring(o.npc or ids[1])))
            .. " x" .. tostring(o.count))
            or ("collect item #" .. tostring(o.item) .. " x" .. tostring(o.count)
                .. (num(from.object) and (" from object #" .. from.object) or from.any and " from anything" or ""))
        -- A collect FROM AN OBJECT has no source arm of its own: the engine's work
        -- arm clicks by itemName when the object's name is known, and otherwise
        -- clicks what the LOG objective's own text names (item / object types,
        -- QuestEngine _doClickObject + _routeExactObject), so the act is answered
        -- with or without a name -- never held on one. A collect FROM ANYTHING
        -- (from.any) carries no source at all: the same work act, killing
        -- whatever the creature ids name (when it has any) or following the log's
        -- own point. The log judges both. NOT VERIFIED LIVE.
        local objNm = (o.type == "collect" and num(from.object)) and objName(from.object) or nil
        -- SPOTS ARE PRIMARY: walked to until one of them has been reached for
        -- this objective; after that the engine's own search does the rest --
        -- until the player is LEAVE_YD.s beyond every spot (a death run-back
        -- from the graveyard), when the spot is walked to again.
        local spots = type(o.spots) == "table" and o.spots or {}
        if #spots > 0 then
            local key, inAny = "s" .. fi, false
            for _, s in ipairs(spots) do
                if type(s) == "table" and num(s.x) and num(s.y) then
                    local sr = num(s.radius) or 20
                    if isReached(q, key) then
                        if at(s.x, s.y, sr + LEAVE_YD.s) ~= false then inAny = true end
                    elseif at(s.x, s.y, sr) == true then inAny = true end
                end
            end
            if inAny then mark(q, key) elseif reached[q] then reached[q][key] = nil end
            if not inAny then
                local s1 = spots[1]
                return travel(s1, 20, ("travel to the spot for %s (quest %d)"):format(what, q))
            end
        end
        -- A COLLECT THAT DROPS FROM MOBS IS NEVER A WORLD-OBJECT CLICK (owner,
        -- 2026-11-16, Timberling Seeds 918: the seeds drop from Timberlings, but the
        -- click arm matched the Timberling SPROUT object -- quest 919's -- on the
        -- shared word "Timberling" and clicked it four times). The file names the
        -- creatures and no object, so the engine's click arms stand down and the
        -- kill + loot path does the work.
        local mobSource = (o.type == "collect" and #ids > 0
            and not num(from.object) and not from.any) or nil
        return { action = "work", questId = q, objective = li, names = #names > 0 and names or nil,
                 itemName = objNm, mobSource = mobSource, why = ("work %d: %s"):format(q, what) }
    end
    -- EXPLORE: the log credits arriving; walk to the point, then wait on the
    -- log (the engine's quest-log path never sees a point it has not been to).
    if o.type == "explore" then
        if not latch(q, "e" .. fi, "i", o.x, o.y, num(o.radius) or 30, at) then
            return travel(o, 30, ("travel to explore %s (quest %d)"):format(tostring(o.area or "the area"), q))
        end
        return waitHere(("hand guide: waiting for the quest log to credit the exploration (quest %d)"):format(q))
    end
    -- OBJECTIVE TYPES CARRIED BY AA.QuestObjectives (quest_objectives.lua; the
    -- act shapes are in its header). Each act names the quest and the LOG
    -- objective so the log judges it; the arm walks to wx, wy itself.
    local act = P_ACTS[o.type]
    if act then return act(q, o, li) end
    if o.type == "use_item" then
        local on = type(o.on) == "table" and o.on or {}
        local p = (num(o.x) and num(o.y)) and o or on
        local hasP = num(p.x) and num(p.y)
        if hasP and not latch(q, "u" .. fi, "u", p.x, p.y, 8, at) then
            return travel(p, 8, ("travel to where item %s is used (quest %d)"):format(tostring(o.item), q))
        end
        local a = { action = "work", questId = q, objective = li, useItem = true,
                    useItemId = num(o.item), useItemIds = num(o.item) and { o.item } or nil,
                    why = ("work %d: use item %s"):format(q, tostring(o.item)) }
        -- ON A TARGET THE FILE NAMES BY ID: never a bare use. Until the id has a
        -- name (the object manager has not seen it yet) the item would be used
        -- on nothing, so the answer is to wait on the spot (the 1 s name scan
        -- keeps looking) -- the stuck clocks bound the wait.
        if num(on.npc) or str(on.name) then
            local nm = npcName(on.npc, on.name)
            if not nm then
                return waitHere(("hand guide: waiting to see npc #%s to use item %s on (quest %d)"):format(
                    tostring(on.npc), tostring(o.item), q))
            end
            a.useOn, a.useMode, a.useNoKill = { nm }, "unit", true
        elseif num(on.object) then
            local nm = objName(on.object)
            if not nm then
                return waitHere(("hand guide: waiting to see object #%s to use item %s at (quest %d)"):format(
                    tostring(on.object), tostring(o.item), q))
            end
            a.useAtObject, a.useMode = { nm }, "object"
        end
        return a
    end
    if o.type == "interact" then
        if not latch(q, "i" .. fi, "i", o.x, o.y, 8, at) then
            return travel(o, 8, ("travel to object #%s (quest %d)"):format(tostring(o.object), q))
        end
        -- itemName is what the engine's work arm clicks in the world by name;
        -- without one it would click whatever it finds, so it waits for the name.
        local nm = objName(o.object)
        if not nm then
            return waitHere(("hand guide: waiting to see object #%s (quest %d)"):format(tostring(o.object), q))
        end
        -- interact.count: nothing here counts. This objective stays the next
        -- thing -- and this click stays the answer -- until the LOG says it is
        -- done (nextObjective), so "click it 8 times" runs for as long as the log
        -- shows fewer than 8, and ends on the log's 8/8, never on a click count.
        local more = (num(o.count) and o.count > 1) and (" (x%d, the log counts)"):format(o.count) or ""
        return { action = "work", questId = q, objective = li, itemName = nm,
                 why = ("work %d: interact with %s%s"):format(q, nm, more) }
    end
    -- THE ENGINE'S SERVICE ERRANDS (QuestEngine _routeDo: flightpoint / train /
    -- vendor / sethome arms, rxp_adapter's stepAction rungs for the shapes). A
    -- point in the file is walked to first (latched, like rxp's travel rung), then
    -- the errand; the judges are above (judgeNonLog / judgeLogType).
    if SVC_KIND[o.type] then
        local kind = SVC_KIND[o.type]
        local hasP = num(o.x) and num(o.y)
        if hasP and not latch(q, "p" .. fi, "i", o.x, o.y, 12, at) then
            return travel(o, 12, ("travel to npc #%s for %s (quest %d)"):format(tostring(o.npc), o.type, q))
        end
        -- The errand ran and the live state does not credit it (a buy or train
        -- that got nothing): wait for the engine's own retry, never one per tick.
        if (o.type == "buy" or o.type == "train") and svcRan(w, q, kind) == true then
            return waitHere(("hand guide: the %s errand for quest %d ran but %s; retrying shortly"):format(
                o.type, q, o.type == "buy" and "the item is not in the bags" or "the spell is not known"))
        end
        local names = nm1(npcName(o.npc, o.name))
        if o.type == "train" then
            return { action = "train", spellId = num(o.spell), title = str(o.skill),
                     text = str(o.skill) and ("Train [" .. o.skill .. "]") or nil,
                     located = hasP and true or false, names = names, npcId = num(o.npc),
                     why = ("train %s (quest %d)"):format(str(o.skill) or ("spell #" .. tostring(o.spell)), q) }
        elseif o.type == "buy" then
            return { action = "vendor", npcId = num(o.npc), names = names,
                     buy = { { itemId = num(o.item), qty = num(o.count) } },
                     why = ("buy item #%s x%s (quest %d)"):format(tostring(o.item), tostring(o.count), q) }
        elseif o.type == "vendor" then
            return { action = "vendor", npcId = num(o.npc), names = names,
                     why = ("visit a vendor (quest %d)"):format(q) }
        elseif o.type == "flightpoint" then
            return { action = "flightpoint", npcId = num(o.npc), names = names,
                     why = ("get the flight point (quest %d)"):format(q) }
        end
        return { action = "sethome", npcId = num(o.npc), names = names,
                 why = ("make this inn the hearthstone home (quest %d)"):format(q) }
    end
    -- LEVEL: the engine's grind arm ("kill anything worth xp"), to the level.
    if o.type == "level" then
        return { action = "grind", level = num(o.level), xp = 0,
                 why = ("grind to level %s (quest %d)"):format(tostring(o.level), q) }
    end
    -- HEARTH: the engine's _doHearth. The first ask records the cooldown start;
    -- a start that has moved since is the proof it was used (hearthJudge).
    if o.type == "hearth" then
        if num(o.x) and num(o.y) and not latch(q, "p" .. fi, "i", o.x, o.y, 12, at) then
            return travel(o, 12, ("travel to where the Hearthstone is used (quest %d)"):format(q))
        end
        local rec = hearthMem[q .. ":h" .. fi]
        if not rec or rec.start0 == nil then hearthMem[q .. ":h" .. fi] = { start0 = hearthStart() } end
        return { action = "hearth", why = ("use the Hearthstone (quest %d)"):format(q) }
    end
    -- FLY: layer 2's `fly` arm (quest_objectives.lua). The act carries the QUEST
    -- id (and no objective: a flight is no log entry) so the arm is quest-scoped --
    -- it never answers done or pass, which would advance the whole route step, and
    -- never passes what it cannot do (a held flight). Only flyJudge ends it. While
    -- on the taxi nothing is asked of the arm.
    if o.type == "fly" then
        if onTaxi() == true then
            return waitHere(("hand guide: on the flight (quest %d)"):format(q))
        end
        -- THE FLIGHT MASTER'S POINT (optional x,y,z, map): walked to BEFORE the
        -- flight, latched like the service errands. On another map (and the
        -- engine's map DEFINITELY elsewhere) the answer is the zonewalk action;
        -- an unreadable map is a question, so the ordinary walk goes on.
        if num(o.x) and num(o.y) then
            if num(o.map) and type(w) == "table" and num(w.mapId) and w.mapId ~= o.map then
                return { action = "zonewalk", toMap = o.map, wx = o.x, wy = o.y, zone = o.map,
                         why = ("go to map %d for the flight master (quest %d)"):format(o.map, q) }
            end
            if not latch(q, "p" .. fi, "i", o.x, o.y, 12, at) then
                return travel(o, 12, ("travel to the flight master for the flight to %s (quest %d)"):format(
                    tostring(o.to), q))
            end
        end
        return { action = "fly", names = nm1(npcName(num(o.from), str(o.from))), npcId = num(o.from),
                 to = str(o.to), questId = q,
                 why = ("fly from %s to %s (quest %d)"):format(tostring(o.from), tostring(o.to), q) }
    end
    -- NOTHING CARRIES THIS TYPE: a type this build does not know. A DEFERRED
    -- skip with the reason -- the engine walks past without remembering it as
    -- passed, and WaitingOn still names the type -- never a silent pass and never
    -- an invented action.
    return { action = "skip", deferred = true,
             why = ("hand guide: quest %d objective %s (%s) has no engine arm yet"):format(
                 q, tostring(fi), tostring(o.type)) }
end

-- The sequence's current step, as that step's own action (fi becomes "<fi>_<j>",
-- so every latch and memo key of the step is its own).
function SEQ.action(q, subs, fi, li, w, at)
    local j = SEQ.current(q, subs, fi, w, at, true)
    return objectiveAction(q, subs[j], fi .. "_" .. j, li, w, at)
end

HGP.StepAction = safe(function(step, w)
    if type(step) ~= "table" or type(step.hand) ~= "table" or type(w) ~= "table" then return nil end
    if not sel then return nil end
    local k = step.hand.k
    local e = sel.quests[k]
    if not e then return nil end
    local norm = e.quest
    local q = norm.questID
    local r = refresh()
    if (r.index and k < r.index) or r.stage == "finished" then
        return { action = "skip", why = ("quest %d is handed in"):format(q) }
    end
    if not r.index then return nil end
    if k > r.index then
        return { action = "skip", deferred = true,
                 why = ("hand guide: quest file [%s] comes first"):format(tostring(r.n)) }
    end
    if r.stage == "mismatch" then
        return { action = "skip", deferred = true, why = "hand guide: " .. tostring(r.why) }
    end
    local function call(fn, ...)
        if type(fn) ~= "function" then return nil end
        local ok, v = pcall(fn, ...)
        if ok then return v end
        return nil
    end
    local function at(x, y, radius) return call(w.atPoint, x, y, radius) end
    -- A race with the cursor: the client already says handed in. Only a
    -- CONFIRMED IsQuestFlaggedCompleted (FlaggedDone == true) may pass the step;
    -- the engine's world saying so while FlaggedDone cannot tell is a deferred
    -- skip, which the engine does not remember as passed.
    if handedIn(q) == true then
        return { action = "skip", why = ("quest %d is handed in"):format(q) }
    end
    if call(w.isTurnedIn, q) == true then
        return { action = "skip", deferred = true,
                 why = ("quest %d reads handed in but the completed flag cannot be confirmed yet"):format(q) }
    end
    -- A point on ANOTHER MAP (pickup.map / handin.map): while the player is
    -- DEFINITELY elsewhere the answer is the engine's zonewalk action (rxp
    -- shape { toMap, wx, wy, zone }). An unreadable map (nil) is a question:
    -- the ordinary action below walks to the point.
    local function zonewalk(p, what)
        if not num(p.map) or w.mapId == nil or w.mapId == p.map then return nil end
        return { action = "zonewalk", toMap = p.map, wx = p.x, wy = p.y, zone = p.map,
                 why = ("go to map %d for %s"):format(p.map, what) }
    end
    local t = title(q)
    local held = call(w.hasQuest, q)
    if held == nil then held = r.inLog end
    if held ~= true then
        local p = norm.pickup
        local zw = zonewalk(p, "pick up " .. tostring(t or q))
        if zw then return zw end
        -- Exactly one of npc / object / item (HandGuideFile). An object giver
        -- is named by the object manager; an item giver is started from the
        -- bags (rxp's startItemId shape), no walk to it.
        local giver = num(p.object) and objName(p.object) or npcName(p.npc, p.name)
        return { action = "accept", questId = q, title = t, giver = giver, givers = giver and { giver } or nil,
                 npcId = num(p.npc), objectId = num(p.object), startItemId = num(p.item),
                 wx = p.x, wy = p.y,
                 why = "pick up " .. tostring(t or q) }
    end
    local isReady = call(w.isComplete, q)
    if isReady == nil then isReady = r.ready end
    if isReady == true then
        -- A FLIGHT BETWEEN THE LAST OBJECTIVE AND THE HAND-IN ("kill X, fly to Y,
        -- hand in at Y"): the log says ready the moment X is dead, so the flight
        -- is done first -- but only when it is DEFINITELY not made yet (false; a
        -- nil is a question and the hand-in goes on) and its destination is a
        -- name the arm can find on the flight map.
        for ffi, fo in ipairs(norm.objectives or {}) do
            if fo.type == "fly" and str(fo.to) and judgeNonLog(q, ffi, fo, w) == false then
                local fa = objectiveAction(q, fo, ffi, nil, w, at)
                if fa then return fa end
            end
        end
        local h = norm.handin
        local zw = zonewalk(h, "hand in " .. tostring(t or q))
        if zw then return zw end
        local giver = num(h.object) and objName(h.object) or npcName(h.npc, h.name)
        return { action = "turnin", questId = q, title = t, giver = giver, npcId = num(h.npc),
                 objectId = num(h.object), itemId = num(h.item),
                 gx = h.x, gy = h.y, zone = num(h.map), rewardIndex = num(h.reward),
                 why = "hand in " .. tostring(t or q) }
    end
    local fi, o, li = nextObjective(q, norm, function(n) return call(w.objectiveDone, q, n) end, at, w)
    if o then
        local a = objectiveAction(q, o, fi, li, w, at)
        if a then return a end
    end
    -- Every objective reads done and the quest is not ready yet: the log has
    -- not caught up. Still the quest's work -- never "done".
    return { action = "work", questId = q,
             why = ("work %d: waiting for the quest log to read it complete"):format(q) }
end, nil)

-- Names of a directive kind on the step (with ids resolved through the object
-- manager), or nil.
HGP.Names = safe(function(step, kind, qid)
    if type(step) ~= "table" or type(step.directives) ~= "table" then return nil end
    local out, seen = {}, {}
    local function add(n) if str(n) and not seen[n] then seen[n] = true; out[#out + 1] = n end end
    for _, d in ipairs(step.directives) do
        if type(d) == "table" and d.kind == kind and (qid == nil or d.questId == nil or d.questId == qid) then
            for _, n in ipairs(type(d.names) == "table" and d.names or {}) do add(n) end
            for _, id in ipairs(type(d.ids) == "table" and d.ids or {}) do add(npcName(id)) end
        end
    end
    return #out > 0 and out or nil
end, nil)

-- The first directive of a kind. A goto / waypoint is the quest's CURRENT
-- stage point (pick-up, the objective being worked, or the hand-in), because
-- the engine's arms walk to First(step, "goto") when their NPC is not in sight.
-- A hand step's goto is ONLY that stage point: nil (a kill with no spots) is
-- the answer, never the compiled pick-up / hand-in goto directive behind it.
HGP.First = safe(function(step, kind)
    if type(step) ~= "table" then return nil end
    if (kind == "goto" or kind == "waypoint") and type(step.hand) == "table" then
        return stagePoint(step.hand.k)
    end
    for _, d in ipairs(type(step.directives) == "table" and step.directives or {}) do
        if type(d) == "table" and d.kind == kind then return d end
    end
    return nil
end, nil)

HGP.Describe = safe(function(step) return type(step) == "table" and step.text or nil end, nil)
-- One extra world reader: the map the player is on (rxp's r.mapId), for a
-- pickup / handin on another map. nil when unreadable (a question, not a map).
HGP.LiveReaders = function()
    local r = {}
    pcall(function()
        local C = C_Map
        local m = C and C.GetBestMapForUnit and unwrap(C.GetBestMapForUnit("player")) or nil
        if type(m) == "number" then r.mapId = m end
    end)
    return r
end
HGP.Automation = function() return nil end
HGP.QuestObjects = function() return nil end
HGP.OnActivate = function()
    if sel then log("Info", "hand guide '%s' is the active guide.", tostring(sel.guide)) end
end

-- Test/reset hook (offline tests only).
function HGP._Reset() HGP.Select(nil) end

-- Registration: once the registry exists (flavours gate it to classic_beta).
function HGP.Register()
    local GS = AA and AA.GuideSource
    if not (GS and GS.Register) then return false end
    local ok, r = pcall(GS.Register, GS, HGP)
    return ok and r == true
end

-- Give quest.guide_source back if a run left it borrowed. The SAME rule as
-- control.lua's C.GiveBackSource: only while it still reads "questingv2"
-- (a source the user picked meanwhile stands); the saved { value = v } is
-- restored, nil-safe (nothing saved / a saved nil = unset = GuideSource's
-- default), and the saved value is cleared. -> true when it restored.
function HGP.GiveBackSource(cfg)
    if not (type(cfg) == "table" and cfg.Get and cfg.Set) then return false end
    local restored = false
    local ok = pcall(function()
        local saved = cfg:Get(HGP.PREV_KEY)
        if cfg:Get(HGP.SOURCE_KEY) == HGP.id then
            local prev = type(saved) == "table" and saved.value or nil
            if prev == HGP.id then prev = nil end
            cfg:Set(HGP.SOURCE_KEY, prev)
            restored = true
            log("Info", "quest.guide_source was left on '%s' by an unfinished Questing V2 run; restored to '%s'.",
                HGP.id, tostring(prev or "default"))
        end
        if saved ~= nil then cfg:Set(HGP.PREV_KEY, nil) end
    end)
    return ok and restored
end

-- Only when no run can be live: the engine is just loading, or nothing runs.
local function giveBackIfIdle()
    if sel or (AA and AA.running == true) then return false end
    return HGP.GiveBackSource(AA and AA.Config)
end
HGP._GiveBackIfIdle = giveBackIfIdle

if type(AA) == "table" then
    AA.HandGuide = HGP
    HGP.Register()
    pcall(giveBackIfIdle)
    -- The per-character profile may bind after the engine loads: check it too.
    if type(AA.Events) == "table" and type(AA.Events.On) == "function" then
        pcall(AA.Events.On, AA.Events, "CONFIG_PROFILE_CHANGED", function() pcall(giveBackIfIdle) end)
    end
end

return HGP
