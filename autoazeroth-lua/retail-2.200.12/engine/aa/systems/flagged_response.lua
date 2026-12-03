-- aa/systems/flagged_response.lua -- AA.FlaggedResponse: what Grinding does about a
-- PvP-flagged ENEMY player nearby. WoW: Forever (classic_beta) only.
--
-- docs/superpowers/specs/2026-11-10-flagged-player-response-design.md, with the owner's
-- answers of 2026-11-10 (section 10 there). Replaces the old "Another player nearby"
-- (any player of any faction) grind safety.
--
-- === WHO COUNTS ============================================================
-- AA.TargetPlayers.PvpThreat: free-for-all flagged, or PvP flagged AND hostile (enemy
-- faction / can attack us / reacts hostile). A friendly flagged player does not count. Every
-- read is a pointer read through the ENGINE env; an unreadable read is nil = a QUESTION:
-- it never fires a response, and while a response is running it never counts as "gone".
--
-- === WHAT HAPPENS (Settings > Combat > "PvP-flagged enemy players", all OFF by default) ===
--   first response (safety.flagged.response):
--     stealth   Rogue Stealth / Druid Cat Form + Prowl, on SIGHT inside the radius or the
--               moment one targets us -- before they hit us. Any other class, or stealth not
--               possible now (in combat, on cooldown, not trained, unreadable): the escalation.
--     pause     hold still until they have gone.
--     move      move on along the route / to the next radius zone (a single centre pauses).
--     escalate  straight to the escalation.
--   escalation (safety.flagged.escalate), also when one hits us, targets us or comes close
--   while we hide / pause, or the same player comes back within FOLLOW_S:
--     hearth    Hearthstone; on cooldown / missing / interrupted -> nearest town.
--     town      walk to the nearest friendly town's inn (AA.ClassicTowns); none -> stop.
--     stop      stop the bot.
--     pause     hold still until they have gone.
--     logout    NOT BUILT (see LOGOUT below): resolves to hearth.
--   After a hearth or a town walk the bot waits in town a random 3-10 min, then grinding
--   walks back to its route. Leaving stealth: once no threat (and no unreadable player) has
--   been inside the radius + GONE_PAD_YD for a random 10-30 s, our own stealth is toggled off
--   and grinding goes on.
--
-- === ANTI-FLAP =============================================================
-- A random reaction delay (stealth 0.5-2 s, others 2-12 s; a hit: at once), a random grace
-- before "gone", range hysteresis (near at yd, gone beyond yd + 10), per-player memory and a
-- cooldown (safety.flagged.cooldown) before a new pause / move / escalation. A hit always
-- answers. One log line per decision.
--
-- === LOGOUT (follow-up, deliberately disabled) =============================
-- FR.LOGOUT.ENABLED = false and FR:_logoutFor() refuses. Owner's answer 4: at most 5 minutes
-- (FR.LOGOUT.MAX_MINS). The follow-up needs the relog-to-self handoff, aa_swap.lua's
-- notBefore and an AutoResume of Grinding -- design section 6.
--
-- Client reads and actions are on FR.io so tools/test_flagged_response.lua drives the whole
-- machine with fakes.
local Host, AA = ...

local FR = { name = "FlaggedResponse" }
if type(AA) == "table" then AA.FlaggedResponse = FR end

local LOG = "Grinding"

FR.KEYS = {
    enabled  = "safety.flagged.enabled",
    yd       = "safety.flagged.yd",
    secs     = "safety.flagged.secs",
    response = "safety.flagged.response",
    escalate = "safety.flagged.escalate",
    cooldown = "safety.flagged.cooldown",
    notify   = "safety.flagged.notify",
}
FR.DEFAULTS = { enabled = false, yd = 50, secs = 10, response = "stealth", escalate = "hearth",
                cooldown = 5, notify = false }
FR.RESPONSES = { stealth = true, pause = true, move = true, escalate = true }
FR.ESCALATIONS = { hearth = true, town = true, stop = true, pause = true, logout = true }
-- The logout hook: an enum value with no implementation behind it yet.
FR.LOGOUT = { ENABLED = false, MAX_MINS = 5 }

