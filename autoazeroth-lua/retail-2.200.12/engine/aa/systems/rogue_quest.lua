-- aa/systems/rogue_quest.lua
-- AA.RogueQuest: the Rogue's guide mechanics -- Pick Pocket loot objectives
-- (RXP-34) and the Lockpicking skill-up (RXP-35). RXP fix backlog Wave 4,
-- package P4-C. Tests: tools/test_rogue_quest.lua.
--
-- === THE INTERFACE (called by AA.QuestArms:Dispatch -- see quest_arms.lua) ==
--
--   RogueQuest:Handle(act, ctx) -> "running" | "done" | "pass", why
--
--   ctx.key == "pickpocket" (FIELD; RXP-34) act.action == "work" (or "kill"),
--       act.pickpocket = true, act.pickpocketNames = { mob names }, plus the
--       work action's questId / objective / names. NEVER attack: the item
--       only comes from Pick Pocket (921) -- killing never drops it. "done" =
--       this tick's pick is done (the objective counter decides next tick);
--       "pass" PASSES THE STEP (it does not fall back to the kill arm).
--   ctx.key == "skillup"    (ACTION; RXP-35) act = { action = "skillup",
--       skill = "lockpicking", target, have, objects = { PICK names, e.g.
--       "Practice Lockboxes" } }. Every other skill goes to AA.GuideCraft.
--   ctx = { idx, key, engine = QuestEngine, memo (per step+key episode),
--           first, since, now }
--
-- Owner rule O-9: a dangerous pick (the Malformed Defias Drone) is attempted
-- once; the step-death skip passes it. Here that is: every mob is pocketed at
-- most once, and the moment a fight starts after a pocket was picked the step
-- is PASSED (a kill never drops the item, so there is nothing to fall back to).
--
-- === PICK POCKET, THE SHAPE OF IT =========================================
--   1. Pick Pocket (921) and Stealth (1784) must be KNOWN (IsPlayerSpell).
--   2. A named mob is found in the object manager (never a stranger's
--      target is taken to find out what it is).
--   3. Out of combat and not stealthed (a DEFINITE false -- an unreadable
--      IsStealthed is a question, and casting Stealth while hidden TOGGLES IT
--      OFF) -> cast Stealth once per few seconds, bounded.
--   4. Walk to the mob's back (rotation + pi) until inside Pick Pocket's reach,
--      face it, target it, cast 921. Each mob is pocketed ONCE.
--   5. The loot window that opens is handed to AA.Looting's quest pass; a
--      window with no quest item is closed. With auto-loot there is no window:
--      the quest objective's counter is read before and after.
--   6. "done" after each pocket; the adapter re-emits the work action while the
--      objective is open, so the next tick pockets the next mob. Bounded by
--      MAX_PICKS pockets, MAX_STEALTH casts and the engine's own 300 s cap.
--
-- === LOCKPICKING, THE SHAPE OF IT =========================================
--   Skill is read from C_SkillInfo by line id (633, Lockpicking -- UNMEASURED,
--   see RogueQuest.Probe) and falls back to RXP's own table; an unreadable
--   skill is a question, never a "reached" -- those attempts are bounded.
--   Pick Lock (1804) is used on the named objects (right-click first, which a
--   Rogue's client turns into the cast; a cast-then-click mode takes over if no
--   cast ever starts). Bounded: attempts, no-progress per object, no object.
local Host, AA = ...

local RogueQuest = { name = "RogueQuest" }

RogueQuest.SPELL_PICK_POCKET = 921
RogueQuest.SPELL_STEALTH     = 1784
RogueQuest.SPELL_PICK_LOCK   = 1804
RogueQuest.SKILL_LOCKPICKING = 633     -- UNMEASURED line id -- see Probe()

