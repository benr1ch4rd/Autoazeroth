-- Restoration Shaman (Forever) -- actor.lua
--
-- Built from the Method WoW Forever Restoration guide (rotation-and-playstyle,
-- talents and bis-gear-and-stats pages, patch 1.60.1, 12 Nov 2026). The guide's
-- rotation section is mostly marked Work In Progress; what it does say is the
-- spine of this file:
--
--   "maintaining Riptide on targets that are taking consistent damage, Chain
--   Healing targets that have Riptide HoT active for maximum AOE healing output and
--   using a combination of Healing Wave + Lesser Healing Wave on targets that are
--   taking heavy damage."  The talents page adds: Nature's Swiftness is the
--   "uh-oh" button (max-rank Healing Wave or Chain Heal), Water Shield and Mana Tide
--   Totem are the mana answers, Riptide belongs on the main tank, and Ancestral
--   Healing is worth priming on the tank with downranked heals.
--
-- THE ORDER, each tick: resurrect (out of combat) -> heals [emergency -> Riptide ->
-- Chain Heal -> Healing Wave / Lesser Healing Wave] -> Mana Tide (combat) -> shield
-- -> Earth Shield (tank) -> cures -> totems -> primer -> out-of-combat top-off.
--
-- ONE SETTINGS READ PER TICK (readCfg), so each var has exactly one reader.
--
-- WHAT THE ENGINE CANNOT TELL US, and what was done about it. It has no incoming-
-- damage model on this client, so "taking consistent damage" cannot be measured:
-- Riptide goes on the tank in combat and on anyone under a health threshold, which
-- is the available proxy. There is no reliable group role either (see findTank).
-- Chain Heal cannot see bounce geometry, so it requires N hurt members within a
-- radius of the primary target. Heals on a target that cannot be reached do not
-- stall the list: up to three targets are tried per tick.
--
-- NOT HERE: Tremor Totem and the resistance totems (debuff type/school), Healing
-- Rain and Ancestral Guidance (rune abilities whose value is a positioning or damage-
-- forecast decision this bundle cannot make), Spirit of the Alpha, Reincarnation.

local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Restoration Shaman (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

-- The framework functions this bundle reads were added with classic_beta 1.14.
-- A bundle can be published separately from the engine, so refuse once, loudly,
-- rather than throw inside the tick on every pass.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.StartAttack) ~= "function" or type(C.MayTarget) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Restoration Shaman (Forever) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- SPEC INDEX IS A STUB. Classic has no specialisations and Actor:Enabled() tests
-- the class only, so this number is never compared with anything. 264 is the
-- retail Blizzard id for this spec (262 Elemental, 263 Enhancement, 264
-- Restoration): INFERRED from Blizzard's order, not attested by any classic
-- Enhancement or Restoration actor in the tree.
local actor = C.Actor:New({ spec = 264, class = "shaman" })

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
    local leash = number("rst_totem_leash", 35)
    local dx, dy = x - p[1], y - p[2]
    return (dx * dx + dy * dy) > (leash * leash)
end

local function totemMana()
    return number("rst_totem_mana", 20)
end

local function dropTotem(spell)
    if not spell or not spell:Known() then return false end
    local t = now()
    local last = V.dropAt[spell.name]
    if last and (t - last) < number("rst_totem_redrop", 12) then return false end
    local active, left, readable = spell:TotemActive()
    if readable then
        if active and left > number("rst_totem_refresh", 4) and not movedFar(spell) then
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
    if not enabled("rst_totem_precombat") then return false end
    return grouped() or haveFoe()
end

local function runTotems(adds)
    if not enabled("rst_totems") then return false end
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


-- === SHIELD ============================================================
--
-- Lightning Shield and Water Shield are one slot: casting one replaces the other,
-- so the missing-check counts BOTH as "a shield is up". If the chosen shield is not
-- learned (Water Shield is a talent here) the other one stands in. An unreadable
-- aura counts as present (Spell:BuffMissing), so a refused read never re-casts.
local function runShield(inCombat)
    local want = choice("rst_shield", "water")
    if want == "none" then return false end
    local spell = (want == "water") and S.waterShield or S.lightningShield
    if not spell:Known() then
        spell = (spell == S.waterShield) and S.lightningShield or S.waterShield
    end
    if not spell:Known() then return false end
    if inCombat and not enabled("rst_shield_combat") then return false end
    if not buffMissing(spell, { S.waterShield, S.lightningShield }) then return false end
    return spell:Cast(player, "shield") and true or false
end


