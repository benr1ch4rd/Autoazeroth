-- Paladin Holy (Forever) -- actor.lua
-- TIER 10. The priority list. Method WoW Forever Holy Paladin guide is the source; every
-- departure from it is called out where it happens. UNTESTED in game.
local unlocker, AA, ns = ...

-- A rotation is handed the ENGINE table as AA, so AA.Classic arrives via
-- LN.Classic (published in aa/core/engine_host.lua).
local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Paladin Holy (Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- Same engine-version guard as the shipped aa-classic bundles: a newer bundle on
-- an older framework would throw inside the tick on every pass.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.EquippedItem) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Paladin Holy (Forever) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end
local IDS = ns.ids or {}

local player, target = C.player, C.target

-- Spec is a STUB on Classic: 1.60 has no specialisations and Actor:Enabled() only
-- compares the CLASS token, so this number is never read by anything. It is NOT an
-- attested spec index. See the report; same shape as the aa-classic bundles.
local CLASSIC_SPEC = 1

local actor = C.Actor:New({ spec = CLASSIC_SPEC, class = "paladin" })

-- === SETTINGS ==========================================================
-- READ AT CALL TIME, NEVER AT FILE SCOPE (a file-scope read freezes the default).
-- Same helper names as the aa-classic bundles so check_bijection recognises them.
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
-- The controls that ship OFF: absent must mean the SHIPPED default, not true.
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- The WHY behind a decision, through the framework's Classic.Trace.
local function dbg(tag, every, fmt, ...)
    if C.Trace then C.Trace("palh:" .. tag, every, fmt, ...) end
end

local function now()
    return (GetTime and GetTime()) or 0
end

-- Launder a possibly-SECRET engine value into a plain number, or nil.
-- type() says "number" for a secret and tonumber(secret) is nil, so neither is
-- used: the project helper first, issecretvalue/secretunwrap as the fallback.
local function plainNum(v)
    if v == nil then return nil end
    local out
    pcall(function()
        if AA.UnwrapNum then out = AA.UnwrapNum(v) return end
        local raw = v
        if issecretvalue and issecretvalue(raw) then raw = secretunwrap(raw) end
        out = tonumber(raw)
    end)
    return (type(out) == "number") and out or nil
end

-- MANA FLOORS FAIL OPEN. player.mana is 0 both for an empty bar and for a refused
-- read, so a raw comparison reads "cannot tell" as "empty" and would switch the
-- whole rotation off. Every caller is a SPEND floor, so unreadable counts as above.
local function manaAbove(floor)
    local m, max = player.mana, player.powerMax
    if type(m) ~= "number" or type(max) ~= "number" or max <= 0 then
        return true
    end
    return m >= floor
end

-- === THE PAIRED-RANK PIN ===============================================
-- Some chains on this build pair every real rank with a ZERO-COST twin at the same
-- level (Holy Light, Flash of Light, Holy Shock, Divine Storm -- measured in
-- aa-classic/spells.lua). The framework resolves the chain from the END, so if the
-- twin is reported known the rotation would cast the effect instead of the spell.
-- Self-disabling: it only acts when the id the framework would cast has NO power
-- cost, which is the positive signature of the hazard. `_fixedId` is the
-- framework's own seam for pinning an id. Same logic as aa-classic/actor.lua.
local PINNED = { "holyLight", "flashOfLight", "holyShock", "divineLight" }
local pinnedAtLevel = nil
local pinWarned = false

local function costBearing(id)
    if type(id) ~= "number" or not (C_Spell and C_Spell.GetSpellPowerCost) then
        return nil                      -- cannot tell
    end
    local found, read = false, false
    pcall(function()
        local list = C_Spell.GetSpellPowerCost(id)
        if type(list) ~= "table" then return end
        read = true
        for i = 1, #list do
            local row = list[i]
            local c = plainNum(row and row.cost)
            local p = plainNum(row and row.costPercent)
            if (c and c > 0) or (p and p > 0) then found = true end
        end
    end)
    -- nil = the cost could not be read. MEASURED 2026-12-01 (Forever, L22): the
    -- zero-cost twins (Holy Light 19968/19980, Flash of Light 19993) answer nil
    -- here while the real ranks answer a MANA row, so nil is the twin's own
    -- signature. The caller decides with that in mind; see pinCostBearingRanks.
    if not read then return nil end
    return found
