-- Assassination Rogue (Forever) -- actor.lua
--
-- Source: Method WoW Forever Assassination Rogue guide, rotation-and-playstyle and talents
-- pages (patch 1.60.1, 4 Nov 2026). Two builds, both handled by Known() gating rather
-- than a switch: Combat Mutilate (Mutilate builder) and Assa Shank (Sinister Strike
-- builder + Blade Flurry + Riposte).
--
-- PRIORITY (Method): Stealth pre-pull -> Garrote opener; Vanish to re-apply Garrote when
-- it falls off; Riposte if available; Shank off cooldown; maintain Slice and Dice;
-- builder (Mutilate / Sinister Strike); Expose Armor at 5 combo points (skipped when a
-- warrior Sunders); Eviscerate at 5 combo points. Venom is Method's other finisher and is
-- kept up while known. Blade Flurry on cooldown in melee (Shank build).
--
-- NOT DONE: applying Deadly/Instant Poison. Poisons are items applied out of combat;
-- rogue/leveling/aa-classic owns a tested applier and this bundle deliberately does not
-- duplicate untested item-use code.
--
-- UNTESTED IN GAME. Spell semantics for Venom are inferred from Method's text only.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Assassination Rogue (Forever) cannot load: AA.Classic is unavailable "
            .. "(aa/classic/framework.lua).")
    end
    return
end
if type(C.ShouldInterrupt) ~= "function" or type(C.EquippedItem) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Assassination Rogue (Forever) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- Spec is a STUB on Classic (1.60 has no specialisations): the framework wants a
-- number, copied verbatim from rogue/leveling/aa-classic/actor.lua. ATTESTED by
-- that sibling, not by any Blizzard order.
local CLASSIC_SPEC = 5
local rogue = C.Actor:New({ spec = CLASSIC_SPEC, class = "rogue" })

-- === SETTINGS READERS ===================================================
-- READ AT CALL TIME, NEVER AT FILE SCOPE: a file-scope read would capture the
-- default forever. Each var is read exactly once, in readCfg() below.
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
local function choice(key, fallback)
    local value = setting(key, fallback)
    if type(value) ~= "string" then return fallback end
    return value
end

local function readCfg()
    return {
        snd = enabled("rfa_snd"),
        snd_min_cp = number("rfa_snd_min_cp", 1),
        snd_min_ttd = number("rfa_snd_min_ttd", 6),
        snd_refresh = number("rfa_snd_refresh", 2.0),
        finish_cp = number("rfa_finish_cp", 5),
        finish_cp_low = number("rfa_finish_cp_low", 1),
        low_ttd = number("rfa_low_ttd", 4),
        expose = enabled("rfa_expose"),
        expose_cp = number("rfa_expose_cp", 5),
        expose_min_ttd = number("rfa_expose_min_ttd", 20),
        expose_refresh = number("rfa_expose_refresh", 3.0),
        expose_skip_sunder = enabled("rfa_expose_skip_sunder"),
        shank = enabled("rfa_shank"),
        shank_max_energy = number("rfa_shank_max_energy", 80),
        stealth = enabled("rfa_stealth"),
        stealth_range = number("rfa_stealth_range", 30),
        reengage_hp = number("rfa_reengage_hp", 35),
        behind_cone = number("rfa_behind_cone", 180),
        garrote_behind = enabled("rfa_garrote_behind"),
        garrote_min_ttd = number("rfa_garrote_min_ttd", 12),
        garrote_vanish = enabled("rfa_garrote_vanish"),
        vanish_energy = number("rfa_vanish_energy", 60),
        garrote_vanish_min_ttd = number("rfa_garrote_vanish_min_ttd", 20),
        evasion = enabled("rfa_evasion"),
        evasion_hp = number("rfa_evasion_hp", 35),
        evasion_pack = enabled("rfa_evasion_pack"),
        evasion_attackers = number("rfa_evasion_attackers", 3),
        vanish_escape = enabled("rfa_vanish_escape"),
        vanish_hp = number("rfa_vanish_hp", 12),
        kick = enabled("rfa_kick"),
        kick_at = number("rfa_kick_at", 0.4),
        gouge_backup = enabledOff("rfa_gouge_backup"),
        kidney_backup = enabledOff("rfa_kidney_backup"),
        kidney_cp = number("rfa_kidney_cp", 2),
        sprint_chase = enabled("rfa_sprint_chase"),
        sprint_flee_hp = number("rfa_sprint_flee_hp", 25),
        builder = choice("rfa_builder", "auto"),
        mutilate_dagger = enabled("rfa_mutilate_dagger"),
        riposte = enabled("rfa_riposte"),
        flurry = enabled("rfa_flurry"),
        flurry_mode = choice("rfa_flurry_mode", "cd"),
        flurry_min_targets = number("rfa_flurry_min_targets", 2),
        flurry_min_ttd = number("rfa_flurry_min_ttd", 8),
        cold_blood = enabled("rfa_cold_blood"),
        cold_blood_min_ttd = number("rfa_cold_blood_min_ttd", 8),
        venom = enabled("rfa_venom"),
        venom_cp = number("rfa_venom_cp", 4),
        venom_min_ttd = number("rfa_venom_min_ttd", 8),
        venom_refresh = number("rfa_venom_refresh", 1.0),
        opener = choice("rfa_opener", "auto"),
    }