-- Ancestral Healing's proc buff, "Ancestral Fortitude" (armour on the target).
-- class_spells.lua lists it as SHAMAN key "Ancestral Fortitude" id 16177 and
-- spell_data.lua gives it 15 s. Single-sourced, so a wrong id only silences the
-- optional primer rung below (the buff would read as unknown = present).
local ANCESTRAL_BUFF = 16177
local NS_WINDOW = 8          -- seconds a Nature's Swiftness we cast stays "armed"
local PRIME_WINDOW = 25      -- seconds one round of primer casts is counted over
local MANA_TIDE_HOLD = 13    -- Mana Tide lasts 12 s and owns the water slot

-- === CASTING AT ANOTHER PLAYER ==========================================
--
-- ENGINE QUIRK, worked around here and reported upstream. Spell:Cast refuses a cast
-- aimed at any token that is not "player" or "target" unless that unit is already the
-- current target (framework.lua, the Classic.MayTarget gate), and MayTarget asks
-- AA.TargetPlayers.Refused, which treats ANY other player as "a player to leave alone"
-- while Settings > Combat "Target enemy players" is off (the default) and always while
-- questing. A friendly party member is a player, so a heal aimed at party2 is refused
-- as "may not be targeted". Heals are not attacks, so this bundle makes the member the
-- target first (one tick), and casts on the next. A target that will not take (three
-- attempts) is skipped for five seconds so the list cannot stall on it. If the engine
-- ever exempts friendly units, the first branch below simply always matches.
V.noTarget, V.retarget = {}, {}
local function castAt(spell, unit, why)
    local tk = unit.token
    if unit == player or tk == "player" or type(tk) ~= "string" then
        return spell:Cast(unit, why)
    end
    if not spell:Castable() then return false end
    local t = now()
    if V.noTarget[tk] and t < V.noTarget[tk] then return false end
    local same = true
    pcall(function() same = UnitIsUnit("target", tk) and true or false end)
    if same then
        V.retarget[tk] = nil
        return spell:Cast(unit, why)
    end
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.TargetUnit) then return spell:Cast(unit, why) end
    local n = (V.retarget[tk] or 0) + 1
    if n > 3 then
        V.retarget[tk] = nil
        V.noTarget[tk] = t + 5
        return false
    end
    V.retarget[tk] = n
    return pcall(P.TargetUnit, tk) and true or false
end

-- === ONE SETTINGS READ PER TICK ========================================
--
-- Every setting is read here, once, into K, and the rungs below read K. Besides
-- keeping each var in one place, it means a rung cannot see half of an edit made
-- mid-tick.
local function readCfg()
    return {
        heal = enabled("rst_heal"),
        raid = enabled("rst_raid"),
        maxRange = number("rst_max_range", 38),
        priority = choice("rst_priority", "lowest_pct"),
        tankMode = choice("rst_tank_mode", "auto"),
        tankHp = number("rst_tank_hp", 60),
        emergencyHp = number("rst_emergency_hp", 30),
        hw = enabled("rst_hw"), hwHp = number("rst_hw_hp", 55),
        lhw = enabled("rst_lhw"), lhwHp = number("rst_lhw_hp", 40),
        riptide = enabled("rst_riptide"), riptideHp = number("rst_riptide_hp", 85),
        riptideTank = enabled("rst_riptide_tank"),
        riptideRefresh = number("rst_riptide_refresh", 2),
        chain = enabled("rst_chain_heal"), chainHp = number("rst_chain_hp", 75),
        chainMin = number("rst_chain_min", 3), chainRadius = number("rst_chain_radius", 12),
        chainRiptide = enabled("rst_chain_prefer_riptide"),
        ns = enabled("rst_nature_swiftness"), nsHp = number("rst_ns_hp", 20),
        earthShield = enabled("rst_earth_shield"),
        manaTide = enabled("rst_mana_tide"), manaTideMana = number("rst_mana_tide_mana", 40),
        curePoison = enabled("rst_cure_poison"), cureDisease = enabled("rst_cure_disease"),
        cureCombat = enabled("rst_cure_combat"), cureMana = number("rst_cure_mana", 30),
        prime = enabledOff("rst_ancestral_prime"), primeTries = number("rst_ancestral_tries", 3),
        resurrect = enabled("rst_resurrect"),
        oocHeal = enabled("rst_heal_ooc"), oocHp = number("rst_ooc_hp", 80),
        oocMana = number("rst_ooc_mana", 30),
    }
end

