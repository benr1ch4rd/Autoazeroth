-- Enhancement Shaman (Forever) -- actor.lua
--
-- Built from the Method WoW Forever Enhancement guide (rotation-and-playstyle,
-- talents and bis-gear-and-stats pages, patch 1.60.1, 12 Nov 2026).
--
-- THE GUIDE'S LIST, in its order, is the whole shape of this file:
--
--   1. Place Searing / Magma Totem and utility totems (Strength of Earth, Grace of Air)
--   2. Maintain Flame Shock and Searing / Magma Totem
--   3. Stormstrike on cooldown
--   4. Lightning Bolt at 5 stacks of Maelstrom Weapon
--   5. Earth Shock
--   6. Fire Nova
--   "If you are fighting multiple targets Fire Nova priority goes above pressing
--   Stormstrike, and you want to press it on cooldown." Rage Of The Farseer is "an
--   offensive cooldown ... during key windows".
--
-- THE ORDER IN runMelee: [Fire Nova if a pack] -> Flame Shock (refresh) ->
-- Stormstrike -> Maelstrom Weapon cast -> Earth Shock -> Fire Nova -> runes (off).
-- Flame Shock sits above Stormstrike because it only fires when the dot is missing
-- or nearly gone, which is "maintain"; Earth Shock follows Stormstrike because all
-- shocks share one cooldown and Flame Shock has already had its turn.
--
-- THE SWING IS FREE. C.StartAttack only toggles auto attack and never casts, so it
-- runs before everything and never ends the tick. Melee range is NOT enforced
-- here: Cast() refuses an out-of-range spell by itself and the bot's movement
-- closes the gap.
--
-- WHAT IS NOT HERE. Two-handed vs dual-wield is the user's gear; only a main-hand
-- imbue is driven. Shamanistic Rage appears in the client's aura table but not in
-- the class spell list, so it is not bound. Windfury Totem is offered as an air
-- totem, not the default (the guide names Grace of Air). Lava Lash and Molten Blast
-- are runes the guide does not list: bound, gated, OFF.

local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Enhancement Shaman (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

-- The framework functions this bundle reads were added with classic_beta 1.14.
-- A bundle can be published separately from the engine, so refuse once, loudly,
-- rather than throw inside the tick on every pass.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.StartAttack) ~= "function" or type(C.MayTarget) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Enhancement Shaman (Forever) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- SPEC INDEX IS A STUB. Classic has no specialisations and Actor:Enabled() tests
-- the class only, so this number is never compared with anything. 263 is the
-- retail Blizzard id for this spec (262 Elemental, 263 Enhancement, 264
-- Restoration): INFERRED from Blizzard's order, not attested by any classic
-- Enhancement or Restoration actor in the tree.
local actor = C.Actor:New({ spec = 263, class = "shaman" })

-- === SETTINGS ==========================================================
-- READ AT CALL TIME, never at file scope: a file-scope read freezes the default
-- for the session and the user's control then does nothing. The default written
-- at each call site MUST equal the one declared in gui.lua (the offline test
-- compares the two).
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
    local v = setting(key, fallback)
    if type(v) ~= "string" then return fallback end
    return v
end

local function now()
    return (GetTime and GetTime()) or 0
end

-- All the bundle's mutable state lives in one table so the chunk stays far under
-- the 200-locals and 60-upvalues limits of PUC-Lua 5.1.
local V = {
    dropAt = {},         -- totem name -> GetTime of our last drop
    dropPos = {},        -- totem name -> { x, y } where we dropped it
    fireWas = "searing", -- last auto fire-totem choice (deadband memory)
    waterHold = 0,       -- no water totem before this time (Mana Tide owns the slot)
    manualClearAt = -1, prevGuid = nil, prevDead = false,
    lastSelfHealAt = 0, lastCdAt = 0, lastPullAt = 0, lastImbueAt = 0,
    lastCureAt = 0, nsAt = nil, primeAt = 0, primeTries = 0,
    members = nil, membersAt = 0, lastMaelAt = 0,
    totemAt = 0,
}

