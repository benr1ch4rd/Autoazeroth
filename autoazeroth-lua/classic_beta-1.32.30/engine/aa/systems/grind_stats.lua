-- aa/systems/grind_stats.lua -- AA.GrindStats: Grinding's session and
-- per-route numbers (spec D6, docs/superpowers/specs/2026-10-21-grinding-v1-design.md).
--
-- Kills, deaths and flees come from AA.SessionReport's counters, XP from
-- UnitXP / UnitXPMax, copper from GetMoney -- all as DELTAS between samples,
-- added to the route that was active over that span. Sampled from
-- GrindMode:Act at most every SAMPLE_S, and on a route switch and on End.
-- Loot value is CHAT_MSG_LOOT "You receive loot" lines priced with
-- GetItemInfo's sell price; an unpriced item adds 0 and counts once in
-- lootUnpriced, so the panel says "at least".
--
-- A NIL IS A QUESTION: a field that cannot be read adds nothing that sample,
-- and the next readable sample is measured from the last good reading. A
-- counter that went DOWN was reset (a new session report), never a negative
-- number of kills.
--
-- Per-route totals persist in the Grinding script's own store
-- (script:Settings(), key "stats.routes"), written on a switch, on End and
-- at most every PERSIST_S.
local Host, AA = ...

local S = { name = "GrindStats" }
AA.GrindStats = S

S.cfg = { SAMPLE_S = 5, PERSIST_S = 60 }

local FIELDS = { "secs", "kills", "xp", "copper", "deaths", "flees", "lootValue", "lootUnpriced" }

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

local function unum(v)
    if AA.UnwrapNum then
        local ok, u = pcall(AA.UnwrapNum, v)
        if ok then return tonumber(u) end
        return nil
    end
    return tonumber(v)
end

local function blank()
    local r = {}
    for _, k in ipairs(FIELDS) do r[k] = 0 end
    return r
end

-- ---------------------------------------------------------------- pure

function S.PerHour(v, secs)
    v, secs = tonumber(v), tonumber(secs)
    if not (v and secs) or secs < 60 then return 0 end
    return v * 3600 / secs
end

-- Seconds to level, or nil when it cannot be known.
function S.TTL(xpLeft, xpHr)
    xpLeft, xpHr = tonumber(xpLeft), tonumber(xpHr)
    if not (xpLeft and xpHr) or xpHr <= 0 then return nil end
    return xpLeft / xpHr * 3600
end

-- ---------------------------------------------------------------- readers

-- The live numbers; any field may be nil. Replaced by the offline test.
function S.read()
    local r = {}
    local SR = AA.SessionReport
    if SR and SR.Counts then
        local okC, c = pcall(SR.Counts, SR)
        if okC and type(c) == "table" then
            r.kills, r.deaths, r.flees = tonumber(c.kills), tonumber(c.deaths), tonumber(c.flees)
        end
    end
    pcall(function() r.money = unum(GetMoney()) end)
    pcall(function() r.xp = unum(UnitXP("player")) end)
    pcall(function() r.xpMax = unum(UnitXPMax("player")) end)
    return r
end

-- ---------------------------------------------------------------- lifecycle

local function defaultStore()
    local G = AA.Grinding
    local scr = G and G.script
    if not (scr and scr.Settings) then return nil end
    local okS, st = pcall(scr.Settings, scr)
    return okS and st or nil
end

function S:Begin(routeKey, store)
    self._store = store or defaultStore()
    local saved
    if self._store then pcall(function() saved = self._store:Get("stats.routes", nil) end) end
    self._routes = {}
    if type(saved) == "table" then
        for k, r in pairs(saved) do
            if type(k) == "string" and type(r) == "table" then
                local c = blank()
                for _, f in ipairs(FIELDS) do c[f] = tonumber(r[f]) or 0 end
                self._routes[k] = c
            end
        end
    end
    self._key = routeKey
    self._session = blank()
    self._last = S.read()
    self._lastAt = now()
    self._savedAt = self._lastAt
    self._active = true
end

function S:_persist()
    self._savedAt = now()
    if not self._store then return end
    local out = {}
    for k, r in pairs(self._routes or {}) do
        local c = {}
        for _, f in ipairs(FIELDS) do c[f] = r[f] end
        out[k] = c
    end
    pcall(function() self._store:Set("stats.routes", out) end)
end

local function add(self, field, v)
    if not v or v == 0 then return end
    self._session[field] = (self._session[field] or 0) + v
    local key = self._key
    if type(key) == "string" then
        local r = self._routes[key]
        if not r then r = blank(); self._routes[key] = r end
        r[field] = (r[field] or 0) + v
    end
end

-- A counter delta: nil when either side is unreadable, 0 when it went down.
local function delta(cur, last)
    if not (cur and last) then return nil end
    if cur < last then return 0 end
    return cur - last
end

