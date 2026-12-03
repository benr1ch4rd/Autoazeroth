-- Feral Druid Tank (AA Forever) -- actor.lua
--
-- Feral Druid Tank (Bear) for WoW Forever (classic_beta). Lives in druid/guardian/ -- the directory the repo
-- already uses for the bear spec.
--
-- SOURCE: Method WoW Forever Feral Druid Tank, /rotation-and-playstyle and /talents (patch 1.60.1, 4 Nov 2026).
-- Single target, top to bottom:
--   Lacerate if 5 stacks and 3 s or less left -> Faerie Fire if no armour reduction -> Primal Bite on cooldown ->
--   Demoralizing Roar if no AP reduction -> Lacerate as filler -> Maul above 35 rage.
-- 2-target cleave: Faerie Fire, Primal Bite, Roar, Lacerate if no bleed on the primary, Swipe filler, Maul > 35.
-- 3+ targets: Faerie Fire, Roar, Swipe filler, Maul > 35 (no Primal Bite, no Lacerate).
-- Pull: Enrage, Faerie Fire, Charge (Feral Charge), Maul queued. Defensives: Barkskin early and often (usable in
-- forms on Forever), Frenzied Regeneration (a percentage heal now).
-- Method itself says its Lacerate rows rest on a "best guess" of how Lacerate behaves, since it could not test it.
--
-- WHAT IS NOT IMPLEMENTED, AND WHY
--   Other classes' minor armour / AP reductions (CoR, DC, Shout, Screech, Hex, Vindication): an aura we did not
--     cast is not visible to the rotation by id here, so only our own Faerie Fire and Roar count.
--   Potions and trinket/gear swaps (WHH, EI, Mighty Rage, Greater Stoneshield): item use is not this file's job.
--   Mangle: this build replaced it with Primal Bite (class_spells.lua); the older leveling bundle still binds
--     a spell called Mangle that no longer exists.
--
-- === HOW IT IS BUILT =========================================================
-- A classic-native actor on AA.Classic (aa/classic/framework.lua): one tick function, plain Lua priority list.
-- Spell:Cast already refuses the things the engine knows (range, facing, cooldown, mid-cast, known, usable); this
-- file decides only SHOULD-I -- resource build-vs-spend, proc use, target and window choice. Settings are
-- snapshotted once per tick by cfg() and every var is read exactly once.
--
-- NIL IS A QUESTION. Every unreadable value (health, energy, aura, distance, behind-ness, threat) is treated as
-- "cannot tell" and each call site says which way it fails, on purpose; none becomes a definite negative.
--
-- UNTESTED IN GAME. Offline only (tools/lua51/lua.exe harness, gate battery).
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Feral Druid Tank (AA Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- Framework functions this bundle calls. A bundle can be published separately
-- from the engine, so say so once at load instead of throwing inside every tick.
if type(C.ShouldInterrupt) ~= "function" or type(C.StartAttack) ~= "function"
    or type(C.GroupSize) ~= "function" or type(C.MayTarget) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Feral Druid Tank (AA Forever) needs a newer engine (Classic framework), so it was not loaded.")
    end
    return
end

local S, IDS = ns.spells, ns.ids
if not S or not IDS then return end

local player, target = C.player, C.target

-- Spec is a STUB on this client (no specialisation system on 1.60): 11 is the
-- druid class index, copied verbatim from the sibling bundle
-- druid/leveling/aa-classic/actor.lua, where it is likewise only a constant
-- meaning "the one Druid actor". Only one rotation is loaded at a time.
local druid = C.Actor:New({ spec = 11, class = "druid" })

-- === SETTINGS, READ AT CALL TIME ========================================
-- Never at file scope: a file-scope read freezes the default for the session
-- and the user's control silently does nothing. The fallback given at each
-- call site MUST equal the default in gui.lua (tools/check_bijection.py checks
-- the names, the offline harness checks the defaults).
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
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- === POWER, ASKED BY TYPE AND NEVER BY DEFAULT ==========================
-- UnitPower with no type answers the ACTIVE bar, which on a druid is mana,
-- rage or energy depending on the form. Every read here names its type, and
-- nil means CANNOT TELL (callers fail open or closed deliberately).
local MANA, RAGE, ENERGY = 0, 1, 3

local function manaPct()
    local pct = player.powerPctOf(MANA)
    if type(pct) ~= "number" then return nil end
    return pct
end
local function rageNow()
    local v = player.powerOf(RAGE)
    if type(v) ~= "number" then return nil end
    return v
end
local function energyNow()
    local v = player.powerOf(ENERGY)
    if type(v) ~= "number" then return nil end
    return v
end
-- Combo points default to 0 when unreadable: building is the safe wrong
-- answer, finishing with no points behind it is not.
local function comboPoints()
    local cp = player.comboPoints
    if type(cp) ~= "number" then return 0 end
    return cp
end

-- Unit.hp answers 0 both for "dead" and for "the read failed", so every health
-- gate goes through this, which answers nil for the second case.
local function hpOf(u)
    local hp = u.hp
    if type(hp) ~= "number" then return nil end
    if u.hpMax <= 0 then return nil end
    return hp
end
local function playerHp() return hpOf(player) end
local function targetHp()
    if not target.exists then return nil end
    return hpOf(target)
end

-- A time to die that cannot be read counts as LONG ENOUGH.
local function livesAtLeast(secs, unit)
    local ttd = (unit or target).ttd
    if type(ttd) ~= "number" then return true end
    return ttd > secs
end

-- === AURAS ==============================================================
local UNKNOWN_DURATION = 900

-- Does this dot/debuff need (re)applying? PRESENCE FIRST, TIMER SECOND: an
-- unreadable timer must never turn into a re-cast on every tick. nil from
-- BuffRemains = every rank confirmed absent; 0 = up with no readable clock.
local function dotNeeded(spell, window, unit)
    if not spell:Known() then return false end
    local left = spell:BuffRemains(unit or target)
    if left == nil then return true end
    if left <= 0 then return false end
    if left >= UNKNOWN_DURATION then return false end
    return left < (window or 0)
end

-- Seconds left on our aura of this spell (nil absent, 0 up/no clock).
local function auraLeft(spell, unit)
    if not spell:Known() then return nil end
    return spell:BuffRemains(unit or target)
end

-- Is this buff missing from US (any rank, any same-slot spell)? Unknown = leave
-- it alone.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- A PROC is "up" only when the aura is positively tracked. buff() answers true
-- on "cannot tell", which is right for a buff we would otherwise re-cast and
-- WRONG for a proc we would otherwise spend a global on.
local function procUp(id)
    local left = player.buffRemains(id)
    return type(left) == "number" and left > 0
end

-- Hostiles close to me. NIL when the object manager cannot be counted at all,
-- which is a different answer from 0 (an unreadable count never invents an
-- enemy, and never claims there is none).
local function nearbyFoes(range)
    local ok, n = pcall(function() return C.enemies:Count(range) end)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

-- === FORMS ==============================================================
--
-- Casting the form you are already in CANCELS it, so a form read that wrongly
-- says "not in form" shifts you OUT and the next tick shifts you back in. The
-- read is the framework's: GetShapeshiftForm for "in a form at all", then the
-- form's SPELL ID (GetShapeshiftFormInfo returns icon, active, castable,
-- spellID on this client -- client-api.md [CBAPI-30.3]).
--
-- nil = cannot tell, "caster" = confirmed no form, else the form's kind.
local function formKind()
    local idx = player.formIndex
    if type(idx) ~= "number" then return nil end
    if idx <= 0 then return "caster" end
    local fid = player.formId
    if type(fid) == "number" then
        if fid == S.catForm:Id() then return "cat" end
        if fid == S.moonkinForm:Id() then return "moonkin" end
        if fid == S.bearForm:Id() or fid == S.direBearForm:Id() then return "bear" end
        if fid == S.travelForm:Id() then return "travel" end
    end
    local name = player.formName
    if type(name) == "string" then
        if name == "Cat Form" then return "cat" end
        if name == "Moonkin Form" then return "moonkin" end
        if name == "Bear Form" or name == "Dire Bear Form" then return "bear" end
        if name == "Travel Form" then return "travel" end
    end
    return "other"
