-- Paladin Retribution (Forever) -- actor.lua
-- TIER 10. The priority list. Method WoW Forever Retribution Paladin guide is the source; every
-- departure from it is called out where it happens. UNTESTED in game.
local unlocker, AA, ns = ...

-- A rotation is handed the ENGINE table as AA, so AA.Classic arrives via
-- LN.Classic (published in aa/core/engine_host.lua).
local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Paladin Retribution (Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- Same engine-version guard as the shipped aa-classic bundles: a newer bundle on
-- an older framework would throw inside the tick on every pass.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.EquippedItem) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Paladin Retribution (Forever) needs engine 1.14 or newer, so it was not loaded.")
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
    if C.Trace then C.Trace("palr:" .. tag, every, fmt, ...) end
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
local PINNED = { "holyLight", "flashOfLight", "holyShock", "divineStorm" }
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
                    AA.Log:Warn("Rotation", "Paladin Retribution (Forever): %s resolved to a zero-cost variant (%s); "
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
local SEAL_KEYS = { "sealCommand", "sealRighteousness", "sealWisdom", "sealLight", "sealMartyrdom" }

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
    if not manaAbove(number("palr_seal_mana", 5)) then return false end
    if not player.combat and not force then return false end

    local left = buffSecs(seal)
    if left == nil then
        -- Nothing of this seal is up. Confirm through BuffMissing, which counts an
        -- UNREADABLE aura as present, so a refused read cannot loop the cast.
        if not buffMissing(seal) then return false end
    else
        local window = number("palr_seal_refresh", 4)
        if window <= 0 then return false end
        if left <= 0 then return false end          -- up, timer unreadable
        if left > window then return false end
    end
    return seal:Cast(player) and true or false
end

-- Out of combat: either always (off by default; a 30 s buff re-cast across a whole
-- zone is waste) or only with an enemy selected, which is the pre-pull case.
local function runSealOoc(seal)
    if enabledOff("palr_seal_ooc") then return runSeal(seal, true) end
    if enabled("palr_seal_prepull") and haveFoe() then return runSeal(seal, true) end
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
    local want = setting("palr_aura_pick", "retribution")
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
    return last == nil or (now() - last) >= number("palr_blessing_gap", 60)
end

local function runBlessing()
    local pick = setting("palr_blessing_pick", "kings")
    if pick == "none" then return false end
    local spell, extra = blessingFor(pick)
    if not spell then return false end

    if enabled("palr_blessing_self") and buffMissing(spell, extra) and blessGapOpen("self") then
        if spell:Cast(player) then
            blessAt.self = now()
            dbg("bless:self", 5, "blessing on self")
            return true
        end
    end

    -- Party members only out of combat: a buff round in a fight costs the GCDs the
    -- rotation needs, and it needs the member in range, which Cast checks.
    if enabled("palr_blessing_party") and not player.combat then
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
    if enabled("palr_divine_protection") and S.divineProtection:Known()
        and hp <= number("palr_divine_protection_hp", 35) then
        if S.divineProtection:Cast(player) then return true end
    end
    if enabled("palr_divine_shield") and S.divineShield:Known()
        and hp <= number("palr_divine_shield_hp", 20) then
        if S.divineShield:Cast(player) then return true end
    end
    if enabled("palr_lay_on_hands") and S.layOnHands:Known()
        and hp <= number("palr_lay_on_hands_hp", 12) then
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
        if not enabledOff("palr_cleanse_combat") then return false end
    else
        if not enabled("palr_cleanse_ooc") then return false end
    end
    local spell, types = cleanseSpell()
    if not spell then return false end
    local t = now()
    if lastCleanseAt and t - lastCleanseAt < CLEANSE_GAP_SECS then return false end
    if not manaAbove(number("palr_cleanse_mana", 30)) then return false end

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
    if not enabled("palr_rez") then return false end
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


-- === MELEE HELPERS ====================================================
-- How many hostiles are within the user's chosen radius? Count() never counts a
-- unit whose distance is unreadable, so this can only UNDER-count.
local function meleeAdds()
    local ok, n = pcall(function() return C.enemies:Count(number("palr_aoe_range", 8)) end)
    if not ok or type(n) ~= "number" then n = 0 end
    if n == 0 and haveFoe() then
        -- The list can be empty while the target is plainly on top of us.
        local d = targetRange()
        if d and d <= number("palr_aoe_range", 8) then n = 1 end
    end
    return n
end

-- The swing is the floor under all melee damage. The command, its rate limit and
-- its guards (living enemy target, not known to be out of melee, not already
-- swinging) live in C.StartAttack; only the user's toggle is here.
local function attackIfNeeded()
    if not enabled("palr_auto_attack") then return end
    C.StartAttack(target)
end

local function runInterrupt()
    if not enabled("palr_interrupt") then return false end
    if not C.ShouldInterrupt(target) then return false end
    if not manaAbove(number("palr_interrupt_mana", 10)) then return false end
    if S.rebuke:Known() and S.rebuke:Cast(target) then return true end
    if enabledOff("palr_hoj_interrupt") and S.hammerOfJustice:Known() then
        return S.hammerOfJustice:Cast(target) and true or false
    end
    return false
end

-- A STUN ON A RUNNER: a fleeing mob pulls its friends on the way out. An unreadable
-- health value is NOT low -- inventing a runner would spend a minute-long cooldown
-- on nothing.
local function runRunnerStun()
    if not enabledOff("palr_hoj_runner") then return false end
    if not S.hammerOfJustice:Known() then return false end
    local hp = targetHp()
    if hp == nil or hp > number("palr_hoj_runner_hp", 25) then return false end
    return S.hammerOfJustice:Cast(target) and true or false
end

-- Hammer of Wrath is the execute: an unreadable health value is NOT low.
local function runHammerOfWrath()
    if not enabled("palr_hammer_of_wrath") or not S.hammerOfWrath:Known() then return false end
    if not manaAbove(number("palr_mana_floor", 25)) then return false end
    local hp = targetHp()
    if hp == nil or hp > number("palr_how_hp", 20) then return false end
    return S.hammerOfWrath:Cast(target) and true or false
end

local function runExorcism()
    if not enabled("palr_exorcism") or not S.exorcism:Known() then return false end
    if not manaAbove(number("palr_mana_floor", 25)) then return false end
    if enabled("palr_exorcism_undead_only") then
        -- Unreadable type TRIES: an invalid target neither consumes the mana nor
        -- starts the cooldown, so being wrong costs one comparison.
        if isUndeadOrDemon() == false then return false end
    end
    return S.exorcism:Cast(target) and true or false
end

local function runConsecration(adds)
    if not enabled("palr_consecration") or not S.consecration:Known() then return false end
    if adds < number("palr_consecration_adds", 1) then return false end
    if not manaAbove(number("palr_consecration_mana", 45)) then return false end
    return S.consecration:Cast(player) and true or false
end

local function runHolyStrike()
    if not enabled("palr_holy_strike") or not S.holyStrike:Known() then return false end
    if not manaAbove(number("palr_mana_floor", 25)) then return false end
    return S.holyStrike:Cast(target) and true or false
end

local function runJudgement()
    if not enabled("palr_judgement") or not S.judgement:Known() then return false end
    if not manaAbove(number("palr_judgement_mana", 15)) then return false end
    if enabled("palr_judgement_needs_seal") and not sealUpAny() then return false end
    return S.judgement:Cast(target) and true or false
end

-- Swift Judgement: Method (Protection page) says it "reset[s] your Judgement CD".
-- It is free and on a 60 s cooldown, so it is spent only when Judgement is
-- actually on cooldown -- spent while Judgement is ready it resets nothing.
local function runSwiftJudgement()
    if not enabled("palr_swift_judgement") then return false end
    if not (S.swiftJudgement:Known() and S.judgement:Known()) then return false end
    if S.swiftJudgement:Cooldown() > 0 then return false end
    if S.judgement:Cooldown() <= 1.5 then return false end
    if not manaAbove(number("palr_judgement_mana", 15)) then return false end
    if enabled("palr_judgement_needs_seal") and not sealUpAny() then return false end
    return S.swiftJudgement:Cast(player) and true or false
end

-- Righteous Fury: keep it up with more than `refresh` seconds left (Method asks for
-- more than five minutes before a pull). Re-cast mid-fight only when it is gone.
local function runRighteousFury()
    local refresh = number("palr_rf_refresh", 300)
    local spell = S.righteousFury
    if not spell:Known() then return false end
    local left = buffSecs(spell)
    if left == nil then
        if not buffMissing(spell) then return false end
    else
        if left <= 0 then return false end
        if player.combat then return false end
        if left > refresh then return false end
    end
    return spell:Cast(player) and true or false
end


-- === SELF HEALING ======================================================
-- When WE last started a self heal. The emergency path may stop a cast in flight,
-- but never a heal of ours that is already doing the job: stopping it on the next
-- tick would cancel and restart the same heal for ever.
local selfHealAt = -100

local function pickSelfHeal()
    local want = setting("palr_emergency_spell", "auto")
    if want == "holy" and S.holyLight:Known() then return S.holyLight end
    if want == "flash" and S.flashOfLight:Known() then return S.flashOfLight end
    -- AUTO: a 1.5 s cast that lands beats a 2.5 s cast that finishes after you are
    -- dead, so Flash of Light in a fight; out of combat only mana per point of
    -- health matters, so the big heal.
    if player.combat then
        if S.flashOfLight:Known() then return S.flashOfLight end
        if S.holyLight:Known() then return S.holyLight end
    else
        if S.holyLight:Known() then return S.holyLight end
        if S.flashOfLight:Known() then return S.flashOfLight end
    end
    return nil
end

-- Below the health slider AND above the mana slider: heal. A cast of ours in
-- flight is stopped first (Spell:Cast refuses over a cast in flight), which spends
-- this tick; the heal goes out on the next.
local function runEmergencyHeal()
    if not enabled("palr_emergency_heal") then return false end
    local hp = myHp()
    if hp == nil or hp > number("palr_emergency_hp", 35) then return false end
    if not manaAbove(number("palr_emergency_mana", 15)) then return false end
    local heal = pickSelfHeal()
    if not heal then return false end
    if player.moving then return false end      -- cast-time heal: moving cancels it
    local busy = false
    pcall(function() busy = (player.casting or player.channeling) and true or false end)
    if busy then
        -- Our own heal is still landing: let it.
        if now() - selfHealAt < 4 then return false end
        local P = AA.Engine and AA.Engine.protected
        if P and P.SpellStopCasting then
            pcall(function() P.SpellStopCasting() end)
            return true
        end
    end
    dbg("emerg", 3, "emergency heal at %s percent", tostring(hp))
    if heal:Cast(player) then
        selfHealAt = now()
        return true
    end
    return false
end

-- Out of combat, turn leftover mana into health: no mana floor, there is nothing to
-- save it for.
local function runTopUp()
    if not enabled("palr_topup") then return false end
    if player.combat then return false end
    local hp = myHp()
    if hp == nil or hp > number("palr_topup_hp", 70) then return false end
    local heal = pickSelfHeal()
    if not heal then return false end
    if player.moving then return false end
    if heal:Cast(player) then
        selfHealAt = now()
        return true
    end
    return false
end


-- === RETRIBUTION: THE TWO BUILDS =======================================
-- Method lists two builds with two priority lists:
--   Deep Retribution: Seal of Command, Judgement, Hammer of Wrath <=20%, Holy
--     Strike, Exorcism (undead/demon), Unsealed Wrath swap, Consecration.
--   Holy Shock DPS:   Seal of Righteousness, Judgement, Holy Shock, Holy Strike,
--     Consecration, Hammer of Wrath <=20%, Exorcism (undead/demon).
-- "auto" reads the build off the spellbook: Unsealed Wrath known -> deep, else Holy
-- Shock known -> shock, else deep (a levelling paladin has neither).
local function deepBuild()
    local pick = setting("palr_build", "auto")
    if pick == "deep" then return true end
    if pick == "shock" then return false end
    if S.unsealedWrath:Known() then return true end
    if S.holyShock:Known() then return false end
    return true
end

-- === UNSEALED WRATH ====================================================
-- Method: "When you reach 3 stacks of Unsealed Wrath, switch to Seal of
-- Righteousness to apply the effect. Swap back to Seal of Command after." The talent
-- stores seal damage as stacks. We hold Righteousness for a short LEASE and the
-- normal seal upkeep puts Command back when the lease ends: until the stacks read 0
-- (after the minimum, one global) or the hold timer runs out, whichever is first.
-- IDS.unsealedWrath is the TALENT's spell id; whether the stack aura carries the
-- same id is NOT verified, and if it does not the stacks read 0, the swap never
-- fires and the build simply plays as Command + Judgement (inert, not wedged).
local uwUntil, uwMinUntil = -1, -1

local function uwStacks()
    local n
    pcall(function() n = player.buffStacks(IDS.unsealedWrath) end)
    return type(n) == "number" and n or 0
end

local function uwHolding()
    if uwUntil < 0 then return false end
    local t = now()
    if t >= uwUntil then uwUntil = -1 return false end
    if t >= uwMinUntil and uwStacks() == 0 then uwUntil = -1 return false end
    return true
end

-- === WHICH SEAL ========================================================
local SEAL_PICK = {
    command       = "sealCommand",
    righteousness = "sealRighteousness",
    wisdom        = "sealWisdom",
    light         = "sealLight",
    martyrdom     = "sealMartyrdom",
}

local function firstKnown(keys)
    for i = 1, #keys do
        local s = S[keys[i]]
        if s and s:Known() then return s end
    end
    return nil
end

-- The seal we WANT with no lease running.
local function baseSeal()
    local pick = setting("palr_seal_pick", "auto")
    if pick == "none" then return nil end
    local preferred = SEAL_PICK[pick]
    if pick == "auto" or not preferred then
        if deepBuild() then
            return firstKnown({ "sealCommand", "sealRighteousness" })
        end
        return firstKnown({ "sealRighteousness", "sealCommand" })
    end
    -- A PICK YOU HAVE NOT TRAINED FALLS BACK rather than leaving you unsealed.
    return firstKnown({ preferred, "sealCommand", "sealRighteousness" })
end

local function wantedSeal()
    if uwHolding() and S.sealRighteousness:Known() then return S.sealRighteousness end
    return baseSeal()
end

local function runUnsealedWrath()
    if uwHolding() then return false end
    if not enabled("palr_unsealed_wrath") then return false end
    if not deepBuild() or not S.unsealedWrath:Known() then return false end
    if not S.sealRighteousness:Known() or not player.combat then return false end
    -- Already sealing with Righteousness: there is nothing to swap to.
    if baseSeal() == S.sealRighteousness then return false end
    if uwStacks() < number("palr_uw_stacks", 3) then return false end
    local t = now()
    uwUntil = t + number("palr_uw_hold", 4)
    uwMinUntil = t + 1.6
    dbg("uw", 2, "unsealed wrath at %d stacks: swapping to Righteousness", uwStacks())
    return S.sealRighteousness:Cast(player) and true or false
end

-- === COOLDOWN: AVENGING WRATH =========================================
-- Held for a target worth it: enough enemies close, or a target with far more health
-- than ours (a boss or elite), and never on something already dying.
local function toughTarget()
    local mine, theirs = plainNum(player.hpMax), plainNum(target.hpMax)
    if not mine or not theirs or mine <= 0 then return false end
    return theirs >= mine * number("palr_awrath_ratio", 2)
end

local function runAvengingWrath(adds)
    if not enabled("palr_avenging_wrath") or not S.avengingWrath:Known() then return false end
    local hp = targetHp()
    if hp ~= nil and hp < number("palr_awrath_hp", 50) then return false end
    if adds < number("palr_awrath_adds", 3) and not toughTarget() then return false end
    if not buffMissing(S.avengingWrath) then return false end
    return S.avengingWrath:Cast(player) and true or false
end

-- === HOLY SHOCK =======================================================
local function runHolyShock()
    if not enabled("palr_holy_shock") or not S.holyShock:Known() then return false end
    if not manaAbove(number("palr_holy_shock_mana", 30)) then return false end
    return S.holyShock:Cast(target) and true or false
end

-- === AREA RUNES ========================================================
-- Divine Storm / Hammer of the Righteous / Holy Wrath are not in the Method guide;
-- the first two are real spells on this build (aa-classic/spells.lua measured them)
-- and are Known-gated, so an unengraved character simply skips them.
local function runAoE(adds)
    if adds < number("palr_aoe_adds", 3) then return false end
    if not manaAbove(number("palr_mana_floor", 25)) then return false end
    if enabled("palr_divine_storm") and S.divineStorm:Known() then
        if S.divineStorm:Cast(target) then return true end
    end
    if enabled("palr_hammer_righteous") and S.hammerOfRighteous:Known() then
        if S.hammerOfRighteous:Cast(target) then return true end
    end
    if enabledOff("palr_holy_wrath") and S.holyWrath:Known() then
        if S.holyWrath:Cast(player) then return true end
    end
    return false
end

-- === ONE FIGHT TICK ====================================================
local function runDamage(adds)
    local deep = deepBuild()
    local aoe = adds >= number("palr_aoe_adds", 3)

    -- Method: "For AoE, move Consecration up to the top of the priority."
    if aoe and runConsecration(adds) then return true end

    if runSwiftJudgement() then return true end
    if runJudgement() then return true end

    if deep then
        if runHammerOfWrath() then return true end
        if runHolyStrike() then return true end
        if runExorcism() then return true end
    else
        if runHolyShock() then return true end
        if runHolyStrike() then return true end
        if runConsecration(adds) then return true end
        if runHammerOfWrath() then return true end
        if runExorcism() then return true end
        return runAoE(adds)
    end

    if runAoE(adds) then return true end
    return runConsecration(adds)
end

actor:Init(function()
    pinCostBearingRanks()

    -- STAYING ALIVE COMES FIRST: above the combat split and the target guard.
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    local mountOk = player.combat or player.mounted == false
    if mountOk and runEmergencyHeal() then return end
    if mountOk and runPanic() then return end

    if not player.combat then
        if player.mounted ~= false then return end
        if runAura() then return end
        if runBlessing() then return end
        if enabledOff("palr_righteous_fury") and runRighteousFury() then return end
        if runRez() then return end
        if runCleanse(false) then return end
        if runTopUp() then return end
        runSealOoc(wantedSeal())
        return
    end

    -- THE SEAL IS THE FIRST THING in a fight, before any damage.
    if runUnsealedWrath() then return end
    if runSeal(wantedSeal(), false) then return end
    if runAura() then return end
    if enabledOff("palr_righteous_fury") and runRighteousFury() then return end

    if not haveFoe() then return end
    attackIfNeeded()

    -- A runner is stopped before it fetches its friends.
    if C.FleeStop and C.FleeStop.Act(target, function(name)
        if name == "Hammer of Justice" then return enabledOff("palr_hoj_runner") end
        return true
    end) then return end

    if runInterrupt() then return end
    if runRunnerStun() then return end
    if runCleanse(true) then return end

    local adds = meleeAdds()
    if runAvengingWrath(adds) then return end
    runDamage(adds)
end)

return actor
