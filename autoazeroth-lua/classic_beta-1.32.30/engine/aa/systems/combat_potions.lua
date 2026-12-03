-- aa/systems/combat_potions.lua -- AA.CombatPotions: potions IN a fight.
--
-- Owner, 2026-10-15: "we should be using mana potions if mana is low, health
-- potions if health is low" and "rage potions will be for in combat, thistle
-- tea again for in combat, all used to enhance the rotations".
--
-- Out of combat, AA.Rest owns potions (potion -> bandage -> food -> sit). This
-- is the other half: while the character is in a fight,
--   * health <= combat_potions.hp_pct (35): a Healthstone first, else the
--     smallest healing potion that covers what is missing;
--   * mana <= combat_potions.mana_pct (20), mana users only: a mana gem first,
--     else the smallest mana potion that covers it;
--   * rage users: a rage potion at rage <= 20 when the target will live
--     another RAGE_TTD (10) seconds -- no point topping up for a corpse;
--   * energy users: Thistle Tea at energy <= 20 when the target will live
--     another ENERGY_TTD (6) seconds.
--
-- IT DOES NOT FIGHT THE ROTATION. Potions are off the global cooldown, so the
-- only thing to avoid is a cast or channel in progress (an item use would be
-- refused or break it): none is used while the player is casting, or when that
-- cannot be read. Same use path as AA.Rest (AA.Consumables:Use -> Unlock).
--
-- COOLDOWNS: heal, mana and rage potions share one on classic; Healthstones,
-- mana gems and Thistle Tea keep their own. Each candidate's own slot cooldown
-- is read STRICTLY (AA.Consumables._cooldown): unreadable is not ready.
--
-- A NIL IS A QUESTION. Unknown health, power, control, cast state, target TTD:
-- nothing is used. A potion wasted on a misread is gone; a potion not drunk on
-- a misread is still in the bag for the next reading.
--
-- Its own 4 Hz ticker, like AA.Rest's: the engine tick is the rotation's.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or Host.issecretvalue
    if f then return f(...) end
    return false
end
local LOG = "CombatPotions"

local CombatPotions = { _hist = {}, _usedAt = nil }

local TICK       = 0.25
local USE_GAP    = 1.5     -- s: after any use, the slot cooldown takes a moment to show
local RAGE_AT    = 20      -- rage (0-100) at or under which a rage potion is wanted
local ENERGY_AT  = 20      -- energy at or under which Thistle Tea is wanted
local RAGE_TTD   = 10      -- s the target must still have for a rage potion
local ENERGY_TTD = 6       -- s for Thistle Tea
local TTD_WINDOW = 6       -- s of target health kept for the TTD estimate
local RAGE_HP_MARGIN = 30  -- points over the healing line before a rage potion may take the cooldown
local CONFIRM_SECS = 2     -- s a use has to show (the item count drops) before it counts as not gone off
local RAGE_GAP_CAP   = 300 -- tenths of rage: size rage potions to at most this (a Rage Potion)
local HAVE_TTL   = 30      -- s: "what kinds are in the bags" is re-read at least this often

local POWER_MANA, POWER_RAGE, POWER_ENERGY = 0, 1, 3

local function num(v) return AA.UnwrapNum and AA.UnwrapNum(v) or tonumber(v) end
local function clock() return (Host.GetTime and Host.GetTime()) or 0 end

function CombatPotions._cfg()
    local function get(k, d)
        local v
        pcall(function() v = AA.Config:Get("combat_potions." .. k, d) end)
        if v == nil then return d end
        return v
    end
    return {
        enabled  = get("enabled", true) and true or false,
        hp_pct   = tonumber(get("hp_pct", 35)) or 35,
        mana_pct = tonumber(get("mana_pct", 20)) or 20,
    }
end

