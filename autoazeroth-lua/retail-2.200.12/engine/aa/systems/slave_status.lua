-- aa/systems/slave_status.lua
-- AA.SlaveStatus -- the slave's status report to its master (link code S), its
-- wire form, and the master's roster of members.
-- Pure: Pack / Unpack / StateLabel / Roster take and give plain values.
-- Wire: class,level,hp,mp,state,guide(0|1),role[,bagFree,bagSize]
--   hp / mp are "?" when the slave could not read them (a nil is a question).
local Host, AA = ...

local S = { name = "SlaveStatus", members = {} }
local STATES = { F = "Following", W = "Waiting", C = "In combat", E = "On an errand",
                 T = "Trading", D = "Dead", G = "At a gate", X = "Busy" }
local SEND_SECS, CHANGE_SECS, CHANGE_POINTS, STALE_SECS = 4, 1, 10, 30

local function pct(v)
    v = tonumber(v)
    if not v then return nil end
    return math.max(0, math.min(100, math.floor(v + 0.5)))
end

local function count(v)
    v = tonumber(v)
    if not v or v < 0 then return nil end
    return math.floor(v)
end

function S._now() return (GetTime and GetTime()) or 0 end

function S.StateLabel(code) return STATES[code] or STATES.X end

function S.Pack(rep)
    if type(rep) ~= "table" then return nil end
    local class, role = rep.class, rep.role
    local level = tonumber(rep.level)
    local hp, mp = rep.hp ~= nil and pct(rep.hp) or nil, rep.mp ~= nil and pct(rep.mp) or nil
    if type(class) ~= "string" or class == "" or class:find("[,|]") then return nil end
    if type(role) ~= "string" or role:find("[,|]") then role = "" end
    if not level then return nil end
    local state = STATES[rep.state] and rep.state or "X"
    local out = ("%s,%d,%s,%s,%s,%d,%s"):format(class, math.floor(level), hp and tostring(hp) or "?",
        mp and tostring(mp) or "?", state, rep.guide == true and 1 or 0, role)
    local free, size = count(rep.free), count(rep.size)
    if free and size then out = out .. ("," .. free .. "," .. size) end
    return out
end

