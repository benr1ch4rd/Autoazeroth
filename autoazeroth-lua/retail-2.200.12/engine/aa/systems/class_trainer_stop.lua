-- aa/systems/class_trainer_stop.lua -- AA.ClassTrainerStop
--
-- A LEVELLING CHARACTER GOES AND LEARNS ITS NEW CLASS SPELLS.
--
-- Owner, 2026-11-08: a level 9 troll hunter spent five hours for four levels and
-- six deaths and "deals almost no damage". MEASURED live on that character
-- (classic_beta, Idont): IsPlayerSpell true for Auto Shot, Raptor Strike 1,
-- Arcane Shot, Serpent Sting 1, Hunter's Mark; false for Concussive Shot (level
-- 8) and Raptor Strike 2 (level 8), with 35 silver in the purse. Nothing in the
-- bot ever went to the class trainer for them: AA.Trainer only trains when the
-- GUIDE has a "train" step, and the Durotar guide puts its Razor Hill class
-- trainer step (54) after the Thunder Ridge quests, a dozen levels' worth of
-- walking later. A trainer visit is the guide's, never the level's.
--
-- This is the level's. Out of combat, with the quest engine idle enough
-- (AA.TownStop's own start rules), when the class tables (AA.ClassSpells,
-- the client's own DB2 levels) list a rank at or under this character's level
-- that IsPlayerSpell says it does not have, and the purse can pay for at least
-- one of them, it:
--
--   1. asks AA.Trainer.NearestClassTrainer where the nearest trainer of this
--      class stands (the guide's own harvested trainers, then the imported
--      claims -- a claim, not a fact), within MAX_YD on this map;
--   2. walks there (AA.Navigation), opens that trainer by name (AA.Interact,
--      service "trainer"; the gossip menu is its business);
--   3. hands the open window to AA.Trainer:Visit with the "Train your class
--      spells" goal -- it buys one row at a time, proves each, never goes under
--      buy.reserve, never buys in combat -- and
--   4. goes back to questing.
--
-- classic_beta ONLY (AA.Trainer.Forever()). Switch: trainer.auto_trip (default
-- on). Also off when the owner switched class training off
-- (quest.train_class_skills).
--
-- A NIL IS A QUESTION. An unreadable level, class, purse or spell is never a
-- reason to walk: nothing is "missing" unless IsPlayerSpell definitely says
-- false.
--
-- NO LOOPS. Each id that was pending when a visit ended and is still unlearned
-- (the trainer does not sell it: a pet spell, a quest spell) is not a reason
-- for another trip; a priced rank the purse could not pay waits for the purse
-- to reach its price; and every visit starts a cooldown.
--
-- ONE CALL FROM THE QUEST ENGINE: QuestEngine:Tick asks Gate(self) just under
-- the town stop; a string answer owns the tick. Runs offline:
-- tools/test_class_trainer_stop.lua.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or Host.issecretvalue
    if f then return f(...) end
    return false
end

local CTS = { name = "ClassTrainerStop" }
AA.ClassTrainerStop = CTS

local LOG = "ClassTrainerStop"

CTS.cfg = {
    KEY_ENABLED   = "trainer.auto_trip",
    DEF_ENABLED   = true,
    -- The class tables are read at most this often.
    CHECK_S       = 10,
    -- The trainer must be this near (same map).
    MAX_YD        = 1800,
    -- A rank with no price in our table is worth a trip once the purse, less
    -- the reserve, holds this much (1 silver): the window prices it.
    UNPRICED_FLOOR = 100,
    -- After a visit (any outcome) no new trip starts for this long.
    COOLDOWN_S    = 120,
    -- The whole trip, and walks started.
    EPISODE_S     = 300,
    MAX_WALKS     = 4,
    ARRIVE_YD     = 4,
}

-- Spells in the class tables that a CLASS trainer does not sell (the Beast
-- Training quest and the pet trainers give these; Throw is a weapon master's).
CTS.NOT_SOLD = {
    ["call pet"] = true, ["dismiss pet"] = true, ["revive pet"] = true,
    ["feed pet"] = true, ["tame beast"] = true, ["beast lore"] = true,
    ["beast training"] = true, ["throw"] = true,
    -- The ranged weapon attacks come with the weapon SKILL (a weapon master's), not a class
    -- trainer's window. Measured 2026-11-14, a rogue on classic_beta: the stop listed these
    -- three as "to learn", walked 216 yd, and the window held only Gouge and Sinister Strike.
    ["shoot bow"] = true, ["shoot crossbow"] = true, ["shoot gun"] = true,
}

-- Season of Discovery RUNE spells in the class tables: a rune, never a class trainer's row. Blocked
-- BY ID, because the trainer does sell the real spell of the same name later (Tiger's Fury at 24).
-- Measured live 2026-11-22 (druid L7): "Tiger's Fury L1, 4000c" (417045) set a 4000c hold, so Wrath
-- rank 2 and Thorns (90c each) were never bought and the druid died 8 times at one step.
CTS.NOT_SOLD_IDS = { [417045] = true, [414647] = true, [1322605] = true }

CTS._ep = nil
CTS._checkAt = 0
CTS._lastEnd = nil
CTS._done = {}        -- [spell id] = true: pending at a visit's end, still not learned
CTS._holdMoney = nil  -- a visit that could not pay waits for the purse to reach this
CTS._bad = {}         -- [lower trainer name] = why: would not open / was not there
CTS._lastSay = nil

-- ---------------------------------------------------------------- utilities

local function logf(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then L[level](L, LOG, fmt, ...) end
end

local function isSecret(v)
    local f = issecretvalue
    if type(f) ~= "function" then return false end
    local okS, s = pcall(f, v)
    return okS and s and true or false
end

local function num(v)
    if v == nil then return nil end
    if AA.UnwrapNum then
        local okU, u = pcall(AA.UnwrapNum, v)
        if okU then v = u end
    end
    if isSecret(v) then return nil end
    return tonumber(v)
end

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

local function lower(s) return type(s) == "string" and s:lower() or nil end

local function cfgGet(key, def)
    local v
    pcall(function() if AA.Config and AA.Config.Get then v = AA.Config:Get(key, def) end end)
    if v == nil then return def end
    return v
end

local function playerPos()
    local x, y, z
    pcall(function()
        local OM = AA.ObjectManager
        if OM and OM.GetPlayerPosition then x, y, z = OM:GetPlayerPosition() end
    end)
    return num(x), num(y), num(z)
end

local function mapId()
    local m
    pcall(function() m = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID() end)
    return tonumber(m)
end

local function inCombat()
    local c = false
    pcall(function()
        if AA.SafeBool then c = AA.SafeBool(false, UnitAffectingCombat, "player")
        else c = UnitAffectingCombat("player") and true or false end
    end)
    return c
end

local function interactBusy()
    local busy = false
    pcall(function() busy = AA.Interact and AA.Interact._busy and true or false end)
    return busy
end

local function navigating()
    local on = false
    pcall(function()
        on = AA.Navigation and AA.Navigation.IsNavigating and AA.Navigation:IsNavigating() and true or false
    end)
    return on
end

-- ---------------------------------------------------------------- the rules

-- The class token and level, or nil.
local function classAndLevel()
    local cls, lvl
    pcall(function()
        local _, t = UnitClass("player")
        if AA.Unwrap then t = AA.Unwrap(t) end
        if type(t) == "string" and t ~= "" then cls = t:upper() end
    end)
    pcall(function()
        local l = UnitLevel("player")
        lvl = num(l)
    end)
    if not (cls and lvl and lvl >= 1) then return nil end
    return cls, lvl
end

local function purse()
    local m
    pcall(function() m = num(GetMoney()) end)
    return m
end

-- What this class could have learned by `level` and has not. Pure but for the
-- reads it is handed:
--   spells   AA.ClassSpells[class]  name -> { {level, spellId}, ... }
--   costs    AA.TrainerCosts[class] spellId -> { lvl, cost }  (may be nil)
--   isKnown  function(id) -> true / false / nil
-- Returns rows ({ name, level, id, cost|nil }, highest level first) and
-- unreadable (true when any rank could not be asked: the list may be short).
function CTS.Pending(spells, costs, level, isKnown)
    local rows, unreadable = {}, false
    if type(spells) ~= "table" or type(level) ~= "number" then return rows, true end
    for name, ranks in pairs(spells) do
        if type(ranks) == "table" and not CTS.NOT_SOLD[lower(name) or ""] then
            -- A RANK BELOW A KNOWN RANK IS NOT MISSING (2026-11-19, a level 10 rogue: Sinister Strike and
            -- Eviscerate were "to learn" on every reload -- the check asked about rank 1's id, which a character
            -- holding rank 2+ does not report as known -- and the bot walked 290-355 yd to the trainer each
            -- time and learned nothing). Learning a higher rank replaces the lower, so only ranks ABOVE the
            -- highest known one can be pending.
            local knownAt = 0
            for i = 1, #ranks do
                local at, id = ranks[i][1], ranks[i][2]
                if type(at) == "number" and at <= level and type(id) == "number" and isKnown(id) == true and at > knownAt then
                    knownAt = at
                end
            end
            for i = 1, #ranks do
                local at, id = ranks[i][1], ranks[i][2]
                -- Level 0 is "no level row in the DB2": nobody can act on that.
                if type(at) == "number" and at >= 1 and at <= level and type(id) == "number" and at >= knownAt
                   and not CTS.NOT_SOLD_IDS[id] then
                    local k = isKnown(id)
                    if k == nil then
                        unreadable = true
                    elseif k == false then
                        local c = type(costs) == "table" and costs[id] or nil
                        c = type(c) == "table" and tonumber(c.cost) or nil
                        if c and c <= 0 then c = nil end
                        rows[#rows + 1] = { name = name, level = at, id = id, cost = c }
                    end
                end
            end
        end
    end
    table.sort(rows, function(a, b)
        if a.level ~= b.level then return a.level > b.level end
        if a.name ~= b.name then return a.name < b.name end
        return a.id < b.id
    end)
    return rows, unreadable
end

-- Is any pending row worth a trip with this purse (copper) and reserve? A priced
-- row must fit; an unpriced one needs UNPRICED_FLOOR to spare. A nil purse is a
-- question, never a yes.
function CTS.Worth(rows, money, reserve)
    if type(money) ~= "number" then return false end
    local spare = money - (tonumber(reserve) or 0)
    for i = 1, #rows do
        local c = rows[i].cost
        if c then
            if c <= spare then return true end
        elseif spare >= CTS.cfg.UNPRICED_FLOOR then
            return true
        end
    end
    return false
end

-- The rows that have not already been through a visit that left them behind.
function CTS.Fresh(rows, done)
    local out = {}
    for i = 1, #rows do
        if not (done and done[rows[i].id]) then out[#out + 1] = rows[i] end
    end
    return out
end

local function spellKnown(id)
    local f = IsPlayerSpell
    if type(f) ~= "function" then return nil end
    local okK, v = pcall(f, id)
    if not okK or v == nil or isSecret(v) then return nil end
    return v and true or false
end

function CTS:Enabled()
    local T = AA.Trainer
    if not (T and T.Visit and T.Forever and T.Forever() == true) then return false end
    if cfgGet(CTS.cfg.KEY_ENABLED, CTS.cfg.DEF_ENABLED) == false then return false end
    if cfgGet("quest.train_class_skills", true) == false then return false end
    -- THE GUIDE ADDON'S OWN TRAIN STEPS ARE NOT TRUSTED TO HAVE TAUGHT ANYTHING
    -- (owner, 2026-11-19, a level 7 rogue on the Polestar source: its steps 3, 7 and 16 read
    -- "Learn new spells from Keryn Sylvius", all ticked done, with Stealth, Backstab, Pick
    -- Pocket and Gouge still unlearned and 213c in the purse). This used to stand down
    -- under that source (owner, 2026-11-14: "it is running to the trainer, it already has
    -- the spells"), which left nothing to train it. Wanted() only offers a trip for a
    -- rank IsPlayerSpell definitely says is missing and the purse can pay for, so a
    -- character the guide HAS taught makes no trip; Fresh() and the cooldown stop repeats.
    return true
end

-- What is pending now, fresh and worth a trip: rows, or nil.
function CTS:Wanted()
    local cls, lvl = classAndLevel()
    if not cls then return nil end
    local spells = AA.ClassSpells and AA.ClassSpells[cls]
    local rows = {}
    if type(spells) == "table" then
        rows = CTS.Pending(spells, AA.TrainerCosts and AA.TrainerCosts[cls], lvl, spellKnown)
        rows = CTS.Fresh(rows, CTS._done)
    end
    if #rows == 0 then
        -- A hunter whose pet has training points the hunter has nothing left to
        -- teach it for: the class trainer sells the pet skills too (one trip a
        -- level -- AA.HunterPetCare keeps the count). Not a class spell, so it
        -- has no id, no price and no level in the tables.
        local HPC = AA.HunterPetCare
        local want = false
        if cls == "HUNTER" and HPC and HPC.TrainerTripWanted then
            local okW, w = pcall(HPC.TrainerTripWanted, HPC)
            want = okW and w and true or false
        end
        if not want then return nil end
        rows = { { name = "pet skills", level = lvl, id = -1 } }
    end
    local money = purse()
    local reserve = 0
    pcall(function() reserve = AA.Trainer.Settings().reserve or 0 end)
    -- A hold waits for the purse to reach the cheapest rank a visit could NOT pay. It must not block a
    -- rank the purse CAN pay (2026-11-21, measured live: a level 7 warrior with 447c held at 8000 for
    -- Execute never bought Rend, Charge or Thunder Clap at 100c each). So under a hold only the
    -- affordable priced rows count; none -> wait, as before.
    if CTS._holdMoney and money and money < CTS._holdMoney then
        local payable = {}
        for i = 1, #rows do
            local c = rows[i].cost
            if c and c <= (money - reserve) then payable[#payable + 1] = rows[i] end
        end
        if #payable == 0 then return nil end
        rows = payable
    end
    if not CTS.Worth(rows, money, reserve) then return nil end
    return rows
end

-- ------------------------------------------------------------- the episode

function CTS:_say(ep)
    local s
    if ep.phase == "visit" then s = ("class trainer -- learning from %s"):format(tostring(ep.name))
    else s = ("class trainer -- going to %s"):format(tostring(ep.name)) end
    return s
end

function CTS:_open(ep)
    local I = AA.Interact
    if not (I and I.Run) then ep.phase, ep.failWhy = "failed", "no interact"; return end
    ep.phase = "open"
    local gen = ep.gen
    local started = false
    pcall(function()
        started = I:Run({ service = "trainer", label = "ClassTrainerFrame", unitName = ep.name },
            function(okI, why)
                if CTS._ep ~= ep or ep.gen ~= gen then return end
                if okI then ep.phase = "visit"
                else ep.phase, ep.failWhy = "failed", tostring(why) end
            end) ~= false
    end)
    if not started and ep.phase == "open" then
        ep.phase, ep.failWhy = "failed", ep.failWhy or "interact refused"
    end
end

local function inSight(name)
    local obj
    pcall(function()
        local OM = AA.ObjectManager
        if not (OM and OM.NearestByName and name) then return end
        obj = OM:NearestByName("units", name)
    end)
    return obj
end

function CTS:_walk(ep, t)
    ep.walks = (ep.walks or 0) + 1
    if inSight(ep.name) then return self:_open(ep) end
    local _, _, pz = playerPos()
    local z = ep.z
    if not z then
        pcall(function()
            if AA.MapTravel and AA.MapTravel.GroundZNear then z = tonumber(AA.MapTravel.GroundZNear(ep.tx, ep.ty, pz)) end
        end)
    end
    z = z or pz
    local N = AA.Navigation
    if not (N and N.MoveTo and z) then ep.phase, ep.failWhy = "failed", "no navigation"; return end
    ep.phase = "walk"
    local gen = ep.gen
    pcall(function()
        N:MoveTo(ep.tx, ep.ty, z, function(okN, why)
            if CTS._ep ~= ep or ep.gen ~= gen then return end
            if okN then ep.phase = "arrived"
            else ep.phase, ep.walkWhy = "stopped", tostring(why) end
        end, nil, { owner = "travel", groundOnly = true, arriveWithin = CTS.cfg.ARRIVE_YD })
    end)
end

function CTS:_finish(ep, how, t, status)
    if CTS._ep ~= ep then return end
    CTS._ep = nil
    CTS._lastEnd = t
    -- Whatever is STILL pending the trainer did not give is not asked for again.
    -- A priced row the purse could not pay stays eligible, and the next trip
    -- waits for the purse to reach the cheapest of them.
    CTS._holdMoney = nil
    local cls, lvl = classAndLevel()
    if cls then
        local spells = AA.ClassSpells and AA.ClassSpells[cls]
        local left = CTS.Pending(spells, AA.TrainerCosts and AA.TrainerCosts[cls], lvl, spellKnown)
        local money, reserve = purse(), 0
        pcall(function() reserve = AA.Trainer.Settings().reserve or 0 end)
        for i = 1, #left do
            local r = left[i]
            if r.cost and money and r.cost > (money - reserve) then
                local need = r.cost + reserve
                if not CTS._holdMoney or need < CTS._holdMoney then CTS._holdMoney = need end
            elseif ep.rowsRead then
                -- ONLY a visit that read the trainer's rows may say a spell is
                -- not sold here. One that never had a usable window (walked
                -- away from, closed under it, never opened -- War, 2026-11-21
                -- 23:24) concludes nothing: the next trip asks again.
                CTS._done[r.id] = true
            end
        end
    end
    pcall(function()
        local HPC = AA.HunterPetCare
        if HPC and HPC.NoteTrainerVisit then HPC:NoteTrainerVisit() end
    end)
    logf("Info", "class trainer trip over (%s) -- back to questing.", tostring(how))
end

function CTS:Abort(reason)
    local ep = CTS._ep
    if not ep then return false end
    CTS._ep = nil
    CTS._lastEnd = now()
    pcall(function()
        if ep.phase == "walk" and AA.Navigation and AA.Navigation.Stop and navigating() then AA.Navigation:Stop() end
    end)
    pcall(function()
        if ep.phase == "open" and AA.Interact and AA.Interact.Stop then AA.Interact:Stop("class trainer: " .. tostring(reason)) end
    end)
    pcall(function()
        if AA.Trainer and AA.Trainer.Reset and ep.phase == "visit" then AA.Trainer:Reset() end
    end)
    logf("Info", "class trainer trip abandoned (%s).", tostring(reason))
    return true
end

function CTS:_fail(ep, why, t)
    CTS._bad[lower(ep.name) or ""] = tostring(why)
    logf("Info", "class trainer: %s -- %s.", tostring(ep.name), tostring(why))
    self:_finish(ep, "could not reach the trainer", t, "failed")
    return nil
end

-- The trip in hand. Returns the status reason, or nil when it is over.
function CTS:_continue(ep, t)
    if (t - ep.at) > CTS.cfg.EPISODE_S then
        self:Abort(("took longer than %d s"):format(CTS.cfg.EPISODE_S))
        return nil
    end
    local T = AA.Trainer
    if ep.phase == "visit" then
        -- The window's rows, read at least once: see _finish.
        if not ep.rowsRead then
            pcall(function()
                local rows = T.Read and T.Read()
                if type(rows) == "table" and #rows > 0 then ep.rowsRead = true end
            end)
        end
        local goal = T.GoalFor({ text = "Train your class spells" })
        local status, d
        local okV = pcall(function() status, d = T:Visit(goal, { key = "class_trainer_stop" }) end)
        if not okV then
            pcall(function() T:Reset() end)
            self:_finish(ep, "the trainer module threw", t, "failed")
            return nil
        end
        if status == "wait" then return self:_say(ep) end
        -- A visit the trainer module FINISHED ("done") had its window up and read, even when that
        -- window held 0 rows (Lock, 2026-11-22 04:04: an empty Nartok, then a 493 yd trip back every
        -- 2 min for two talents no trainer sells). Only a failed or abandoned visit concludes nothing.
        if status == "done" then ep.rowsRead = true end
        d = type(d) == "table" and d or {}
        self:_finish(ep, tostring(status) .. (d.why and (": " .. tostring(d.why)) or ""), t, status)
        return nil
    end
    if interactBusy() and ep.phase == "open" then return self:_say(ep) end
    if ep.phase == "walk" then
        if navigating() then return self:_say(ep) end
        ep.phase = "stopped"
    end
    if ep.phase == "stopped" then
        if (ep.walks or 0) < CTS.cfg.MAX_WALKS then
            self:_walk(ep, t)
            return self:_say(ep)
        end
        return self:_fail(ep, "the walk kept stopping (" .. tostring(ep.walkWhy) .. ")", t)
    end
    if ep.phase == "arrived" then
        if inSight(ep.name) then
            self:_open(ep)
            if ep.phase == "open" or ep.phase == "visit" then return self:_say(ep) end
        else
            return self:_fail(ep, "not at the listed spot", t)
        end
    end
    if ep.phase == "open" then return self:_fail(ep, "the interact was stopped", t) end
    if ep.phase == "failed" then return self:_fail(ep, ep.failWhy or "failed", t) end
    return self:_say(ep)
end

-- May a trip START now? The town stop's rules (not in combat, dead, on a taxi,
-- a boat or world route, another errand or a window open), when it is loaded.
function CTS:_mayStart(qe, t)
    if AA.paused then return false end
    do
        local QE = AA.QuestEngine
        if QE and QE.EscortKeep and QE.EscortKeep("a class trainer trip") then return false end
    end
    -- A grind route stays inside its circle: a trainer trip would walk the
    -- character off it between kills (tester report 2026-11-11, 1100 yd away).
    if type(qe) == "table" and qe._grind then return false end
    local TS = AA.TownStop
    if TS and TS._mayStart then
        local okM, may = pcall(TS._mayStart, TS, qe, t)
        if okM then return may and true or false end
    end
    if inCombat() then return false end
    return true
end

-- THE ONE CALL. From QuestEngine:Tick, under the town stop. Never throws.
function CTS:Gate(qe)
    local okG, why = pcall(CTS._gate, CTS, qe)
    if okG then return why end
    if not CTS._gateWarned then
        CTS._gateWarned = true
        logf("Warn", "class trainer trip failed: %s", tostring(why))
    end
    return nil
end

function CTS:_gate(qe)
    local t = now()
    local ep = CTS._ep
    if not self:Enabled() then
        if ep then self:Abort("switched off") end
        return nil
    end
    if ep then
        if inCombat() then return nil end
        local TS = AA.TownStop
        if TS and TS.Travelling and TS.Travelling(qe) then self:Abort("a boat, zeppelin or world route took over") return nil end
        return self:_continue(ep, t)
    end
    if (t - (CTS._checkAt or 0)) < CTS.cfg.CHECK_S then return nil end
    CTS._checkAt = t
    if CTS._lastEnd and (t - CTS._lastEnd) < CTS.cfg.COOLDOWN_S then return nil end

    local rows = self:Wanted()
    if not rows then return nil end
    if not self:_mayStart(qe, t) then return nil end

    local px, py, pz = playerPos()
    local map = mapId()
    if not (px and py and map) then return nil end
    local at, why
    pcall(function() at, why = AA.Trainer.NearestClassTrainer({ x = px, y = py, map = map }) end)
    if type(at) ~= "table" or not (num(at.x) and num(at.y)) then
        if CTS._lastSay ~= "none" then
            CTS._lastSay = "none"
            logf("Info", "%d class spell(s) to learn (%s...), but no class trainer is known: %s.",
                #rows, tostring(rows[1].name), tostring(why or "no answer"))
        end
        CTS._lastEnd = t
        return nil
    end
    local d = num(at.d)
    local nm = lower(at.name) or ""
    if (d and d > CTS.cfg.MAX_YD) or CTS._bad[nm] then
        CTS._lastEnd = t
        return nil
    end
    ep = { at = t, name = at.name, tx = num(at.x), ty = num(at.y), z = num(at.z), qe = qe, gen = 1, walks = 0,
           map = map }
    CTS._ep = ep
    CTS._lastSay = nil
    local list = {}
    for i = 1, math.min(#rows, 4) do list[i] = rows[i].name .. " (L" .. rows[i].level .. ")" end
    logf("Info", "%d class spell(s) to learn (%s%s) and %s to spend: walking %.0f yd to %s (%s).",
        #rows, table.concat(list, ", "), #rows > 4 and ", ..." or "",
        tostring(purse()) .. "c", d or -1, tostring(at.name), tostring(at.source))
    self:_walk(ep, t)
    return self:_say(ep)
end

function CTS:Report()
    local ep = CTS._ep
    if not ep then return ("idle enabled=%s"):format(tostring(self:Enabled())) end
    return ("%s phase=%s walks=%d"):format(self:_say(ep), tostring(ep.phase), ep.walks or 0)
end

function CTS:Init()
    logf("Debug", "ready")
    return self
end

return CTS