-- PURE. What to try, in order, as a list of { kinds, conjured, gapKey, why }.
-- `s` is the snapshot (see _snapshot); `c` the config. Empty when nothing is
-- wanted or anything it needs is unknown.
function CombatPotions.decide(s, c)
    local out = {}
    if not c.enabled then return out end
    -- Only in a fight, and only a fight we can see. Every gate is "== true" /
    -- "== false" on purpose: nil (unreadable) stops it.
    if s.combat ~= true then return out end
    if s.dead ~= false or s.mounted ~= false then return out end
    if s.control ~= true then return out end           -- stunned, feared, or unknown
    if s.casting ~= false then return out end          -- casting, channelling, or unknown
    if s.eating ~= false then return out end
    if type(s.hp) == "number" and s.hp <= c.hp_pct then
        -- A WARLOCK's Healthstone belongs to its rotation (wlc_use_healthstone
        -- and its own health band, aa/rotations/advanced/warlock/leveling/
        -- aa-classic); bought potions are still ours. An unreadable class
        -- leaves the stone alone too.
        if s.class ~= "WARLOCK" and s.class ~= nil then
            out[#out + 1] = { kinds = { heal_potion = true }, conjured = true, gap = s.hpGap,
                              why = ("health %d%%"):format(s.hp) }
        end
        out[#out + 1] = { kinds = { heal_potion = true }, conjured = false, gap = s.hpGap,
                          why = ("health %d%%"):format(s.hp) }
    end
    if s.hasMana == true and type(s.mana) == "number" and s.mana <= c.mana_pct then
        out[#out + 1] = { kinds = { mana_potion = true }, conjured = true, gap = s.manaGap,
                          why = ("mana %d%%"):format(s.mana) }
        out[#out + 1] = { kinds = { mana_potion = true }, conjured = false, gap = s.manaGap,
                          why = ("mana %d%%"):format(s.mana) }
    end
    -- A RAGE POTION SHARES THE POTION COOLDOWN WITH THE HEALING ONES (review,
    -- 2026-10-15): drunk at 40 % health it leaves nothing for the dip to 30 %.
    -- So only with health RAGE_HP_MARGIN over the healing line, or with no
    -- healing potion / Healthstone in the bags at all (s.haveHeal == false;
    -- unknown is "there may be one"). Sized to at most RAGE_GAP_CAP tenths, so
    -- a Rage Potion is drunk before a Mighty one.
    local healSafe = (type(s.hp) == "number" and s.hp >= c.hp_pct + RAGE_HP_MARGIN)
        or s.haveHeal == false
    if s.powerType == POWER_RAGE and type(s.rage) == "number" and s.rage <= RAGE_AT
        and type(s.ttd) == "number" and s.ttd >= RAGE_TTD and healSafe then
        -- Rage amounts are in TENTHS in the catalogue (300 = 30 rage).
        out[#out + 1] = { kinds = { rage_potion = true }, gap = math.min((100 - s.rage) * 10, RAGE_GAP_CAP),
                          why = ("rage %d, target lives ~%ds"):format(s.rage, s.ttd) }
    end
    if s.powerType == POWER_ENERGY and type(s.energy) == "number" and s.energy <= ENERGY_AT
        and type(s.ttd) == "number" and s.ttd >= ENERGY_TTD then
        out[#out + 1] = { kinds = { energy_potion = true }, gap = 100 - s.energy,
                          why = ("energy %d, target lives ~%ds"):format(s.energy, s.ttd) }
    end
    return out
end