-- Mana floors FAIL OPEN. Unit.power launders a refused read to 0, exactly the
-- number an empty bar gives, so powerMax > 0 is the only thing that tells "empty"
-- from "cannot read". Every caller is a SPEND floor, so unreadable counts as
-- above it: at worst one cast at a low bar, never a rotation that switches off.
local function manaAbove(floor)
    local m, max = player.mana, player.powerMax
    if type(m) ~= "number" or type(max) ~= "number" or max <= 0 then
        return true
    end
    return m >= floor
end

-- Health percent of any unit, or nil for "cannot tell". Unit.hp answers 0 when the
-- max is unreadable, so the max is checked first.
local function hpOf(unit)
    local out
    pcall(function()
        local max = unit.hpMax
        if type(max) == "number" and max > 0 then out = unit.hp end
    end)
    if type(out) ~= "number" then return nil end
    return out
end

local function haveFoe()
    local ok, v = pcall(function()
        return target.exists == true and target.enemy == true and target.dead == false
    end)
    return ok and v == true
end

local function grouped()
    local n = C.GroupSize()
    return type(n) == "number" and n > 1
end

-- Buff of ours missing, counting every rank and the other spells in the same slot.
-- Unknown counts as present (Spell:BuffMissing), so a refused read never re-casts.
local function buffMissing(spell, extra, unit)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(unit or player, extra)
end


-- A dot's seconds left on `unit`: nil = definitely absent, a number = present.
-- PRESENT WITH NO READABLE CLOCK answers 99, never 0: 0 would re-apply the dot on
-- every tick (the refusal-reads-as-absent trap this framework warns about).
local function dotLeft(spell, unit)
    if not spell or not spell:Known() then return nil end
    local ids = spell:RankIds()
    if not ids then return nil end
    local present
    pcall(function() present = unit.debuffFrom(ids) end)
    if not present then return nil end
    local best = 0
    for i = 1, #present do
        pcall(function()
            local r = unit.debuffRemains(present[i])
            if type(r) == "number" and r > best then best = r end
        end)
    end
    if best <= 0 then return 99 end
    return best
end

-- Enemies within `range` of `unit`. Falls back to the player-centred count when a
-- position cannot be read; an unreadable list gives 1 (the target itself), never an
-- invented crowd.
local function enemiesAround(unit, range)
    local n
    pcall(function()
        local list = C.enemies:Around(unit, range)
        if type(list) == "table" then n = #list end
    end)
    if type(n) ~= "number" or n < 1 then
        pcall(function() n = C.enemies:Count(range) end)
    end
    if type(n) ~= "number" or n < 1 then return 1 end
    return n
end

-- Seconds of ttd on the target, or nil when the engine has no estimate.
local function targetTtd()
    local v
    pcall(function() v = target.ttd end)
    if type(v) ~= "number" then return nil end
    return v
end

-- Is the target an elite or boss? true / false / nil (cannot tell). UnitClassification
-- is resolved through the bundle environment, which is where the engine installs its
-- secret-laundered wrappers, and the compare sits INSIDE the pcall because the
-- classification string can be secret.
local function targetIsBig()
    local big
    pcall(function()
        local env = getfenv(1)
        local fn = env and env.UnitClassification
        if type(fn) ~= "function" then return end
        local c = fn("target")
        if c == nil then return end
        big = (c == "elite" or c == "worldboss" or c == "rareelite" or c == "rare") and true or false
    end)
    return big
end

-- Burst gate shared by the cooldown rungs: enough fight left, elite only if asked.
-- Anything we cannot read lets the cooldown go: a nil is a question, not a "no".
local function cdWorth(minTtd, eliteOnly)
    local ttd = targetTtd()
    if ttd ~= nil and ttd < minTtd then return false end
    if eliteOnly then
        local big = targetIsBig()
        if big == false then return false end
    end
    return true
end

