-- Warlock Affliction (Forever) -- actor.lua
-- TIER 10: the priority list. Built from Method's WoW Forever Affliction Warlock guide
-- (rotation page and talents page, patch 1.60.1).
--
-- The engine already decides CAN-I (range, facing, GCD, known, usable, moving,
-- immunities, mid-cast): Spell:Cast refuses in those cases. This file decides
-- SHOULD-I: dot windows, proc use, mana and health trades, shard spending.
--
-- UNTESTED IN GAME. Static gates and an offline mock run only.
--
local unlocker, AA, ns = ...

-- A rotation is handed the ENGINE table, so the framework arrives as AA.Classic.
local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Warlock Affliction (Forever) cannot load: AA.Classic is unavailable "
            .. "(aa/classic/framework.lua).")
    end
    return
end

-- Same guard the aa-classic bundle uses: a newer bundle must not meet an older
-- framework and throw inside the tick on every pass.
if type(C.EquippedItem) ~= "function" or type(C.SLOT) ~= "table" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Warlock Affliction (Forever) needs a newer engine (C.EquippedItem), so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target, pet = C.player, C.target, C.pet

-- Spec is a STUB on 1.60: there is no specialisation system. The constant only
-- means "the Warlock actor of this bundle".
local warlock = C.Actor:New({ spec = 5, class = "warlock" })

-- === SETTINGS, READ AT CALL TIME ===========================================
--
-- NEVER AT FILE SCOPE: a file-scope read captures the default for ever and the
-- user's control then does nothing. Every fallback below equals the gui.lua
-- default of the same var -- a rotation that behaves differently from the box
-- the user is looking at is the worst of both.
local function setting(key, fallback)
    local value = ns.settings and ns.settings[key]
    if value == nil then return fallback end
    return value
end
local function number(key, fallback)
    return tonumber(setting(key, fallback)) or fallback
end
-- A box that ships ON is true unless the user actually unticked it...
local function enabled(key)
    return setting(key, true) and true or false
end
-- ...and one that ships OFF is false unless they ticked it. Absent must mean the
-- SHIPPED default, or a branch that spends something wakes up by itself.
local function enabledOff(key)
    return setting(key, false) and true or false
end

local function now()
    return (GetTime and GetTime()) or 0
end

-- === READS: A NIL IS A QUESTION =============================================
--
-- Unit.hp / Unit.power launder to 0 when the max cannot be read, so a bare
-- `hp < 30` reads an unreadable bar as nearly dead. hpMax > 0 / powerMax > 0
-- separate "empty" from "cannot tell", and "cannot tell" never spends health.
local function haveFoe()
    return target.exists and target.enemy and not target.dead
end

local function targetHp()
    local v = target.hp
    if type(v) == "number" and target.hpMax > 0 then return v end
    return nil
end

local function playerHp()
    local v = player.hp
    if type(v) == "number" and player.hpMax > 0 then return v end
    return nil
end

-- Dead or a ghost: nothing is cast, no feet are held. A ghost reads as not dead
-- on some clients, so both are asked; the boolean is compared INSIDE the pcall
-- because a secret boolean throws on comparison.
local function playerGone()
    if player.dead then return true end
    local ghost = false
    pcall(function() ghost = (UnitIsGhost and UnitIsGhost("player") == true) end)
    return ghost
end

local function manaReadable()
    local m, max = player.mana, player.powerMax
    return type(m) == "number" and type(max) == "number" and max > 0
end

-- SPEND floor: unreadable counts as YES. Reading it as no would stop every cast.
local function manaAtLeast(floor)
    if not manaReadable() then return true end
    return player.mana >= floor
end

-- SCARCITY test (Life Tap, wand): unreadable counts as NO.
local function manaBelow(ceiling)
    if not manaReadable() then return false end
    return player.mana < ceiling
end

-- Expected seconds of life, or nil. Unreadable is never a reason to skip a cast.
local function ttdValue()
    local t = target.ttd
    if type(t) == "number" then return t end
    return nil
end

local function worthDotting()
    if not haveFoe() then return false end
    local t = ttdValue()
    if t == nil then return true end
    return t >= number("wla_dot_ttd", 8)
end

local function worthNuking()
    if not haveFoe() then return false end
    local t = ttdValue()
    if t == nil then return true end
    return t >= number("wla_nuke_ttd", 2)
end

-- The wand slot answers three ways: true+id, true+nil (empty), false (cannot tell).
local function wandEquipped()
    local readable, id = C.EquippedItem(C.SLOT.RANGED)
    if readable == false then return true end
    return id ~= nil
end