-- === TOTEM CHOICES =====================================================
--
-- The guide gives Restoration "utility through totems such as Windfury Totem and
-- Strength Of Earth Totem". The water slot is also Mana Tide's, so it is held
-- back while Mana Tide stands.
pickTotem = function(element, adds)
    if element == "fire" then
        local want = choice("rst_totem_fire", "none")
        if want == "flametongue" then return S.flametongueTotem end
        return nil
    elseif element == "earth" then
        local want = choice("rst_totem_earth", "strength")
        if want == "strength" then return S.strengthOfEarthTotem end
        if want == "stoneskin" then return S.stoneskinTotem end
        return nil
    elseif element == "water" then
        if now() < V.waterHold then return nil end
        local want = choice("rst_totem_water", "mana_spring")
        if want == "mana_spring" then return S.manaSpringTotem end
        if want == "healing_stream" then return S.healingStreamTotem end
        return nil
    end
    local want = choice("rst_totem_air", "windfury")
    if want == "windfury" then return S.windfuryTotem end
    if want == "grace" then return S.graceOfAirTotem end
    return nil
end

-- === THE ROSTER ========================================================
--
-- In a party: the player and party1-4. In a raid (more than five): raid1..N, which
-- already contains the player. A raid with the raid box ticked off falls back to
-- the player's own subgroup (party tokens still exist inside a raid). Units are
-- built once and reused.
local unitCache = {}
local function unitFor(token)
    local u = unitCache[token]
    if not u then
        u = C.Unit(token)
        unitCache[token] = u
    end
    return u
end