-- Racials by id. Blood Fury 20572 and Berserking 20554: aa/core/data/classic_beta/
-- id_spell.lua (BLOODFURY / BERSERKING) and aa/data/classic_beta/spell_data.lua.
-- Known() is false for a race that does not have them, so the rung is inert.
local function castRacial()
    if S.bloodFury:Known() and S.bloodFury:Cast(player, "racial") then return true end
    if S.berserking:Known() and S.berserking:Cast(player, "racial") then return true end
    return false
end


-- === ENGAGE: WHO IS ATTACKING US =======================================
--
-- Nameplates are the only source of a unit TOKEN for an arbitrary nearby mob on
-- this client (object-manager entries carry a guid and a pointer but no token,
-- and ObjectTarget does not exist here). The plate field is `unitToken` on 1.60;
-- both spellings are read. Same shape as the other classic bundles: this is
-- bot-wide behaviour, not a class opinion.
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
    if not enabled("enh_engage_party") then return out end
    local n = C.GroupSize() or 0
    if n > 1 then
        local members = n - 1
        if members > 4 then members = 4 end
        for i = 1, members do out[#out + 1] = "party" .. i end
    end
    return out
end

-- Returns token. nil means NOBODY KNOWN to be attacking, or the plates cannot be
-- read; callers do nothing on nil, which is the safe direction for an engage.
local function findAttacker(tokens)
    if not platesReadable() then return nil end
    local plates = plateTokens()
    local fallback
    for i = 1, #plates do
        local t = plates[i]
        local hostile, dead = false, true
        pcall(function()
            hostile = UnitCanAttack("player", t) and true or false
            dead = UnitIsDead(t) and true or false
        end)
        -- Grey mobs are refused by the FRAMEWORK (Settings > Combat), via MayTarget.
        if hostile and not dead and C.MayTarget(t) then
            for j = 1, #tokens do
                local onUs = false
                pcall(function()
                    onUs = UnitIsUnit(t .. "target", tokens[j]) and true or false
                end)
                if onUs then
                    if tokens[j] == "player" then return t end
                    fallback = fallback or t
                end
            end
        end
    end
    return fallback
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

-- Respect a manual target clear so the player can run away. A mob that DIES leaves
-- a selected corpse, so target.dead goes true before the unit vanishes:
-- vanished-while-alive is the player, vanished-while-dead is natural.
local function noteTargetChange()
    local cur = (target.exists and target.guid) or nil
    if V.prevGuid and not cur and not V.prevDead then
        V.manualClearAt = now()
    end
    V.prevGuid = cur
    V.prevDead = (target.exists and target.dead) or false
end

local function engageSuppressed()
    local secs = number("enh_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (now() - V.manualClearAt) < secs
end

-- Only turn the character when something is actually on us. nil leaves the
-- framework's default (always face) alone, so an unreadable answer never stalls.
C.ShouldFace = function()
    if not enabledOff("enh_face_when_attacked") then return nil end
    if not platesReadable() then return nil end
    return findAttacker({ "player" }) ~= nil
end


-- === THE TOTEM BAR =====================================================
--
-- One totem per element, and a second totem of the same element REPLACES the
-- first: that is one totem and one wasted global, not two. So the rule is "one
-- wanted totem per element", chosen by pickTotem (defined by the spec below),
-- and a totem is dropped only when the bar says it is gone.
--
-- Spell:TotemActive() reads the bar through the framework and answers
-- active, secondsLeft, READABLE. READABLE false means a slot could not be read, so
-- "not active" is NOT proof the totem is down: GetTotemInfo is refused under combat
-- taint, and treating that refusal as "no totem" re-drops every totem on every tick
-- and starves everything below it in the list. An unreadable bar therefore drops
-- at most once per TOTEM_BLIND seconds.
local TOTEM_BLIND = 45
local TOTEM_ORDER = { "fire", "earth", "air", "water" }

local pickTotem   -- assigned by the spec part: pickTotem(element, adds) -> spell or nil

local function playerXY()
    local x, y
    pcall(function() x, y = player.position() end)
    if type(x) == "number" and type(y) == "number" then return x, y end
    return nil
end

-- Group totems have a radius, so a totem we have walked away from is as good as
-- gone. A position we cannot read says "not far".
local function movedFar(spell)
    local p = V.dropPos[spell.name]
    if not p then return false end
    local x, y = playerXY()
    if not x then return false end
    local leash = number("enh_totem_leash", 35)
    local dx, dy = x - p[1], y - p[2]
    return (dx * dx + dy * dy) > (leash * leash)
end

local function totemMana()
    return number("enh_totem_mana", 20)
end

local function dropTotem(spell)
    if not spell or not spell:Known() then return false end
    local t = now()
    local last = V.dropAt[spell.name]
    if last and (t - last) < number("enh_totem_redrop", 12) then return false end
    local active, left, readable = spell:TotemActive()
    if readable then
        if active and left > number("enh_totem_refresh", 4) and not movedFar(spell) then
            return false
        end
    elseif last and (t - last) < TOTEM_BLIND and not movedFar(spell) then
        return false
    end
    if not manaAbove(totemMana()) then return false end
    if not spell:Cast(player, "totem") then return false end
    V.dropAt[spell.name] = t
    local x, y = playerXY()
    V.dropPos[spell.name] = x and { x, y } or nil
    return true
end

-- Totems in advance, but only when a fight is coming: a foe is selected, or we are
-- in a group (a tank is about to pull). A solo character with nothing targeted
-- does not burn mana on a totem it will walk away from.
local function preCombatOk()
    if not enabled("enh_totem_precombat") then return false end
    return grouped() or haveFoe()
end

local function runTotems(adds)
    if not enabled("enh_totems") then return false end
    if player.mounted == true then return false end
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    if not player.combat and player.mounted ~= false then return false end
    if not player.combat and not preCombatOk() then return false end
    -- Four totem slots are four bar reads each; ten checks a second is more than a
    -- totem ever needs.
    local t = now()
    if t - V.totemAt < 0.4 then return false end
    V.totemAt = t
    for i = 1, #TOTEM_ORDER do
        local spell = pickTotem(TOTEM_ORDER[i], adds)
        if spell and dropTotem(spell) then return true end
    end
    return false
end

-- Is ANY fire totem on the bar? true / false / nil (cannot read the bar). Fire Nova
-- detonates the active fire totem, so it needs one; nil lets the cast go (a failed
-- cast costs nothing, a skipped Fire Nova costs damage).
local function fireTotemUp()
    local list = { S.searingTotem, S.magmaTotem, S.flametongueTotem }
    local unreadable = false
    for i = 1, #list do
        local spell = list[i]
        if spell and spell:Known() then
            local active, _, readable = spell:TotemActive()
            if active then return true end
            if not readable then unreadable = true end
        end
    end
    if unreadable then return nil end
    return false
end


-- === SHIELD ============================================================
--
-- Lightning Shield and Water Shield are one slot: casting one replaces the other,
-- so the missing-check counts BOTH as "a shield is up". If the chosen shield is not
-- learned (Water Shield is a talent here) the other one stands in. An unreadable
-- aura counts as present (Spell:BuffMissing), so a refused read never re-casts.
local function runShield(inCombat)
    local want = choice("enh_shield", "lightning")
    if want == "none" then return false end
    local spell = (want == "water") and S.waterShield or S.lightningShield
    if not spell:Known() then
        spell = (spell == S.waterShield) and S.lightningShield or S.waterShield
    end
    if not spell:Known() then return false end
    if inCombat and not enabled("enh_shield_combat") then return false end
    if not buffMissing(spell, { S.waterShield, S.lightningShield }) then return false end
    return spell:Cast(player, "shield") and true or false
end


-- === INTERRUPT AND GROUNDING ===========================================
--
-- Earth Shock stops a cast outright and ignores the damage floors: an interrupt is
-- worth mana the rotation was saving. It keeps its own hard floor.
local function runInterrupt()
    if not enabled("enh_interrupt") then return false end
    if not S.earthShock:Known() then return false end
    if not C.ShouldInterrupt(target) then return false end
    if not manaAbove(number("enh_interrupt_mana", 10)) then return false end
    return S.earthShock:Cast(target, "interrupt") and true or false
end

-- Grounding Totem eats one spell and takes the AIR slot while it stands, so the
-- wanted air totem is held back for GROUND_HOLD seconds instead of being dropped
-- straight over it on the next tick. It does not ask ShouldInterrupt: it absorbs a
-- cast whether or not the cast could have been interrupted.
local GROUND_HOLD = 10
local function runGrounding()
    if not enabledOff("enh_grounding") then return false end
    if not S.groundingTotem:Known() then return false end
    if not (target.casting or target.channeling) then return false end
    local active, _, readable = S.groundingTotem:TotemActive()
    if active or not readable then return false end
    if not manaAbove(totemMana()) then return false end
    if S.groundingTotem:Cast(player, "grounding") then
        V.airHold = now() + GROUND_HOLD
        return true
    end
    return false
end

-- === SELF HEAL =========================================================
--
-- Healing Wave on ourselves when low, ABOVE the target guard in the tick: being
-- beaten on with nothing selected is exactly when it matters. Lesser Healing Wave
-- (1.5 s cast) replaces it when we are in real trouble and have it.
local function runSelfHeal()
    if not enabled("enh_heal_self") then return false end
    local hp = hpOf(player)
    if hp == nil then return false end
    local floor = number("enh_heal_self_hp", 35)
    if hp > floor then return false end
    if not manaAbove(number("enh_heal_self_mana", 15)) then return false end
    if now() - V.lastSelfHealAt < 1.5 then return false end
    local spell = S.healingWave
    if hp <= floor * 0.5 and S.lesserHealingWave:Known() then spell = S.lesserHealingWave end
    if spell:Cast(player, "self heal") then
        V.lastSelfHealAt = now()
        return true
    end
    return false
end

-- === PURGE =============================================================
-- Unit.purgeable lists helpful MAGIC auras on the target from the recorded aura
-- store; nil means none recorded or no evidence, which is "do nothing".
local function runPurge()
    if not enabledOff("enh_purge") then return false end
    if not S.purge:Known() then return false end
    if not manaAbove(number("enh_purge_mana", 30)) then return false end
    local list
    pcall(function() list = target.purgeable end)
    if type(list) ~= "table" or #list == 0 then return false end
    return S.purge:Cast(target, "purge") and true or false
end


-- Maelstrom Weapon, the AURA. Talent spell 408498 grants it; the stacking buff is
-- 408505 (aa/data/classic_beta/spell_data.lua: "Maelstrom Weapon", 30 s; also
-- lists_pve.lua). Single-sourced from the client's own tables and read through
-- the combat-log aura tracker (SPELL_AURA_APPLIED_DOSE), the only stack source that
-- survives combat. A stack count of 0 means "not up OR cannot tell", so the worst a
-- wrong id can do here is leave the Lightning Bolt rung silent.
local MAELSTROM_BUFF = 408505

-- === TOTEM CHOICES =====================================================
--
-- The guide: "Place Searing Totem / Magma Totem and any other utility totem you see
-- fit, usually Strength Of Earth Totem and Grace Of Air Totem", and "Maintain ...
-- Searing Totem / Magma Totem". Fire is automatic by default (Magma on a pack, with
-- a deadband of two); earth and air default to the two the guide names.
pickTotem = function(element, adds)
    if element == "fire" then
        local want = choice("enh_totem_fire", "auto")
        if want == "none" then return nil end
        if want == "searing" then return S.searingTotem end
        if want == "magma" then return S.magmaTotem end
        if want == "flametongue" then return S.flametongueTotem end
        local n = number("enh_totem_magma_adds", 3)
        if adds >= n then V.fireWas = "magma"
        elseif adds <= n - 2 then V.fireWas = "searing" end
        if V.fireWas == "magma" and S.magmaTotem:Known() then return S.magmaTotem end
        return S.searingTotem
    elseif element == "earth" then
        local want = choice("enh_totem_earth", "strength")
        if want == "strength" then return S.strengthOfEarthTotem end
        if want == "stoneskin" then return S.stoneskinTotem end
        return nil
    elseif element == "water" then
        local want = choice("enh_totem_water", "none")
        if want == "mana_spring" then return S.manaSpringTotem end
        if want == "healing_stream" then return S.healingStreamTotem end
        return nil
    end
    if V.airHold and now() < V.airHold then return nil end
    local want = choice("enh_totem_air", "grace")
    if want == "windfury" then return S.windfuryTotem end
    if want == "grace" then return S.graceOfAirTotem end
    return nil
end

-- === WEAPON IMBUE ======================================================
--
-- ONE imbue, main hand. The guide plays a two-handed weapon, so there is no
-- off-hand to imbue; a dual-wielder's second hand is left to the player (an imbue
-- cast lands on the main hand, and choosing the hand needs a client call this
-- bundle has not verified). The enchant timer comes from the framework; nil means
-- unreadable and does nothing. A learned-spell fallback keeps the rung alive when
-- the chosen imbue is not yet trained.
local function runImbue(inCombat)
    local want = choice("enh_imbue", "windfury")
    if want == "none" then return false end
    if inCombat and not enabled("enh_imbue_combat") then return false end
    local spell
    if want == "windfury" then spell = S.windfuryWeapon
    elseif want == "flametongue" then spell = S.flametongueWeapon
    elseif want == "frostbrand" then spell = S.frostbrandWeapon
    else spell = S.rockbiter end
    if not spell:Known() then
        local order = { S.windfuryWeapon, S.flametongueWeapon, S.rockbiter }
        spell = nil
        for i = 1, #order do
            if order[i]:Known() then spell = order[i] break end
        end
    end
    if not spell then return false end
    local left
    pcall(function() left = player.mainHandEnchantRemains end)
    if type(left) ~= "number" then return false end
    if left > number("enh_imbue_refresh", 120) then return false end
    if now() - V.lastImbueAt < 6 then return false end
    if spell:Cast(player, "imbue") then
        V.lastImbueAt = now()
        return true
    end
    return false
