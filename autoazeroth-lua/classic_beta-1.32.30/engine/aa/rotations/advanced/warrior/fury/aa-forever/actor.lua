-- Fury Warrior (Forever) -- actor.lua
--
-- An END-GAME Fury priority list for WoW Forever (classic_beta), written
-- against AA.Classic (aa/classic/framework.lua). Source: the Method WoW
-- Forever Fury Warrior guide, rotation-and-playstyle page (patch 1.60.1,
-- updated 4 Nov 2026):
--
--   Battle Shout, Execute, Overpower (proc about to expire), Bloodthirst,
--   Whirlwind, Overpower (proc), Sunder Armor (if tasked), Heroic Strike /
--   Cleave above 60 rage. Sunder / Demoralizing Shout / Thunder Clap, when you
--   are tasked with them, come first.
--
-- The page carries no cooldown section for Fury, only a strength line
-- ("Fantastic Execute damage with Execute and Death Wish"). The Death Wish /
-- Recklessness windows below are therefore THIS BUNDLE'S OWN, and every one is
-- a setting.
--
-- WHAT THE ENGINE ALREADY DECIDES. Spell:Cast refuses on range, facing, line
-- of sight, cooldown, usability, movement and a cast already in flight. This
-- file decides SHOULD-I: rage reserve and dump floors, cooldown windows from
-- target health and time to die, and the one committed stance visit Overpower
-- needs (Battle Stance) before going home to Berserker.
--
-- READ-ONLY FACTS THIS RELIES ON, from MD/classic_beta/client-api.md:
--   * auras are refused in combat ([CBAPI-1]); aura tests are rank-aware and
--     cannot-tell means LEAVE IT ALONE;
--   * unit health is a secret ([CBAPI-3]), read through laundered traits.
--
-- NOT DONE: "Overpower when the proc expires in under 2 seconds" -- the proc
-- timer is not readable, so Overpower has the one slot below Whirlwind.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Fury Warrior (Forever) cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Fury Warrior (Forever) needs engine 1.14 or newer, so it was not loaded.")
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
    cfg.reserve       = number("fur_rage_reserve", 10)
    cfg.shout         = enabled("fur_battle_shout")
    cfg.shoutWindow   = number("fur_battle_shout_window", 5)
    cfg.bloodrage     = enabled("fur_bloodrage")
    cfg.bloodrageHp   = number("fur_bloodrage_hp", 60)
    cfg.starved       = number("fur_rage_starved", 25)
    cfg.brage         = enabled("fur_berserker_rage")
    cfg.brageRage     = number("fur_berserker_rage_below", 30)
    -- stance
    cfg.home          = setting("fur_stance_home", "berserker")
    cfg.dance         = enabled("fur_dance")
    cfg.danceRage     = number("fur_dance_rage", 35)
    cfg.danceGap      = number("fur_dance_gap", 2)
    -- priority list
    cfg.execute       = enabled("fur_execute")
    cfg.executeHp     = number("fur_execute_hp", 20)
    cfg.strike        = enabled("fur_bloodthirst")
    cfg.whirlwind     = enabled("fur_whirlwind")
    cfg.overpower     = enabled("fur_overpower")
    cfg.heroic        = enabled("fur_heroic_strike")
    cfg.heroicRage    = number("fur_hs_rage", 60)
    -- debuffs "if tasked"
    cfg.sunder        = enabledOff("fur_sunder")
    cfg.sunderStacks  = number("fur_sunder_stacks", 5)
    cfg.sunderWindow  = number("fur_sunder_window", 5)
    cfg.tclap         = enabledOff("fur_thunder_clap")
    cfg.tclapWindow   = number("fur_tclap_window", 5)
    cfg.demo          = enabledOff("fur_demo_shout")
    cfg.demoWindow    = number("fur_demo_window", 5)
    -- cooldowns
    cfg.deathWish     = enabled("fur_death_wish")
    cfg.dwPullHp      = number("fur_dw_pull_hp", 85)
    cfg.dwExecute     = enabled("fur_dw_execute")
    cfg.dwExecuteHp   = number("fur_dw_execute_hp", 35)
    cfg.reck          = enabled("fur_recklessness")
    cfg.reckHp        = number("fur_reck_hp", 25)
    cfg.cdMinTtd      = number("fur_cd_min_ttd", 20)
    -- cleave
    cfg.cleave        = enabled("fur_cleave")
    cfg.cleaveRage    = number("fur_cleave_rage", 60)
    cfg.cleaveAdds    = number("fur_cleave_min_adds", 2)
    cfg.aoeRange      = number("fur_aoe_range", 8)
    cfg.aoeSafe       = enabled("fur_aoe_safe")
    -- utility and survival
    cfg.interrupt     = enabled("fur_interrupt")
    cfg.hamstringOn   = enabled("fur_hamstring")
    cfg.fleeStop      = enabled("fur_flee_stop")
    cfg.panicHp       = number("fur_panic_hp", 25)
    cfg.intimShout    = enabledOff("fur_intimidating_shout")
    cfg.charge        = enabled("fur_charge")
    cfg.chargeMin     = number("fur_charge_min_range", 10)
    cfg.intercept     = enabled("fur_intercept")
    cfg.gapSafe       = enabled("fur_charge_safe")
