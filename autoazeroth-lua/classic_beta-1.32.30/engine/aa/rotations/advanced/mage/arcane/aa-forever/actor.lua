-- Mage Arcane (Forever) -- actor.lua
-- LOADS LAST (tier 10). The priority list.
--
-- Built from Method's WoW Forever Arcane Mage guide, patch 1.60.1, updated 9 Nov
-- 2026: the Talents, Rotation & Playstyle and Cheat Sheet pages (the "Advanced"
-- priority where the guide gives one, the "Simple" one where it does not).
-- UNTESTED IN GAME.
--
-- Arcane in Forever is a build-and-spend loop: Arcane Blast stacks a buff (up to
-- 4) that raises damage and cost, and the stacks are cashed into the heaviest spell
-- available. Missile Barrage makes Arcane Missiles fast and free; Heating Up (the
-- Fire dip) shortens Pyroblast by 25 percent per stack; Presence of Mind makes the
-- long cast instant; Arcane Power is the window. The skill is sequencing and not
-- wasting procs, and the cost is mana: Arcane Blast gets more expensive with every
-- stack, so gems and Evocation are part of the rotation, not an afterthought.
--
-- === THE ORDER =========================================================
--
--   always          engage whatever is attacking me or my party
--   out of combat   armour -> intellect -> water -> food -> mana gem
--   in combat       Ice Block / Mana Shield -> flee-stop -> Frost Nova / Counterspell
--                   -> gem / Evocation -> AoE (Arcane Explosion) -> Arcane Power
--                   -> Presence of Mind spend -> Pyroblast (Heating Up) -> Fire Blast
--                   -> Missiles (Barrage) -> Blast to stack -> Presence of Mind
--                   -> Arcane Wrath -> Arcane Blast -> wand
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
        AA.Log:Error("Rotation", "Mage Arcane (Forever) cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Mage Arcane (Forever) needs a newer classic framework, so it was not loaded.")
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
local mage = C.Actor:New({ spec = 1, class = "mage" })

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
    c.build = choice("marc_build", "auto")
    c.ab_filler = flag("marc_ab_filler", true)
    c.wrath_stacks = number("marc_wrath_stacks", 4)
    c.wrath = flag("marc_wrath", true)
    c.wrath_low_mana = number("marc_wrath_low_mana", 30)
    c.missiles = flag("marc_missiles", true)
    c.pyro = flag("marc_pyro", true)
    c.pyro_hu = number("marc_pyro_hu", 3)
    c.pyro_fb_window = number("marc_pyro_fb_window", 1.5)
    c.pyro_hu_window = number("marc_pyro_hu_window", 1.5)
    c.pyro_ab_window = number("marc_pyro_ab_window", 1.5)
    c.fire_blast = flag("marc_fire_blast", true)
    c.hu_ab_time = number("marc_hu_ab_time", 3)
    c.pom = flag("marc_pom", true)
    c.ap = flag("marc_ap", true)
    c.ap_mana = number("marc_ap_mana", 70)
    c.ap_stacks = number("marc_ap_stacks", 3)
    c.explosion = flag("marc_explosion", true)
    c.explosion_mana = number("marc_explosion_mana", 25)
    c.flamestrike = flag("marc_flamestrike", false)
    c.flame_adds = number("marc_flame_adds", 4)
    c.auto_engage = flag("marc_auto_engage", true)
    c.engage_party = flag("marc_engage_party", true)
    c.engage_clear = number("marc_engage_clear", 5)
    c.face_attacked = flag("marc_face_attacked", true)
    c.open_range = number("marc_open_range", 30)
    c.armour = choice("marc_armour", "mage")
    c.armour_on = flag("marc_armour_on", true)
    c.intellect = flag("marc_intellect", true)
    c.conj_water = flag("marc_conj_water", true)
    c.water_n = number("marc_water_n", 20)
    c.conj_food = flag("marc_conj_food", true)
    c.food_n = number("marc_food_n", 20)
    c.conj_gem = flag("marc_conj_gem", true)
    c.use_gem = flag("marc_use_gem", true)
    c.gem_mana = number("marc_gem_mana", 80)
    c.evocation = flag("marc_evocation", true)
    c.evo_mana = number("marc_evo_mana", 15)
    c.evo_ttd = number("marc_evo_ttd", 20)
    c.wand = flag("marc_wand", true)
    c.wand_mana = number("marc_wand_mana", 20)
    c.mana_floor = number("marc_mana_floor", 10)
    c.unknown_ttd_long = flag("marc_unknown_ttd_long", true)
    c.cd_ttd = number("marc_cd_ttd", 15)
    c.ice_block = flag("marc_ice_block", true)
    c.ice_block_hp = number("marc_ice_block_hp", 20)
    c.mana_shield = flag("marc_mana_shield", false)
    c.ms_hp = number("marc_ms_hp", 40)
    c.ms_mana = number("marc_ms_mana", 40)
    c.frost_nova = flag("marc_frost_nova", true)
    c.nova_solo = flag("marc_nova_solo", true)
    c.nova_adds = number("marc_nova_adds", 1)
    c.counterspell = flag("marc_counterspell", true)
    c.cs_at = number("marc_cs_at", 10)
    c.aoe = flag("marc_aoe", true)
    c.aoe_adds = number("marc_aoe_adds", 3)
    c.aoe_range = number("marc_aoe_range", 10)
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
--   hu   Heating Up (buff, up to 3)         huLeft  seconds, nil if unknown
--   ab   Arcane Blast (buff, up to 4)       abLeft
--   mb   Missile Barrage                    pom     Presence of Mind
--   ap   Arcane Power
-- A positive read or nothing: see the note on auraOf.
local st = { hu = 0, huLeft = nil, ab = 0, abLeft = nil, mb = 0, pom = 0, ap = 0 }

