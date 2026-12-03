-- Arms Warrior (Forever) -- actor.lua
--
-- An END-GAME Arms priority list for WoW Forever (classic_beta), written
-- against AA.Classic (aa/classic/framework.lua). Source: the Method WoW
-- Forever Arms Warrior guide, rotation-and-playstyle page (patch 1.60.1,
-- updated 4 Nov 2026):
--
--   Single target: Battle Shout, Rend, Overpower (proc), Mortal Strike, Slam,
--                  Sunder Armor (if tasked), Heroic Strike above 60 rage.
--                  Demoralizing Shout / Thunder Clap first when tasked.
--   Cleave:        Battle Shout, Rend on the primary, Sweeping Strikes,
--                  Overpower, Mortal Strike, Cleave above 60, Whirlwind, Slam.
--
-- WHAT THE ENGINE ALREADY DECIDES. Spell:Cast refuses on range, facing, line
-- of sight, cooldown, usability, movement and a cast already in flight, so
-- none of that is re-implemented here. This file decides SHOULD-I: the build
-- versus spend rule (rage reserve, Heroic Strike / Cleave floors), the proc
-- (Bloodthrill -> Overpower, taken through Usable()), cooldown holding (Rend
-- and Slam are gated on time to die and swing room), target choice, and the
-- one committed stance visit Whirlwind needs.
--
-- READ-ONLY FACTS THIS RELIES ON, all from MD/classic_beta/client-api.md:
--   * auras are refused in combat ([CBAPI-1]); every aura test goes through
--     the rank-aware Spell:BuffRemains / BuffMissing, where cannot-tell means
--     LEAVE IT ALONE, never apply and never skip because of a nil.
--   * unit health is a secret that throws on arithmetic ([CBAPI-3]); it is
--     read through the laundered traits inside pcall (healthOf).
--   * Overpower's "proc" is whatever C_Spell.IsSpellUsable reports; this file
--     never reads a Bloodthrill aura.
--
-- NOT DONE, ON PURPOSE: no taunting, no ranged pull, no Execute-phase
-- reordering beyond one optional step (it is NOT in Method's Arms list and is
-- labelled so in the panel), no Victory Rush / rune spells.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Arms Warrior (Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- Same load gate as the aa-classic levelling bundles: these framework
-- functions arrived with engine 1.14, and a bundle can be published ahead of
-- the engine that carries them.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.EquippedItem) ~= "function" or type(C.StartAttack) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Arms Warrior (Forever) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- Spec is a STUB on Classic: 1.60 has no specialisations at all, and the
-- framework only stores the number (engine_bridge.lua SPEC_INDEX / SPECLESS).
local CLASSIC_SPEC = 1

local warrior = C.Actor:New({ spec = CLASSIC_SPEC, class = "warrior" })

-- === SETTINGS ===========================================================
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. readCfg() (below) copies every
-- setting into `cfg` once per tick, and is the ONLY place a setting is read,
-- so the gui <-> actor bijection is one line per variable.
local function setting(key, fallback)
    local value = ns.settings and ns.settings[key]
    if value == nil then return fallback end
    return value
end
local function number(key, fallback)
    return tonumber(setting(key, fallback)) or fallback
end
-- Default ON. KEEP IN STEP WITH gui.lua: the default lives in two places.
local function enabled(key)
    return setting(key, true) and true or false
end
-- Default OFF.
local function enabledOff(key)
    return setting(key, false) and true or false
end

local cfg = {}

-- === FIXED FACTS, NOT PREFERENCES =======================================
--
-- Approximate rage costs, used ONLY to plan the reserve. Whether a cast is
-- legal is the engine's question (Spell:Cast -> Castable -> IsSpellUsable); a
-- talent that trims a cost makes these slightly high, never unsafe.
local COST = {
    shout = 10, rend = 10, overpower = 5, revenge = 5, demo = 10, sunder = 15,
    slam = 15, tclap = 20, whirlwind = 25, strike = 30, shieldSlam = 20,
    shieldBlock = 10, heroic = 15, cleave = 20, sweeping = 30, execute = 15,
    deathWish = 10, hamstring = 10, intercept = 10,
}
local UNKNOWN_DURATION = 900   -- CombatAuras "up, length unknown"
local DOT_REFRESH      = 1.5
local MELEE_REACH      = 8
local GAP_MAX          = 30    -- beyond this Unit.distance is the unread 999

-- === HELPERS ============================================================

local function rage()
    local r = player.powerCur
    return type(r) == "number" and r or 0
end

-- Pay for this AND keep the reserve.
local function canSpend(cost)
    return rage() >= (cost + (cfg.reserve or 0))
