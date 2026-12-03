-- Mage Levelling (Classic) -- actor.lua
--
-- Built for a character levelling from 1, so almost every branch below is dark
-- on day one and wakes up on its own as spells are trained. Spell:Known() is
-- what gates them -- an unlearned spell is a branch that does not fire, never an
-- error -- and binding by NAME means each one also tracks its own rank chain
-- (Fireball has 12 ranks on this build, Frostbolt 11, Fire Blast 14).
--
-- === THE ORDER =========================================================
--
--   always          engage whatever is attacking me or my party
--   out of combat   armour -> intellect -> conjure water -> conjure food
--   in combat       Ice Block -> Mana Shield -> Frost Nova escape
--                   -> Counterspell -> AoE -> Fire Blast
--                   -> main nuke -> Scorch -> wand
--
-- POLYMORPH IS BOUND BUT NOT WIRED, and that is deliberate rather than an
-- oversight. Sheeping the second attacker is genuinely strong while levelling,
-- but it is only safe once the rotation also knows not to break its own crowd
-- control -- no AoE, no dot, no stray Fire Blast into the sheep. Until that
-- holds, an automatic Polymorph breaks itself a second after casting and is
-- worse than not having one. Same for Blink, Cold Snap, the Wards, Dampen and
-- Amplify Magic, Remove Lesser Curse and Slow Fall: all bound in spells.lua so
-- they resolve, none driven yet.
--
-- === WHY A MAGE'S ORDER IS NOT A WARLOCK'S =============================
--
-- A warlock levels behind a pet and can afford to stand still. A mage cannot:
-- everything that matters here is about NOT being hit -- Frost Nova and run,
-- Blink, Ice Block, Polymorph the second add -- and about mana, which is the
-- real cap on levelling speed. So survival sits above damage in the list, and
-- the wand carries the fight whenever mana is the constraint rather than time.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Mage levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- This bundle reads through framework functions added in classic_beta 1.14
-- (C.ShouldInterrupt, C.GroupSize, C.EquippedItem ...). Rotations can be
-- published separately from the engine, so a newer bundle can meet an older
-- framework; without this it would throw inside the tick on every pass.
-- Refusing to load says so once, in the log, instead.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.EquippedItem) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Mage levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target, pet = C.player, C.target, C.pet

-- Spec is a STUB: 1.60 has no specialisations. A constant meaning "the only
-- Mage actor", not a real spec index.
local mage = C.Actor:New({ spec = 8, class = "mage" })