-- === HOW LONG IS MY DOT GOING TO RUN, ANY RANK =============================
--
-- Returns nil  every rank in the chain positively absent -> (re)apply
--         0    a rank is up but its duration cannot be read -> leave it alone
--         n    seconds left on the longest-lived rank present
--
-- Combat aura reads are REFUSED for the whole of a fight on this client
-- ([CBAPI-1]); AA.CombatAuras fills the gap from the combat log, and the
-- framework answers "present, unreadable" for what it cannot tell. That
-- inversion is the whole history of the aa-classic bundle: "cannot tell" read as
-- "missing" re-applied the first dot every tick.
local function dotRemains(spell)
    if not (spell and spell.RankIds) then return nil end
    local ids = spell:RankIds()
    if not ids then return nil end
    local present = target.debuffFrom(ids)
    if not present or #present == 0 then return nil end
    local best = 0
    for i = 1, #present do
        local r = target.debuffRemains(present[i])
        if type(r) == "number" and r > best then best = r end
    end
    return best
end

-- Same question for a fixed list of aura ids (a debuff that is not one of our
-- spells' own rank chains). nil = positively absent, 0 = up/unreadable.
local function debuffIdsRemain(ids)
    local present = target.debuffFrom(ids)
    if not present or #present == 0 then return nil end
    local best = 0
    for i = 1, #present do
        local r = target.debuffRemains(present[i])
        if type(r) == "number" and r > best then best = r end
    end
    return best
end

-- === WHAT WE CAST, BECAUSE THE AURA SOURCE CAN BE BLIND ====================
--
-- Keyed on the target so a new mob is dotted at once; the window only ever
-- suppresses a REPEAT on the same unit, and is far shorter than any dot.
local ECHO_SECS = 6
local castAt = {}

local function tgtGuid()
    local g = target.guid
    local u = AA.Unwrap and AA.Unwrap(g) or g
    if type(u) ~= "string" then return nil end
    return u
end

local function castKey(spell)
    local g = tgtGuid()
    local nm = spell and spell.name
    if not g or type(nm) ~= "string" then return nil end
    return g .. ":" .. nm
end

local function justCast(spell)
    local k = castKey(spell)
    if not k then return false end
    local at = castAt[k]
    if type(at) ~= "number" then return false end
    if now() - at > ECHO_SECS then
        castAt[k] = nil
        return false
    end
    return true
end

local function noteCast(spell)
    local k = castKey(spell)
    if not k then return end
    local n = 0
    for _ in pairs(castAt) do n = n + 1 end
    if n > 200 then castAt = {} end
    castAt[k] = now()
end

-- === OWN-CAST HOLD =========================================================
--
-- The casting flag lags the cast start by a tick or two, so a second spell sent
-- in that gap cancels the first (aa-classic issue 58). We remember WHAT we cast
-- and for how long, and hold the list until it is over. Bounded: never longer
-- than OWN_CAST_CAP, and an early release needs a POSITIVE casting read.
local OWN_CAST_DEFAULT = 2.5
local OWN_CAST_CAP = 4
local OWN_CAST_LATENCY = tonumber(C.CAST_GRACE) or 0.3
local ownCast = { at = nil, hold = 0, seen = false }
local gcdUntil = 0
local GCD_SECS = 1.6

local function noteOwnCast(spell)
    local t = now()
    local ct
    if spell and type(spell.CastTime) == "function" then
        local ok, v = pcall(spell.CastTime, spell)
        if ok and type(v) == "number" and v >= 0 then ct = v end
    end
    if ct == nil then ct = OWN_CAST_DEFAULT end
    ownCast.at = t
    ownCast.hold = math.min(ct + OWN_CAST_LATENCY, OWN_CAST_CAP)
    ownCast.seen = false
    gcdUntil = t + GCD_SECS
end

local function ownCastHeld()
    local at = ownCast.at
    if type(at) ~= "number" then return false end
    local age = now() - at
    if age < 0 or age >= ownCast.hold then ownCast.at = nil; return false end
    local flag = player.casting == true or player.channeling == true
    if flag then
        ownCast.seen = true
    elseif ownCast.seen then
        ownCast.at = nil           -- positively seen casting, now not: it ended
        return false
    end
    return true
end

-- "One spell at a time": also waits out the global cooldown the last cast
-- started, which the cooldown read does not report for an instant.
local function serialHeld()
    local held = ownCastHeld()
    if held then return true end
    if enabled("wla_dot_serial") then return now() < gcdUntil end
    return false
end

-- Cast a debuff/dot and remember it. Every dot goes through here.
local function castDot(spell, unit)
    if not (spell and spell.Cast) then return false end
    if not spell:Cast(unit or target) then return false end
    noteCast(spell)
    noteOwnCast(spell)
    return true
end

-- Cast anything that is not a dot but still occupies the global.
local function castHard(spell, unit)
    if not (spell and spell.Cast) then return false end
    if not spell:Cast(unit or target) then return false end
    noteOwnCast(spell)
    return true
end

-- Does this debuff need (re)applying?
--
-- THE REFRESH WINDOW IS THE CAST TIME PLUS A MARGIN. Method, on Affliction:
-- "Unlike retail we do not have the luxury of the 30% pandemic refresh timer,
-- meaning you should let DoTs complete their full duration before reapplying".
-- So there is no early refresh at all: the recast starts only when what is left
-- would run out during the cast, which lands the new dot on the last tick.
local function needs(spell)
    if not spell or not spell:Known() or not spell:Id() then return false end
    if justCast(spell) then return false end
    local left = dotRemains(spell)
    if left == nil then return true end
    if left <= 0 then return false end      -- up, duration unreadable: leave it
    if left >= 900 then return false end    -- permanent / unknown
    local ct = spell:CastTime()
    if type(ct) ~= "number" then ct = 0 end
    return left <= ct + number("wla_dot_refresh", 0.5)
end

-- === THE BAGS: ONE THROTTLED WALK, THREE ANSWERS ===========================
--
-- Soul shards, a healthstone, a soulstone -- all matched by NAME, because the
-- stones rank up and an id would be one rank. `readable` is false when not one
-- slot could be read, and every caller must treat that as "cannot tell", never
-- as "none": an unreadable bag read as empty re-casts Create Healthstone for ever
-- (and every cast spends a shard).
local BAG_CACHE_SECONDS = 0.5
local bagCache, bagCacheAt = nil, -1

local function scanBags()
    local t = now()
    if bagCache and (t - bagCacheAt) < BAG_CACHE_SECONDS then return bagCache end
    local out = { readable = false, shards = 0, stone = nil, soul = nil }
    local CC = C_Container
    if CC and CC.GetContainerNumSlots and CC.GetContainerItemInfo then
        for bag = 0, 4 do
            local ok, slots = pcall(CC.GetContainerNumSlots, bag)
            if ok and type(slots) == "number" then
                for slot = 1, slots do
                    local ok2, info = pcall(CC.GetContainerItemInfo, bag, slot)
                    if ok2 then
                        out.readable = true
                        local nm = type(info) == "table" and info.itemName
                        if type(nm) == "string" then
                            if nm:find("Soul Shard") then
                                -- stackCount can be SECRET: tonumber(secret) is nil,
                                -- which turned a stack of five into one.
                                local n = AA.UnwrapNum and AA.UnwrapNum(info.stackCount)
                                    or tonumber(info.stackCount)
                                out.shards = out.shards + (n or 1)
                            elseif nm:find("Healthstone") and not out.stone then
                                out.stone = { id = tonumber(info.itemID), name = nm }
                            elseif nm:find("Soulstone") and not out.soul then
                                out.soul = { id = tonumber(info.itemID), name = nm }
                            end
                        end
                    end
                end
            end
        end
    end
    bagCache, bagCacheAt = out, t
    return out
end

local function invalidateBags() bagCacheAt = -1 end

-- true / false / nil (cannot tell)
local function hasHealthstone()
    local b = scanBags()
    if not b.readable then return nil end
    return b.stone ~= nil
end

local function hasSoulstone()
    local b = scanBags()
    if not b.readable then return nil end
    return b.soul ~= nil
end

local function shardCount()
    local b = scanBags()
    if not b.readable then return nil end
    return b.shards
end

-- Shards we are willing to spend on a nuke / summon: more than the user keeps.
-- Unreadable bags FAIL CLOSED here (the opposite of most reads): this decides
-- whether to burn a scarce consumable, and not knowing is a reason not to.
local function shardsSpare()
    local have = shardCount()
    if type(have) ~= "number" then return false end
    return have > number("wla_shard_keep", 2)
end

-- Exactly the call retail uses: UseItemByName(id, "") through the protected
-- table. The host rebinds it to Unlock(C_Item.UseItemByName, ...) at load.
local function useItemById(id)
    if type(id) ~= "number" then return false end
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.UseItemByName) then return false end
    local fired = false
    pcall(function()
        P.UseItemByName(id, "")
        fired = true
    end)
    return fired