FR.cfg = {
    GONE_PAD_YD = 10,               -- hysteresis: gone only beyond yd + this
    GRACE_MIN = 10, GRACE_MAX = 30, -- s with nobody near before "they have gone"
    DELAY_MIN = 2, DELAY_MAX = 12,  -- s reaction delay (pause / move / escalation)
    SDELAY_MIN = 0.5, SDELAY_MAX = 2, -- s reaction delay before stealth
    HIT_RECENT_S = 60,              -- a hit this recent escalates on sight
    FOLLOW_S = 600,                 -- the same player back within this = followed
    CLOSE_YD = 12,                  -- this close while we hide / pause = they are coming
    TARGET_GRACE_S = 5,             -- a target on us counts this long after the response began
    STEALTH_TRIES = 3, STEALTH_GAP = 2.5, UNREAD_S = 3, -- casts (a druid's Cat Form counts)
    WAIT_MIN = 180, WAIT_MAX = 600, -- s waited in town
    HEARTH_ITEM = 6948, HEARTH_START_S = 2, HEARTH_CAST_S = 15, HEARTH_LAND_S = 3,
    HEARTH_TRIES = 2, HEARTH_REFUSE_S = 8, HEARTH_JUMP_YD = 200, HEARTH_LANDED_CD = 60,
    TOWN_ARRIVE = 8, TOWN_MAX_S = 900,
    CFG_REFRESH_S = 2,
}

-- Rogue Stealth ranks (lv 1/20/40/60), Druid Prowl (20/40/60), Cat Form 768
-- (aa/data/classic_beta/class_spells.lua). Highest first.
FR.STEALTH = { ROGUE = { 1787, 1786, 1785, 1784 }, DRUID = { 9913, 6783, 5215 } }
FR.CAT_FORM = 768

-- ------------------------------------------------------------- settings

local function clamp(v, d, lo, hi)
    v = tonumber(v)
    if not v then return d end
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- Pure. get(key) -> stored value or nil.
function FR.ReadCfg(get)
    local D, K = FR.DEFAULTS, FR.KEYS
    local function g(k) local ok, v = pcall(get, k) if ok then return v end return nil end
    local c = {}
    c.enabled = g(K.enabled) == true
    c.yd = clamp(g(K.yd), D.yd, 20, 100)
    c.secs = clamp(g(K.secs), D.secs, 0, 300)
    local r = g(K.response)
    c.response = FR.RESPONSES[r] and r or D.response
    local e = g(K.escalate)
    c.escalate = FR.ESCALATIONS[e] and e or D.escalate
    if c.escalate == "logout" and not FR.LOGOUT.ENABLED then c.escalate = "hearth" end
    c.cooldown = clamp(g(K.cooldown), D.cooldown, 1, 30)
    c.notify = g(K.notify) == true
    return c
end

function FR:Config(t)
    if self._cfgVal and self._cfgAt and t and (t - self._cfgAt) < self.cfg.CFG_REFRESH_S then
        return self._cfgVal
    end
    self._cfgVal = FR.ReadCfg(function(k) return AA.Config:Get(k, nil) end)
    self._cfgAt = t
    return self._cfgVal
end

-- ------------------------------------------------------------- client io

local function unwrap(v)
    if AA and AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
        return nil
    end
    return v
end

local function unum(v)
    v = unwrap(v)
    if AA and AA.UnwrapNum then
        local ok, r = pcall(AA.UnwrapNum, v)
        if ok then v = r end
    end
    return type(v) == "number" and v or nil
end

-- true / false / nil for a boolean-answering global.
local function tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    v = unwrap(v)
    if v == true or v == 1 then return true end
    if v == false or v == nil or v == 0 then return false end
    return nil
end

local function entryPtr(e)
    if type(e) == "number" then return e end
    local p
    pcall(function() p = e.truePointer or e.pointer or e.object end)
    return type(p) == "number" and p or nil
end

local io = {}
FR.io = io

function io.pos()
    local x, y, z
    pcall(function() x, y, z = AA.ObjectManager:GetPlayerPosition() end)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y) then return nil end
    return x, y, z or 0
end

-- -> near { key = yd } (threats only) | nil, unknown count, entries { key = entry }
function io.near(p, yd)
    local D, TP = AA.PlayerDwell, AA.TargetPlayers
    if not (D and D.Near and TP and TP.PvpThreat and p) then return nil, 0, {} end
    return D.Near(p, yd, function(e)
        local ptr = entryPtr(e)
        if not ptr then return nil end
        return TP.PvpThreat({ pointer = ptr })
    end)