end

local function pinCostBearingRanks()
    local lvl = plainNum(player.level) or 0
    if pinnedAtLevel == lvl then return end
    pinnedAtLevel = lvl

    local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
    if not (CS and CS.Ranks and CS.Known) then return end

    for i = 1, #PINNED do
        local spell = S[PINNED[i]]
        if spell and spell.Id then
            spell._fixedId = nil
            spell._rankIds = nil
            local plain = spell:Id()
            -- true: a real rank, leave it. false: positively free, the twin.
            -- nil: unreadable -- look for a rank that DOES cost mana, and pin
            -- only if one is found (an unreadable cost alone never disables).
            local plainCost = plain and costBearing(plain)
            if plain and plainCost ~= true then
                local pick
                local ok, chain = pcall(CS.Ranks, CS, spell.name)
                if ok and type(chain) == "table" then
                    for j = #chain, 1, -1 do
                        local row = chain[j]
                        local lv, id = row and row[1], row and row[2]
                        if type(id) == "number"
                            and (type(lv) ~= "number" or lv <= lvl)
                            and CS:Known(id) and costBearing(id) == true then
                            pick = id
                            break
                        end
                    end
                end
                if pick then
                    spell._fixedId = pick
                elseif plainCost == false then
                    spell._fixedId = 0
                end
                spell._rankIds = nil
                if (pick or plainCost == false) and AA.Log and not pinWarned then
                    pinWarned = true
                    AA.Log:Warn("Rotation", "Paladin Holy (Forever): %s resolved to a zero-cost variant (%s); "
                        .. "pinned to %s (paired-rank hazard).",
                        tostring(spell.name), tostring(plain), tostring(pick))
                end
            end
        end
    end
end

-- === HELPERS ===========================================================

-- Is this buff missing from us, counting EVERY rank and every same-slot spell?
-- UNKNOWN MEANS LEAVE IT ALONE: BuffMissing counts an unreadable aura as present.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- Seconds left on a buff of ours, nil for "no rank of it is up", 0 for "up, timer
-- unreadable".
local function buffSecs(spell)
    if not spell or not spell.BuffRemains then return nil end
    local left
    pcall(function() left = spell:BuffRemains(player) end)
    return left
end

local function targetHp()
    local hp = target.hp
    if type(hp) ~= "number" or target.hpMax <= 0 then return nil end
    return hp
end

local function myHp()
    local hp = player.hp
    if type(hp) ~= "number" or player.hpMax <= 0 then return nil end
    return hp
end

-- Distance to the target, nil for "cannot tell" (999 is a sentinel, not a range).
local function targetRange()
    local d = target.distance
    if type(d) ~= "number" or d >= 999 then return nil end
    return d
end

local function haveFoe()
    return (target.exists and target.enemy and not target.dead) and true or false
end

local function isUndeadOrDemon()
    local t
    pcall(function() t = target.creatureType end)
    if type(t) ~= "string" then return nil end     -- cannot tell
    return (t == "Undead" or t == "Demon")
end

local function groupMembers()
    local n = C.GroupSize() or 0
    local members = n - 1
    if members > 4 then members = 4 end
    if members < 0 then members = 0 end
    return members
end