end

-- === CONSTANTS ==========================================================
local ENERGY = 3                 -- Enum.PowerType.Energy, passed explicitly
local MAX_CP = 5
local UNKNOWN_DURATION = 900     -- a buff the tracker knows is up but cannot time
local MELEE_REACH_YD = 5
local MAINHAND_CLASS, DAGGER_SUB = 2, 15   -- item classID 2 = Weapon, subclass 15 = Dagger (numbers, not localised text)
-- Sunder Armor ranks: aa/data/classic_beta/class_spells.lua (WARRIOR) rows 7386@10 7405@22 8380@34 11596@46 11597@58.
local SUNDER_IDS = { 11597, 11596, 8380, 7405, 7386 }

-- === READS: nil IS A QUESTION, NEVER "NOT THERE" ========================
local function energy()
    local e = player.powerOf(ENERGY)
    if type(e) ~= "number" then return nil end
    return e
end

-- Unreadable combo points read as 0: building is the safe wrong answer, a
-- finisher with no points behind it is a wasted global.
local function comboPoints()
    local cp = player.comboPoints
    if type(cp) ~= "number" then return 0 end
    return cp
end

-- Unreadable time-to-die counts as LONG ENOUGH: an unknown must not disable a buff.
local function livesAtLeast(secs)
    local ttd = target.ttd
    if type(ttd) ~= "number" then return true end
    return ttd > secs
end

-- Rank-aware "should this aura be (re)applied". nil from BuffRemains = every
-- rank positively confirmed absent -> apply. 0 = up but unreadable -> leave it.
local function needs(spell, unit, window)
    if not spell:Known() then return false end
    local left = spell:BuffRemains(unit)
    if left == nil then return true end
    if left <= 0 then return false end
    if left >= UNKNOWN_DURATION then return false end
    return left < window
end

-- Is any rank up (or up-but-unreadable)? Known() first: an unlearned spell is not "up".
local function isUp(spell, unit)
    if not spell:Known() then return false end
    return spell:BuffRemains(unit) ~= nil
end

-- Seconds left on a buff we KNOW is up with a readable timer, else nil.
local function leftOf(spell, unit)
    if not spell:Known() then return nil end
    local left = spell:BuffRemains(unit)
    if type(left) ~= "number" or left <= 0 or left >= UNKNOWN_DURATION then return nil end
    return left
end

-- Behind = the target is NOT pointed at us. nil = cannot tell.
local function behindTarget(K)
    local faces = target.facing(player, K.behind_cone)
    if faces == nil then return nil end
    return not faces
end

-- true / false / nil (unreadable, or empty hand)
local function mainHandIsDagger()
    local readable, id, cls, sub = C.EquippedItem(C.SLOT.MAINHAND)
    if not readable then return nil end
    if not id then return nil end
    if type(cls) ~= "number" or type(sub) ~= "number" then return nil end
    return cls == MAINHAND_CLASS and sub == DAGGER_SUB