end

-- Health percent of a unit, or nil when it cannot be read. An unreadable
-- CURRENT health launders to 0 while the max still reads, so a refused read
-- looks exactly like a corpse; `hp > 0` is how the two are told apart.
local function healthOf(u)
    local ok, h = pcall(function()
        local hp, mx = u.hp, u.hpMax
        if type(hp) == "number" and type(mx) == "number" and mx > 0 and hp > 0 then
            return hp
        end
        return nil
    end)
    if ok then return h end
    return nil
end

local function ttdOf(u)
    local ok, v = pcall(function() return u.ttd end)
    if ok and type(v) == "number" and v >= 0 then return v end
    return nil
end

-- RANK-AWARE target debuff test. nil -> every rank confirmed absent -> apply;
-- 0 -> up but unreadable -> leave it; > 0 -> seconds left. `window` nil means
-- "only when absent". Another warrior's higher rank counts as present.
local function debuffNeeded(spell, window)
    if not spell then return false end
    if not spell:Id() then return false end
    if not spell.BuffRemains then return false end
    local left = spell:BuffRemains(target)
    if left == nil then return true end
    if left <= 0 then return false end
    if left >= UNKNOWN_DURATION then return false end
    return left < (window or 0)
end

-- Self buff missing, any rank. Unknown means leave it alone.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- Self buff running out inside `window` seconds (rank-aware). Absent counts;
-- unreadable does not.
local function buffLow(spell, window)
    if not spell or not spell.BuffRemains or not spell:Id() then return false end
    local left = spell:BuffRemains(player)
    if left == nil then return true end
    if left <= 0 or left >= UNKNOWN_DURATION then return false end
    return left < window
end

local function addsInMelee()
    local ok, n = pcall(function() return C.enemies:Count(cfg.aoeRange or 8) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- Area abilities land on EVERY enemy in range. AA.Threat:BystanderCount is the
-- number of living attackable units near us that are NOT already fighting us.
-- CANNOT TELL MEANS HOLD (a held Thunder Clap costs little; a wrong one costs
-- the camp). cfg.aoeSafe off disables the guard.
local AOE_BYSTANDER_YD = 12
local function aoeSafe()
    if not cfg.aoeSafe then return true end
    local T = AA.Threat or (AA.Engine and AA.Engine.Threat)
    if not (T and T.BystanderCount) then return false end
    local ok, n = pcall(T.BystanderCount, T, AOE_BYSTANDER_YD)
    if not ok or type(n) ~= "number" then return false end
    return n == 0
end

-- Charge / Intercept land beside the target's friends. AA.PullControl answers
-- true / false / nil (cannot tell = hold).
local function gapCloserSafe()
    if not cfg.gapSafe then return true end
    local PC = AA.PullControl or (AA.Engine and AA.Engine.PullControl)
    if not (PC and PC.GapCloserSafeAt) then return false end
    local ok, safe = pcall(function()
        local x, y = target.position()
        return PC:GapCloserSafeAt(target.guid, x, y)
    end)
    return ok and safe == true
end

-- Shield in the off hand? nil = cannot tell (callers FAIL OPEN and let the
-- client refuse), false = positively no shield.
local function hasShield()
    local readable, itemId, loc
    local ok = pcall(function()
        local r, id, _, _, l = C.EquippedItem(C.SLOT.OFFHAND)
        readable, itemId, loc = r, id, l
    end)
    if not ok or not readable then return nil end
    if type(itemId) ~= "number" then return false end
    if type(loc) ~= "string" then return nil end
    return loc == "INVTYPE_SHIELD"
end

-- Seconds to the next main-hand swing, nil = cannot tell.
local function swingRoom()
    local left
    pcall(function()
        local v = player.swingRemains
        if type(v) == "number" then left = v end
    end)
    return left
end

local function attackIfNeeded()
    C.StartAttack(target)
end

-- Cast time of a spell in seconds from the client's own spell info, or nil.
local function castSeconds(spell)
    local id = spell and spell:Id()
    if not id then return nil end
    local secs
    pcall(function()
        local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(id)
        if type(info) == "table" and type(info.castTime) == "number" then
            secs = info.castTime / 1000
        end
    end)
    return secs
end

-- Known and off cooldown. Usable is asked separately where a proc matters.
local function ready(spell)
    return spell ~= nil and spell:Known() and spell:Cooldown() <= 0
end

-- === STANCES ============================================================
--
-- The stance bar is read through the framework's player.formId (spell id of
-- the active stance, 0 = none, nil = unreadable). All three stances are
-- single rank, so the id is the whole story.
local function currentStanceId()
    local id
    pcall(function()
        local f = player.formId
        if type(f) == "number" and f > 0 then id = f end
    end)
    return id
