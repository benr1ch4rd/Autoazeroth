-- Hunter Survival (Forever) -- actor.lua
--
-- Survival for WoW Forever (classic_beta) in both guide builds: ranged/melee weaving and full melee. Strider Kick + Raptor Strike on cooldown, Mongoose Bite spent at once on Expose Prey, Counterattack and Summon Hawk in full melee, damage traps, Improved Tracking by creature type.
--
-- SOURCE OF THE PRIORITIES: Method's WoW Forever Survival Hunter guide
-- (method.gg/wow-forever/class-guides/survival-hunter -- Introduction, Talents,
-- Rotation & Playstyle, Stats & BIS pages, read 2026-11-16, patch 1.60.1).
-- Where the guide names a spell the client's own data does not carry, the branch
-- is Known()-gated and says so in spells.lua rather than being invented.
--
-- Written against AA.Classic (aa/classic/framework.lua). WHAT THAT MEANS HERE:
--   * aura reads are refused in combat on this client: every aura gate is the
--     framework's rank-aware BuffMissing, which answers "present" when it cannot
--     tell, so an unreadable aura never becomes a re-cast loop;
--   * every number from the client may be secret: reads go through the
--     framework's laundered traits, and anything read raw is compared INSIDE a
--     pcall;
--   * a nil is a question, never a "no": an unreadable value fails toward doing
--     nothing costly (no cooldown spent, no mana-hungry optional spell) but never
--     toward stalling the rotation.
--
-- ONE ACTOR PER CLASS RUNS AT A TIME BY DESIGN OF THE HOST: the classic ticker
-- runs EVERY registered actor of the player's class, so only the bundle the host
-- selected should be loaded.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Hunter Survival (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end
if type(C.GroupSize) ~= "function" or type(C.MayTarget) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Hunter Survival (Forever) needs a newer engine (C.GroupSize / C.MayTarget), so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target, pet = C.player, C.target, C.pet

-- Spec is a STUB on Classic: 1.60 has no specialisations. 1 is what every
-- aa-classic bundle registers (hunter/leveling/aa-classic/actor.lua:85).
local CLASSIC_SPEC = 1
local hunter = C.Actor:New({ spec = CLASSIC_SPEC, class = "hunter" })

-- === SETTINGS ===========================================================
-- READ AT CALL TIME. readCfg() is called once per tick and every var is read
-- exactly once, there. A number is tonumber'd before anything compares it
-- (a saved profile can hand back a string and `"60" <= 60` throws).
local function setting(key, fallback)
    local settings = ns.settings
    local value = settings and settings[key]
    if value == nil then return fallback end
    return value
end
local function num(key, fallback)
    return tonumber(setting(key, fallback)) or fallback
end
local function flag(key, fallback)
    return setting(key, fallback) and true or false
end
local function choice(key, fallback)
    local v = setting(key, fallback)
    if type(v) ~= "string" then return fallback end
    return v
end

local function readCfg()
    return {
        auto_shot = flag("sv_auto_shot", true),
        ammo_equip = flag("sv_ammo_equip", true),
        mana_floor = num("sv_mana_floor", 20),
        big_shot_floor = num("sv_big_shot_floor", 30),
        mark = flag("sv_mark", true),
        mark_min_ttd = num("sv_mark_min_ttd", 8),
        arcane_shot = flag("sv_arcane_shot", true),
        multi_shot = flag("sv_multi_shot", true),
        aoe_min_adds = num("sv_aoe_min_adds", 3),
        aoe_range = num("sv_aoe_range", 15),
        multi_single = flag("sv_multi_single", false),
        multi_single_mana = num("sv_multi_single_mana", 70),
        conc_shot = flag("sv_conc_shot", true),
        sting = choice("sv_sting", "serpent"),
        sting_min_ttd = num("sv_sting_min_ttd", 20),
        melee = flag("sv_melee", true),
        melee_range = num("sv_melee_range", 8),
        wing_clip = flag("sv_wing_clip", true),
        raptor_strike = flag("sv_raptor_strike", true),
        mongoose_bite = flag("sv_mongoose_bite", true),
        rapid_fire = flag("sv_rapid_fire", true),
        cd_mode = choice("sv_cd_mode", "worthwhile"),
        cd_min_ttd = num("sv_cd_min_ttd", 15),
        feign_death = flag("sv_feign_death", true),
        feign_hp = num("sv_feign_hp", 25),
        trap_escape = flag("sv_trap_escape", false),
        trap_hp = num("sv_trap_hp", 35),
        escape_disengage = flag("sv_escape_disengage", false),
        pet_keepalive = flag("sv_pet_keepalive", true),
        pet_summon = flag("sv_pet_summon", true),
        pet_revive = flag("sv_pet_revive", true),
        pet_feed = flag("sv_pet_feed", true),
        pet_train = flag("sv_pet_train", true),
        pet_attack = flag("sv_pet_attack", true),
        pet_attack_mode = choice("sv_pet_attack_mode", "send"),
        pet_stance = choice("sv_pet_stance", "assist"),
        pet_growl = flag("sv_pet_growl", true),
        mend_pet = flag("sv_mend_pet", true),
        mend_pet_hp = num("sv_mend_pet_hp", 55),
        mend_pet_ooc_hp = num("sv_mend_pet_ooc_hp", 95),
        aspect_keep = flag("sv_aspect_keep", true),
        aspect = choice("sv_aspect", "hawk"),
        viper_swap = flag("sv_viper_swap", true),
        viper_lo = num("sv_viper_lo", 15),
        viper_hi = num("sv_viper_hi", 60),
        travel_aspect = flag("sv_travel_aspect", false),
        trueshot_aura = flag("sv_trueshot_aura", true),
        auto_engage = flag("sv_auto_engage", true),
        engage_party = flag("sv_engage_party", true),
        engage_respect_clear = num("sv_engage_respect_clear", 5),
        face_when_attacked = flag("sv_face_when_attacked", true),
        backpedal = flag("sv_backpedal", false),
        backpedal_yd = num("sv_backpedal_yd", 11),
        backpedal_start = num("sv_backpedal_start", 12),
        build = choice("sv_build", "weave"),
        aimed_opener = flag("sv_aimed_opener", true),
        summon_hawk = flag("sv_summon_hawk", true),
        strider_kick = flag("sv_strider_kick", true),
        counterattack = flag("sv_counterattack", true),
        expose_prey_asap = flag("sv_expose_prey_asap", true),
        traps = flag("sv_traps", true),
        explosive_min_adds = num("sv_explosive_min_adds", 3),
        trap_range = num("sv_trap_range", 8),
        trap_aggro_guard = flag("sv_trap_aggro_guard", true),
        tracking = flag("sv_tracking", true),
        tracking_gap = num("sv_tracking_gap", 5),
    }
end

-- === SHARED STATE AND HELPERS (one table: the tick function would otherwise
-- capture dozens of upvalues and PUC-Lua 5.1 caps a function at 60) ==========
local H = { cfg = readCfg(), markedAt = {}, castAt = {}, lostTry = 0, seenAlive = false }
local SPEC = {}

local MELEE_REACH_YD = 5       -- melee swing reach
local DEAD_ZONE_MAX_YD = 8.2   -- no ranged attack fires inside this
local OPEN_RANGE_YD = 30       -- a hostile this close is a target worth opening on
local UNKNOWN_DURATION = 900

local function now() return (GetTime and GetTime()) or 0 end
H.now = now

-- Fixed-id spells (spells.lua keeps `_chain`, the ids in preference order): bind
-- each to the first id the spellbook confirms, else the last so Known() is false.
function H.refreshRanks()
    local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
    for _, spell in pairs(S) do
        local chain = type(spell) == "table" and rawget(spell, "_chain")
        if chain then
            local pick = chain[#chain]
            for i = 1, #chain do
                local ok, k = pcall(function()
                    if CS and CS.Known then return CS:Known(chain[i]) end
                    return IsSpellKnown and IsSpellKnown(chain[i])
                end)
                if ok and k == true then pick = chain[i]; break end
            end
            if spell._fixedId ~= pick then
                spell._fixedId = pick
                spell._rankIds = nil
            end
        end
    end
end

-- Allow an action at most once per `secs`; stamps on success.
function H.throttle(key, secs)
    local t = now()
    local last = H.castAt[key]
    if last and (t - last) < secs then return false end
    H.castAt[key] = t
    return true
end

-- Rank-aware "is this aura missing" (Spell:BuffMissing walks the whole rank
-- chain and counts an unreadable aura as PRESENT).
function H.auraMissing(spell, unit, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(unit or player, extra)
end

-- Mana floor. FAILS OPEN on an unreadable bar: Unit.power launders a refused
-- read to 0 and 0 < floor would silently switch off every shot.
function H.haveMana(floor)
    local m = player.mana
    if type(m) ~= "number" or player.powerMax <= 0 then return true end
    return m >= floor
end

function H.hasPet()
    return pet.exists and not pet.dead
end

local function petStateNow()
    if not pet.exists then return "none" end
    if pet.dead then return "dead" end
    return "alive"
end

local function playerMounted()
    local f = IsMounted
    if type(f) ~= "function" then return false end
    local ok, v = pcall(f)
    return ok and v == true
end

local function petCare()
    return AA.HunterPetCare or (AA.Engine and AA.Engine.HunterPetCare)
end

-- Lone-wolf style specs have no pet by design; SPEC.petWanted() says so.
function H.petWanted()
    if SPEC.petWanted then return SPEC.petWanted() end
    return true
end

-- "revive" | "call" | nil. A DEAD pet reads exactly like no pet on this client
-- (measured 2026-11-10), so after a failed cast the OTHER spell goes next.
function H.lifePetState()
    local st = petStateNow()
    if st == "alive" then
        H.lostTry, H.seenAlive = 0, true
    elseif st == "none" then
        local reviveTurn = ((H.lostTry % 2) == 0) == H.seenAlive
        if reviveTurn and H.cfg.pet_revive then return "dead" end
    end
    return st
end

function H.resurrectAction(combat)
    local c = H.cfg
    local f = {
        keep = c.pet_keepalive, revive = c.pet_revive, summon = c.pet_summon,
        petState = H.lifePetState(), mounted = playerMounted(), playerDead = false,
        combat = combat and true or false, combatOk = combat and true or nil,
    }
    local HPC = petCare()
    if HPC and HPC.Resurrect then return HPC.Resurrect(f) end
    if not f.keep or f.mounted then return nil end
    if f.petState == "dead" and f.revive then return "revive" end
    if f.petState == "none" and f.summon and S.callPet:Known() then return "call" end
    return nil
end

function H.mendWanted(threshold)
    local c = H.cfg
    local php = pet.hp
    local f = {
        keep = c.pet_keepalive, mend = c.mend_pet, petState = petStateNow(),
        hp = type(php) == "number" and php or nil, hpMax = pet.hpMax,
        threshold = threshold, haveMana = H.haveMana(c.mana_floor),
    }
    local HPC = petCare()
    if HPC and HPC.NeedsMend then return HPC.NeedsMend(f) end
    return f.keep and f.mend and H.hasPet() and type(php) == "number" and pet.hpMax > 0
        and php <= threshold and f.haveMana
end

-- Hostiles within `range` of the player (an unreadable distance is NOT counted:
-- it can only under-count, never invent an add).
function H.enemiesWithin(range)
    local ok, n = pcall(function() return C.enemies:Count(range) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- === TRI-STATE THREAT: true = the mob is on ME, false = it is not, nil = ? ===
function H.onMe()
    local ok, v = pcall(function() return target.aggro end)
    if not ok then return nil end
    if v == true or v == false then return v end
    return nil
end

-- Is this fight worth burning a long cooldown on?
--   mode "always"      -- every fight
--   mode "worthwhile"  -- elite / boss / rare, or a target that will live long enough
--   mode "elites"      -- elite / boss / rare only
-- An UNREADABLE time-to-die or classification is a question: "worthwhile" lets it
-- through (a levelling character should not sit on a cooldown it cannot judge);
-- "elites" does not (it was asked for precisely to be selective).
function H.bigTarget()
    local cls
    pcall(function()
        local v = UnitClassification and UnitClassification("target")
        if type(v) == "string" then cls = v end
    end)
    if cls == nil then return nil end
    local big = false
    pcall(function()
        big = (cls == "elite" or cls == "rareelite" or cls == "worldboss" or cls == "rare")
    end)
    return big
end

function H.cdWorth(minTtd)
    local mode = H.cfg.cd_mode
    if mode == "always" then return true end
    local big = H.bigTarget()
    if big == true then return true end
    if mode == "elites" then return false end
    local ttd
    pcall(function() ttd = target.ttd end)
    if type(ttd) ~= "number" then return true end
    return ttd >= minTtd
end

-- Is the target expected to live at least `secs`? nil/unreadable = NO (used only
-- for optional mana spends: a sting, a long cast).
function H.livesAtLeast(secs)
    if secs <= 0 then return true end
    local big = H.bigTarget()
    if big == true then return true end
    local ttd
    pcall(function() ttd = target.ttd end)
    if type(ttd) ~= "number" then return false end
    return ttd >= secs
end

-- ONE STING PER TARGET: a pick that is not trained falls back to Serpent.
function H.stingSpell()
    local want = H.cfg.sting
    if want == "none" then return nil end
    if want == "scorpid" and S.scorpidSting:Known() then return S.scorpidSting end
    if want == "viper" and S.viperSting:Known() then return S.viperSting end
    if S.serpentSting:Known() then return S.serpentSting end
    return nil
end

-- True when the sting is absent or about to drop. Present-but-no-clock is
-- "present": unknown must never become a re-cast.
function H.dotNeeded(spell)
    if not spell or not spell:Id() then return false end
    if spell.BuffRemains then
        local left = spell:BuffRemains(target)
        if left == nil then return true end
        if type(left) ~= "number" then return false end
        if left <= 0 or left >= UNKNOWN_DURATION then return false end
        return left < 1.5
    end
    return not target.debuff(spell:Id())
end

-- === HUNTER'S MARK: once per target per 30 s (a cast on a new target MOVES it)
function H.castMark()
    local c = H.cfg
    if not c.mark or not H.auraMissing(S.huntersMark, target) then return false end
    if not H.livesAtLeast(c.mark_min_ttd) then
        -- not worth a global on something about to die -- but an unreadable
        -- time-to-die means "cannot tell", which livesAtLeast reports as no.
        -- Marking is cheap, so a question here is answered YES.
        local ttd
        pcall(function() ttd = target.ttd end)
        if type(ttd) == "number" then return false end
    end
    local g
    pcall(function() g = target.guid end)
    local t = now()
    if g ~= nil and H.markedAt[g] ~= nil and (t - H.markedAt[g]) < 30 then return false end
    if S.huntersMark:Cast(target) then
        if g ~= nil then H.markedAt[g] = t end
        return true
    end
    return false
end

-- === ESCAPES: Feign Death, Freezing Trap, Disengage ======================
-- HEALTH IS SECRET and Unit.hp answers 0 when it cannot be read, so the
-- readability test comes first or an unreadable bar looks like 0%.
function H.escapes(d)
    local c = H.cfg
    local hp = player.hp
    if type(hp) ~= "number" or player.hpMax <= 0 then return false end
    local onMe = H.onMe()
    if c.feign_death and hp <= c.feign_hp and onMe == true and S.feignDeath:Cast(player) then
        return true
    end
    if hp <= c.trap_hp and type(d) == "number" and d <= MELEE_REACH_YD + 3 then
        if c.trap_escape and S.freezingTrap:Cast(player) then return true end
        if c.escape_disengage and S.disengage:Cast(player) then return true end
    end
    return false
end

-- === THE STANDARD MELEE BLOCK (a mob in the dead zone) =====================
-- Shots cannot fire inside 8 yd, so this is swinging. Nothing here moves the
-- character: the step back out belongs to aa/systems/kiting.lua.
function H.meleeReady()
    local ok, v = pcall(function()
        local CS = C_Spell
        local sp = S.raptorStrike
        if not (CS and CS.IsSpellInRange and sp) then return nil end
        return CS.IsSpellInRange(sp:Id(), "target")
    end)
    return not (ok and v == false)
end

function H.standardMelee(d)
    local c = H.cfg
    if not c.melee then return false end
    if c.wing_clip and d <= MELEE_REACH_YD and H.auraMissing(S.wingClip, target) and S.wingClip:Cast(target) then
        return true
    end
    if d <= MELEE_REACH_YD and C.StartAttack then pcall(C.StartAttack, "target") end
    if c.mongoose_bite and S.mongooseBite:Cast(target) then return true end
    if c.raptor_strike and S.raptorStrike:Cast(target) then return true end
    return false
end

-- Concussive Shot on something that is running AT us (aggro on me, moving).
function H.concussive(d, tooClose)
    local c = H.cfg
    if tooClose or not c.conc_shot or not target.moving then return false end
    if H.onMe() ~= true then return false end
    if not H.haveMana(c.mana_floor) then return false end
    if not H.auraMissing(S.concussiveShot, target) then return false end
    return S.concussiveShot:Cast(target)
end

-- Multi-Shot on a real pack, or (optionally) a single target when mana is rich.
function H.multiShot(tooClose)
    local c = H.cfg
    if tooClose or not c.multi_shot then return false end
    if not H.haveMana(c.big_shot_floor) then return false end
    local adds = H.enemiesWithin(c.aoe_range)
    local m = player.mana
    local rich = type(m) == "number" and m >= c.multi_single_mana
    if adds >= c.aoe_min_adds or (c.multi_single and rich) then
        return S.multiShot:Cast(target)
    end
    return false
end

-- The sting, one per target, only on something that will live long enough.
function H.sting(tooClose)
    local c = H.cfg
    if tooClose then return false end
    local sting = H.stingSpell()
    if not sting or not H.haveMana(c.mana_floor) then return false end
    if not H.livesAtLeast(c.sting_min_ttd) then return false end
    if H.dotNeeded(sting) then return sting:Cast(target) end
    return false
end

-- Auto Shot is a TOGGLE: firing it while it runs turns it OFF, so it is only
-- cast when Spell:AutoRepeating says it is NOT running (nil falls through to the
-- cast: a reader that is absent must not disable the shot).
function H.autoShot(tooClose)
    if tooClose or not H.cfg.auto_shot then return false end
    if player.casting or player.channeling then return false end
    if S.autoShot:AutoRepeating() == true then return false end
    return S.autoShot:Cast(target)
end

-- === ASPECT ==============================================================
function H.aspectSpell()
    local c = H.cfg
    local want = c.aspect
    -- Viper for mana, with hysteresis so it does not flap around the threshold.
    if c.viper_swap and S.aspectViper:Known() then
        local m = player.mana
        if type(m) == "number" and player.powerMax > 0 then
            if m <= c.viper_lo then H.viperOn = true
            elseif m >= c.viper_hi then H.viperOn = false end
        end
        if H.viperOn then return S.aspectViper end
    end
    if want == "viper" and S.aspectViper:Known() then return S.aspectViper end
    if want == "monkey" and S.aspectMonkey:Known() then return S.aspectMonkey end
    if want == "hawk" and S.aspectHawk:Known() then return S.aspectHawk end
    if S.aspectHawk:Known() then return S.aspectHawk end
    if S.aspectMonkey:Known() then return S.aspectMonkey end
    return nil
end

-- Re-up the combat aspect. Throttled: a cast the server refuses still returns
-- true from Cast, so an unthrottled retry would burn a global per tick.
function H.keepAspect()
    if not H.cfg.aspect_keep then return false end
    local aspect = H.aspectSpell()
    if aspect and H.auraMissing(aspect, player) and H.throttle("aspect", 3) then
        return aspect:Cast(player) and true or false
    end
    return false
end

-- Trueshot Aura: a party aura, 30 min, kept up if the talent is known.
function H.keepTrueshot()
    if not H.cfg.trueshot_aura or not S.trueshotAura:Known() then return false end
    if H.auraMissing(S.trueshotAura, player) and H.throttle("trueshot", 20) then
        return S.trueshotAura:Cast(player) and true or false
    end
    return false
end

-- === WHO IS ATTACKING US (nameplates are the only token source) ==========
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

local function defendTokens()
    local out = { "player" }
    if not H.cfg.engage_party then return out end
    local n = C.GroupSize() or 0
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
        local hostile, dead = false, true
        pcall(function()
            hostile = UnitCanAttack("player", t) and true or false
            dead = UnitIsDead(t) and true or false
        end)
        if hostile and not dead and C.MayTarget(t) then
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

C.ShouldFace = function()
    if not H.cfg.face_when_attacked then return nil end
    local mob, saw = findAttacker({ "player" })
    if not saw then return nil end
    return mob ~= nil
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

-- Respect a manual target clear so the player can run away.
local manualClearAt, prevGuid, prevDead = -1, nil, false
local function noteTargetChange()
    local cur = (target.exists and target.guid) or nil
    if prevGuid and not cur and not prevDead then manualClearAt = now() end
    prevGuid = cur
    prevDead = (target.exists and target.dead) or false
end
local function engageSuppressed()
    local secs = H.cfg.engage_respect_clear
    if secs <= 0 then return false end
    return (now() - manualClearAt) < secs
end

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
    return type(d) == "number" and d < 999 and d <= OPEN_RANGE_YD
end

local function kiteWillStep()
    local Kt = AA.Kiting or (AA.Engine and AA.Engine.Kiting)
    if not (Kt and Kt.WillStep) then return false end
    local ok, v = pcall(Kt.WillStep, Kt)
    return ok and v == true
end

-- Never idle in a fight: nothing of ours landed for 1.5 s with a live target
-- inside 12 yd -> cast the best attack there is.
local combatSince
local function antiIdle()
    local c = H.cfg
    if not player.combat then combatSince = nil; return end
    local t = now()
    combatSince = combatSince or t
    if not (target.exists and target.enemy) or target.dead then return end
    if player.casting or player.channeling then return end
    local d = target.distance
    if type(d) ~= "number" or d > 12 then return end
    local ref = combatSince
    local lc
    pcall(function() lc = player.lastCastAt end)
    if type(lc) == "number" and lc > ref then ref = lc end
    local fc = C._lastCast
    if type(fc) == "table" and type(fc.at) == "number" and fc.at > ref then ref = fc.at end
    if (t - ref) < 1.5 then return end
    if AA.combatHold then return end
    if C.Fleeing and C.Fleeing() then return end
    if kiteWillStep() then return end
    local Kt = AA.Kiting or (AA.Engine and AA.Engine.Kiting)
    if Kt and Kt._step then return end
    if d >= DEAD_ZONE_MAX_YD and S.autoShot:AutoRepeating() == true then return end
    if d <= MELEE_REACH_YD and H.meleeReady() and c.melee then
        if c.wing_clip and H.auraMissing(S.wingClip, target) and S.wingClip:Cast(target) then return end
        if C.StartAttack then pcall(C.StartAttack, "target") end
        if c.raptor_strike and S.raptorStrike:Cast(target) then return end
        if c.mongoose_bite and S.mongooseBite:Cast(target) then return end
    end
    if d >= DEAD_ZONE_MAX_YD then
        if c.arcane_shot and H.haveMana(c.mana_floor) and S.arcaneShot:Cast(target) then return end
        if c.auto_shot and S.autoShot:AutoRepeating() ~= true and S.autoShot:Cast(target) then return end
    elseif C.StartAttack and d <= MELEE_REACH_YD then
        pcall(C.StartAttack, "target")
    end
end

local tickBody
hunter:Init(function()
    tickBody()
    pcall(antiIdle)
end)


-- === SURVIVAL: THE PRIORITY LIST (Method, Rotation & Playstyle) ============
--
-- "Survival has a priority list, not a rotation." Before the pull: Hunter's Mark,
-- feed the pet, Trueshot Aura, the RIGHT TRACKING (Improved Tracking is a dead
-- talent otherwise). On the pull:
--   pet in -> Rapid Fire (+ racial) -> Aimed Shot to start -> Multi-Shot ->
--   Raptor Strike and Strider Kick on cooldown -> Mongoose Bite whenever it can
--   be cast (and AT ONCE after an Expose Prey proc: it does not stack, so a
--   second proc before you spend the first is lost damage) -> Explosive Trap on
--   packs / Immolation Trap on one target.
-- FULL MELEE additionally: Counterattack whenever usable and Summon Hawk (no
-- minimum range, so it is damage while in melee). WEAVING keeps the correct
-- aspect up (Deadly Aspects procs off Auto Shot) and goes in and out.
--
-- THE ROTATION CANNOT WALK THE CHARACTER: weaving's "run in and out" is the
-- driving script's (and aa/systems/kiting.lua's) job. This list simply uses the
-- right tool for the distance it finds itself at.

local TRACK_OF = {
    Beast = "trackBeasts", Humanoid = "trackHumanoids", Undead = "trackUndead",
    Demon = "trackDemons", Dragonkin = "trackDragonkin", Elemental = "trackElementals",
    Giant = "trackGiants",
}

function SPEC.fullMelee() return H.cfg.build == "full" end

-- Full melee stands in the mob's face: the back-away step would undo it.
function SPEC.backpedalAllowed() return not SPEC.fullMelee() end

function H.trackFor(creature)
    local c = H.cfg
    if not c.tracking or type(creature) ~= "string" then return false end
    local key = TRACK_OF[creature]
    if not key then return false end
    if H.lastTrack == key then return false end
    if not H.throttle("track", c.tracking_gap) then return false end
    local sp = S[key]
    if sp and sp:Known() and sp:Cast(player) then
        H.lastTrack = key
        return true
    end
    return false
end

-- A damage trap is laid at our feet, so it is only worth a global with the mob
-- on top of us -- and, if a pet is out to hold it, only when the mob is NOT
-- already on us (the guide: do not pull threat with Explosive / Immolation).
local function trapOk()
    local c = H.cfg
    if not c.traps then return false end
    if c.trap_aggro_guard and H.hasPet() and H.onMe() == true then return false end
    return true
end

function SPEC.rotate(d, tooClose)
    local c = H.cfg
    local full = SPEC.fullMelee()
    local inMelee = d <= math.min(c.melee_range, MELEE_REACH_YD)

    -- EXPOSE PREY: the proc does not stack, so a second proc before this one is
    -- spent is lost damage. Mongoose Bite is therefore the FIRST thing tried
    -- whenever we stand in melee reach: Castable() asks IsSpellUsable, so it only
    -- goes out when the client says the proc (or a dodge) has made it usable.
    if inMelee and c.expose_prey_asap and c.mongoose_bite and S.mongooseBite:Cast(target) then return true end

    local ctype
    pcall(function() ctype = target.creatureType end)
    if H.trackFor(ctype) then return true end

    if H.castMark() then return true end
    if H.escapes(d) then return true end

    if c.rapid_fire and H.cdWorth(c.cd_min_ttd) and S.rapidFire:Cast(player) then return true end

    if inMelee then
        if c.melee and C.StartAttack then pcall(C.StartAttack, "target") end

        if full and c.counterattack and S.counterattack:Cast(target) then return true end
        if c.strider_kick and S.striderKick:Cast(target) then return true end
        if c.raptor_strike and S.raptorStrike:Cast(target) then return true end

        if trapOk() then
            local adds = H.enemiesWithin(c.trap_range)
            if adds >= c.explosive_min_adds and S.explosiveTrap:Cast(player) then return true end
            if adds < c.explosive_min_adds and S.immolationTrap:Cast(player) then return true end
        end

        if full and c.summon_hawk and H.haveMana(c.mana_floor) and S.summonHawk:Cast(target) then return true end

        if not c.expose_prey_asap and c.mongoose_bite and S.mongooseBite:Cast(target) then return true end
        -- weaving wants the slow so the step back out is possible; full melee never leaves
        if not full and c.wing_clip and H.auraMissing(S.wingClip, target) and S.wingClip:Cast(target) then return true end
    end

    if H.concussive(d, tooClose) then return true end

    if not tooClose then
        -- Aimed Shot to START the fight, then the rest.
        if c.aimed_opener and H.haveMana(c.big_shot_floor) and S.aimedShot:Cast(target) then return true end
        if H.multiShot(tooClose) then return true end
        if c.summon_hawk and H.haveMana(c.mana_floor) and S.summonHawk:Cast(target) then return true end
        if c.arcane_shot and H.haveMana(c.mana_floor) and S.arcaneShot:Cast(target) then return true end
        if H.sting(tooClose) then return true end
    elseif not inMelee and c.melee and C.StartAttack and d <= MELEE_REACH_YD then
        pcall(C.StartAttack, "target")
    end

    return H.autoShot(tooClose)
end

function SPEC.ooc()
    local c = H.cfg
    if c.tracking and target.exists and target.enemy and not target.dead then
        local ctype
        pcall(function() ctype = target.creatureType end)
        return H.trackFor(ctype)
    end
    return false
end


-- === THE TICK ===========================================================
--
--   always        publish the back-away rule, engage whatever is on me / the party
--   out of combat revive/call pet -> aspect -> aura -> spec housekeeping ->
--                 top the pet up -> feed/train/stance
--   in combat     Mend Pet -> pet back -> aspect -> [target gate] -> pet attack ->
--                 flee-stop -> SPEC.rotate (the priority list proper)
tickBody = function()
    H.cfg = readCfg()
    local c = H.cfg
    pcall(H.refreshRanks)
    noteTargetChange()

    -- BACK AWAY TO KEEP SHOOTING: published to aa/systems/kiting.lua every tick
    -- so a panel change lands at once and a stale value expires.
    local Kt = AA.Kiting or (AA.Engine and AA.Engine.Kiting)
    if Kt and Kt.SetBackoff then
        local back = c.backpedal
        if SPEC.backpedalAllowed and not SPEC.backpedalAllowed() then back = false end
        local slowReady = false
        if back and target.exists and target.enemy and not target.dead then
            pcall(function()
                local d = target.distance
                if type(d) ~= "number" then return end
                if c.conc_shot and d >= 8 and d <= 20 and H.auraMissing(S.concussiveShot, target)
                    and H.haveMana(c.mana_floor) and S.concussiveShot:Castable(target) then slowReady = true end
                if c.wing_clip and d <= 5 and H.auraMissing(S.wingClip, target)
                    and S.wingClip:Castable(target) then slowReady = true end
            end)
        end
        pcall(Kt.SetBackoff, Kt, back, c.backpedal_yd, c.backpedal_start, slowReady)
    end

    -- === ENGAGE =========================================================
    local engageMob
    if c.auto_engage then
        engageMob = findAttacker(defendTokens())
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    -- The pet is fighting and we hold no usable foe: "pettarget" is the one
    -- target read that works on this client.
    if c.auto_engage and not engageSuppressed() and H.petWanted()
            and not (target.exists and target.enemy and not target.dead) then
        local fight = false
        pcall(function()
            fight = UnitAffectingCombat("pet") and UnitExists("pettarget")
                and UnitCanAttack("player", "pettarget") and not UnitIsDead("pettarget") and true or false
        end)
        if fight and targetUnit("pettarget") then return end
    end

    -- === OUT OF COMBAT ==================================================
    if not player.combat and not engageMob and not closingOnFoe() then
        if c.ammo_equip then
            local Bu = AA.Buying or (AA.Engine and AA.Engine.Buying)
            if Bu and Bu.EnsureAmmo then pcall(Bu.EnsureAmmo, Bu) end
        end

        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
        if player.mounted ~= false then return end

        local wantPet = H.petWanted()
        if wantPet then
            local lifeAct = H.resurrectAction(false)
            local HPC = petCare()
            if lifeAct == "revive" then
                if HPC and HPC.RevivePet then
                    if HPC:RevivePet() then H.lostTry = H.lostTry + 1 return end
                elseif S.revivePet:Cast(player) then H.lostTry = H.lostTry + 1 return end
            end
            if lifeAct == "call" then
                if HPC and HPC.CallPet then
                    if HPC:CallPet() then H.lostTry = H.lostTry + 1 return end
                elseif S.callPet:Known() and S.callPet:Cast(player) then H.lostTry = H.lostTry + 1 return end
            end
        end

        if c.aspect_keep then
            local nowT = now()
            if player.moving then H.movedAt = nowT end
            local travelling = c.travel_aspect and (player.moving or (nowT - (H.movedAt or -100)) < 4)
                and S.aspectCheetah:Known()
            if travelling then
                if H.auraMissing(S.aspectCheetah, player, { S.aspectPack }) and H.throttle("cheetah", 3) then
                    if S.aspectCheetah:Cast(player) then return end
                end
            elseif H.keepAspect() then
                return
            end
        end

        if H.keepTrueshot() then return end
        if SPEC.ooc and SPEC.ooc() then return end

        if wantPet and H.mendWanted(c.mend_pet_ooc_hp - 0.001) then
            if S.mendPet:Cast(player) then return end
        end

        local HPC = petCare()
        if wantPet and HPC and HPC.CareTick and not playerMounted() then
            local okC, owned = pcall(HPC.CareTick, HPC, {
                feed = c.pet_feed, train = c.pet_train, stance = c.pet_stance,
            })
            if okC and owned then return end
        end
        return
    end

    -- === IN COMBAT ======================================================
    local wantPet = H.petWanted()

    -- Mend Pet, cast on "player": casting on the pet token would turn the
    -- character to face it and select it (the framework's Cast does both).
    if wantPet and H.mendWanted(c.mend_pet_hp) then
        if S.mendPet:Cast(player) then return end
    end

    -- A dead or missing pet in a fight: only when it is safe to stand still.
    if wantPet then
        local HPC = petCare()
        local hpNow = player.hp
        local dd = target.exists and target.distance or nil
        if HPC and HPC.Resurrect and type(hpNow) == "number" and hpNow >= 50
                and not (type(dd) == "number" and dd < 8) then
            local act = H.resurrectAction(true)
            if act == "revive" and HPC.RevivePet and HPC:RevivePet() then return end
            if act == "call" and HPC.CallPet and HPC:CallPet() then return end
        end
    end

    if H.keepAspect() then return end

    if not target.exists or target.dead or not target.enemy then return end

    -- SEND THE PET AT WHAT WE SHOOT.
    if wantPet then
        local HPC = petCare()
        if HPC and HPC.CombatTick then
            pcall(HPC.CombatTick, HPC, { attack = c.pet_attack, mode = c.pet_attack_mode,
                growl = c.pet_growl, targetOk = true })
        end
    end

    -- A runner is stopped before it fetches its friends (Settings > Combat).
    if C.FleeStop and C.FleeStop.Act and C.FleeStop.Act(target, function(name)
            if name == "Concussive Shot" then return c.conc_shot end
            if name == "Wing Clip" then return c.wing_clip end
            return true
        end) then return end

    local d = target.distance
    if type(d) ~= "number" then d = 999 end
    local tooClose = d < DEAD_ZONE_MAX_YD

    if SPEC.rotate(d, tooClose) then return end
end

return hunter
