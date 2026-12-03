-- Priest Shadow (Forever) -- actor.lua
--
-- A single-target and cleave damage rotation for WoW: Forever (classic_beta,
-- 1.60.1, level cap 60), written against AA.Classic (aa/classic/framework.lua).
--
-- === WHAT THE GUIDE SAID, AND WHERE IT IS IN HERE ========================
--
-- Method WoW Forever Shadow Priest, Rotation & Playstyle (patch 1.60.1, updated
-- 4 Nov 2026), read 2026-11-16. Its single-target priority, in its own order:
--
--   1. Mind Blast (pre-cast)                       step "damage": opener
--   2. Shadow Word: Pain (duration under 3 s)      spr_swp / spr_swp_refresh
--   3. Devouring Plague                            spr_devouring_plague
--   4. Mind Blast                                  spr_mind_blast
--   5. Shadow Word: Death                          spr_shadow_word_death
--   6. Mind Flay                                   spr_mind_flay
--
-- plus "if a monster will die before getting most of the value out of a dot,
-- prio Mind Blast, Death and Mind Flay" (worthDotting: target health and time to
-- die), Vampiric Embrace "whenever the healing is relevant, ideally after dots
-- are applied and Mind Blast / Death are on cooldown" (it is cast after step 5),
-- and Power Word: Shield without dropping Shadowform ("survive" step). Cleave:
-- Shadow Word: Pain on as many targets as possible (spr_multidot, OFF), Devouring
-- Plague on the target that dies soonest (NOT implemented, see below).
--
-- What the guide asks for and this file does NOT do, and why:
--
--   * "Devouring Plague on the soonest-dying target". Choosing it needs every
--     enemy's time to die; the framework only offers an estimate for the current
--     target. Devouring Plague therefore goes on the current target.
--   * "Fear Ward on main tanks or a shaman". There is no tank model here; the
--     only safe target is yourself (spr_fear_ward, OFF).
--   * Shadow Protection on others "who might take shadow damage": group buffing
--     handles it by switch (spr_shadow_prot), not by fight knowledge.
--
-- === SHADOWFORM ==========================================================
--
-- Shadowform (a talent, level 40 in Method's levelling plan) is a toggle. It is
-- kept up by the "shadowform" step, which needs the form bar AND the aura to
-- agree it is off, and never casts twice inside six seconds (see the comment at
-- shadowformState). While it is up, heals are refused: the self-heal branch only
-- runs when the form bar definitely says it is DOWN.
--
-- === MANA AND THE WAND ===================================================
--
-- Method's levelling guide makes the wand the damage until Shadowform. Here the
-- wand starts whenever Mind Flay is not trained, mana is under spr_wand_mana, or
-- under the spend floor, and starting it never ends the tick (Shoot has no
-- global cooldown). Instants still fire on low mana; the channel does not.
--
-- === SINGLE-SOURCED / UNVERIFIED =========================================
--
--   * Shadow Word: Death's self-damage rules on this build are not documented in
--     this repo; spr_swd_min_hp keeps it from firing at low health.
--   * Vampiric Embrace is treated as a debuff on the target (classic). Unverified
--     for this build; the presence check counts an unreadable aura as present.
--   * That Shadowform appears on the form bar (GetShapeshiftFormInfo) is
--     unverified; when it does not, the aura check alone decides and an
--     unreadable aura means it is never recast.
--   * The multi-dot target switch re-selects the first target through
--     protected.TargetLastTarget, which has not been called live.
--
-- UNTESTED IN GAME. Offline: gates, the Lua 5.1 compile, and a stub-world
-- mock run of the priority list.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Shadow Priest (Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- This bundle reads through framework functions added in classic_beta 1.14
-- (C.ShouldInterrupt, C.GroupSize, C.EquippedItem ...). Refusing to load says so
-- once, in the log, instead of throwing inside the tick on every pass.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.EquippedItem) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Shadow Priest (Forever) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- Spec is a STUB on Classic: 1.60 has no specialisations at all, so every
-- classic actor registers spec 1 and is told apart by its bundle.
local CLASSIC_SPEC = 1

-- === SETTINGS ===========================================================
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read captures the default
-- for the life of the session and the user's control then silently does nothing.
-- Same typed helpers as the other classic bundles, so tools/check_bijection.py
-- recognises them (it looks for `local function f(key, ...)` whose body indexes
-- the settings table with `key`).
local function setting(key, fallback)
    local value = ns.settings and ns.settings[key]
    if value == nil then return fallback end
    return value
end
local function number(key, fallback)
    return tonumber(setting(key, fallback)) or fallback
end
local function enabled(key)
    return setting(key, true) and true or false
end
-- The controls that ship OFF. Absent must mean the SHIPPED default, not true.
-- KEEP IN STEP WITH gui.lua.
local function enabledOff(key)
    return setting(key, false) and true or false
end

local function now() return (GetTime and GetTime()) or 0 end

-- === "CANNOT TELL" MUST NEVER MEAN "NOT THERE" ==========================
--
-- Spell:BuffRemains answers nil for "no rank of this is present anywhere", a
-- number for a clock we could read and 0 for "up, but no clock". Presence is
-- decided first and the timer only after, because reading the timer first turns
-- an unreadable aura into a re-cast every tick.
local UNKNOWN_DURATION = 900

-- Mana floors FAIL OPEN: a refused power read arrives as the same 0 as an empty
-- bar (Unit.power launders both), and reading it as empty would stop every
-- spell at once and present as a rotation that does nothing.
local function manaAbove(floor)
    local m, max = player.mana, player.powerMax
    if type(m) ~= "number" or type(max) ~= "number" or max <= 0 then
        return true
    end
    return m >= floor
end

-- Health as a percentage, or nil when it cannot be read. Unit.hp answers 0 for
-- an unreadable bar, so hpMax decides whether the 0 is real.
local function hpOf(u)
    local ok, v = pcall(function()
        if not (u.hpMax > 0) then return nil end
        return u.hp
    end)
    if ok and type(v) == "number" then return v end
    return nil
end

-- Is a damage-over-time (or any one-per-target debuff) due on `unit`? Counts
-- EVERY rank of the spell, so another priest's higher rank is not "missing".
local function dotNeeded(spell, unit, refresh)
    if not spell or not spell.BuffRemains then return false end
    if not spell:Id() then return false end            -- not trained
    local left = spell:BuffRemains(unit or target)
    if left == nil then return true end                -- confirmed absent
    if type(left) ~= "number" then return false end
    if left <= 0 then return false end                 -- present, no clock
    if left >= UNKNOWN_DURATION then return false end
    return left < (refresh or 1.5)
end

-- A buff missing on `unit` (default: us), counting any rank and the raid
-- version of the same slot passed as `extra`.
local function buffMissing(spell, extra, unit)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(unit or player, extra)
end

-- === THROTTLES ==========================================================
--
-- Cast() only pcalls CastSpellByID, so "issued" is not "accepted". Anything the
-- server can refuse AFTER issue (no reagent, a rune not engraved, an effect this
-- client build does not give the spell) is therefore rate-limited by key, so a
-- refused cast costs one attempt per gap rather than starving the whole list.
local lastTry = {}
local function due(tag, gap)
    local t = now()
    local at = lastTry[tag]
    if at and (t - at) < gap then return false end
    return true
end
local function stamp(tag) lastTry[tag] = now() end

-- === THE WAND ===========================================================
--
-- Shoot is in the spellbook whether or not a wand is equipped. Only a ranged
-- slot read as positively EMPTY answers no; an unreadable slot is a question.
local function wandEquipped()
    local readable, id = C.EquippedItem(C.SLOT.RANGED)
    if readable == false then return true end
    return id ~= nil
end

-- AN AUTO-REPEAT: re-issuing Shoot every tick would CANCEL it.
local function startWand()
    if not S.shoot:Known() or not wandEquipped() then return false end
    if player.channeling or player.casting then return false end
    if S.shoot:AutoRepeating() == true then return false end
    return S.shoot:Cast(target)
end

-- === THE FIGHT ==========================================================
local function haveFoe()
    return (target.exists and target.enemy and not target.dead) and true or false
end

local function groupSize()
    return C.GroupSize() or 0
end
local function inGroup() return groupSize() > 1 end

-- An enemy whose distance cannot be read is NOT counted, so this can only ever
-- under-count and never invent a mob that triggers an area spell into nothing.
local function enemiesWithin(range)
    local ok, n = pcall(function() return C.enemies:Count(range) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- Open on a target we are closing on: out of combat a live hostile inside this
-- range skips the housekeeping and falls to the damage list. A distance that
-- will not read (nil, or 999) is not "close".
local function closingOnFoe(range)
    if not haveFoe() then return false end
    local d = target.distance
    -- ISSUE 84: the object manager's distance (by guid) can miss and read 999 for a
    -- live target; then measure from the two positions (token pointer, reaches off).
    -- A real reading is never overruled, and an unmeasurable one is still 999.
    if not (type(d) == "number" and d < 999) then
        local ok, d2 = pcall(function() return target.distanceTo(player) end)
        d = ok and d2 or nil
    end
    return type(d) == "number" and d < 999 and d <= range
end

-- A spell's own range answer for a unit; nil/unknown counts as in range, because
-- Cast() refuses an out-of-range cast for free and an unreadable answer must not
-- take a healing candidate out of the running.
local function inRange(spell, u)
    if u.token == "player" then return true end
    local ok, r = pcall(function() return spell:InRange(u) end)
    if not ok then return true end
    return r ~= false
end

local function protectedApi()
    return AA.protected or (AA.Engine and AA.Engine.protected)
end

-- === GIVING THE ENEMY BACK AFTER A CAST AT A FRIEND ======================
--
-- Spell:Cast(unit) selects the unit (protected.TargetUnit) for any token but
-- "player". Healing party2 would therefore leave party2 selected, and the next
-- tick would find a friendly target and stop attacking for ever -- the exact
-- mechanism the single-target priest bundle documents as its reason not to heal
-- the party at all. So: remember the hostile we were fighting, and after a cast
-- at somebody else select it again -- first by the client's own "previous
-- target" (protected.TargetLastTarget), then by walking the nameplates for its
-- guid. UNVERIFIED LIVE: TargetLastTarget is present on protected (MD/classic_beta
-- /captures/interaction-world.md section 3) but has not been called here.
local lastFoe = nil        -- { guid, at }  the hostile we were last fighting
local pendingRetarget = nil

local function rememberFoe()
    if haveFoe() then
        local g
        pcall(function() g = target.guid end)
        if type(g) == "string" then lastFoe = { guid = g, at = now() } end
    end
end

local function targetGuid()
    local g
    pcall(function() g = target.exists and target.guid or nil end)
    if type(g) == "string" then return g end
    return nil
end

local function plateGuidToken(guid)
    local NP = C_NamePlate
    if not (NP and NP.GetNamePlates) then return nil end
    local ok, plates = pcall(NP.GetNamePlates)
    if not ok or type(plates) ~= "table" then return nil end
    for i = 1, #plates do
        local plate = plates[i]
        if type(plate) == "table" then
            local t = rawget(plate, "unitToken") or rawget(plate, "namePlateUnitToken")
            if type(t) == "string" then
                local g
                pcall(function() g = C.Unit(t).guid end)
                if g == guid then return t end
            end
        end
    end
    return nil
end

local function retargetTick()
    local p = pendingRetarget
    if not p then return false end
    local t = now()
    if p.after and t < p.after then return false end
    if t - (p.after or p.at) > 4 or (p.tries or 0) >= 6 then pendingRetarget = nil; return false end
    if targetGuid() == p.guid then pendingRetarget = nil; return false end
    if player.casting or player.channeling then return false end
    if p.nextAt and t < p.nextAt then return false end
    p.nextAt = t + 0.25
    p.tries = (p.tries or 0) + 1
    local P = protectedApi()
    if not P then pendingRetarget = nil; return false end
    if p.tries == 1 and P.TargetLastTarget then
        pcall(P.TargetLastTarget)
        return true
    end
    local token = plateGuidToken(p.guid)
    if token and P.TargetUnit then
        pcall(P.TargetUnit, token)
        return true
    end
    return false
end

-- A heal cast on "player" goes to the SELECTED friendly if there is one, because
-- no token is passed. Select ourselves first in that one case.
local function selfTargetFix(unit)
    if unit.token ~= "player" then return false end
    local P = protectedApi()
    if not (P and P.TargetUnit) then return false end
    local other = false
    pcall(function()
        other = (target.exists and target.friend and not target.dead
            and target.guid ~= player.guid) and true or false
    end)
    if not other then return false end
    return (pcall(P.TargetUnit, "player")) and true or false
end

-- === SELECTING A FRIEND TO CAST AT THEM ==================================
--
-- Spell:Cast(party1) is REFUSED on a default install: the framework asks
-- Classic.MayTarget first, and that goes through AA.TargetPlayers.Refused, which
-- refuses ANY player token that is not already the target while Settings > Combat
-- "Target enemy players" is off -- it does not tell a friend from a foe. Cast
-- exempts the CURRENT target, by guid. So a friend is first SELECTED here with
-- protected.TargetUnit, on one tick, and cast at on the next. The paladin bundle
-- does the same dance for its party blessings (pendingSelect in its actor).
--
-- A member who cannot be selected (out of sight, not a real unit) would otherwise
-- take every tick for ever, so three failed selections inside 1.5 s ban the token
-- for five seconds; a banned member is marked invisible on the next roster scan.
local selectAt, unselectable = {}, {}

local function isSelected(unit)
    local g
    pcall(function() g = unit.guid end)
    return type(g) == "string" and g == targetGuid()
end

local function isFriendUnit(unit)
    local f = false
    pcall(function() f = (unit.friend == true) and not (unit.enemy == true) end)
    return f
end

-- Cast `spell` on `unit`, with an optional per-key throttle, and arrange for the
-- enemy to be selected again afterwards. Returns true when a cast was issued OR a
-- friend was selected for the cast to come (second result "selected" then).
local function castOn(spell, unit, key, gap)
    if key and not due(key, gap or 1) then return false end
    local tk = unit.token
    local fixed = selfTargetFix(unit)
    if tk ~= "player" and tk ~= "target" and isFriendUnit(unit) and not isSelected(unit) then
        local ban = unselectable[tk]
        if ban and now() < ban then return false end
        -- Never take the target for a cast that could not go anyway (unknown,
        -- on cooldown -- the global cooldown counts -- or unaffordable).
        if not (spell:Known() and spell:Cooldown() <= 0 and spell:Usable()) then return false end
        local P = protectedApi()
        if not (P and P.TargetUnit) then return false end
        local last = selectAt[tk]
        local fresh = last and (now() - last.at) < 1.5
        if fresh and last.tries >= 3 then
            unselectable[tk] = now() + 5
            selectAt[tk] = nil
            return false
        end
        selectAt[tk] = { at = now(), tries = fresh and (last.tries + 1) or 1 }
        -- If the cast never comes (refused, global cooldown), give the enemy back.
        if lastFoe and (now() - lastFoe.at) < 8 then
            pendingRetarget = { guid = lastFoe.guid, at = now(), after = now() + 1.5, tries = 0 }
        end
        pcall(P.TargetUnit, tk)
        return true, "selected"
    end
    if tk ~= "player" and tk ~= "target" then selectAt[tk] = nil end
    local ok = spell:Cast(unit)
    if ok then
        if key then stamp(key) end
        local aimedAway = fixed or (tk ~= "player" and tk ~= "target")
        if aimedAway and lastFoe and (now() - lastFoe.at) < 8 then
            pendingRetarget = { guid = lastFoe.guid, at = now(), tries = 0 }
        end
    end
    return ok
end

-- === THE PRIORITY LIST ===================================================
--
-- An ordered list of named steps. Each returns true when it acted, which ends
-- the tick. A step that THROWS is reported once under its label and skipped, so
-- one bad branch cannot take the rest of the list down with it.
local PRIO = {}
local function step(label, fn)
    PRIO[#PRIO + 1] = { label = label, fn = fn }
end
local reportedErr = {}
local function runPriority()
    for i = 1, #PRIO do
        local st = PRIO[i]
        local ok, done = pcall(st.fn)
        if not ok then
            if not reportedErr[st.label] then
                reportedErr[st.label] = true
                if AA.Log and AA.Log.Error then
                    AA.Log:Error("Rotation", "%s step '%s' failed (reported once): %s",
                        tostring(ns.title or "Priest"), st.label, tostring(done):sub(1, 160))
                end
            end
        elseif done then
            return true
        end
    end
    return false
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off when
-- the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = {}
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

-- === THE ROSTER =========================================================
--
-- The player, then the party (party1..4) or the raid (raid1..N). Entries are
-- built once per tick and reused by every step. A member who does not exist, or
-- who is already in the list under another token, is skipped; an unreadable
-- health bar leaves `hp` nil, and nil is a question, never "full".
local UNITS = {}
local function unitFor(token)
    local u = UNITS[token]
    if not u then
        u = C.Unit(token)
        UNITS[token] = u
    end
    return u
end

local function addRoster(list, seen, token)
    local u = unitFor(token)
    local exists, dead = false, true
    pcall(function()
        exists = u.exists and true or false
        dead = u.dead and true or false
    end)
    if not exists then return false end
    local g
    pcall(function() g = u.guid end)
    local key = g or token
    if seen[key] then return false end
    seen[key] = true
    local e = { u = u, token = token, guid = g, dead = dead }
    if not dead then
        e.hp = hpOf(u)
        pcall(function() e.max = u.hpMax end)
        pcall(function() e.visible = (u.visible ~= false) end)
        local ban = unselectable[token]
        if ban and now() < ban then e.visible = false end
    end
    list[#list + 1] = e
    return true
end

local scanAt, scanList = -1, nil
local function scanRoster()
    local t = now()
    if scanList and scanAt == t then return scanList end
    local list, seen = {}, {}
    addRoster(list, seen, "player")
    local n = groupSize()
    if n > 1 then
        local others = 0
        if n > 5 then
            for i = 1, math.min(n, 40) do
                if addRoster(list, seen, "raid" .. i) then others = others + 1 end
            end
        else
            for i = 1, math.min(n - 1, 4) do
                if addRoster(list, seen, "party" .. i) then others = others + 1 end
            end
            -- A raid group of five or fewer has no party tokens at all.
            if others == 0 then
                for i = 1, n do
                    if addRoster(list, seen, "raid" .. i) then others = others + 1 end
                end
            end
        end
    end
    scanList, scanAt = list, t
    return list
end

-- The tank: an assigned TANK role if the client has one, else the OTHER member
-- with the largest health pool. A heuristic and said so in the panel: mob
-- targets are unreadable on this client (MD/classic_beta/client-api.md [CBAPI-27]).
local tankAt, tankE = -1, nil
local function tankOf(list)
    if tankAt == scanAt then return tankE end
    tankAt, tankE = scanAt, nil
    if #list <= 1 then return nil end
    for i = 1, #list do
        local e = list[i]
        if not e.dead and e.token ~= "player" then
            local r
            pcall(function() r = e.u.role end)
            if r == "TANK" then tankE = e; break end
        end
    end
    if not tankE then
        local best = 0
        for i = 1, #list do
            local e = list[i]
            if not e.dead and e.token ~= "player" and type(e.max) == "number" and e.max > best then
                best = e.max
                tankE = e
            end
        end
    end
    if tankE then tankE.isTank = true end
    return tankE
end

-- The neediest living member at or under `maxHp` whom `spell` can reach. `bias`
-- lowers the tank's effective health so the tank is healed first on a tie.
local function neediest(list, spell, maxHp, filter, bias)
    local best, bestEff
    for i = 1, #list do
        local e = list[i]
        if not e.dead and e.visible ~= false and type(e.hp) == "number" and e.hp <= maxHp
            and (not filter or filter(e)) and inRange(spell, e.u) then
            local eff = e.hp
            if e.isTank and bias then eff = eff - bias end
            if bestEff == nil or eff < bestEff then
                best, bestEff = e, eff
            end
        end
    end
    return best
end

local function countUnder(list, spell, hp, within)
    local n = 0
    for i = 1, #list do
        local e = list[i]
        if not e.dead and e.visible ~= false and type(e.hp) == "number" and e.hp <= hp
            and inRange(spell, e.u) then
            local ok = true
            if within then
                local d
                pcall(function() d = e.u.distance end)
                ok = (e.token == "player") or (type(d) == "number" and d <= within)
            end
            if ok then n = n + 1 end
        end
    end
    return n
end

-- === POWER WORD: SHIELD LOCK ============================================
--
-- Weakened Soul is applied by the shield itself and nothing on this client
-- resolves it as one of our own spells, so we remember our own casts per member
-- for the game's 15 seconds. A server refusal still stops a shield; this stops
-- a refused shield from being re-issued every tick.
local SHIELD_LOCK = 15
local shieldAt = {}
local function shieldKey(e) return e.guid or e.token end
local function shieldFree(e)
    local at = shieldAt[shieldKey(e)]
    if at and (now() - at) < SHIELD_LOCK then return false end
    return true
end
local function shieldMember(e)
    if not shieldFree(e) then return false end
    if not buffMissing(S.powerWordShield, nil, e.u) then return false end
    local ok, phase = castOn(S.powerWordShield, e.u, "pws", 0.8)
    if not ok then return false end
    if phase ~= "selected" then shieldAt[shieldKey(e)] = now() end
    return true
end

-- === BUFFS ON OTHER PEOPLE ==============================================
--
-- Out of combat only, so selecting the member costs nothing. One cast per two
-- seconds, and only on a member whose buff is CONFIRMED absent.
local function buffGroup(spell, extra, key)
    if not spell or not spell:Known() then return false end
    local list = scanRoster()
    for i = 1, #list do
        local e = list[i]
        if e.token ~= "player" and not e.dead and e.visible ~= false
            and inRange(spell, e.u) and buffMissing(spell, extra, e.u) then
            if castOn(spell, e.u, key, 2) then return true end
        end
    end
    return false
end

-- The raid versions need a reagent, so a refused one is retried only every ten
-- seconds. Cast on the player: a Prayer covers the group around the target.
local function prayerBuff(prayer, single, key)
    if not prayer or not prayer:Known() or groupSize() < 3 then return false end
    local list = scanRoster()
    for i = 1, #list do
        local e = list[i]
        if not e.dead and e.visible ~= false and inRange(prayer, e.u)
            and buffMissing(single, { prayer }, e.u) then
            return castOn(prayer, list[1].u, key, 10)
        end
    end
    return false
end

-- === THE ACTOR ==========================================================
local shadow = C.Actor:New({ spec = CLASSIC_SPEC, class = "priest" })
ns.title = "Shadow Priest (Forever)"
FLEE_SWITCH.Shoot = "spr_wand"
FLEE_SWITCH["Mind Blast"] = "spr_mind_blast"

local function ownHp() return hpOf(player) end

-- === SHADOWFORM IS A TOGGLE ==============================================
--
-- Casting it while it is up CANCELS it, so a wrong "it is off" read would turn it
-- off and on for ever. Two independent reads must agree before it is cast:
--   1. the form bar (GetShapeshiftFormInfo: icon, active, castable, spellID --
--      the return order measured for druids in client-api.md [CBAPI-30]; that
--      Shadowform appears on the bar here is UNVERIFIED), and
--   2. the aura (Spell:BuffMissing, exact out of combat, "present" when unknown).
-- Even then it is cast at most once per six seconds.
--
-- SHADOWFORM_ID 15473 has two sources: class_spells.lua ("Shadowform" {0,15473})
-- and talent_builds.lua node 105817 (spell 15473, checked by its generator
-- against the client's TraitDefinition).
local SHADOWFORM_ID = 15473
local function shadowformState()
    local ok, v = pcall(function()
        local n = GetNumShapeshiftForms()
        for i = 1, n do
            local _, active, _, spellID = GetShapeshiftFormInfo(i)
            if spellID == SHADOWFORM_ID then return (active and true or false) end
        end
        return nil
    end)
    if ok then return v end
    return nil          -- true = up, false = down, nil = cannot tell
end

-- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
-- Out of combat and not closing on a foe (engagement is never held), hold the tick.
step("mounted", function()
    return (not player.combat) and player.mounted ~= false
        and not closingOnFoe(number("spr_open_range", 30))
end)

step("shadowform", function()
    if not enabled("spr_shadowform") or not S.shadowform:Known() then return false end
    if shadowformState() == true then return false end
    if not buffMissing(S.shadowform) then return false end
    return castOn(S.shadowform, player, "shadowform", 6)
end)

-- === SELF-PRESERVATION ===================================================
local function meEntry() return scanRoster()[1] end

step("survive", function()
    local hp = ownHp()
    if hp == nil or not player.combat then return false end
    if enabled("spr_racial_panic") and hp <= number("spr_racial_panic_hp", 25)
        and S.desperatePrayer:Known() and S.desperatePrayer:Cooldown() <= 0 then
        if castOn(S.desperatePrayer, player, "desperate", 1) then return true end
    end
    if enabled("spr_pws") and hp <= number("spr_pws_hp", 70) and S.powerWordShield:Known() then
        local me = meEntry()
        if me and shieldMember(me) then return true end
    end
    if enabled("spr_fade") and inGroup() and hp <= number("spr_fade_hp", 50)
        and S.fade:Known() and S.fade:Cooldown() <= 0 then
        if castOn(S.fade, player, "fade", 2) then return true end
    end
    if enabled("spr_scream") and S.psychicScream:Known() and S.psychicScream:Cooldown() <= 0
        and (hp <= number("spr_scream_hp", 30)
            or enemiesWithin(number("spr_aoe_range", 10)) >= number("spr_scream_adds", 3)) then
        if S.psychicScream:Cast(player) then return true end
    end
    -- Heals are Holy spells: refused in Shadowform, so only when the form bar
    -- DEFINITELY says it is down.
    if enabled("spr_self_heal") and hp <= number("spr_self_heal_hp", 55) and shadowformState() == false then
        local heal
        if hp <= number("spr_flash_hp", 35) and S.flashHeal:Known() then heal = S.flashHeal
        elseif S.heal:Known() then heal = S.heal
        elseif S.lesserHeal:Known() then heal = S.lesserHeal
        elseif S.flashHeal:Known() then heal = S.flashHeal end
        if heal and castOn(heal, player, "selfheal", 0.3) then return true end
    end
    return false
end)

-- === OUT OF COMBAT UPKEEP ================================================
step("upkeep", function()
    if player.combat then return false end
    local range = number("spr_open_range", 30)
    local closing = closingOnFoe(range)
    local me = meEntry()
    -- Method's levelling guide: pre-cast Power Word: Shield. Only with a hostile
    -- in the opening range, so it is not spent on an empty road.
    if closing and enabled("spr_preshield") and S.powerWordShield:Known() and me and shieldMember(me) then
        return true
    end
    if closing then return false end
    if enabled("spr_fortitude") and buffMissing(S.fortitude, { S.prayerFortitude }) then
        if castOn(S.fortitude, me.u, "fort", 2) then return true end
    end
    if enabled("spr_inner_fire") and buffMissing(S.innerFire) then
        if castOn(S.innerFire, me.u, "fire", 2) then return true end
    end
    if enabled("spr_divine_spirit") and buffMissing(S.divineSpirit, { S.prayerSpirit }) then
        if castOn(S.divineSpirit, me.u, "spirit", 2) then return true end
    end
    if enabledOff("spr_shadow_prot") and buffMissing(S.shadowProtect, { S.prayerShadowProt }) then
        if castOn(S.shadowProtect, me.u, "sprot", 2) then return true end
    end
    if enabledOff("spr_fear_ward") and buffMissing(S.fearWard) then
        if castOn(S.fearWard, me.u, "ward", 5) then return true end
    end
    if enabled("spr_racial_buff") then
        local racial = S.touchOfWeakness:Known() and S.touchOfWeakness
            or (S.shadowguard:Known() and S.shadowguard or nil)
        if racial and buffMissing(racial) and castOn(racial, me.u, "racial", 3) then return true end
    end
    if enabled("spr_group_buffs") and inGroup() then
        if enabled("spr_fortitude") and buffGroup(S.fortitude, { S.prayerFortitude }, "gfort") then return true end
        if enabled("spr_divine_spirit") and buffGroup(S.divineSpirit, { S.prayerSpirit }, "gspirit") then return true end
        if enabledOff("spr_shadow_prot") and buffGroup(S.shadowProtect, { S.prayerShadowProt }, "gsprot") then return true end
    end
    if enabledOff("spr_prayers") and inGroup() then
        if enabled("spr_fortitude") and prayerBuff(S.prayerFortitude, S.fortitude, "pfort") then return true end
        if enabled("spr_divine_spirit") and prayerBuff(S.prayerSpirit, S.divineSpirit, "pspirit") then return true end
    end
    return false
end)

step("idle", function()
    return (not player.combat) and not closingOnFoe(number("spr_open_range", 30))
end)

-- === INTERRUPT ===========================================================
step("silence", function()
    if not enabled("spr_silence") or not haveFoe() or not S.silence:Known() then return false end
    if S.silence:Cooldown() > 0 or not C.ShouldInterrupt(target) then return false end
    return castOn(S.silence, target, "silence", 1.5)
end)

-- === THE DAMAGE LIST (Method's order) ====================================
--
-- Method, single target: Mind Blast (pre-cast), Shadow Word: Pain (under 3 s),
-- Devouring Plague, Mind Blast, Shadow Word: Death, Mind Flay; Vampiric Embrace
-- when healing matters. Cleave adds: Shadow Word: Pain on every target, and
-- Devouring Plague on the one that dies soonest.

-- Is a dot on this target going to pay back? An unreadable health bar or time to
-- die never refuses: a nil is a question.
local function worthDotting(unit)
    local hp = hpOf(unit)
    if hp and hp < number("spr_dot_min_hp", 25) then return false end
    local ttd
    pcall(function() ttd = unit.ttd end)
    local minTtd = number("spr_dot_min_ttd", 6)
    if type(ttd) == "number" and minTtd > 0 and ttd < minTtd then return false end
    return true
end

-- Hostile units already in combat, found through the nameplates (the only source
-- of a unit TOKEN for an arbitrary mob on this client), other than the target.
local function otherFoes(range)
    local out = {}
    local NP = C_NamePlate
    if not (NP and NP.GetNamePlates) then return out end
    local ok, plates = pcall(NP.GetNamePlates)
    if not ok or type(plates) ~= "table" then return out end
    local tg = targetGuid()
    for i = 1, #plates do
        local plate = plates[i]
        local t = type(plate) == "table" and (rawget(plate, "unitToken") or rawget(plate, "namePlateUnitToken")) or nil
        if type(t) == "string" then
            local u = C.Unit(t)
            local good = false
            pcall(function()
                good = u.exists and u.enemy and not u.dead and u.combat
                    and u.guid ~= tg and u.distance <= range and C.MayTarget(t)
            end)
            if good then out[#out + 1] = u end
        end
    end
    return out
end

local function multiDot()
    local others = otherFoes(number("spr_multidot_range", 30))
    local have = 0
    if haveFoe() and not dotNeeded(S.shadowWordPain, target, 0) then have = have + 1 end
    local cap = number("spr_multidot_max", 3)
    for i = 1, #others do
        local u = others[i]
        if not dotNeeded(S.shadowWordPain, u, 0) then
            have = have + 1
        elseif have < cap and worthDotting(u) and dotNeeded(S.shadowWordPain, u, number("spr_swp_refresh", 3)) then
            if castOn(S.shadowWordPain, u, "mdot", 1.2) then return true end
        end
    end
    return false
end

step("damage", function()
    if not haveFoe() then return false end
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return true end

    local fresh = hpOf(target)
    local canSpend = manaAbove(number("spr_mana_floor", 8))
    local flayOk = S.mindFlay:Known() and enabled("spr_mind_flay")
    local lowMana = not manaAbove(number("spr_wand_mana", 20))

    -- The wand is the damage when there is nothing better to channel, and the
    -- filler when mana is low. It costs no global, so it never ends the tick.
    if enabled("spr_wand") and (lowMana or not S.mindFlay:Known() or not canSpend) then
        startWand()
    end
    if not canSpend then return false end

    local dotted = worthDotting(target)

    -- Mind Blast as the opener (Method: pre-cast). Only on a fresh target with no
    -- Shadow Word: Pain on it yet; the cooldown then keeps it off the repeat.
    if enabled("spr_open_mind_blast") and enabled("spr_mind_blast") and fresh and fresh >= 90
        and dotNeeded(S.shadowWordPain, target, 0) and S.mindBlast:Cast(target) then
        return true
    end

    if enabled("spr_swp") and dotted
        and dotNeeded(S.shadowWordPain, target, number("spr_swp_refresh", 3))
        and S.shadowWordPain:Cast(target) then
        return true
    end
    if enabled("spr_devouring_plague") and dotted
        and dotNeeded(S.devouringPlague, target, number("spr_dp_refresh", 2))
        and S.devouringPlague:Cast(target) then
        return true
    end
    if enabled("spr_mind_blast") and S.mindBlast:Cast(target) then return true end
    if enabled("spr_shadow_word_death") and S.shadowWordDeath:Known() then
        local me = ownHp()
        if (me == nil or me >= number("spr_swd_min_hp", 40)) and S.shadowWordDeath:Cast(target) then return true end
    end

    if enabled("spr_vampiric_embrace") and S.vampiricEmbrace:Known()
        and (inGroup() or enabledOff("spr_ve_solo")) and dotted
        and dotNeeded(S.vampiricEmbrace, target, 3) and S.vampiricEmbrace:Cast(target) then
        return true
    end

    if enabledOff("spr_multidot") and player.combat and multiDot() then return true end

    -- Racial debuff, cheap and once per target.
    if enabled("spr_hex") and dotted and S.hexOfWeakness:Known() and dotNeeded(S.hexOfWeakness, target, 0)
        and S.hexOfWeakness:Cast(target) then
        return true
    end

    -- The filler. Mind Flay is a channel: Cast refuses while one runs, so it is
    -- never clipped by this list.
    if flayOk and not lowMana then
        if S.mindFlay:Cast(target) then return true end
    elseif not S.mindFlay:Known() and enabled("spr_smite_filler") and not lowMana then
        if S.smite:Cast(target) then return true end
    end
    return false
end)

shadow:Init(function()
    rememberFoe()
    if retargetTick() then return end
    runPriority()
end)

return shadow