end

local STANCE = { battle = "battleStance", defensive = "defensiveStance", berserker = "berserkerStance" }

local function stanceSpell(which)
    local key = STANCE[which]
    return key and S[key] or nil
end

-- true / false, or nil when the stance cannot be read.
local function inStance(which)
    local sp = stanceSpell(which)
    local now = currentStanceId()
    if not sp or now == nil then return nil end
    return now == sp:Id()
end

-- Swap into `which`. Returns true when it spent the tick. NEVER guesses in
-- combat: an unreadable stance, a bar above the dance cap, or a swap inside
-- the throttle all refuse, because a swap throws away the rage above what
-- Tactical Mastery retains. `force` skips only the rage cap (used to go HOME
-- after a visit: the rage is lost either way, and staying put is worse).
local lastSwapAt = 0
local BLIND_RETRY = 5   -- seconds between swaps when the stance cannot be read
local function goStance(which, inCombat, force)
    local sp = stanceSpell(which)
    if not sp or not sp:Known() then return false end
    local now = currentStanceId()
    if now == sp:Id() then return false end
    local t = GetTime()
    if type(t) ~= "number" then return false end
    local gap = cfg.danceGap or 1.6
    if now == nil then
        -- Unreadable: never in combat; out of combat only slowly, so a bar we
        -- cannot read does not re-cast the stance on every tick.
        if inCombat then return false end
        if gap < BLIND_RETRY then gap = BLIND_RETRY end
    end
    if (t - lastSwapAt) < gap then return false end
    if inCombat and not force and rage() > (cfg.danceRage or 35) then return false end
    if sp:Cast(player) then
        lastSwapAt = t
        return true
    end
    return false
end

-- === INTERRUPTS =========================================================
local function tryInterrupt()
    if not cfg.interrupt then return false end
    if not C.ShouldInterrupt(target) then return false end
    if S.pummel and S.pummel:Cast(target) then return true end
    return false
end

-- The switches for the spells on AA.FleeStop's lists.
local function fleeAllow(name)
    if name == "Hamstring" and cfg.hamstringOn ~= nil then return cfg.hamstringOn end
    return true
end

-- === ONE SNAPSHOT OF EVERY SETTING, PER TICK ============================
local function readCfg()
    -- rage and buffs
    cfg.reserve       = number("arm_rage_reserve", 10)
    cfg.shout         = enabled("arm_battle_shout")
    cfg.shoutWindow   = number("arm_battle_shout_window", 5)
    cfg.bloodrage     = enabled("arm_bloodrage")
    cfg.bloodrageHp   = number("arm_bloodrage_hp", 60)
    cfg.starved       = number("arm_rage_starved", 25)
    -- stance
    cfg.home          = setting("arm_stance_home", "battle")
    cfg.dance         = enabled("arm_dance")
    cfg.danceRage     = number("arm_dance_rage", 35)
    cfg.danceGap      = number("arm_dance_gap", 2)
    -- single target
    cfg.rend          = enabled("arm_rend")
    cfg.rendWindow    = number("arm_rend_window", DOT_REFRESH)
    cfg.rendTtd       = number("arm_rend_min_ttd", 6)
    cfg.rendHp        = number("arm_rend_min_hp", 20)
    cfg.overpower     = enabled("arm_overpower")
    cfg.strike        = enabled("arm_mortal_strike")
    cfg.slam          = enabled("arm_slam")
    cfg.slamGuard     = enabled("arm_slam_guard")
    cfg.heroic        = enabled("arm_heroic_strike")
    cfg.heroicRage    = number("arm_hs_rage", 60)
    cfg.execute       = enabled("arm_execute")
    cfg.executeHp     = number("arm_execute_hp", 20)
    -- debuffs "if tasked"
    cfg.sunder        = enabledOff("arm_sunder")
    cfg.sunderStacks  = number("arm_sunder_stacks", 5)
    cfg.sunderWindow  = number("arm_sunder_window", 5)
    cfg.tclap         = enabledOff("arm_thunder_clap")
    cfg.tclapWindow   = number("arm_tclap_window", 5)
    cfg.demo          = enabledOff("arm_demo_shout")
    cfg.demoWindow    = number("arm_demo_window", 5)
    -- cleave
    cfg.cleaveMode    = enabled("arm_cleave_mode")
    cfg.cleaveAdds    = number("arm_cleave_min_adds", 2)
    cfg.aoeRange      = number("arm_aoe_range", 8)
    cfg.sweeping      = enabled("arm_sweeping")
    cfg.sweepingAdds  = number("arm_sweeping_min_adds", 2)
    cfg.cleave        = enabled("arm_cleave")
    cfg.cleaveRage    = number("arm_cleave_rage", 60)
    cfg.whirlwind     = enabled("arm_whirlwind")
    cfg.aoeSafe       = enabled("arm_aoe_safe")
    -- utility and survival
    cfg.interrupt     = enabled("arm_interrupt")
    cfg.hamstringOn   = enabled("arm_hamstring")
    cfg.fleeStop      = enabled("arm_flee_stop")
    cfg.panicHp       = number("arm_panic_hp", 25)
    cfg.retaliation   = enabled("arm_retaliation")
    cfg.intimShout        = enabledOff("arm_intimidating_shout")
    cfg.charge        = enabled("arm_charge")
    cfg.chargeMin     = number("arm_charge_min_range", 10)
    cfg.gapSafe       = enabled("arm_charge_safe")
