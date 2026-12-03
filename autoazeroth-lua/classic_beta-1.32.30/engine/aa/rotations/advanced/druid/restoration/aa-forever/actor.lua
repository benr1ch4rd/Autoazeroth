-- Restoration Druid (AA Forever) -- actor.lua
--
-- Restoration Druid for WoW Forever (classic_beta).
--
-- SOURCE: Method WoW Forever Restoration Druid, /rotation-and-playstyle and /talents (patch 1.60.1, 4 Nov 2026).
-- Method gives no fixed rotation: "anticipate incoming damage, maintain healing on important targets, choose the
-- right spell". This is a triage list over the group, lowest health first:
--   1 Nature's Swiftness then Healing Touch (emergency)   2 Swiftmend on a target carrying my HoT
--   3 Tranquility when enough are hurt     4 Wild Growth (by default only on an Omen of Clarity proc)
--   5 Healing Touch / Regrowth by threshold (a free Omen cast raises the bar)     6 Rejuvenation blanket + on
--   the focus     Wrath in downtime to fish for Omen of Clarity procs, always at max rank, because Method warns
--   a downranked spell may not trigger it. Innervate for mana.
--
-- The focus unit is treated as the tank (the framework cannot tell roles: UnitGroupRolesAssigned answers DAMAGER
-- for everyone solo, client-api.md [CBAPI-11]). Aura reads on friends in combat come from the combat log
-- tracker, so "my Rejuvenation is on him" is only known for HoTs this session watched land.
--
-- WHAT IS NOT IMPLEMENTED, AND WHY
--   Dispels: the aura layer reports by spell id, not dispel type.
--   Downranking: Method says it is not yet understood on Forever; the framework casts the best rank.
--   Lifebloom / Nourish / Efflorescence / Living Seed: Season-of-Discovery runes present in the data, not handed
--     out by this build.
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
        AA.Log:Error("Rotation", "Restoration Druid (AA Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- Framework functions this bundle calls. A bundle can be published separately
-- from the engine, so say so once at load instead of throwing inside every tick.
if type(C.ShouldInterrupt) ~= "function" or type(C.StartAttack) ~= "function"
    or type(C.GroupSize) ~= "function" or type(C.MayTarget) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Restoration Druid (AA Forever) needs a newer engine (Classic framework), so it was not loaded.")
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
    if not force and (now - lastShiftAt) < number("drf_shift_gap", 3) then return false end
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
-- know) used to have NO way out, and a healer held in it never healed again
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
    if not force and (now - lastShiftAt) < number("drf_shift_gap", 3) then return false end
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

-- === THIS BUNDLE'S SETTINGS, SNAPSHOT ONCE PER TICK =====================
-- Every gui.lua var is read exactly ONCE, here (plus the shared helpers above).
-- The fallback written at each read equals the gui.lua default.
local function cfg()
    return {
        healingTouch  = enabled("drf_healing_touch"),
        htHp          = number("drf_ht_hp", 60),
        rejuv         = enabled("drf_rejuvenation"),
        rejuvHp       = number("drf_rejuv_hp", 88),
        rejuvWin      = number("drf_rejuv_refresh", 2),
        rejuvFocus    = enabled("drf_rejuv_focus"),
        regrowth      = enabled("drf_regrowth"),
        regrowthHp    = number("drf_regrowth_hp", 50),
        regrowthWin   = number("drf_regrowth_refresh", 2),
        swiftmend     = enabled("drf_swiftmend"),
        swiftmendHp   = number("drf_swiftmend_hp", 45),
        ns            = enabled("drf_natures_swiftness"),
        nsHp          = number("drf_ns_hp", 25),
        tranq         = enabled("drf_tranquility"),
        tranqHp       = number("drf_tranq_hp", 45),
        tranqMin      = number("drf_tranq_min", 3),
        wg            = enabled("drf_wild_growth"),
        wgHp          = number("drf_wg_hp", 75),
        wgMin         = number("drf_wg_min", 3),
        wgClearcast   = enabled("drf_wg_clearcast_only"),
        ccHp          = number("drf_clearcast_hp", 90),
        focusPri      = enabled("drf_focus_priority"),
        focusHp       = number("drf_focus_hp", 80),
        range         = number("drf_heal_range", 40),
        skipAbove     = number("drf_skip_above_hp", 98),
        selfBias      = number("drf_self_bias", 0),
        movingInstant = enabled("drf_moving_instants"),
        innervate     = enabled("drf_innervate"),
        innervateMana = number("drf_innervate_mana", 30),
        wrath         = enabled("drf_wrath"),
        wrathHp       = number("drf_wrath_min_hp", 90),
        wrathMana     = number("drf_wrath_min_mana", 40),
        rebirth       = enabledOff("drf_rebirth"),
        rebirthMana   = number("drf_rebirth_min_mana", 30),
        oocHeal       = enabled("drf_ooc_heal"),
        oocHealHp     = number("drf_ooc_heal_hp", 80),
        motw          = enabled("drf_motw"),
        motwParty     = enabled("drf_motw_party"),
        gift          = enabledOff("drf_gift"),
        buffRange     = number("drf_buff_range", 30),
        thorns        = enabledOff("drf_thorns"),
        leaveForm     = enabled("drf_leave_form"),
        healPets      = enabledOff("drf_heal_pets"),
        includeSelf   = enabled("drf_include_self"),
        wgTarget      = setting("drf_wg_target", "lowest"),
    }