local function roster(K)
    local t = now()
    if V.members and (t - V.membersAt) < 0.15 then return V.members end
    local out = {}
    local n = C.GroupSize() or 0
    if n > 5 and K.raid then
        for i = 1, n do out[#out + 1] = unitFor("raid" .. i) end
    else
        out[1] = player
        local others = n - 1
        if others > 4 then others = 4 end
        for i = 1, others do out[#out + 1] = unitFor("party" .. i) end
    end
    V.members, V.membersAt = out, t
    return out
end

-- Living members in range with a readable health, lowest first. Anything we cannot
-- read is LEFT OUT, never guessed at: a heal aimed at a guessed target is a wasted
-- global, and an unreadable member is not evidence that they are fine OR hurt. A
-- distance of 999 is the "cannot tell" sentinel and does not exclude.
local function candidates(K)
    local list = roster(K)
    local out = {}
    for i = 1, #list do
        local u = list[i]
        pcall(function()
            if u.exists ~= true or u.dead == true then return end
            local hp = hpOf(u)
            if hp == nil then return end
            if u ~= player then
                local d = u.distance
                if type(d) == "number" and d < 999 and d > K.maxRange then return end
            end
            local deficit = (u.hpMax or 0) - (u.hpCur or 0)
            out[#out + 1] = { unit = u, hp = hp, deficit = deficit }
        end)
    end
    if K.priority == "lowest_deficit" then
        table.sort(out, function(a, b) return a.deficit > b.deficit end)
    else
        table.sort(out, function(a, b) return a.hp < b.hp end)
    end
    return out
end

-- The tank. Auto: the group role if the client has one, else the focus, else the
-- sturdiest Warrior in the group (class and max health are the only evidence the
-- client gives us). A guess is fine here: it only decides who gets a standing
-- Riptide / Earth Shield first, never whether someone is healed.
local function findTank(K, cands)
    if K.tankMode == "none" then return nil end
    local focus
    pcall(function()
        if C.focus.exists == true and C.focus.dead ~= true and C.focus.friend == true then
            focus = C.focus
        end
    end)
    if K.tankMode == "focus" then return focus end
    for i = 1, #cands do
        local role
        pcall(function() role = cands[i].unit.role end)
        if role == "TANK" then return cands[i].unit end
    end
    if focus then return focus end
    local best, bestMax = nil, 0
    for i = 1, #cands do
        local u = cands[i].unit
        pcall(function()
            if u ~= player and u.class == "WARRIOR" and (u.hpMax or 0) > bestMax then
                best, bestMax = u, u.hpMax
            end
        end)
    end
    return best
end

-- === THE HEALS =========================================================

-- Emergency: Nature's Swiftness, then an instant max-rank Healing Wave (the
-- guide's "uh-oh" button); without it Lesser Healing Wave, then Healing Wave.
local function emergencyHeal(K, c)
    local u, t = c.unit, now()
    if K.ns and S.natureSwiftness:Known() then
        if V.nsAt and (t - V.nsAt) < NS_WINDOW then
            if castAt(S.healingWave, u, "nature's swiftness heal") then
                V.nsAt = nil
                return true
            end
        elseif c.hp <= K.nsHp and S.natureSwiftness:Cast(player, "nature's swiftness") then
            V.nsAt = t
            return true
        end
    end
    if K.lhw and castAt(S.lesserHealingWave, u, "emergency") then return true end
    if castAt(S.healingWave, u, "emergency") then return true end
    return false
end

local function missingRiptide(u)
    return buffMissing(S.riptide, nil, u)
end

-- Riptide: kept on the tank in combat, and put on anyone below the threshold who
-- lacks it ("maintaining Riptide on targets that are taking consistent damage").
local function runRiptide(K, cands, tank, inCombat)
    if not K.riptide or not S.riptide:Known() then return false end
    if tank and K.riptideTank and inCombat then
        local left
        pcall(function() left = S.riptide:BuffRemains(tank) end)
        local absent = (left == nil) and S.riptide:BuffMissing(tank)
        local expiring = (type(left) == "number" and left > 0 and left < K.riptideRefresh)
        if (absent or expiring) and castAt(S.riptide, tank, "riptide tank") then return true end
    end
    for i = 1, math.min(#cands, 4) do
        local c = cands[i]
        if c.hp <= K.riptideHp and missingRiptide(c.unit) and castAt(S.riptide, c.unit, "riptide") then
            return true
        end
    end
    return false
end

-- Chain Heal: when enough members are hurt and clustered around one target, aimed
-- at one that already carries a Riptide where possible ("Chain Healing targets that
-- have Riptide HoT active for maximum AOE healing output").
local function runChain(K, cands)
    if not K.chain or not S.chainHeal:Known() then return false end
    local injured = {}
    for i = 1, #cands do
        if cands[i].hp <= K.chainHp then injured[#injured + 1] = cands[i] end
    end
    if #injured < K.chainMin then return false end
    local order = {}
    if K.chainRiptide and S.riptide:Known() then
        for i = 1, #injured do
            if not missingRiptide(injured[i].unit) then order[#order + 1] = injured[i] end
        end
    end
    for i = 1, #injured do order[#order + 1] = injured[i] end
    for i = 1, math.min(#order, 4) do
        local p = order[i]
        local near = 0
        for j = 1, #injured do
            local other = injured[j].unit
            local d = 999
            if other == p.unit then d = 0
            else pcall(function() d = p.unit.distanceTo(other) end) end
            if type(d) == "number" and d <= K.chainRadius then near = near + 1 end
        end
        if near >= K.chainMin and castAt(S.chainHeal, p.unit, "chain heal") then return true end
    end
    return false
end

local function runDirect(K, cands, tank)
    local list = cands
    -- A tank below its own threshold goes to the front of the line.
    if tank then
        for i = 1, #cands do
            if cands[i].unit == tank and cands[i].hp <= K.tankHp then
                list = { cands[i] }
                for j = 1, #cands do if j ~= i then list[#list + 1] = cands[j] end end
                break
            end
        end
    end
    -- Up to three targets, because a cast at one we cannot reach (out of sight) must
    -- not stop the next from being healed.
    for i = 1, math.min(#list, 3) do
        local c = list[i]
        if K.lhw and c.hp <= K.lhwHp and castAt(S.lesserHealingWave, c.unit, "lesser healing wave") then
            return true
        end
        if K.hw and c.hp <= K.hwHp and castAt(S.healingWave, c.unit, "healing wave") then return true end
    end
    return false
end

local function runHealing(K, cands, tank, inCombat)
    if not K.heal or #cands == 0 then return false end
    for i = 1, math.min(#cands, 3) do
        if cands[i].hp <= K.emergencyHp and emergencyHeal(K, cands[i]) then return true end
    end
    if runRiptide(K, cands, tank, inCombat) then return true end
    if runChain(K, cands) then return true end
    return runDirect(K, cands, tank)
end

-- === MAINTENANCE =======================================================

-- Earth Shield on the tank only. The two ids in the rank chain (408514 / 408519)
-- are both counted by BuffMissing; the spell is a rune ability here and is
-- Known()-gated, so without the rune this does nothing.
local function runEarthShield(K, tank)
    if not K.earthShield or not tank or tank == player then return false end
    if not S.earthShield:Known() then return false end
    if not buffMissing(S.earthShield, nil, tank) then return false end
    return castAt(S.earthShield, tank, "earth shield") and true or false
end

local function runManaTide(K)
    if not K.manaTide or not S.manaTideTotem:Known() then return false end
    if not grouped() then return false end
    local m, max = player.mana, player.powerMax
    if type(m) ~= "number" or type(max) ~= "number" or max <= 0 then return false end
    if m > K.manaTideMana then return false end
    if S.manaTideTotem:Cast(player, "mana tide") then
        V.waterHold = now() + MANA_TIDE_HOLD
        return true
    end
    return false
end

-- Cure Poison / Cure Disease from Unit.dispellable, which reads the recorded debuffs
-- and their dispel type. nil = no evidence = do nothing.
local function curable(unit, types)
    local list
    pcall(function() list = unit.dispellable(types) end)
    return type(list) == "table" and #list > 0
end

local POISON = { Poison = true }
local DISEASE = { Disease = true }

local function runCure(K, cands, inCombat)
    if inCombat and not K.cureCombat then return false end
    if not (K.curePoison or K.cureDisease) then return false end
    if not manaAbove(K.cureMana) then return false end
    local t = now()
    if t - V.lastCureAt < 2.5 then return false end
    for i = 1, #cands do
        local u = cands[i].unit
        if K.curePoison and S.curePoison:Known() and curable(u, POISON)
            and castAt(S.curePoison, u, "cure poison") then
            V.lastCureAt = t
            return true
        end
        if K.cureDisease and S.cureDisease:Known() and curable(u, DISEASE)
            and castAt(S.cureDisease, u, "cure disease") then
            V.lastCureAt = t
            return true
        end
    end
    return false
end

-- Ancestral Healing primer, OFF by default: the guide says the proc is "worth
-- casting downranked healing spells on [the tank] until it procs". Rank 1 Healing
-- Wave (id 331, class_spells.lua {1,331}) on a tank that is hurt, lacks the buff,
-- while nobody needs a real heal, at most N times per window.
local function runPrime(K, cands, tank)
    if not K.prime or not tank or not S.healingWaveRank1:Known() then return false end
    local hp = hpOf(tank)
    if hp == nil or hp >= 100 then return false end
    for i = 1, #cands do
        if cands[i].hp <= K.hwHp then return false end
    end
    local has = true
    pcall(function() has = tank.buff(ANCESTRAL_BUFF) end)
    if has ~= false then return false end
    local t = now()
    if t - V.primeAt > PRIME_WINDOW then V.primeAt, V.primeTries = t, 0 end
    if V.primeTries >= K.primeTries then return false end
    if castAt(S.healingWaveRank1, tank, "ancestral healing primer") then
        V.primeTries = V.primeTries + 1
        return true
    end
    return false
end

-- Resurrect a dead member out of combat. One try per member per 30 s: the cast
-- takes ten seconds and a member who has released cannot be raised at all.
local resAt = {}
local function runResurrect(K)
    if not K.resurrect or not S.ancestralSpirit:Known() then return false end
    local list = roster(K)
    local t = now()
    for i = 1, #list do
        local u = list[i]
        local token = u.token
        local dead = false
        pcall(function() dead = (u.exists == true and u.dead == true) end)
        if dead and type(token) == "string" and (not resAt[token] or t - resAt[token] > 30) then
            if castAt(S.ancestralSpirit, u, "resurrect") then
                resAt[token] = t
                return true
            end
        end
    end
    return false
end

-- Out of combat top-off, so the next pull starts with a full group. Below the
-- threshold only, and only with mana to spare: resting restores mana for free.
local function runOocHeal(K, cands)
    if not K.heal or not K.oocHeal then return false end
    if not manaAbove(K.oocMana) then return false end
    local c = cands[1]
    if not c or c.hp > K.oocHp then return false end
    return castAt(S.healingWave, c.unit, "top off") and true or false
end

-- === THE TICK ==========================================================

actor:Init(function()
    local K = readCfg()

    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
    -- Healer upkeep included: out of combat everything below is a cast.
    if not player.combat and player.mounted ~= false then return end

    if not player.combat and runResurrect(K) then return end

    local cands = candidates(K)
    local tank = findTank(K, cands)
    local inCombat = player.combat == true

    if runHealing(K, cands, tank, inCombat) then return end
    if inCombat and runManaTide(K) then return end
    if runShield(inCombat) then return end
    if runEarthShield(K, tank) then return end
    if runCure(K, cands, inCombat) then return end
    if runTotems(0) then return end
    if runPrime(K, cands, tank) then return end
    if not inCombat and runOocHeal(K, cands) then return end
end, 0.12)

return actor