end

local function homeStance()
    local h = cfg.home
    if h == "battle" or h == "defensive" or h == "berserker" then return h end
    return nil                                  -- "auto": leave the player where they are
end

-- === THE WHIRLWIND VISIT ================================================
--
-- Whirlwind is Berserker Stance only; everything else Arms owns (Rend,
-- Overpower, Sweeping Strikes) is Battle. Method: "using Whirlwind will
-- require you to stance dance ... be mindful of your rage income". So the
-- visit is COMMITTED: go once, cast, come home -- never a swap per global.
local visit = { at = nil, blockedUntil = 0 }
local VISIT_MAX   = 5      -- seconds before a visit is given up
local VISIT_BLOCK = 20     -- seconds before another visit after a failed one

local function whirlwindWanted(adds)
    if not (cfg.cleaveMode and cfg.whirlwind and cfg.dance) then return false end
    if adds < cfg.cleaveAdds then return false end
    if not ready(S.whirlwind) then return false end
    return rage() >= COST.whirlwind
end

-- Returns true when this tick was spent on a stance swap.
local function stanceStep(adds)
    local home = homeStance()
    if not home then return false end
    local t = GetTime()
    if type(t) ~= "number" then return false end
    local wantWW = whirlwindWanted(adds) and aoeSafe() and t >= visit.blockedUntil
    if visit.at ~= nil and (t - visit.at) > VISIT_MAX then
        -- The visit ran out without a Whirlwind: the swap dropped us below 25
        -- rage. Go home and do not try again for a while.
        visit.at = nil
        visit.blockedUntil = t + VISIT_BLOCK
        wantWW = false
    end
    if wantWW and home ~= "berserker" then
        if inStance("berserker") == true then return false end   -- there: cast it
        if goStance("berserker", true, false) then
            visit.at = t
            return true
        end
        return false
    end
    -- Not wanting Berserker: if we are definitely not home, go home.
    if inStance(home) == false then
        if goStance(home, true, true) then
            visit.at = nil
            return true
        end
    elseif inStance(home) == true then
        visit.at = nil
    end
    return false
end

-- === OUT OF COMBAT ======================================================
local function outOfCombat()
    local home = homeStance()
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    -- The Charge below is engagement and stays ungated.
    local free = player.mounted == false
    if free and home and goStance(home, false, true) then return end

    if free and cfg.shout and buffMissing(S.battleShout) then
        if S.battleShout:Cast(player) then return end
    end

    -- Charge opens the fight and puts rage on the bar. Battle Stance only,
    -- which is Arms' home. Upper bound: an unreadable distance reads 999.
    if cfg.charge and target.exists and target.enemy and not target.dead then
        local d = target.distance
        if d >= cfg.chargeMin and d <= GAP_MAX and gapCloserSafe() then
            if S.charge:Cast(target) then return end
        end
    end
end

-- === IN COMBAT ==========================================================
--
-- Method, Arms single target:  Battle Shout, Rend, Overpower (proc), Mortal
-- Strike, Slam, Sunder (if tasked), Heroic Strike above 60 rage. Demoralizing
-- Shout / Thunder Clap, when you are tasked with them, come first.
-- Method, Arms cleave: Battle Shout, Rend on the primary, Sweeping Strikes,
-- Overpower, Mortal Strike, Cleave above 60, Whirlwind, Slam.
local function slamHasRoom()
    if not cfg.slamGuard then return true end
    local left = swingRoom()
    if left == nil then return true end         -- cannot tell: cast it
    local cast = castSeconds(S.slam) or 1.5
    return left >= cast
end

