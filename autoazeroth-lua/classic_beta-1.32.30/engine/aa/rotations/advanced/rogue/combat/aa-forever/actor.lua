-- Combat Rogue (Forever) -- actor.lua
--
-- Source: Method WoW Forever Combat Rogue guide, rotation-and-playstyle and talents pages
-- (patch 1.60.1, 4 Nov 2026). Two builds: Sinister Strike focused (no daggers) and
-- Backstab focused (daggers); Builder Auto reads the main hand.
--
-- PRIORITY (Method): Stealth pre-pull -> Garrote; Vanish to re-apply Garrote; Riposte if
-- available; Shank on cooldown while below 5 combo points; builder; Slice and Dice at 5
-- combo points; Expose Armor at 5 combo points (skipped when a warrior Sunders);
-- Eviscerate at 5 combo points. Adrenaline Rush and Blade Flurry on cooldown.
--
-- NOT DONE: applying Deadly/Instant Poison (item use; see rogue/leveling/aa-classic).
--
-- UNTESTED IN GAME.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Combat Rogue (Forever) cannot load: AA.Classic is unavailable "
            .. "(aa/classic/framework.lua).")
    end
    return
end
if type(C.ShouldInterrupt) ~= "function" or type(C.EquippedItem) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Combat Rogue (Forever) needs engine 1.14 or newer, so it was not loaded.")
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
        snd = enabled("rfc_snd"),
        snd_min_cp = number("rfc_snd_min_cp", 5),
        snd_min_ttd = number("rfc_snd_min_ttd", 6),
        snd_refresh = number("rfc_snd_refresh", 2.0),
        finish_cp = number("rfc_finish_cp", 5),
        finish_cp_low = number("rfc_finish_cp_low", 1),
        low_ttd = number("rfc_low_ttd", 4),
        expose = enabled("rfc_expose"),
        expose_cp = number("rfc_expose_cp", 5),
        expose_min_ttd = number("rfc_expose_min_ttd", 20),
        expose_refresh = number("rfc_expose_refresh", 3.0),
        expose_skip_sunder = enabled("rfc_expose_skip_sunder"),
        shank = enabled("rfc_shank"),
        shank_max_energy = number("rfc_shank_max_energy", 80),
        stealth = enabled("rfc_stealth"),
        stealth_range = number("rfc_stealth_range", 30),
        reengage_hp = number("rfc_reengage_hp", 35),
        behind_cone = number("rfc_behind_cone", 180),
        garrote_behind = enabled("rfc_garrote_behind"),
        garrote_min_ttd = number("rfc_garrote_min_ttd", 12),
        garrote_vanish = enabled("rfc_garrote_vanish"),
        vanish_energy = number("rfc_vanish_energy", 60),
        garrote_vanish_min_ttd = number("rfc_garrote_vanish_min_ttd", 20),
        evasion = enabled("rfc_evasion"),
        evasion_hp = number("rfc_evasion_hp", 35),
        evasion_pack = enabled("rfc_evasion_pack"),
        evasion_attackers = number("rfc_evasion_attackers", 3),
        vanish_escape = enabled("rfc_vanish_escape"),
        vanish_hp = number("rfc_vanish_hp", 12),
        kick = enabled("rfc_kick"),
        kick_at = number("rfc_kick_at", 0.4),
        gouge_backup = enabledOff("rfc_gouge_backup"),
        kidney_backup = enabledOff("rfc_kidney_backup"),
        kidney_cp = number("rfc_kidney_cp", 2),
        sprint_chase = enabled("rfc_sprint_chase"),
        sprint_flee_hp = number("rfc_sprint_flee_hp", 25),
        builder = choice("rfc_builder", "auto"),
        backstab_behind = enabled("rfc_backstab_behind"),
        snd_lapsed_cp = number("rfc_snd_lapsed_cp", 1),
        riposte = enabled("rfc_riposte"),
        flurry = enabled("rfc_flurry"),
        flurry_mode = choice("rfc_flurry_mode", "cd"),
        flurry_min_targets = number("rfc_flurry_min_targets", 2),
        flurry_min_ttd = number("rfc_flurry_min_ttd", 8),
        adrenaline = enabled("rfc_adrenaline"),
        adrenaline_min_ttd = number("rfc_adrenaline_min_ttd", 15),
        adrenaline_max_energy = number("rfc_adrenaline_max_energy", 50),
        opener = choice("rfc_opener", "auto"),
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
    return S.sprint:Cast(player) and true or false
end

-- === COMBAT (Method: Sinister Strike or Backstab) =======================
local function openSpecial(K)
    return openFromStealth(K, "garrote")
end

local function buildStep(K)
    local pick = K.builder
    if pick == "auto" then
        pick = (mainHandIsDagger() == true and S.backstab:Known()) and "backstab" or "sinister"
    end
    if pick == "backstab" then
        local beh = behindTarget(K)
        -- from the front Backstab is refused; an unreadable angle falls back to Sinister Strike
        local ok = (beh == true) or (not K.backstab_behind and beh == nil)
        if ok and S.backstab:Cast(target) then return true end
    end
    return S.sinisterStrike:Cast(target) and true or false
end

local function finishers(K, cp, dying)
    if cp < 1 then return false end
    local finishAt = dying and K.finish_cp_low or K.finish_cp
    if sndStep(K, cp, K.snd_refresh) then return true end
    local expose = exposeDue(K, cp)
    if expose and S.exposeArmor:Cast(target) then return true end
    if cp >= finishAt and not holdsForExpose(K, cp, dying) then
        if S.eviscerate:Cast(target) then return true end
    end
    return false
end

local function adrenalineStep(K, e, hidden)
    if not K.adrenaline or hidden == true or not S.adrenalineRush:Known() then return false end
    if type(e) == "number" and e > K.adrenaline_max_energy then return false end
    if not livesAtLeast(K.adrenaline_min_ttd) then return false end
    if S.adrenalineRush:BuffRemains(player) ~= nil then return false end
    if not S.adrenalineRush:Castable() then return false end
    return S.adrenalineRush:Cast(player) and true or false
end

local function rotation(K, hidden)
    local cp, e = comboPoints(), energy()
    local ttd = target.ttd
    local dying = type(ttd) == "number" and ttd <= K.low_ttd
    if garroteVanish(K, e) then return end
    if adrenalineStep(K, e, hidden) then return end
    if bladeFlurryStep(K, e, hidden) then return end
    if riposteStep(K, e) then return end
    if shankStep(K, e, cp < MAX_CP) then return end     -- Method: Shank on cooldown below 5 points
    if finishers(K, cp, dying) then return end
    if cp < MAX_CP then buildStep(K) end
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
