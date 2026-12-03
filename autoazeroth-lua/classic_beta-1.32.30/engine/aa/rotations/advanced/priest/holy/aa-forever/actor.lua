-- Priest Holy (Forever) -- actor.lua
--
-- A group-healing rotation for WoW: Forever (classic_beta, 1.60.1, level cap 60),
-- written against AA.Classic (aa/classic/framework.lua). Not a levelling script:
-- the existing priest/leveling/aa-classic bundle remains the solo-grind one.
--
-- === WHAT THE GUIDE SAID, AND WHERE IT IS IN HERE ========================
--
-- Method WoW Forever Holy Priest, Rotation & Playstyle (patch 1.60.1, updated
-- 10 Nov 2026), read 2026-11-16. Its Raid priority list, in its own order, and
-- the step that implements each:
--
--   Prayer of Mending, on the active tank every 10 s     step "pom"
--   Power Word: Shield on spikes, NOT on the tank pre-pull   step "shield"
--   Inner Focus + Prayer of Healing for group burst      step "group_burst"
--   Flash Heal (+ Holy Binding, a talent)                step "heal", emergency band
--   Downranked Greater Heal / Heal, alternated with Renew / Prayer of Mending
--   to proc Litany of Light                              step "heal" + hpr_litany_weave
--   Fade, Fear Ward on the tank, Dispel Magic / purge    steps "survive", "upkeep",
--                                                        "dispel", "purge"
--   Prayer of Mending 2 s before the pull / as the tank engages
--                                                        hpr_pom_prepull
--   Cancel-casting to keep the five-second rule          step "cancel_overheal" (OFF)
--
-- What the guide asks for and this file does NOT do, and why:
--
--   * "Cast Prayer of Mending on the Main Tank". The tank is a HEURISTIC (an
--     assigned TANK role, else the other member with the largest health pool),
--     because mob targets are unreadable on this client ([CBAPI-27]) so "who
--     has aggro" cannot be asked. hpr_pom_target lets you pick lowest / self.
--   * Spirit of Redemption: a passive that plays while DEAD; nothing runs then.
--   * Mana regeneration timing (the five-second rule) beyond the optional
--     cancel step. The framework has no read of the rule's timer.
--   * Pre-shielding the tank is deliberately NOT done: the guide says not to.
--
-- === THE ORDER ===========================================================
--
--   cancel_overheal -> survive -> dispel -> pom -> shield -> group_burst ->
--   heal -> resurrect -> upkeep -> idle -> purge -> damage
--
-- Healing comes before everything that is not self-preservation, and the damage
-- steps run only on a tick where nothing above acted. Out of combat the ladder
-- is the top-up band (hpr_ooc_hp), not the combat one.
--
-- === HEALING A FRIEND TAKES TWO TICKS, AND THE ENEMY IS GIVEN BACK =======
--
-- Spell:Cast(party2) is REFUSED on a default install. The framework asks
-- Classic.MayTarget first, which goes through AA.TargetPlayers.Refused, and that
-- refuses ANY player token that is not already the target while Settings > Combat
-- "Target enemy players" is off: it cannot tell a friend from a foe. Cast exempts
-- the CURRENT target by guid. So this file SELECTS the friend (protected.
-- TargetUnit) on one tick and casts on the next -- the same dance the paladin
-- bundle does for its party blessings -- and never selects one for a cast that
-- could not go anyway (cooldown, global cooldown, mana). A member who cannot be
-- selected is banned for five seconds after three tries, so he cannot starve the
-- rest. After a cast the hostile it was fighting is selected again
-- (protected.TargetLastTarget, then a nameplate walk matching its guid), and it
-- selects ITSELF before a self-heal when a friend is selected, because a heal
-- with no unit goes to the selected friend. ALL OF THIS IS UNVERIFIED IN GAME.
--
-- === WHAT IS SINGLE-SOURCED OR UNVERIFIED ================================
--
--   * Four fixed ids (spells.lua header): Greater Heal R1 2060, Heal R2 2055,
--     Heal R4 6064 (all from class_spells.lua) and the Inner Focus talent 14751
--     (talent_builds.lua node 105844). All Known()-gated.
--   * protected.TargetLastTarget and protected.SpellStopCasting exist (MD/
--     classic_beta/captures/interaction-world.md) but neither was called live.
--   * Prayer of Healing's party reach, Holy Nova's healing and Prayer of
--     Mending's bounce are classic behaviour; this client build has not been
--     probed for any change.
--   * The "Dispel Magic on friends" branch needs the combat log to have shown the
--     debuff; no evidence means no cast, so it can only ever under-dispel.
--
-- UNTESTED IN GAME. Offline: gates, the Lua 5.1 compile, and a stub-world
-- mock run of the priority list (see the report that shipped with it).
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Holy Priest (Forever) cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Holy Priest (Forever) needs engine 1.14 or newer, so it was not loaded.")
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

