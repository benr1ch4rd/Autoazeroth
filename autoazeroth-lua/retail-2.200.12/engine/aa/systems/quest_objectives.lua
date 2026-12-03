-- aa/systems/quest_objectives.lua
-- AA.QuestObjectives: the QuestingV2 objective types the quest engine had no arm
-- for -- talk, emote, escort, duel, follow, wait, usespell, fly. LAYER 2 of
-- docs/superpowers/specs/2026-11-12-questing-v2-objective-types.md (2026-11-12).
-- Tests: tools/test_quest_objectives.lua.
--
-- === THE INTERFACE =========================================================
--
--   QuestObjectives:Handle(act, ctx) -> "running" | "done" | "pass", why
--
-- Registered in AA.QuestArms.ARMS (quest_arms.lua) as ACTION keys, one per
-- act.action below, dispatched through QuestEngine:_routeArm. The act is the
-- action table the guide provider's StepAction returns (the hand-guide provider
-- builds them from the quest file; the field names are the directive field
-- names of the spec's contract table):
--
--   talk      { npcId, names, gossip (option position), wx, wy, radius,
--               questId?, objective?,
--               npcs = { { npcId, names, wx, wy }, ... }, count }   (several NPCs
--               for ONE log credit: each one the log has not credited is
--               spoken to in turn; the log objective completing ends it)
--   emote     { emote ("SIT" ...), near = { npc / object / x,y,z }, nearNames,
--               buff (aura id), wx, wy, radius, questId?, objective? }
--   escort    { npcId, names, to = { x, y, z }, wx, wy, questId }
--   duel      { npcId, names, wx, wy, questId?, objective? }
--   follow    { npcId, names, wx, wy, questId?, objective? }
--   wait      { seconds, aura (aura id), wx, wy, questId?, objective? }
--   usespell  { spellId | spell (name), on = { npc, names, object, objectNames,
--               x, y, z, self }, wx, wy, questId?, objective? }
--   fly       { names (flight master), to (taxi node name), wx, wy }
--
-- === THE RULES THIS FILE FOLLOWS ============================================
--
-- * JUDGED BY THE LIVE LOG, NEVER BY A RETURN (quest_engine header). An act
--   that carries questId (+ objective) is finished when the quest log says the
--   objective is finished (or the quest ready to hand in). Until then the arm
--   keeps working.
-- * A QUEST-SCOPED ACT IS NEVER "done" AND NEVER "pass". The engine's "done"
--   advances the whole route step (_routeAdvance), and a hand-guide step is a
--   whole quest: advancing it would skip the quest's remaining objectives and
--   its hand-in. So with a questId the arm answers "running" for both -- the
--   next StepAction reads the log and names the next objective -- and a thing
--   it cannot do is HELD ("running", with the reason on the panel), never
--   passed. (QuestArms:Uncapped lifts the engine's ARM_MAX_SECS pass for these
--   acts too; the hand-guide provider's stuck clocks are the watchdog.) An act
--   with NO questId (fly, wait, a bare emote) is a plain directive and may be
--   "done" / "pass" as the contract says.
-- * A NIL IS A QUESTION. An unreadable log is "unknown" (keep working), an
--   unreadable aura is "not seen yet" (keep waiting), never "finished".
-- * Every API call is pcall'd; secret values go through AA.Unwrap.
-- * Never in combat for the quiet arms (talk, emote, wait, usespell, fly).
-- * Natives that take a unit go through the engine's ptrOf (a NUMBER or nothing:
--   a table handed to a native crashed the client, quest_interaction.lua).
--
-- === VERIFIED VS NOT VERIFIED ===============================================
--
-- VERIFIED OFFLINE ONLY (tools/test_quest_objectives.lua, a faked client): the
-- verdict logic, the log-judged finish, the hold-never-pass rule, the register
-- and tick of an escort through the engine's existing escort mode.
-- NOT VERIFIED LIVE (the owner will test each):
--   talk      that the gossip option index chosen here is the option the
--             quest file means (C_GossipInfo.GetOptions order), and that a
--             talk credit lands on the gossip window opening.
--   emote     that DoEmote / the /sit macro credits the objective; that
--             DoEmote("SIT") while already seated is harmless (client-api
--             31.8 owes it); the buff aura read from the engine tick.
--   escort    everything live -- see MD/classic_beta/escort-stay-in-range.md.
--   duel      the whole arm: StartDuel through Unlock, that a quest NPC accepts,
--             that the rotation fights a duelist (it is not hostile until the
--             countdown ends) and that the bot stops when the duel is won.
--   follow    that the NPC's position reads every tick while it walks.
--   wait      the aura read; nothing else.
--   usespell  ground-targeted spells (a point) are NOT supported: the spell is
--             cast with no ground click; an object is faced, not targeted.
--   fly       NumTaxiNodes / TaxiNodeName / TaxiNodeGetType / TakeTaxiNode
--             on classic_beta through Unlock (aa/systems/navigation.lua boards
--             the same way) and the gossip taxi option.
local Host, AA = ...