RogueQuest.REACH          = 4.5        -- yd; cast Pick Pocket inside this
RogueQuest.BEHIND         = 2.5        -- yd; the spot behind the mob
RogueQuest.MAX_PICKS      = 6          -- pockets per episode
RogueQuest.MAX_STEALTH    = 4          -- Stealth casts per episode
RogueQuest.STEALTH_GAP    = 2.5        -- s between Stealth casts
RogueQuest.SETTLE         = 1.3        -- s after the cast for a loot window
RogueQuest.MOVE_GAP       = 1.0        -- s between move orders
RogueQuest.NONE_SECS      = 25         -- s with no named mob / object in view
RogueQuest.COMBAT_SECS    = 25         -- s of foreign combat waited out
RogueQuest.LOCK_REACH     = 4.0        -- yd; Pick Lock on an object inside this
RogueQuest.LOCK_GAP       = 3.0        -- s between two attempts
RogueQuest.LOCK_MAX       = 150        -- attempts per episode
RogueQuest.LOCK_NOREAD    = 40         -- attempts when the skill cannot be read
RogueQuest.LOCK_STALL     = 25         -- attempts with the skill not rising
RogueQuest.LOCK_PER_OBJ   = 4          -- attempts on one object before it is dropped
RogueQuest.LOCK_CAST_WAIT = 0.8        -- s after an attempt before a cast is looked for

-- === small safe reads (a nil is a question, never a negative) ==============
local function unwrap(v)
    if AA and AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
        return nil
    end
    return v
end

local function unwrapNum(v)
    local r
    if AA and AA.UnwrapNum then
        local ok, x = pcall(AA.UnwrapNum, v)
        if ok then r = x end
    else
        r = v
    end
    if type(r) == "number" then return r end
    return nil
end

local function clock(ctx)
    if ctx and type(ctx.now) == "number" then return ctx.now end
    if type(GetTime) == "function" then
        local ok, t = pcall(GetTime)
        if ok and type(t) == "number" then return t end
    end
    return 0
end

-- true / false / nil for a global that answers a boolean.
local function tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local out
    local args = { ... }
    local ok = pcall(function()
        local v = fn(unpack(args))
        out = (v and true or false)
    end)
    if not ok then return nil end
    return out
end

local function inCombat() return tri(AA.Host.UnitAffectingCombat, "player") end

local function isDead()
    local f = UnitIsDeadOrGhost
    if type(f) ~= "function" then return nil end
    return tri(f, "player")
end

-- Stealthed: true / false / nil. Nil must never be read as "not hidden".
local function stealthed() return tri(AA.Host.IsStealthed) end

-- Is the spell known: true / false / nil.
local function knows(id)
    local a = tri(IsPlayerSpell, id)
    if a == true then return true end
    local b = tri(IsSpellKnown, id)
    if b == true then return true end
    if a == false or b == false then return false end
    return nil
end

local function casting()
    local c = false
    local read = false
    pcall(function()
        if type(UnitCastingInfo) == "function" then
            read = true
            if UnitCastingInfo("player") ~= nil then c = true end
        end
    end)
    pcall(function()
        if type(UnitChannelInfo) == "function" then
            read = true
            if UnitChannelInfo("player") ~= nil then c = true end
        end
    end)
    if not read then return nil end
    return c
end

local function lower(s) return type(s) == "string" and s:lower() or nil end

-- A world object's fields, all read through pcall.
local function fieldOf(o, k)
    local v
    pcall(function() v = o[k] end)
    return unwrap(v)
end

local function nameOf(o) return fieldOf(o, "name") end
local function guidOf(o)
    local g = fieldOf(o, "guid")
    if g == nil then return nil end
    return tostring(g)
end
local function distOf(o) return unwrapNum(fieldOf(o, "distance")) end
local function isDeadObj(o) return fieldOf(o, "dead") == true end
local function ptrOf(o)
    local p
    pcall(function() p = o.truePointer or o.pointer end)
    if p == nil or type(p) == "table" or type(p) == "boolean" then return nil end
    return p
end
local function posOf(o)
    local x, y, z
    pcall(function()
        if type(o.position) == "function" then x, y, z = o.position() end
    end)
    x, y, z = unwrapNum(x), unwrapNum(y), unwrapNum(z)
    if x and y then return x, y, z end
    return nil