end

local function itemOnCooldown(id)
    local cd = C_Item and C_Item.GetItemCooldown
    if not cd then return false end
    local ok, start, duration = pcall(cd, id)
    if ok and type(start) == "number" and type(duration) == "number"
        and duration > 0 and (start + duration - now()) > 0 then
        return true
    end
    return false
end

local lastStoneAt = -1

-- A BAND, not a ceiling: the high thumb is the trigger, the low thumb a floor
-- below which the stone cannot out-heal what is hitting us.
local function useHealthstone()
    if not enabled("wla_use_healthstone") then return false end
    local hp = playerHp()
    if hp == nil then return false end
    if hp < number("wla_hs_min", 10) or hp > number("wla_hs_max", 40) then return false end
    local stone = scanBags().stone
    if not (stone and stone.id) then return false end
    if (now() - lastStoneAt) < 3 then return false end
    if itemOnCooldown(stone.id) then return false end
    if not useItemById(stone.id) then return false end
    lastStoneAt = now()
    invalidateBags()
    return true
end

-- A soulstone on OURSELVES, out of combat. In a group the stone belongs on a
-- healer (Method) and nothing here can target a friend by item, so this is
-- strictly the solo answer and ships off.
local lastSoulstoneAt = -1
local SOULSTONE_RECAST = 25 * 60