end

function io.targetIsMe(e)
    local TP, ptr = AA.TargetPlayers, entryPtr(e)
    if not (TP and TP.TargetIsMe and ptr) then return nil end
    return TP.TargetIsMe({ pointer = ptr })
end

function io.hitAt(key)
    local TP = AA.TargetPlayers
    if not (TP and TP.HitAt) then return nil end
    return TP.HitAt(key)
end

function io.inCombat() return tri(UnitAffectingCombat, "player") end
function io.stealthed() return tri(IsStealthed) end
function io.moving()
    local m = false
    pcall(function() m = AA.IsMoving and AA.IsMoving("player") and true or false end)
    return m
end

function io.classFile()
    local c
    pcall(function()
        local _, f = UnitClass("player")
        f = unwrap(f)
        if type(f) == "string" then c = f end
    end)
    return c
end

function io.knows(id)
    local a = tri(IsPlayerSpell, id)
    if a == true then return true end
    local b = tri(IsSpellKnown, id)
    if b == true then return true end
    if a == false or b == false then return false end
    return nil
end

-- Seconds left on a spell's cooldown (0 = ready; the GCD reads as ready), nil = unreadable.
function io.spellCd(id)
    local left
    pcall(function()
        local C = C_Spell
        if not (C and C.GetSpellCooldown) then return end
        local info = C.GetSpellCooldown(id)
        if type(info) ~= "table" then return end
        local s, d = unum(info.startTime), unum(info.duration)
        if not (s and d) then return end
        if s <= 0 or d <= 1.5 then left = 0 return end
        left = math.max(0, s + d - GetTime())
    end)
    return left
end

-- The active shapeshift form's spell id: 0 = none, nil = unreadable.
function io.formId()
    local id
    pcall(function()
        local idx = unum(GetShapeshiftForm())
        if not idx then return end
        if idx <= 0 then id = 0 return end
        local _, _, r3, r4 = GetShapeshiftFormInfo(idx)
        r3, r4 = unum(r3), unum(r4)
        id = r4 or r3
    end)
    return id
end

function io.cast(id)
    local E = AA.Engine
    if not (E and type(E.CastByID) == "function") then return false end
    return (pcall(E.CastByID, id))
end

function io.stopMove()
    pcall(function() if AA.Navigation and AA.Navigation.Stop then AA.Navigation:Stop() end end)
    pcall(function() if AA.Travel and AA.Travel.Stop then AA.Travel:Stop() end end)
end

function io.hearthCount()
    local n
    pcall(function()
        local f = GetItemCount or (C_Item and C_Item.GetItemCount)
        n = unum(f(FR.cfg.HEARTH_ITEM))
    end)
    return n
end

function io.hearthCd()
    local left
    pcall(function()
        local f = (C_Container and C_Container.GetItemCooldown)
            or (C_Item and C_Item.GetItemCooldown)
        local s, d = f(FR.cfg.HEARTH_ITEM)
        s, d = unum(s), unum(d)
        if not (s and d) then return end
        if s <= 0 or d <= 0 then left = 0 return end
        left = math.max(0, s + d - GetTime())
    end)
    return left
end

function io.useItem(id)
    local A = AA.Actions
    if not (A and A.UseItem) then return false, "no AA.Actions" end
    local used, why
    local ok = pcall(function() used, why = A:UseItem(id) end)
    if not ok then return false, "the use threw" end
    return used, why
end

function io.casting()
    local c = false
    pcall(function()
        local A = AA.Actions
        if A and A.IsCasting then c = A:IsCasting() and true or false return end
        c = (UnitCastingInfo("player") ~= nil)
    end)
    return c
end

-- The nearest friendly (or neutral) town on our map: { x, y, z, label } or nil. An
-- unreadable side or map is nil: never a guess at a town that may be hostile.
function io.nearestTown(px, py, pz)
    local CT = AA.ClassicTowns
    if not (CT and CT.List and CT.PlayerSide) or CT:PlayerSide() == nil then return nil end
    local map
    pcall(function() map = tonumber(AA.Nav:ResolveMapId()) end)
    if not map then return nil end
    local best, bd
    for _, e in ipairs(CT:List() or {}) do
        if e.m == map and e.available ~= false then
            local d = (e.x - px) ^ 2 + (e.y - py) ^ 2
            if not bd or d < bd then best, bd = e, d end
        end
    end
    if not best then return nil end
    local ground = AA.MapTravel and AA.MapTravel.GroundZNear
    local z = CT.ResolveZ and CT.ResolveZ(best, pz, map, ground) or pz
    return { x = best.x, y = best.y, z = z or pz, label = best.label }
