-- Subtlety Rogue (Forever) -- actor.lua
--
-- Source: Method WoW Forever Subtlety Rogue guide, rotation-and-playstyle and talents pages
-- (patch 1.60.1, 4 Nov 2026). Three builds -> three modes (setting "Subtlety build",
-- Auto picks from what you know):
--   assa      Assa Hemorrhage: Hemorrhage builder, keep Garrote up, Rupture at 3+ points when
--             Slice and Dice is safe, Eviscerate at 5, Expose Armor at 5 if due.
--   trispec   Tri-Spec Eviscerate: Sinister Strike/Backstab builder, Ambush from Vanish /
--             Ghostly Strike, Eviscerate at 5 when Slice and Dice is safe.
--   deathmark Death Mark: Garrote + Rupture up, 5 point Death Mark, Vanish -> Ambush inside
--             the 6 s window, Cold Blood -> Eviscerate before it ends.
--
-- AMBIGUITY IN THE GUIDE: the Tri-Spec step list says "Enter Stealth Pre-Pull / Ambush" while
-- its stealth note says "you will never cast Ambush out of Stealth". The opener dropdown
-- defaults to Ambush for Tri-Spec; pick Cheap Shot / None if the note is the intent.
--
-- UNTESTED IN GAME.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Subtlety Rogue (Forever) cannot load: AA.Classic is unavailable "
            .. "(aa/classic/framework.lua).")
    end
    return
end
if type(C.ShouldInterrupt) ~= "function" or type(C.EquippedItem) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Subtlety Rogue (Forever) needs engine 1.14 or newer, so it was not loaded.")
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
        snd = enabled("rfs_snd"),
        snd_min_cp = number("rfs_snd_min_cp", 1),
        snd_min_ttd = number("rfs_snd_min_ttd", 6),
        snd_refresh = number("rfs_snd_refresh", 2.0),
        finish_cp = number("rfs_finish_cp", 5),
        finish_cp_low = number("rfs_finish_cp_low", 1),
        low_ttd = number("rfs_low_ttd", 4),
        expose = enabled("rfs_expose"),
        expose_cp = number("rfs_expose_cp", 5),
        expose_min_ttd = number("rfs_expose_min_ttd", 20),
        expose_refresh = number("rfs_expose_refresh", 3.0),
        expose_skip_sunder = enabled("rfs_expose_skip_sunder"),
        shank = enabled("rfs_shank"),
        shank_max_energy = number("rfs_shank_max_energy", 80),
        stealth = enabled("rfs_stealth"),
        stealth_range = number("rfs_stealth_range", 30),
        reengage_hp = number("rfs_reengage_hp", 35),
        behind_cone = number("rfs_behind_cone", 180),
        garrote_behind = enabled("rfs_garrote_behind"),
        garrote_min_ttd = number("rfs_garrote_min_ttd", 12),
        garrote_vanish = enabled("rfs_garrote_vanish"),
        vanish_energy = number("rfs_vanish_energy", 60),
        garrote_vanish_min_ttd = number("rfs_garrote_vanish_min_ttd", 20),
        evasion = enabled("rfs_evasion"),
        evasion_hp = number("rfs_evasion_hp", 35),
        evasion_pack = enabled("rfs_evasion_pack"),
        evasion_attackers = number("rfs_evasion_attackers", 3),
        vanish_escape = enabled("rfs_vanish_escape"),
        vanish_hp = number("rfs_vanish_hp", 12),
        kick = enabled("rfs_kick"),
        kick_at = number("rfs_kick_at", 0.4),
        gouge_backup = enabledOff("rfs_gouge_backup"),
        kidney_backup = enabledOff("rfs_kidney_backup"),
        kidney_cp = number("rfs_kidney_cp", 2),
        sprint_chase = enabled("rfs_sprint_chase"),
        sprint_flee_hp = number("rfs_sprint_flee_hp", 25),
        cold_blood = enabled("rfs_cold_blood"),
        cold_blood_min_ttd = number("rfs_cold_blood_min_ttd", 8),
        build = choice("rfs_build", "auto"),
        rupture = enabled("rfs_rupture"),
        rupture_cp = number("rfs_rupture_cp", 3),
        rupture_min_ttd = number("rfs_rupture_min_ttd", 12),
        snd_guard = number("rfs_snd_guard", 5.0),
        ghostly_strike = enabled("rfs_ghostly_strike"),
        premeditation = enabled("rfs_premeditation"),
        preparation = enabled("rfs_preparation"),
        deathmark = enabled("rfs_deathmark"),
        dm_min_ttd = number("rfs_dm_min_ttd", 12),
        dm_require_bleeds = enabled("rfs_dm_require_bleeds"),
        dm_vanish = enabled("rfs_dm_vanish"),
        dm_finish_secs = number("rfs_dm_finish_secs", 2.0),
        opener = choice("rfs_opener", "auto"),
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

-- === SUBTLETY (Method: Assa Hemorrhage / Tri-Spec Eviscerate / Death Mark) ===
-- Death Mark lasts 6 s (client spell data, id 1316709). The window is timed from
-- OUR cast, not read off an aura, so an unreadable aura cannot lose it.
local DM_SECS = 6
local dm = { at = nil, vanished = false }

local function dmWindowLeft()
    if not dm.at then return nil end
    local left = DM_SECS - ((GetTime and GetTime() or 0) - dm.at)
    if left > 0 then return left end
    dm.at, dm.vanished = nil, false
    return nil