-- TTD from a list of { t, hp% } samples, oldest first: Fleeing's own estimate
-- (aa/systems/fleeing.lua, Fleeing._ttd) -- nil when health is not falling.
function CombatPotions._ttd(samples)
    if AA.Fleeing and AA.Fleeing._ttd then return AA.Fleeing._ttd(samples) end
    if type(samples) ~= "table" or #samples < 2 then return nil end
    local a, b = samples[1], samples[#samples]
    local dt, dhp = b.t - a.t, a.hp - b.hp
    if dt <= 0.5 or dhp <= 0 then return nil end
    return b.hp / (dhp / dt)
end

-- The target's health history, by guid; returns its TTD or nil.
function CombatPotions:_targetTtd(now)
    local guid, hp
    pcall(function() guid = AA.Unwrap and AA.Unwrap(UnitGUID("target")) or UnitGUID("target") end)
    pcall(function() if AA.HpPct then hp = num(AA.HpPct("target")) end end)
    if type(guid) ~= "string" or type(hp) ~= "number" then
        self._hist = {}
        return nil
    end
    local h = self._hist
    if h.guid ~= guid then h = { guid = guid }; self._hist = h end
    h[#h + 1] = { t = now, hp = hp }
    while #h > 1 and (now - h[1].t) > TTD_WINDOW do table.remove(h, 1) end
    return CombatPotions._ttd(h)
end

-- A SECRET VALUE IS A QUESTION. In combat these reads may come back secret,
-- and comparing one THROWS -- so every comparison happens INSIDE the pcall,
-- after laundering (AA.Unwrap); a value still secret after that is nil.
local function isSecret(v)
    local f = issecretvalue
    return type(f) == "function" and f(v) and true or false
end

-- TRUE / FALSE / NIL for a client boolean read: a throw, a secret or a
-- non-boolean is nil.
function CombatPotions._tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local args, n = { ... }, select("#", ...)
    local ok, out = pcall(function()
        local v = fn(unpack(args, 1, n))
        if isSecret(v) and AA.Unwrap then v = AA.Unwrap(v) end
        if isSecret(v) then return nil end
        if v == true or v == false then return v end
        return nil
    end)
    if not ok then return nil end
    return out
end
local tri = CombatPotions._tri

-- Casting or channelling? FALSE only when both reads ANSWERED "nothing".
local function castRead(f, ...)
    local name = f(...)
    if isSecret(name) and AA.Unwrap then name = AA.Unwrap(name) end
    if isSecret(name) then error("secret", 0) end
    return name ~= nil
end
function CombatPotions._casting()
    local any = false
    for _, fn in ipairs({ UnitCastingInfo, UnitChannelInfo }) do
        if type(fn) ~= "function" then return nil end
        local ok, busy = pcall(castRead, fn, "player")
        if not ok and type(Host.Unlock) == "function" then ok, busy = pcall(castRead, Host.Unlock, fn, "player") end
        if not ok then return nil end
        if busy then any = true end
    end
    return any
end
local castingNow = CombatPotions._casting

function CombatPotions._inCombat()
    return tri(UnitAffectingCombat, "player")
end

function CombatPotions._snapshot(now)
    local s = {}
    s.combat = CombatPotions._inCombat()
    if s.combat ~= true then return s end
    s.dead = tri(UnitIsDeadOrGhost, "player")
    s.mounted = tri(IsMounted)
    s.control = tri(Host.HasFullControl)
    s.casting = castingNow()
    -- Eating or drinking: only a meal buff that READS up blocks a potion in
    -- a fight -- a health line crossed is no time to wait on a question.
    s.eating = false
    pcall(function()
        if AA.Rest and AA.Rest.MealAuraUp then s.eating = AA.Rest:MealAuraUp(now) == true end
    end)
    pcall(function()
        local _, cls = UnitClass("player")
        if isSecret(cls) and AA.Unwrap then cls = AA.Unwrap(cls) end
        if type(cls) == "string" then s.class = cls end
    end)
    pcall(function()
        local cur, max = num(UnitHealth("player")), num(UnitHealthMax("player"))
        if type(cur) == "number" and type(max) == "number" and max > 0 then
            s.hp, s.hpGap = cur / max * 100, max - cur
        end
    end)
    pcall(function()
        local cur, max = num(UnitPower("player", POWER_MANA)), num(UnitPowerMax("player", POWER_MANA))
        if type(max) == "number" then s.hasMana = max > 0 end
        if s.hasMana and type(cur) == "number" then s.mana, s.manaGap = cur / max * 100, max - cur end
    end)
    pcall(function() s.powerType = num(UnitPowerType("player")) end)
    if s.powerType == POWER_RAGE then
        pcall(function() s.rage = num(UnitPower("player", POWER_RAGE)) end)
    elseif s.powerType == POWER_ENERGY then
        pcall(function() s.energy = num(UnitPower("player", POWER_ENERGY)) end)
    end
    return s
end

-- WHAT KINDS ARE IN THE BAGS AT ALL (cooldowns aside), keyed "kind" and
-- "kind:c" / "kind:n" for conjured or not. Rebuilt when the bags change
-- (BAG_UPDATE_DELAYED, see Init) or HAVE_TTL has passed -- so a character with
-- no potions does not walk its bags four times a second.
function CombatPotions:_haveKinds(now)
    local h = self._have
    if h and not self._bagsDirty and (now - (self._haveAt or -1e9)) < HAVE_TTL then return h end
    local C = AA.Consumables
    if not (C and C._bags and C.Entry) then return nil end
    local okB, bags = pcall(C._bags)
    if not okB or type(bags) ~= "table" then return nil end
    h = {}
    for _, b in ipairs(bags) do
        local okE, row = pcall(C.Entry, C, b.itemID)
        if okE and type(row) == "table" and type(row.kind) == "string" then
            h[row.kind] = true
            h[row.kind .. (row.conjured and ":c" or ":n")] = true
        end
    end
    self._have, self._haveAt, self._bagsDirty = h, now, false
    return h
end

local function wantKey(w)
    local k = next(w.kinds)
    if w.conjured == true then return k .. ":c" end
    if w.conjured == false then return k .. ":n" end
    return k
end

-- Try the wants in order; use the first that has an item ready. TRUE if used.
-- ONE bag scan for all of them, and none at all when no wanted kind is held.
function CombatPotions:_act(wants, now, have)
    local C = AA.Consumables
    if not (C and C.Candidates and C.PickFit and C.Use) then return false end
    local live = {}
    for i = 1, #wants do
        if not (type(have) == "table" and not have[wantKey(wants[i])]) then live[#live + 1] = wants[i] end
    end
    if #live == 0 then return false end
    local bags
    if C._bags then
        local okB, b = pcall(C._bags)
        if okB and type(b) == "table" then bags = b end
    end
    for i = 1, #live do
        local w = live[i]
        local okL, list = pcall(C.Candidates, C, w.kinds, { conjured = w.conjured }, bags)
        local pick = okL and C.PickFit(list, w.gap) or nil
        local before = pick and CombatPotions._count(pick.itemID)
        if pick and C:Use(pick.bag, pick.slot) then
            self._usedAt = now
            local name = tostring(pick.row and pick.row.name or pick.itemID)
            AA.Log:Info(LOG, "using %s (%s)", name, w.why)
            if type(before) == "number" then
                self._pending = { id = pick.itemID, at = now, count = before, name = name }
            end
            return true
        end
    end
    return false
end

-- How many of an item the bags hold; nil when it will not read.
function CombatPotions._count(id)
    local n
    pcall(function()
        local fn = C_Item and C_Item.GetItemCount
        if type(fn) ~= "function" then return end
        local v = fn(id)
        if isSecret(v) and AA.UnwrapNum then v = AA.UnwrapNum(v) end
        if type(v) == "number" then n = v end
    end)
    return n
end

-- Seconds of GLOBAL cooldown left: the reading AA.ConsumableUpkeep makes (its
-- GCD probe, through Unlock). nil = cannot tell.
function CombatPotions._gcdLeft()
    local v
    pcall(function()
        local io = AA.ConsumableUpkeep and AA.ConsumableUpkeep.io
        if io and io.gcdLeft then v = io.gcdLeft() end
    end)
    return v
end

-- A USE COUNTS WHEN THE COUNT DROPS. LIVE Forever 2026-12-01: Pala died at 5%
-- after three "using Lesser Healing Potion" lines with all 5 still in the bags
-- (the uses fell inside the paladin's GCD). Unconfirmed after CONFIRM_SECS ->
-- "did not go off", and the use gap is lifted so the next tick may try again.
function CombatPotions:_confirm(now)
    local p = self._pending
    if not p then return end
    local n = CombatPotions._count(p.id)
    if type(n) == "number" and n < p.count then
        self._pending = nil
        AA.Log:Info(LOG, "used %s", p.name)
    elseif now - p.at >= CONFIRM_SECS then
        self._pending = nil
        self._usedAt = nil
        AA.Log:Info(LOG, "%s did not go off (count unchanged)", p.name)
    end
end

function CombatPotions:_tick(now)
    if AA.running ~= true then self._hist = {}; self._pending = nil; return end
    self:_confirm(now)
    -- PvP defensives and Healthstones belong to the rotation's timing.
    if AA.InPvpInstance and AA.InPvpInstance() then self._hist = {}; return end
    local c = CombatPotions._cfg()
    if not c.enabled then return end
    -- OUT OF A FIGHT NOTHING ELSE IS READ (AA.Rest owns that time).
    local s = CombatPotions._snapshot(now)
    if s.combat ~= true then self._hist = {}; return end
    -- The target is sampled every tick in a fight so its TTD is ready when
    -- the power runs low.
    s.ttd = self:_targetTtd(now)
    if self._usedAt and (now - self._usedAt) < USE_GAP then return end
    if self._pending then return end                 -- the last use is not settled yet
    -- Inside the GCD an item use fails on Forever; unreadable proceeds (a
    -- health line crossed is no time to wait on a question).
    local gcd = CombatPotions._gcdLeft()
    if type(gcd) == "number" and gcd > 0 then return end
    local have = self:_haveKinds(now)
    if type(have) == "table" then s.haveHeal = have.heal_potion and true or false end
    local wants = CombatPotions.decide(s, c)
    if #wants > 0 then self:_act(wants, now, have) end
end

function CombatPotions:Init()
    if self._ticker or not (C_Timer and C_Timer.NewTicker) then return end
    pcall(function()
        local f = CreateFrame("Frame")
        f:RegisterEvent("BAG_UPDATE_DELAYED")
        f:SetScript("OnEvent", function() CombatPotions._bagsDirty = true end)
        CombatPotions._bagFrame = f
    end)
    self._ticker = C_Timer.NewTicker(TICK, function()
        local ok, err = pcall(function() CombatPotions:_tick(GetTime()) end)
        if not ok then AA.Log:Error(LOG, "tick error: %s", tostring(err)) end
    end)
end

AA.CombatPotions = CombatPotions
return CombatPotions