end

function io.stopBot(why)
    local function go() pcall(AA.StopBot, why) end
    local okT = pcall(function() C_Timer.After(0, go) end)
    if not okT then go() end
end

function io.notify(title, msg)
    local N = AA.Notifications
    if N and N.SendRaw then pcall(N.SendRaw, N, title, msg) end
end

function io.rand(lo, hi) return lo + math.random() * (hi - lo) end

function io.log(fmt, ...)
    local args = { ... }
    pcall(function() AA.Log:Info(LOG, fmt, unpack(args)) end)
end

-- ------------------------------------------------------------- the machine

local function hold(why) return { action = "hold", why = why } end

local function on(flag)
    local ok, v = pcall(function() return AA.Flavour:IsRetail() end)
    return ok and v == false and flag
end

-- Is the druid's / rogue's stealth ours right now? The druid bundle asks this so its
-- out-of-combat form step does not shift us out of Cat Form (and Prowl) while we hide.
function FR:HoldsStealth()
    local s = self._active
    if not (type(s) == "table" and (s.phase == "stealth" or s.phase == "hidden")) then return false end
    local GM = AA and AA.GrindMode
    return GM ~= nil and GM.Active ~= nil and GM:Active() == true
end

function FR:Owns(s)
    return type(s) == "table" and s.phase ~= nil
end

function FR:_say(s, fmt, ...)
    io.log(fmt, ...)
end

-- Note who is near, when first seen and the last time each was seen.
function FR:_remember(s, near, t)
    s.mem = s.mem or {}
    if type(near) == "table" then
        for k in pairs(near) do
            local m = s.mem[k]
            if not m then m = { first = t }; s.mem[k] = m end
            m.last = t
        end
    end
    for k, m in pairs(s.mem) do
        if (t - (m.last or t)) > self.cfg.FOLLOW_S and not near[k] then s.mem[k] = nil end
    end
end

-- Per tick: who triggers what, if no response is running. -> kind, key | nil.
-- kind: "hit" | "follow" | "target" | "sight" | "dwell".
function FR:_trigger(s, c, near, entries, t, stealthFirst)
    local best, bestKey
    local rank = { hit = 5, follow = 4, target = 3, sight = 2, dwell = 1 }
    local function pick(k, key) if not best or rank[k] > rank[best] then best, bestKey = k, key end end
    for key in pairs(near) do
        local hitAt = io.hitAt(key)
        local m = s.mem[key]
        if hitAt and (t - hitAt) <= self.cfg.HIT_RECENT_S then pick("hit", key)
        elseif m and m.responded and (t - m.responded) <= self.cfg.FOLLOW_S and m.goneSince then
            pick("follow", key)
        elseif io.targetIsMe(entries[key]) == true then pick("target", key)
        elseif stealthFirst then pick("sight", key) end
    end
    s.seen = s.seen or {}
    local D = AA.PlayerDwell
    local dwelled = D and D.Seen and D.Seen(s.seen, near, t, c.secs)
    if (dwelled or (c.secs <= 0 and next(near) ~= nil)) and not best then
        pick("dwell", next(near))
    end
    return best, bestKey
end

-- Can we stealth right now? -> spell id, form needed (Cat Form) | nil, why
function FR:_stealthPlan()
    local cls = io.classFile()
    local ranks = cls and FR.STEALTH[cls]
    if not ranks then return nil, "this class has no stealth" end
    if io.inCombat() ~= false then return nil, "in combat (or combat cannot be read)" end
    local id
    for _, r in ipairs(ranks) do
        if io.knows(r) == true then id = r break end
    end
    if not id then return nil, "the stealth spell is not trained" end
    local cd = io.spellCd(id)
    if cd and cd > 0 then return nil, ("stealth is on cooldown (%d s)"):format(cd) end
    if cls == "DRUID" then
        if io.knows(FR.CAT_FORM) ~= true then return nil, "Cat Form is not trained" end
        return id, true
    end
    return id, false