end

local function rotationOf(o)
    local fn = Host.ObjectRotation or Host.ObjectFacing
    local p = ptrOf(o)
    if type(fn) ~= "function" or p == nil then return nil end
    local ok, r = pcall(fn, p)
    if not ok then return nil end
    return unwrapNum(r)
end

local function playerPos()
    local x, y, z
    pcall(function() x, y, z = Host.ObjectPosition("player") end)
    x, y, z = unwrapNum(x), unwrapNum(y), unwrapNum(z)
    if x and y then return x, y, z end
    return nil
end

-- name match: the guide's name is a plural/singular of the client's, either
-- may be contained in the other ("Practice Lockboxes" ~ "Practice Lockbox").
local function nameMatches(have, names)
    local h = lower(have)
    if not h or h == "" or type(names) ~= "table" then return false end
    for i = 1, #names do
        local n = lower(names[i])
        if n and n ~= "" then
            if h == n or h:find(n, 1, true) or n:find(h, 1, true) then return true end
            local s = n:gsub("es$", ""):gsub("s$", "")
            if s ~= n and #s >= 4 and (h:find(s, 1, true) ~= nil) then return true end
        end
    end
    return false
end

-- === actions through the engine's own doors ================================
local function castId(id)
    local LN = AA and AA.Engine
    if not (LN and type(LN.CastByID) == "function") then return false end
    return (pcall(LN.CastByID, id))
end

local function stopMoving()
    pcall(function()
        if AA.Navigation and AA.Navigation.Stop then AA.Navigation:Stop() end
    end)
end

local function facePoint(x, y)
    pcall(function()
        if AA.Steering and AA.Steering.FacePoint then AA.Steering:FacePoint(x, y) end
    end)
end

local function moveTo(memo, ctx, x, y, z)
    local t = clock(ctx)
    if memo.moveAt and (t - memo.moveAt) < RogueQuest.MOVE_GAP then return true end
    if not (AA.Navigation and AA.Navigation.MoveTo) then return false end
    memo.moveAt = t
    local ok = pcall(function() AA.Navigation:MoveTo(x, y, z or 0) end)
    return ok
end

local function targetObj(o)
    local p = ptrOf(o)
    if p == nil then return false end
    local f = (AA.Native and AA.Native.TargetUnit)
    if type(f) ~= "function" then return false end
    return (pcall(f, p))
end

local function interactObj(o)
    local p = ptrOf(o)
    local H = AA.Host
    if p == nil or not (H and type(H.Unlock) == "function" and type(H.ObjectInteract) == "function") then return false end
    return (pcall(H.Unlock, H.ObjectInteract, p))
end

local function lootShown()
    local n
    pcall(function() n = unwrapNum(GetNumLootItems()) end)
    return type(n) == "number" and n > 0
end

local function closeLoot()
    local L = AA and AA.Looting
    if L and type(L._closeLoot) == "function" then pcall(L._closeLoot) return end
    pcall(function()
        local H = AA.Host
        if H and type(H.Unlock) == "function" and type(H.CloseLoot) == "function" then H.Unlock(H.CloseLoot) end
    end)
end

-- Every list of units / objects the object manager has under a bucket.
local function listOf(bucket)
    local OM = AA and AA.ObjectManager
    if not (OM and type(OM.List) == "function") then return nil end
    local ok, l = pcall(OM.List, OM, bucket)
    if not ok or type(l) ~= "table" then return nil end
    return l
end

local function log(level, fmt, ...)
    local args = { ... }
    pcall(function()
        if AA.Log and AA.Log[level] then AA.Log[level](AA.Log, "RogueQuest", fmt, unpack(args)) end
    end)
end