end

local function homeStance()
    local h = cfg.home
    if h == "battle" or h == "defensive" or h == "berserker" then return h end
    return nil                                  -- "auto": leave the player where they are
end

-- === THE OVERPOWER VISIT ================================================
--
-- Overpower is Battle Stance only; Whirlwind, Bloodthirst, Pummel and
-- Intercept want Berserker. Method takes Improved Overpower "to facilitate
-- Stance Dancing in our rotation". The visit is COMMITTED: go once, cast,
-- come home. It only STARTS when the client says Overpower is usable (the
-- proc is up) and the bar is low enough to survive the swap.
local visit = { at = nil, blockedUntil = 0 }
local VISIT_MAX   = 4
local VISIT_BLOCK = 15

local function overpowerWanted()
    if not (cfg.overpower and cfg.dance) then return false end
    if not ready(S.overpower) then return false end
    if S.overpower:Usable() ~= true then return false end
    return rage() >= COST.overpower
end

local function stanceStep()
    local home = homeStance()
    if not home then return false end
    local t = GetTime()
    if type(t) ~= "number" then return false end
    local want = overpowerWanted() and t >= visit.blockedUntil
    if visit.at ~= nil and (t - visit.at) > VISIT_MAX then
        visit.at = nil                          -- the proc was gone before we got there
        visit.blockedUntil = t + VISIT_BLOCK
        want = false
    end
    if want and home ~= "battle" then
        if inStance("battle") == true then return false end      -- there: cast it
        if goStance("battle", true, false) then
            visit.at = t
            return true
        end
        return false
    end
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

    -- Charge is Battle Stance. Out of combat the swap costs nothing (rage is
    -- decaying to zero anyway), so the opener may go there for it.
    local wantCharge = false
    if cfg.charge and target.exists and target.enemy and not target.dead then
        local d = target.distance
        if d >= cfg.chargeMin and d <= GAP_MAX and gapCloserSafe() and ready(S.charge) then
            wantCharge = true
        end
    end
    if wantCharge then
        if inStance("battle") ~= true and goStance("battle", false, true) then return end
        if S.charge:Cast(target) then return end
    end
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    -- (The Charge above, stance swap included, is engagement and stays ungated.)
    if player.mounted ~= false then return end
    if not wantCharge and home and goStance(home, false, true) then
        return
    end

    if cfg.shout and buffMissing(S.battleShout) then
        if S.battleShout:Cast(player) then return end
    end
end