end

function FR:_begin(s, phase, t, why)
    s.phase, s.since, s.goneAt, s.grace = phase, t, nil, nil
    s.why = why
end

-- Clear the running response (no memory, no cooldown).
function FR:_reset(s)
    s.phase, s.since, s.goneAt, s.grace, s.h, s.town, s.townOver, s.trig = nil, nil, nil, nil, nil, nil, nil, nil
    s.stealthId, s.needCat, s.ownStealth, s.tries, s.lastCast, s.unreadAt = nil, nil, nil, nil, nil, nil
    s.notified, s.waitUntil = nil, nil
    if self._active == s then self._active = nil end
end

-- The response is over: every player it was about is remembered, the cooldown starts.
function FR:_done(s, t, why)
    if why then self:_say(s, "flagged player: %s, grinding on.", why) end
    for _, m in pairs(s.mem or {}) do m.responded = m.responded or t end
    self:_reset(s)
    s.seen = {}
    s.cooldownUntil = t + (s.cooldownMins or 5) * 60
end

-- One Discord line per response, when the box is ticked (AA.Notifications needs its own
-- master switch and a webhook; without them nothing is sent).
function FR:_notify(s, c, what)
    if not c.notify or s.notified then return end
    s.notified = true
    io.notify("PvP-flagged enemy player", tostring(what))
end

-- Start the escalation `kind` (falls down hearth -> town -> stop). -> act | nil
function FR:_escalate(s, c, t, kind, why, gm, st)
    kind = kind or c.escalate
    self:_notify(s, c, ("%s -- responding (%s)."):format(tostring(why), kind))
    if kind == "logout" then
        local okL = self:_logoutFor(FR.LOGOUT.MAX_MINS)
        if not okL then kind = "hearth" end
    end
    if kind == "hearth" then
        local n, cd = io.hearthCount(), io.hearthCd()
        if type(n) == "number" and n > 0 and cd == 0 and io.inCombat() == false then
            self:_begin(s, "hearth", t, why)
            self:_say(s, "flagged player (%s): using the Hearthstone.", why)
            return self:_hearthTick(s, c, t)
        end
        self:_say(s, "flagged player (%s): the Hearthstone is not ready (%s), going to the nearest town.", why,
            type(n) == "number" and n > 0 and (cd and ("%d s left"):format(cd) or "cooldown unreadable") or "none in the bags")
        kind = "town"
    end
    if kind == "town" then
        local px, py, pz = io.pos()
        local town = px and io.nearestTown(px, py, pz) or nil
        if town then
            self:_begin(s, "town", t, why)
            s.town = town
            self:_say(s, "flagged player (%s): walking to %s.", why, tostring(town.label))
            return self:_townTick(s, c, t)
        end
        self:_say(s, "flagged player (%s): no friendly town on this map can be found.", why)
        kind = "stop"
    end
    if kind == "pause" then
        self:_begin(s, "pause", t, why)
        self:_say(s, "flagged player (%s): pausing until they have gone.", why)
        return hold("a PvP-flagged enemy player is near -- paused")
    end
    self:_begin(s, "stop", t, why)
    self:_say(s, "flagged player (%s): stopping the bot.", why)
    io.stopBot("Flagged enemy player: " .. tostring(why))
    return hold("stopping: a PvP-flagged enemy player")
end

-- The first response. -> act | nil
function FR:_respond(s, c, t, why, gm, st)
    self:_notify(s, c, ("%s -- responding (%s)."):format(tostring(why), c.response))
    if c.response == "stealth" then
        local id, cat = self:_stealthPlan()
        if id then
            self:_begin(s, "stealth", t, why)
            s.stealthId, s.needCat, s.tries = id, cat, 0
            self._active = s
            self:_say(s, "flagged player (%s): entering %s.", why, cat and "Cat Form and Prowl" or "Stealth")
            return self:_stealthTick(s, c, t)
        end
        self:_say(s, "flagged player (%s): cannot stealth (%s).", why, tostring(cat))
        return self:_escalate(s, c, t, nil, why, gm, st)
    end
    if c.response == "pause" then return self:_escalate(s, c, t, "pause", why, gm, st) end
    if c.response == "move" then
        if gm and gm._moveOn and gm:_moveOn(st, t, why) then
            self:_done(s, t, nil)
            return nil
        end
        return self:_escalate(s, c, t, "pause", why, gm, st)
    end
    return self:_escalate(s, c, t, nil, why, gm, st)