local function soulstoneBuffUp()
    local list = player.buffs
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        local e = list[i]
        local nm = type(e) == "table" and e.name
        if type(nm) == "string" and nm:find("Soulstone") then return true end
    end
    return false
end

local function useSoulstone()
    if not enabledOff("wla_soulstone_use") then return false end
    if soulstoneBuffUp() == true then return false end
    local soul = scanBags().soul
    if not (soul and soul.id) then return false end
    if lastSoulstoneAt > 0 and (now() - lastSoulstoneAt) < SOULSTONE_RECAST then return false end
    if itemOnCooldown(soul.id) then return false end
    if not useItemById(soul.id) then return false end
    lastSoulstoneAt = now()
    invalidateBags()
    return true
end

-- === THE FEET ==============================================================
--
-- A long cast (summon, stone) is cancelled by the next quest-engine step, so the
-- movement lock is asked to hold for it. The lock lapses by itself, and one
-- missing thing may hold the feet for STAND_EPISODE_MAX seconds at most (issue
-- 40: a hold taken for a cast that could never happen froze the character).
local STAND_EPISODE_MAX, STAND_BACKOFF, STAND_HOLD = 12, 45, 3
local standState = {}

local function standStillFor(slot, spell)
    local t = now()
    local st = standState[slot]
    if not st then st = {}; standState[slot] = st end
    if st.backoffUntil and t < st.backoffUntil then return "skip" end
    if not (spell:Known() and spell:Castable(player)) then st.since = nil; return "skip" end
    st.since = st.since or t
    if t - st.since > STAND_EPISODE_MAX then
        st.since, st.backoffUntil = nil, t + STAND_BACKOFF
        if AA.Log then
            AA.Log:Warn("Rotation", "%s has not been cast for %ds; not stopping for it again for %ds.",
                tostring(slot), STAND_EPISODE_MAX, STAND_BACKOFF)
        end
        return "skip"
    end
    if player.casting then return "wait" end
    if player.moving == true then
        if AA.movementLocked then return "wait" end
        if type(AA.controlMovement) == "function" then pcall(AA.controlMovement, STAND_HOLD) end
        return "wait"
    end
    return "cast"
end

-- === THE PET ===============================================================
--
-- AA.player.pet is the BOOLEAN false on this client, so the engine's own field
-- cannot be trusted; C.pet reads the client directly.
local function hasPet()
    return pet.exists and not pet.dead
end

local function petFamily()
    local family
    pcall(function() family = UnitCreatureFamily("pet") end)
    if AA.Unwrap then family = AA.Unwrap(family) end
    if type(family) ~= "string" then return nil end
    return family
end

-- Warlock pets get RANDOM names, so the TYPE (creature family) is the only
-- stable handle. enUS strings: a non-enUS client loses the gate (nil = a
-- question), it does not misfire.
local function petIsImp()
    local f = petFamily()
    if f == nil then return nil end
    return f == "Imp"
end

local function petIsSuccubus()
    local f = petFamily()
    if f == nil then return nil end
    return f == "Succubus" or f == "Incubus"
end

local function knownSpell(...)
    for i = 1, select("#", ...) do
        local sp = select(i, ...)
        if sp and sp:Known() then return sp end
    end
    return nil
end

-- Summon one demon with the feet held; true when the tick was used.
local summonSince, summonBackoffUntil
local SUMMON_EPISODE_MAX, SUMMON_BACKOFF = 15, 45

-- One missing pet is ONE episode. Called when a pet exists, so the clock never
-- carries over from a summon that already worked into the next one.
local function summonReset()
    summonSince = nil
end