local function readState()
    local ok = pcall(function()
        local s, r = auraOf(player, "Heating Up", false)
        st.hu, st.huLeft = s or 0, leftOf(s, r)
        s, r = auraOf(player, "Arcane Blast", false)
        st.ab, st.abLeft = s or 0, leftOf(s, r)
        s = auraOf(player, "Missile Barrage", false)
        st.mb = s or 0
        s = auraOf(player, "Presence of Mind", false)
        st.pom = s or 0
        s = auraOf(player, "Arcane Power", false)
        st.ap = s or 0
    end)
    if not ok then
        st.hu, st.huLeft, st.ab, st.abLeft, st.mb, st.pom, st.ap = 0, nil, 0, nil, 0, 0, 0
    end
end

-- Presence of Mind was cast and has not been spent yet. The aura read is the
-- truth; this bridges the ticks between the cast and the aura landing, so the
-- instant spell is not skipped and PoM is not cast twice.
local pomAt = nil

-- Which of Method's two builds are we playing?
local function pyroMode()
    if c.build == "pyro" then return true end
    if c.build == "pure" then return false end
    return S.pyroblast:Known()
end

-- === AREA ==============================================================
-- Method: in AoE you can simply spam Arcane Explosion; Flamestrike precast is
-- optional (threat, long cast).
function R.aoe()
    if not c.aoe then return false end
    local adds = meleeAdds()
    if adds < c.aoe_adds then return false end
    if c.flamestrike and adds >= c.flame_adds and S.flamestrike:Known()
        and manaAtLeast(c.mana_floor) and S.flamestrike:AoECast(target) then
        return true
    end
    if c.explosion and S.arcaneExplosion:Known() and manaAtLeast(c.explosion_mana)
        and S.arcaneExplosion:Cast(player) then
        return true
    end
    return false
end

-- === BURST =============================================================
-- Arcane Power "when you have enough Mana and high damage spells ready".
function R.burst()
    if not player.combat then return false end
    if not (c.ap and S.arcanePower:Known()) then return false end
    if st.ap > 0 or S.arcanePower:Cooldown() > 0 then return false end
    if not manaKnownAtLeast(c.ap_mana) then return false end
    if st.ab < c.ap_stacks then return false end
    if not fightLongerThan(c.cd_ttd) then return false end
    -- A heavy spell must be there to cash the window in.
    local heavy = (pyroMode() and c.pyro and S.pyroblast:Known())
        or (c.wrath and S.arcaneWrath:Known())
    if not heavy then return false end
    return S.arcanePower:Cast(player)