end

-- === WHO CAN BE HEALED ==================================================
local function groupTokens(cf)
    local out = {}
    local n = 0
    pcall(function() n = C.GroupSize() or 0 end)
    local raid = false
    pcall(function() raid = (IsInRaid and IsInRaid()) and true or false end)
    if n > 1 and raid then
        for i = 1, n do out[#out + 1] = "raid" .. i end
    else
        out[1] = "player"
        for i = 1, n - 1 do
            if i > 4 then break end
            out[#out + 1] = "party" .. i
        end
        if cf.healPets then
            out[#out + 1] = "pet"
            for i = 1, n - 1 do
                if i > 4 then break end
                out[#out + 1] = "partypet" .. i
            end
        end
    end
    return out
end

-- Every living, friendly, readable unit in reach, lowest health first. A unit
-- whose health CANNOT be read is left out of the ranking (we cannot tell it
-- needs a heal); a distance that cannot be read is NOT a reason to skip.
local function candidates(cf)
    local list = {}
    local tokens = groupTokens(cf)
    for i = 1, #tokens do
        local u = C.Unit(tokens[i])
        local isSelf = tokens[i] == "player" or (u.guid ~= nil and u.guid == player.guid)
        if u.exists and not u.dead and not u.enemy and (cf.includeSelf or not isSelf) then
            local hp = hpOf(u)
            local d = u.distance
            local inReach = not (type(d) == "number" and d < 999 and d > cf.range)
            if hp ~= nil and inReach and u.los ~= false then
                local rank = hp
                if isSelf then rank = rank - cf.selfBias end
                list[#list + 1] = { u = u, hp = hp, rank = rank }
            end
            -- A group member fighting counts as combat even if we are not yet.
            if u.combat then list.anyCombat = true end
        end
    end
    table.sort(list, function(a, b) return a.rank < b.rank end)

    -- The focus (the tank, by convention) jumps the queue while it is hurt.
    if cf.focusPri then
        local f = C.Unit("focus")
        if f.exists and not f.dead and not f.enemy then
            local hp = hpOf(f)
            if hp ~= nil and hp <= cf.focusHp then
                table.insert(list, 1, { u = f, hp = hp, rank = -1, focus = true })
            end
        end
    end
    return list
end

-- Does this unit carry one of MY heal-over-time spells? (Swiftmend's need.)
local function hasMyHot(u)
    return S.rejuvenation:BuffPresent(u) ~= nil or S.regrowth:BuffPresent(u) ~= nil
end

-- === HEALING ============================================================
local function healStep(cf, inCombat, list)
    if #list == 0 then return false end
    local low = list[1]
    local moving = player.moving
    local cc = procUp(IDS.clearcasting)             -- Omen of Clarity: the next spell is free
    local instantOnly = moving and cf.movingInstant

    -- Out of combat: top the group up with one cheap direct heal, nothing else.
    if not inCombat then
        if cf.oocHeal and low.hp <= cf.oocHealHp and not moving and cf.healingTouch
            and S.healingTouch:Cast(low.u) then return true end
        return false
    end

    local nsUp = S.naturesSwiftness:Known() and procUp(IDS.naturesSwiftness)

    -- 1. EMERGENCY. Nature's Swiftness makes the next Healing Touch instant: arm
    --    it, and on the next tick the big heal goes out with no cast time.
    if low.hp <= cf.nsHp then
        if nsUp and cf.healingTouch and S.healingTouch:Cast(low.u) then return true end
        if cf.ns and not nsUp and S.naturesSwiftness:Known() and S.naturesSwiftness:Cast(player) then
            return true
        end
    elseif nsUp and low.hp <= cf.htHp and cf.healingTouch and S.healingTouch:Cast(low.u) then
        -- Do not let an armed Nature's Swiftness sit unused on a lesser heal.
        return true
    end

    -- 2. Swiftmend: an instant emergency heal, only on a target that has one of
    --    my Rejuvenation / Regrowth ticking (it consumes it).
    if cf.swiftmend and low.hp <= cf.swiftmendHp and S.swiftmend:Known() and hasMyHot(low.u)
        and S.swiftmend:Cast(low.u) then return true end

    -- Counting who is hurt, for the two group heals.
    local nTranq, nWg = 0, 0
    for i = 1, #list do
        if list[i].hp <= cf.tranqHp then nTranq = nTranq + 1 end
        if list[i].hp <= cf.wgHp then nWg = nWg + 1 end
    end

    -- 3. Tranquility: the group-heal cooldown, a channel, so we must stand.
    if cf.tranq and not moving and nTranq >= cf.tranqMin and S.tranquility:Known()
        and S.tranquility:Cast(player) then return true end

    -- 4. Wild Growth: expensive, so by default only on a free Omen proc.
    if cf.wg and not instantOnly and nWg >= cf.wgMin and S.wildGrowth:Known()
        and (cc or not cf.wgClearcast) then
        local centre = low.u
        if cf.wgTarget == "focus" then
            local f = C.Unit("focus")
            if f.exists and not f.dead and not f.enemy then centre = f end
        end
        if S.wildGrowth:Cast(centre) then return true end
    end

    -- 5. The direct heals. A free cast (Omen) raises the bar for spending it.
    local htLimit = cf.htHp
    if cc and cf.ccHp > htLimit then htLimit = cf.ccHp end
    if cf.healingTouch and not instantOnly and low.hp <= htLimit
        and S.healingTouch:Cast(low.u) then return true end

    local rgLimit = cf.regrowthHp
    if cc and cf.ccHp > rgLimit then rgLimit = cf.ccHp end
    if cf.regrowth and not instantOnly and low.hp <= rgLimit
        and dotNeeded(S.regrowth, cf.regrowthWin, low.u) and S.regrowth:Cast(low.u) then return true end

    -- 6. Rejuvenation: the instant HoT, the only heal besides Swiftmend that
    --    works on the move. Blanketed on whoever is hurt, and kept on the focus.
    if cf.rejuv then
        if low.hp <= cf.rejuvHp and dotNeeded(S.rejuvenation, cf.rejuvWin, low.u)
            and S.rejuvenation:Cast(low.u) then return true end
        if cf.rejuvFocus then
            local f = C.Unit("focus")
            if f.exists and not f.dead and not f.enemy and dotNeeded(S.rejuvenation, cf.rejuvWin, f)
                and S.rejuvenation:Cast(f) then return true end
        end
    end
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

-- === COMBAT RESURRECTION ================================================
local function resStep(cf)
    if not cf.rebirth or not S.rebirth:Known() then return false end
    local m = manaPct()
    if m ~= nil and m < cf.rebirthMana then return false end
    local tokens = groupTokens(cf)
    for i = 1, #tokens do
        local u = C.Unit(tokens[i])
        if u.exists and u.dead and not u.enemy and S.rebirth:Cast(u) then return true end
    end
    return false
end

-- === DAMAGE WHEN NOBODY NEEDS HEALING ===================================
-- Method: "DPS with Wrath during downtime to fish for Omen Of Clarity procs".
-- Always the highest rank (downranked spells may not trigger the proc), which
-- is what the framework casts.
local function wrathStep(cf, lowHp)
    if not cf.wrath or not canCast() then return false end
    if not (target.exists and target.enemy) or target.dead then return false end
    if lowHp == nil or lowHp < cf.wrathHp then return false end
    local m = manaPct()
    if m ~= nil and m < cf.wrathMana then return false end
    return S.wrath:Cast(target)
end

-- === OUT OF COMBAT ======================================================
local function buffStep(cf)
    if not canCast() then return false end
    local mark = (cf.gift and S.giftOfTheWild:Known() and S.giftOfTheWild) or S.markOfTheWild
    local extra = { S.giftOfTheWild, S.markOfTheWild }
    if cf.motw and buffMissing(mark, extra) and mark:Cast(player) then return true end
    if cf.motw and cf.motwParty then
        local tokens = groupTokens(cf)
        for i = 1, #tokens do
            local u = C.Unit(tokens[i])
            local d = u.distance
            if tokens[i] ~= "player" and u.exists and not u.dead and not u.enemy
                and not (type(d) == "number" and d < 999 and d > cf.buffRange)
                and mark:Known() and mark:BuffMissing(u, extra) and mark:Cast(u) then
                return true
            end
        end
    end
    if cf.thorns and S.thorns:Known() and buffMissing(S.thorns) and S.thorns:Cast(player) then
        return true
    end
    return false
end

-- === THE TICK ===========================================================
druid:Init(function()
    local cf = cfg()

    -- A healer that is not a caster cannot heal: leave Cat/Bear/Moonkin/Travel.
    -- Cat and Bear cannot cast at all, so this is never skipped for a mid-fight
    -- reason; the gap in shiftTo is the only brake.
    if cf.leaveForm then
        local kind = formKind()
        -- "other" (a form we cannot name) included: cancelForm keeps it in the water.
        if kind ~= nil and kind ~= "caster" then
            if leaveForm(true) then return end
        end
    end
    if not canHeal() then return end

    local list = candidates(cf)
    local inCombat = player.combat or list.anyCombat == true
    if inCombat and manaStep(cf) then return end

    local lowHp = (#list > 0) and list[1].hp or nil
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    -- Heals, Rebirth and buffs wait; only the downtime Wrath at a live enemy (a pull) goes.
    if not inCombat and player.mounted ~= false then
        wrathStep(cf, lowHp)
        return
    end
    -- Nobody below the floor: nothing to heal.
    if lowHp ~= nil and lowHp > cf.skipAbove then
        if not inCombat and buffStep(cf) then return end
        wrathStep(cf, lowHp)
        return
    end

    if healStep(cf, inCombat, list) then return end
    if inCombat and resStep(cf) then return end
    if not inCombat and buffStep(cf) then return end
    wrathStep(cf, lowHp)
end)

return druid