local function rendWanted(thp)
    if not cfg.rend or not canSpend(COST.rend) then return false end
    if thp ~= nil and thp <= cfg.rendHp then return false end
    local ttd = ttdOf(target)
    if ttd ~= nil and ttd < cfg.rendTtd then return false end
    return debuffNeeded(S.rend, cfg.rendWindow)
end

local function sunderWanted()
    if not cfg.sunder or not canSpend(COST.sunder) then return false end
    local present = S.sunderArmor:BuffPresent(target)
    if present and present[1] then
        if target.debuffStacks(present[1]) >= cfg.sunderStacks
            and not debuffNeeded(S.sunderArmor, cfg.sunderWindow) then
            return false
        end
    end
    return true
end

local function inCombat()
    local adds = addsInMelee()
    if stanceStep(adds) then return end

    -- Panic buttons sit before the target guard: being beaten on with nothing
    -- selected is exactly when they matter. An unreadable health never fires.
    local hp = healthOf(player)
    if hp ~= nil and hp <= cfg.panicHp then
        if cfg.retaliation and S.retaliation:Cast(player) then return end
        if cfg.intimShout and target.exists and target.enemy and not target.dead then
            if S.intimidatingShout:Cast(target) then return end
        end
    end

    if not target.exists or target.dead or not target.enemy then return end

    if cfg.fleeStop and C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    local thp = healthOf(target)

    if tryInterrupt() then return end

    -- Rage generator, only while starved. Bloodrage is paid for in health, so
    -- an unreadable health blocks it (the one gate that fails CLOSED).
    if rage() <= cfg.starved and cfg.bloodrage and hp ~= nil and hp >= cfg.bloodrageHp then
        if S.bloodrage:Cast(player) then return end
    end

    local areaOk = aoeSafe()

    -- Debuffs we are tasked with outrank everything else (Method).
    if cfg.demo and areaOk and canSpend(COST.demo) and debuffNeeded(S.demoShout, cfg.demoWindow) then
        if S.demoShout:Cast(target) then return end
    end
    if cfg.tclap and areaOk and canSpend(COST.tclap) and debuffNeeded(S.thunderClap, cfg.tclapWindow) then
        if S.thunderClap:Cast(target) then return end
    end

    if cfg.shout and (buffMissing(S.battleShout) or buffLow(S.battleShout, cfg.shoutWindow))
        and canSpend(COST.shout) then
        if S.battleShout:Cast(player) then return end
    end

    local cleaving = cfg.cleaveMode and adds >= cfg.cleaveAdds and areaOk

    if rendWanted(thp) then
        if S.rend:Cast(target) then return end
    end

    if cleaving and cfg.sweeping and adds >= cfg.sweepingAdds and rage() >= COST.sweeping then
        if S.sweepingStrikes:Cast(player) then return end
    end

    -- Bloodthrill makes Overpower castable; Usable() models the proc, and the
    -- client refuses the cast when it is not up. Five second cooldown, so it
    -- goes ahead of the 30 rage spend.
    if cfg.overpower then
        if S.overpower:Cast(target) then return end
    end

    if cfg.strike and rage() >= COST.strike then
        if S.mortalStrike:Cast(target) then return end
    end

    -- Not in Method's Arms list. Execute eats all the rage it is given, so it
    -- goes below the cooldown-gated Mortal Strike, and only in the last 20%.
    if cfg.execute and thp ~= nil and thp <= cfg.executeHp and rage() >= COST.execute then
        if S.execute:Cast(target) then return end
    end

    if cleaving then
        if cfg.cleave and rage() >= cfg.cleaveRage then
            if S.cleave:Current() ~= true and S.cleave:Cast(target) then return end
        end
        if cfg.whirlwind and inStance("berserker") ~= false and rage() >= COST.whirlwind then
            if S.whirlwind:Cast(target) then return end
        end
    end

    if cfg.slam and canSpend(COST.slam) and slamHasRoom() then
        if S.slam:Cast(target) then return end
    end

    if sunderWanted() then
        if S.sunderArmor:Cast(target) then return end
    end

    -- The rage dump, last. Queued onto the next swing, so pressing it while
    -- it is already queued would CANCEL it: only a definite true skips.
    if cfg.heroic and rage() >= cfg.heroicRage and not (cleaving and cfg.cleave) then
        if S.heroicStrike:Current() == true then return end
        if S.heroicStrike:Cast(target) then return end
    end
end

warrior:Init(function()
    readCfg()
    attackIfNeeded()                            -- free: no global, never stops the list
    if not player.combat then
        outOfCombat()
        return
    end
    inCombat()
end)

return warrior
