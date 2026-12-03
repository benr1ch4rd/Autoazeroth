-- aa/classic/combat_trace.lua -- the cast-by-cast combat trace: WHY a spell was
-- cast, what it COST, and why one was NOT cast.
--
-- Owner, 2026-11-10: "log more things for rotations: log rage / mana / health
-- etc, log everything about combat in debug so we can see why its casting, how
-- much it cost to cast, why it cast, mana / fury / energy (rogues) after the
-- cast. This helps improve rotations."
--
-- Classic.Trace (framework.lua) already says "cast X aimed at Y". This adds, for
-- every cast Spell:Cast issues, ONE Debug line BEFORE (spell, rule that chose
-- it, target name/level/health, our primary resource, combo points, pet health)
-- and ONE line AFTER (the same resource, the delta = what it cost), plus the
-- refusals worth knowing (not enough resource with have/need, cooldown, range,
-- not facing, target dead).
--
-- WHERE THE LINES GO. AA.Log:Debug -> the in-memory ring (the in-game log
-- viewer) and the log file (Log.fileLevel is DEBUG); NOT chat, whatever
-- combat.rotation_debug says. Switch: Settings > Combat > "Combat trace",
-- combat.cast_trace, default ON, read at call time (cached 0.5 s).
--
-- COST. Nothing here builds a string unless the switch is on and AA.Log exists.
-- A refused cast does one table lookup (the throttle) and, at most once per
-- REFUSE_S per spell and only in combat, the reads that name the reason.
--
-- READS ARE QUESTIONS. UnitPower / UnitHealth are SECRET on this client: every
-- value goes through the framework's laundering (injected as env.num) inside a
-- pcall, and anything that does not read prints "?" -- never 0, never a guess.
--
-- "AFTER" IS APPROXIMATE, and says so in the MD note: it is read on
-- UNIT_SPELLCAST_SUCCEEDED (+0.2 s, so the client has applied the cost), and
-- regen between the cast and the read (a rogue's 10 energy tick, a mage's mana
-- tick) shows as a smaller cost. A rage GAIN shows as "gain".
--
-- Pure core + injected env, so tools/test_combat_trace.lua can drive it with no
-- client. The real env is installed at the bottom of this file.
local Host, AA = ...

local CT = {}

CT.REPEAT_S = 1.0       -- same spell + same reason inside this collapses to a count
CT.REFUSE_S = 2.0       -- one refusal line per spell per this long
CT.PENDING_MAX_S = 6.0  -- a cast with no result event after this settles as "no event"
CT.PENDING_CAP = 8
CT.ON_CACHE_S = 0.5
CT.SETTLE_DELAY_S = 0.2

CT.POWER = { [0] = "mana", [1] = "rage", [2] = "focus", [3] = "energy" }

-- === PURE FORMATTING ====================================================

-- A number prints as a whole number; anything else is "?".
function CT.fmtNum(v)
    if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return "?" end
    return string.format("%d", math.floor(v + 0.5))
end

function CT.fmtPct(cur, max)
    if type(cur) ~= "number" or type(max) ~= "number" or max <= 0 or cur ~= cur then return "?" end
    return string.format("%d%%", math.floor(cur / max * 100 + 0.5))
end

function CT.powerLabel(ptype)
    return CT.POWER[ptype] or "power"
end

