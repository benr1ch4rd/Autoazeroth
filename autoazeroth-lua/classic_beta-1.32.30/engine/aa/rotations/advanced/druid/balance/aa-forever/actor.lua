-- Balance Druid (AA Forever) -- actor.lua
--
-- Balance Druid for WoW Forever (classic_beta).
--
-- SOURCE: Method WoW Forever Balance Druid, /rotation-and-playstyle and /talents (patch 1.60.1, 4 Nov 2026).
-- Method's single-target list, top to bottom:
--   Elune's Light (Night Elf) -> Moonfire if missing -> Insect Swarm if missing -> Starfire if Eclipse is
--   active -> Wrath.            Before the pull: Wrath twice (the generic opener below does that).
-- 2-3 targets: the same, with both dots kept on every target, Starfire/Wrath on the priority target.
-- 4-5 targets: the dots on every target, then Hurricane.   6+ targets: Hurricane only.
-- Alternative: a mana-positive rotation that never casts Starfire without an Omen of Clarity proc (about 10%
-- less damage). Both exist here as settings.
--
-- WHAT IS NOT IMPLEMENTED, AND WHY
--   Read Leyline (High Order Skyborne, 5 s before the pull): no id found in class_spells.lua, and a timed
--     pre-pull action needs a pull countdown this framework does not have.
--   Cat Form + Dash to reposition: movement belongs to the mover, not the rotation.
--   Dispels (Remove Curse / Abolish Poison): the aura layer reports by spell id, not dispel type.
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
        AA.Log:Error("Rotation", "Balance Druid (AA Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- Framework functions this bundle calls. A bundle can be published separately
-- from the engine, so say so once at load instead of throwing inside every tick.
if type(C.ShouldInterrupt) ~= "function" or type(C.StartAttack) ~= "function"
    or type(C.GroupSize) ~= "function" or type(C.MayTarget) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Balance Druid (AA Forever) needs a newer engine (Classic framework), so it was not loaded.")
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
    if not force and (now - lastShiftAt) < number("dbf_shift_gap", 3) then return false end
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
-- know) used to have NO way out, and a caster held in it never cast again
-- (2026-11-29, tester: "stuck in shapeshift form as a druid"). The client's own
-- cancel, through the protected table, needs no name. Only on a form index that
-- READS above 0, and never in the water (an unnamed form may be Aquatic).
local function cancelForm(force, anyWater)
    local idx = player.formIndex
    if type(idx) ~= "number" or idx <= 0 then return false end
    -- anyWater: a NAMED form the caller chose to leave (Aquatic in combat); the water guard
    -- is for a form we cannot name, which may be Aquatic.
    if not anyWater and swimmingNow() ~= false then return false end
    local now = (GetTime and GetTime()) or 0
    if not force and (now - lastShiftAt) < number("dbf_shift_gap", 3) then return false end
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
    if not enabled("dbf_engage_party") then return out end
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
    if not enabled("dbf_face_when_attacked") then return nil end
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
    local secs = number("dbf_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- Start the swing. C.StartAttack refuses without a living enemy target, when a
-- retreat is running, or when already swinging; only the toggle lives here.
local function attackIfNeeded()
    if not enabled("dbf_auto_attack") then return end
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
    if not (type(d) == "number" and d < 999 and d <= number("dbf_open_range", 30)) then return false end
    return true
end

-- === THIS BUNDLE'S SETTINGS, SNAPSHOT ONCE PER TICK =====================
-- Every gui.lua var is read exactly ONCE, here (plus the shared helpers above).
-- The fallback written at each read equals the gui.lua default.
local function cfg()
    return {
        wrath         = enabled("dbf_wrath"),
        starfire      = enabled("dbf_starfire"),
        moonfire      = enabled("dbf_moonfire"),
        insectSwarm   = enabled("dbf_insect_swarm"),
        eclipseSF     = enabled("dbf_eclipse_starfire"),
        manaPositive  = enabledOff("dbf_mana_positive"),
        dotTtd        = number("dbf_dot_min_ttd", 8),
        dotWindow     = number("dbf_dot_refresh", 2),
        moonfireMove  = enabled("dbf_moonfire_moving"),
        manaFloor     = number("dbf_mana_floor", 5),
        starfireTtd   = number("dbf_starfire_min_ttd", 3),
        aoe           = enabled("dbf_aoe"),
        dotOthers     = enabled("dbf_dot_others"),
        dotOthersMax  = number("dbf_dot_others_max", 4),
        dotOthersYd   = number("dbf_dot_others_range", 30),
        hurricane     = enabled("dbf_hurricane"),
        hurricaneMin  = number("dbf_hurricane_min", 4),
        hurricaneOnly = number("dbf_hurricane_only", 6),
        aoeRange      = number("dbf_aoe_range", 12),
        hurricaneMana = number("dbf_hurricane_mana", 25),
        innervate     = enabled("dbf_innervate"),
        innervateMana = number("dbf_innervate_mana", 25),
        elunesLight   = enabled("dbf_elunes_light"),
        moonkin       = enabled("dbf_moonkin"),
        shiftInCombat = enabled("dbf_shift_in_combat"),
        shiftToHeal   = enabled("dbf_shift_to_heal"),
        emergencyHp   = number("dbf_emergency_hp", 30),
        barkskin      = enabled("dbf_barkskin"),
        barkskinHp    = number("dbf_barkskin_hp", 50),
        regrowth      = enabled("dbf_regrowth"),
        regrowthHp    = number("dbf_regrowth_hp", 45),
        rejuv         = enabled("dbf_rejuv"),
        rejuvHp       = number("dbf_rejuv_hp", 65),
        grasp         = enabledOff("dbf_natures_grasp"),
        roots         = enabledOff("dbf_roots"),
        rootsRange    = number("dbf_roots_range", 10),
        motw          = enabled("dbf_motw"),
        gift          = enabledOff("dbf_gift"),
        thorns        = enabledOff("dbf_thorns"),
        faerieFire    = enabledOff("dbf_faerie_fire"),
        autoEngage    = enabled("dbf_auto_engage"),
    }
end

-- === SURVIVAL ===========================================================
-- Barkskin is instant, costs no form and works in every form, so it is the
-- cheapest answer; the heals need a form that can cast and a still caster
-- (Regrowth has a cast time, Rejuvenation does not).
local function survival(cf, inCombat)
    local hp = playerHp()
    if hp == nil then return false end

    if inCombat and cf.barkskin and hp <= cf.barkskinHp
        and S.barkskin:Known() and buffMissing(S.barkskin)
        and S.barkskin:Cast(player) then
        return true
    end

    -- Moonkin cannot heal. The panic shift is forced past the gap: the gap is
    -- an anti-churn backstop, not a reason to die with a heal available.
    if cf.shiftToHeal and hp <= cf.emergencyHp and formKind() == "moonkin" then
        if leaveForm(true) then return true end
    end

    if not canHeal() then return false end
    local still = not player.moving
    if still and cf.regrowth and hp <= cf.regrowthHp and buffMissing(S.regrowth)
        and S.regrowth:Cast(player) then
        return true
    end
    if cf.rejuv and hp <= cf.rejuvHp and buffMissing(S.rejuvenation)
        and S.rejuvenation:Cast(player) then
        return true
    end
    return false
end

-- === FORM ===============================================================
-- Balance never fights from Bear or Cat. Moonkin is the one form it wants: the
-- raid-wide spell crit aura, and a talent point is already spent on it.
local function formStep(cf, inCombat)
    local kind = formKind()
    if kind == nil then return false end                 -- cannot tell: never guess
    -- A form we cannot name blocks every cast; cancelForm keeps it in the water.
    if kind == "other" then return leaveForm() end
    if kind == "travel" then
        if inCombat or not player.moving then return leaveForm() end
        return false
    end
    if kind == "bear" or kind == "cat" then
        if inCombat or not player.moving then return leaveForm() end
        return false
    end
    local want = cf.moonkin and S.moonkinForm:Known()
    if want and kind == "caster" then
        if inCombat and not cf.shiftInCombat then return false end
        -- DO NOT SHIFT BACK INTO TROUBLE: while the emergency threshold is
        -- breached survival() has just left Moonkin to heal.
        local hp = playerHp()
        if hp ~= nil and hp <= cf.emergencyHp then return false end
        return shiftTo(S.moonkinForm)
    end
    if not want and kind == "moonkin" then return leaveForm() end
    return false
end

-- === MANA ===============================================================
local function manaStep(cf)
    if not cf.innervate or not S.innervate:Known() then return false end
    local m = manaPct()
    if m == nil or m > cf.innervateMana then return false end
    if not buffMissing(S.innervate) then return false end
    return S.innervate:Cast(player)
end

-- === THE ROTATION =======================================================
-- Spread the two dots to the other targets in melee-of-the-pack range. The
-- priority target (the selected one) is handled by the main list; these are
-- cast BY TOKEN so the selection never changes.
local function spreadDots(cf)
    if not cf.dotOthers then return false end
    local foes = otherFoes(cf.dotOthersYd)
    local limit = #foes
    if limit > cf.dotOthersMax then limit = cf.dotOthersMax end
    for i = 1, limit do
        local u = foes[i]
        if livesAtLeast(cf.dotTtd, u) then
            if cf.moonfire and dotNeeded(S.moonfire, cf.dotWindow, u)
                and S.moonfire:Cast(u) then return true end
            if cf.insectSwarm and dotNeeded(S.insectSwarm, cf.dotWindow, u)
                and S.insectSwarm:Cast(u) then return true end
        end
    end
    return false
end

local function casterCombat(cf)
    -- A channel (Hurricane) or a cast in flight must never be cancelled by the
    -- next global; the framework refuses mid-cast anyway, this saves the walk.
    if player.channeling then return true end

    local cc = procUp(IDS.clearcasting)          -- Omen of Clarity: the next spell is free
    local m = manaPct()
    local manaOk = cc or m == nil or m >= cf.manaFloor
    if not manaOk then
        -- Out of mana is still a fight: the swing is free.
        attackIfNeeded()
        return false
    end

    -- Night Elf racial (guide step one). Single-sourced id, Known()-gated.
    if cf.elunesLight and S.eluneLight:Known() and S.eluneLight:Cast(player) then return true end

    -- Faerie Fire: armour reduction for the melee in the group. Not in Method's
    -- Balance priority, so it ships off.
    if cf.faerieFire and dotNeeded(S.faerieFire, 3) and S.faerieFire:Cast(target) then return true end

    local foes = nearbyFoes(cf.aoeRange)
    local count = foes or 0
    local moving = player.moving
    local hurrWanted = cf.aoe and cf.hurricane and S.hurricane:Known()
        and (cc or m == nil or m >= cf.hurricaneMana)

    -- 6+ targets: Hurricane and nothing else (guide).
    if hurrWanted and count >= cf.hurricaneOnly and not moving then
        if S.hurricane:AoECast(target) then return true end
    end

    -- Dots on the selected target. Moving, only instants are legal, so Moonfire
    -- is also the one nuke there is: the time-to-die gate is waived for it.
    local ttdOk = livesAtLeast(cf.dotTtd)
    local mfOk = ttdOk or (moving and cf.moonfireMove)
    if cf.moonfire and mfOk and dotNeeded(S.moonfire, cf.dotWindow)
        and S.moonfire:Cast(target) then return true end
    if cf.insectSwarm and ttdOk and dotNeeded(S.insectSwarm, cf.dotWindow)
        and S.insectSwarm:Cast(target) then return true end

    -- 2-5 targets: keep the dots on every target.
    if cf.aoe and count >= 2 and spreadDots(cf) then return true end

    -- 4-5 targets: Hurricane on top of the dots.
    if hurrWanted and count >= cf.hurricaneMin and not moving then
        if S.hurricane:AoECast(target) then return true end
    end

    if moving then return false end

    -- Roots and Grasp are the kite tools; both ship off for a stationary caster.
    if cf.grasp and (foes or 0) >= 1 and S.naturesGrasp:Known()
        and buffMissing(S.naturesGrasp) and S.naturesGrasp:Cast(player) then return true end
    if cf.roots and target.exists then
        local d = target.distance
        if type(d) == "number" and d <= cf.rootsRange and dotNeeded(S.entanglingRoots, 0)
            and S.entanglingRoots:Cast(target) then return true end
    end

    -- Starfire is the big hit; Eclipse (and Omen of Clarity) is what makes it
    -- worth the long cast. Mana-positive mode casts it ONLY on a free proc.
    if cf.starfire and S.starfire:Known() and livesAtLeast(cf.starfireTtd) then
        local useSF
        if cf.manaPositive then useSF = cc
        elseif cf.eclipseSF then useSF = cc or procUp(IDS.eclipse)
        else useSF = true end
        if useSF and S.starfire:Cast(target) then return true end
    end

    if cf.wrath and S.wrath:Cast(target) then return true end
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

    -- Engage before the combat gate: when a party member pulls we are not in
    -- combat yet, and that is exactly when a target should be picked.
    local engageMob
    if cf.autoEngage then
        engageMob = findAttacker(defendTokens())
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    local inCombat = player.combat or (engageMob ~= nil)

    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    if (inCombat or player.mounted == false) and survival(cf, inCombat) then return end

    if not player.combat and not engageMob and not closingOnFoe() then
        if player.mounted ~= false then return end
        if formStep(cf, false) then return end
        outOfCombat(cf)
        return
    end

    if formStep(cf, true) then return end
    if manaStep(cf) then return end

    if not (target.exists and target.enemy) or target.dead then return end

    -- A runner is stopped before it fetches its friends (Settings > Combat).
    if C.FleeStop and C.FleeStop.Act(target) then return end

    if canCast() then casterCombat(cf) end

end)

return druid