end

-- Bear prefers Dire Bear where it is known (same slot, strictly better).
local function bearSpell()
    if S.direBearForm:Known() then return S.direBearForm end
    if S.bearForm:Known() then return S.bearForm end
    return nil
end

-- ONE HARD FLOOR on how often we shapeshift, whatever else decides it: it turns
-- a misread form into one wasted global instead of an endless in/out loop.
local lastShiftAt = -1
local function shiftTo(spell, force)
    if not spell or not spell:Known() then return false end
    local now = (GetTime and GetTime()) or 0
    if not force and (now - lastShiftAt) < number("dgf_shift_gap", 3) then return false end
    if spell:Cast(player) then
        lastShiftAt = now
        return true
    end
    return false
end

-- In the water? true / false / nil = cannot tell.
local function swimmingNow()
    local swimming
    pcall(function()
        if AA.IsSwimming then
            local v = AA.IsSwimming("player")
            if v == true or v == false then swimming = v end
        end
    end)
    if swimming == nil then
        pcall(function()
            if IsSwimming then swimming = IsSwimming() and true or false end
        end)
    end
    return swimming
end

-- A form we cannot name ("other": Aquatic, a non-enUS name, an id we do not
-- know) used to have NO way out (2026-11-29, tester: "stuck in shapeshift form
-- as a druid"). The client's own cancel, through the protected table, needs no
-- name. Only on a form index that READS above 0, and never in the water (an
-- unnamed form may be Aquatic).
local function cancelForm(force, anyWater)
    local idx = player.formIndex
    if type(idx) ~= "number" or idx <= 0 then return false end
    -- anyWater: a NAMED form the caller chose to leave (Aquatic in combat); the water guard
    -- is for a form we cannot name, which may be Aquatic.
    if not anyWater and swimmingNow() ~= false then return false end
    local now = (GetTime and GetTime()) or 0
    if not force and (now - lastShiftAt) < number("dgf_shift_gap", 3) then return false end
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and type(P.CancelShapeshiftForm) == "function") then return false end
    if not pcall(P.CancelShapeshiftForm) then return false end
    lastShiftAt = now
    return true