end

-- Entering stealth: bounded casts, then hidden. -> act
function FR:_stealthTick(s, c, t)
    local hid = io.stealthed()
    if hid == true then
        s.phase = "hidden"
        return hold("hidden from a PvP-flagged enemy player")
    end
    if hid == nil then
        s.unreadAt = s.unreadAt or t
        if (t - s.unreadAt) > self.cfg.UNREAD_S then
            s.phase = nil
            return self:_escalate(s, c, t, nil, "stealth cannot be read", nil, nil)
        end
        return hold("reading stealth")
    end
    s.unreadAt = nil
    if io.inCombat() ~= false then
        -- A fight (or an unreadable combat state) comes first; asked afresh after it.
        self:_reset(s)
        return nil
    end
    if s.lastCast and (t - s.lastCast) < self.cfg.STEALTH_GAP then return hold("entering stealth") end
    if s.tries >= self.cfg.STEALTH_TRIES then
        s.phase = nil
        return self:_escalate(s, c, t, nil, ("stealth did not take after %d casts"):format(s.tries), nil, nil)
    end
    if s.needCat then
        local f = io.formId()
        if f == nil then return hold("reading the form") end
        if f ~= FR.CAT_FORM then
            s.lastCast, s.tries = t, s.tries + 1
            io.cast(FR.CAT_FORM)
            return hold("shifting to Cat Form")
        end
    end
    s.lastCast, s.tries = t, s.tries + 1
    s.ownStealth = true
    io.cast(s.stealthId)
    return hold("entering stealth")
end

-- Is the threat coming for us while we hide / pause? -> why | nil
function FR:_coming(s, near, entries, t)
    for key, d in pairs(near) do
        local hitAt = io.hitAt(key)
        if hitAt and hitAt >= (s.since or t) then return "they hit us" end
        if d <= self.cfg.CLOSE_YD then return ("they came within %d yd"):format(self.cfg.CLOSE_YD) end
        if (t - (s.since or t)) >= self.cfg.TARGET_GRACE_S and io.targetIsMe(entries[key]) == true then
            return "they are targeting us"
        end
    end
    return nil
end

-- Gone for a random grace? near must be a real (non-nil) empty read with no unknowns.
function FR:_gone(s, near, unknown, t)
    if type(near) == "table" and next(near) == nil and (unknown or 0) == 0 then
        s.goneAt = s.goneAt or t
        s.grace = s.grace or io.rand(self.cfg.GRACE_MIN, self.cfg.GRACE_MAX)
        return (t - s.goneAt) >= s.grace
    end
    s.goneAt, s.grace = nil, nil
    return false
end

function FR:_leaveStealth(s)
    if s.ownStealth and s.stealthId and io.stealthed() == true and io.inCombat() == false then
        io.cast(s.stealthId)   -- the toggle IS the cancel; only on a definite "stealthed"
    end
end

