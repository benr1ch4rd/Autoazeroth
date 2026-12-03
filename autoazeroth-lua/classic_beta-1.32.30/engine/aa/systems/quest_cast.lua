-- aa/systems/quest_cast.lua
-- AA.QuestCast: casting a spell because the RestedXP guide says so.
-- RXP fix backlog Wave 4, package P4-A (RXP-29, RXP-30), 2026-10-22.
-- Tests: tools/test_quest_cast.lua.
--
-- === THE INTERFACE (called by AA.QuestArms:Dispatch -- see quest_arms.lua) ==
--
--   QuestCast:Handle(act, ctx) -> "running" | "done" | "pass", why
--
--   ctx.key == "cast"    (ACTION; RXP-29) act = { action = "cast", spellId,
--       spellIds, unit, purpose = "travel" | "pet" | "buff" | "utility",
--       reagent } -- named by the adapter only when the spell reads known, RXP
--       waits on the cast (or, for a textOnly button, the step's zone is not
--       reached), the bot is out of combat, the spell is off cooldown and (a
--       teleport) its rune is not at a definite 0. purpose = "travel" has
--       no owner switch (owner, 2026-10-22: quest.cast_travel is not read).
--       "done" finishes the step like a service errand.
--   ctx.key == "castOn"  (FIELD; RXP-30) act.action == "work", act.castOn =
--       { spells = { "Lesser Heal", ... }, units = { "Guard Roberts", ... } },
--       act.questId, act.objective -- a heal / buff cast ON a friendly NPC for
--       a quest objective. "done" = this tick's work is done (the engine treats
--       it as running; the objective counter is the predicate the adapter reads
--       next tick); "pass" falls back to the old work arm for that tick.
--   ctx = { idx, key, engine = QuestEngine, memo (per step+key episode),
--           first, since, now }
--
-- === RULES (backlog RXP-29 / RXP-30, owner O-7) ===========================
--
-- * NEVER IN COMBAT. A cast is never issued while UnitAffectingCombat reads
--   true; `cast` declines (the step is passed), `castOn` falls back for the
--   tick (the engine's fight handling owns combat).
-- * The act is the licence. The adapter re-decides it every tick against
--   RestedXP's own WaitingOn, so a teleport rune is only spent while RXP waits
--   on the cast (O-7). The checks here are re-made at the moment of the cast
--   (known, cooldown, rune, combat) because a tick is long enough for them to
--   change.
-- * Dismount and stop first; a Druid in a form leaves it before a `cast`
--   (Teleport: Moonglade is a caster-form spell). Warrior stances are never
--   touched.
-- * Cast through AA.Engine.CastByID -- the engine's own GCD-guarded, secure-
--   keypress path every rotation spell uses (bot_move.lua:787 explains why a
--   bare CastSpellByID from our ticker is ADDON_ACTION_FORBIDDEN).
-- * Confirm the EFFECT: a teleport changes the map, a summon puts a pet out,
--   a buff shows its aura, anything else is confirmed by the cast succeeding
--   (UNIT_SPELLCAST_SUCCEEDED, a passive watcher -- the gatherer's measured
--   pattern, gatherer/script.lua:3770) or by RestedXP no longer waiting.
-- * One retry, then PASS with the reason. NEVER LOOP: attempts are also kept
--   ACROSS episodes per (guide, step, spell), so an action that flips away and
--   back cannot re-cast the same spell for ever.
-- * A nil is a question: an unreadable read never counts as "no". The only
--   reads that stop a cast are DEFINITE ones (known == false, rune == 0,
--   cooldown > GCD, in combat == true).
local Host, AA = ...

-- The active Guide Provider's reader; AA.RXP itself by default (and when AA.Guide is absent).
local function guide() return (AA.Guide and AA.Guide()) or AA.RXP end

local QC = {
    name = "QuestCast",
    MAX_TRIES = 2,          -- a cast and one retry
    START_GRACE = 1.6,      -- s after the press for a cast bar / success to show
    CAST_SLACK = 3,         -- s past the spell's own cast time
    CAST_CAP = 15,          -- s a cast bar is trusted when the cast time is unread, and the
                            -- window a reagent-costing press (rune, shard) is never repeated in
    PET_UNREAD_SECS = 10,   -- s to wait on an unreadable pet family before passing
    EFFECT_SECS = { travel = 25, pet = 6, buff = 4, utility = 3 },
    STOP_SECS = 4,          -- s allowed to come to a stop / dismount
    GCD_MAX = 1.6,          -- a cooldown this short is the GCD: wait, do not pass
    RECAST_GUARD = 180,     -- s a landed (guide, step, spell) is not cast again
    -- castOn
    CAST_RANGE = 28,        -- yd (surface distance, [CBAPI-30.1]); heals are 40
    UNIT_REST = 120,        -- s before the same unit is cast on again
    MAX_ROUNDS = 3,         -- full rounds on units with no objective progress
    MAX_FAILS = 4,          -- failed presses on one step
    -- Reagents the adapter's CAST_REAGENT does not list (P4-F hand-off): the
    -- Warlock summons that cost a Soul Shard. Imp (688) needs none.
    REAGENT = { [697] = 6265, [712] = 6265, [691] = 6265 },
    _landed = {},           -- "<guide>:<idx>:<spell>" -> GetTime of the landing
    _tries = {},            -- same key -> presses so far (across episodes)
    cast = { startAt = 0, startId = nil, doneAt = 0, doneId = nil,
             failAt = 0, failId = nil, stopAt = 0, installed = false },
}

-- === READS (each pcall'd, three-valued where it matters) ===================

function QC._now()
    local t = 0
    pcall(function() t = GetTime() end)
    return t
end

function QC._num(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end

function QC._flag(fn, ...)
    if type(fn) ~= "function" then return nil end
    local args = { ... }
    local v
    local ok = pcall(function()
        v = fn(unpack(args))
        if AA.Unwrap then v = AA.Unwrap(v) end
        if v == 1 then v = true elseif v == 0 then v = false end
    end)
    if not ok then return nil end
    if v == true then return true end
    if v == false or v == nil then return false end
    return nil
end

function QC._inCombat() return QC._flag(UnitAffectingCombat, "player") end

-- Casting or channelling anything right now: true / false (unreadable = false,
-- the Actions:IsCasting polarity -- at worst one wasted press).
function QC._casting()
    local c = false
    pcall(function() if UnitCastingInfo and UnitCastingInfo("player") ~= nil then c = true end end)
    if c then return true end
    pcall(function() if UnitChannelInfo and UnitChannelInfo("player") ~= nil then c = true end end)
    return c
end

function QC._mapId()
    local m
    pcall(function()
        local C = C_Map
        if C and C.GetBestMapForUnit then m = QC._num(C.GetBestMapForUnit("player")) end
    end)
    return type(m) == "number" and m or nil
end

function QC._petOut() return QC._flag(UnitExists, "pet") end

-- Summon spell -> the demon it brings (UnitCreatureFamily, lowercased).
QC.PET_DEMON = { [688] = "imp", [697] = "voidwalker", [712] = "succubus", [691] = "felhunter" }

-- Is the pet out the one spell `id` summons? true / false / nil. For a pet
-- spell with no known demon, any pet out answers (the old rule). A pet that
-- is out but whose family cannot be read is a question (nil), never a yes:
-- with the Imp out, a step waiting on Summon Voidwalker is not "done".
function QC._petIs(id)
    local out = QC._petOut()
    if out ~= true then return out end
    local want = QC.PET_DEMON[id]
    if not want then return true end
    local fam
    pcall(function()
        fam = UnitCreatureFamily("pet")
        if AA.Unwrap then fam = AA.Unwrap(fam) end
    end)
    if type(fam) ~= "string" or fam == "" then return nil end
    return fam:lower() == want
end

-- The spell's own cast time, seconds (0 for an instant; nil unread).
function QC._castTime(id)
    local ct
    pcall(function()
        local C = C_Spell
        local info = C and C.GetSpellInfo and C.GetSpellInfo(id)
        if type(info) == "table" then ct = QC._num(info.castTime) end
    end)
    if type(ct) ~= "number" then return nil end
    return ct / 1000
end

-- Not enough mana for it: true / false / nil.
function QC._noMana(id)
    local nm
    pcall(function()
        local C = C_Spell
        local f = (C and C.IsSpellUsable) or IsUsableSpell
        if not f then return end
        local _, n = f(id)
        if AA.Unwrap then n = AA.Unwrap(n) end
        nm = n
    end)
    if nm == true then return true end
    if nm == false then return false end
    return nil
end

-- The engine's world (the adapter's readers merged): knowsSpell, itemCount,
-- cooldownLeft, waitingOn, hasAura, mapId, inCombat. {} when unreadable.
function QC._world(ctx)
    local E = ctx and ctx.engine
    local w
    if E and type(E._routeWorld) == "function" then
        local ok, v = pcall(E._routeWorld, E)
        if ok and type(v) == "table" then w = v end
    end
    return w or {}
end

function QC._call(w, name, ...)
    local f = w[name]
    if type(f) ~= "function" then return nil end
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

-- RXP's step index for route step idx (they are normally the same number).
function QC._stepIndex(idx)
    local si
    pcall(function()
        local R = guide()
        local st = R and R.Step and R:Step(idx)
        si = type(st) == "table" and st.index or nil
    end)
    return si or idx
end

-- Does RestedXP still wait on a `cast` for this step? true / false / nil.
function QC._rxpWaitsCast(w, idx)
    local v = QC._call(w, "waitingOn", QC._stepIndex(idx))
    if type(v) ~= "table" then return nil end
    for i = 1, #v do if v[i] == "cast" then return true end end
    return false
end

function QC._guideName()
    local n
    pcall(function()
        local R = guide()
        local info = R and R.GuideInfo and R:GuideInfo()
        n = info and info.name
    end)
    return type(n) == "string" and n or "?"
end

function QC._log(fmt, ...)
    local args = { ... }
    pcall(function() AA.Log:Debug("QuestCast", fmt, unpack(args)) end)
end

function QC._spellName(id)
    local nm
    pcall(function()
        local C = C_Spell
        if C and C.GetSpellName then nm = C.GetSpellName(id) end
        if AA.Unwrap then nm = AA.Unwrap(nm) end
    end)
    if type(nm) == "string" and nm ~= "" then return nm end
    return "spell " .. tostring(id)
end

-- === THE CAST WATCHER (passive; it records, it never acts) ================
-- Measured on the live client (gatherer/script.lua:3770): UNIT_SPELLCAST_*
-- carry a clean "player" token and the spell id; both are laundered anyway.
function QC.onCastEvent(ev, unit, _, spellId)
    local u = (AA.Unwrap and AA.Unwrap(unit)) or unit
    if u ~= "player" then return end
    local id = QC._num(spellId)
    local C, t = QC.cast, QC._now()
    if ev == "UNIT_SPELLCAST_START" or ev == "UNIT_SPELLCAST_CHANNEL_START" then
        C.startAt, C.startId = t, id
    elseif ev == "UNIT_SPELLCAST_SUCCEEDED" then
        C.doneAt, C.doneId = t, id
    elseif ev == "UNIT_SPELLCAST_FAILED" or ev == "UNIT_SPELLCAST_INTERRUPTED"
        or ev == "UNIT_SPELLCAST_FAILED_QUIET" then
        C.failAt, C.failId = t, id
    elseif ev == "UNIT_SPELLCAST_STOP" or ev == "UNIT_SPELLCAST_CHANNEL_STOP" then
        C.stopAt = t
    end
end

function QC.installWatch()
    if QC.cast.installed then return true end
    local ok = pcall(function()
        -- One frame for the life of the module: a RegisterEvent that throws
        -- must not make every later tick create another one.
        local f = QC.cast.frame
        if not f then
            f = (Host and Host.CreateEventFrame and Host.CreateEventFrame("Frame"))
                or CreateFrame("Frame")
            QC.cast.frame = f
        end
        f:RegisterEvent("UNIT_SPELLCAST_START")
        f:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
        f:RegisterEvent("UNIT_SPELLCAST_STOP")
        f:RegisterEvent("UNIT_SPELLCAST_FAILED")
        f:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
        f:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
        f:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
        f:SetScript("OnEvent", function(_, ev, unit, castGUID, spellId)
            pcall(QC.onCastEvent, ev, unit, castGUID, spellId)
        end)
        QC.cast.frame = f
    end)
    QC.cast.installed = ok and true or false
    return QC.cast.installed
end

-- Since `at`: did spell `id` succeed / fail / start?
function QC._succeededSince(id, at) local C = QC.cast; return C.doneId == id and C.doneAt >= at end
function QC._failedSince(id, at) local C = QC.cast; return C.failId == id and C.failAt >= at end
function QC._startedSince(id, at) local C = QC.cast; return C.startId == id and C.startAt >= at end

-- === GETTING READY: mounted, moving, a druid form =========================
-- "running", why while it is still getting ready; nil when ready.
function QC._settle(memo, t, allowForm)
    memo.settleAt = memo.settleAt or t
    local mounted = false
    pcall(function() mounted = AA.IsMounted and AA.IsMounted() or false end)
    if mounted then
        if t - memo.settleAt > QC.STOP_SECS then return "pass", "could not dismount to cast" end
        pcall(function() if AA.Actions and AA.Actions.Dismount then AA.Actions:Dismount() end end)
        return "running", "dismounting to cast"
    end
    local moving = false
    pcall(function() moving = AA.IsMoving and AA.IsMoving("player") or false end)
    if moving then
        if t - memo.settleAt > QC.STOP_SECS then return "pass", "could not stop moving to cast" end
        pcall(function() if AA.Navigation and AA.Navigation.Stop then AA.Navigation:Stop() end end)
        return "running", "stopping to cast"
    end
    if allowForm then
        local cls, form
        pcall(function() local _, c = UnitClass("player"); cls = AA.Unwrap and AA.Unwrap(c) or c end)
        if cls == "DRUID" then
            pcall(function() form = QC._num(GetShapeshiftForm()) end)
            if type(form) == "number" and form > 0 and not memo.formLeft then
                memo.formLeft = true
                pcall(function()
                    local f = CancelShapeshiftForm
                    if not f then return end
                    local H = AA.Host
                    if not (H and type(H.Unlock) == "function") then return end
                    H.Unlock(f)
                end)
                return "running", "leaving the druid form to cast"
            end
        end
    end
    return nil
end

function QC._press(id, target)
    local LN = AA.Engine
    if not (LN and type(LN.CastByID) == "function") then return false end
    return (pcall(LN.CastByID, id, target))
end

-- === RXP-29: A SPELL THE GUIDE SAYS TO CAST ===============================

function QC._effect(purpose, id, memo, w)
    if purpose == "travel" then
        local m = QC._mapId()
        if m and memo.startMap and m ~= memo.startMap then return true end
        return false
    elseif purpose == "pet" then
        return QC._petIs(id) == true and memo.petBefore ~= true
    elseif purpose == "buff" then
        return QC._call(w, "hasAura", "player", id) == true
    end
    return false
end

function QC:_cast(act, ctx)
    local id = tonumber(act.spellId) or (type(act.spellIds) == "table" and tonumber(act.spellIds[1]))
    if not id then return "pass", "the guide names no spell id to cast" end
    local purpose = act.purpose or "utility"
    local label = QC._spellName(id)
    local memo = ctx.memo or {}
    ctx.memo = memo
    local t = ctx.now or QC._now()
    local w = QC._world(ctx)
    local key = ("%s:%s:%d"):format(QC._guideName(), tostring(ctx.idx), id)
    QC.installWatch()

    -- A cast in flight: ours, or not yet confirmed.
    if memo.pressAt then
        local at = memo.pressAt
        if QC._succeededSince(id, at) and not memo.landedAt then
            memo.landedAt = QC.cast.doneAt
            QC._landed[key] = memo.landedAt
            QC._log("%s cast for guide step %s (%s).", label, tostring(ctx.idx), purpose)
        end
        if memo.landedAt then
            if QC._effect(purpose, id, memo, w) then
                return "done", ("%s cast -- %s"):format(label,
                    purpose == "travel" and "the map changed" or purpose == "pet" and "the pet is out"
                    or purpose == "buff" and "the aura is up" or "done")
            end
            if purpose == "utility" or QC._rxpWaitsCast(w, ctx.idx) == false then
                return "done", ("%s cast"):format(label)
            end
            if t - memo.landedAt > (QC.EFFECT_SECS[purpose] or 5) then
                return "pass", ("%s was cast but its effect was not seen in %d s"):format(label,
                    QC.EFFECT_SECS[purpose] or 5)
            end
            return "running", ("%s cast -- waiting for it to take effect"):format(label)
        end
        -- No success yet. The effect alone also proves it (no watcher, a
        -- missed event).
        if QC._effect(purpose, id, memo, w) then
            QC._landed[key] = t
            return "done", ("%s cast"):format(label)
        end
        if not QC._failedSince(id, at) then
            -- Still on the cast bar (bounded by the spell's own cast time; an
            -- unread cast time trusts the bar up to CAST_CAP -- a 10 s
            -- teleport is not judged failed at 4.6 s).
            local limit = memo.castTime and (memo.castTime + QC.CAST_SLACK + QC.START_GRACE)
                or QC.CAST_CAP
            if QC._casting() and (t - at) < limit then
                return "running", ("casting %s"):format(label)
            end
            -- A moment for the bar (or an instant's SUCCEEDED) to show.
            if (t - at) < QC.START_GRACE then return "running", ("casting %s"):format(label) end
            -- A press that spends something (a teleport's rune, a summon's
            -- shard) is never repeated inside the window: without a DEFINITE
            -- failure, the success may simply not have been seen yet.
            if memo.costly and (t - at) < QC.CAST_CAP then
                return "running", ("waiting to see whether %s landed"):format(label)
            end
            -- No watcher could be installed: an instant utility spell has no
            -- other witness; trust the press once it did not error.
            if not QC.cast.installed and purpose == "utility" then
                QC._landed[key] = t
                return "done", ("%s cast"):format(label)
            end
        end
        -- This press did not land.
        memo.pressAt = nil
        if (QC._tries[key] or 0) >= QC.MAX_TRIES then
            return "pass", ("%s did not cast after %d tries"):format(label, QC._tries[key])
        end
        return "running", ("%s did not cast -- trying once more"):format(label)
    end

    -- Never loop: landed recently, or out of tries, across episodes.
    local landed = QC._landed[key]
    if landed and (t - landed) < QC.RECAST_GUARD then
        return "done", ("%s was already cast for this step"):format(label)
    end
    if (QC._tries[key] or 0) >= QC.MAX_TRIES then
        return "pass", ("%s did not cast after %d tries"):format(label, QC._tries[key])
    end

    -- The checks, re-made at the moment of the cast. Definite answers only.
    local cmb = w.inCombat
    if cmb == nil then cmb = QC._inCombat() end
    if cmb == true then return "pass", ("in combat -- %s is never cast in a fight"):format(label) end
    if QC._call(w, "knowsSpell", id) == false then
        return "pass", ("%s is not in the spellbook"):format(label)
    end
    local left = QC._call(w, "cooldownLeft", "spell", id)
    if type(left) == "number" and left > QC.GCD_MAX then
        return "pass", ("%s is on cooldown (%d s left)"):format(label, math.floor(left + 0.5))
    end
    local rune = tonumber(act.reagent) or QC.REAGENT[id] 
    if rune and QC._call(w, "itemCount", rune) == 0 then
        return "pass", ("%s needs a reagent (item %d) and none is in the bags"):format(label, rune)
    end
    -- Already true: no cast needed (the pet is out, the buff is up). The pet
    -- must be THE demon this spell summons; another demon out means cast
    -- (it replaces it); a pet out that cannot be told apart holds, then
    -- passes -- a shard is never spent and a step never "done" on a nil.
    if purpose == "pet" then
        local is = QC._petIs(id)
        if is == true then return "done", "that pet is already out" end
        if is == nil then
            memo.petUnreadAt = memo.petUnreadAt or t
            if t - memo.petUnreadAt > QC.PET_UNREAD_SECS then
                return "pass", "which pet is out could not be read -- not summoning on a guess"
            end
            return "running", "waiting to read which pet is out"
        end
        memo.petUnreadAt = nil
    end
    -- A teleport already taken (the map changed since an earlier press of
    -- this episode): never a second rune.
    if purpose == "travel" and memo.startMap then
        local m = QC._mapId()
        if m and m ~= memo.startMap then return "done", ("%s cast -- the map changed"):format(label) end
    end
    if purpose == "buff" and QC._call(w, "hasAura", "player", id) == true then
        return "done", ("%s is already up"):format(label)
    end
    if type(left) == "number" and left > 0 then return "running", ("waiting for the global cooldown") end
    if QC._casting() then return "running", "waiting for the current cast to end" end
    local v, why = QC._settle(memo, t, true)
    if v then return v, why end

    -- Cast.
    memo.startMap = memo.startMap or QC._mapId() or w.mapId
    memo.petBefore = QC._petIs(id)
    memo.costly = (purpose == "travel" or rune ~= nil) and true or nil
    memo.castTime = QC._castTime(id)
    if not QC._press(id) then return "pass", "this build has no engine cast (AA.Engine.CastByID)" end
    memo.pressAt = t
    memo.settleAt = nil
    QC._tries[key] = (QC._tries[key] or 0) + 1
    QC._log("casting %s (%d) for guide step %s, try %d (%s).", label, id, tostring(ctx.idx),
        QC._tries[key], purpose)
    return "running", ("casting %s, as the guide says"):format(label)
end

-- === RXP-30: A HEAL / BUFF CAST ON A FRIENDLY QUEST NPC ===================

-- fulfilled, finished for the act's objective (nil, nil when unreadable).
function QC._objective(act)
    local q = tonumber(act.questId)
    if not q then return nil, nil end
    local f, done
    pcall(function()
        local QS = AA.QuestState
        local list = QS and QS.Objectives and QS:Objectives(q)
        if type(list) ~= "table" then return end
        local n = tonumber(act.objective)
        local ob
        if n then ob = list[n]
        else
            for i = 1, #list do
                if type(list[i]) == "table" and list[i].finished ~= true then ob = list[i]; break end
            end
            if not ob and #list > 0 then ob = list[1] end
        end
        if type(ob) == "table" then f, done = ob.fulfilled, ob.finished end
    end)
    if type(f) ~= "number" then f = nil end
    if done ~= true and done ~= false then done = nil end
    return f, done
end

-- The ids to cast, best known rank of each name; nil entries dropped.
function QC._spellIds(names)
    local out, unknown = {}, {}
    for _, nm in ipairs(names or {}) do
        local id
        pcall(function()
            local CS = AA.ClassicSpells
            if CS and CS.Id then id = CS:Id(nm) end
        end)
        if not id then
            pcall(function()
                local C = C_Spell
                local info = C and C.GetSpellInfo and C.GetSpellInfo(nm)
                local sid = type(info) == "table" and QC._num(info.spellID) or nil
                if sid and ((IsPlayerSpell and IsPlayerSpell(sid) == true)
                    or (IsSpellKnown and IsSpellKnown(sid) == true)) then id = sid end
            end)
        end
        if id then out[#out + 1] = { id = id, name = nm } else unknown[#unknown + 1] = nm end
    end
    return out, unknown
end

function QC._nameMatch(engine, name, want)
    if engine and type(engine._nameIs) == "function" then
        local ok, v = pcall(engine._nameIs, name, want)
        if ok then return v == true end
    end
    return type(name) == "string" and type(want) == "string" and name:lower() == want:lower()
end

-- The nearest friendly unit by one of the names, not resting, not refused.
function QC._findUnit(engine, units, memo, t)
    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil end
    local pool
    pcall(function() pool = OM:List("units") end)
    if type(pool) ~= "table" then return nil end
    local best, bd, bg
    for _, u in ipairs(pool) do
        pcall(function()
            local nm = AA.Unwrap and AA.Unwrap(u.name) or u.name
            local g = AA.Unwrap and AA.Unwrap(u.guid) or u.guid
            local d = u.distance
            if type(d) ~= "number" or type(nm) ~= "string" or g == nil then return end
            if u.dead == true or u.hostile == true or u.enemy == true then return end
            if memo.bad[g] then return end
            local rest = memo.rest[g]
            if rest and (t - rest) < QC.UNIT_REST then return end
            local hit = false
            for i = 1, #units do if QC._nameMatch(engine, nm, units[i]) then hit = true end end
            if hit and (not bd or d < bd) then best, bd, bg = u, d, g end
        end)
    end
    return best, bd, bg
end

function QC:_castOn(act, ctx)
    local plan = act.castOn
    if type(plan) ~= "table" or type(plan.units) ~= "table" or #plan.units == 0 then
        return "pass", "no unit to cast on"
    end
    local memo = ctx.memo or {}
    ctx.memo = memo
    memo.rest = memo.rest or {}
    memo.bad = memo.bad or {}
    memo.fails = memo.fails or 0
    memo.rounds = memo.rounds or 0
    local t = ctx.now or QC._now()
    local engine = ctx.engine
    local who = tostring(plan.units[1])
    QC.installWatch()

    local f, finished = QC._objective(act)
    if finished == true then return "done", ("the objective on %s is complete"):format(who) end
    if f and memo.lastF == nil then memo.lastF = f end
    if f and memo.lastF and f > memo.lastF then
        memo.lastF, memo.rounds = f, 0          -- progress: the casts are crediting
    end
    if QC._inCombat() == true then
        return "pass", ("in combat -- nothing is cast on %s in a fight"):format(who)
    end
    if memo.rounds >= QC.MAX_ROUNDS then
        return "pass", ("cast on %s %d times with no quest credit"):format(who, memo.rounds)
    end
    if memo.fails >= QC.MAX_FAILS then
        return "pass", ("%d casts on %s failed"):format(memo.fails, who)
    end

    -- A press in flight.
    if memo.pressAt then
        local id, at = memo.pressId, memo.pressAt
        if QC._casting() and (t - at) < 15 then return "running", ("casting on %s"):format(who) end
        local ok = QC._succeededSince(id, at)
        local bad = QC._failedSince(id, at)
        if not ok and not bad and not QC.cast.installed then ok = (t - at) >= QC.START_GRACE end
        if not ok and not bad then
            if (t - at) < QC.START_GRACE then return "running", ("casting on %s"):format(who) end
            bad = true
        end
        memo.pressAt = nil
        if bad then
            memo.fails = memo.fails + 1
            if memo.fails >= QC.MAX_FAILS then
                return "pass", ("%d casts on %s failed"):format(memo.fails, who)
            end
        else
            memo.spellAt = (memo.spellAt or 1) + 1
        end
    end

    local spells, unknown = QC._spellIds(plan.spells)
    if #spells == 0 then
        return "pass", ("knows none of the spells the guide names (%s)"):format(table.concat(unknown, ", "))
    end

    -- The unit: the one in hand, else the nearest not yet cast on.
    local u, d, g
    if memo.guid then
        pcall(function()
            local OM = AA.ObjectManager
            for _, x in ipairs(OM:List("units")) do
                local xg = AA.Unwrap and AA.Unwrap(x.guid) or x.guid
                if xg == memo.guid and x.dead ~= true then u, d, g = x, x.distance, xg end
            end
        end)
        if not u then memo.guid, memo.spellAt = nil, nil end
    end
    if not u then
        u, d, g = QC._findUnit(engine, plan.units, memo, t)
        if not u then
            return "pass", ("no %s in sight to cast on"):format(table.concat(plan.units, " / "))
        end
        memo.guid, memo.spellAt = g, 1
    end

    -- This unit has had every spell: rest it, count the round.
    if (memo.spellAt or 1) > #spells then
        memo.rest[g] = t
        memo.rounds = memo.rounds + 1
        memo.guid, memo.spellAt = nil, nil
        return "done", ("cast on %s -- watching the quest counter"):format(who)
    end

    local x, y, z
    pcall(function() x, y, z = u.position() end)
    if type(d) == "number" and d > QC.CAST_RANGE then
        if not x then return "pass", ("%s has no readable position"):format(who) end
        local nav = engine and engine._navTo
        if type(nav) ~= "function" then return "pass", "no way to walk to the unit" end
        memo.settleAt = nil
        pcall(nav, x, y, z, QC.CAST_RANGE - 6, false, who)
        return "running", ("walking to %s to cast"):format(who)
    end
    local v, why = QC._settle(memo, t, false)
    if v then return v, why end
    if x then pcall(function() if AA.Steering then AA.Steering:FacePoint(x, y) end end) end

    -- Target it, then make sure the target is that friendly unit.
    local ptr = engine and type(engine._ptrOf) == "function" and engine._ptrOf(u) or nil
    if ptr == nil then pcall(function() ptr = u.pointer end) end
    if ptr == nil or type((AA.Native and AA.Native.TargetUnit)) ~= "function" then
        return "pass", ("could not target %s"):format(who)
    end
    pcall((AA.Native and AA.Native.TargetUnit), ptr)
    local hostile = QC._flag(UnitCanAttack, "player", "target")
    if hostile == true then
        memo.bad[g] = true
        memo.guid = nil
        return "running", ("%s is not friendly -- looking for another"):format(who)
    end
    local tn
    pcall(function() tn = UnitName("target"); if AA.Unwrap then tn = AA.Unwrap(tn) end end)
    if type(tn) == "string" then
        local hit = false
        for i = 1, #plan.units do if QC._nameMatch(engine, tn, plan.units[i]) then hit = true end end
        if not hit then
            memo.miss = (memo.miss or 0) + 1
            if memo.miss >= 3 then memo.bad[g], memo.guid, memo.miss = true, nil, 0 end
            return "running", ("targeting %s"):format(who)
        end
    end
    memo.miss = 0

    local sp = spells[memo.spellAt or 1]
    local okGcd = true
    pcall(function() if AA.Actions and AA.Actions.IsOnGCD and AA.Actions:IsOnGCD() then okGcd = false end end)
    if not okGcd or QC._casting() then return "running", "waiting for the global cooldown" end
    if QC._noMana(sp.id) == true then return "running", ("waiting for mana to cast %s"):format(sp.name) end
    if not QC._press(sp.id, "target") then return "pass", "this build has no engine cast (AA.Engine.CastByID)" end
    memo.pressAt, memo.pressId = t, sp.id
    QC._log("casting %s (%d) on %s for quest %s.", sp.name, sp.id, tostring(who), tostring(act.questId))
    return "running", ("casting %s on %s, as the guide says"):format(sp.name, who)
end

function QC:Handle(act, ctx)
    if type(act) ~= "table" then return "pass", "no action" end
    ctx = type(ctx) == "table" and ctx or {}
    if ctx.key == "castOn" then return self:_castOn(act, ctx) end
    if ctx.key == "cast" or act.action == "cast" then return self:_cast(act, ctx) end
    return "pass", ("QuestCast does not carry '%s'"):format(tostring(ctx.key))
end

AA.QuestCast = QC
return QC