local QO = {
    name = "QuestObjectives",
    TALK_YD = 2.8,         -- 2D yd to stand from an NPC to click it (interact range is ~3)
    FOLLOW_YD = 6,         -- follow: close again above this, stand below it
    DUEL_YD = 8,           -- duel: challenge from within this
    EMOTE_NEAR_YD = 8,     -- emote beside an NPC: close enough to count
    GOSSIP_WAIT = 2.5,     -- s a talk dialog is given to credit before it is closed and redone
    PRESS_GAP = 3,         -- s between two presses of one thing
    EMOTE_GAP = 12,        -- s before an emote is made again
    EMOTE_MAX = 3,         -- presses of one emote per episode
    DUEL_GAP = 15,         -- s before a duel is challenged again
    DUEL_MAX = 6,
    CAST_GAP = 6,          -- s a landed cast is given to credit before the next
    CAST_MAX = 8,
    FLY_GAP = 2.5,         -- s between boarding presses (a single TakeTaxiNode often no-ops)
    FLY_TRIES = 12,
    FIND_SECS = 6,         -- s at the guide's point with nobody found before saying so
    SERVICE_REACH = 120,
    MULTI_RETRIES = 3,     -- talk with several NPCs: close-and-redo cycles on one NPC before the next is tried
}

-- === READS (each pcall'd) ====================================================

local function unwrap(v)
    if AA and AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
    end
    return v
end

local function now()
    local t
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

local function playerXY()
    local x, y, z
    pcall(function() x, y, z = Host.ObjectPosition("player") end)
    x, y, z = tonumber(unwrap(x)), tonumber(unwrap(y)), tonumber(unwrap(z))
    return x, y, z
end

local function dist2(x, y)
    local px, py = playerXY()
    if not (px and x and y) then return nil end
    return ((px - x) ^ 2 + (py - y) ^ 2) ^ 0.5
end

local function log(level, fmt, ...)
    local args = { ... }
    pcall(function()
        local L = AA and AA.Log
        if L and L[level] then L[level](L, "QuestObjectives", fmt, unpack(args)) end
    end)
end

-- true / false / nil for a boolean-ish client read.
local function flag(fn, ...)
    if type(fn) ~= "function" then return nil end
    local args = { ... }
    local v
    local ok = pcall(function()
        v = unwrap(fn(unpack(args)))
        if v == 1 then v = true elseif v == 0 then v = false end
    end)
    if not ok then return nil end
    if v == true then return true end
    if v == false or v == nil then return false end
    return nil
end

local function inCombat() return flag(AA.Host.UnitAffectingCombat, "player") end

local function onTaxi()
    return flag(UnitOnTaxi, "player")
end

local function frameShown(name)
    local f = AA.Host[name]
    local ok, v = pcall(function() return f and f:IsShown() end)
    return ok and v == true
end

local function targetName()
    local n
    pcall(function() n = unwrap(UnitName("target")) end)
    if type(n) == "string" and n ~= "" then return n end
    return nil
end

local function lower(s) return type(s) == "string" and s:lower() or nil end

local function firstName(act)
    local n = type(act.names) == "table" and act.names[1] or nil
    if type(n) == "string" and n ~= "" then return n end
    return nil
end

-- An aura on the player: true / false / nil (unreadable). Out of combat only
-- through Unlock ([CBAPI-1]); AA.CombatAuras' positive evidence first.
local function hasAura(id)
    id = tonumber(id)
    if not id then return nil end
    local CA = AA.CombatAuras or (AA.Engine and AA.Engine.CombatAuras)
    if CA and CA.Remains then
        local ok, left = pcall(CA.Remains, CA, "player", id)
        if ok and type(left) == "number" and left > 0 then return true end
    end
    if inCombat() ~= false then return nil end
    local C = C_UnitAuras
    if not (C and C.GetPlayerAuraBySpellID) then return nil end
    local ok, a = pcall(function()
        local H = AA.Host
        if not (H and type(H.Unlock) == "function") then error("no Unlock", 0) end
        return H.Unlock(C.GetPlayerAuraBySpellID, id)
    end)
    if not ok then return nil end
    return type(a) == "table"
end
QO._hasAura = hasAura

-- The live quest-log verdict for the act's objective: "done" / "open" / nil
-- (no questId, quest not in the log, or unreadable).
function QO._objective(act)
    local q = tonumber(act.questId)
    if not q then return nil end
    local QS = AA.QuestState
    if type(QS) ~= "table" then return nil end
    local ready
    pcall(function() ready = QS:IsReadyForTurnIn(q) end)
    if ready == true then return "done" end
    local list
    pcall(function() list = QS:Objectives(q) end)
    if type(list) ~= "table" or #list == 0 then return nil end
    local n = tonumber(act.objective)
    local ob
    if n then ob = list[n] end
    if not ob then
        if n then return nil end
        -- No index: done when every objective is.
        local allDone = true
        for i = 1, #list do
            if type(list[i]) == "table" and list[i].finished ~= true then allDone = false end
        end
        return allDone and "done" or "open"
    end
    if type(ob) ~= "table" then return nil end
    if ob.finished == true then return "done" end
    -- A "<Spell> cast" objective reads 1/1 from the start on WoW Forever and only
    -- `finished` moves (live 2026-11-16, The Goddess Provides 97979): the count
    -- is no judge of it, so an explicit finished == false stands.
    -- ...AND SO DOES EVERY 1/1-FROM-THE-START OBJECTIVE (Mag, 92597 Reading the
    -- Leylines, 2026-11-22: "Use your Read Ley Line ability near the Thendal Grove
    -- Ley Line" read 1/1 finished=false while open, and this said "done"). An
    -- explicit finished == false is open unless the TEXT's own count is full
    -- (the same ranking as QuestEngine._objDone).
    if ob.finished == false then
        local h, nd
        if type(ob.text) == "string" then h, nd = ob.text:match("(%d+)%s*/%s*(%d+)") end
        h, nd = tonumber(h), tonumber(nd)
        if h and nd and nd > 0 then return h >= nd and "done" or "open" end
        return "open"
    end
    if type(ob.required) == "number" and ob.required > 0 and type(ob.fulfilled) == "number"
        and ob.fulfilled >= ob.required then
        return "done"
    end
    return "open"
end

-- The log's numFulfilled for the act's objective (a number), or nil (no quest /
-- no index / unreadable). A nil is a question, never zero.
function QO._fulfilled(act)
    local q, n = tonumber(act.questId), tonumber(act.objective)
    if not (q and n) then return nil end
    local QS = AA.QuestState
    if type(QS) ~= "table" then return nil end
    local list
    pcall(function() list = QS:Objectives(q) end)
    local ob = type(list) == "table" and list[n] or nil
    if type(ob) ~= "table" then return nil end
    local f = ob.fulfilled
    if type(f) == "number" then return f end
    return nil
end

-- === VERDICT HELPERS =========================================================

-- The directive is carried out. A quest-scoped act is judged by the log and
-- must not advance the route step (see the header): it keeps "running".
local function fin(act, why)
    if tonumber(act.questId) then
        return "running", (why or "done") .. " -- the quest log moves the step on"
    end
    return "done", why
end

-- The arm cannot go on. Quest-scoped: held, never passed. Plain: passed.
local function cant(act, why)
    if tonumber(act.questId) then return "running", why end
    return "pass", why
end

-- === FINDING AND REACHING THE NPC ============================================

-- The nearest unit whose creature id is `id`.
local function unitById(engine, id)
    local OM = AA.ObjectManager
    if not (OM and OM.List and engine and type(engine._npcIdOf) == "function") then return nil end
    local best, bd
    pcall(function()
        local units = OM:List("units") or {}
        for i = 1, #units do
            local u = units[i]
            pcall(function()
                local g = unwrap(u.guid)
                if engine._npcIdOf(g) == id then
                    local d = tonumber(unwrap(u.distance)) or 1e9
                    if not bd or d < bd then best, bd = u, d end
                end
            end)
        end
    end)
    return best
end

-- The unit the act means: by name, else by npc id. `names`/`npcId` default to
-- the act's own; `alive` false allows a corpse (not needed here).
local function findUnit(engine, act, names, npcId)
    names = names or act.names
    npcId = npcId or act.npcId
    local who = type(names) == "table" and names[1] or nil
    if type(who) == "string" and who ~= "" and engine and type(engine._nearestUnit) == "function" then
        local ok, u = pcall(engine._nearestUnit, who, nil, false, false)
        if ok and u then return u, who end
    end
    local id = tonumber(npcId)
    if id then
        local u = unitById(engine, id)
        if u then return u, who or ("npc " .. tostring(id)) end
    end
    return nil, who or (id and ("npc " .. tostring(id))) or nil
end

local function unitXYZ(u)
    local x, y, z
    pcall(function() x, y, z = u.position() end)
    x, y, z = tonumber(unwrap(x)), tonumber(unwrap(y)), tonumber(unwrap(z))
    return x, y, z
end

local function ptrOf(engine, u)
    local p
    if engine and type(engine._ptrOf) == "function" then
        local ok, v = pcall(engine._ptrOf, u)
        if ok then p = v end
    end
    if type(p) ~= "number" then
        pcall(function() p = u.truePointer or u.pointer end)
    end
    if type(p) ~= "number" then return nil end
    return p
end

local function stopMoving()
    pcall(function() if AA.Navigation and AA.Navigation.Stop then AA.Navigation:Stop() end end)
end

local function face(x, y)
    pcall(function() if AA.Steering and x then AA.Steering:FacePoint(x, y) end end)
end

-- Walk to the act's own point (wx, wy) when it is farther than its radius.
-- true while walking.
local function walkToPoint(engine, act, reason, label, radius)
    local wx, wy = tonumber(act.wx), tonumber(act.wy)
    if not (wx and wy and engine and type(engine._routeWalkTo) == "function") then return false end
    local r = radius or tonumber(act.radius) or 8
    local d = dist2(wx, wy)
    if d and d <= r then return false end
    local ok, walking = pcall(engine._routeWalkTo, engine, wx, wy, r, reason, label)
    return ok and walking == true
end

-- Walk to a unit until within `yd` (2D). Returns "near" / "walking" / "unknown".
local function walkToUnit(engine, u, yd, who)
    local x, y, z = unitXYZ(u)
    if not x then return "unknown" end
    local d = dist2(x, y)
    if d == nil then return "unknown" end
    if d <= yd then return "near", d, x, y, z end
    if engine and type(engine._walk) == "function" then
        pcall(engine._walk, x, y, z or 0, math.max(yd - 1, 1.5), nil, who)
    end
    return "walking", d, x, y, z
end

local function targetUnit(engine, u)
    local ptr = ptrOf(engine, u)
    if ptr == nil or type((AA.Native and AA.Native.TargetUnit)) ~= "function" then return false end
    return (pcall((AA.Native and AA.Native.TargetUnit), ptr))
end

-- Not found: walk to the guide's point; once there, wait and say so.
-- Returns running, why.
local function lookFor(engine, act, m, t, who, what)
    who = who or what or "the target"
    if walkToPoint(engine, act, "walking to " .. who, who) then
        m.lostAt = nil
        return "running", "walking to " .. who
    end
    m.lostAt = m.lostAt or t
    if (t - m.lostAt) >= QO.FIND_SECS and not m.saidLost then
        m.saidLost = true
        log("Info", "%s is not where the guide puts them; still looking (the step is held, never passed).", who)
    end
    return "running", "looking for " .. who
end

-- === talk ====================================================================

local function gossipOptions()
    local opts
    pcall(function()
        local G = C_GossipInfo
        if G and G.GetOptions then opts = G.GetOptions() end
    end)
    if type(opts) ~= "table" then return nil end
    return opts
end

-- Press gossip option `idx` (its position in the menu). true when pressed.
local function pressGossip(idx)
    local opts = gossipOptions()
    if opts == nil then return false, "options unreadable" end
    local o = opts[idx]
    local G = C_GossipInfo
    if type(o) == "table" and tonumber(unwrap(o.gossipOptionID)) and G and G.SelectOption then
        local id = tonumber(unwrap(o.gossipOptionID))
        return (pcall(G.SelectOption, id)), "option " .. tostring(id)
    end
    if G and G.SelectOptionByIndex and #opts >= idx then
        return (pcall(G.SelectOptionByIndex, idx)), "index " .. tostring(idx)
    end
    return false, ("the menu has %d option(s), the file wants %d"):format(#opts, idx)
end

local function closeDialogs()
    local QI = AA.QuestInteraction
    if QI and QI.CloseNpcFrames then pcall(QI.CloseNpcFrames, QI) return end
    pcall(function() if CloseGossip then CloseGossip() end end)
    pcall(function() if CloseQuest then CloseQuest() end end)
end

-- SEVERAL NPCs, ONE CREDIT (act.npcs): the log shows one objective (e.g. 3/7)
-- credited once per NPC spoken to. Each NPC is spoken to with the ordinary
-- single-NPC talk (its own memo); an NPC counts as credited when the log's
-- numFulfilled ROSE after we spoke to it. Never from a nil: an unreadable count
-- credits nobody, so the same NPC is retried. An NPC that was spoken to
-- MULTI_RETRIES times without a credit is set aside for the others (never
-- passed: when every NPC left is set aside they all come back). The objective
-- completing is the engine's own check (QO:Handle) before this runs.
function QO:_talkMany(act, ctx)
    local m, E, t = ctx.memo, ctx.engine, ctx.now
    m.per, m.credited, m.aside, m.cycles = m.per or {}, m.credited or {}, m.aside or {}, m.cycles or {}
    local list = act.npcs
    local function sub(i)
        local e = list[i]
        return { action = "talk", npcId = e.npcId, names = e.names, gossip = act.gossip,
                 wx = e.wx or act.wx, wy = e.wy or act.wy, radius = act.radius,
                 questId = act.questId, objective = act.objective }
    end
    local function spoken(per)
        return per ~= nil and (per.talkedAt ~= nil or per.presses ~= nil or per.shownAt ~= nil or per.reopenAt ~= nil)
    end
    -- A credit: the count rose while we were engaged with the current NPC.
    local f = QO._fulfilled(act)
    if f ~= nil then
        if m.lastF ~= nil and f > m.lastF and m.cur and spoken(m.per[m.cur]) then
            m.credited[m.cur] = true
            log("Info", "talk: %s credited (%d of %s).", tostring((list[m.cur].names or {})[1] or list[m.cur].npcId),
                f, tostring(act.count))
            closeDialogs()
            m.cur = nil
        end
        m.lastF = f
    end
    local function open(i) return not m.credited[i] and not m.aside[i] end
    local anyOpen = false
    for i = 1, #list do if open(i) then anyOpen = true break end end
    if not anyOpen then
        local anyLeft = false
        for i = 1, #list do if not m.credited[i] then anyLeft = true end end
        if not anyLeft then
            return "running", "every listed NPC has been spoken to; waiting for the quest log"
        end
        m.aside, m.cycles = {}, {}
    end
    if not (m.cur and open(m.cur)) then
        -- Pick: the nearest open NPC in sight, else the first open one (the
        -- single-NPC talk walks to its point and looks for it).
        local best, bd
        for i = 1, #list do
            if open(i) then
                local u = findUnit(E, sub(i))
                if u then
                    local x, y = unitXYZ(u)
                    local d = x and dist2(x, y) or nil
                    if d and (not bd or d < bd) then best, bd = i, d end
                end
            end
        end
        if not best then for i = 1, #list do if open(i) then best = i break end end end
        m.cur = best
    end
    local i = m.cur
    m.per[i] = m.per[i] or {}
    local per = m.per[i]
    local v, why = self:_talk(sub(i), { memo = per, engine = E, now = t, since = ctx.since, idx = ctx.idx })
    if per.reopenAt and per.reopenAt ~= per._seenReopen then
        per._seenReopen = per.reopenAt
        m.cycles[i] = (m.cycles[i] or 0) + 1
        if m.cycles[i] >= QO.MULTI_RETRIES then
            m.aside[i], m.cur = true, nil
            log("Info", "talk: %s did not credit after %d tries; trying the others first.",
                tostring((list[i].names or {})[1] or list[i].npcId), m.cycles[i])
        end
    end
    return v, why
end

function QO:_talk(act, ctx)
    if type(act.npcs) == "table" and #act.npcs > 0 then return self:_talkMany(act, ctx) end
    local m, E, t = ctx.memo, ctx.engine, ctx.now
    local u, who = findUnit(E, act)
    local label = who or "the NPC"
    if not u then return lookFor(E, act, m, t, who, "the NPC") end
    m.lostAt = nil
    local state, d, x, y = walkToUnit(E, u, QO.TALK_YD, label)
    if state == "unknown" then return "running", "reading where " .. label .. " is" end
    if state == "walking" then
        m.shownAt, m.pressed = nil, nil
        return "running", ("walking to %s (%.0f yd)"):format(label, d)
    end
    face(x, y)
    local gossipUp = frameShown("GossipFrame")
    if gossipUp then
        m.shownAt = m.shownAt or t
        local want = tonumber(act.gossip)
        if want and not m.pressedAt and (m.presses or 0) < 6 then
            local ok, what = pressGossip(want)
            if ok then
                m.pressedAt, m.presses = t, (m.presses or 0) + 1
                log("Info", "talk: pressed gossip option %d (%s) of %s.", want, tostring(what), label)
                return "running", ("gossip option %d of %s pressed, waiting for the quest log"):format(want, label)
            end
            return "running", ("waiting for gossip option %d of %s (%s)"):format(want, label, tostring(what))
        end
        -- Nothing to press (no option named) or already pressed: give the log
        -- GOSSIP_WAIT to credit, then close and open the menu afresh.
        if (t - m.shownAt) >= QO.GOSSIP_WAIT and (not want or (m.pressedAt and (t - m.pressedAt) >= QO.GOSSIP_WAIT)) then
            closeDialogs()
            m.shownAt, m.pressedAt, m.reopenAt = nil, nil, t
            return "running", ("closing %s's window, the log has not credited the talk yet"):format(label)
        end
        return "running", ("talking to %s"):format(label)
    end
    m.shownAt, m.pressedAt = nil, nil
    if m.reopenAt and (t - m.reopenAt) < QO.PRESS_GAP then
        return "running", ("giving %s a moment before speaking again"):format(label)
    end
    local QI = AA.QuestInteraction
    if not (QI and QI.SoftInteract) then
        return cant(act, "AA.QuestInteraction is not loaded -- cannot speak to " .. label)
    end
    local okS, fired, gate = pcall(QI.SoftInteract, QI, u)
    if not okS then return "running", "the interact call threw -- trying again" end
    if fired ~= true and gate == "toofar" then return "running", ("closing on %s"):format(label) end
    m.talkedAt = t
    return "running", ("speaking to %s"):format(label)
end

-- === emote ===================================================================

QO.EMOTE_SLASH = { SIT = "/sit", STAND = "/stand" }

-- /sit and /stand are slash commands (exploration.lua: DoEmote("SIT") did not
-- sit live); everything else is DoEmote through Unlock, the function object.
function QO._emote(token)
    local X = AA.Exploration
    if type(X) == "table" and type(X._emote) == "function" then
        local ok, r = pcall(X._emote, token)
        if ok and r then return true end
    end
    local slash = QO.EMOTE_SLASH[token]
    local rm, unlock = Host.RunMacroText, Host.Unlock
    if slash and type(rm) == "function" and type(unlock) == "function" then
        if pcall(unlock, rm, slash, "LeftButton") then return true end
    end
    local fn = Host.DoEmote
    if type(fn) ~= "function" then return false end
    return (pcall(function()
        local H = AA.Host
        if not (H and type(H.Unlock) == "function") then error("no Unlock", 0) end
        H.Unlock(fn, token)
    end))
end

function QO:_emote_arm(act, ctx)
    local m, E, t = ctx.memo, ctx.engine, ctx.now
    local token = type(act.emote) == "string" and act.emote:upper() or nil
    if not token or token == "" then return cant(act, "the quest file names no emote") end
    local buff = tonumber(act.buff)
    if buff and hasAura(buff) == true then return fin(act, ("the aura %d is up after /%s"):format(buff, token:lower())) end
    local near = type(act.near) == "table" and act.near or {}

    -- Beside an NPC: close, target it, then emote.
    local nearNames = act.nearNames or (type(near.names) == "table" and near.names) or nil
    local nearId = near.npc or near.npcId
    if nearNames or nearId then
        local u, who = findUnit(E, act, nearNames, nearId)
        if not u then return lookFor(E, act, m, t, who, "the NPC to emote at") end
        m.lostAt = nil
        local state, d = walkToUnit(E, u, QO.EMOTE_NEAR_YD, who or "the NPC")
        if state == "unknown" then return "running", "reading where " .. tostring(who) .. " is" end
        if state == "walking" then return "running", ("walking to %s for /%s"):format(tostring(who), token:lower()) end
        if not m.targetedAt then
            targetUnit(E, u)
            m.targetedAt = t
            return "running", ("targeting %s for /%s"):format(tostring(who), token:lower())
        end
    else
        -- At the point: the act's own (wx, wy), or the near point.
        local a2 = act
        if tonumber(near.x) and tonumber(near.y) then a2 = { wx = near.x, wy = near.y, radius = act.radius } end
        if walkToPoint(E, a2, "walking to where the guide wants /" .. token:lower(), "the emote spot",
            tonumber(act.radius) or 5) then
            return "running", "walking to where the guide wants /" .. token:lower()
        end
    end

    -- Make the emote; settle; repeat sparingly while the credit is awaited.
    m.presses = m.presses or 0
    if m.pressedAt and (t - m.pressedAt) < QO.EMOTE_GAP then
        return "running", ("waiting for the credit after /%s"):format(token:lower())
    end
    if m.presses >= QO.EMOTE_MAX then
        return "running", ("/%s made %d times; still waiting for the quest log / aura"):format(token:lower(), m.presses)
    end
    stopMoving()
    if not QO._emote(token) then return cant(act, "no DoEmote on this build") end
    m.pressedAt, m.presses = t, m.presses + 1
    log("Info", "emote: /%s (press %d), as the guide asks.", token:lower(), m.presses)
    if not tonumber(act.questId) and not buff then
        -- Nothing to read back (an emote cannot be read): the press is the directive.
        return "done", ("/%s made (nothing to read it back by)"):format(token:lower())
    end
    return "running", ("/%s made, waiting for the credit"):format(token:lower())
end

-- === follow ==================================================================

function QO:_follow(act, ctx)
    local m, E, t = ctx.memo, ctx.engine, ctx.now
    local u, who = findUnit(E, act)
    local label = who or "the NPC"
    if not u then return lookFor(E, act, m, t, who, "the NPC to follow") end
    m.lostAt = nil
    local x, y, z = unitXYZ(u)
    if not x then return "running", "reading where " .. label .. " is" end
    local d = dist2(x, y)
    if d == nil then return "running", "reading where we are" end
    if d > QO.FOLLOW_YD then
        if E and type(E._walk) == "function" then pcall(E._walk, x, y, z or 0, 3, nil, label) end
        return "running", ("following %s (%.0f yd behind)"):format(label, d)
    end
    stopMoving()
    return "running", ("staying with %s"):format(label)
end

-- === wait ====================================================================

function QO:_wait(act, ctx)
    local m, E, t = ctx.memo, ctx.engine, ctx.now
    local secs, aura = tonumber(act.seconds), tonumber(act.aura)
    if not secs and not aura then return cant(act, "the wait names neither seconds nor an aura") end
    if walkToPoint(E, act, "walking to where the guide waits", "the wait spot", tonumber(act.radius) or 6) then
        return "running", "walking to where the guide waits"
    end
    if aura then
        local has = hasAura(aura)
        if has == true then return fin(act, ("the aura %d is up"):format(aura)) end
    end
    if secs then
        -- ctx.since is the episode's start, with fight time and gaps credited back.
        local waited = t - (tonumber(ctx.since) or t)
        if waited >= secs then return fin(act, ("waited %d s"):format(secs)) end
        return "running", ("waiting %d of %d s"):format(math.floor(waited), secs)
    end
    return "running", ("waiting for the aura %d"):format(aura)
end

-- === duel ====================================================================

function QO:_duel(act, ctx)
    local m, E, t = ctx.memo, ctx.engine, ctx.now
    local u, who = findUnit(E, act)
    local label = who or "the NPC"
    if not u then return lookFor(E, act, m, t, who, "the duellist") end
    m.lostAt = nil
    local state, d, x, y = walkToUnit(E, u, QO.DUEL_YD, label)
    if state == "unknown" then return "running", "reading where " .. label .. " is" end
    if state == "walking" then return "running", ("walking to %s to duel"):format(label) end
    face(x, y)
    -- The target must be the duellist.
    local tn = targetName()
    local want = lower(who)
    if not (tn and want and lower(tn):find(want, 1, true)) then
        targetUnit(E, u)
        return "running", ("targeting %s"):format(label)
    end
    -- Once the countdown ends the NPC reads attackable: fight it.
    if flag(UnitCanAttack, "player", "target") == true and m.challengedAt then
        pcall(function()
            local P = AA.Engine and AA.Engine.protected
            local fn = (type(P) == "table" and P.StartAttack) or Host.StartAttack
            if type(fn) == "function" then
                local H = AA.Host
                if fn == Host.StartAttack then
                    if H and type(H.Unlock) == "function" then H.Unlock(fn) end
                else fn() end
            end
        end)
        return "running", ("dueling %s"):format(label)
    end
    if inCombat() == true then return "running", ("in the duel with %s"):format(label) end
    if m.challengedAt and (t - m.challengedAt) < QO.DUEL_GAP then
        return "running", ("duel challenge sent to %s, waiting"):format(label)
    end
    if (m.challenges or 0) >= QO.DUEL_MAX then
        return "running", ("challenged %s %d times; holding for the log"):format(label, m.challenges)
    end
    stopMoving()
    local ok = pcall(function()
        local fn = Host.StartDuel
        if type(fn) ~= "function" then error("no StartDuel", 0) end
        local H = AA.Host
        if not (H and type(H.Unlock) == "function") then error("no Unlock", 0) end
        H.Unlock(fn, "target")
    end)
    if not ok then return cant(act, "this build has no StartDuel") end
    m.challengedAt, m.challenges = t, (m.challenges or 0) + 1
    log("Info", "duel: challenged %s (%d).", label, m.challenges)
    return "running", ("challenging %s to a duel"):format(label)
end

-- === usespell ================================================================

local function spellKnown(id)
    local a = flag(IsPlayerSpell, id)
    if a == true then return true end
    local b = flag(IsSpellKnown, id)
    if b == true then return true end
    if a == false and (b == false or b == nil) then return false end
    return nil
end

local function spellNameOf(id)
    local n
    pcall(function()
        local C = C_Spell
        if C and C.GetSpellName then n = unwrap(C.GetSpellName(id)) end
        if not n and C and C.GetSpellInfo then
            local i = C.GetSpellInfo(id)
            n = type(i) == "table" and unwrap(i.name) or nil
        end
    end)
    if type(n) == "string" and n ~= "" then return n end
    return nil
end

function QO:_usespell(act, ctx)
    local m, E, t = ctx.memo, ctx.engine, ctx.now
    local QC = AA.QuestCast
    if type(QC) ~= "table" then return cant(act, "AA.QuestCast is not loaded -- cannot cast") end
    local on = type(act.on) == "table" and act.on or {}
    local id = tonumber(act.spellId)
    local name = type(act.spell) == "string" and act.spell or nil
    if not id and not name then return cant(act, "the quest file names no spell") end
    if id then
        local known = spellKnown(id)
        if known == false then
            return "running", ("spell %d is not known yet -- train it first"):format(id)
        end
        name = name or spellNameOf(id)
    end

    -- Stand where the file says.
    if walkToPoint(E, act, "walking to where the spell is cast", "the cast spot", tonumber(act.radius) or 4) then
        return "running", "walking to where the spell is cast"
    end

    -- On an NPC: QuestCast's castOn already targets, ranges, casts and waits
    -- (RXP-30); the objective counter is its predicate too.
    local npcNames = on.names or (type(act.names) == "table" and act.names) or nil
    if on.npc or npcNames then
        if not name then return cant(act, "the spell's name could not be read") end
        local units = npcNames
        if not units then
            local u, who = findUnit(E, act, nil, on.npc)
            if u then units = { who } end
        end
        if not units then
            return lookFor(E, act, m, t, "npc " .. tostring(on.npc), "the target")
        end
        local syn = { action = "work", questId = act.questId, objective = act.objective,
                      castOn = { spells = { name }, units = units } }
        local v, why = QC:_castOn(syn, ctx)
        if v == "pass" then return cant(act, why) end
        if v == "done" then return "running", why end
        return v, why
    end

    -- On self / an object / a point: our own press, tracked like castOn's.
    if inCombat() == true then return "running", "in combat -- the cast waits" end
    QC.installWatch()
    if not id then
        local ids = QC._spellIds({ name })
        id = ids and ids[1] and ids[1].id or nil
        if not id then return "running", ("%s is not a spell we know yet"):format(tostring(name)) end
    end
    m.casts = m.casts or 0
    if m.pressAt then
        local at = m.pressAt
        if QC._casting() and (t - at) < 15 then return "running", "casting" end
        local ok = QC._succeededSince(id, at)
        local bad = QC._failedSince(id, at)
        if not ok and not bad and not QC.cast.installed then ok = (t - at) >= QC.START_GRACE end
        if not ok and not bad then
            if (t - at) < QC.START_GRACE then return "running", "casting" end
            bad = true
        end
        if ok then
            m.landedAt = t
        else
            m.fails = (m.fails or 0) + 1
        end
        m.pressAt = nil
    end
    if m.landedAt and (t - m.landedAt) < QO.CAST_GAP then
        return "running", "cast landed, waiting for the quest log"
    end
    if m.casts >= QO.CAST_MAX then
        return "running", ("cast %d times, still waiting for the quest log"):format(m.casts)
    end
    if on.object or on.objectNames then
        local nm = type(on.objectNames) == "table" and on.objectNames[1] or nil
        local ox, oy
        if nm and E and type(E._nearestObject) == "function" then
            local okO, o = pcall(E._nearestObject, nm)
            if okO and o then
                pcall(function() ox, oy = o.position() end)
            end
        end
        if ox then face(tonumber(unwrap(ox)), tonumber(unwrap(oy))) end
    end
    local v, why = QC._settle(m, t, false)
    if v == "running" then return v, why end
    if v == "pass" then return cant(act, why) end
    local okGcd = true
    pcall(function() if AA.Actions and AA.Actions.IsOnGCD and AA.Actions:IsOnGCD() then okGcd = false end end)
    if not okGcd or QC._casting() then return "running", "waiting for the global cooldown" end
    if QC._noMana(id) == true then return "running", "waiting for mana" end
    local tgt = on.self and "player" or nil
    if not QC._press(id, tgt) then return cant(act, "this build has no engine cast (AA.Engine.CastByID)") end
    m.pressAt, m.casts = t, m.casts + 1
    log("Info", "usespell: casting %s (%d)%s for quest %s.", tostring(name), id,
        on.self and " on self" or "", tostring(act.questId))
    return "running", ("casting %s"):format(tostring(name))
end

-- === escort ==================================================================
--
-- The engine already has escort mode (MD/classic_beta/escort-stay-in-range.md):
-- QuestEngine:_escortRegister / _escortBegin / _escortTick keep the bot within
-- 10 yd of the NPC, fight for it, retry a failure and HOLD (never pass) after
-- maxTries. This arm only feeds it from a hand-guide act: register the quest
-- and the NPC's names, begin once the quest is in the log, and tick it.

function QO:_escort(act, ctx)
    local E = ctx.engine
    local q = tonumber(act.questId)
    if not q then return "pass", "the escort names no quest -- it cannot be judged" end
    if not (E and type(E._escortRegister) == "function" and type(E._escortBegin) == "function"
        and type(E._escortTick) == "function") then
        return "running", "this build has no escort mode"
    end
    local names = type(act.names) == "table" and act.names or nil
    if not (names and names[1]) then
        local who = tonumber(act.npcId)
        return "running", ("the escort NPC (%s) has no name yet -- waiting to see it"):format(who and ("npc " .. who) or "?")
    end
    local E2 = AA.QuestEngine or E
    local s
    if E2 and type(E2._escortQuest) == "function" then
        local ok, v = pcall(E2._escortQuest, q)
        if ok then s = v end
    end
    if s == "done" then
        return fin(act, ("escort of %s is complete"):format(names[1]))
    end
    pcall(E._escortRegister, E, { action = "escort", questId = q, escortNames = names,
        wx = act.wx, wy = act.wy }, ctx.idx)
    if s == "active" or s == "failed" then
        local ok, e = pcall(E._escortBegin, E, q, names, { x = act.wx, y = act.wy })
        if ok and e then
            local okT, owned = pcall(E._escortTick, E)
            if okT and owned then return "running", "escorting " .. tostring(names[1]) end
        end
        return "running", "escort of " .. tostring(names[1]) .. " is starting"
    end
    -- Not in the log yet (the accept comes first), or unreadable: be at the
    -- NPC's start so the escort can begin the moment the quest is held.
    if walkToPoint(E, act, "walking to the escort's start", names[1], 10) then
        return "running", "walking to the escort's start"
    end
    return "running", ("waiting for the escort quest (%d) to be in the log"):format(q)
end

-- === fly =====================================================================

local function nodeCount()
    local n = 0
    pcall(function()
        if type(NumTaxiNodes) == "function" then
            local raw = NumTaxiNodes()
            n = (AA.UnwrapNum and AA.UnwrapNum(raw)) or tonumber(raw) or 0
        end
    end)
    return n
end

-- The taxi slot whose node name holds `want`, and its type; nil, nil unreadable.
function QO._findNode(want, n)
    want = lower(want)
    if not want then return nil end
    for i = 1, n do
        local nm, ty
        pcall(function()
            nm = unwrap(TaxiNodeName(i))
            ty = unwrap(TaxiNodeGetType and TaxiNodeGetType(i))
        end)
        if type(nm) == "string" and nm:lower():find(want, 1, true) then return i, ty, nm end
    end
    return nil
end

function QO:_fly(act, ctx)
    local m, E, t = ctx.memo, ctx.engine, ctx.now
    if onTaxi() == true then
        return fin(act, "on the flight")
    end
    local dest = type(act.to) == "string" and act.to or nil
    if not dest then return cant(act, "the flight names no destination") end
    local u, who = findUnit(E, act)
    if not u then
        local OM = AA.ObjectManager
        if OM and OM.NearestService then
            local ok, o = pcall(function() return OM:NearestService("flightmaster", QO.SERVICE_REACH) end)
            if ok and o then u = o end
        end
    end
    local label = who or "the flight master"
    if not u then return lookFor(E, act, m, t, who, "the flight master") end
    m.lostAt = nil
    if inCombat() == true then return "running", "in combat -- the flight waits" end
    local n = nodeCount()
    if n <= 0 then
        local state, d = walkToUnit(E, u, QO.TALK_YD, label)
        if state == "walking" then return "running", ("walking to %s"):format(label) end
        if state == "unknown" then return "running", "reading where " .. label .. " is" end
        -- A menu first on classic_beta: the taxi option opens the map.
        local pressed = false
        local I, T = AA.Interact, AA.Trainer
        if I and I.PressGossip and T and T.GossipUp then
            local okG, up = pcall(T.GossipUp)
            if okG and up == true then
                local okP, did = pcall(I.PressGossip, "taxi")
                pressed = okP and did == true
            end
        end
        if not pressed then
            local QI = AA.QuestInteraction
            if QI and QI.SoftInteract then pcall(QI.SoftInteract, QI, u) end
        end
        return "running", ("opening %s's flight map"):format(label)
    end
    if m.takeAt and (t - m.takeAt) < QO.FLY_GAP then return "running", "boarding the flight" end
    m.tries = (m.tries or 0) + 1
    local slot, ty, nm = QO._findNode(dest, n)
    if not slot then
        if m.tries >= QO.FLY_TRIES then
            return cant(act, ("no flight to '%s' is on the map (the point is not discovered)"):format(dest))
        end
        return "running", ("looking for '%s' on the flight map"):format(dest)
    end
    if ty ~= nil and ty ~= "REACHABLE" then
        if m.tries >= QO.FLY_TRIES then
            return cant(act, ("'%s' is %s from here"):format(tostring(nm), tostring(ty):lower()))
        end
        return "running", ("'%s' reads %s"):format(tostring(nm), tostring(ty):lower())
    end
    if m.tries > QO.FLY_TRIES * 2 then return cant(act, "never boarded the flight") end
    pcall(function()
        local fn = Host.TakeTaxiNode
        local H = AA.Host
        if not (H and type(H.Unlock) == "function") then return end
        H.Unlock(fn, slot)
    end)
    m.takeAt = t
    log("Info", "fly: taking the flight to %s.", tostring(nm))
    return "running", ("taking the flight to %s"):format(tostring(nm))
end

-- === THE DOOR ================================================================

QO.ARMS = {
    talk     = "_talk",
    emote    = "_emote_arm",
    escort   = "_escort",
    duel     = "_duel",
    follow   = "_follow",
    wait     = "_wait",
    usespell = "_usespell",
    fly      = "_fly",
}

-- Arms that fight / are fought for themselves: a combat hold would stall them.
QO.COMBAT_OK = { duel = true, escort = true, usespell = true }

function QO:Handle(act, ctx)
    if type(act) ~= "table" then return "pass", "no action" end
    ctx = type(ctx) == "table" and ctx or {}
    ctx.memo = type(ctx.memo) == "table" and ctx.memo or {}
    ctx.now = tonumber(ctx.now) or now()
    local key = ctx.key or act.action
    local fn = QO.ARMS[key]
    if not (fn and type(self[fn]) == "function") then
        return "pass", ("QuestObjectives does not carry '%s'"):format(tostring(key))
    end
    -- The log is the judge: a finished objective ends the arm before any work.
    local st = QO._objective(act)
    if st == "done" then return fin(act, "the quest log says the objective is done") end
    if not QO.COMBAT_OK[key] and inCombat() == true then
        return "running", "in combat -- the " .. key .. " waits for the fight to end"
    end
    local ok, v, why = pcall(self[fn], self, act, ctx)
    if not ok then
        log("Warn", "%s arm threw: %s", tostring(key), tostring(v))
        return cant(act, "the " .. tostring(key) .. " arm threw: " .. tostring(v))
    end
    if v == "running" or v == "done" or v == "pass" then return v, why end
    return cant(act, ("the %s arm answered %s"):format(tostring(key), tostring(v)))
end

AA.QuestObjectives = QO
return QO