end

local function buildMode(K)
    local b = K.build
    if b ~= "auto" then return b end
    if S.deathMark:Known() then return "deathmark" end
    if S.hemorrhage:Known() then return "assa" end
    return "trispec"
end

-- Stealth opener. Premeditation first (talent, gated on Known()), then Garrote
-- (Assa / Death Mark) or Ambush (Tri-Spec, and always inside the Death Mark window).
local function openSpecial(K)
    if K.premeditation and S.premeditation:Known() and S.premeditation:BuffRemains(player) == nil
        and S.premeditation:Castable(target) then
        if S.premeditation:Cast(target) then return true end
    end
    local m = buildMode(K)
    local native = (m == "trispec" or dmWindowLeft() ~= nil) and "ambush" or "garrote"
    return openFromStealth(K, native)
end

local function buildStep(K, m)
    if m ~= "trispec" and S.hemorrhage:Known() then
        if S.hemorrhage:Cast(target) then return true end
    end
    if m == "trispec" and S.backstab:Known() and mainHandIsDagger() == true and behindTarget(K) == true then
        if S.backstab:Cast(target) then return true end
    end
    return S.sinisterStrike:Cast(target) and true or false
end

-- Slice and Dice has more than `snd_guard` left (or is not in play): points may go elsewhere.
local function sndSafe(K)
    if not K.snd or not S.slice:Known() then return true end
    local left = S.slice:BuffRemains(player)
    if left == nil then return false end
    if left <= 0 or left >= UNKNOWN_DURATION then return true end    -- up but unreadable: leave it
    return left > K.snd_guard
end

-- Re-open: Ghostly Strike, then a free opener if one is castable, else Vanish
-- (Preparation resets a spent Vanish). Method: "Vanish and Ghostly Strike should
-- be used to cast Garrote / Ambush".
local function reopenStep(K, e, m, hidden)
    if hidden == true then return false end
    local dmLeft = dmWindowLeft()
    local native, want
    if dmLeft then
        native, want = "ambush", K.dm_vanish and not dm.vanished and ambushOk(K)
    elseif m == "trispec" then
        native, want = "ambush", ambushOk(K) and livesAtLeast(K.garrote_vanish_min_ttd)
    else
        native, want = "garrote", garroteNeeded(K) and livesAtLeast(K.garrote_vanish_min_ttd)
    end
    if not want then return false end
    if K.ghostly_strike and S.ghostlyStrike:Known() and S.ghostlyStrike:Castable(target) then
        if S.ghostlyStrike:Cast(target) then return true end
    end
    if native == "garrote" and S.garrote:Castable(target) and S.garrote:Cast(target) then return true end
    if native == "ambush" and S.ambush:Castable(target) and S.ambush:Cast(target) then return true end
    if not K.garrote_vanish or not S.vanish:Known() then return false end
    if type(e) == "number" and e < K.vanish_energy then return false end
    if S.vanish:Cooldown() > 0 then
        if K.preparation and S.preparation:Known() and S.preparation:Castable() then
            if S.preparation:Cast(player) then return true end
        end
        return false
    end
    if S.vanish:Cast(player) then
        if dmLeft then dm.vanished = true end
        return true
    end
    return false
end

local function finishers(K, cp, dying, m)
    if cp < 1 then return false end
    local finishAt = dying and K.finish_cp_low or K.finish_cp
    local dmLeft = dmWindowLeft()
    -- 5 points: refresh Slice and Dice early rather than let an Eviscerate starve it
    if sndStep(K, cp, cp >= MAX_CP and K.snd_guard or K.snd_refresh) then return true end
    if m == "deathmark" and dmLeft and dmLeft <= K.dm_finish_secs then
        if coldBloodThenEviscerate(K) then return true end
    end
    if m == "deathmark" and K.deathmark and cp >= MAX_CP and not dmLeft and S.deathMark:Known()
        and livesAtLeast(K.dm_min_ttd) then
        local bleeds = (not K.dm_require_bleeds)
            or (isUp(S.garrote, target) and isUp(S.rupture, target))
        if bleeds and S.deathMark:Cast(target) then
            dm.at, dm.vanished = GetTime and GetTime() or 0, false
            return true
        end
    end
    if m ~= "trispec" and K.rupture and cp >= K.rupture_cp and S.rupture:Known()
        and livesAtLeast(K.rupture_min_ttd) and S.rupture:BuffRemains(target) == nil
        and sndSafe(K) then
        if S.rupture:Cast(target) then return true end
    end
    if exposeDue(K, cp) and S.exposeArmor:Cast(target) then return true end
    if cp >= finishAt and (sndSafe(K) or dying) then
        if coldBloodThenEviscerate(K) then return true end
    end
    return false
end

local function rotation(K, hidden)
    local cp, e = comboPoints(), energy()
    local ttd = target.ttd
    local dying = type(ttd) == "number" and ttd <= K.low_ttd
    local m = buildMode(K)
    if reopenStep(K, e, m, hidden) then return end
    if K.ghostly_strike and S.ghostlyStrike:Known() and hidden ~= true and cp < MAX_CP
        and S.ghostlyStrike:Castable(target) then
        if S.ghostlyStrike:Cast(target) then return end
    end
    if shankStep(K, e) then return end
    if finishers(K, cp, dying, m) then return end
    if cp < MAX_CP then buildStep(K, m) end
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