end

-- === THE PRIORITY ======================================================
function R.damage()
    local now = GetTime()
    local pyro = pyroMode() and c.pyro and S.pyroblast:Known()
    local abKnown = S.arcaneBlast:Known()
    local pomUp = st.pom > 0 or (pomAt ~= nil and (now - pomAt) < 3)
    if st.pom == 0 and pomAt ~= nil and (now - pomAt) >= 3 then pomAt = nil end

    -- 1. PRESENCE OF MIND is up: the next spell is instant, so the biggest goes now.
    if pomUp then
        if pyro and S.pyroblast:Cast(target) then pomAt = nil return true end
        if c.wrath and S.arcaneWrath:Known() and S.arcaneWrath:Cast(target) then pomAt = nil return true end
    end

    -- 2. PYROBLAST at full Heating Up, when Fire Blast is about to be ready, or
    --    Heating Up is about to lapse, or the Blast stacks are full and healthy.
    if pyro and st.hu >= c.pyro_hu then
        local fbSoon = c.fire_blast and S.fireBlast:Known() and S.fireBlast:Cooldown() < c.pyro_fb_window
        local huEnding = st.huLeft ~= nil and st.huLeft < c.pyro_hu_window
        local abFull = st.ab >= 4 and (st.abLeft == nil or st.abLeft > c.pyro_ab_window)
        if (fbSoon or huEnding or abFull) and S.pyroblast:Cast(target) then return true end
    end

    -- 3. FIRE BLAST while Heating Up is below the threshold: it grants a stack.
    if pyro and c.fire_blast and S.fireBlast:Known() and st.hu < c.pyro_hu then
        if S.fireBlast:Cast(target) then return true end
    end

    -- 4. MISSILES only on the proc: fast and free.
    if c.missiles and st.mb > 0 and S.arcaneMissiles:Known() then
        if S.arcaneMissiles:Cast(target) then return true end
    end

    -- 5. NO BLAST BUFF: start one.
    if c.ab_filler and abKnown and st.ab == 0 and manaAtLeast(c.mana_floor) then
        if S.arcaneBlast:Cast(target) then return true end
    end

    -- 6. FULL HEATING UP but not full Blast stacks, with time on the proc: Blast.
    if pyro and c.ab_filler and abKnown and st.hu >= c.pyro_hu and st.ab < 4
        and (st.huLeft == nil or st.huLeft > c.hu_ab_time) and manaAtLeast(c.mana_floor) then
        if S.arcaneBlast:Cast(target) then return true end
    end

    -- 7. PRESENCE OF MIND at full stacks, for whichever heavy spell follows.
    if c.pom and S.presenceOfMind:Known() and not pomUp and st.ab >= c.wrath_stacks
        and S.presenceOfMind:Cooldown() <= 0 and (pyro or (c.wrath and S.arcaneWrath:Known())) then
        if S.presenceOfMind:Cast(player) then pomAt = now return true end
    end

    -- 8. ARCANE WRATH at full stacks, or sooner when mana will not build more.
    if c.wrath and S.arcaneWrath:Known() then
        local need = c.wrath_stacks
        local m = manaPct()
        if m ~= nil and m < c.wrath_low_mana and need > 2 then need = 2 end
        if st.ab >= need and S.arcaneWrath:Cast(target) then return true end
    end

    -- 9. ARCANE BLAST as the filler, while the mana allows.
    if c.ab_filler and abKnown and manaAtLeast(c.mana_floor) then
        if S.arcaneBlast:Cast(target) then return true end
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

    if not (target.exists and target.enemy) or target.dead then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare, else
    -- a ranged finisher (Settings > Combat "Stop fleeing enemies"). Absent on an
    -- older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    readState()
    if R.control() then return end
    if R.mana() then return end
    if R.aoe() then return end
    if R.burst() then return end
    if R.damage() then return end
    R.wand(not S.arcaneBlast:Known())
end)

return mage