function S:Sample(t, force)
    if not self._active then return end
    t = tonumber(t) or now()
    if not force and (t - (self._lastAt or t)) < self.cfg.SAMPLE_S then return end
    local cur, last = S.read(), self._last or {}
    add(self, "secs", math.max(0, t - (self._lastAt or t)))
    for _, f in ipairs({ "kills", "deaths", "flees" }) do
        local d = delta(cur[f], last[f])
        if d then add(self, f, d) end
    end
    if cur.money and last.money then add(self, "copper", cur.money - last.money) end
    if cur.xp and last.xp then
        if cur.xp >= last.xp then
            add(self, "xp", cur.xp - last.xp)
        elseif last.xpMax and last.xpMax >= last.xp then
            -- A level-up: the rest of the old bar, then the new bar so far.
            add(self, "xp", (last.xpMax - last.xp) + cur.xp)
        end
    end
    -- Keep the last GOOD reading of each field.
    local nextLast = {}
    for k, v in pairs(last) do nextLast[k] = v end
    for k, v in pairs(cur) do nextLast[k] = v end
    self._last = nextLast
    self._lastAt = t
    if t - (self._savedAt or t) >= self.cfg.PERSIST_S then self:_persist() end
end

-- Gold that left in the mail (GrindErrands, from Mailer's onDone). The
-- balance drop it causes is a transfer, not a loss: added back, so mailing
-- gold above the keep never shows as a negative gold/h.
function S:Mailed(copper)
    if not self._active then return end
    copper = tonumber(copper)
    if not copper or copper <= 0 then return end
    add(self, "copper", copper)
end

function S:Switch(newKey)
    if not self._active then return end
    self:Sample(now(), true)
    self._key = newKey
    self:_persist()
end

function S:End()
    if not self._active then return end
    self:Sample(now(), true)
    self:_persist()
    self._active = false
end

-- ---------------------------------------------------------------- loot

-- "You receive loot: |c...|Hitem:2589:...|h[Linen Cloth]|h|rx3."
function S:OnLoot(msg)
    if not self._active then return end
    local okM, m = pcall(function()
        local v = msg
        if AA.Unwrap then v = AA.Unwrap(v) end
        return v
    end)
    if not okM or type(m) ~= "string" then return end
    if not m:find("^You receive loot") then return end
    local id = tonumber(m:match("|Hitem:(%d+)"))
    if not id then return end
    local count = tonumber(m:match("|rx(%d+)")) or tonumber(m:match("x(%d+)%.?$")) or 1
    local price
    pcall(function()
        local r = { GetItemInfo(id) }
        price = unum(r[11])
    end)
    if price and price > 0 then
        add(self, "lootValue", price * count)
    else
        add(self, "lootUnpriced", 1)
    end
end

-- ---------------------------------------------------------------- reads

function S:Route(key)
    local r = self._routes and self._routes[key]
    local out = blank()
    if r then for _, f in ipairs(FIELDS) do out[f] = r[f] or 0 end end
    return out
end

function S:Session()
    local out = blank()
    for _, f in ipairs(FIELDS) do out[f] = (self._session and self._session[f]) or 0 end
    out.xpHr = S.PerHour(out.xp, out.secs)
    out.goldHr = S.PerHour(out.copper, out.secs)
    local cur = S.read()
    local left = (cur.xp and cur.xpMax and cur.xpMax >= cur.xp) and (cur.xpMax - cur.xp) or nil
    out.ttlSecs = S.TTL(left, out.xpHr)
    out.active = self._active == true
    return out
end

function S:ResetRoute(key)
    if not (self._routes and type(key) == "string") then
        -- Not begun this session: clear it in the store directly.
        local st = self._store or defaultStore()
        if st and type(key) == "string" then
            pcall(function()
                local saved = st:Get("stats.routes", nil)
                if type(saved) == "table" then saved[key] = nil; st:Set("stats.routes", saved) end
            end)
        end
        return
    end
    self._routes[key] = nil
    self:_persist()
end

-- The saved per-route numbers when no grind is running (the panel).
function S:Saved(key)
    if self._routes and self._routes[key] then return self:Route(key) end
    local st = self._store or defaultStore()
    local out = blank()
    if not st then return out end
    pcall(function()
        local saved = st:Get("stats.routes", nil)
        local r = type(saved) == "table" and saved[key]
        if type(r) == "table" then for _, f in ipairs(FIELDS) do out[f] = tonumber(r[f]) or 0 end end
    end)
    return out
end

do
    local okF, f = pcall(function()
        return (Host and Host.CreateEventFrame and Host.CreateEventFrame("Frame")) or CreateFrame("Frame")
    end)
    if okF and f and f.RegisterEvent then
        pcall(function()
            f:RegisterEvent("CHAT_MSG_LOOT")
            f:SetScript("OnEvent", function(_, _, msg)
                if S._active then pcall(S.OnLoot, S, msg) end
            end)
        end)
    end
end

return S