local function summon(demon)
    if not demon then return false end
    local t = now()
    local can = demon:Known() and demon:Castable(player)
    if not can then summonSince = nil; return false end
    if summonBackoffUntil and t < summonBackoffUntil then return false end
    summonBackoffUntil = nil
    summonSince = summonSince or t
    if t - summonSince > SUMMON_EPISODE_MAX then
        summonBackoffUntil, summonSince = t + SUMMON_BACKOFF, nil
        if AA.Log then
            AA.Log:Warn("Rotation", "The pet summon has not worked for %ds; not holding still for it again for %ds.",
                SUMMON_EPISODE_MAX, SUMMON_BACKOFF)
        end
        return false
    end
    if not AA.movementLocked and type(AA.controlMovement) == "function" then
        pcall(AA.controlMovement, STAND_HOLD)
    end
    if player.casting then return true end
    if player.moving == true then return true end
    return demon:Cast(player) and true or false
end

-- Pet attack: an ACTION, and unmeasured on this client (the aa-classic bundle
-- refuses to ship it), so it ships OFF. protected.PetAttack is Unlock('PetAttack').
local petAttackAt, petAttackGuid = -100, nil

local function petAttack()
    if not enabledOff("wla_pet_attack") then return false end
    if not (hasPet() and haveFoe()) then return false end
    local tg = tgtGuid()
    if not tg then return false end
    if petAttackGuid == tg and (now() - petAttackAt) < 3 then return false end
    local pg
    pcall(function() pg = UnitGUID("pettarget") end)
    if AA.Unwrap then pg = AA.Unwrap(pg) end
    if type(pg) == "string" and pg == tg then return false end
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and type(P.PetAttack) == "function") then return false end
    local ok = pcall(P.PetAttack, "target")
    petAttackAt, petAttackGuid = now(), tg
    return ok
end

-- === LIFE TAP ==============================================================
--
-- TWO QUESTIONS, BOTH MUST HOLD. The health band says it is SAFE to pay health
-- (the high thumb also stops a full-health top-up loop out of combat); the mana
-- trigger says it is WORTH it. Method: only tap if you will use the mana -- with
-- less than a minute of fight left, end it on as little mana as possible.
local function lifeTapAllowed(inCombat)
    if not enabled("wla_lifetap") then return false end
    local hp = playerHp()
    if hp == nil or not manaReadable() then return false end
    if hp < number("wla_lt_min", 50) or hp > number("wla_lt_max", 95) then return false end
    if player.mana >= number("wla_lifetap_mana", 30) then return false end
    if inCombat then
        local t = ttdValue()
        if t ~= nil and t < number("wla_lifetap_ttd", 30) then return false end
    end
    return true
end

-- === CURSES ================================================================
--
-- ONE curse per target, so this is a dropdown, not a set of toggles. Banes are a
-- separate slot here -- Method runs an assigned Curse AND Bane of Agony/Doom
-- together -- which settles the question the aa-classic bundle left open.
local function chosenCurse()
    local want = setting("wla_curse", "elements")
    if want == "elements" then return S.curseElements end
    if want == "recklessness" then return S.curseReckless end
    if want == "weakness" then return S.curseWeakness end
    if want == "tongues" then return S.curseTongues end
    if want == "exhaustion" then return S.curseExhaustion end
    return nil
end

local function curseWanted(spell)
    if spell ~= chosenCurse() then return false end
    if not manaAtLeast(number("wla_curse_mana", 15)) then return false end
    if not worthDotting() then return false end
    return needs(spell)
end

-- === SURVIVAL, SHARED ======================================================
--
-- Off the global where possible, and above the damage on purpose: the stone is
-- instant and finite, Death Coil / Howl are long cooldowns, Drain Life is a
-- channel that only pays when the alternative is dying.
local function emergency()
    if useHealthstone() then return true end

    if enabledOff("wla_howl") and S.howlTerror:Known() then
        local hp = playerHp()
        local n = 0
        pcall(function() n = C.enemies:Count(10) or 0 end)
        -- Count can only UNDER-count (an enemy with no readable distance is not
        -- counted), so this can fail to fire but never fires at nothing.
        if hp and hp <= number("wla_howl_hp", 40) and n >= number("wla_howl_count", 2) then
            if S.howlTerror:Cast(player) then return true end
        end
    end

    -- Instant, fears for three seconds AND heals for the damage dealt.
    if enabled("wla_death_coil") and S.deathCoil:Known() and haveFoe() then
        local hp = playerHp()
        if hp and hp <= number("wla_death_coil_hp", 35) then
            if S.deathCoil:Cast(target) then return true end
        end
    end
    return false
end

-- The self-heal channel. Below the stone and the coil: if we are low enough to
-- want those, we are too low to stand channelling, but it is the only
-- repeatable heal and costs no shard and no health.
local function drainLifeNow()
    if not (enabled("wla_drain_life") and S.drainLife:Known() and haveFoe()) then return false end
    if player.channeling then return false end
    local hp = playerHp()
    if hp and hp <= number("wla_drain_life_hp", 40) then
        return S.drainLife:Cast(target) and true or false
    end
    return false
end