-- === SETTINGS ==========================================================
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read captures the
-- default for the life of the session and the user's control then silently does
-- nothing -- the exact defect the warlock bundle documents at length.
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
-- ...and its opposite, for the one control that ships OFF (Mana Shield). Same
-- reasoning in reverse: absent must mean the SHIPPED default, not true.
-- KEEP THIS IN STEP WITH gui.lua. The default lives in two places -- the
-- declaration the panel paints (`default = false`, tooltip "OFF BY DEFAULT")
-- and the fallback the rotation reads when no settings table was ever built
-- (never built, or nil'd by Bridge:UnloadRotation) -- and a rotation that
-- behaves differently from the box the user is looking at is the worst of both.
-- The rogue bundle has the same helper for the same reason.
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- === HELPERS ===========================================================

-- Is this buff missing from us?
--
-- UNKNOWN MEANS LEAVE IT ALONE. player.buff answers through AA.CombatAuras, and
-- a nil there means "cannot tell", not "missing". Treating it as missing would
-- re-cast the armour every tick and never let the rotation reach anything else.
-- COUNTS EVERY RANK, not just the one we would cast.
--
-- This used to be `player.buff(spell:Id())`, and Id() is the ONE rank this
-- character casts. Reported 2026-09-27: a tester's mage span Arcane Intellect
-- for ever because ANOTHER MAGE had cast a HIGHER RANK on him -- so the aura
-- present was not the id being checked, the check said missing, the cast could
-- not replace a stronger buff, and nothing ever changed. Removing the other
-- mage's buff fixed it instantly.
--
-- Spell:BuffMissing walks the whole rank chain and keeps the "unknown means
-- leave it alone" rule (see aa/classic/framework.lua). `extra` names other
-- spells that occupy the SAME SLOT and therefore also satisfy the buff.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- THE BEST ARMOUR WE KNOW, not three competing toggles.
--
-- All three occupy one buff slot, so offering three checkboxes would let the
-- user tick two and have them overwrite each other for ever. The dropdown in
-- gui.lua picks a PREFERENCE; this resolves it against what is actually
-- trained, falling back down the chain rather than casting nothing.
local function bestArmour()
    local want = setting("mage_armour", "auto")
    if want == "mage" and S.mageArmor:Known() then return S.mageArmor end
    if want == "ice" and S.iceArmor:Known() then return S.iceArmor end
    if want == "frost" and S.frostArmor:Known() then return S.frostArmor end
    -- auto, or the preferred one is not trained yet: best available.
    if S.mageArmor:Known() then return S.mageArmor end
    if S.iceArmor:Known() then return S.iceArmor end
    if S.frostArmor:Known() then return S.frostArmor end
    return nil
end

-- Brilliance supersedes Intellect -- same slot, group version.
local function bestIntellect()
    if S.arcaneBrilliance:Known() then return S.arcaneBrilliance end
    if S.arcaneIntellect:Known() then return S.arcaneIntellect end
    return nil
end

-- The main nuke. Frostbolt is the levelling default for a reason that is not
-- damage: the slow means fewer melee swings land on you, which is worth more
-- than Fireball's throughput when you have no healer and no pet.
local function mainNuke()
    local want = setting("mage_nuke", "frostbolt")
    if want == "fireball" and S.fireball:Known() then return S.fireball end
    if want == "frostbolt" and S.frostbolt:Known() then return S.frostbolt end
    if S.frostbolt:Known() then return S.frostbolt end
    if S.fireball:Known() then return S.fireball end
    return nil
end

-- How many hostiles are actually on top of us?
local function meleeAdds()
    local ok, n = pcall(function() return C.enemies:Count(number("mage_aoe_range", 10)) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- How many of an item do we hold? nil when the bags cannot be read.
-- NOT moved onto C.Item(name):Count(): that scans the bags for a name FRAGMENT
-- (so "Conjured Water" would also total any other item containing it), where
-- C_Item.GetItemCount counts the exact item; the raw read is kept.
local function itemCount(name)
    local GIC = C_Item and C_Item.GetItemCount
    if not GIC then return nil end
    local ok, n = pcall(GIC, name)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

-- Every rank of Conjure Water / Conjure Food makes a differently named item
-- (Conjured Water, Fresh, Purified ... ; Muffin, Bread, Rye ...), so the stock
-- is the sum over all of them. Counting only the rank-1 name read 0 for any
-- mage past level 5 and re-conjured for ever. Names from
-- aa/data/classic_beta/consumables.lua.
local CONJURED_WATER = { "Conjured Water", "Conjured Fresh Water", "Conjured Purified Water",
    "Conjured Spring Water", "Conjured Mineral Water", "Conjured Sparkling Water",
    "Conjured Crystal Water" }
local CONJURED_FOOD = { "Conjured Muffin", "Conjured Bread", "Conjured Rye",
    "Conjured Pumpernickel", "Conjured Sourdough", "Conjured Sweet Roll",
    "Conjured Cinnamon Roll" }

-- Is there at least `floor` percent mana to spend? An unreadable mana is a
-- question, not a "no": it answers true and the spell's own cost check decides.
-- `player.mana >= floor` threw "compare number with nil" here after a Frost
-- Nova and the whole actor stopped for the rest of the fight.
-- Points of mana % kept above Rest's start line when conjuring out of combat
-- (issue #112): one rank-1 Conjure Water cost 41-60 of 228 at level 4.
local CONJURE_MARGIN = 30

local function manaAtLeast(floor)
    local m = player.mana
    if type(m) ~= "number" then return true end
    return m >= floor
end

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

-- === WHO IS ATTACKING US ===============================================
--
-- Same shape as the warlock bundle: nameplates are the only source of a unit
-- TOKEN for an arbitrary nearby mob on this client (object-manager entries carry
-- no token, and ObjectTarget does not exist here). The plate field is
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
    if not enabled("mage_engage_party") then return out end
    -- Group size comes from the framework (laundered); unreadable reads as solo.
    local n = C.GroupSize() or 0
    if n > 1 then
        local members = n - 1
        if members > 4 then members = 4 end
        for i = 1, members do out[#out + 1] = "party" .. i end
    end
    return out
end

-- Returns token, sawAnything. nil,false means CANNOT TELL -- callers must not
-- read that as "nothing is attacking".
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
        -- Grey mobs are refused by the FRAMEWORK, driven by Settings -> Combat.
        -- Bot-wide policy, not a per-rotation preference.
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
    if not enabled("mage_face_when_attacked") then return nil end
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

-- OPEN ON A TARGET WE ARE CLOSING ON (issues 16 and 18: "it waits for the mob
-- to attack first, and for 20 s does nothing"). Out of combat the tick only did
-- its buffs and returned, so a caster never cast at the mob it was walking up
-- to; the fight began when the mob reached it. A live hostile within
-- OPEN_RANGE_YD skips the housekeeping and falls to the damage list. A distance
-- that will not read (nil, or 999) is not "close": the buffs run as before.
local OPEN_RANGE_YD = 30   -- issue 27: the engine stands a caster off at its opener's range (30 yd), see QuestEngine._standOff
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

local function noteTargetChange()
    local cur = (target.exists and target.guid) or nil
    if prevGuid and not cur and not prevDead then
        manualClearAt = (GetTime and GetTime()) or 0
    end
    prevGuid = cur
    prevDead = (target.exists and target.dead) or false
end

local function engageSuppressed()
    local secs = number("mage_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- Shoot is in the spellbook whether or not a wand is equipped, so Known() does not
-- say there is one. Only a ranged slot read as positively EMPTY answers no; an
-- unreadable slot is a question, not an empty one.
local function wandEquipped()
    local readable, id = C.EquippedItem(C.SLOT.RANGED)
    if readable == false then return true end
    return id ~= nil
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off
-- when the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = { ["Frost Nova"] = "mage_frost_nova", Shoot = "mage_wand" }
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

mage:Init(function()
    noteTargetChange()

    -- === ENGAGE =========================================================
    -- Before the combat gate: when a party member pulls we are not in combat
    -- yet, and that is exactly when a target should be picked.
    local engageMob
    if enabled("mage_auto_engage") then
        engageMob = findAttacker(defendTokens())
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    -- === OUT OF COMBAT ==================================================
    if not player.combat and not engageMob and not closingOnFoe() then
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a
        -- definite not-mounted lets upkeep through (nil counts as mounted).
        if player.mounted ~= false then return end
        local armour = bestArmour()
        if enabled("mage_armour_enabled") and armour and buffMissing(armour) then
            if armour:Cast(player) then return end
        end

        -- BRILLIANCE AND INTELLECT SHARE ONE SLOT, so either satisfies the
        -- other. Without this, a mage who knows only Intellect re-casts for ever
        -- under a raid's Arcane Brilliance -- the same failure as the higher-rank
        -- case one step over, and the cast cannot replace Brilliance either.
        local intel = bestIntellect()
        if enabled("mage_intellect") and intel
            and buffMissing(intel, { S.arcaneBrilliance, S.arcaneIntellect }) then
            if intel:Cast(player) then return end
        end

        -- CONJURING. The whole reason a mage never sits and vendors for water.
        -- An unreadable bag count is "cannot tell" and skips rather than
        -- conjuring for ever.
        -- STANDING STILL ONLY: Conjure is a 3 s cast and moving cancels it, so
        -- while the quest engine walks it was started and broken every second
        -- (53 attempts in 53 s, reported 2026-11-06).
        -- KEEP CLEAR OF REST'S START LINE (issue #112, 2026-11-29). Rest stood the
        -- mage up at 90 % (209/228), three Conjure Waters took it to 48, and Rest
        -- sat it straight back down -- every pull, since Rest drinks the conjured
        -- water and the stock never reaches the count. Conjure only while mana stays
        -- CONJURE_MARGIN points over rest.mana_below; an empty stock always gets one
        -- cast. An unreadable floor or mana keeps the old behaviour.
        local restFloor = C and C.RestManaBelow and C.RestManaBelow()
        local function conjureOk(n)
            if n == 0 or not restFloor then return true end
            return manaAtLeast(restFloor + CONJURE_MARGIN)
        end
        if enabled("mage_conjure_water") and not player.moving and S.conjureWater:Known() then
            local n = stockOf(CONJURED_WATER)
            if n and n < number("mage_water_count", 20) and conjureOk(n) then
                if S.conjureWater:Cast(player) then return end
            end
        end
        if enabled("mage_conjure_food") and not player.moving and S.conjureFood:Known() then
            local n = stockOf(CONJURED_FOOD)
            if n and n < number("mage_food_count", 20) and conjureOk(n) then
                if S.conjureFood:Cast(player) then return end
            end
        end
        return
    end

    -- === IN COMBAT ======================================================
    --
    -- The survival branches sit before the target guard: being beaten on with
    -- nothing selected is exactly when they matter.
    local hp = player.hp
    local hpOk = type(hp) == "number" and player.hpMax > 0

    -- ICE BLOCK. Total immunity and a full stop -- it ends the fight's damage
    -- rather than reducing it, so it is last-ditch and its threshold sits well
    -- below everything else.
    if enabled("mage_ice_block") and hpOk and S.iceBlock:Known()
        and hp <= number("mage_ice_block_hp", 15) then
        if S.iceBlock:Cast(player) then return end
    end

    -- MANA SHIELD. Pays mana for health, so it is gated on having mana to pay
    -- with -- without that it converts a health problem into being oom AND low.
    if enabledOff("mage_mana_shield") and hpOk and S.manaShield:Known()
        and hp <= number("mage_mana_shield_hp", 40)
        and manaAtLeast(number("mage_mana_shield_mana", 30)) then
        -- Rank-aware, like every other buff check in this file. Mana Shield is
        -- self-only so no stranger can out-rank you here, but ranking up while
        -- the previous rank is still on you is the same mismatch.
        if S.manaShield:BuffMissing(player) then
            if S.manaShield:Cast(player) then return end
        end
    end

    if not (target.exists and target.enemy) or target.dead then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    -- FROST NOVA -- the mage's actual defence: root what is in melee and walk
    -- away. Only worth a global when something is genuinely on top of us.
    if enabled("mage_frost_nova") and S.frostNova:Known()
        and meleeAdds() >= number("mage_nova_min_adds", 1)
        and S.frostNova:Cooldown() <= 0 then
        if S.frostNova:Cast(player) then return end
    end

    -- COUNTERSPELL on a casting OR channelling target. C.ShouldInterrupt is the
    -- framework's "is it casting something I can stop" test (a channel counts;
    -- an un-interruptible cast does not; unknown means yes). No timing here.
    if enabled("mage_counterspell") and S.counterspell:Known()
        and C.ShouldInterrupt(target) then
        if S.counterspell:Cast(target) then return end
    end

    -- AOE, and only above a real count -- Arcane Explosion on two mobs is worse
    -- than a Frostbolt on one. `face = false` on the caster-centred ones, so
    -- the framework does not turn us for a spell that does not care.
    local adds = meleeAdds()
    if enabled("mage_aoe") and adds >= number("mage_aoe_min_adds", 3) then
        if S.arcaneExplosion:Known() and S.arcaneExplosion:Cast(player) then return end
        if S.blastWave:Known() and S.blastWave:Cooldown() <= 0
            and S.blastWave:Cast(player) then return end
        if S.coneOfCold:Known() and S.coneOfCold:Cooldown() <= 0
            and S.coneOfCold:Cast(target) then return end
    end

    -- FIRE BLAST: instant, short cooldown, and the only damage available while
    -- moving. Gated on the mana floor like everything else -- it is cheap, not
    -- free, and burning the last of the bar on it leaves nothing for a nuke.
    if enabled("mage_fire_blast") and manaAtLeast(number("mage_mana_floor", 20)) then
        if S.fireBlast:Cast(target) then return end
    end

    -- THE MAIN NUKE.
    local nuke = mainNuke()
    if nuke and manaAtLeast(number("mage_mana_floor", 20)) then
        if nuke:Cast(target) then return end
    end

    -- SCORCH: cheaper than the main nuke, so it is what keeps damage going as
    -- the bar empties rather than dropping straight to the wand.
    if enabled("mage_scorch") and S.scorch:Known() then
        if S.scorch:Cast(target) then return end
    end

    -- THE WAND. Free damage while mana refills.
    --
    -- GATED ON MANA, NOT ON "EVERYTHING ABOVE FAILED" -- the lesson the warlock
    -- bundle paid for. A nuke being uncastable THIS TICK (it is mid-GCD) is not
    -- the same statement as "we cannot afford to cast", and only the second is a
    -- reason to wand. Waiting out a global is not a reason to do anything.
    local canAffordCast = nuke ~= nil and manaAtLeast(number("mage_mana_floor", 20))
    if enabled("mage_wand") and not canAffordCast
        and S.shoot:Known() and wandEquipped() and not player.channeling and not player.casting then
        -- Shoot is an AUTO-REPEAT: re-issuing it every tick cancels and restarts
        -- it, so it would never land a shot.
        -- Read from the framework (Spell:AutoRepeating); anything but an
        -- explicit true, nil included, means "not repeating".
        local repeating = S.shoot:AutoRepeating() == true
        if not repeating and S.shoot:Cast(target) then return end
    end
end)

return mage