-- Sum of an objective counter for a quest: number, or nil when unreadable.
local function questCount(questId)
    if not questId then return nil end
    local QS = AA and AA.QuestState
    if not (QS and type(QS.Objectives) == "function") then return nil end
    local ok, objs = pcall(QS.Objectives, QS, questId)
    if not ok or type(objs) ~= "table" or #objs == 0 then return nil end
    local sum = 0
    for i = 1, #objs do
        local f = objs[i] and objs[i].fulfilled
        if type(f) ~= "number" then return nil end
        sum = sum + f
    end
    return sum
end

-- === PICK POCKET (RXP-34) ==================================================

local function findPocketTarget(names, used)
    local best, bd
    local function scan(bucket)
        local l = listOf(bucket)
        if not l then return end
        for _, o in ipairs(l) do
            local nm = nameOf(o)
            local g = guidOf(o)
            local d = distOf(o)
            if nameMatches(nm, names) and not isDeadObj(o) and d
                and not (g and used[g]) and (not bd or d < bd) then
                best, bd = o, d
            end
        end
    end
    scan("units")
    if not best then scan("enemies") end
    return best, bd
end

function RogueQuest:_pickpocket(act, ctx)
    local memo = ctx and ctx.memo or {}
    local t = clock(ctx)
    memo.used = memo.used or {}
    memo.picks = memo.picks or 0
    memo.stealths = memo.stealths or 0
    local names = act.pickpocketNames
    if type(names) ~= "table" or #names == 0 then names = act.names end
    if type(names) ~= "table" or #names == 0 then
        return "pass", "the guide names no creature to pick the pocket of"
    end
    local label = tostring(names[1])
    if not (AA.ObjectManager and AA.Engine) then
        return "pass", "Pick Pocket for a quest item is not built yet for a client without an "
            .. "object manager -- killing never drops it"
    end
    if knows(self.SPELL_PICK_POCKET) == false then
        return "pass", "Pick Pocket is not learned -- killing " .. label .. " never drops the item"
    end
    if knows(self.SPELL_STEALTH) == false then
        return "pass", "Stealth is not learned -- Pick Pocket on " .. label .. " needs it"
    end
    if isDead() == true then return "running", "dead -- waiting for the release" end

    if memo.base == nil and act.questId then memo.base = questCount(act.questId) end

    local combat = inCombat()
    -- A fight AFTER a pocket was picked: the mob noticed (or something else
    -- found us). O-9 -- one try; the step is passed, nothing is killed for it.
    if combat == true then
        memo.combatSince = memo.combatSince or t
        if memo.picks > 0 or memo.castAt then
            return "pass", ("in combat after picking a pocket (%s) -- one try only; killing never drops it")
                :format(label)
        end
        if (t - memo.combatSince) > self.COMBAT_SECS then
            return "pass", "still in combat after " .. self.COMBAT_SECS .. " s -- Pick Pocket needs "
                .. "Stealth out of combat"
        end
        return "running", "in combat -- waiting for it to end before Pick Pocket"
    end
    memo.combatSince = nil

    -- --- the pocket just picked: the loot window, then the count -----------
    if memo.castAt then
        local shown = lootShown()
        if shown then
            local res
            local L = AA.Looting
            if L and type(L._questLootPass) == "function" then
                local ok, r = pcall(L._questLootPass, L, "pickpocket")
                if ok then res = r end
            end
            if res == "looted" or res == "making" or res == "waiting" then
                return "running", "looting the pocket"
            elseif res == "stuck" then
                return "pass", "bags full of things we keep -- the quest item is left in the pocket"
            end
            -- nil / "none": no quest item in it (or nothing could be read)
            closeLoot()
            memo.castAt, memo.castGuid = nil, nil
            return "done", "the pocket held no quest item"
        end
        if (t - memo.castAt) < self.SETTLE then
            return "running", "waiting for the pocket's loot"
        end
        -- no window: auto-loot may have taken it. The counter is the witness.
        local now = act.questId and questCount(act.questId) or nil
        memo.castAt, memo.castGuid = nil, nil
        if now ~= nil and memo.base ~= nil and now > memo.base then
            memo.base = now
            log("Info", "Pick Pocket on %s gave the quest item (%d).", label, now)
            return "done", "the pocket gave the quest item"
        end
        if now ~= nil then memo.base = now end
        return "done", "the pocket is picked; the objective counter decides"
    end

    if memo.picks >= self.MAX_PICKS then
        return "pass", ("%d pockets picked and the item did not come -- passing"):format(memo.picks)
    end

    local o, d = findPocketTarget(names, memo.used)
    if not o then
        memo.noneSince = memo.noneSince or t
        if (t - memo.noneSince) > self.NONE_SECS then
            return "pass", ("no un-picked %s in view for %d s"):format(label, self.NONE_SECS)
        end
        if act.wx and act.wy then
            local px, py = playerPos()
            if px and ((px - act.wx) ^ 2 + (py - act.wy) ^ 2) > 100 then
                moveTo(memo, ctx, act.wx, act.wy, act.wz)
                return "running", "walking to where " .. label .. " is"
            end
        end
        return "running", "waiting for " .. label
    end
    memo.noneSince = nil

    -- Stealth, first. Definite false only.
    local st = stealthed()
    if st == nil then
        memo.unreadSince = memo.unreadSince or t
        if (t - memo.unreadSince) > 4 then
            return "pass", "cannot tell whether Stealth is on (IsStealthed unreadable)"
        end
        return "running", "reading Stealth"
    end
    memo.unreadSince = nil
    if st == false then
        if d > 45 then
            -- far away: walk first, Stealth costs speed
            local x, y, z = posOf(o)
            if x then moveTo(memo, ctx, x, y, z) end
            return "running", "walking to " .. label
        end
        if memo.stealths >= self.MAX_STEALTH then
            return "pass", "Stealth would not stay on after " .. memo.stealths .. " casts"
        end
        if (not memo.stealthAt) or (t - memo.stealthAt) >= self.STEALTH_GAP then
            memo.stealthAt = t
            memo.stealths = memo.stealths + 1
            stopMoving()
            castId(self.SPELL_STEALTH)
        end
        return "running", "entering Stealth"
    end

    -- Approach from behind, then pick.
    local x, y, z = posOf(o)
    if not x then return "running", "cannot read where " .. label .. " is" end
    if d > self.REACH then
        local tx, ty = x, y
        local rot = rotationOf(o)
        if rot then
            tx = x + self.BEHIND * math.cos(rot + math.pi)
            ty = y + self.BEHIND * math.sin(rot + math.pi)
        end
        moveTo(memo, ctx, tx, ty, z)
        return "running", ("sneaking up behind %s (%.0f yd)"):format(label, d)
    end
    stopMoving()
    facePoint(x, y)
    if not targetObj(o) then
        memo.targetFails = (memo.targetFails or 0) + 1
        if memo.targetFails > 5 then return "pass", "could not target " .. label end
        return "running", "targeting " .. label
    end
    local g = guidOf(o)
    if g then memo.used[g] = true end
    memo.picks = memo.picks + 1
    memo.castAt, memo.castGuid = t, g
    if not castId(self.SPELL_PICK_POCKET) then
        return "pass", "this build cannot cast Pick Pocket from here"
    end
    log("Info", "Pick Pocket cast on %s (%d of %d).", label, memo.picks, self.MAX_PICKS)
    return "running", "picking " .. label .. "'s pocket"