end

-- === BURST =============================================================
--
-- Rage Of The Farseer is "an offensive cooldown to increase your damage during key
-- windows". It is a class spell here (key "Rage of the Farseer", level 1, id 425336
-- in class_spells.lua and the talent node), bound by name. The racial rides on it.
local function runBurst(adds)
    if not cdWorth(number("enh_cd_min_ttd", 15), enabledOff("enh_cd_elite_only")) then
        return false
    end
    if adds < number("enh_cd_min_targets", 1) then return false end
    if target.meleeRange == false then return false end
    local t = now()
    if enabled("enh_rage_farseer") and S.rageOfTheFarseer:Known() then
        if S.rageOfTheFarseer:Cast(player, "rage of the farseer") then
            V.lastCdAt = t
            return true
        end
    end
    if enabled("enh_racial") then
        local pair = enabled("enh_racial_with_rage")
        if (not pair) or (t - V.lastCdAt) < 25 or not S.rageOfTheFarseer:Known() then
            if castRacial() then return true end
        end
    end
    return false
end

-- === THE MELEE RUNGS ===================================================

local function runFlameShock()
    if not enabled("enh_flame_shock") then return false end
    if not S.flameShock:Known() then return false end
    local hp = hpOf(target)
    if hp ~= nil and hp < number("enh_dot_min_hp", 20) then return false end
    local ttd = targetTtd()
    if ttd ~= nil and ttd < number("enh_flame_shock_min_ttd", 8) then return false end
    local left = dotLeft(S.flameShock, target)
    if left ~= nil and left > number("enh_flame_shock_refresh", 3) then return false end
    return S.flameShock:Cast(target, "flame shock") and true or false
