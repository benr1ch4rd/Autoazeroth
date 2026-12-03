-- aa/systems/rest_heal.lua -- AA.RestHeal: heal with spells (and the troll racial) inside a rest.
--
-- Owner, 2026-11-10: "a setting to burn mana to heal up to the 'rest until HP%' value, THEN
-- drink -- it saves gold on food", and "Troll racial Rapid Regeneration (a stand-still cast)".
-- Classic flavours only (classic_beta = WoW: Forever); retail never reaches this file's
-- actions (RestHeal.io.classic() gates Step).
--
-- Called from AA.Rest:_consume, FIRST in the tick (before potions, bandages and food), and only
-- when nothing is being eaten, drunk or bandaged. Step returns TRUE when it spent the tick (so
-- Rest neither eats nor sits) and FALSE to let today's meal logic run unchanged.
--
--   1. Rapid Regeneration (troll): hp at least RR_MIN_GAP points under rest-until, known, off
--      cooldown. Instant; heals 50% over ~6 s and ANY movement, action or damage cancels it, so
--      Rest holds still for RR_HOLD seconds. It is an aura-like effect, not a cast bar: the
--      cast is checked at RR_VERIFY seconds by the aura (Rest._aura, tri-state) OR a cooldown
--      that has started. Neither readable = a question: hold anyway. Both read and negative =
--      a failure; two failures end the racial for the rest episode.
--   2. Spell heals ("Heal with spells before eating or drinking", default OFF): the class's
--      first KNOWN candidate (spellbook-confirmed by AA.ClassicSpells:Id, ranks from
--      aa/data/classic_beta/class_spells.lua) is cast at the player while mana (client-read) is
--      at or over the floor and health is under rest-until. Over the floor no more, the normal
--      meal logic runs: mana is low, so DRINK; food only if health is still short.
--
-- The class rotations stay out meanwhile: Spell:Cast refuses while AA.Rest is resting (the
-- 'WHEN EATING, DON'T CAST' gate, aa/classic/framework.lua); these casts opt out of it with
-- { whileResting = true }. A cast in flight (AA.CastHold) is never cancelled or doubled.
--
-- A nil is a question: unreadable health or mana is today's behaviour, never 'cast anyway'.
local Host, AA = ...
local LOG = "Rest"

local RestHeal = {}

-- Ordered best-first for a character standing still out of combat (mana per hit point first;
-- the HoTs last, only when nothing direct is known). NAMES, not ids: AA.ClassicSpells:Id picks
-- the best rank the spellbook confirms, from class_spells.lua. Paladin and Holy Light match
-- the bundle's efficientHeal (aa-classic/actor.lua).
RestHeal.CANDIDATES = {
    PALADIN = { "Holy Light", "Flash of Light" },
    DRUID   = { "Healing Touch", "Regrowth", "Rejuvenation" },
    SHAMAN  = { "Healing Wave", "Lesser Healing Wave" },
    PRIEST  = { "Heal", "Lesser Heal", "Flash Heal", "Renew" },
}
-- Heal-over-time: not recast while the last one is still ticking.
RestHeal.HOT = { Rejuvenation = true, Renew = true }
RestHeal.RACIAL_ID = 1260270          -- "Rapid Regeneration" (aa/data/classic_beta/spell_data.lua)

local HOT_GAP        = 12     -- s: no HoT recast sooner than this
local SETTLE         = 0.8    -- s: an issued cast is judged this long after it went out
local MAX_FAILS      = 3      -- refused / no-effect casts before spell healing is off for the rest
local MAX_CASTS      = 12     -- casts per rest episode
local MAX_SECS       = 75     -- s of spell healing per rest episode
local RR_MIN_GAP     = 25     -- points under rest-until before the racial is worth its 6 s
local RR_HOLD        = 6.5    -- s: 6 s effect plus slack
local RR_VERIFY      = 1.5    -- s: the buff must show by then
local RR_RETRY_GAP   = 10     -- s: between racial attempts
local RR_MAX_FAILS   = 2
local GCD_SLACK      = 2.0    -- a cooldown over this is the spell's own, not the global one

-- === THE SEAMS (tests replace these; the defaults read the live client) ==================
local function num(v) return AA.UnwrapNum and AA.UnwrapNum(v) or tonumber(v) end

local spells = {}
local function spellObj(key, opts)
    local C = AA.Classic
    if not (C and C.Spell) then return nil end
    local sp = spells[key]
    if not sp then sp = C.Spell(key, opts); spells[key] = sp end
    return sp
end

RestHeal.io = {
    classic = function()
        local ok, v = pcall(function() return AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
        return ok and v == true
    end,
    class = function()
        local tok
        pcall(function()
            local _, t = UnitClass("player")
            tok = AA.Unwrap and AA.Unwrap(t) or t
        end)
        return type(tok) == "string" and tok:upper() or nil
    end,
    race = function()
        local tok
        pcall(function()
            local _, t = UnitRace("player")
            tok = AA.Unwrap and AA.Unwrap(t) or t
        end)
        return type(tok) == "string" and tok or nil
    end,
    id = function(name)
        local CS = AA.ClassicSpells
        if not (CS and CS.Id) then return nil end
        local ok, id = pcall(CS.Id, CS, name)
        return ok and id or nil
    end,
    cast = function(name)
        local sp = spellObj(name, { whileResting = true })
        local C = AA.Classic
        if not (sp and C and C.player) then return false end
        local ok, r = pcall(sp.Cast, sp, C.player)
        return ok and r == true
    end,
    castId = function(id)
        local sp = spellObj(id, { whileResting = true })
        local C = AA.Classic
        if not (sp and C and C.player) then return false end
        local ok, r = pcall(sp.Cast, sp, C.player)
        return ok and r == true
    end,
    known = function(id)
        local CS = AA.ClassicSpells
        if CS and CS.Known then
            local ok, k = pcall(CS.Known, CS, id)
            if ok then return k == true end
        end
        return false
    end,
    -- Seconds left on the spell's cooldown; NIL when it does not read (never 0 for "unknown").
    cooldown = function(id)
        local left
        local ok = pcall(function()
            local info = C_Spell.GetSpellCooldown(id)
            if type(info) ~= "table" then return end
            local start, dur = num(info.startTime), num(info.duration)
            if type(start) ~= "number" or type(dur) ~= "number" then return end
            if dur <= 0 or start <= 0 then left = 0; return end
            left = math.max(0, (start + dur) - GetTime())
        end)
        return ok and left or nil
    end,
    inFlight = function()
        if type(AA.CastHold) ~= "function" then return false end
        local ok, v = pcall(AA.CastHold)
        return ok and v == true
    end,
    -- Is there a corpse Cannibalize can use? "yes" (a dead humanoid/undead within CANN_RANGE),
    -- "no" (the dead list read and none qualifies -- every unit near was DEFINITELY another
    -- type), or nil (a question: the list or a type did not read). The corpse's age (the
    -- ~2 min window) is not readable, so the cast's own acceptance is the final check.
    corpse = function()
        local OM = AA.ObjectManager
        if not (OM and OM.Dead) then return nil end
        local ok, list = pcall(function() return OM:Dead() end)
        if not ok or type(list) ~= "table" then return nil end
        return RestHeal.CorpseVerdict(list, function(u)
            local ctype
            local guid = AA.Unwrap and AA.Unwrap(u.guid) or u.guid
            local ptr = AA.Unwrap and AA.Unwrap(u.pointer) or u.pointer
            if OM.WithToken and ptr and type(guid) == "string" then
                pcall(OM.WithToken, OM, ptr, guid, function(tok)
                    pcall(function()
                        local ct = UnitCreatureType(tok)
                        ct = AA.Unwrap and AA.Unwrap(ct) or ct
                        if type(ct) == "string" and ct ~= "" then
                            ctype = (AA.CanonCreatureType and AA.CanonCreatureType(ct)) or ct   -- localised (#92)
                        end
                    end)
                    return true
                end)
            end
            return ctype
        end)
    end,
}

RestHeal.CANN_ID    = 20577    -- Cannibalize (Undead racial; the effect aura is 20578)
RestHeal.CANN_RANGE = 5        -- yd: the corpse must be this near
local CANN_HOLD     = 10.5     -- s: a 10 s channel plus slack
local CANN_VERIFY   = 1.5      -- s: the cooldown must have started by then
local CANN_MAX_FAILS = 2       -- refused / no-effect casts before it is off for the rest
local CANN_TYPES    = { Humanoid = true, Undead = true }

-- PURE. list = dead object-manager entries (.distance), ctypeOf(u) -> creature-type string or
-- nil. "yes" when one within range is Humanoid/Undead; nil when one within range (or one whose
-- distance does not read) could still qualify because its type does not read; else "no".
function RestHeal.CorpseVerdict(list, ctypeOf)
    local unsure = false
    for i = 1, #list do
        local u = list[i]
        local d
        pcall(function() d = AA.Unwrap and AA.Unwrap(u.distance) or u.distance end)
        if type(d) ~= "number" then
            unsure = true
        elseif d <= RestHeal.CANN_RANGE then
            local ct = ctypeOf(u)
            if CANN_TYPES[ct] then return "yes" end
            if ct == nil then unsure = true end
        end
    end
    if unsure then return nil end
    return "no"
end

-- === PURE ================================================================================

-- The class's first candidate that `idOf(name)` resolves (spellbook-known), skipping HoTs cast
-- under HOT_GAP seconds ago. Returns name, id; or nil, "hot" when only such a HoT was left;
-- or nil when nothing resolves. `hotAt` = { [name] = time of last cast }.
function RestHeal.Pick(class, idOf, now, hotAt)
    local list = class and RestHeal.CANDIDATES[class]
    if not list then return nil end
    local waiting = false
    for _, name in ipairs(list) do
        local id = idOf(name)
        if type(id) == "number" then
            if RestHeal.HOT[name] and hotAt and hotAt[name] and (now - hotAt[name]) < HOT_GAP then
                waiting = true
            else
                return name, id
            end
        end
    end
    if waiting then return nil, "hot" end
    return nil
end

-- One line per episode per reason (and again when the words change).
local function once(ep, key, level, text)
    ep.said = ep.said or {}
    if ep.said[key] == text then return end
    ep.said[key] = text
    if level == "info" then AA.Log:Info(LOG, "%s", text) else AA.Log:Debug(LOG, "%s", text) end
end

-- === ONE TICK INSIDE A REST ===============================================================
-- Rest = AA.Rest (episode state lives in Rest._heal, cleared by Rest:_start).
-- needHp: decide() said health is short. mealOn: food, drink or a bandage is under way.
--
-- CANNIBALIZE (Undead racial, owner-requested option "rest.cannibalize", default OFF): used
-- INSTEAD of resting/eating/drinking when health or mana is under its rest threshold and a
-- humanoid/undead corpse is within CANN_RANGE. Never stalls: anything that is not a clear go
-- (not Undead, unknown, on cooldown, moving, no corpse, a refused cast) returns FALSE the same
-- tick and the normal rest runs. TRUE = holding still for the channel.
function RestHeal.Cannibalize(Rest, s, c, needHp, needMana, mealOn, now)
    local io = RestHeal.io
    local ep = Rest._cann
    if not ep then ep = { fails = 0, said = {} }; Rest._cann = ep end
    -- Failures decay: a refusal two minutes old (the corpse window) says nothing about now.
    if ep.fails > 0 and ep.failAt and (now - ep.failAt) > 120 then ep.fails = 0 end
    -- A channel under way: hold still (any move or damage cancels it; the rest then simply
    -- carries on). Keeps the "nothing gained" watchdog from running out on the hold.
    if ep.holdUntil then
        if now < ep.holdUntil and not s.moving then
            if Rest._gain then Rest._gain.at = now end
            if not ep.checked and (now - ep.castAt) >= CANN_VERIFY then
                ep.checked = true
                local cd = io.cooldown(RestHeal.CANN_ID)
                -- Started cooldown = it took. A cooldown that reads and is still ~0 = it did not.
                -- Unreadable: a question, hold anyway.
                if type(cd) == "number" and cd <= GCD_SLACK then
                    ep.fails, ep.failAt = ep.fails + 1, now
                    ep.holdUntil = nil
                    once(ep, "fail", "info", ("rest: Cannibalize did not take (no cooldown) -- %d of %d tries; "
                        .. "carrying on with the normal rest"):format(ep.fails, CANN_MAX_FAILS))
                    return false
                end
            end
            return true
        end
        ep.holdUntil = nil
        return false
    end
    if mealOn or ep.fails >= CANN_MAX_FAILS then return false end
    if io.race() ~= "Scourge" then return false end
    if s.moving or s.mounted or s.combat then return false end
    local lowHp = needHp and type(s.hp) == "number" and s.hp < c.hp_below
    local lowMana = needMana and s.hasMana and type(s.mana) == "number" and s.mana < c.mana_below
    if not (lowHp or lowMana) then return false end
    if ep.tryAt and (now - ep.tryAt) < 3 then return false end   -- not every tick
    if not io.known(RestHeal.CANN_ID) then return false end
    local cd = io.cooldown(RestHeal.CANN_ID)
    if type(cd) == "number" and cd > 0 then
        once(ep, "cd", "debug", ("rest: Cannibalize on cooldown (%.0fs)"):format(cd))
        return false
    end
    if io.inFlight() then return false end
    local corpse = io.corpse()
    if corpse == "no" then
        once(ep, "nocorpse", "debug", "rest: Cannibalize skipped, no humanoid/undead corpse within range")
        return false
    end
    ep.tryAt = now
    if io.castId(RestHeal.CANN_ID) then
        ep.castAt, ep.holdUntil, ep.checked = now, now + CANN_HOLD, false
        Rest._sat = false
        once(ep, "use", "info", ("rest: Cannibalize (health %s%%, mana %s%%), holding still instead of resting"):format(
            tostring(type(s.hp) == "number" and math.floor(s.hp) or "?"),
            tostring(type(s.mana) == "number" and math.floor(s.mana) or "?")))
        return true
    end
    ep.fails, ep.failAt = ep.fails + 1, now
    once(ep, "refused", "info", ("rest: Cannibalize was refused (%d of %d); carrying on with the normal rest"):format(
        ep.fails, CANN_MAX_FAILS))
    return false
end

function RestHeal.Step(Rest, s, c, needHp, mealOn, now, needMana)
    local io = RestHeal.io
    if not io.classic() then return false end
    if c.cannibalize and RestHeal.Cannibalize(Rest, s, c, needHp, needMana, mealOn, now) then return true end
    -- Nothing here is wanted: today's behaviour, not even the cast-in-flight wait below.
    if not c.heal_spells and not (c.racial ~= false and io.race() == "Troll") then return false end
    local ep = Rest._heal
    if not ep then ep = { casts = 0, fails = 0, rrFails = 0, hotAt = {}, said = {} }; Rest._heal = ep end

    -- 1a. A racial under way: hold still, whatever else is wanted.
    local rr = ep.rr
    if rr and rr.holdUntil then
        if now < rr.holdUntil then
            local up = Rest._aura(RestHeal.RACIAL_ID)
            if up == true then rr.sawAura = true end
            -- It is working: the watchdog ("nothing gained") must not run out on a 6 s hold.
            if Rest._gain then Rest._gain.at = now end
            if (now - rr.castAt) < RR_VERIFY then return true end
            if not rr.checked then
                rr.checked = true
                local cd = io.cooldown(RestHeal.RACIAL_ID)
                local took = (up == true) or (type(cd) == "number" and cd > GCD_SLACK)
                local unknown = (up == nil and cd == nil)
                if not (took or unknown) then
                    ep.rrFails = ep.rrFails + 1
                    rr.holdUntil = nil
                    once(ep, "rr_fail", "info", ("rest: Rapid Regeneration did not take (no buff, no cooldown) -- "
                        .. "%d of %d tries; carrying on with the normal rest"):format(ep.rrFails, RR_MAX_FAILS))
                end
            elseif rr.sawAura and up == false then
                rr.holdUntil = nil          -- the buff ended (a cancel, or it ran its course)
            end
            if rr.holdUntil then return true end
        else
            rr.holdUntil = nil
        end
    end

    if mealOn then return false end

    -- A spell heal in flight / just issued: judge it, or wait for it.
    local p = ep.pend
    if p then
        if io.inFlight() then p.seen = true; return true end
        if (now - p.at) < SETTLE then return true end
        ep.pend = nil
        local manaDrop = type(s.mana) == "number" and type(p.mana) == "number" and (p.mana - s.mana) >= 0.5
        local hpUp = type(s.hp) == "number" and type(p.hp) == "number" and s.hp > p.hp
        if not (p.seen or manaDrop or hpUp) and type(s.mana) == "number" then
            ep.fails = ep.fails + 1
            if ep.fails >= MAX_FAILS then
                ep.healOff = true
                once(ep, "off", "info", ("rest: spell healing off for this rest: %s did not go off %d times"):format(p.name, ep.fails))
                return false
            end
        end
    elseif io.inFlight() then
        return true                          -- somebody else's cast: never cancelled, never doubled
    end

    if not needHp or type(s.hp) ~= "number" or s.moving then
        if needHp and s.moving then return true end
        return false
    end

    -- 1b. Rapid Regeneration.
    if c.racial ~= false and ep.rrFails < RR_MAX_FAILS and io.race() == "Troll"
        and s.hp <= (c["until"] - RR_MIN_GAP)
        and not (rr and (now - rr.castAt) < RR_RETRY_GAP) and io.known(RestHeal.RACIAL_ID) then
        local cd = io.cooldown(RestHeal.RACIAL_ID)
        if type(cd) == "number" and cd > 0 then
            once(ep, "rr_cd", "debug", ("rest: Rapid Regeneration on cooldown (%.0fs)"):format(cd))
        elseif io.castId(RestHeal.RACIAL_ID) then
            ep.rr = { castAt = now, holdUntil = now + RR_HOLD }
            Rest._sat = false
            once(ep, "rr_use", "info", ("rest: Rapid Regeneration (health %d%% of %d%%), holding still"):format(
                math.floor(s.hp), c["until"]))
            return true
        else
            ep.rrFails = ep.rrFails + 1
            ep.rr = { castAt = now }
            once(ep, "rr_refused", "info", "rest: Rapid Regeneration was refused; carrying on with the normal rest")
        end
    end

    -- 2. Spell heals.
    if not c.heal_spells or ep.healOff then return false end
    if s.hp >= c["until"] then return false end
    if not (s.hasMana and type(s.mana) == "number") then
        once(ep, "mana?", "debug", "rest: spell heal skipped, mana does not read")
        return false
    end
    local floor = tonumber(c.heal_floor) or 40
    if s.mana < floor then
        once(ep, "floor", "debug", ("rest: spell heal skipped, mana %d%% is under the floor %d%%"):format(
            math.floor(s.mana), floor))
        return false
    end
    ep.t0 = ep.t0 or now
    if ep.casts >= MAX_CASTS or (now - ep.t0) > MAX_SECS then
        ep.healOff = true
        once(ep, "bound", "info", "rest: spell healing off for this rest: the cast/time limit was reached")
        return false
    end
    local class = io.class()
    local name, id = RestHeal.Pick(class, io.id, now, ep.hotAt)
    if not name then
        if id == "hot" then return true end
        once(ep, "none", "debug", ("rest: spell heal skipped, no known healing spell for %s"):format(tostring(class)))
        return false
    end
    if io.cast(name) then
        ep.casts = ep.casts + 1
        ep.pend = { at = now, mana = s.mana, hp = s.hp, seen = false, name = name }
        if RestHeal.HOT[name] then ep.hotAt[name] = now end
        Rest._sat = false                   -- a cast stands the character up; sit again when idle
        -- Info once per episode (the mana figure changes, so it is not once() on the text).
        if not ep.said.use then
            once(ep, "use", "info", ("rest: healing with %s (mana %d%% >= floor %d%%) instead of eating"):format(
                name, math.floor(s.mana), floor))
        end
        return true
    end
    ep.fails = ep.fails + 1
    if ep.fails >= MAX_FAILS then
        ep.healOff = true
        once(ep, "off", "info", ("rest: spell healing off for this rest: %s was refused %d times"):format(name, ep.fails))
        return false
    end
    return true
end

AA.RestHeal = RestHeal
return RestHeal