end

-- === LOCKPICKING SKILL (RXP-35) ============================================

-- The Lockpicking skill rank: number, false (definitely not known), nil (cannot
-- tell). The line id is UNMEASURED -- RogueQuest.Probe() reads it.
function RogueQuest.ReadSkill(act)
    local C = C_SkillInfo
    if type(C) == "table" and type(C.GetSkillLineInfoByID) == "function" then
        local ok, info = pcall(C.GetSkillLineInfoByID, RogueQuest.SKILL_LOCKPICKING)
        if ok and type(info) == "table" then
            local r = unwrapNum(info.rank)
            if r then return r end
        end
        -- A nil line is a question, not a "no": the line id is unmeasured, so
        -- the answer falls through to RXP's own table.
    end
    local R = RXP
    local tbl = type(R) == "table" and R.currrentSkillLevel
    if type(tbl) == "table" then
        local v = unwrapNum(tbl.lockpicking)
        if v then return v end
    end
    return nil
end

local function findLockObject(names, bad)
    local best, bd
    local l = listOf("objects")
    if not l then return nil end
    for _, o in ipairs(l) do
        local nm = nameOf(o)
        local g = guidOf(o)
        local d = distOf(o)
        if nameMatches(nm, names) and d and not (g and bad[g]) and (not bd or d < bd) then
            best, bd = o, d
        end
    end
    return best, bd