-- The hearth: use, cast, land; bounded. -> act
function FR:_hearthTick(s, c, t)
    local C = self.cfg
    local h = s.h
    if not h then h = { tries = 0, phase = "ready" }; s.h = h end
    if io.inCombat() ~= false then
        s.h = nil
        return self:_escalate(s, c, t, "town", "a fight came in during the hearth", nil, nil)
    end
    if h.phase == "cast" then
        local px, py = io.pos()
        local cd = io.hearthCd()
        local moved = px and h.fromX and ((px - h.fromX) ^ 2 + (py - h.fromY) ^ 2) ^ 0.5 or 0
        if moved > C.HEARTH_JUMP_YD or (cd and cd > C.HEARTH_LANDED_CD) then
            s.h = nil
            s.phase, s.waitUntil = "wait", t + io.rand(C.WAIT_MIN, C.WAIT_MAX)
            self:_say(s, "flagged player: the Hearthstone landed, waiting in town %d s.", s.waitUntil - t)
            return hold("hearthed away from a PvP-flagged enemy player -- waiting")
        end
        local busy = io.casting()
        if busy then h.saw, h.gone = true, nil end
        if busy and (t - h.castAt) < C.HEARTH_CAST_S then return hold("hearthstone casting") end
        if not busy and not h.saw and (t - h.castAt) < C.HEARTH_START_S then return hold("hearthstone casting") end
        if not busy and h.saw then
            h.gone = h.gone or t
            if (t - h.gone) < C.HEARTH_LAND_S then return hold("hearthstone cast -- waiting to land") end
        end
        if h.tries >= C.HEARTH_TRIES then
            s.h = nil
            return self:_escalate(s, c, t, "town", ("the Hearthstone did not land after %d casts"):format(h.tries))
        end
        h.phase, h.saw, h.gone = "ready", nil, nil
    end
    if io.moving() then
        io.stopMove()
        return hold("stopping to use the hearthstone")
    end
    local used, why = io.useItem(C.HEARTH_ITEM)
    if used == false then
        h.refusedAt = h.refusedAt or t
        if (t - h.refusedAt) < C.HEARTH_REFUSE_S then return hold("hearthstone: " .. tostring(why or "refused")) end
        s.h = nil
        return self:_escalate(s, c, t, "town", "the Hearthstone use was refused (" .. tostring(why) .. ")")
    end
    h.refusedAt = nil
    h.tries, h.phase, h.castAt = h.tries + 1, "cast", t
    h.fromX, h.fromY = io.pos()
    return hold("hearthstone casting")
end

-- The walk to the town's inn, then the wait. -> act
function FR:_townTick(s, c, t)
    local C, town = self.cfg, s.town
    local px, py = io.pos()
    if px then
        local d = ((px - town.x) ^ 2 + (py - town.y) ^ 2) ^ 0.5
        if d <= C.TOWN_ARRIVE + 4 then
            s.phase, s.waitUntil, s.town = "wait", t + io.rand(C.WAIT_MIN, C.WAIT_MAX), nil
            self:_say(s, "flagged player: reached %s, waiting %d s.", tostring(town.label), s.waitUntil - t)
            return hold("in town away from a PvP-flagged enemy player -- waiting")
        end
    end
    if s.townOver or (t - (s.since or t)) > C.TOWN_MAX_S then
        local why = s.townOver and ("the walk to %s ended short of it"):format(tostring(town.label))
            or ("the walk to %s took over %d s"):format(tostring(town.label), C.TOWN_MAX_S)
        s.town, s.townOver = nil, nil
        return self:_escalate(s, c, t, "stop", why)
    end
    return { action = "walk", x = town.x, y = town.y, z = town.z, arrive = C.TOWN_ARRIVE,
             why = "walking to " .. tostring(town.label) .. " away from a PvP-flagged enemy player" }
end

-- The engine's walk reached its end (or was struck): judged on the next tick.
function FR:Arrived(s)
    if type(s) == "table" and s.phase == "town" then s.townOver = true end
end