-- === THE HEAL LADDER ====================================================
--
-- cfg = { emergencyHp, mainHp, lightHp, flash, greater, heal, renew, renewHp,
--         downrank, weave } -- built by the actor from its own settings.
local lastHealName = nil
local function healCandidates(e, cfg)
    local hp = e.hp
    local out = {}
    local function add(sp)
        if sp and sp:Known() then out[#out + 1] = sp end
    end
    local function addRenew()
        if cfg.renew and hp <= cfg.renewHp and buffMissing(S.renew, nil, e.u) then add(S.renew) end
    end
    -- A cast-time heal cannot land on the run, and the framework would refuse it
    -- one tick at a time: Renew is the only heal while moving.
    if player.moving == true then
        addRenew()
        return out
    end
    local function addBasic()
        if S.heal:Known() then add(S.heal) else add(S.lesserHeal) end
    end
    if hp <= cfg.emergencyHp then
        if cfg.flash then add(S.flashHeal) end
        if cfg.greater then add(S.greaterHeal) end
        if cfg.heal then addBasic() end
        addRenew()
    elseif hp <= cfg.mainHp then
        if cfg.greater then
            if cfg.downrank and e.isTank and S.greaterHealR1:Known() then
                add(S.greaterHealR1)
            else
                add(S.greaterHeal)
            end
        end
        if cfg.flash then add(S.flashHeal) end
        if cfg.heal then addBasic() end
        addRenew()
    else
        addRenew()
        if cfg.heal then
            local drank
            if cfg.downrank then
                if hp <= (cfg.mainHp + cfg.lightHp) / 2 and S.healR4:Known() then
                    drank = S.healR4
                elseif S.healR2:Known() then
                    drank = S.healR2
                end
            end
            if drank then add(drank) else addBasic() end
        end
        if cfg.greater and cfg.downrank then add(S.greaterHealR1) end
    end
    -- Litany of Light: a heal that differs from the last one refunds mana.
    if cfg.weave and #out > 1 and lastHealName and out[1].name == lastHealName then
        out[1], out[2] = out[2], out[1]
    end
    return out
end

local function healMember(e, cfg)
    local list = healCandidates(e, cfg)
    for i = 1, math.min(#list, 3) do
        local ok, phase = castOn(list[i], e.u, "heal", 0.2)
        if ok then
            if phase ~= "selected" then lastHealName = list[i].name end
            return true
        end
    end
    return false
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
local holy = C.Actor:New({ spec = CLASSIC_SPEC, class = "priest" })
ns.title = "Holy Priest (Forever)"
FLEE_SWITCH.Shoot = "hpr_wand"

local function healCfg()
    return {
        emergencyHp = number("hpr_emergency_hp", 30),
        mainHp      = number("hpr_main_hp", 65),
        lightHp     = number("hpr_light_hp", 85),
        flash       = enabled("hpr_flash_heal"),
        greater     = enabled("hpr_greater_heal"),
        heal        = enabled("hpr_heal_spell"),
        renew       = enabled("hpr_renew"),
        renewHp     = number("hpr_renew_hp", 85),
        downrank    = enabled("hpr_downrank"),
        weave       = enabled("hpr_litany_weave"),
    }
end

-- Any trained single-target heal, for the range question only (all of them
-- reach 40 yd).
local function rangeSpell()
    if S.flashHeal:Known() then return S.flashHeal end
    if S.heal:Known() then return S.heal end
    return S.lesserHeal
end

local function ownHp() return hpOf(player) end

-- Nobody in the roster is below the light band: used to gate the idle branches.
local function nobodyNeedsHealing()
    local list = scanRoster()
    local filter
    if not enabled("hpr_heal_party") then
        filter = function(e) return e.token == "player" end
    end
    return neediest(list, rangeSpell(), number("hpr_light_hp", 85), filter) == nil
end

-- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
-- Out of combat and not closing on a foe (engagement is never held), hold the tick.
step("mounted", function()
    return (not player.combat) and player.mounted ~= false
        and not closingOnFoe(number("hpr_open_range", 30))
end)

-- === 1. CANCEL A HEAL THAT WOULD BE WASTED (Method: cancel-casting) ======
--
-- Only casts aimed at somebody else are watched: Spell:Cast records the aimed
-- guid for those and nothing for a self-cast. Stopping a cast is
-- protected.SpellStopCasting. UNVERIFIED LIVE, so it ships OFF.
step("cancel_overheal", function()
    if not enabledOff("hpr_cancel_overheal") then return false end
    if not player.casting then return false end
    local lc = C._lastCast
    if type(lc) ~= "table" or type(lc.guid) ~= "string" or type(lc.at) ~= "number" then return false end
    if (now() - lc.at) < 0.5 then return false end
    local list = scanRoster()
    for i = 1, #list do
        local e = list[i]
        if e.guid == lc.guid then
            if type(e.hp) == "number" and e.hp >= number("hpr_cancel_hp", 95) then
                local P = protectedApi()
                if P and P.SpellStopCasting and due("stopcast", 1) then
                    stamp("stopcast")
                    return (pcall(P.SpellStopCasting)) and true or false
                end
            end
            return false
        end
    end
    return false
end)

-- === 2. SELF-PRESERVATION ================================================
step("survive", function()
    local hp = ownHp()
    if hp == nil then return false end
    if enabled("hpr_desperate") and hp <= number("hpr_desperate_hp", 25)
        and S.desperatePrayer:Known() and S.desperatePrayer:Cooldown() <= 0 then
        if castOn(S.desperatePrayer, player, "desperate", 1) then return true end
    end
    if enabled("hpr_fade") and inGroup() and hp <= number("hpr_fade_hp", 50)
        and S.fade:Known() and S.fade:Cooldown() <= 0 then
        if castOn(S.fade, player, "fade", 2) then return true end
    end
    if enabledOff("hpr_scream") and S.psychicScream:Known() and S.psychicScream:Cooldown() <= 0
        and enemiesWithin(number("hpr_aoe_range", 10)) >= number("hpr_scream_adds", 3) then
        if S.psychicScream:Cast(player) then return true end
    end
    return false
end)

-- === 3. DISPELS ==========================================================
--
-- `unit.dispellable{...}` answers a list when the combat log has shown such an
-- aura on the unit and nil for both "none" and "no evidence" -- so nil never
-- casts. A cast that does not clear it is retried only every three seconds.
step("dispel", function()
    local magic, disease = enabled("hpr_dispel_magic"), enabled("hpr_cure_disease")
    if not (magic or disease) then return false end
    local list = scanRoster()
    for i = 1, #list do
        local e = list[i]
        if not e.dead and e.visible ~= false then
            if magic and S.dispelMagic:Known() and inRange(S.dispelMagic, e.u) then
                local ok, d = pcall(function() return e.u.dispellable({ Magic = true }) end)
                if ok and d and castOn(S.dispelMagic, e.u, "dm" .. e.token, 3) then return true end
            end
            if disease then
                local cure = S.abolishDisease:Known() and S.abolishDisease
                    or (S.cureDisease:Known() and S.cureDisease or nil)
                if cure and inRange(cure, e.u) then
                    local ok, d = pcall(function() return e.u.dispellable({ Disease = true }) end)
                    if ok and d and castOn(cure, e.u, "cd" .. e.token, 3) then return true end
                end
            end
        end
    end
    return false
end)

-- === 4. PRAYER OF MENDING ON COOLDOWN (Method's top priority) ============
step("pom", function()
    if not enabled("hpr_pom") or not S.prayerOfMending:Known() then return false end
    if S.prayerOfMending:Cooldown() > 0 then return false end
    local pre = enabled("hpr_pom_prepull") and closingOnFoe(number("hpr_open_range", 30))
    if not (player.combat or pre) then return false end
    local list = scanRoster()
    -- Solo it is only worth the mana once we are actually hurt.
    if not inGroup() then
        local me = ownHp()
        if me == nil or me > number("hpr_light_hp", 85) then return false end
    end
    local mode = setting("hpr_pom_target", "tank")
    if not enabled("hpr_heal_party") then mode = "self" end
    local e
    if mode == "self" then
        e = list[1]
    elseif mode == "lowest" then
        e = neediest(list, S.prayerOfMending, 100)
    else
        e = tankOf(list) or list[1]
    end
    if not e or e.dead or not inRange(S.prayerOfMending, e.u) then return false end
    return castOn(S.prayerOfMending, e.u, "pom", 1.5)
end)

-- === 5. POWER WORD: SHIELD ON SPIKES =====================================
step("shield", function()
    if not enabled("hpr_pws") or not S.powerWordShield:Known() then return false end
    if not player.combat then return false end
    local list = scanRoster()
    tankOf(list)
    local solo = not enabled("hpr_heal_party")
    local function wanted(e) return shieldFree(e) and (not solo or e.token == "player") end
    local e = neediest(list, S.powerWordShield, number("hpr_pws_hp", 60), wanted,
        number("hpr_tank_bias", 5))
    if not e then return false end
    return shieldMember(e)
end)

-- === 6. GROUP BURST ======================================================
step("group_burst", function()
    local list = scanRoster()
    if #list < 2 then return false end
    if player.moving == true then return false end
    if enabled("hpr_poh") and enabled("hpr_heal_party") and S.prayerOfHealing:Known() then
        local need = number("hpr_poh_min", 3)
        if countUnder(list, S.prayerOfHealing, number("hpr_poh_hp", 70), 30) >= need then
            -- Inner Focus makes it free and does not break the five-second rule.
            -- It is off the global cooldown, so both go out on one tick.
            if enabled("hpr_inner_focus") and S.innerFocus:Known()
                and S.innerFocus:Cooldown() <= 0 and buffMissing(S.innerFocus) then
                castOn(S.innerFocus, list[1].u, "focus", 3)
            end
            local aim = list[1]
            if groupSize() > 5 then
                tankOf(list)
                aim = neediest(list, S.prayerOfHealing, 100) or list[1]
            end
            if castOn(S.prayerOfHealing, aim.u, "poh", 1) then return true end
        end
    end
    if enabledOff("hpr_holy_nova") and S.holyNova:Known() then
        if countUnder(list, S.renew, 80, 10) >= number("hpr_nova_min", 3) then
            if castOn(S.holyNova, list[1].u, "nova", 1.5) then return true end
        end
    end
    return false
end)

-- === 7. THE LADDER =======================================================
step("heal", function()
    local list = scanRoster()
    local cfg = healCfg()
    local ceiling
    if player.combat then
        ceiling = cfg.lightHp
    elseif enabled("hpr_ooc_heal") then
        ceiling = number("hpr_ooc_hp", 80)
    else
        return false
    end
    local filter
    if not enabled("hpr_heal_party") then
        filter = function(e) return e.token == "player" end
    end
    tankOf(list)
    local e = neediest(list, rangeSpell(), ceiling, filter, number("hpr_tank_bias", 5))
    if not e then return false end
    if e.hp > cfg.emergencyHp and not manaAbove(number("hpr_mana_floor", 10)) then return false end
    return healMember(e, cfg)
end)

-- === 8. RESURRECT ========================================================
step("resurrect", function()
    if not enabled("hpr_resurrect") or player.combat or player.moving == true then return false end
    if not S.resurrection:Known() then return false end
    local list = scanRoster()
    for i = 1, #list do
        local e = list[i]
        if e.dead and inRange(S.resurrection, e.u) then
            if castOn(S.resurrection, e.u, "rez" .. (e.guid or e.token), 12) then return true end
        end
    end
    return false
end)

-- === 9. UPKEEP, OUT OF COMBAT ============================================
step("upkeep", function()
    if player.combat or closingOnFoe(number("hpr_open_range", 30)) then return false end
    local me = scanRoster()[1]
    if enabled("hpr_fortitude") and buffMissing(S.fortitude, { S.prayerFortitude }) then
        if castOn(S.fortitude, me.u, "fort", 2) then return true end
    end
    if enabled("hpr_inner_fire") and buffMissing(S.innerFire) then
        if castOn(S.innerFire, me.u, "fire", 2) then return true end
    end
    if enabled("hpr_divine_spirit") and buffMissing(S.divineSpirit, { S.prayerSpirit }) then
        if castOn(S.divineSpirit, me.u, "spirit", 2) then return true end
    end
    if enabledOff("hpr_shadow_prot") and buffMissing(S.shadowProtect, { S.prayerShadowProt }) then
        if castOn(S.shadowProtect, me.u, "sprot", 2) then return true end
    end
    if enabled("hpr_group_buffs") and inGroup() then
        if enabled("hpr_fortitude") and buffGroup(S.fortitude, { S.prayerFortitude }, "gfort") then return true end
        if enabled("hpr_divine_spirit") and buffGroup(S.divineSpirit, { S.prayerSpirit }, "gspirit") then return true end
        if enabledOff("hpr_shadow_prot") and buffGroup(S.shadowProtect, { S.prayerShadowProt }, "gsprot") then return true end
    end
    if enabledOff("hpr_prayers") and inGroup() then
        if enabled("hpr_fortitude") and prayerBuff(S.prayerFortitude, S.fortitude, "pfort") then return true end
        if enabled("hpr_divine_spirit") and prayerBuff(S.prayerSpirit, S.divineSpirit, "pspirit") then return true end
    end
    if enabledOff("hpr_fear_ward") and S.fearWard:Known() then
        local tank = tankOf(scanRoster())
        if tank and not tank.dead and inRange(S.fearWard, tank.u) and buffMissing(S.fearWard, nil, tank.u) then
            if castOn(S.fearWard, tank.u, "ward", 5) then return true end
        end
    end
    return false
end)

-- === 10. NOTHING TO DO OUT OF COMBAT =====================================
step("idle", function()
    return (not player.combat) and not closingOnFoe(number("hpr_open_range", 30))
end)

-- === 11. THE IDLE HEALER'S DAMAGE ========================================
--
-- Reached only on a tick where no step above acted. A healer in a group is not
-- told to start fights (hpr_dps_group is OFF by default); solo it fights like
-- the levelling priest does: wand as the main damage, nukes while mana is high.
step("purge", function()
    if not enabledOff("hpr_purge") or not haveFoe() then return false end
    if not S.purge:Known() or not nobodyNeedsHealing() then return false end
    local list = target.purgeable
    if not list then return false end
    return castOn(S.purge, target, "purge", 4)
end)

step("damage", function()
    if not enabled("hpr_dps") or not haveFoe() then return false end
    if inGroup() and not enabledOff("hpr_dps_group") then return false end
    if not nobodyNeedsHealing() then return false end
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return true end
    if enabled("hpr_wand") then startWand() end
    if not manaAbove(number("hpr_dps_mana", 60)) then return false end
    if enabled("hpr_swp") and dotNeeded(S.shadowWordPain) and S.shadowWordPain:Cast(target) then return true end
    local fresh = hpOf(target)
    if enabled("hpr_holy_fire") and S.holyFire:Known() and fresh and fresh >= 80
        and dotNeeded(S.holyFire) and S.holyFire:Cast(target) then return true end
    if enabled("hpr_smite") and S.smite:Cast(target) then return true end
    return false
end)

holy:Init(function()
    rememberFoe()
    if retargetTick() then return end
    runPriority()
end)

return holy