end

function RogueQuest:_lockpick(act, ctx)
    local memo = ctx and ctx.memo or {}
    local t = clock(ctx)
    memo.tries = memo.tries or 0
    memo.perObj = memo.perObj or {}
    memo.bad = memo.bad or {}
    local target = tonumber(act.target)
    if not (AA.ObjectManager and AA.Engine) then
        return "pass", ("raising %s to %s is not built yet for a client without an object manager")
            :format(tostring(act.skill), tostring(act.target))
    end
    if knows(self.SPELL_PICK_LOCK) == false then
        return "pass", "Pick Lock is not learned"
    end
    if isDead() == true then return "running", "dead -- waiting for the release" end

    local have = RogueQuest.ReadSkill(act)
    if have == nil and memo.n0 == nil then memo.n0 = true end
    if type(have) == "number" and target and have >= target then
        return "done", ("Lockpicking is %d (target %d)"):format(have, target)
    end
    if type(have) == "number" then
        if memo.last == nil or have > memo.last then
            memo.last, memo.lastTry = have, memo.tries
        end
        if memo.tries - (memo.lastTry or 0) >= self.LOCK_STALL then
            return "pass", ("Lockpicking stayed at %d for %d attempts -- the boxes are too easy"):format(have, self.LOCK_STALL)
        end
    elseif memo.tries >= self.LOCK_NOREAD then
        return "pass", ("%d attempts and the skill level cannot be read"):format(memo.tries)
    end
    if memo.tries >= self.LOCK_MAX then
        return "pass", ("%d attempts and the skill target is not reached"):format(memo.tries)
    end

    if casting() == true then
        if memo.tryAt then memo.castSeen = true end
        return "running", "picking the lock"
    end
    if inCombat() == true then return "running", "in combat -- waiting" end
    if lootShown() then closeLoot() return "running", "closing the box's loot" end

    -- Did the last attempt start a cast? (decides the right-click vs cast mode.)
    if memo.tryAt and not memo.judged and (t - memo.tryAt) >= self.LOCK_CAST_WAIT then
        memo.judged = true
        -- Only an attempt that started NO cast counts toward the switch: a
        -- right-click that does start Pick Lock keeps the interact mode.
        if memo.castSeen then
            memo.noCast = 0
        elseif memo.mode == nil or memo.mode == "interact" then
            memo.noCast = (memo.noCast or 0) + 1
            if memo.noCast >= 3 then memo.mode = "spell" end
        end
    end
    if memo.tryAt and (t - memo.tryAt) < self.LOCK_GAP then
        return "running", "waiting between attempts"
    end

    local names = act.objects
    if type(names) ~= "table" or #names == 0 then
        return "pass", "the guide names no lockbox or chest to pick"
    end
    local o, d = findLockObject(names, memo.bad)
    if not o then
        memo.noneSince = memo.noneSince or t
        if (t - memo.noneSince) > self.NONE_SECS then
            return "pass", ("no %s in view for %d s"):format(tostring(names[1]), self.NONE_SECS)
        end
        if act.wx and act.wy then
            local px, py = playerPos()
            if px and ((px - act.wx) ^ 2 + (py - act.wy) ^ 2) > 100 then
                moveTo(memo, ctx, act.wx, act.wy, act.wz)
                return "running", "walking to the " .. tostring(names[1])
            end
        end
        return "running", "looking for " .. tostring(names[1])
    end
    memo.noneSince = nil

    local x, y, z = posOf(o)
    if not x then return "running", "cannot read where the box is" end
    if d > self.LOCK_REACH then
        moveTo(memo, ctx, x, y, z)
        return "running", ("walking to the %s (%.0f yd)"):format(tostring(nameOf(o) or names[1]), d)
    end
    stopMoving()
    facePoint(x, y)
    local g = guidOf(o)
    if g then
        memo.perObj[g] = (memo.perObj[g] or 0) + 1
        if memo.perObj[g] > self.LOCK_PER_OBJ then
            memo.bad[g] = true
            return "running", "this box gives nothing more -- on to the next"
        end
    end
    memo.tries = memo.tries + 1
    memo.tryAt, memo.judged, memo.castSeen = t, false, false
    local mode = memo.mode or "interact"
    if mode == "spell" then
        targetObj(o)
        castId(self.SPELL_PICK_LOCK)
    end
    interactObj(o)
    return "running", ("Pick Lock on the %s (attempt %d%s)"):format(tostring(nameOf(o) or names[1]),
        memo.tries, type(have) == "number" and (", skill " .. have) or "")