-- === IN COMBAT ==========================================================
--
-- Method, Fury: Battle Shout, Execute, Overpower (proc about to expire),
-- Bloodthirst, Whirlwind, Overpower (proc), Sunder (if tasked), Heroic
-- Strike / Cleave above 60 rage. Sunder, Demoralizing Shout and Thunder Clap
-- come first when you are tasked with them.
--
-- NOT DONE: "Overpower if your proc will expire in less than two seconds".
-- The proc's remaining time is not readable here, so Overpower sits once,
-- below Whirlwind.
local function cooldownWindows(thp)
    local ttd = ttdOf(target)
    local longEnough = (ttd == nil) or ttd >= cfg.cdMinTtd
    local pull = thp ~= nil and thp >= cfg.dwPullHp and longEnough
    local exec = thp ~= nil and thp <= cfg.dwExecuteHp
    return pull, exec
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
    if stanceStep() then return end

    local hp = healthOf(player)
    if hp ~= nil and hp <= cfg.panicHp then
        if cfg.intimShout and target.exists and target.enemy and not target.dead then
            if S.intimidatingShout:Cast(target) then return end
        end
    end

    if not target.exists or target.dead or not target.enemy then return end

    if cfg.fleeStop and C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    local thp = healthOf(target)

    if tryInterrupt() then return end

    if rage() <= cfg.starved then
        if cfg.bloodrage and hp ~= nil and hp >= cfg.bloodrageHp then
            if S.bloodrage:Cast(player) then return end
        end
    end
    -- Berserker Rage costs nothing; the Improved Berserker Rage talent turns it
    -- into rage. Berserker Stance only, so it is refused anywhere else.
    if cfg.brage and rage() <= cfg.brageRage then
        if S.berserkerRage:Cast(player) then return end
    end

    local areaOk = aoeSafe()

    if cfg.demo and areaOk and canSpend(COST.demo) and debuffNeeded(S.demoShout, cfg.demoWindow) then
        if S.demoShout:Cast(target) then return end
    end
    if cfg.tclap and areaOk and canSpend(COST.tclap) and debuffNeeded(S.thunderClap, cfg.tclapWindow) then
        if S.thunderClap:Cast(target) then return end
    end
    if sunderWanted() then
        if S.sunderArmor:Cast(target) then return end
    end

    if cfg.shout and (buffMissing(S.battleShout) or buffLow(S.battleShout, cfg.shoutWindow))
        and canSpend(COST.shout) then
        if S.battleShout:Cast(player) then return end
    end

    -- Offensive cooldowns: on the pull, and again for the execute phase.
    local pullWin, execWin = cooldownWindows(thp)
    if cfg.deathWish and ((pullWin) or (cfg.dwExecute and execWin)) and rage() >= COST.deathWish then
        if S.deathWish:Cast(player) then return end
    end
    if cfg.reck and thp ~= nil and thp <= cfg.reckHp then
        if S.recklessness:Cast(player) then return end
    end

    if cfg.execute and thp ~= nil and thp <= cfg.executeHp and rage() >= COST.execute then
        if S.execute:Cast(target) then return end
    end

    if cfg.strike and rage() >= COST.strike then
        if S.bloodthirst:Cast(target) then return end
    end
    if cfg.whirlwind and aoeSafe() and rage() >= COST.whirlwind then
        if S.whirlwind:Cast(target) then return end
    end
    if cfg.overpower then
        if S.overpower:Cast(target) then return end
    end

    -- Intercept: the in-combat gap closer. Berserker Stance, and pointless
    -- inside melee reach. The upper bound is the unreadable-distance guard.
    local dist = target.distance
    if cfg.intercept and canSpend(COST.intercept) and dist > MELEE_REACH and dist <= GAP_MAX
        and gapCloserSafe() then
        if S.intercept:Cast(target) then return end
    end

    -- The rage dump, last. A queued next-swing ability pressed again would
    -- CANCEL, so only a definite true skips.
    local adds = addsInMelee()
    if cfg.cleave and adds >= cfg.cleaveAdds and areaOk and rage() >= cfg.cleaveRage then
        if S.cleave:Current() == true then return end
        if S.cleave:Cast(target) then return end
    end
    if cfg.heroic and rage() >= cfg.heroicRage then
        if S.heroicStrike:Current() == true then return end
        if S.heroicStrike:Cast(target) then return end
    end
end

warrior:Init(function()
    readCfg()
    attackIfNeeded()
    if not player.combat then
        outOfCombat()
        return
    end
    inCombat()
end)

return warrior