end

local function runFireNova(adds)
    if not enabled("enh_fire_nova") then return false end
    if not S.fireNova:Known() then return false end
    if adds < number("enh_fire_nova_min_targets", 1) then return false end
    if fireTotemUp() == false then return false end
    return S.fireNova:Cast(player, "fire nova") and true or false
end

-- Lightning Bolt (or Chain Lightning on a pack) at full Maelstrom Weapon: instant,
-- so it costs no swing and does not pin the character in place.
local function runMaelstrom(adds)
    if not enabled("enh_maelstrom") then return false end
    local t = now()
    if t - V.lastMaelAt < 1.2 then return false end
    local stacks = 0
    pcall(function() stacks = player.buffStacks(MAELSTROM_BUFF) end)
    if type(stacks) ~= "number" or stacks < number("enh_maelstrom_stacks", 5) then return false end
    local spell = S.lightningBolt
    if enabled("enh_maelstrom_chain") and adds >= number("enh_maelstrom_chain_adds", 3) then
        spell = S.chainLightning
    end
    if spell:Cast(target, "maelstrom weapon") then
        V.lastMaelAt = t
        return true
    end
    return false
end

local function runMelee(adds)
    -- A pack puts Fire Nova above Stormstrike (the guide).
    if adds >= number("enh_fire_nova_first_adds", 3) and runFireNova(adds) then return true end
    if runFlameShock() then return true end
    if enabled("enh_stormstrike") and S.stormstrike:Known()
        and S.stormstrike:Cast(target, "stormstrike") then
        return true
    end
    if runMaelstrom(adds) then return true end
    local floorOk = manaAbove(number("enh_mana_floor", 15))
    if floorOk and enabled("enh_earth_shock") and S.earthShock:Cast(target, "earth shock") then
        return true
    end
    if floorOk and runFireNova(adds) then return true end
    -- Runes the guide does not list: both ship OFF and are Known()-gated.
    if floorOk and enabledOff("enh_lava_lash") and S.lavaLash:Cast(target, "lava lash") then
        return true
    end
    if floorOk and enabledOff("enh_molten_blast") and S.moltenBlast:Cast(target, "molten blast") then
        return true
    end
    return false