-- Fear is a crowd-control COST, not damage: gated on how many things are on us.
local function fearNow()
    if not (enabledOff("wla_fear") and S.fear:Known() and haveFoe()) then return false end
    if not needs(S.fear) then return false end
    local n = 0
    pcall(function() n = C.enemies:Count(10) or 0 end)
    if n >= number("wla_fear_adds", 2) then
        return S.fear:Cast(target) and true or false
    end
    return false
end

-- Pour OUR health into the pet: gated from both ends so it can never be how a
-- warlock and its pet die together. A channel, so it sits above the filler.
local function funnelNow()
    if not (enabledOff("wla_health_funnel") and hasPet() and S.healthFunnel:Known()) then return false end
    if player.channeling or player.casting then return false end
    local php, hp = pet.hp, playerHp()
    if type(php) == "number" and pet.hpMax > 0 and hp
        and php <= number("wla_funnel_pet_hp", 40)
        and hp >= number("wla_funnel_my_hp", 70) then
        return S.healthFunnel:Cast(player) and true or false
    end
    return false
end

local function wandNow()
    if not enabled("wla_wand") then return false end
    if not (S.shoot:Known() and wandEquipped()) then return false end
    if ownCastHeld() or player.channeling or player.casting then return false end
    -- Only under the mana floor: waiting out a GCD is not a reason to wand
    -- (aa-classic, "i feel like im wanding far too much").
    if not manaBelow(number("wla_wand_mana", 20)) then return false end
    -- Shoot is an AUTO-REPEAT: re-issuing it cancels and restarts it.
    if S.shoot:AutoRepeating() == true then return false end
    return S.shoot:Cast(target) and true or false
end

-- Out of combat, shared: armour, stones, Life Tap. `petPlan` and `buffs` are the
-- spec's own, run first because a missing demon outranks everything else.
local function prepare(petPlan, buffs)
    if petPlan and petPlan() then return true end

    if enabled("wla_demon_armor") and S.demonArmor:Known()
        and S.demonArmor:BuffMissing(player) then
        if S.demonArmor:Cast(player) then return true end
    end

    if buffs and buffs() then return true end

    -- IT SPENDS A SOUL SHARD: with none, IsSpellUsable is false. A stone is made
    -- only when we hold none, and only past the shards the user keeps.
    if enabled("wla_healthstone") and S.healthstone:Known() then
        if hasHealthstone() == false and shardsSpare() then
            local act = standStillFor("Create Healthstone", S.healthstone)
            if act == "wait" then return true end
            if act == "cast" and S.healthstone:Cast(player) then invalidateBags() return true end
        end
    end

    if enabledOff("wla_soulstone") and S.soulstone:Known() then
        if hasSoulstone() == false and shardsSpare() then
            local act = standStillFor("Create Soulstone", S.soulstone)
            if act == "wait" then return true end
            if act == "cast" and S.soulstone:Cast(player) then invalidateBags() return true end
        end
    end

    if useSoulstone() then return true end

    if lifeTapAllowed(false) then
        if S.lifeTap:Cast(player) then return true end
    end
    return false
end

-- ===========================================================================
-- AFFLICTION: THE PRIORITY LIST, AS CALLBACKS
-- ===========================================================================
--
-- Method (Roguery, patch 1.60.1, "Rotation & Playstyle"), verbatim order:
--
--     Apply your assigned curse
--     Use Nightfall procs for Shadow Bolt
--     Cast Amplify Curse
--     Cast Bane of Agony
--     Cast Corruption
--     Cast Siphon Life
--     Cast Immolate
--     Cast Shadow Bolt or Wrack as filler
--     Cast Life Tap when you are below 30% mana
--
-- Each line is a Spell:Callback under a LABEL, and the Init at the bottom
-- dispatches every label by name, in this order. Registered and dispatched are
-- 1:1 by construction (tools/test_forever_warlock.lua proves it).

-- === NIGHTFALL ==============================================================
--
-- THE PROC AURA IS NOT READABLE HERE. Vanilla's Shadow Trance (17941) is not in
-- aa/data/classic_beta/spell_data.lua under that name or id, so no aura id can be
-- named without inventing one. What CAN be read is the spell itself: with the
-- proc up the client reports Shadow Bolt's cast time as 0.
--
-- !! UNVERIFIED LIVE: whether C_Spell.GetSpellInfo(<Shadow Bolt>).castTime drops
-- to 0 under the Nightfall proc on this build. The answer is guarded two ways so
-- a wrong guess is INERT rather than harmful: the spell data must say Shadow
-- Bolt normally HAS a cast time (otherwise 0 proves nothing), and a nil/unreadable
-- cast time means "no proc". Worst case the proc is simply not consumed early.
local function instantShadowBolt()
    local sb = S.shadowBolt
    if not sb:Known() then return false end
    local ct = sb:CastTime()
    if type(ct) ~= "number" or ct > 0 then return false end
    local SD = AA.SpellData
    local id = sb:Id()
    if not (SD and type(SD.Get) == "function" and id) then return false end
    local ok, row = pcall(SD.Get, id)
    return ok and type(row) == "table" and type(row.c) == "number" and row.c > 0
