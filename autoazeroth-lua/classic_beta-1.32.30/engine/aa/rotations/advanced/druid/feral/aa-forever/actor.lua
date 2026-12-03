-- Feral Druid DPS (AA Forever) -- actor.lua
--
-- Feral Druid DPS for WoW Forever (classic_beta).
--
-- SOURCE: Method WoW Forever Feral Druid DPS, /rotation-and-playstyle and /talents (patch 1.60.1, 4 Nov 2026).
-- Mono-cat single target, top to bottom:
--   1 Maintain Faerie Fire                2 Ferocious Bite at 4-5 combo points while Rip has time and the
--   energy pool is met (75/70, 45/40 with Clearcasting)     3 Shifting Power on cooldown if it cannot overcap
--   (<= 55 energy)     4 Shred on an Omen of Clarity proc     5 Maintain Rip (4 points is acceptable)
--   6 Maintain Rake, never overwrite     7 spend excess energy on Shred (Claw when you cannot be behind).
-- Hybrid cat/bear uses Claw as the filler, Bite at 90/70 (35 with Clearcasting), Shifting Power <= 53, a 4 s Rip
-- window. The two builds are two columns of settings and a dropdown; both columns are Method's numbers.
-- General AoE: Shifting Power below 55 energy, Rip on the priority target, Rake on as many targets as possible,
-- builder when Rake is up everywhere.
--
-- SHRED NEEDS YOU BEHIND THE TARGET. target.facing(player, 200) answers "is the target's front cone on me"; "not
-- that" is certainly behind. nil (unreadable) falls back to Claw, which is always legal. The rotation does not
-- walk you round the mob: movement belongs to the mover.
--
-- WHAT IS NOT IMPLEMENTED, AND WHY
--   Hybrid off-tank bear swapping: Method's hybrid is a build, not a bot behaviour; the bear rotation is the
--     Feral Tank bundle.
--   Tiger's Fury: Method's Forever priority does not use it, and its Forever effect is unverified (off by default).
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
        AA.Log:Error("Rotation", "Feral Druid DPS (AA Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- Framework functions this bundle calls. A bundle can be published separately
-- from the engine, so say so once at load instead of throwing inside every tick.
if type(C.ShouldInterrupt) ~= "function" or type(C.StartAttack) ~= "function"
    or type(C.GroupSize) ~= "function" or type(C.MayTarget) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Feral Druid DPS (AA Forever) needs a newer engine (Classic framework), so it was not loaded.")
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
    if not force and (now - lastShiftAt) < number("dff_shift_gap", 3) then return false end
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
    if not force and (now - lastShiftAt) < number("dff_shift_gap", 3) then return false end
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
    if not enabled("dff_engage_party") then return out end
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
    if not enabled("dff_face_when_attacked") then return nil end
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
    local secs = number("dff_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- Start the swing. C.StartAttack refuses without a living enemy target, when a
-- retreat is running, or when already swinging; only the toggle lives here.
local function attackIfNeeded()
    if not enabled("dff_auto_attack") then return end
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
    if not (type(d) == "number" and d < 999 and d <= number("dff_open_range", 25)) then return false end
    return true
end

-- === THIS BUNDLE'S SETTINGS, SNAPSHOT ONCE PER TICK =====================
-- Every gui.lua var is read exactly ONCE, here (plus the shared helpers above).
-- The fallback written at each read equals the gui.lua default.
local function cfg()
    return {
        hybrid        = setting("dff_style", "mono") == "hybrid",
        filler        = setting("dff_filler", "auto"),
        shredUnknown  = enabledOff("dff_shred_unknown_position"),
        faerieFire    = enabled("dff_faerie_fire"),
        ffWindow      = number("dff_ff_refresh", 2),
        bite          = enabled("dff_ferocious_bite"),
        mBite4        = number("dff_mono_bite4_energy", 75),
        mBite5        = number("dff_mono_bite5_energy", 70),
        mBiteCc4      = number("dff_mono_bite4_clearcast", 45),
        mBiteCc5      = number("dff_mono_bite5_clearcast", 40),
        mSp           = number("dff_mono_sp_energy", 55),
        mRipWin       = number("dff_mono_rip_window", 3),
        hBite4        = number("dff_hybrid_bite4_energy", 90),
        hBite5        = number("dff_hybrid_bite5_energy", 70),
        hBiteCc5      = number("dff_hybrid_bite5_clearcast", 35),
        hSp           = number("dff_hybrid_sp_energy", 53),
        hRipWin       = number("dff_hybrid_rip_window", 4),
        shiftingPower = enabled("dff_shifting_power"),
        shredOmen     = enabled("dff_shred_omen"),
        rip           = enabled("dff_rip"),
        ripMinCp      = number("dff_rip_min_cp", 4),
        ripRefresh    = number("dff_rip_refresh", 1.5),
        ripTtd        = number("dff_rip_min_ttd", 8),
        rake          = enabled("dff_rake"),
        rakeTtd       = number("dff_rake_min_ttd", 5),
        tigersFury    = enabledOff("dff_tigers_fury"),
        aoe           = enabled("dff_aoe"),
        aoeMin        = number("dff_aoe_min_targets", 3),
        aoeRange      = number("dff_aoe_range", 8),
        rakeOthers    = enabled("dff_rake_others"),
        rakeOthersMax = number("dff_rake_others_max", 4),
        charge        = enabled("dff_feral_charge"),
        chargeMin     = number("dff_charge_min", 8),
        chargeMax     = number("dff_charge_max", 25),
        prowl         = enabledOff("dff_prowl"),
        pounce        = enabledOff("dff_pounce"),
        catForm       = enabled("dff_cat_form"),
        barkskin      = enabled("dff_barkskin"),
        barkskinHp    = number("dff_barkskin_hp", 50),
        cower         = enabledOff("dff_cower"),
        shiftToHeal   = enabledOff("dff_shift_to_heal"),
        emergencyHp   = number("dff_emergency_hp", 25),
        recoverHp     = number("dff_recover_hp", 60),
        regrowth      = enabled("dff_regrowth"),
        rejuv         = enabled("dff_rejuv"),
        motw          = enabled("dff_motw"),
        thorns        = enabledOff("dff_thorns"),
        autoEngage    = enabled("dff_auto_engage"),
    }
end

-- Am I behind the target? Shred needs it. true / false / nil = cannot tell.
-- target.facing(player, cone) asks whether the TARGET's front cone covers me;
-- a 200 degree cone means "certainly in front", so `not` of it is "certainly
-- behind" with a 10 degree margin each side of the 180 the client enforces.
local function behindTarget()
    if not target.exists then return nil end
    local f = target.facing(player, 200)
    if f == nil then return nil end
    return not f
end

-- The guide's two builds differ ONLY in these numbers, so they are data.
local function rules(cf)
    if cf.hybrid then
        return { bite4 = cf.hBite4, bite5 = cf.hBite5, cc4 = cf.hBite4, cc5 = cf.hBiteCc5,
            sp = cf.hSp, ripWindow = cf.hRipWin }
    end
    return { bite4 = cf.mBite4, bite5 = cf.mBite5, cc4 = cf.mBiteCc4, cc5 = cf.mBiteCc5,
        sp = cf.mSp, ripWindow = cf.mRipWin }
end

-- === SURVIVAL ===========================================================
local function survival(cf, inCombat)
    local hp = playerHp()
    if hp == nil then return false end

    -- Barkskin works in every form now (Method tank guide), costs no form.
    if inCombat and cf.barkskin and hp <= cf.barkskinHp
        and S.barkskin:Known() and buffMissing(S.barkskin)
        and S.barkskin:Cast(player) then
        return true
    end

    local kind = formKind()
    -- OFF by default: a cat has no heal, and raiding ferals live by the guide's
    -- "never leave Cat Form". Opt-in panic button for solo play.
    if cf.shiftToHeal and hp <= cf.emergencyHp and (kind == "cat" or kind == "bear") then
        if leaveForm(true) then return true end
    end

    if cf.shiftToHeal and canHeal() and hp < cf.recoverHp then
        local still = not player.moving
        if still and cf.regrowth and buffMissing(S.regrowth) and S.regrowth:Cast(player) then return true end
        if cf.rejuv and buffMissing(S.rejuvenation) and S.rejuvenation:Cast(player) then return true end
    end
    return false
end

-- === FORM ===============================================================
-- Cat is the only form this bundle fights in. Casting Cat Form from another
-- form replaces it, so a Moonkin or Bear arrival is one shift, not two.
local function formStep(cf)
    if not cf.catForm or not S.catForm:Known() then return false end
    local kind = formKind()
    if kind == nil or kind == "cat" then return false end
    -- A form we cannot name used to hold us in it for good. Cat Form replaces it
    -- -- out of the water only, where it may be Aquatic and we would drown.
    if kind == "other" and swimmingNow() ~= false then return false end
    -- Healing back up (opt-in): stay a caster until health recovers.
    if cf.shiftToHeal and kind == "caster" then
        local hp = playerHp()
        if hp ~= nil and hp < cf.recoverHp then return false end
    end
    return shiftTo(S.catForm)
end

-- === THE CAT ROTATION ===================================================
-- Rake on every other target in reach. Cast BY TOKEN so the selection stays on
-- the priority target; the framework turns us for it.
local function rakeOthers(cf, e)
    if not (cf.aoe and cf.rakeOthers and cf.rake) then return false end
    if e ~= nil and e < 35 then return false end            -- keep the energy for the main list
    -- Only when it really is a pack. An unreadable count (nil) is NOT a pack.
    if (nearbyFoes(cf.aoeRange) or 0) < cf.aoeMin then return false end
    local foes = otherFoes(6)
    local limit = #foes
    if limit > cf.rakeOthersMax then limit = cf.rakeOthersMax end
    for i = 1, limit do
        local u = foes[i]
        if livesAtLeast(cf.rakeTtd, u) and dotNeeded(S.rake, 0, u) and S.rake:Cast(u) then
            return true
        end
    end
    return false
end

local function catCombat(cf)
    attackIfNeeded()

    local cp = comboPoints()
    local e = energyNow()
    local cc = procUp(IDS.clearcasting)          -- Omen of Clarity: the next ability is free
    local r = rules(cf)

    -- Stealth opener, only if the user asked for one.
    if cf.pounce and player.stealthed == true and S.pounce:Known() and S.pounce:Cast(target) then
        return true
    end

    -- Feral Charge in Cat Form is a leap that lands behind the target (Method).
    if cf.charge and S.feralCharge:Known() then
        local d = target.distance
        if type(d) == "number" and d >= cf.chargeMin and d <= cf.chargeMax
            and S.feralCharge:Cast(target) then return true end
    end

    -- Threat dump, group play only, and only on a CONFIRMED "I hold aggro".
    if cf.cower and S.cower:Known() and (C.GroupSize() or 0) > 1 and target.aggro == true
        and S.cower:Cast(target) then return true end

    if cf.tigersFury and S.tigersFury:Known() and buffMissing(S.tigersFury)
        and S.tigersFury:Cast(player) then return true end

    -- 1. Maintain Faerie Fire (baseline in every form on Forever).
    if cf.faerieFire and dotNeeded(S.faerieFire, cf.ffWindow) and S.faerieFire:Cast(target) then
        return true
    end

    -- Rip state. nil = absent; 0 = up, no clock; a number = seconds left.
    local ripLeft = auraLeft(S.rip, target)
    local ripKnown = S.rip:Known()

    -- 2. Ferocious Bite at 4-5 points, pooled, while Rip has time left. A Rip
    --    with no readable clock is NOT proof of time left, so it does not count.
    if cf.bite and S.ferociousBite:Known() and cp >= 4 then
        local ripOk = (not ripKnown) or (ripLeft ~= nil and ripLeft >= r.ripWindow)
        if ripOk then
            local need
            if cp >= 5 then need = cc and r.cc5 or r.bite5
            else need = cc and r.cc4 or r.bite4 end
            if e ~= nil and e >= need and S.ferociousBite:Cast(target) then return true end
        end
    end

    -- 3. Shifting Power on cooldown, as long as it cannot overcap energy.
    if cf.shiftingPower and S.shiftingPower:Known() and e ~= nil and e <= r.sp
        and S.shiftingPower:Cast(player) then return true end

    local behind = behindTarget()
    local canShred = S.shred:Known() and (behind == true or (behind == nil and cf.shredUnknown))

    -- 4. Shred on an Omen of Clarity proc (Claw when I cannot get behind).
    if cf.shredOmen and cc then
        if canShred and S.shred:Cast(target) then return true end
        if S.claw:Known() and S.claw:Cast(target) then return true end
    end

    -- 5. Maintain Rip. 4 points scale like 5, so a 4-point Rip beats lost uptime.
    if cf.rip and ripKnown and cp >= cf.ripMinCp and livesAtLeast(cf.ripTtd)
        and dotNeeded(S.rip, cf.ripRefresh) and S.rip:Cast(target) then return true end

    -- 6. Maintain Rake -- NEVER overwrite a live one (window 0 = only when gone).
    if cf.rake and S.rake:Known() and livesAtLeast(cf.rakeTtd)
        and dotNeeded(S.rake, 0) and S.rake:Cast(target) then return true end
    if rakeOthers(cf, e) then return true end

    -- 7. Spend the rest on the builder. At 5 points a builder is wasted, so a
    --    full bar of points WAITS for the bite's energy instead.
    if cp >= 5 and cf.bite and S.ferociousBite:Known() then return false end
    local useShred
    if cf.filler == "shred" then useShred = true
    elseif cf.filler == "claw" then useShred = false
    else useShred = not cf.hybrid end
    if useShred and canShred and S.shred:Cast(target) then return true end
    if S.claw:Known() and S.claw:Cast(target) then return true end
    return false
end

-- === OUT OF COMBAT ======================================================
local function outOfCombat(cf)
    -- Buffs need a casting form; the cat will not shift out for them.
    if canCast() then
        if cf.motw and buffMissing(S.markOfTheWild, { S.giftOfTheWild })
            and S.markOfTheWild:Cast(player) then return true end
        if cf.thorns and S.thorns:Known() and buffMissing(S.thorns)
            and S.thorns:Cast(player) then return true end
    end
    if cf.prowl and S.prowl:Known() and formKind() == "cat" and buffMissing(S.prowl)
        and S.prowl:Cast(player) then return true end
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
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    if (inCombat or player.mounted == false) and survival(cf, inCombat) then return end

    if not player.combat and not engageMob and not closingOnFoe() then
        if player.mounted ~= false then return end
        if outOfCombat(cf) then return end
        formStep(cf)
        return
    end

    if formStep(cf) then return end
    if not (target.exists and target.enemy) or target.dead then return end
    if C.FleeStop and C.FleeStop.Act(target) then return end

    local kind = formKind()
    if kind == "cat" or kind == nil then
        catCombat(cf)
    else
        attackIfNeeded()
    end
end)

return druid