end

local function reengageOk(K, hp)
    local floor = K.reengage_hp
    if floor <= 0 then return true end
    if type(hp) ~= "number" or hp <= 0 then return true end   -- unreadable: fail OPEN, a pull is cheap
    return hp >= floor
end

-- Another system (flagged-player response) may already be holding Stealth.
local function flaggedHold()
    local held = false
    pcall(function()
        local FR = AA and AA.FlaggedResponse
        held = (FR and FR.HoldsStealth and FR:HoldsStealth() == true) and true or false
    end)
    return held
end

local function attackersOnUs()
    local T = AA.Threat or (AA.Engine and AA.Engine.Threat)
    if not (T and T.AttackerCount) then return nil end
    local ok, n = pcall(T.AttackerCount, T)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

-- Living enemies fighting us within melee reach. nil when the list cannot be had.
local function meleeEnemyCount()
    local T = AA.Threat or (AA.Engine and AA.Engine.Threat)
    if not (T and T.GetEngagedUnits) then return nil end
    local okU, list = pcall(T.GetEngagedUnits, T)
    if not okU or type(list) ~= "table" then return nil end
    local n = 0
    for i = 1, #list do
        local obj = list[i]
        if obj ~= nil then
            local okD, dead, d = pcall(function() return obj.dead, obj.distance end)
            if okD and dead ~= true and type(d) == "number" and d <= MELEE_REACH_YD then n = n + 1 end
        end
    end
    return n
end