end

-- === DEMONIC SACRIFICE (the Wrack build) ====================================
--
-- The Wrack build takes Demonic Sacrifice (one point). Method's text says
-- "sacrifice your Imp for 15% additional shadow damage" while its rotation page
-- says "summon the Succubus / Incubus" -- the two disagree. Classic's shadow
-- buff comes from sacrificing the SUCCUBUS, so that is the demon summoned first
-- here; the box is off for the Shadow Mastery / Ruin build, which keeps its pet.
--
-- ONCE ONLY, AND ONLY FROM NOTHING. A sacrifice destroys the pet, and summoning
-- a new one afterwards would be the very loop this guards against. So: it fires
-- only when the pet is a Succubus/Incubus and the flag is not already set, and
-- the flag survives until we die. A pet that exists at reload is left alone.
local sacrificed = false

-- Called from the tick while we are dead or a ghost: the sacrifice buff is gone.
local function afterDeath()
    sacrificed = false
end

local function petPlan()
    if not enabled("wla_summon_pet") then return false end
    if sacrificed then return false end
    if hasPet() then
        summonReset()
        if enabled("wla_sacrifice") and S.demonicSacrifice:Known()
            and petIsSuccubus() == true then
            if S.demonicSacrifice:Cast(player) then sacrificed = true return true end
        end
        return false
    end
    local want = setting("wla_pet", "succubus")
    local demon
    if want == "imp" then demon = S.summonImp
    else demon = knownSpell(S.summonSucc, S.summonIncubus, S.summonImp) end
    return summon(demon)
end

-- === THE CALLBACKS ==========================================================

-- 1. The assigned curse. One callback per curse spell: only the chosen one acts.
S.curseElements:Callback("curse", function(spell)
    if not curseWanted(spell) then return false end
    return castDot(spell)
end)
S.curseReckless:Callback("curse", function(spell)
    if not curseWanted(spell) then return false end
    return castDot(spell)
end)
S.curseWeakness:Callback("curse", function(spell)
    if not curseWanted(spell) then return false end
    return castDot(spell)
end)
S.curseTongues:Callback("curse", function(spell)
    if not curseWanted(spell) then return false end
    return castDot(spell)
end)
S.curseExhaustion:Callback("curse", function(spell)
    if not curseWanted(spell) then return false end
    return castDot(spell)
end)

-- 2. Nightfall: the instant Shadow Bolt is free damage, so it jumps the dots.
S.shadowBolt:Callback("nightfall", function(spell)
    if not enabled("wla_nightfall") then return false end
    if not instantShadowBolt() then return false end
    if not manaAtLeast(number("wla_mana_floor", 10)) then return false end
    return castHard(spell)
end)

-- 3. Amplify Curse: only worth its (off-global) cast when Bane of Agony is about
-- to be applied, because it amplifies the NEXT Bane/Curse of Agony or Doom.
S.amplifyCurse:Callback("amplify", function(spell)
    if not enabled("wla_amplify_curse") then return false end
    if not (S.baneAgony:Known() and enabled("wla_bane_agony")) then return false end
    if not (worthDotting() and needs(S.baneAgony)) then return false end
    if spell:Cooldown() > 0 then return false end
    return spell:Cast(player) and true or false
end)

-- 4. Bane of Agony: a RAMPING pure dot, so it is the one gated on time-to-die.
S.baneAgony:Callback("bane", function(spell)
    if not enabled("wla_bane_agony") then return false end
    if not (worthDotting() and needs(spell)) then return false end
    if not manaAtLeast(number("wla_mana_floor", 10)) then return false end
    return castDot(spell)
end)

-- 5. Corruption. Five points in Improved Corruption make it instant (Method), so
-- the cast-time-aware refresh in needs() collapses to the margin alone.
S.corruption:Callback("corruption", function(spell)
    if not enabled("wla_corruption") then return false end
    if not (worthDotting() and needs(spell)) then return false end
    if not manaAtLeast(number("wla_mana_floor", 10)) then return false end
    return castDot(spell)
end)

-- 6. Siphon Life: a pure dot that heals us for what it ticks (a talent here).
S.siphonLife:Callback("siphon", function(spell)
    if not enabled("wla_siphon_life") then return false end
    if not (worthDotting() and needs(spell)) then return false end
    if not manaAtLeast(number("wla_mana_floor", 10)) then return false end
    return castDot(spell)
end)