-- The disabled-by-design logout hook (owner's answer 4: max 5 minutes). Not built.
function FR:_logoutFor(mins)
    return false, "logging out for a while is not built yet"
end

-- One Act tick. s = the grind's own state table (GrindMode st.fr), gm/st = GrindMode and
-- its state (for move on). -> act | nil (grinding goes on).
function FR:Tick(s, c, t, gm, st)
    if type(s) ~= "table" or type(c) ~= "table" then return nil end
    if not FR._noted then FR.MigrationNote(function(k) return AA.Config:Get(k, nil) end) end
    if not on(c.enabled) then
        if s.phase then
            if s.phase == "stealth" or s.phase == "hidden" then self:_leaveStealth(s) end
            self:_done(s, t, "the flagged-player response was switched off")
            s.cooldownUntil = nil
        end
        return nil
    end
    s.cooldownMins = c.cooldown
    local C = self.cfg
    local px, py, pz = io.pos()
    local active = s.phase ~= nil and s.phase ~= "delay"
    local yd = active and (c.yd + C.GONE_PAD_YD) or c.yd
    local near, unknown, entries = io.near(px and { x = px, y = py, z = pz } or nil, yd)
    entries = entries or {}
    self:_remember(s, near or {}, t)

    local ph = s.phase
    if ph == "stop" then return hold("stopping: a PvP-flagged enemy player") end
    if ph == "wait" then
        if t >= (s.waitUntil or t) then self:_done(s, t, "the wait in town is over") return nil end
        return hold("waiting in town away from a PvP-flagged enemy player")
    end
    if ph == "hearth" then return self:_hearthTick(s, c, t) end
    if ph == "town" then return self:_townTick(s, c, t) end
    if ph == "stealth" then return self:_stealthTick(s, c, t) end
    if ph == "hidden" or ph == "pause" then
        if type(near) == "table" then
            local why = self:_coming(s, near, entries, t)
            if why and c.escalate ~= "pause" then
                if ph == "hidden" then self:_leaveStealth(s) end
                self._active = nil
                s.phase = nil
                return self:_escalate(s, c, t, nil, why, gm, st)
            end
        end
        if ph == "hidden" and io.stealthed() == false and io.inCombat() == false then
            -- Stealth fell off while they are still around: once more, bounded.
            s.phase = "stealth"
            return self:_stealthTick(s, c, t)
        end
        if self:_gone(s, near, unknown, t) then
            if ph == "hidden" then self:_leaveStealth(s) end
            for k, m in pairs(s.mem) do if not (near and near[k]) then m.goneSince = t end end
            self:_done(s, t, "they have gone")
            return nil
        end
        return hold(ph == "hidden" and "hidden from a PvP-flagged enemy player"
            or "a PvP-flagged enemy player is near -- paused")
    end

    -- No response running. A nil read never fires.
    if type(near) ~= "table" then return nil end
    for k, m in pairs(s.mem) do if not near[k] and m.responded then m.goneSince = m.goneSince or t end end
    if ph == "delay" then
        if not (near[s.trigKey] or s.trig == "hit") then
            s.phase, s.trig, s.trigKey = nil, nil, nil
            return nil
        end
        if t < (s.fireAt or t) then return nil end
        local why = s.why
        s.phase = nil
        if s.trig == "hit" or s.trig == "follow" then return self:_escalate(s, c, t, nil, why, gm, st) end
        return self:_respond(s, c, t, why, gm, st)
    end
    if next(near) == nil then return nil end
    local stealthFirst = c.response == "stealth" and FR.STEALTH[io.classFile() or ""] ~= nil
    local kind, key = self:_trigger(s, c, near, entries, t, stealthFirst)
    if not kind then return nil end
    -- The cooldown holds back a new pause / move / escalation; a hit always answers, and a
    -- stealth class still hides (a follower in the cooldown is hidden from, not hearthed).
    if s.cooldownUntil and t < s.cooldownUntil and kind ~= "hit" then
        if not stealthFirst then return nil end
        if kind == "follow" then kind = "sight" end
    end
    local WHY = { hit = "a PvP-flagged enemy player hit us", follow = "the same PvP-flagged enemy player came back",
                  target = "a PvP-flagged enemy player is targeting us",
                  sight = ("a PvP-flagged enemy player is within %d yd"):format(c.yd),
                  dwell = ("a PvP-flagged enemy player has been within %d yd for %d s"):format(c.yd, c.secs) }
    s.trig, s.trigKey, s.why, s.phase = kind, key, WHY[kind], "delay"
    if kind == "hit" then
        s.fireAt = t
    elseif kind == "sight" or (stealthFirst and kind == "target") then
        s.fireAt = t + io.rand(C.SDELAY_MIN, C.SDELAY_MAX)
    else
        s.fireAt = t + io.rand(C.DELAY_MIN, C.DELAY_MAX)
    end
    if s.mem[key] then s.mem[key].goneSince = nil end
    if t >= s.fireAt then
        s.phase = nil
        if kind == "hit" or kind == "follow" then return self:_escalate(s, c, t, nil, s.why, gm, st) end
        return self:_respond(s, c, t, s.why, gm, st)
    end
    return nil
end

-- One line at first use when the retired "Another player nearby" was set.
function FR.MigrationNote(get)
    if FR._noted then return false end
    FR._noted = true
    local old = { "safety.player_nearby.secs", "grinding.dwell.secs" }
    for _, k in ipairs(old) do
        local ok, v = pcall(get, k)
        if ok and tonumber(v) and tonumber(v) > 0 then
            io.log("'Another player nearby' is now 'PvP-flagged enemy players' and starts off -- see Settings > Combat.")
            return true
        end
    end
    return false
end

return FR