end

-- === THE PULL ==========================================================
-- A melee class pulls at range only when the mob is far enough that a cast buys
-- something; nearer than that it just swings. An unreadable range does NOT pull
-- (guessing long and casting into nothing wastes the mana).
local function runPull()
    local how = choice("enh_pull", "flame_shock")
    if how == "none" then return false end
    if player.combat or not haveFoe() then return false end
    local d = target.distance
    if type(d) ~= "number" or d >= 999 or d < number("enh_pull_range", 12) then return false end
    local t = now()
    if t - V.lastPullAt < 1.5 then return false end
    local spell = S.flameShock
    if how == "lightning_bolt" then spell = S.lightningBolt
    elseif how == "earth_shock" then spell = S.earthShock end
    if spell:Cast(target, "pull") then
        V.lastPullAt = t
        return true
    end
    return false
end

-- === THE TICK ==========================================================

actor:Init(function()
    noteTargetChange()

    local engageMob
    if enabled("enh_auto_engage") then
        engageMob = findAttacker(defendTokens())
        if engageMob and not haveFoe() and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    local mountHold = not player.combat and player.mounted ~= false
    if not mountHold and runSelfHeal() then return end

    local adds = 1
    if haveFoe() then adds = enemiesAround(target, number("enh_aoe_range", 10)) end

    -- OUT OF COMBAT: imbue, shield, totems in advance, then the pull.
    if not player.combat and not engageMob then
        if not mountHold then
            if runImbue(false) then return end
            if runShield(false) then return end
            if runTotems(adds) then return end
        end
        if runPull() then return end
        return
    end

    -- IN COMBAT
    if runImbue(true) then return end
    if runShield(true) then return end
    if not haveFoe() then return end

    -- FREE, AND THEREFORE FIRST: the swing is most of this spec's damage and
    -- C.StartAttack never casts, so it never stops the list.
    if enabled("enh_auto_attack") then C.StartAttack(target) end

    if runInterrupt() then return end
    if runGrounding() then return end
    if runPurge() then return end
    if runTotems(adds) then return end
    if runBurst(adds) then return end
    runMelee(adds)
end, 0.1)

return actor