-- 7. Immolate: direct damage plus the dot, so no time-to-die gate.
S.immolate:Callback("immolate", function(spell)
    if not enabled("wla_immolate") then return false end
    if not (haveFoe() and needs(spell)) then return false end
    if not manaAtLeast(number("wla_mana_floor", 10)) then return false end
    return castDot(spell)
end)

-- 8. Mana: Life Tap below the trigger, health band and fight length permitting.
S.lifeTap:Callback("lifetap", function(spell)
    if not lifeTapAllowed(true) then return false end
    return spell:Cast(player) and true or false
end)

-- 9. Filler. Wrack (talent) when the user wants it and it is ready, else Shadow
-- Bolt. Wrack's cooldown is not in the client data, so a refusal from Cast just
-- falls through to Shadow Bolt on the same tick.
S.wrack:Callback("filler", function(spell)
    local f = setting("wla_filler", "auto")
    if f == "shadowbolt" then return false end
    if not (worthNuking() and manaAtLeast(number("wla_mana_floor", 10))) then return false end
    return castHard(spell)
end)

S.shadowBolt:Callback("filler", function(spell)
    local f = setting("wla_filler", "auto")
    if f == "wrack" and S.wrack:Known() then return false end
    if not (worthNuking() and manaAtLeast(number("wla_mana_floor", 10))) then return false end
    return castHard(spell)
end)

-- 10. Drain Life when we are hurt (Method: "Drain Life if your health ever gets low").
S.drainLife:Callback("survive", function(spell)
    return drainLifeNow()
end)

-- 11. Eureka!: three half-price damage spells on a two-minute cooldown.
S.eureka:Callback("cooldown", function(spell)
    if not enabled("wla_eureka") then return false end
    if not (haveFoe() and worthDotting()) then return false end
    return spell:Cast(player) and true or false
end)

-- 12. The wand, under the mana floor only.
S.shoot:Callback("wand", function(spell)
    return wandNow()
end)

-- OPEN ON A TARGET WE ARE CLOSING ON (issue 96; as mage/priest aa-forever and
-- warlock/leveling aa-classic): on Forever the quest engine never swings or casts
-- for a caster -- this rotation's out-of-combat open IS the pull. Without it the
-- tick only did upkeep out of combat, so the bot stood at ~25 yd and never
-- started a fight. A live hostile within OPEN_RANGE_YD skips the upkeep and falls
-- to the damage list. A distance that will not read (nil, or 999) is not "close".
local OPEN_RANGE_YD = 30
local function closingOnFoe()
    if not haveFoe() then return false end
    local d = target.distance
    if not (type(d) == "number" and d < 999) then
        local ok, d2 = pcall(function() return target.distanceTo(player) end)
        d = ok and d2 or nil
    end
    return type(d) == "number" and d < 999 and d <= OPEN_RANGE_YD
end

-- === THE TICK ================================================================

warlock:Init(function()
    if playerGone() then afterDeath() return end

    -- Out of combat: demon, armour, stones, Life Tap. Before the combat gate,
    -- never behind it (the aa-classic imp was once never summoned because the
    -- summon sat behind `not combat`).
    if not player.combat and not closingOnFoe() then
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a definite not-mounted lets upkeep through.
        if player.mounted ~= false then return end
        if prepare(petPlan, nil) then return end
        return
    end

    if emergency() then return end
    if not haveFoe() then return end

    -- Drain Life sits ABOVE the damage: when we are hurt enough to want it, no
    -- dot is worth the global.
    if S.drainLife:RunCallbacks("survive") then return end

    if serialHeld() then return end

    if petAttack() then return end
    if funnelNow() then return end
    if fearNow() then return end

    if S.eureka:RunCallbacks("cooldown") then return end

    if S.curseElements:RunCallbacks("curse") then return end
    if S.curseReckless:RunCallbacks("curse") then return end
    if S.curseWeakness:RunCallbacks("curse") then return end
    if S.curseTongues:RunCallbacks("curse") then return end
    if S.curseExhaustion:RunCallbacks("curse") then return end

    if S.shadowBolt:RunCallbacks("nightfall") then return end
    if S.amplifyCurse:RunCallbacks("amplify") then return end
    if S.baneAgony:RunCallbacks("bane") then return end
    if S.corruption:RunCallbacks("corruption") then return end
    if S.siphonLife:RunCallbacks("siphon") then return end
    if S.immolate:RunCallbacks("immolate") then return end
    if S.lifeTap:RunCallbacks("lifetap") then return end
    if S.wrack:RunCallbacks("filler") then return end
    if S.shadowBolt:RunCallbacks("filler") then return end
    S.shoot:RunCallbacks("wand")
end)

return warlock
