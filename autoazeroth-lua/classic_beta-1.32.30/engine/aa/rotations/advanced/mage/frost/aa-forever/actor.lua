-- Mage Frost (Forever) -- actor.lua
-- LOADS LAST (tier 10). The priority list.
--
-- Built from Method's WoW Forever Frost Mage guide, patch 1.60.1, updated 9 Nov
-- 2026: the Talents, Rotation & Playstyle and Cheat Sheet pages (the "Advanced"
-- priority where the guide gives one, the "Simple" one where it does not).
-- UNTESTED IN GAME.
--
-- Frost in Forever is a freeze cycle: freeze the target (Frost Nova, Frostbite) or
-- fish for Fingers of Frost, then Ice Lance for the big hit. Frostbolt feeds
-- Winter's Chill, which Cone of Cold cashes. Ice Barrier is a damage talent as well
-- as a shield, so it is kept up. Three builds: Cone of Cold + Meditation (raid),
-- Incineration pure single target (Missile Barrage, no Cone), and a Dungeon
-- AoE + ST blend.
--
-- === THE ORDER =========================================================
--
--   always          engage whatever is attacking me or my party
--   out of combat   armour -> intellect -> water -> food -> mana gem
--   in combat       Ice Block / Mana Shield / Cold Snap -> flee-stop
--                   -> Frost Nova / Counterspell -> gem / Evocation -> AoE
--                   -> Ice Barrier -> (Nova to Freeze) -> Ice Lance
--                   -> Cone of Cold (5 Winter's Chill) -> Missiles (Barrage)
--                   -> finishing instants -> moving instants -> Frostbolt -> wand
--

-- === WHAT THE ENGINE ALREADY DECIDES, AND WHAT THIS DECIDES ==============
--
-- Spell:Cast() runs the legality checks (known, usable, cooldown, range, facing,
-- line of sight, moving, immunity, not mid-cast), so none of that is repeated
-- here. What is decided here is SHOULD-I: which spell, when a proc is worth
-- spending, which cooldown waits, how long a fight must be before a big button
-- goes. A cast that returns false just lets the list fall to the next branch.
--
-- === NOTHING INVENTED ====================================================
--
-- No spell id is made up. Spells are bound by name in spells.lua; the few fixed
-- ids there carry their source. Aura names (Heating Up, Arcane Blast, Missile
-- Barrage, Fingers of Frost, Fire Vulnerability, Winter's Chill, Ice Barrier,
-- Presence of Mind, Arcane Power, Clearcasting, Combustion, Frost Nova,
-- Frostbite) are the NAMES of rows in aa/data/classic_beta/spell_data.lua, and
-- are matched by name because the exact aura id was not measured live.

local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Mage Frost (Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- This bundle reads through framework functions added in classic_beta 1.14
-- (C.ShouldInterrupt, C.GroupSize, C.EquippedItem) plus C.auraList and C.Item.
-- Rotations can be published separately from the engine, so a newer bundle can
-- meet an older framework; without this it would throw inside the tick on every
-- pass. Refusing to load says so once, in the log, instead.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.EquippedItem) ~= "function" or type(C.auraList) ~= "function"
    or type(C.Item) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Mage Frost (Forever) needs a newer classic framework, so it was not loaded.")
    end
    return
end

local S = ns.spells
local G = ns.gems
if not (S and G) then return end

local player, target = C.player, C.target

-- Spec index copied from engine_bridge.lua SPEC_INDEX (mage = arcane 1, fire 2,
-- frost 3). The Classic actor list is keyed by CLASS only (Actor:Enabled), so on
-- this flavour the number is an identity label and nothing reads it back.
local mage = C.Actor:New({ spec = 3, class = "mage" })

-- === SETTINGS ==========================================================
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read captures the
-- default for the life of the session and the user's control then silently does
-- nothing. readCfg() below is the ONE place any var is read: it runs once per
-- tick and every rule reads the resulting table `c`. That is what makes the
-- gui.lua <-> actor.lua mapping literally one read per declared var.
--
-- ABSENT MEANS THE SHIPPED DEFAULT, not true: the default lives in two places
-- (the declaration the panel paints, and the fallback here) and a rotation that
-- behaves differently from the box the user is looking at is the worst of both.
-- KEEP THIS IN STEP WITH gui.lua: both were emitted from one table, and the
-- defaults are diffed in the delivery report.
local function raw(key)
    local settings = ns.settings
    if settings == nil then return nil end
    return settings[key]
end
local function flag(key, default)
    local v = raw(key)
    if v == nil then return default end
    return v and true or false
end
local function number(key, default)
    local n = tonumber(raw(key))
    if n == nil then return default end
    return n
end
local function choice(key, default)
    local v = raw(key)
    if type(v) == "string" and v ~= "" then return v end
    return default
end

local function readCfg()
    local c = {}
    c.build = choice("mfro_build", "auto")
    c.barrier = flag("mfro_barrier", true)
    c.barrier_ttd = number("mfro_barrier_ttd", 25)
    c.lance = flag("mfro_lance", true)
    c.fof_stacks = number("mfro_fof_stacks", 2)
    c.fof_flight = flag("mfro_fof_flight", true)
    c.lance_frozen = flag("mfro_lance_frozen", true)
    c.coc = flag("mfro_coc", true)
    c.coc_stacks = number("mfro_coc_stacks", 5)
    c.barrage = flag("mfro_barrage", true)
    c.finish = flag("mfro_finish", true)
    c.move_filler = flag("mfro_move_filler", true)
    c.nova_freeze = flag("mfro_nova_freeze", false)
    c.cold_snap = flag("mfro_cold_snap", true)
    c.blizzard = flag("mfro_blizzard", true)
    c.bliz_adds = number("mfro_bliz_adds", 3)
    c.flamestrike = flag("mfro_flamestrike", false)
    c.flame_adds = number("mfro_flame_adds", 4)
    c.explosion = flag("mfro_explosion", true)
    c.auto_engage = flag("mfro_auto_engage", true)
    c.engage_party = flag("mfro_engage_party", true)
    c.engage_clear = number("mfro_engage_clear", 5)
    c.face_attacked = flag("mfro_face_attacked", true)
    c.open_range = number("mfro_open_range", 30)
    c.armour = choice("mfro_armour", "mage")
    c.armour_on = flag("mfro_armour_on", true)
    c.intellect = flag("mfro_intellect", true)
    c.conj_water = flag("mfro_conj_water", true)
    c.water_n = number("mfro_water_n", 20)
    c.conj_food = flag("mfro_conj_food", true)
    c.food_n = number("mfro_food_n", 20)
    c.conj_gem = flag("mfro_conj_gem", true)
    c.use_gem = flag("mfro_use_gem", true)
    c.gem_mana = number("mfro_gem_mana", 80)
    c.evocation = flag("mfro_evocation", true)
    c.evo_mana = number("mfro_evo_mana", 20)
    c.evo_ttd = number("mfro_evo_ttd", 25)
    c.wand = flag("mfro_wand", true)
    c.wand_mana = number("mfro_wand_mana", 20)
    c.mana_floor = number("mfro_mana_floor", 5)
    c.unknown_ttd_long = flag("mfro_unknown_ttd_long", true)
    c.ice_block = flag("mfro_ice_block", true)
    c.ice_block_hp = number("mfro_ice_block_hp", 25)
    c.mana_shield = flag("mfro_mana_shield", false)
    c.ms_hp = number("mfro_ms_hp", 40)
    c.ms_mana = number("mfro_ms_mana", 40)
    c.frost_nova = flag("mfro_frost_nova", true)
    c.nova_solo = flag("mfro_nova_solo", true)
    c.nova_adds = number("mfro_nova_adds", 1)
    c.counterspell = flag("mfro_counterspell", true)
    c.cs_at = number("mfro_cs_at", 10)
    c.aoe = flag("mfro_aoe", true)
    c.aoe_adds = number("mfro_aoe_adds", 3)
    c.aoe_range = number("mfro_aoe_range", 10)
    return c
end

-- INITIAL VALUE ONLY, so the helpers below never see nil. Every tick replaces it.
local c = readCfg()

-- === SMALL READS =======================================================

-- Mana as a percentage, or nil when it cannot be read. Both directions below
-- are deliberate: a rule that SPENDS mana treats unreadable as "enough" (the
-- spell's own cost check decides), a rule that SPENDS A COOLDOWN on low mana
-- treats unreadable as "not low".
local function manaPct()
    local m = player.mana
    if type(m) ~= "number" then return nil end
    return m
end
local function manaAtLeast(floor)
    local m = manaPct()
    if m == nil then return true end
    return m >= floor
end
local function manaKnownAtLeast(floor)
    local m = manaPct()
    return m ~= nil and m >= floor
end
local function manaAtMost(limit)
    local m = manaPct()
    return m ~= nil and m <= limit
end

-- Seconds the target is expected to live, or nil. nil is NOT zero: whether an
-- unknown fight counts as long is a setting.
local function fightLeft()
    local t = target.ttd
    if type(t) == "number" then return t end
    return nil
end
local function fightLongerThan(secs)
    local t = fightLeft()
    if t == nil then return c.unknown_ttd_long end
    return t >= secs
end

-- How many hostiles are actually on top of us?
local function meleeAdds()
    local ok, n = pcall(function() return C.enemies:Count(c.aoe_range) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- === AURAS BY NAME =====================================================
--
-- WHY BY NAME. The proc and debuff auras this rotation lives on (Heating Up,
-- Arcane Blast, Missile Barrage, Fingers of Frost, Fire Vulnerability, Winter's
-- Chill ...) exist in this build's spell tables under SEVERAL ids each (Arcane
-- Blast alone has 400573, 400586, 1300176 ...), and which id the server applies
-- as the aura was not measured live. Guessing one would be a silent dead rule.
-- C.auraList answers with whatever the unlocker's index scan reports out of
-- combat and, in combat (when every aura read is refused), with what the combat
-- log saw land; each entry carries an id, and the NAME of that id is asked of the
-- client. Matching on the name is exact whichever id it is.
--
-- POSITIVE EVIDENCE ONLY. The combat-log view can only ever UNDER-report (see
-- Classic.auraList), so a proc that cannot be seen reads as 0 stacks: a missed
-- proc costs one cast, a phantom proc would spend a long cast on nothing. nil
-- from auraOf means the list itself could not be read ("cannot tell").
local idNames = {}
local function nameOfId(id)
    local n = idNames[id]
    if n == nil then
        local v
        pcall(function()
            local fn = C_Spell and C_Spell.GetSpellName
            if fn then v = C.clean(fn(id)) end
        end)
        if type(v) ~= "string" then v = false end
        idNames[id] = v
        n = v
    end
    if n == false then return nil end
    return n
end

-- One list per unit per tick: a read in combat costs a refused scan.
local snapAt, snaps = -1, {}
local function listOf(unit, harmful)
    local now = GetTime()
    if now ~= snapAt then snapAt, snaps = now, {} end
    local tk = unit.token
    if type(tk) ~= "string" then return nil end
    local key = tk .. (harmful and "!" or "+")
    local hit = snaps[key]
    if hit == nil then
        local list = C.auraList(tk, harmful)
        hit = (type(list) == "table") and list or false
        snaps[key] = hit
    end
    if hit == false then return nil end
    return hit
end

-- stacks, remains of the aura called `want` on `unit`.
-- nil, nil: the aura list could not be read. 0, 0: readable and absent.
-- remains is only meaningful below 900; the tracker answers 999 for "up, length
-- unknown" and callers must treat that as unknown, never as a long time.
local function auraOf(unit, want, harmful)
    local list = listOf(unit, harmful)
    if not list then return nil, nil end
    local stacks, remains = 0, 0
    for i = 1, #list do
        local a = list[i]
        if type(a) == "table" then
            local nm = a.name
            if type(nm) ~= "string" then nm = nameOfId(a.id) end
            if nm == want then
                local s = tonumber(a.stacks) or 1
                if s < 1 then s = 1 end
                if s > stacks then stacks = s end
                local ok, r = pcall(function()
                    if harmful then return unit.debuffRemains(a.id) end
                    return unit.buffRemains(a.id)
                end)
                if ok and type(r) == "number" and r > remains then remains = r end
            end
        end
    end
    return stacks, remains
end

-- Seconds left on a present aura, or nil when it is absent OR its length is not
-- known (>= 900 is the tracker's "unknown"). Rules that refresh on a window use
-- this and skip the window test on nil.
local function leftOf(stacks, remains)
    if not stacks or stacks < 1 then return nil end
    if type(remains) == "number" and remains > 0 and remains < 900 then return remains end
    return nil
end

-- === BUFFS AND CONJURING ===============================================

-- Is this buff missing from us? UNKNOWN MEANS LEAVE IT ALONE, and every rank
-- counts (a stronger rank cast by another mage is the same buff). See the same
-- note in the levelling bundle, which this follows.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- THE ARMOUR WE WANT, not three competing toggles: all three share a slot.
local function bestArmour()
    local want = c.armour
    if want == "mage" and S.mageArmor:Known() then return S.mageArmor end
    if want == "ice" and S.iceArmor:Known() then return S.iceArmor end
    if want == "frost" and S.frostArmor:Known() then return S.frostArmor end
    if S.mageArmor:Known() then return S.mageArmor end
    if S.iceArmor:Known() then return S.iceArmor end
    if S.frostArmor:Known() then return S.frostArmor end
    return nil
end

local function bestIntellect()
    if S.arcaneBrilliance:Known() then return S.arcaneBrilliance end
    if S.arcaneIntellect:Known() then return S.arcaneIntellect end
    return nil
end

-- How many of an item do we hold? nil when the bags cannot be read. The exact
-- name count (C_Item.GetItemCount), as the levelling bundle does.
local function itemCount(name)
    local GIC = C_Item and C_Item.GetItemCount
    if not GIC then return nil end
    local ok, n = pcall(GIC, name)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

-- Every rank of Conjure Water / Food makes a differently named item, so the
-- stock is the sum over all of them. Names from aa/data/classic_beta/consumables.lua.
local CONJURED_WATER = { "Conjured Water", "Conjured Fresh Water", "Conjured Purified Water",
    "Conjured Spring Water", "Conjured Mineral Water", "Conjured Sparkling Water",
    "Conjured Crystal Water" }
local CONJURED_FOOD = { "Conjured Muffin", "Conjured Bread", "Conjured Rye",
    "Conjured Pumpernickel", "Conjured Sourdough", "Conjured Sweet Roll",
    "Conjured Cinnamon Roll" }

-- nil when ANY name cannot be read: a partial total would conjure too much.
local function stockOf(names)
    local total = 0
    for i = 1, #names do
        local n = itemCount(names[i])
        if n == nil then return nil end
        total = total + n
    end
    return total
end

-- === MANA GEMS =========================================================
-- G is best-first: Ruby, Citrine, Jade, Agate (ns.gems, spells.lua).
local CONJURE_GEMS = { S.conjureRuby, S.conjureCitrine, S.conjureJade, S.conjureAgate }

local function bestGem()
    for i = 1, #G do
        local n = G[i]:Count()
        if n and n > 0 then return G[i] end
    end
    return nil
end

-- Total gems held; nil when any count cannot be read (then nothing is conjured).
local function gemStock()
    local total = 0
    for i = 1, #G do
        local n = G[i]:Count()
        if n == nil then return nil end
        total = total + n
    end
    return total
end

-- Shoot is in the spellbook whether or not a wand is equipped, so Known() does
-- not say there is one. Only a ranged slot read as positively EMPTY answers no.
local function wandEquipped()
    local readable, id = C.EquippedItem(C.SLOT.RANGED)
    if readable == false then return true end
    return id ~= nil
end

-- === WHO IS ATTACKING US ===============================================
-- Same shape as the levelling bundle: nameplates are the only source of a unit
-- TOKEN for an arbitrary nearby mob on this client. The plate field is
-- `unitToken` on 1.60, not retail's `namePlateUnitToken`; both are read.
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
    if not c.engage_party then return out end
    local n = C.GroupSize() or 0
    if n > 1 then
        local members = n - 1
        if members > 4 then members = 4 end
        for i = 1, members do out[#out + 1] = "party" .. i end
    end
    return out
end

-- Returns token, sawAnything. nil,false means CANNOT TELL: callers must not read
-- that as "nothing is attacking".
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

local function beingAttacked()
    local mob, saw = findAttacker({ "player" })
    if not saw then return nil end
    return mob ~= nil
end

-- Only turn the character when something is actually on us. nil (or the toggle
-- off) leaves the framework's default always-face behaviour alone, so an
-- unreadable answer can never stall the rotation.
C.ShouldFace = function()
    if not c.face_attacked then return nil end
    local attacked = beingAttacked()
    if attacked == nil then return nil end
    return attacked and true or false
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

-- Respect a manual target clear so the player can run away. A mob that DIES
-- leaves a selected corpse, so target.dead goes true before the unit vanishes:
-- vanished-while-alive is the player, vanished-while-dead is natural.
local manualClearAt, prevGuid, prevDead = -1, nil, false

-- OPEN ON A TARGET WE ARE CLOSING ON: out of combat the tick would only do its
-- buffs, so a caster never cast at the mob it was walking up to. A live hostile
-- within open_range skips the housekeeping and falls to the damage list. A
-- distance that will not read (nil, or 999) is not "close".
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
    return type(d) == "number" and d < 999 and d <= c.open_range
end

local function noteTargetChange()
    local cur = (target.exists and target.guid) or nil
    if prevGuid and not cur and not prevDead then
        manualClearAt = (GetTime and GetTime()) or 0
    end
    prevGuid = cur
    prevDead = (target.exists and target.dead) or false
end

local function engageSuppressed()
    local secs = c.engage_clear
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off when
-- the target runs. A spell with no switch here is allowed.
local function fleeAllow(name)
    if name == "Frost Nova" then return c.frost_nova end
    if name == "Shoot" then return c.wand end
    return true
end

-- === THE RULES =========================================================
-- R holds every rule as a field, so the tick function below stays small (PUC-Lua
-- 5.1 allows 60 upvalues and 200 locals per function; over that the chunk
-- compiles offline and loadstring then returns nil in the client).
local R = {}

-- Out of combat and not about to fight: armour, intellect, conjuring.
function R.housekeeping()
    local armour = bestArmour()
    if c.armour_on and armour and buffMissing(armour) then
        if armour:Cast(player) then return true end
    end

    -- Brilliance and Intellect share one slot, so either satisfies the other.
    local intel = bestIntellect()
    if c.intellect and intel and buffMissing(intel, { S.arcaneBrilliance, S.arcaneIntellect }) then
        if intel:Cast(player) then return true end
    end

    -- STANDING STILL ONLY: Conjure is a cast and moving cancels it, so while the
    -- quest engine walks it was started and broken every second.
    if player.moving then return false end
    if c.conj_water and S.conjureWater:Known() then
        local n = stockOf(CONJURED_WATER)
        if n and n < c.water_n then
            if S.conjureWater:Cast(player) then return true end
        end
    end
    if c.conj_food and S.conjureFood:Known() then
        local n = stockOf(CONJURED_FOOD)
        if n and n < c.food_n then
            if S.conjureFood:Cast(player) then return true end
        end
    end
    if c.conj_gem then
        local stock = gemStock()
        if stock == 0 then
            for i = 1, #CONJURE_GEMS do
                if CONJURE_GEMS[i]:Known() then
                    if CONJURE_GEMS[i]:Cast(player) then return true end
                    break
                end
            end
        end
    end
    return false
end

-- Health-triggered defence. Sits before the target guard: being beaten on with
-- nothing selected is exactly when it matters.
function R.survive()
    local hp = player.hp
    local hpMax = player.hpMax
    if type(hp) ~= "number" or type(hpMax) ~= "number" or hpMax <= 0 then return false end

    -- ICE BLOCK: total immunity. Last-ditch, so its threshold sits low.
    if c.ice_block and hp <= c.ice_block_hp and S.iceBlock:Known() then
        if S.iceBlock:Cast(player) then return true end
    end

    -- MANA SHIELD pays mana for health, so it needs mana to pay with.
    if c.mana_shield and hp <= c.ms_hp and S.manaShield:Known()
        and manaAtLeast(c.ms_mana) and S.manaShield:BuffMissing(player) then
        if S.manaShield:Cast(player) then return true end
    end
    return false
end

-- Root what is on us, then stop what is casting.
function R.control()
    if c.frost_nova and S.frostNova:Known() and S.frostNova:Cooldown() <= 0
        and (not c.nova_solo or (C.GroupSize() or 0) <= 1)
        and meleeAdds() >= c.nova_adds then
        if S.frostNova:Cast(player) then return true end
    end

    -- C.ShouldInterrupt is the framework's "is it casting something I can stop"
    -- test (a channel counts; an un-interruptible cast does not; unknown means
    -- yes). `at` is the remaining-cast ceiling.
    if c.counterspell and S.counterspell:Known() and C.ShouldInterrupt(target, { at = c.cs_at }) then
        if S.counterspell:Cast(target) then return true end
    end
    return false
end

-- Mana: gem first (off the global), then Evocation. In a fight only.
function R.mana()
    if not player.combat then return false end
    if c.use_gem and manaAtMost(c.gem_mana) then
        local g = bestGem()
        if g and g:Use() then return true end
    end
    -- Evocation is a channel with the caster standing still, so never with
    -- something in melee, and only when the fight pays it back.
    if c.evocation and S.evocation:Known() and manaAtMost(c.evo_mana)
        and not player.moving and meleeAdds() == 0 and fightLongerThan(c.evo_ttd) then
        if S.evocation:Cast(player) then return true end
    end
    return false
end

-- The wand. GATED ON MANA, not on "everything above failed": a nuke being
-- uncastable THIS TICK (it is mid-GCD) is not the same statement as "we cannot
-- afford to cast". `force` is the one exception: the spec's core spell is not
-- known, so there is nothing else to do.
function R.wand(force)
    if not c.wand or not S.shoot:Known() or not wandEquipped() then return false end
    if player.casting or player.channeling then return false end
    if not force and not manaAtMost(c.wand_mana) then return false end
    -- Shoot is an AUTO-REPEAT: re-issuing it every tick cancels and restarts it.
    -- Anything but an explicit true (nil included) means "not repeating".
    if S.shoot:AutoRepeating() == true then return false end
    return S.shoot:Cast(target)
end

-- === WHAT THE AURAS SAY, ONCE PER TICK ==================================
--
--   fof  Fingers of Frost (buff, up to 2)     mb   Missile Barrage
--   wc   Winter's Chill on the TARGET (stacks) barrier  Ice Barrier (nil = unreadable)
--   frozen  a Frost Nova / Frostbite debuff of ours is on the target
-- A positive read or nothing: see the note on auraOf.
local st = { fof = 0, mb = 0, wc = 0, barrier = nil, frozen = false }

local function readState()
    local ok = pcall(function()
        local s = auraOf(player, "Fingers of Frost", false)
        st.fof = s or 0
        s = auraOf(player, "Missile Barrage", false)
        st.mb = s or 0
        st.barrier = (auraOf(player, "Ice Barrier", false))
        s = auraOf(target, "Winter's Chill", true)
        st.wc = s or 0
        local nova = auraOf(target, "Frost Nova", true)
        local bite = auraOf(target, "Frostbite", true)
        st.frozen = ((nova or 0) > 0) or ((bite or 0) > 0)
    end)
    if not ok then
        st.fof, st.mb, st.wc, st.barrier, st.frozen = 0, 0, 0, nil, false
    end
end

-- Which of Method's builds are we playing? Returns "coc", "incin" or "dungeon".
local function frostBuild()
    local b = c.build
    if b == "coc" or b == "incin" or b == "dungeon" then return b end
    if S.missileBarrage:Known() then return "dungeon" end
    return "coc"
end

-- Is a Frostbolt we cast on its way? Method spends Fingers of Frost at ONE stack
-- when one is in flight (the incoming bolt could proc at the cap). The client does
-- not say, so this is derived: the cast was issued, its cast time has passed, and
-- it has been under ~1.2 s since. APPROXIMATE, and said so in gui.lua.
local function frostboltInFlight()
    if player.casting then return false end
    local at = S.frostbolt:LastCastAt()
    if not at then return false end
    local ct = S.frostbolt:CastTime()
    if type(ct) ~= "number" then return false end
    local age = GetTime() - at
    return age >= ct and age <= ct + 1.2
end

-- === COLD SNAP =========================================================
-- Cold Snap resets Ice Block. Only when Ice Block is on cooldown, we are below
-- its line, and it is not the Ice Block that is currently running.
function R.coldSnap()
    if not (c.cold_snap and S.coldSnap:Known() and S.iceBlock:Known()) then return false end
    local hp = player.hp
    if type(hp) ~= "number" or hp > c.ice_block_hp then return false end
    if S.iceBlock:Cooldown() <= 0 or S.coldSnap:Cooldown() > 0 then return false end
    -- Unreadable is a question: do not spend Cold Snap on a guess.
    local okA, active = pcall(auraOf, player, "Ice Block", false)
    if not okA or active == nil or active > 0 then return false end
    return S.coldSnap:Cast(player)
end

-- === AREA ==============================================================
-- Method: Flamestrike (if safe), Blizzard, Cone of Cold ideally with Winter's
-- Chill, Arcane Explosion; Frost Nova as a positioning tool.
function R.aoe()
    if not c.aoe then return false end
    local adds = meleeAdds()
    if adds < c.aoe_adds then return false end
    if c.flamestrike and adds >= c.flame_adds and S.flamestrike:Known()
        and manaAtLeast(c.mana_floor) and S.flamestrike:AoECast(target) then
        return true
    end
    if c.blizzard and adds >= c.bliz_adds and S.blizzard:Known() and not player.moving
        and manaAtLeast(c.mana_floor) and S.blizzard:AoECast(target) then
        return true
    end
    if c.coc and S.coneOfCold:Known() and S.coneOfCold:Cast(target) then return true end
    if c.explosion and S.arcaneExplosion:Known() and manaAtLeast(c.mana_floor)
        and S.arcaneExplosion:Cast(player) then
        return true
    end
    return false
end

-- === THE PRIORITY ======================================================
function R.damage()
    local b = frostBuild()

    -- 1. ICE BARRIER, positively absent. nil = the aura list is unreadable.
    if c.barrier and S.iceBarrier:Known() and st.barrier == 0 and S.iceBarrier:Cooldown() <= 0
        and fightLongerThan(c.barrier_ttd) then
        if S.iceBarrier:Cast(player) then return true end
    end

    -- 2. FREEZE ON PURPOSE (optional): Nova an adjacent enemy so the Lance lands Frozen.
    if c.nova_freeze and c.lance and S.frostNova:Known() and S.iceLance:Known()
        and st.fof == 0 and not st.frozen and S.iceLance:Cooldown() <= 0
        and S.frostNova:Cooldown() <= 0 and meleeAdds() >= 1 then
        if S.frostNova:Cast(player) then return true end
    end

    -- 3. ICE LANCE on Fingers of Frost, or on a Frozen target.
    if c.lance and S.iceLance:Known() then
        local spend = st.fof >= c.fof_stacks
        if not spend and st.fof >= 1 and c.fof_flight and frostboltInFlight() then spend = true end
        if not spend and c.lance_frozen and st.frozen then spend = true end
        if spend and S.iceLance:Cast(target) then return true end
    end

    -- 4. CONE OF COLD into full Winter's Chill (Cone and Dungeon builds).
    if b ~= "incin" and c.coc and S.coneOfCold:Known() and st.wc >= c.coc_stacks then
        if S.coneOfCold:Cast(target) then return true end
    end

    -- 5. MISSILES on the proc (Incineration and Dungeon builds), above Frostbolt.
    if b ~= "coc" and c.barrage and st.mb > 0 and S.arcaneMissiles:Known() then
        if S.arcaneMissiles:Cast(target) then return true end
    end

    -- 6. THE LAST GLOBAL: when the target dies before a Frostbolt lands, instants.
    if c.finish then
        local left = fightLeft()
        local ct = S.frostbolt:CastTime()
        if left ~= nil and type(ct) == "number" and left < ct then
            if S.fireBlast:Known() and S.fireBlast:Cast(target) then return true end
            if c.lance and S.iceLance:Known() and S.iceLance:Cast(target) then return true end
        end
    end

    -- 7. MOVING: Frostbolt would be refused, so spend an instant.
    if c.move_filler and player.moving == true then
        if S.fireBlast:Known() and S.fireBlast:Cast(target) then return true end
        if c.lance and S.iceLance:Known() and S.iceLance:Cast(target) then return true end
    end

    -- 8. FROSTBOLT: the builder. It also applies Winter's Chill and can proc Fingers of Frost.
    if S.frostbolt:Known() and manaAtLeast(c.mana_floor) then
        if S.frostbolt:Cast(target) then return true end
    end
    return false
end

-- === THE TICK ==========================================================
--
--   always          engage whatever is attacking me or my party
--   out of combat   armour -> intellect -> water -> food -> mana gem
--   in combat       Ice Block / Mana Shield -> (spec survival) -> flee-stop
--                   -> Frost Nova / Counterspell -> gem / Evocation
--                   -> AoE -> cooldowns -> the spec priority -> wand
mage:Init(function()
    c = readCfg()
    noteTargetChange()

    -- === ENGAGE =========================================================
    -- Before the combat gate: when a party member pulls we are not in combat yet,
    -- and that is exactly when a target should be picked.
    local engageMob
    if c.auto_engage then
        engageMob = findAttacker(defendTokens())
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    -- === OUT OF COMBAT ==================================================
    if not player.combat and not engageMob and not closingOnFoe() then
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
        if player.mounted ~= false then return end
        R.housekeeping()
        return
    end

    -- === IN COMBAT ======================================================
    if R.survive() then return end
    if R.coldSnap() then return end
    if not (target.exists and target.enemy) or target.dead then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare, else
    -- a ranged finisher (Settings > Combat "Stop fleeing enemies"). Absent on an
    -- older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    readState()
    if R.control() then return end
    if R.mana() then return end
    if R.aoe() then return end
    if R.damage() then return end
    R.wand(not S.frostbolt:Known())
end)

return mage