-- snap = { ptype, cur, max, mana, manaMax, cp, petHp }; every field optional.
function CT.formatSnap(s)
    if type(s) ~= "table" then return "?" end
    local parts = {}
    parts[#parts + 1] = string.format("%s %s/%s", CT.powerLabel(s.ptype),
        CT.fmtNum(s.cur), CT.fmtNum(s.max))
    if type(s.mana) == "number" and s.ptype ~= 0 then
        parts[#parts + 1] = string.format("mana %s/%s", CT.fmtNum(s.mana), CT.fmtNum(s.manaMax))
    end
    if type(s.cp) == "number" and (s.cp > 0 or s.ptype == 3) then
        parts[#parts + 1] = "cp " .. CT.fmtNum(s.cp)
    end
    if s.petHp ~= nil then
        parts[#parts + 1] = "pet " .. (type(s.petHp) == "number" and CT.fmtNum(s.petHp) .. "%" or "?")
    end
    return table.concat(parts, " ")
end

-- t = { name, level, hp (percent), dist } or nil for a self-cast.
function CT.formatTarget(t)
    if type(t) ~= "table" then return "self" end
    local s = string.format("%s L%s hp %s", tostring(t.name or "?"),
        CT.fmtNum(t.level), (type(t.hp) == "number") and (CT.fmtNum(t.hp) .. "%") or "?")
    if type(t.dist) == "number" and t.dist < 999 then
        s = s .. string.format(" %dyd", math.floor(t.dist + 0.5))
    end
    return s
end

-- cost = before - after: positive spent, negative gained, nil unreadable.
function CT.delta(before, after)
    if type(before) ~= "number" or type(after) ~= "number" then return nil end
    return before - after
end

function CT.formatDelta(d)
    if d == nil then return "cost ?" end
    if d < 0 then return "gain " .. CT.fmtNum(-d) end
    return "cost " .. CT.fmtNum(d)
end

local function spellTag(name, id)
    return string.format("%s (%s)", tostring(name or "?"), tostring(id or "?"))
end

local function rep(n)
    if type(n) == "number" and n > 0 then return string.format(" (+%d repeats)", n) end
    return ""
end

function CT.formatCast(a, pre, repeats)
    return string.format("cast %s why=%s%s | tgt %s | %s%s",
        spellTag(a.name, a.id), tostring(a.reason or "?"),
        a.site and (" @" .. a.site) or "",
        CT.formatTarget(pre and pre.tgt), CT.formatSnap(pre and pre.self), rep(repeats))
end

-- how: "ok" | "fail" | "noevent"
function CT.formatSettle(p, after, how, elapsed)
    local b = p.pre and p.pre.self or {}
    local a = after or {}
    local out = {}
    out[#out + 1] = (how == "ok") and "done" or ((how == "fail") and "FAILED" or "unconfirmed")
    out[#out + 1] = spellTag(p.name, p.id) .. ":"
    out[#out + 1] = string.format("%s %s -> %s (%s)", CT.powerLabel(b.ptype or a.ptype),
        CT.fmtNum(b.cur), CT.fmtNum(a.cur), CT.formatDelta(CT.delta(b.cur, a.cur)))
    if type(b.mana) == "number" and b.ptype ~= 0 then
        out[#out + 1] = string.format("mana %s -> %s", CT.fmtNum(b.mana), CT.fmtNum(a.mana))
    end
    if type(b.cp) == "number" or type(a.cp) == "number" then
        if b.cp ~= a.cp then
            out[#out + 1] = string.format("cp %s -> %s", CT.fmtNum(b.cp), CT.fmtNum(a.cp))
        end
    end
    if b.petHp ~= nil and a.petHp ~= b.petHp then
        out[#out + 1] = string.format("pet %s -> %s", CT.fmtNum(b.petHp), CT.fmtNum(a.petHp))
    end
    if type(elapsed) == "number" then out[#out + 1] = string.format("+%.2fs", elapsed) end
    return table.concat(out, " ")
end

function CT.formatRefusal(name, id, why, repeats)
    return string.format("skip %s: %s%s", spellTag(name, id), tostring(why), rep(repeats))
end

-- Shorten a debug.getinfo source to "file.lua:line".
function CT.site(src, line)
    if type(src) ~= "string" then return nil end
    local f = src:match("([^/\\]+)$") or src
    f = f:gsub("[%]\"]+$", "")
    if type(line) == "number" and line > 0 then return string.format("%s:%d", f, line) end
    return f
end

-- === THROTTLE ===========================================================

-- Returns emit(bool), suppressedCount. The first sight of a key emits; the same
-- key inside `window` seconds is counted and not emitted; the next emit reports
-- (and clears) the count.
function CT:_gate(key, now, window)
    local seen = self._seen[key]
    if seen and (now - seen.at) < window then
        seen.n = seen.n + 1
        return false, 0
    end
    local n = seen and seen.n or 0
    if not seen then
        self._seenCount = self._seenCount + 1
        if self._seenCount > 200 then
            -- bounded: forget what is old rather than grow for ever
            for k, v in pairs(self._seen) do
                if (now - v.at) > 30 then self._seen[k] = nil; self._seenCount = self._seenCount - 1 end
            end
        end
        seen = { at = now, n = 0 }
        self._seen[key] = seen
    else
        seen.at, seen.n = now, 0
    end
    return true, n
end

-- === STATE ==============================================================

function CT:Reset()
    self._seen = {}
    self._seenCount = 0
    self._pending = {}
    self._onAt = nil
    self._on = false
end

function CT:On()
    local env = self._env
    local now = env.now()
    if self._onAt and (now - self._onAt) < self.ON_CACHE_S and now >= self._onAt then
        return self._on
    end
    local ok, on = pcall(env.enabled)
    self._on = ok and on == true
    self._onAt = now
    return self._on
end

-- Called BEFORE the cast is issued: the "before" picture. nil when tracing is
-- off, so the caller pays one table lookup and nothing else.
function CT:Begin(token)
    if not self:On() then return nil end
    local env = self._env
    local pre = { at = env.now() }
    pcall(function() pre.self = env.selfSnap() end)
    if type(token) == "string" and token ~= "player" then
        pcall(function() pre.tgt = env.targetSnap(token) end)
    end
    return pre
end

-- a = { name, id, reason, site }
function CT:Issued(a, pre)
    if not pre then return end
    pcall(function()
        local env = self._env
        local now = env.now()
        self:_expire(now)
        local emit, n = self:_gate("C|" .. tostring(a.name) .. "|" .. tostring(a.reason), now, self.REPEAT_S)
        if not emit then return end
        env.emit(CT.formatCast(a, pre, n))
        local q = self._pending
        q[#q + 1] = { name = a.name, id = a.id, pre = pre, at = now }
        if #q > self.PENDING_CAP then table.remove(q, 1) end
        if env.after then env.after(self.PENDING_MAX_S + 0.1, function() self:_expire(env.now()) end) end
    end)
end

function CT:_settle(p, how)
    local env = self._env
    for i = 1, #self._pending do
        if self._pending[i] == p then table.remove(self._pending, i); break end
    end
    local after
    pcall(function() after = env.selfSnap() end)
    pcall(function()
        env.emit(CT.formatSettle(p, after, how, env.now() - p.at))
    end)
end

function CT:_expire(now)
    local q = self._pending
    local i = 1
    while i <= #q do
        local p = q[i]
        if (now - p.at) > self.PENDING_MAX_S then
            self:_settle(p, "noevent")   -- removes it from q
        else
            i = i + 1
        end
    end
end

-- A client spell-cast event for the player. `event` is the event name.
function CT:OnEvent(event, spellId)
    pcall(function()
        local q = self._pending
        if #q == 0 then return end
        local env = self._env
        local hit
        for i = 1, #q do
            if q[i].id == spellId and not q[i].settling then hit = q[i]; break end
        end
        if not hit then return end
        if event == "UNIT_SPELLCAST_SUCCEEDED" then
            if env.after then
                hit.settling = true
                env.after(self.SETTLE_DELAY_S, function() self:_settle(hit, "ok") end)
            else
                self:_settle(hit, "ok")
            end
        else
            self:_settle(hit, "fail")
        end
    end)
end

-- A refusal. `spell`/`unit` go to env.why(spell, unit), which returns the reason
-- string or nil (silence); `fixed` is a ready reason that skips it.
function CT:Refusal(name, id, spell, unit, fixed)
    pcall(function()
        if not self:On() then return end
        local env = self._env
        if env.inCombat and not env.inCombat() then return end
        local emit, n = self:_gate("R|" .. tostring(name), env.now(), self.REFUSE_S)
        if not emit then return end
        local why = fixed
        if not why and env.why then why = env.why(spell, unit) end
        if type(why) ~= "string" or why == "" then return end
        env.emit(CT.formatRefusal(name, id, why, n))
    end)
end

-- === REAL ENV ===========================================================
-- Reads are laundered with the framework's own helpers, handed in by
-- framework.lua through CT:Bind(helpers) (it loads after this file).
CT._env = {
    now = function() return (GetTime and GetTime()) or 0 end,
    enabled = function() return false end,
    selfSnap = function() return nil end,
    targetSnap = function() return nil end,
    emit = function() end,
}

CT:Reset()
AA.CombatTrace = CT

-- h = { safeNum, safe, why, inCombat }
function CT:Bind(h)
    local safeNum, safe = h.safeNum, h.safe
    local env = self._env
    env.enabled = function()
        if not (AA.Log and AA.Log.Debug) then return false end
        local on = true
        pcall(function() on = AA.Config:Get("combat.cast_trace", true) ~= false end)
        return on
    end
    env.emit = function(text)
        local L = AA.Log
        if L and L.Debug then L:Debug("CombatTrace", "%s", text) end
    end
    env.why = h.why
    env.inCombat = h.inCombat
    env.after = (C_Timer and C_Timer.After) and function(s, fn) C_Timer.After(s, function() pcall(fn) end) end or nil
    env.selfSnap = function()
        local s = {}
        s.ptype = safeNum(UnitPowerType, "player")
        s.cur = safeNum(UnitPower, "player")
        s.max = safeNum(UnitPowerMax, "player")
        if s.ptype ~= 0 then
            local m = safeNum(UnitPowerMax, "player", 0)
            if m and m > 0 then
                s.manaMax = m
                s.mana = safeNum(UnitPower, "player", 0)
            end
        end
        s.cp = safeNum(GetComboPoints, "player", "target")
        local hasPet = safe(UnitExists, "pet")
        if hasPet then
            local hp, mx = safeNum(UnitHealth, "pet"), safeNum(UnitHealthMax, "pet")
            s.petHp = (hp and mx and mx > 0) and (hp / mx * 100) or false
            if s.petHp == false then s.petHp = "?" end
        end
        return s
    end
    env.targetSnap = function(token)
        local t = {}
        t.name = safe(UnitName, token)
        if type(t.name) ~= "string" then t.name = nil end
        t.level = safeNum(UnitLevel, token)
        local hp, mx = safeNum(UnitHealth, token), safeNum(UnitHealthMax, token)
        if hp and mx and mx > 0 then t.hp = hp / mx * 100 end
        return t
    end
end

-- Events: only spells WE issued have a pending record, so a human's own cast of
-- the same id can at worst settle ours early (documented).
if CreateFrame then
    pcall(function()
        local f = CreateFrame("Frame")
        f:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
        f:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
        f:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTED", "player")
        f:SetScript("OnEvent", function(_, event, _unit, _guid, spellId)
            CT:OnEvent(event, spellId)
        end)
    end)
end

return CT