-- === SEAL UPKEEP =======================================================
-- Judgement does NOT consume the seal on this build (Method: "Seals no longer are
-- consumed by our Judgements"), so upkeep is a refresh TIMER read off
-- Spell:BuffRemains, not a re-cast after every judgement. Seals last 30 s.
local SEAL_KEYS = { "sealWisdom", "sealLight", "sealRighteousness" }

-- Is ANY seal of ours up? An unreadable aura counts as up (BuffMissing says so),
-- which is the safe direction for the only thing gated on it: Judgement.
local function sealUpAny()
    for i = 1, #SEAL_KEYS do
        local s = S[SEAL_KEYS[i]]
        if s and s:Known() and not buffMissing(s) then return true end
    end
    return false
end

-- Cast `seal` if it is missing, or if its timer is inside the refresh window.
local function runSeal(seal, force)
    if not seal or not seal:Known() then return false end
    if not manaAbove(number("palh_seal_mana", 5)) then return false end
    if not player.combat and not force then return false end

    local left = buffSecs(seal)
    if left == nil then
        -- Nothing of this seal is up. Confirm through BuffMissing, which counts an
        -- UNREADABLE aura as present, so a refused read cannot loop the cast.
        if not buffMissing(seal) then return false end
    else
        local window = number("palh_seal_refresh", 4)
        if window <= 0 then return false end
        if left <= 0 then return false end          -- up, timer unreadable
        if left > window then return false end
    end
    return seal:Cast(player) and true or false
end

-- Out of combat: either always (off by default; a 30 s buff re-cast across a whole
-- zone is waste) or only with an enemy selected, which is the pre-pull case.
local function runSealOoc(seal)
    if enabledOff("palh_seal_ooc") then return runSeal(seal, true) end
    if enabled("palh_seal_prepull") and haveFoe() then return runSeal(seal, true) end
    return false
end


-- === AURA ==============================================================
-- One slot, permanent duration: one global per login. The slot is shared, so the
-- aura counts as present when ANY paladin aura of ours is up -- otherwise a hand-
-- chosen aura would be overwritten on every tick, for ever.
local AURA_MAP = {
    devotion      = "devotionAura",
    retribution   = "retributionAura",
    concentration = "concentrationAura",
}
local AURA_KEYS = { "devotionAura", "retributionAura", "concentrationAura" }
local AURA_EXTRA = nil
local lastAuraName = nil

local function wantedAura()
    local want = setting("palh_aura_pick", "devotion")
    if want == "none" then return nil end
    local s = S[AURA_MAP[want] or ""]
    if s and s:Known() then return s end
    -- A pick not trained yet falls back rather than leaving the slot empty.
    for i = 1, #AURA_KEYS do
        local f = S[AURA_KEYS[i]]
        if f and f:Known() then return f end
    end
    return nil
end

local function runAura()
    local aura = wantedAura()
    if not aura then return false end

    -- A CHANGED CHOICE forces exactly one overwrite (the slot is full of the old
    -- aura, which never expires to make room). nil = nothing applied this session,
    -- so no grounds to overwrite what is already up.
    if lastAuraName and lastAuraName ~= aura.name then
        if aura:Cast(player) then
            lastAuraName = aura.name
            return true
        end
        return false
    end

    if not AURA_EXTRA then
        AURA_EXTRA = { S.devotionAura, S.retributionAura, S.concentrationAura }
    end
    if not buffMissing(aura, AURA_EXTRA) then
        if not lastAuraName then lastAuraName = aura.name end
        return false
    end
    if aura:Cast(player) then
        lastAuraName = aura.name
        return true
    end
    return false
end


-- === BLESSINGS =========================================================
-- One blessing per target per paladin. The GREATER version of the same blessing
-- sits in the same slot and is STRONGER, so it is passed as `extra`: without that a
-- raid's Greater Blessing of Kings reads as "missing", we cast, the server refuses
-- to replace a stronger buff, and we try again for ever.
local BLESS_MAP = {
    might   = { "blessingOfMight",   "greaterMight" },
    kings   = { "blessingOfKings",   "greaterKings" },
    wisdom  = { "blessingOfWisdom",  "greaterWisdom" },
    light   = { "blessingOfLight",   "greaterLight" },
}
local blessAt = {}          -- [who] = time of our last attempt

local function blessingFor(pick)
    local row = BLESS_MAP[pick]
    if not row then return nil, nil end
    local spell = S[row[1]]
    if not spell or not spell:Known() then return nil, nil end
    local greater = S[row[2]]
    return spell, greater and { greater } or nil
end

local function blessGapOpen(who)
    local last = blessAt[who]
    return last == nil or (now() - last) >= number("palh_blessing_gap", 60)
end

local function runBlessing()
    local pick = setting("palh_blessing_pick", "kings")
    if pick == "none" then return false end
    local spell, extra = blessingFor(pick)
    if not spell then return false end

    if enabled("palh_blessing_self") and buffMissing(spell, extra) and blessGapOpen("self") then
        if spell:Cast(player) then
            blessAt.self = now()
            dbg("bless:self", 5, "blessing on self")
            return true
        end
    end

    -- Party members only out of combat: a buff round in a fight costs the GCDs the
    -- rotation needs, and it needs the member in range, which Cast checks.
    if enabled("palh_blessing_party") and not player.combat then
        for i = 1, groupMembers() do
            local unit = C.party[i]
            local who = "party" .. i
            local ok, isHuman = pcall(function()
                return unit and unit.exists and not unit.dead and unit.player and true or false
            end)
            if ok and isHuman and blessGapOpen(who)
                and spell:BuffMissing(unit, extra) then
                if spell:Cast(unit) then
                    blessAt[who] = now()
                    dbg("bless:" .. who, 5, "blessing on %s", who)
                    return true
                end
            end
        end
    end
    return false
end


-- === PANIC BUTTONS =====================================================
-- Self defensives, cheapest answer first, each gated only on its own cooldown (the
-- client refuses what is on cooldown and a refusal costs a comparison). An
-- unreadable health value does nothing: a nil is a question, not an emergency.
local function runPanic()
    local hp = myHp()
    if hp == nil then return false end
    if enabled("palh_divine_protection") and S.divineProtection:Known()
        and hp <= number("palh_divine_protection_hp", 35) then
        if S.divineProtection:Cast(player) then return true end
    end
    if enabled("palh_divine_shield") and S.divineShield:Known()
        and hp <= number("palh_divine_shield_hp", 20) then
        if S.divineShield:Cast(player) then return true end
    end
    if enabled("palh_lay_on_hands") and S.layOnHands:Known()
        and hp <= number("palh_lay_on_hands_hp", 12) then
        if S.layOnHands:Cast(player) then return true end
    end
    return false
end


-- === CLEANSE ===========================================================
-- Cleanse (Disease, Poison, Magic) is preferred to Purify (Disease, Poison). WHAT
-- to cure comes from Unit.dispellable(types), a list or nil; nil covers both "none
-- recorded" and "cannot tell", so this only ever acts on POSITIVE evidence.
local CLEANSE_GAP_SECS = 3
local CLEANSE_TYPES_PURIFY = { Disease = true, Poison = true }
local CLEANSE_TYPES_CLEANSE = { Disease = true, Poison = true, Magic = true }
local lastCleanseAt = nil

local function cleanseSpell()
    if S.cleanse and S.cleanse:Known() then return S.cleanse, CLEANSE_TYPES_CLEANSE end
    if S.purify and S.purify:Known() then return S.purify, CLEANSE_TYPES_PURIFY end
    return nil
end

local function curable(unit, types)
    if not unit then return false end
    local list
    pcall(function()
        if unit.exists and not unit.dead then list = unit.dispellable(types) end
    end)
    return type(list) == "table" and #list > 0
end

local function runCleanse(inCombat)
    if inCombat then
        if not enabledOff("palh_cleanse_combat") then return false end
    else
        if not enabled("palh_cleanse_ooc") then return false end
    end
    local spell, types = cleanseSpell()
    if not spell then return false end
    local t = now()
    if lastCleanseAt and t - lastCleanseAt < CLEANSE_GAP_SECS then return false end
    if not manaAbove(number("palh_cleanse_mana", 30)) then return false end

    local function go(unit, who)
        if not spell:Cast(unit) then return false end
        lastCleanseAt = t
        dbg("cleanse:" .. who, 2, "cleanse on %s", who)
        return true
    end

    if curable(player, types) and go(player, "me") then return true end
    for i = 1, groupMembers() do
        local unit = C.party[i]
        if curable(unit, types) and go(unit, "party" .. i) then return true end
    end
    return false
end


-- === RESURRECT =========================================================
-- Out of combat only (a ten second cast), and ONLY on a positive "dead": an
-- unreadable unit is a question, and casting a rez at it every tick is wrong.
local function runRez()
    if not enabled("palh_rez") then return false end
    if not S.redemption:Known() then return false end
    for i = 1, groupMembers() do
        local unit = C.party[i]
        local isDead = false
        pcall(function()
            isDead = (unit and unit.exists and unit.dead and unit.player) and true or false
        end)
        if isDead and S.redemption:Cast(unit) then return true end
    end
    return false
end


-- === HOLY: THE ROSTER ==================================================
-- Method: Holy Paladins "don't have a set rotation or ramp. We are reactive
-- healers." So this is a TRIAGE: pick who is hurt worst, pick the spell that fits
-- the hole, never heal what does not need it.
--
-- ROSTER LIMIT: the framework exposes `player` and party1-4 only (C.party,
-- "no raid tokens" -- CBAPI-11), so this heals a 5-man. It does not heal a raid.
local function isTank(unit)
    local r
    pcall(function() r = unit.role end)
    return r == "TANK"
end

local function roster()
    local list, n = {}, 0
    local rangeMax = number("palh_range", 40)
    local function add(unit, token)
        local ok, good = pcall(function()
            return unit and unit.exists and not unit.dead and unit.hpMax > 0
        end)
        if not ok or not good then return end
        local hp = unit.hp
        if type(hp) ~= "number" then return end       -- unreadable: skip, do not guess
        if token ~= "player" then
            -- 999 is the "unreadable" sentinel, not a range: keep such a member.
            local d = unit.distance
            if type(d) == "number" and d < 999 and d > rangeMax then return end
        end
        n = n + 1
        list[n] = { unit = unit, hp = hp, token = token, tank = isTank(unit) }
    end
    if enabled("palh_include_self") then add(player, "player") end
    for i = 1, groupMembers() do add(C.party[i], "party" .. i) end
    return list
end

-- === PROCS =============================================================
-- Infusion of Light (Holy talent): Method calls a Holy Light under it "very
-- powerful". IDS.infusionOfLight lists the PROC buff ids (see spells.lua), not
-- the talent. A stack of 0 (unreadable or absent) just means the proc is not
-- assumed -- the build falls back to Flash of Light. Positive evidence only.
local function infusionUp()
    local ids = IDS.infusionOfLight
    if type(ids) ~= "table" then ids = { ids } end
    for i = 1, #ids do
        local n
        pcall(function() n = player.buffStacks(ids[i]) end)
        if type(n) == "number" and n > 0 then return true end
    end
    return false
end

local function isBusy()
    local busy = false
    pcall(function() busy = (player.casting or player.channeling) and true or false end)
    return busy
end

-- === ONE HEAL DECISION =================================================
local function pickBigHeal()
    if enabledOff("palh_divine_light") and S.divineLight:Known() then return S.divineLight end
    if S.holyLight:Known() then return S.holyLight end
    if S.divineLight:Known() then return S.divineLight end
    return nil
end

-- Who we last started a heal on, and when. An emergency may stop a cast in flight to
-- switch to someone worse off, but never the heal that is already on that same
-- member: stopping it on the next tick would restart the same cast for ever.
local lastHealToken, lastHealAt = nil, -100

local function startHeal(spell, entry)
    if spell:Cast(entry.unit) then
        lastHealToken, lastHealAt = entry.token, now()
        return true
    end
    return false
end

local function runHeal()
    local list = roster()
    if #list == 0 then return false end

    local inFight = player.combat and true or false
    local bias = number("palh_tank_bias", 5)
    local low, lowEff
    local hurtForVigil = 0
    local vigilHp = number("palh_vigil_hp", 65)
    for i = 1, #list do
        local e = list[i]
        local eff = e.hp - (e.tank and bias or 0)
        if lowEff == nil or eff < lowEff then low, lowEff = e, eff end
        if e.hp <= vigilHp then hurtForVigil = hurtForVigil + 1 end
    end
    if not low then return false end
    local hp = low.hp

    local threshold = inFight and number("palh_heal_hp", 90) or number("palh_topoff_hp", 95)
    local emergency = hp <= number("palh_emergency_hp", 35)

    -- Lay on Hands: anyone, any mana, the lowest threshold of all.
    if enabled("palh_lay_on_hands") and S.layOnHands:Known()
        and hp <= number("palh_lay_on_hands_hp", 12) then
        if startHeal(S.layOnHands, low) then
            dbg("loh", 3, "lay on hands on %s at %s", low.token, tostring(hp))
            return true
        end
    end

    -- Light's Vigil: Method says to treat it "more like a healing cooldown than a
    -- spell to use whenever it's available" -- so it needs a party-wide hole.
    if inFight and enabled("palh_vigil") and S.lightsVigil:Known()
        and hurtForVigil >= number("palh_vigil_count", 3)
        and manaAbove(number("palh_vigil_mana", 40)) then
        if startHeal(S.lightsVigil, low) then return true end
    end

    if hp > threshold then return false end
    if not emergency then
        if not manaAbove(number("palh_oom_floor", 8)) then return false end
        if not inFight and not manaAbove(number("palh_topoff_mana", 30)) then return false end
    end

    -- An emergency stops a cast already in flight: Spell:Cast refuses over a cast,
    -- and a heal landing after the target is dead is worth nothing.
    if emergency and isBusy() and enabled("palh_stop_cast") then
        -- The cast in flight is already on this member: let it land.
        if lastHealToken == low.token and now() - lastHealAt < 4 then return false end
        local P = AA.Engine and AA.Engine.protected
        if P and P.SpellStopCasting then
            pcall(function() P.SpellStopCasting() end)
            return true
        end
    end

    -- Holy Shock: instant. Method says it is undertuned and "fills a few niches":
    -- healing while moving, or an emergency you cannot spend a cast on.
    if enabled("palh_hs") and S.holyShock:Known() then
        local want = (player.moving and enabled("palh_hs_moving"))
            or (emergency and hp <= number("palh_hs_hp", 40))
        if want and startHeal(S.holyShock, low) then return true end
    end
    if player.moving then return false end      -- cast-time heals: moving cancels them

    -- Divine Favor: "save it for a Holy Light cast when you need a big heal"; the
    -- guaranteed crit also triggers Illumination. Off the global, so it spends no
    -- tick of healing.
    local big = pickBigHeal()
    if big and enabled("palh_divine_favor") and S.divineFavor:Known()
        and hp <= number("palh_df_hp", 45) and S.divineFavor:Cooldown() <= 0
        and buffMissing(S.divineFavor) then
        if S.divineFavor:Cast(player) then return true end
    end

    -- Which spell: a deep hole -> the big heal (Holy Light, free under Infusion);
    -- a shallow one -> Flash of Light, the mana-efficient bread and butter.
    local deep = hp <= number("palh_hl_hp", 55)
    local infusion = enabled("palh_infusion") and infusionUp()
        and hp <= number("palh_infusion_hp", 75)
    local spell
    if emergency or deep or infusion then spell = big end
    if not spell and S.flashOfLight:Known() then spell = S.flashOfLight end
    if not spell then spell = big end
    if not spell then return false end
    dbg("heal", 1, "heal %s at %s with %s", low.token, tostring(hp), tostring(spell.name))
    return startHeal(spell, low)
end

-- === OATH OF LIGHT =====================================================
-- Method: "essentially a reversed Beacon ... on a single target. In most
-- situations this buff should go on the tank." Bound by id (talent 1328548), so it
-- is Known-gated and inert on a character without the talent. Presence is read off
-- the target's aura; an unreadable aura reads as present (never as missing), and a
-- cast gap stops a refusal from looping.
local oathAt = nil

local function oathTarget()
    local mode = setting("palh_oath_target", "tank")
    if mode == "off" then return nil end
    if mode == "self" then return player end
    local best, bestMax = nil, nil
    for i = 1, groupMembers() do
        local u = C.party[i]
        local ok, good = pcall(function() return u and u.exists and not u.dead end)
        if ok and good then
            if isTank(u) then return u end
            local m = plainNum(u.hpMax)
            if m and (bestMax == nil or m > bestMax) then best, bestMax = u, m end
        end
    end
    -- No assigned tank: the sturdiest member, only if clearly sturdier than us.
    local mine = plainNum(player.hpMax)
    if best and mine and bestMax >= mine * 1.25 then return best end
    return player
end

local function runOath()
    if not enabled("palh_oath") or not S.oathOfLight:Known() then return false end
    local gap = number("palh_oath_gap", 60)
    if oathAt and now() - oathAt < gap then return false end
    local unit = oathTarget()
    if not unit then return false end
    local up = true
    pcall(function() up = unit.buff(IDS.oathOfLight) end)
    if up then return false end
    if not manaAbove(number("palh_oom_floor", 8)) then return false end
    if S.oathOfLight:Cast(unit) then
        oathAt = now()
        dbg("oath", 5, "oath of light cast")
        return true
    end
    return false
end

-- === SEAL OF WISDOM AND JUDGEMENT ======================================
-- Method's pre-pull list: the right aura, Oath, Seal of Wisdom, and the first GCD
-- on Judgement (Judgement of Wisdom is the party's mana return). Only when nobody
-- needs a heal -- runHeal returned false first -- and only while mana is not full.
local SEAL_PICK = {
    wisdom        = "sealWisdom",
    light         = "sealLight",
    righteousness = "sealRighteousness",
}

local function wantedSeal()
    local pick = setting("palh_seal_pick", "wisdom")
    if pick == "none" then return nil end
    local key = SEAL_PICK[pick] or "sealWisdom"
    local s = S[key]
    if s and s:Known() then return s end
    for _, k in ipairs({ "sealWisdom", "sealLight", "sealRighteousness" }) do
        if S[k]:Known() then return S[k] end
    end
    return nil
end

local function runJudge()
    if not enabled("palh_judgement") or not S.judgement:Known() or not haveFoe() then
        return false
    end
    local m = player.mana
    if type(m) == "number" and m > number("palh_judgement_mana_below", 90) then return false end
    if not sealUpAny() then
        return runSeal(wantedSeal(), true)
    end
    return S.judgement:Cast(target) and true or false
end

actor:Init(function()
    pinCostBearingRanks()

    -- The bubble and the protection are above everything, then the roster.
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    local mountOk = player.combat or player.mounted == false
    if mountOk and runPanic() then return end

    if not player.combat then
        if player.mounted ~= false then return end
        if runAura() then return end
        if runBlessing() then return end
        if runOath() then return end
        if runRez() then return end
        if runCleanse(false) then return end
        if runHeal() then return end
        runSealOoc(wantedSeal())
        return
    end

    if runHeal() then return end
    if runOath() then return end
    if runCleanse(true) then return end
    if runAura() then return end
    -- Nobody needs healing this tick: spend it on mana return.
    if runJudge() then return end
end)

return actor