end

-- === the door ===============================================================
function RogueQuest:Handle(act, ctx)
    if type(act) ~= "table" then return "pass", "no action" end
    if ctx and ctx.key == "skillup" or act.action == "skillup" then
        return self:_lockpick(act, ctx)
    end
    local ok, v, why = pcall(self._pickpocket, self, act, ctx)
    if not ok then
        log("Warn", "pickpocket threw: %s", tostring(v))
        return "pass", "Pick Pocket failed: " .. tostring(v)
    end
    return v, why
end

-- READ-ONLY live probe for the unmeasured parts: the Lockpicking skill line and
-- the three spells. Call it through the agent bridge on a Rogue; prints one
-- line per read.
function RogueQuest.Probe()
    local out = {}
    local function add(s) out[#out + 1] = s end
    add(("IsPlayerSpell Pick Pocket 921 = %s, Stealth 1784 = %s, Pick Lock 1804 = %s"):format(
        tostring(knows(921)), tostring(knows(1784)), tostring(knows(1804))))
    add("IsStealthed = " .. tostring(stealthed()))
    local C = C_SkillInfo
    if type(C) == "table" then
        local ids = { 633, 129, 185 }
        for i = 1, #ids do
            local ok, info = pcall(C.GetSkillLineInfoByID, ids[i])
            add(("GetSkillLineInfoByID(%d) = %s %s"):format(ids[i], tostring(ok),
                type(info) == "table" and ("rank=" .. tostring(info.rank) .. " name=" .. tostring(info.skillLineName or info.name)) or tostring(info)))
        end
        local ok, n = pcall(C.GetNumSkillLines)
        add("GetNumSkillLines = " .. tostring(n))
        -- walk the list for a lockpicking line by name
        if ok and type(n) == "number" and type(C.GetSkillLineInfoByIndex) == "function" then
            for i = 1, n do
                local okI, info = pcall(C.GetSkillLineInfoByIndex, i)
                if okI and type(info) == "table" then
                    local nm = tostring(info.skillLineName or info.name or "")
                    if nm:lower():find("lock", 1, true) then
                        add(("line %d: %s id=%s rank=%s"):format(i, nm, tostring(info.skillLineID or info.skillID), tostring(info.rank)))
                    end
                end
            end
        end
    else
        add("C_SkillInfo = nil")
    end
    local R = RXP
    add("RXP.currrentSkillLevel.lockpicking = " .. tostring(type(R) == "table" and type(R.currrentSkillLevel) == "table" and R.currrentSkillLevel.lockpicking or nil))
    return table.concat(out, "\n")
end

AA.RogueQuest = RogueQuest
return RogueQuest