-- Is a warrior's Sunder Armor on the target? Unreadable counts as present
-- (anyFrom's contract), so Expose Armor is skipped rather than double-applied.
local function sunderPresent()
    local found = target.debuffFrom(SUNDER_IDS)
    return found ~= nil and #found > 0
end

-- === SHANK (Forever spell, no rank chain) ===============================
-- Ids 1329283 (rank 1) and 1329549 (rank 2) come from the sibling bundle
-- rogue/leveling/aa-classic (owner, 2026-11-06 / 11-11). SINGLE-SOURCED: both
-- are .known-gated, so a wrong id is inert. The spellbook drops rank 1 once
-- rank 2 is learned, so the best KNOWN rank is pinned onto the spell object.
local SHANK_RANKS = { 1329283, 1329549 }
local shankPinAt = nil
local function pinShankRank()
    local t = GetTime and GetTime() or 0
    if shankPinAt and t - shankPinAt < 5 then return end
    shankPinAt = t
    local spell = S.shank
    if not spell then return end
    local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
    local id
    for i = #SHANK_RANKS, 1, -1 do
        if CS and CS.Known and CS:Known(SHANK_RANKS[i]) then id = SHANK_RANKS[i]; break end
    end
    if not id then
        pcall(function()
            local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo("Shank")
            id = info and (AA.UnwrapNum and AA.UnwrapNum(info.spellID) or info.spellID)
        end)
        if type(id) ~= "number" or id <= 0 or (CS and CS.Known and not CS:Known(id)) then return end
    end
    if id ~= spell._fixedId then spell._fixedId = id end
end

-- === SHARED PRIORITY PIECES =============================================
-- Each returns true when a cast went out (the tick then ends).

local function sndStep(K, cp, window)
    if not K.snd or not S.slice:Known() then return false end
    if not livesAtLeast(K.snd_min_ttd) then return false end
    local need = K.snd_min_cp
    if K.snd_lapsed_cp then          -- Combat only (nil on the other two specs)
        -- a buff that is confirmed gone is worth recasting at once
        local left = S.slice:BuffRemains(player)
        if left == nil then need = K.snd_lapsed_cp end
    end
    if cp < need then return false end
    if not needs(S.slice, player, window) then return false end
    -- A REFRESH WAITS FOR THE FINISHER'S POINTS (2026-11-20, L15, live): with a 1-point
    -- minimum, a 1-point SnD (9 s) came due every ~7 s, exactly what one Sinister Strike
    -- plus one SnD cost in regen -- so the bar never passed 1 point and Eviscerate never
    -- went out; two level-14 Looters won from full health. While SnD is still up it is
    -- refreshed only at the Eviscerate threshold; a lapsed or unreadable one is recast
    -- at `need` as before.
    local left = S.slice:BuffRemains(player)
    if type(left) == "number" and left > 0 and cp < K.finish_cp then return false end
    return S.slice:Cast(player) and true or false
end

local function exposeDue(K, cp)
    if not K.expose or not S.exposeArmor:Known() then return false end
    if cp < K.expose_cp then return false end
    if not livesAtLeast(K.expose_min_ttd) then return false end
    if not needs(S.exposeArmor, target, K.expose_refresh) then return false end
    if K.expose_skip_sunder and sunderPresent() then return false end
    return true
end

-- Cold Blood is off the GCD: cast it, end the tick, Eviscerate follows next tick.
local function coldBloodThenEviscerate(K)
    if K.cold_blood and S.coldBlood:Known() and livesAtLeast(K.cold_blood_min_ttd)
        and S.coldBlood:BuffRemains(player) == nil and S.coldBlood:Castable() then
        if S.coldBlood:Cast(player) then return true end
    end
    return S.eviscerate:Cast(target) and true or false
end


local function shankStep(K, e, extraOk)
    if not K.shank or extraOk == false then return false end
    pinShankRank()
    if not S.shank:Known() then return false end
    if type(e) == "number" and e > K.shank_max_energy then return false end
    return S.shank:Cast(target) and true or false
end

local function riposteStep(K, e)
    if not K.riposte or not S.riposte:Known() then return false end
    if type(e) == "number" and e < 10 then return false end
    -- the client only calls Riposte castable for a moment after a parry: Castable IS the trigger
    if not S.riposte:Castable(target) then return false end
    return S.riposte:Cast(target) and true or false
end

local function bladeFlurryStep(K, e, hidden)
    if not K.flurry or hidden == true or not S.bladeFlurry:Known() then return false end
    if type(e) == "number" and e < 25 then return false end
    if not livesAtLeast(K.flurry_min_ttd) then return false end
    if S.bladeFlurry:BuffRemains(player) ~= nil then return false end
    if K.flurry_mode == "pack" then
        local n = meleeEnemyCount()
        if type(n) ~= "number" or n < K.flurry_min_targets then return false end
    elseif target.meleeRange == false then
        return false
    end
    if not S.bladeFlurry:Castable() then return false end
    return S.bladeFlurry:Cast(player) and true or false
end

-- Expose Armor is due but this tick is short of its own combo-point bar: hold the
-- points rather than let Eviscerate starve it (unless the target is dying).
local function holdsForExpose(K, cp, dying)
    if dying or not K.expose or not S.exposeArmor:Known() then return false end
    if cp >= K.expose_cp then return false end
    if not livesAtLeast(K.expose_min_ttd) then return false end
    if not needs(S.exposeArmor, target, K.expose_refresh) then return false end
    if K.expose_skip_sunder and sunderPresent() then return false end
    return true
end




local function ambushOk(K)
    if not S.ambush:Known() then return false end
    if mainHandIsDagger() == false then return false end
    if behindTarget(K) == false then return false end
    return true
end

local function garroteNeeded(K)
    if not S.garrote:Known() then return false end
    if S.garrote:BuffRemains(target) ~= nil then return false end     -- up, or up-but-unreadable
    if not livesAtLeast(K.garrote_min_ttd) then return false end
    if K.garrote_behind and behindTarget(K) == false then return false end
    return true
end

-- Vanish to re-apply Garrote, only when Garrote is CONFIRMED absent.
local function garroteVanish(K, e)
    if not K.garrote_vanish then return false end
    if not S.vanish:Known() or not garroteNeeded(K) then return false end
    if not livesAtLeast(K.garrote_vanish_min_ttd) then return false end
    if type(e) == "number" and e < K.vanish_energy then return false end
    if S.vanish:Cooldown() > 0 then return false end
    return S.vanish:Cast(player) and true or false
end

-- Open from stealth. `native` = what Auto means for this spec.
local function openFromStealth(K, native)
    local op = K.opener
    if op == "none" then return false end
    if op == "auto" then op = native end
    if op == "garrote" then
        if garroteNeeded(K) and S.garrote:Cast(target) then return true end
        -- Garrote is up or unavailable. Cheap Shot only when the spell is missing entirely.
        if S.garrote:Known() then return false end
        op = "cheapshot"
    end
    if op == "ambush" then
        return (ambushOk(K) and S.ambush:Cast(target)) and true or false
    end
    if op == "cheapshot" then
        return S.cheapShot:Cast(target) and true or false
    end
    return false
end

-- === INTERRUPTS =========================================================
local function interrupt(K)
    if not C.ShouldInterrupt(target, { at = K.kick_at }) then return false end
    if K.kick and S.kick:Cast(target) then return true end
    if K.gouge_backup and S.gouge:Cast(target) then return true end
    if K.kidney_backup and comboPoints() >= K.kidney_cp and S.kidneyShot:Cast(target) then return true end
    return false
end

-- === DEFENSIVES =========================================================
local function defensives(K, hp, hpOk)
    if K.evasion and S.evasion:Known() and S.evasion:BuffRemains(player) == nil then
        local low = hpOk and hp < K.evasion_hp
        local n = K.evasion_pack and attackersOnUs() or nil
        local pack = type(n) == "number" and n >= K.evasion_attackers
        if low or pack then
            if S.evasion:Cast(player) then return true end
        end
    end
    -- Vanish is the ice block: only reached on a tick where Evasion did not go out.
    if K.vanish_escape and hpOk and hp < K.vanish_hp then
        if S.vanish:Cast(player) then return true end
    end
    return false
end

-- NOT IN A CAMP (2026-11-20, Westfall gnolls, L15): Sprint spent chasing a 2% Riverpaw
-- left the retreat (aa/systems/fleeing.lua SPEED_ESCAPES) without it when five piled
-- on 77 s later -- dead at 9% on the way to the road. With any other living hostile
-- within SPRINT_RESERVE_YD (or a list that will not read) the cooldown is kept.
local SPRINT_RESERVE_YD = 30
local function othersNear()
    local list = AA.allEnemies
    if type(list) ~= "table" then return nil end
    local tg = target.guid
    local n = 0
    for i = 1, #list do
        local u = list[i]
        if u ~= nil then
            pcall(function()
                local d = u.distance
                if u.dead ~= true and type(d) == "number" and d <= SPRINT_RESERVE_YD
                    and (tg == nil or u.guid ~= tg) then
                    n = n + 1
                end
            end)
        end
    end
    return n
end

local function sprintChase(K)
    if not K.sprint_chase then return false end
    if not player.moving then return false end
    if target.meleeRange ~= false then return false end
    if not target.moving then return false end
    local mx, cur = target.hpMax, target.hpCur
    local fleeing = true       -- unreadable health counts as fleeing
    if type(mx) == "number" and mx > 0 and type(cur) == "number" then
        fleeing = (cur / mx) * 100 <= K.sprint_flee_hp
    end
    if not fleeing then return false end
    local others = othersNear()
    if others == nil or others > 0 then return false end
    return S.sprint:Cast(player) and true or false
end

-- === ASSASSINATION (Method: Combat Mutilate / Assa Shank) ===============
local function openSpecial(K)
    return openFromStealth(K, "garrote")
end

local function buildStep(K)
    local pick = K.builder
    if pick == "auto" then
        pick = S.mutilate:Known() and "mutilate" or "sinister"
    end
    if pick == "mutilate" then
        -- Classic Mutilate wants daggers; a definite non-dagger falls back (nil still tries).
        if not (K.mutilate_dagger and mainHandIsDagger() == false) then
            if S.mutilate:Cast(target) then return true end
        end
    end
    return S.sinisterStrike:Cast(target) and true or false
end

local function venomStep(K, cp)
    if not K.venom or cp < K.venom_cp or not S.venom:Known() then return false end
    if not livesAtLeast(K.venom_min_ttd) then return false end
    -- Venom is a 6 s effect; whether it sits on us or on the target is not verified, so either counts.
    local mine, theirs = S.venom:BuffRemains(player), S.venom:BuffRemains(target)
    if mine ~= nil or theirs ~= nil then
        local left = math.max(mine or 0, theirs or 0)
        if left <= 0 or left >= UNKNOWN_DURATION or left > K.venom_refresh then return false end
    end
    return S.venom:Cast(target) and true or false
end

local function finishers(K, cp, dying)
    if cp < 1 then return false end
    local finishAt = dying and K.finish_cp_low or K.finish_cp
    if sndStep(K, cp, K.snd_refresh) then return true end
    local expose = exposeDue(K, cp)
    if expose and S.exposeArmor:Cast(target) then return true end
    if venomStep(K, cp) then return true end
    -- an Expose Armor that is due but short of its own bar holds the points (unless dying)
    local holdForExpose = holdsForExpose(K, cp, dying)
    if cp >= finishAt and not holdForExpose then
        if coldBloodThenEviscerate(K) then return true end
    end
    return false
end

-- === ENERGY KEPT FOR KICK (owner, 2026-11-20) ============================
-- Live, Westfall, L15: Defias Pillagers burned the rogue from full to dead in 12 s
-- with Fireball and Kick never went out -- every cast found the energy already
-- spent on Sinister Strike or Slice and Dice. While the target is casting (or
-- channelling) and Kick is ready, nothing below spends unless KICK_KEEP_SPEND is
-- left over on top of Kick's cost; the interrupt step fires as soon as it can.
-- Unreadable casting = not casting (no hold); unreadable cost = 25.
local KICK_KEEP_SPEND = 45     -- the dearest spender we would otherwise press (Sinister Strike)
local function kickReserve(K, e)
    if not K.kick or not S.kick:Known() or type(e) ~= "number" then return false end
    local casting = false
    pcall(function()
        local c, ch = target.casting, target.channeling
        casting = (c ~= nil and c ~= false) or (ch ~= nil and ch ~= false)
    end)
    if not casting then return false end
    local okI, intr = pcall(function() return target.interruptible end)
    if okI and intr == false then return false end
    if (tonumber(S.kick:Cooldown()) or 0) > 1.5 then return false end
    local cost = tonumber((S.kick:Cost())) or 25
    return e < cost + KICK_KEEP_SPEND
end

local function rotation(K, hidden)
    local cp, e = comboPoints(), energy()
    local ttd = target.ttd
    local dying = type(ttd) == "number" and ttd <= K.low_ttd
    if garroteVanish(K, e) then return end
    if bladeFlurryStep(K, e, hidden) then return end
    if riposteStep(K, e) then return end
    if kickReserve(K, e) then return end
    if shankStep(K, e) then return end
    if finishers(K, cp, dying) then return end
    if cp < MAX_CP then buildStep(K) end      -- never build into a capped bar
end


-- === THE TICK ===========================================================
rogue:Init(function()
    local K = readCfg()
    local hidden = player.stealthed          -- true / false / nil; nil is never "not hidden"
    local haveFoe = target.exists and not target.dead and target.enemy
    local hp = player.hp
    local hpOk = type(hp) == "number" and hp > 0

    -- Hidden with a foe selected: open from stealth, in combat or not. A Vanish
    -- drops combat, so control arrives here still hidden on the same mob.
    if hidden == true and haveFoe then
        if reengageOk(K, hp) and openSpecial(K) then return end
        if not player.combat then return end      -- hold: anything else would break stealth
    end

    if not player.combat then
        if K.stealth and haveFoe and hidden == false and reengageOk(K, hp)
            and S.stealth:Known() and not flaggedHold() then
            local d = target.distance
            if type(d) == "number" and d <= K.stealth_range then
                S.stealth:Cast(player)
            end
        end
        return
    end

    if defensives(K, hp, hpOk) then return end
    if not haveFoe then return end
    if C.FleeStop and C.FleeStop.Act and C.FleeStop.Act(target) then return end
    if interrupt(K) then return end
    if sprintChase(K) then return end

    rotation(K, hidden)
end)

return rogue