end

-- Leave the current form through the client's cancel (see the measurement below).
local function leaveForm(force)
    -- MEASURED on Forever 2026-11-29 (druid 60, owner's GM server, every form): casting the
    -- form we are in does NOT leave it. The client drops the form (UPDATE_SHAPESHIFT_FORM ->
    -- 0), the cast then SUCCEEDS and the server shifts us straight back in -- the recast this
    -- used to send held the druid in its form for good ("stuck in shapeshift form").
    -- Unlock("CancelShapeshiftForm") left Bear, Cat and Travel every time, so that is the way
    -- out, named form or not.
    local kind = formKind()
    return cancelForm(force, kind ~= nil and kind ~= "other" and kind ~= "caster")
end
-- Can we cast spells at all? Bear and Cat say no; UNKNOWN SAYS YES (one refused
-- cast is cheaper than a rotation that stalls silently).
local function canCast()
    local kind = formKind()
    if kind == nil then return true end
    return kind == "caster" or kind == "moonkin"
end
-- Healing is narrower: Moonkin forbids heals and resurrection.
local function canHeal()
    local kind = formKind()
    if kind == nil then return true end
    return kind == "caster"
end

-- === WHO IS ATTACKING US ================================================
-- Nameplates are the only source of a unit TOKEN for an arbitrary nearby mob on
-- this client (object-manager entries carry none and ObjectTarget is absent).
-- The plate field is `unitToken` on 1.60 (retail: `namePlateUnitToken`).
local function plateTokens()
    local out = {}
    local NP = C_NamePlate
    if not (NP and NP.GetNamePlates) then return out end
    local ok, plates = pcall(NP.GetNamePlates)
    if not ok or type(plates) ~= "table" then return out end
    for i = 1, #plates do
        local plate = plates[i]
        if type(plate) == "table" then
            local t = rawget(plate, "unitToken") or rawget(plate, "namePlateUnitToken")
            if type(t) == "string" then out[#out + 1] = t end
        end
    end
    return out
end

local function platesReadable()
    local v
    pcall(function() v = GetCVar and GetCVar("nameplateShowEnemies") end)
    return v == "1" or v == 1
end

-- Other hostile, living units in combat within `maxYd`, as framework Units.
-- Every trait is the framework's laundered read; a plate whose distance cannot
-- be read is skipped (this can only under-count, never invent a foe).
local function otherFoes(maxYd)
    local out = {}
    if not platesReadable() then return out end
    local plates = plateTokens()
    local curGuid = target.exists and target.guid or nil
    for i = 1, #plates do
        local t = plates[i]
        local u = C.Unit(t)
        if u.enemy and not u.dead and u.combat and C.MayTarget(t)
            and (curGuid == nil or u.guid ~= curGuid) then
            local d = u.distance
            if type(d) == "number" and d <= maxYd then out[#out + 1] = u end
        end
    end
    return out
end

local function defendTokens()
    local out = { "player" }
    if not enabled("dgf_engage_party") then return out end
    local n = 0
    pcall(function() n = C.GroupSize() or 0 end)
    if n > 1 then
        local members = n - 1
        if members > 4 then members = 4 end
        for i = 1, members do out[#out + 1] = "party" .. i end
    end
    return out
end

-- Returns token, sawAnything. nil,false means CANNOT TELL.
local function findAttacker(tokens)
    if not platesReadable() then return nil, false end
    local plates = plateTokens()
    local fallback
    for i = 1, #plates do
        local t = plates[i]
        local u = C.Unit(t)
        if u.enemy and not u.dead and C.MayTarget(t) then
            for j = 1, #tokens do
                local onUs = false
                pcall(function()
                    onUs = UnitIsUnit(t .. "target", tokens[j]) and true or false
                end)
                if onUs then
                    if tokens[j] == "player" then return t, true end
                    fallback = fallback or t
                end
            end
        end
    end
    return fallback, true
end

local function beingAttacked()
    local mob, saw = findAttacker({ "player" })
    if not saw then return nil end
    return mob ~= nil
end

-- Only turn when something is actually on us; nil leaves the framework's
-- default always-face behaviour alone so an unreadable answer cannot stall us.
C.ShouldFace = function()
    if not enabled("dgf_face_when_attacked") then return nil end
    local attacked = beingAttacked()
    if attacked == nil then return nil end
    return attacked and true or false
end

local function targetUnit(token)
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.TargetUnit and token) then return false end
    if not C.MayTarget(token) then return false end
    local already = false
    pcall(function() already = UnitIsUnit("target", token) and true or false end)
    if already then return false end
    local ok = false
    pcall(function()
        P.TargetUnit(token)
        ok = true
    end)
    return ok
end

-- Respect a manual target clear so the player can run away. A mob that DIES
-- leaves a selected corpse, so vanished-while-alive is the player.
local manualClearAt, prevGuid, prevDead = -1, nil, false
local function noteTargetChange()
    local cur = (target.exists and target.guid) or nil
    if prevGuid and not cur and not prevDead then
        manualClearAt = (GetTime and GetTime()) or 0
    end
    prevGuid = cur
    prevDead = (target.exists and target.dead) or false
end
local function engageSuppressed()
    local secs = number("dgf_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- Start the swing. C.StartAttack refuses without a living enemy target, when a
-- retreat is running, or when already swinging; only the toggle lives here.
local function attackIfNeeded()
    if not enabled("dgf_auto_attack") then return end
    C.StartAttack(target)
end

-- OPEN ON A TARGET WE ARE CLOSING ON: out of combat the tick would otherwise
-- only do housekeeping and the fight would begin when the mob reached us.
local function closingOnFoe()
    if not (target.exists and target.enemy) or target.dead then return false end
    local d = target.distance
    -- ISSUE 84: the object manager's distance (by guid) can miss and read 999 for a
    -- live target; then measure from the two positions (token pointer, reaches off).
    -- A real reading is never overruled, and an unmeasurable one is still 999.
    if not (type(d) == "number" and d < 999) then
        local ok, d2 = pcall(function() return target.distanceTo(player) end)
        d = ok and d2 or nil
    end
    if not (type(d) == "number" and d < 999 and d <= number("dgf_open_range", 25)) then return false end
    return true
end

-- === THIS BUNDLE'S SETTINGS, SNAPSHOT ONCE PER TICK =====================
-- Every gui.lua var is read exactly ONCE, here (plus the shared helpers above).
-- The fallback written at each read equals the gui.lua default.
local function cfg()
    return {
        lacerate      = enabled("dgf_lacerate"),
        lacerateWin   = number("dgf_lacerate_refresh", 3),
        lacerateStk   = number("dgf_lacerate_stacks", 5),
        lacerateTtd   = number("dgf_lacerate_min_ttd", 4),
        lacerateCleave = enabled("dgf_lacerate_cleave"),
        primalBite    = enabled("dgf_primal_bite"),
        faerieFire    = enabled("dgf_faerie_fire"),
        ffWindow      = number("dgf_ff_refresh", 3),
        pullFF        = enabled("dgf_pull_faerie_fire"),
        demoRoar      = enabled("dgf_demo_roar"),
        demoWindow    = number("dgf_demo_refresh", 3),
        demoMinFoes   = number("dgf_demo_min_foes", 1),
        maul          = enabled("dgf_maul"),
        maulRage      = number("dgf_maul_rage", 35),
        enrage        = enabled("dgf_enrage"),
        enrageRage    = number("dgf_enrage_rage", 10),
        swipe         = enabled("dgf_swipe"),
        cleaveMin     = number("dgf_cleave_min", 2),
        swipeMin      = number("dgf_swipe_min", 3),
        aoeRange      = number("dgf_aoe_range", 8),
        growl         = enabled("dgf_growl"),
        growlRange    = number("dgf_growl_range", 10),
        taunt         = number("dgf_taunt_min_group", 2),
        tauntOthers   = enabled("dgf_taunt_others"),
        croar         = enabledOff("dgf_challenging_roar"),
        croarMin      = number("dgf_challenging_roar_min", 3),
        charge        = enabled("dgf_feral_charge"),
        chargeMin     = number("dgf_charge_min", 8),
        chargeMax     = number("dgf_charge_max", 25),
        bash          = enabledOff("dgf_bash_interrupt"),
        barkskin      = enabled("dgf_barkskin"),
        barkskinHp    = number("dgf_barkskin_hp", 95),
        frenzied      = enabled("dgf_frenzied_regen"),
        frenziedHp    = number("dgf_frenzied_hp", 40),
        frenziedRage  = number("dgf_frenzied_min_rage", 10),
        bearForm      = enabled("dgf_bear_form"),
        motw          = enabled("dgf_motw"),
        gift          = enabledOff("dgf_gift"),
        thorns        = enabled("dgf_thorns"),
        autoEngage    = enabled("dgf_auto_engage"),
    }
end

local function inGroup(minSize)
    return (C.GroupSize() or 0) >= minSize
end

-- === SURVIVAL ===========================================================
-- Method: "Barkskin is now usable in Shapeshift Form ... use this early and
-- often". Frenzied Regeneration is a percentage heal now, for dungeons and
-- solo; it spends the rage bar, so it is gated on having some.
local function survival(cf, inCombat)
    if not inCombat then return false end
    local hp = playerHp()
    if hp == nil then return false end
    if cf.barkskin and hp <= cf.barkskinHp and S.barkskin:Known() and buffMissing(S.barkskin)
        and S.barkskin:Cast(player) then return true end
    if cf.frenzied and hp <= cf.frenziedHp and S.frenziedRegen:Known() and formKind() == "bear" then
        local r = rageNow()
        if (r == nil or r >= cf.frenziedRage) and S.frenziedRegen:Cast(player) then return true end
    end
    return false
end

-- === FORM ===============================================================
-- The tank lives in Bear (Dire Bear where known). Shifting from another form
-- replaces it in one cast.
local function formStep(cf)
    if not cf.bearForm then return false end
    local want = bearSpell()
    if not want then return false end
    local kind = formKind()
    if kind == nil or kind == "bear" then return false end
    -- A form we cannot name used to hold us in it for good. Bear replaces it --
    -- out of the water only, where it may be Aquatic and we would drown.
    if kind == "other" and swimmingNow() ~= false then return false end
    return shiftTo(want)
end

-- === THREAT =============================================================
-- Growl what is NOT on me. target.aggro / unit.aggro are three-valued: only a
-- CONFIRMED false (a real answer from the threat read) taunts; nil, "the read
-- was refused", never does.
local function threatStep(cf, foesNearby)
    if not inGroup(cf.taunt) then return false end

    if cf.growl and S.growl:Known() and target.exists and target.aggro == false
        and S.growl:Cast(target) then return true end

    if cf.croar and S.challengingRoar:Known() then
        local loose = 0
        for _, u in ipairs(otherFoes(10)) do
            if u.aggro == false then loose = loose + 1 end
        end
        if target.aggro == false then loose = loose + 1 end
        if loose >= cf.croarMin and S.challengingRoar:Cast(player) then return true end
    end

    if cf.tauntOthers and cf.growl and S.growl:Known() and (foesNearby or 0) >= 2 then
        for _, u in ipairs(otherFoes(cf.growlRange)) do
            if u.aggro == false and S.growl:Cast(u) then return true end
        end
    end
    return false
end

-- === THE BEAR ROTATION ==================================================
-- Method's three lists, one function: the number of enemies in reach picks the
-- list, the order inside each is Method's.
local function bearCombat(cf)
    attackIfNeeded()

    local r = rageNow()
    local foes = nearbyFoes(cf.aoeRange)
    local count = foes or 0

    -- Enrage before the pull / when starved. It costs armour, so it is spent
    -- only on an empty bar.
    if cf.enrage and S.enrage:Known() and r ~= nil and r <= cf.enrageRage
        and S.enrage:Cast(player) then return true end

    if cf.charge and S.feralCharge:Known() then
        local d = target.distance
        if type(d) == "number" and d >= cf.chargeMin and d <= cf.chargeMax
            and S.feralCharge:Cast(target) then return true end
    end

    if cf.bash and S.bash:Known() and C.ShouldInterrupt(target)
        and S.bash:Cast(target) then return true end

    if threatStep(cf, count) then return true end

    local single = count < cf.cleaveMin            -- one target
    local cleave = (not single) and count < cf.swipeMin
    local pack   = count >= cf.swipeMin

    -- ST only: keep a 5-stack Lacerate from dropping. Everything below it is
    -- the list's own order.
    if single and cf.lacerate and S.lacerate:Known() and livesAtLeast(cf.lacerateTtd) then
        local stacks = target.debuffStacks(S.lacerate:Id())
        local left = auraLeft(S.lacerate, target)
        if stacks >= cf.lacerateStk and left ~= nil and left > 0 and left <= cf.lacerateWin
            and S.lacerate:Cast(target) then return true end
    end

    if cf.faerieFire and dotNeeded(S.faerieFire, cf.ffWindow) and S.faerieFire:Cast(target) then
        return true
    end

    -- Never miss a Primal Bite cooldown (Method). Not on a pack: Method's 3+
    -- list leaves it out.
    if cf.primalBite and not pack and S.primalBite:Known() and S.primalBite:Cast(target) then
        return true
    end

    if cf.demoRoar and count >= cf.demoMinFoes and dotNeeded(S.demoralizingRoar, cf.demoWindow)
        and S.demoralizingRoar:Cast(player) then return true end

    -- Filler. ST: Lacerate (building the stack). Cleave: a bleed on the primary,
    -- then Swipe. Pack: Swipe.
    if single and cf.lacerate and S.lacerate:Known() and livesAtLeast(cf.lacerateTtd)
        and S.lacerate:Cast(target) then return true end
    if cleave and cf.lacerateCleave and S.lacerate:Known() and dotNeeded(S.lacerate, 0)
        and S.lacerate:Cast(target) then return true end
    if (cleave or pack) and cf.swipe and S.swipe:Known() and S.swipe:Cast(target) then
        return true
    end

    -- Dump rage over Method's 35.
    if cf.maul and (r == nil or r > cf.maulRage) and S.maul:Cast(target) then return true end
    return false
end

-- === OUT OF COMBAT ======================================================
local function outOfCombat(cf)
    if canCast() then
        local mark = (cf.gift and S.giftOfTheWild:Known() and S.giftOfTheWild) or S.markOfTheWild
        if cf.motw and buffMissing(mark, { S.giftOfTheWild, S.markOfTheWild })
            and mark:Cast(player) then return true end
        if cf.thorns and S.thorns:Known() and buffMissing(S.thorns)
            and S.thorns:Cast(player) then return true end
    end
    return false
end

-- === THE TICK ===========================================================
druid:Init(function()
    local cf = cfg()
    noteTargetChange()

    local engageMob
    if cf.autoEngage then
        engageMob = findAttacker(defendTokens())
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    local inCombat = player.combat or (engageMob ~= nil)
    if survival(cf, inCombat) then return end

    if not player.combat and not engageMob and not closingOnFoe() then
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
        if player.mounted ~= false then return end
        -- Buffs need a casting form, so they run BEFORE the shift into Bear.
        if outOfCombat(cf) then return end
        formStep(cf)
        return
    end

    if formStep(cf) then return end
    if not (target.exists and target.enemy) or target.dead then return end

    -- Pull: Faerie Fire from range (Method: "Cast Faerie Fire" on the pull). It
    -- is also in the list below; this is only the out-of-combat opener.
    if not player.combat and cf.pullFF and dotNeeded(S.faerieFire, 0)
        and S.faerieFire:Cast(target) then return end

    if C.FleeStop and C.FleeStop.Act(target) then return end

    local kind = formKind()
    if kind == "bear" or kind == nil then
        bearCombat(cf)
    else
        attackIfNeeded()
    end
end)

return druid
