-- Protection Warrior (Forever) -- actor.lua
--
-- An END-GAME tanking priority list for WoW Forever (classic_beta), written
-- against AA.Classic (aa/classic/framework.lua). Source: the Method WoW
-- Forever Protection Warrior guide, rotation-and-playstyle page (patch 1.60.1,
-- updated 4 Nov 2026):
--
--   Before the pull: Bloodrage, Battle Shout.
--   Single target:   Shield Block (off the GCD), Revenge, Shield Slam, Sunder
--                    Armor (<5 stacks or <5s), Battle Shout (<5s), Thunder
--                    Clap (<5s), Demoralizing Shout (<5s), Sunder Armor,
--                    Heroic Strike above 40 rage.
--   AoE:             Shield Block, Thunder Clap, Revenge, Shield Slam, Sunder
--                    Armor, Battle Shout, Demoralizing Shout, Cleave above 50.
--   Rend is optional while a threat lead is held.
--
-- WHAT THE ENGINE ALREADY DECIDES. Spell:Cast refuses on range, facing, line
-- of sight, cooldown, usability and a cast already in flight. This file decides
-- SHOULD-I: the refresh windows, the rage dump floors, taunt on a DEFINITE
-- loss of aggro (threat is three-valued: an unreadable read never taunts), and
-- when the long cooldowns are worth their price.
--
-- READ-ONLY FACTS THIS RELIES ON, from MD/classic_beta/client-api.md:
--   * auras are refused in combat ([CBAPI-1]); aura tests are rank-aware and
--     cannot-tell means LEAVE IT ALONE;
--   * unit health is a secret ([CBAPI-3]), read through laundered traits;
--   * mob targets do not read ([CBAPI-27]); "is it on me" is the threat read,
--     not a target compare.
--
-- NOT DONE, ON PURPOSE: Retaliation and Recklessness (Method opens with them
-- from Battle / Berserker Stance, which is a stance dance this bundle will not
-- do from a tank's Defensive Stance), Concussion Blow, Disarm.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Protection Warrior (Forever) cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Protection Warrior (Forever) needs engine 1.14 or newer, so it was not loaded.")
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

-- The switches for the spells on AA.FleeStop's lists.
local function fleeAllow(name)
    if name == "Hamstring" and cfg.hamstringOn ~= nil then return cfg.hamstringOn end
    return true
end

-- === ONE SNAPSHOT OF EVERY SETTING, PER TICK ============================
local function readCfg()
    -- rage and buffs
    cfg.reserve       = number("prot_rage_reserve", 0)
    cfg.shout         = enabled("prot_battle_shout")
    cfg.shoutWindow   = number("prot_battle_shout_window", 5)
    cfg.prepullBR     = enabled("prot_prepull_bloodrage")
    cfg.prepullShout  = enabled("prot_prepull_shout")
    cfg.prepullRange  = number("prot_prepull_range", 30)
    cfg.bloodrage     = enabled("prot_bloodrage")
    cfg.bloodrageHp   = number("prot_bloodrage_hp", 60)
    cfg.starved       = number("prot_rage_starved", 30)
    -- stance
    cfg.home          = setting("prot_stance_home", "defensive")
    cfg.keepStance    = enabled("prot_stance_combat")
    cfg.danceGap      = number("prot_stance_gap", 2)
    -- priority list
    cfg.block         = enabled("prot_shield_block")
    cfg.blockRage     = number("prot_block_rage", 10)
    cfg.blockHp       = number("prot_block_hp", 100)
    cfg.revenge       = enabled("prot_revenge")
    cfg.shieldSlam    = enabled("prot_shield_slam")
    cfg.shieldCheck   = enabled("prot_shield_check")
    cfg.sunder        = enabled("prot_sunder")
    cfg.sunderStacks  = number("prot_sunder_stacks", 5)
    cfg.sunderWindow  = number("prot_sunder_window", 5)
    cfg.tclap         = enabled("prot_thunder_clap")
    cfg.tclapWindow   = number("prot_tclap_window", 5)
    cfg.tclapSingle   = enabled("prot_tclap_single")
    cfg.demo          = enabled("prot_demo_shout")
    cfg.demoWindow    = number("prot_demo_window", 5)
    cfg.heroic        = enabled("prot_heroic_strike")
    cfg.heroicRage    = number("prot_hs_rage", 40)
    cfg.heroicMinHp   = number("prot_hs_min_hp", 50)
    cfg.rend          = enabledOff("prot_rend")
    cfg.rendWindow    = number("prot_rend_window", DOT_REFRESH)
    cfg.rendTtd       = number("prot_rend_min_ttd", 10)
    -- packs
    cfg.aoe           = enabled("prot_aoe")
    cfg.aoeAdds       = number("prot_aoe_min_adds", 3)
    cfg.aoeRange      = number("prot_aoe_range", 8)
    cfg.aoeSafe       = enabled("prot_aoe_safe")
    cfg.cleave        = enabled("prot_cleave")
    cfg.cleaveRage    = number("prot_cleave_rage", 50)
    -- threat
    cfg.taunt         = enabled("prot_taunt")
    cfg.tauntGroup    = enabled("prot_taunt_group_only")
    -- defensive cooldowns
    cfg.shieldWall    = enabled("prot_shield_wall")
    cfg.shieldWallHp  = number("prot_shield_wall_hp", 35)
    cfg.lastStand     = enabled("prot_last_stand")
    cfg.lastStandHp   = number("prot_last_stand_hp", 30)
    -- utility
    cfg.interrupt     = enabled("prot_interrupt")
    cfg.bashRage      = number("prot_shield_bash_rage", 10)
    cfg.fleeStop      = enabled("prot_flee_stop")
end

local function homeStance()
    local h = cfg.home
    if h == "battle" or h == "defensive" or h == "berserker" then return h end
    return nil                                  -- "auto": leave the player where they are
end

-- Shield spells: a positive "no shield" skips them; unreadable tries anyway
-- (the client refuses) -- unless the box is off, which tries regardless.
local function shieldOk()
    if not cfg.shieldCheck then return true end
    return hasShield() ~= false
end

-- Sunder Armor is wanted while stacks are below the cap OR the debuff is
-- running out (Method: "less than 5 stacks, or less than 5 seconds remaining").
-- An unreadable stack count reads 0, so an unreadable aura never stops it.
local function sunderWanted()
    if not cfg.sunder or not canSpend(COST.sunder) then return false end
    local present = S.sunderArmor:BuffPresent(target)
    if present and present[1] then
        if target.debuffStacks(present[1]) >= cfg.sunderStacks then
            return debuffNeeded(S.sunderArmor, cfg.sunderWindow)
        end
    end
    return true
end

-- === OUT OF COMBAT ======================================================
--
-- Method: "At 10 seconds to go, cast Bloodrage; cast Battle Shout. This lets
-- you go into the fight with your AP buff already applied." There is no pull
-- timer to read, so the stand-in is a live enemy target within range while
-- we are not in combat.
local function outOfCombat()
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    -- Stance, shout and pre-pull Bloodrage are all upkeep here.
    if player.mounted ~= false then return end
    local home = homeStance()
    if home and goStance(home, false, true) then return end

    if cfg.shout and cfg.prepullShout and buffMissing(S.battleShout) then
        if S.battleShout:Cast(player) then return end
    end

    if cfg.prepullBR and target.exists and target.enemy and not target.dead then
        local d = target.distance
        local hp = healthOf(player)
        if d <= cfg.prepullRange and hp ~= nil and hp >= cfg.bloodrageHp then
            if S.bloodrage:Cast(player) then return end
        end
    end
end

-- === IN COMBAT ==========================================================
--
-- Method, Protection single target: Shield Block (off the GCD), Revenge,
-- Shield Slam, Sunder Armor (under 5 stacks or 5s left), Battle Shout (5s),
-- Thunder Clap (5s), Demoralizing Shout (5s), Sunder Armor, Heroic Strike
-- above 40 rage. AoE: Shield Block, Thunder Clap, Revenge, Shield Slam,
-- Sunder, Battle Shout, Demoralizing Shout, Cleave above 50 rage.
local function inCombat()
    local home = homeStance()
    if cfg.keepStance and home and inStance(home) == false then
        if goStance(home, true, true) then return end
    end

    -- Defensive cooldowns sit before the target guard: they matter most when
    -- the target is lost. An unreadable health never fires them.
    local hp = healthOf(player)
    if hp ~= nil then
        if cfg.shieldWall and hp <= cfg.shieldWallHp and shieldOk() then
            if S.shieldWall:Cast(player) then return end
        end
        if cfg.lastStand and hp <= cfg.lastStandHp then
            if S.lastStand:Cast(player) then return end
        end
    end

    if not target.exists or target.dead or not target.enemy then return end

    if cfg.fleeStop and C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    -- A target not on us is taunted -- only on a DEFINITE "not tanking": the
    -- three-valued threat read answers nil when it cannot tell.
    if cfg.taunt and (not cfg.tauntGroup or (C.GroupSize() or 0) > 1) and target.aggro == false then
        if S.taunt:Cast(target) then return end
    end

    if cfg.interrupt and rage() >= cfg.bashRage and shieldOk() and C.ShouldInterrupt(target) then
        if S.shieldBash:Cast(target) then return end
    end

    if rage() <= cfg.starved and cfg.bloodrage and hp ~= nil and hp >= cfg.bloodrageHp then
        if S.bloodrage:Cast(player) then return end
    end

    -- Shield Block is off the global: pressing it never costs the GCD, so it
    -- does not end the pass.
    if cfg.block and shieldOk() and rage() >= cfg.blockRage and (hp == nil or hp <= cfg.blockHp) then
        S.shieldBlock:Cast(player)
    end

    local adds = addsInMelee()
    local areaOk = aoeSafe()
    local packed = cfg.aoe and adds >= cfg.aoeAdds and areaOk

    if packed and cfg.tclap and canSpend(COST.tclap) and debuffNeeded(S.thunderClap, cfg.tclapWindow) then
        if S.thunderClap:Cast(target) then return end
    end

    if cfg.revenge and rage() >= COST.revenge then
        if S.revenge:Cast(target) then return end
    end
    if cfg.shieldSlam and shieldOk() and rage() >= COST.shieldSlam then
        if S.shieldSlam:Cast(target) then return end
    end

    if sunderWanted() then
        if S.sunderArmor:Cast(target) then return end
    end

    if cfg.shout and (buffMissing(S.battleShout) or buffLow(S.battleShout, cfg.shoutWindow))
        and canSpend(COST.shout) then
        if S.battleShout:Cast(player) then return end
    end

    if not packed and cfg.tclap and cfg.tclapSingle and areaOk and canSpend(COST.tclap)
        and debuffNeeded(S.thunderClap, cfg.tclapWindow) then
        if S.thunderClap:Cast(target) then return end
    end

    if cfg.demo and areaOk and canSpend(COST.demo) and debuffNeeded(S.demoShout, cfg.demoWindow) then
        if S.demoShout:Cast(target) then return end
    end

    -- Rend does less threat per rage than Sunder but more damage: only with a
    -- DEFINITE threat lead (aggro true), on a target that will live for it.
    if cfg.rend and target.aggro == true and canSpend(COST.rend) then
        local ttd = ttdOf(target)
        if (ttd == nil or ttd >= cfg.rendTtd) and debuffNeeded(S.rend, cfg.rendWindow) then
            if S.rend:Cast(target) then return end
        end
    end

    -- Method step 8: plain Sunder Armor as the filler.
    if cfg.sunder and canSpend(COST.sunder) then
        if S.sunderArmor:Cast(target) then return end
    end

    -- The rage dump, last. A queued next-swing ability pressed again would
    -- CANCEL, so only a definite true skips.
    if packed and cfg.cleave and rage() >= cfg.cleaveRage then
        if S.cleave:Current() == true then return end
        if S.cleave:Cast(target) then return end
    end
    if cfg.heroic and not packed and rage() >= cfg.heroicRage and (hp == nil or hp >= cfg.heroicMinHp) then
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