function S.Unpack(arg)
    if type(arg) ~= "string" then return nil end
    local f = {}
    for x in (arg .. ","):gmatch("([^,]*),") do f[#f + 1] = x end
    if #f ~= 7 and #f ~= 9 then return nil end
    local class, lv, hp, mp, st, g, role = f[1], f[2], f[3], f[4], f[5], f[6], f[7]
    if class == "" or not lv:match("^%-?%d+$") or (g ~= "0" and g ~= "1") then return nil end
    if not ((hp == "?" or hp:match("^%-?%d+$")) and (mp == "?" or mp:match("^%-?%d+$"))) then return nil end
    local r = { class = class, level = tonumber(lv), hp = pct(hp), mp = pct(mp),
                state = STATES[st] and st or "X", guide = (g == "1"), role = role }
    if #f == 9 and f[8]:match("^%d+$") and f[9]:match("^%d+$") then
        r.free, r.size = tonumber(f[8]), tonumber(f[9])
    end
    return r
end

-- === SLAVE SIDE ============================================================
-- A read that throws, or hands back something that is not a plain number, is
-- nil. A Secret number passes type() == "number" and then throws on arithmetic,
-- so every conversion happens inside the pcall.
local function plain(fn, lo, hi)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(function()
        local raw = fn()
        if type(raw) ~= "number" then return nil end
        local n = raw + 0
        if n ~= n then return nil end
        if lo and n < lo then n = lo end
        if hi and n > hi then n = hi end
        return math.floor(n + 0.5)
    end)
    if ok and type(v) == "number" then return v end
end

-- env: unitClass() level() healthPct() manaPct() dead() bagFree() bagSize(),
-- plus state (a code), role, guide. Every field that cannot be read is nil.
function S.Collect(env)
    env = type(env) == "table" and env or {}
    local rep = {}
    if type(env.unitClass) == "function" then
        local ok, cls = pcall(env.unitClass)
        if ok and type(cls) == "string" and cls ~= "" then rep.class = cls end
    end
    rep.level = plain(env.level, 1, nil)
    rep.hp = plain(env.healthPct, 0, 100)
    rep.mp = plain(env.manaPct, 0, 100)
    rep.free = plain(env.bagFree, 0, nil)
    rep.size = plain(env.bagSize, 0, nil)
    rep.state = STATES[env.state] and env.state or "X"
    if type(env.dead) == "function" then
        local ok, d = pcall(env.dead)
        if ok and d == true then rep.state = "D" end
    end
    rep.role = type(env.role) == "string" and env.role ~= "" and env.role or "DPS"
    rep.guide = env.guide == true
    return rep
end

function S:Reset() self._last = nil; self.members = {} end

local function moved(a, b)
    if a == nil and b == nil then return false end
    if a == nil or b == nil then return true end
    return math.abs(a - b) >= CHANGE_POINTS
end

-- Called from the slave's tick. Sends at most every SEND_SECS, and sooner on a
-- changed state or a CHANGE_POINTS move in health or mana (never closer than
-- CHANGE_SECS). A refused or unreadable report is retried on the next tick.
function S:Tick(now, env)
    local L = AA.SlaveLink
    if not (L and L.Send) then return false end
    now = now or S._now()
    local rep = S.Collect(env)
    local packed = S.Pack(rep)
    if not packed then return false end
    local last = self._last
    if last then
        local since = now - last.at
        local changed = rep.state ~= last.state or rep.guide ~= last.guide
            or moved(rep.hp, last.hp) or moved(rep.mp, last.mp)
        if since < CHANGE_SECS then return false end
        if since < SEND_SECS and not changed then return false end
    end
    if L:Send("S", packed) ~= true then return false end
    self._last = { at = now, state = rep.state, guide = rep.guide, hp = rep.hp, mp = rep.mp }
    return true
end

-- === MASTER SIDE ===========================================================
-- sender: stripped character name. The caller has already checked it is linked.
function S:Receive(sender, arg)
    if type(sender) ~= "string" then return false end
    local r = S.Unpack(arg)
    if not r then return false end
    r.at = S._now()
    self.members = self.members or {}
    self.members[sender] = r
    return true
end

local function split(copper)
    copper = math.max(0, math.floor(tonumber(copper) or 0))
    return { g = math.floor(copper / 10000), s = math.floor((copper % 10000) / 100), c = copper % 100 }
end

-- The cards for the panel: one per linked slave (one that never reported is
-- marked legacy: name and "Legacy client", every other field nil), in party
-- (alphabetical) order. linked: name -> anything. inventory: AA.SlaveInventory
-- or anything with :Get(name). A field the slave never reported is nil.
-- gate (optional): a Gate.Status table; a name in its waiting list (gate open)
-- shows "At gate". Anything else tolerated as no gate.
function S.Roster(linked, inventory, gate)
    local atGate = {}
    if type(gate) == "table" and gate.open == true and type(gate.waiting) == "table" then
        for _, w in ipairs(gate.waiting) do atGate[w] = true end
    end
    local names = {}
    for n in pairs(linked or {}) do
        names[#names + 1] = n
    end
    table.sort(names)
    local now = S._now()
    local cards = {}
    for _, n in ipairs(names) do
        local m = S.members[n]
        local legacy = (m == nil)   -- linked but never sent a status report (an older build)
        m = m or {}
        local inv
        if inventory and inventory.Get then
            local ok, v = pcall(inventory.Get, inventory, n)
            if ok and type(v) == "table" then inv = v end
        end
        cards[#cards + 1] = {
            name = n, class = m.class, level = m.level, role = m.role,
            stateLabel = atGate[n] and "At gate" or (legacy and "Legacy client" or S.StateLabel(m.state)),
            state = m.state, legacy = legacy,
            hp = m.hp, mp = m.mp, free = m.free, size = m.size,
            money = inv and inv.money and split(inv.money) or nil,
            guide = m.guide, stale = (not legacy) and (now - (m.at or 0)) > STALE_SECS,
        }
    end
    return cards
end

AA.SlaveStatus = S
return S
