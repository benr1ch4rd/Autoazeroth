-- Hunter Levelling (Classic) -- actor.lua
--
-- A LEVELLING rotation, not a raid one. A Classic hunter levels by letting the
-- pet hold the mob while Auto Shot does most of the work, so this rotation is
-- mostly about keeping the pet alive and not standing in melee.
--
-- Written against AA.Classic (aa/classic/framework.lua). See
-- MD/classic_beta/client-api.md for why: aura reads are REFUSED for the whole
-- of combat on this client, spell ids are RANKS, and UnitHealth is a SECRET
-- number that throws on arithmetic.
--
-- === THE ORDER ==========================================================
--
--   always          engage whatever is attacking me or my party
--   out of combat   revive pet -> call pet -> aspect -> top the pet up
--   in combat       Mend Pet -> aspect (travel swapped it) -> Hunter's Mark
--                   -> escape trap -> [melee: Wing Clip -> Counterattack ->
--                      Carve -> Flanking Strike -> Mongoose Bite -> Raptor]
--                   -> Concussive Shot -> Summon Hawk -> Multi-Shot -> sting
--                   -> Chimera Shot -> Kill Command -> Rapid Fire
--                   -> Arcane Shot -> Auto Shot
--
-- THE WOWHEAD LEVEL-20 GUIDE (Forever, Docoda, updated 2026-09-26) asks for
-- Hunter's Mark "if you have the time", Serpent Sting kept up, Summon Hawk on
-- cooldown, Multi-Shot on packs and Arcane Shot on cooldown. All of that is
-- here. Its first-priority AIMED SHOT is NOT, because there is no "Aimed Shot"
-- in this client's own spell data at all -- spells.lua says so at length. The
-- rest of the list goes well past a level-20 overview on purpose: an overview
-- is not a levelling kit.
--
-- === THE BIG GAP, STATED PLAINLY ========================================
--
-- AA.Classic has no PetAttack / stance / Feed Pet bindings, so those live in
-- AA.HunterPetCare (aa/systems/hunter_pet_care.lua, 2026-11-08), which this
-- file calls: stance + feeding + Beast Training out of combat, PetAttack in
-- combat, each behind a switch on the Pet tab. The framework itself still only
-- READS pet state (pet.exists, pet.dead, pet.hp).
--
-- === WHAT ELSE THIS DELIBERATELY DOES NOT DO ============================
--
--   * No taming (aa/systems/hunter_pet.lua's petlearn arm and the quest
--     chain own it).
--   * No distance management HERE. A hunter has a minimum range and a dead zone,
--     and nothing in this file moves the character -- the step back out of the
--     dead zone (to 14 yd, from inside 10) is aa/systems/kiting.lua's, asked of
--     the quest engine's melee-spot road, and the engine's stand-off range for a
--     hunter is raised there too. "Back away to keep shooting" (hunter_backpedal)
--     is published to that module each tick (Kiting:SetBackoff): a mob on us
--     inside the minimum distance gets a short bounded step away, even a
--     full-speed one. The Shots tab's melee settings are about what to do while
--     you are stuck in the dead zone (a mob too quick to out-walk).
--   * Only ONE trap, and only as an escape. Pull traps need a pull model.
--
-- Stating these is the point: an empty branch is easy to mistake for a bug.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Hunter levelling cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Hunter levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target, pet = C.player, C.target, C.pet

-- Spec is a STUB on Classic: 1.60 has no specialisations at all.
local CLASSIC_SPEC = 1

local hunter = C.Actor:New({ spec = CLASSIC_SPEC, class = "hunter" })

-- === SETTINGS ==========================================================
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read captures the
-- default for the life of the session and the user's control then silently does
-- nothing -- the exact defect the warlock bundle documents at length.
--
-- Same dialect as the mage and warlock bundles: the typed helpers below rather
-- than dotted reads. A number is NEVER used raw -- number() tonumbers it before
-- anything compares it, because a settings value can arrive as a string from
-- the saved profile and `"60" <= 60` throws.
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
-- ...and its opposite, for the two controls that ship OFF (the travel aspect
-- and the escape trap). Same reasoning in reverse: absent must mean the SHIPPED
-- default, not true. KEEP THESE IN STEP WITH gui.lua -- the default lives in
-- two places, the declaration the panel paints and the fallback read when no
-- settings table was ever built, and a rotation that behaves differently from
-- the box the user is looking at is the worst of both.
local function enabledOff(key)
    return setting(key, false) and true or false
end

local DOT_REFRESH = 1.5

-- === "CANNOT TELL" MUST NEVER MEAN "NOT THERE" =========================
--
-- unit.debuff(id) answers TRUE when the read is unknown; debuffRemains answers
-- 0. Presence is asked with the SAFE one and the timer consulted only after --
-- the reverse turns "unknown" into a re-cast every tick, which is what made a
-- Warlock spam Immolate and starve everything below it.
local UNKNOWN_DURATION = 900

-- AND THE PRESENCE TEST IS ACROSS THE WHOLE RANK CHAIN, ON THE TARGET.
--
-- This read `target.debuff(spell:Id())` -- Id() is the ONE rank THIS character
-- casts -- and that is the same defect as the mage's Arcane Intellect, on the
-- debuff side. BOTH SELECTABLE STINGS ARE RANK-GRADED on this build
-- (aa/data/classic_beta/class_spells.lua:426: Serpent Sting 425728@0, 1978@4,
-- 13549@10 ... 25295@60 -- eighteen ids; Viper Sting 3034@36, 14279@46,
-- 14280@56), so levelling beside a higher hunter running the same sting put an
-- aura on the mob that this check never asked about. It read missing, the server
-- refused the downgrade, Spell:Cast still returned true (it only pcalls
-- CastSpellByID and never learns the server refused) and the sting branch
-- RETURNED at the ranged list -- starving Chimera Shot, Kill Command, Rapid
-- Fire, Arcane Shot and Auto Shot for the whole fight. Reported 2026-09-27.
--
-- THE SHAPE IS THE DRUID BUNDLE'S, VERBATIM, and deliberately so: BuffRemains
-- answers nil for "no rank of this is present anywhere" (BuffPresent walks
-- RankIds and anyFrom counts an unreadable read as PRESENT, so nil really does
-- mean absent) and 0 for "up, but with no clock we could read" -- which keeps the
-- old rule that unknown must never become a re-cast.
local function dotNeeded(spell)
    if not spell then return false end
    local id = spell:Id()
    if not id then return false end

    if spell.BuffRemains then
        local left = spell:BuffRemains(target)
        if left == nil then return true end          -- confirmed absent
        if type(left) ~= "number" then return false end
        if left <= 0 then return false end           -- present, no clock
        if left >= UNKNOWN_DURATION then return false end
        return left < DOT_REFRESH
    end

    -- NO RANK-AWARE AURA IN THE FRAMEWORK: fall back to the narrow read rather
    -- than to no dot at all. auraMissing below warns once when this happens.
    if not target.debuff(id) then return true end

    local left = target.debuffRemains(id)
    if left <= 0 then return false end
    if left >= UNKNOWN_DURATION then return false end
    return left < DOT_REFRESH
end

-- COUNTS EVERY RANK, not just the one we would cast, ON WHICHEVER UNIT.
--
-- This used to be `player.buff(spell:Id())`, and Id() is the ONE rank this
-- character casts. Reported 2026-09-27 on the MAGE bundle, and every classic
-- bundle had the same narrow check: a tester's mage span Arcane Intellect for
-- ever because another mage had cast a HIGHER RANK on him. The aura present was
-- not the id being checked, so the check said missing; the cast could not replace
-- a stronger buff, so nothing ever changed. Any ranked self-buff can do this --
-- a stranger's Battle Shout, Fortitude or Aspect is the same shape.
--
-- THE DEBUFF SIDE HAS THE SAME BUG, and this bundle shipped with it. The old
-- debuffMissing asked `target.debuff(spell:Id())` and defended the narrowness on
-- the grounds that "ours replaces it" -- true for a same-or-lower rank on the
-- mob, FALSE for a higher one. Hunter's Mark is rank-graded on this build
-- (1130@6, 14323@22, 14324@40, 14325@58) and so is Wing Clip (2974@12, 14267@38,
-- 14268@60): level with a higher hunter, and the Mark present on the mob is an id
-- the narrow check never asks about. It reads missing, the server refuses the
-- downgrade, Spell:Cast still returns true (it only pcalls CastSpellByID and
-- never learns the server refused) and the branch RETURNS -- so Hunter's Mark is
-- re-cast every tick and nothing below it in the list ever runs. Same shape as
-- the mage, on the target instead of the player.
--
-- Spell:BuffMissing takes a UNIT (framework tokenOf accepts any unit or token),
-- walks the whole rank chain, and keeps the "unknown means leave it alone" rule
-- -- and remains() is the same read for a buff and a debuff (framework:582-604),
-- so one helper serves both sides. `extra` names other spells that occupy the
-- SAME SLOT and therefore also satisfy the aura.
--
-- FAIL LOUD, NOT DARK. `return false` means "the aura is not missing", so if the
-- method is absent every branch that uses this silently stops firing: no aspect,
-- no Mark, no Wing Clip, no log line, and a settings page whose boxes do nothing.
-- Spell:BuffMissing landed in aa/classic/framework.lua on 2026-09-27 and this
-- bundle REQUIRES it -- so say so once rather than going quiet.
local warnedNoRankAura = false
local function auraMissing(spell, unit, extra)
    if not spell then return false end
    if not spell.BuffMissing then
        if not warnedNoRankAura then
            warnedNoRankAura = true
            if AA.Log then
                AA.Log:Error("Rotation", "Hunter levelling: aa/classic/framework.lua has no "
                    .. "Spell:BuffMissing, so aspects, Hunter's Mark, Wing Clip "
                    .. "and Concussive Shot are disabled. The rank-aware aura "
                    .. "family must ship with this bundle.")
            end
        end
        return false
    end
    return spell:BuffMissing(unit or player, extra)
end

local function buffMissing(spell, extra)
    return auraMissing(spell, player, extra)
end

-- A debuff we apply ONCE per fight and never refresh: Hunter's Mark, Wing Clip,
-- Concussive Shot. Rank-aware for the reason above; "unknown counts as present"
-- is what stops an unreadable aura costing a global every tick.
local function debuffMissing(spell)
    return auraMissing(spell, target)
end

local function meleeRange()
    return number("hunter_melee_range", 8)
end

-- A melee swing lands inside this (client melee 5 yd); no ranged attack fires
-- inside it. The dead zone proper is 8 yd and is left to the client's own range
-- refusal, because the 8 is a spell-info figure whose scale is not the object
-- manager's surface distance.
local MELEE_REACH_YD = 5

-- === A CASTER IS NOT MELEED AT 5-8 YD (live 2026-11-09) =================
--
-- Idont fought a Voidwalker Minion and a Burning Blade Apprentice from 7 yd and the log
-- showed eleven "cast Raptor Strike" in a row: the melee branch below covers everything
-- inside hunter_melee_range (8), Raptor Strike reaches ~5, the casters never closed,
-- and the branch RETURNED on every "cast" -- so nothing ranged was ever tried and the
-- backpedal (kiting.lua) was starved of a clear tick. A caster-type target (a name that
-- reads as one, or one that is casting / channeling right now) farther than melee reach
-- is a RANGED fight: the pet is the melee body (PetAttack above), we stay out of the
-- melee block and let the shots run while kiting backs us out of the dead zone. At
-- <= 5 yd melee is still fine. Unreadable name / cast state = not a caster (a question
-- is not a yes), so every other mob keeps the old behaviour.
local CASTER_WORDS = { "apprentice", "warlock", "shaman", "acolyte", "voidwalker", "imp",
    "sorcerer", "sorceress", "conjurer", "invoker", "summoner", "mage", "necromancer",
    "witch", "enchantress" }
local function casterName(name)
    if type(name) ~= "string" or name == "" then return false end
    local l = " " .. name:lower() .. " "
    for i = 1, #CASTER_WORDS do
        if l:find("%f[%a]" .. CASTER_WORDS[i] .. "%f[%A]") then return true end
    end
    return false
end
local casterSaid, casterMeleeSaid
local markedAt = {}   -- guid -> time Hunter's Mark was last cast on it
-- THE DEAD ZONE (measured live 2026-11-09 with C_Spell.GetSpellInfo): Raptor Strike / Wing Clip
-- reach ~5 yd (minRange 0, maxRange 0), Auto / Arcane / stings / Concussive need 8+ (minRange 8).
-- Between them NOTHING is a valid attack, and a cast there "succeeds" and does nothing, so no
-- melee ability is cast beyond 5 yd and no shot inside 8.2; Kiting:_deadZoneTick walks us out
-- of the band instead (back to 8.6 yd, or in to melee).
local DEAD_ZONE_MAX_YD = 8.2
-- Is the target in reach for a melee ability? The spell own range answer when it gives a
-- definite false blocks; nil (unknown) falls back to the distance test the caller did.
local function meleeSpellOk()
    local ok, v = pcall(function()
        local CS = C_Spell
        local sp = S and S.raptorStrike
        if not (CS and CS.IsSpellInRange and sp) then return nil end
        return CS.IsSpellInRange(sp:Id(), "target")
    end)
    return not (ok and v == false)
end
-- Does the kite actually have a step for us right now? (Kiting:WillStep: a step walking, or a
-- "step" decision whose spot search has not just been refused.) Not knowing = no: melee.
local function kiteWillStep()
    local Kt = AA.Kiting or (AA.Engine and AA.Engine.Kiting)
    if not (Kt and Kt.WillStep) then return false end
    local ok, v = pcall(Kt.WillStep, Kt)
    return ok and v == true
end
local function rangedFoe()
    local name, casting
    pcall(function() name = target.name end)
    pcall(function() casting = (target.casting or target.channeling) and true or false end)
    return casting == true or casterName(name), name
end

-- Mana kept back FOR MEND PET. Everything that costs mana asks this first, so
-- the pet's heal is never the thing that cannot be afforded.
--
-- FAILS OPEN ON AN UNREADABLE BAR. Unit.power launders a refused read to 0
-- (framework:462-466: `if max <= 0 then return 0 end`), NOT to nil -- so a raw
-- `player.mana >= floor` reads "cannot tell" as 0% and switches off the stings,
-- Multi-Shot, Arcane Shot, Concussive Shot, Chimera Shot and Mend Pet in one go,
-- leaving a rotation that looks turned off with nothing on screen to say why.
-- The client refuses an unaffordable cast for free; a guess that disables half
-- the list costs the whole session. Same rule the trap's hp read follows below.
local function haveMana()
    local m = player.mana
    if type(m) ~= "number" or player.powerMax <= 0 then return true end
    return m >= number("hunter_mana_floor", 20)
end

-- THE ASPECT WE WANT UP, not five competing toggles.
--
-- Aspects REPLACE each other -- one buff slot for the whole family -- so the
-- dropdown in gui.lua picks a PREFERENCE and this resolves it against what is
-- actually trained, falling back down the chain rather than leaving you with no
-- aspect at all. Hawk is the damage aspect from 10; Monkey is the level 4
-- stopgap and a deliberate survival choice after that; Viper is a rune and
-- trades damage for mana.
--
-- NO `extra` LIST WHEN THIS IS CHECKED. Every other same-slot case in this
-- project (Arcane Brilliance over Intellect) is a buff that SATISFIES the one we
-- want. An aspect does not: Monkey being up is exactly the state Hawk needs to
-- replace, and passing the family as `extra` would mean never swapping.
local travelMovedAt = -100   -- GetTime() of the last tick the character was moving

local function aspectSpell()
    local want = setting("hunter_aspect", "auto")
    if want == "viper" and S.aspectViper:Known() then return S.aspectViper end
    if want == "monkey" and S.aspectMonkey:Known() then return S.aspectMonkey end
    if want == "hawk" and S.aspectHawk:Known() then return S.aspectHawk end
    if S.aspectHawk:Known() then return S.aspectHawk end
    if S.aspectMonkey:Known() then return S.aspectMonkey end
    return nil
end

-- ONE STING PER TARGET, so this is a choice too. A pick that is not trained yet
-- falls back to Serpent rather than casting nothing.
local function stingSpell()
    local want = setting("hunter_sting", "serpent")
    if want == "none" then return nil end
    if want == "scorpid" and S.scorpidSting:Known() then return S.scorpidSting end
    if want == "viper" and S.viperSting:Known() then return S.viperSting end
    if S.serpentSting:Known() then return S.serpentSting end
    return nil
end

-- Is this target going to live long enough to be worth the mana?
--
-- A dot on something that dies in four seconds is mana spent on ticks that never
-- happen. UNREADABLE HEALTH FAILS OPEN: Unit.hp answers 0 when the max cannot be
-- read, and reading that as "nearly dead" would silently disable the sting for
-- the whole session. A nil is a question.
local function worthStinging()
    local hp = target.hp
    if type(hp) ~= "number" or hp <= 0 then return true end
    return hp >= number("hunter_sting_min_hp", 40)
end

local function hasPet()
    return pet.exists and not pet.dead
end

-- === PET CARE (aa/systems/hunter_pet_care.lua) ============================
--
-- Rotations can be published separately from the engine, so the module may be
-- missing: then the older inline rules below apply and nothing is fed or
-- trained. Revive before call, never mounted, never in combat; Mend Pet only on
-- a DEFINITE health read; feeding, Beast Training, the stance and PetAttack are
-- the module's (all read at call time -- the three switches are on the Pet tab).
local function petCare()
    return AA.HunterPetCare or (AA.Engine and AA.Engine.HunterPetCare)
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

-- "revive" | "call" | nil
-- A DEAD pet reads exactly like no pet on this client (measured 2026-11-10: UnitExists(pet)
-- false, UnitIsDead false, no pet UI), so Call Pet went out for ever and did nothing. When the
-- pet is gone: revive first if we saw it alive (it just died), else call; if that cast did not
-- bring a pet back, the OTHER spell goes next. A live pet resets all of it.
local lostTry, seenAlive = 0, false
local function noteLifeCast() lostTry = lostTry + 1 end

local function lifePetState()
    local st = petStateNow()
    if st == "alive" then
        lostTry, seenAlive = 0, true
    elseif st == "none" then
        local reviveTurn = ((lostTry % 2) == 0) == seenAlive
        if reviveTurn and enabled("hunter_pet_revive") then return "dead" end
    end
    return st
end

local function resurrectAction()
    local f = {
        keep = enabled("hunter_pet_keepalive"), revive = enabled("hunter_pet_revive"),
        summon = enabled("hunter_pet_summon"), petState = lifePetState(),
        mounted = playerMounted(), playerDead = false, combat = false,
    }
    local H = petCare()
    if H and H.Resurrect then return H.Resurrect(f) end
    if not f.keep or f.mounted then return nil end
    if f.petState == "dead" and f.revive then return "revive" end
    if f.petState == "none" and f.summon and S.callPet:Known() then return "call" end
    return nil
end

-- PET LIFE DIAGNOSTICS (2026-11-10). A hunter sometimes Calls a pet that is dead
-- (it should Revive); on a live check a fight-killed pet read exists+dead and was
-- revived correctly, so the bad case is a state we have not seen. This logs what
-- the actor read, what HunterPetCare reads on its own, and the decision, and
-- changes NOTHING about which spell goes out. Every read is pcall'd and printed as
-- "true" / "false" / "?" only: a SECRET or nil is a question, never a "false".
local function readBool(read)
    local ok, s = pcall(function()
        local v = read()
        if v == true then return "true" end
        if v == false then return "false" end
        return "?"
    end)
    return ok and s or "?"
end

local lifeLogKey, lifeLogAt, lifeCallAt = nil, nil, nil
local function logPetLife(action, mounted)
    if not AA.Log then return end
    local now = (GetTime and GetTime()) or 0
    local ex = readBool(function() return pet.exists end)
    local dead = readBool(function() return pet.dead end)
    local mine = petStateNow()
    local sys = "?"
    pcall(function()
        local H = petCare()
        local st = H and H.PetState and H.PetState()
        sys = (st == nil) and "?" or tostring(st)
    end)
    local key = tostring(mine) .. "/" .. tostring(action)
    if AA.Log.Debug and (key ~= lifeLogKey or (action and lifeLogAt and now - lifeLogAt >= 30)) then
        lifeLogKey, lifeLogAt = key, now
        pcall(AA.Log.Debug, AA.Log, "Rotation",
            "pet life: state=%s (exists=%s dead=%s) system=%s action=%s mounted=%s combat=%s",
            tostring(mine), ex, dead, sys, tostring(action), tostring(mounted == true),
            readBool(function() return player.combat end))
    end
    if action == "call" and AA.Log.Info and (not lifeCallAt or now - lifeCallAt >= 30) then
        lifeCallAt = now
        local g = getfenv(1)
        pcall(AA.Log.Info, AA.Log, "Rotation",
            "pet life: CALL chosen: UnitExists(pet)=%s UnitIsDead(pet)=%s PetHasActionBar=%s HasPetUI=%s",
            readBool(function() return g.UnitExists("pet") end),
            readBool(function() return g.UnitIsDead("pet") end),
            readBool(function() return g.PetHasActionBar() end),
            readBool(function() return g.HasPetUI() end))
    end
end

-- Is Mend Pet wanted at `threshold` percent? Unreadable pet health = no.
local function mendWanted(threshold)
    local php = pet.hp
    local f = {
        keep = enabled("hunter_pet_keepalive"), mend = enabled("hunter_mend_pet"),
        petState = petStateNow(), hp = type(php) == "number" and php or nil,
        hpMax = pet.hpMax, threshold = threshold, haveMana = haveMana(),
    }
    local H = petCare()
    if H and H.NeedsMend then return H.NeedsMend(f) end
    return f.keep and f.mend and hasPet() and type(php) == "number" and pet.hpMax > 0
        and php <= threshold and f.haveMana
end

-- How many hostiles are within the pack-count radius (Multi-Shot, Carve)?
local function addsNear()
    local ok, n = pcall(function() return C.enemies:Count(number("hunter_aoe_range", 15)) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- How many are actually ON TOP OF US (the escape trap, and Carve's own count)?
local function addsInMelee()
    local ok, n = pcall(function() return C.enemies:Count(meleeRange()) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- === WHO IS ATTACKING US ===============================================
--
-- Same shape as the mage and warlock bundles: nameplates are the only source of
-- a unit TOKEN for an arbitrary nearby mob on this client (object-manager
-- entries carry no token, and ObjectTarget does not exist here). The plate field
-- is `unitToken` on 1.60, not retail's `namePlateUnitToken`; both are read.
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
    if not enabled("hunter_engage_party") then return out end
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
    if not enabled("hunter_face_when_attacked") then return nil end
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

local function noteTargetChange()
    local cur = (target.exists and target.guid) or nil
    if prevGuid and not cur and not prevDead then
        manualClearAt = (GetTime and GetTime()) or 0
    end
    prevGuid = cur
    prevDead = (target.exists and target.dead) or false
end

local function engageSuppressed()
    local secs = number("hunter_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off
-- when the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = { ["Concussive Shot"] = "hunter_conc_shot", ["Wing Clip"] = "hunter_wing_clip" }
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

-- OPEN ON A TARGET WE ARE CLOSING ON (the warlock and mage fix of issues 16 and
-- 18, the same gap here). Out of combat this tick only did its housekeeping and
-- RETURNED, so a hunter never fired at the mob it was walking up to: Auto Shot,
-- Serpent Sting and Hunter's Mark all waited for the mob to attack first. A live
-- hostile within OPEN_RANGE_YD skips the housekeeping and falls to the damage
-- list. 30 yd, not the casters' 20: Auto Shot reaches 35 with a bow or gun, and
-- the pull is the whole point of the class. A distance that will not read (nil,
-- or 999) is not "close": the housekeeping runs as before.
local OPEN_RANGE_YD = 30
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

-- === A PACK IS PULLED FROM RANGE, NOT FROM THE EDGE OF ITS RING (2026-11-22) ===
--
-- Hunt (dwarf L9, no pet yet) died six times in forty minutes in the Grizzled Den to
-- wendigo packs. With company round a mob the quest engine made the MELEE pull: "pull:
-- walking to the edge of Wendigo's aggro range (it has company)", creep in until it
-- notices, drag it back -- and the pack noticed too. PullControl's ranged pull (walk to a
-- spot within shot range outside every OTHER mob's ring, stop, and open with Auto Shot /
-- Serpent Sting / Arcane Shot from there; aa/systems/quest_engine.lua _rangedPull) is a
-- box a bundle hands over, and only the warrior and rogue bundles did. This one does now:
-- hunter_pull_ranged, ships ON (a hunter's pull IS the shot). A reader, not a value: the
-- engine asks between fights, when this actor may not be ticking. Handed over at load
-- and from the tick (PullControl can land on the engine table after this file).
local function pullRangedOn()
    return enabled("hunter_pull_ranged")
end
local function publishPullRanged()
    local PC = AA.PullControl or (AA.Engine and AA.Engine.PullControl)
    if PC and PC.RotationPullRanged then
        pcall(PC.RotationPullRanged, PC, "HUNTER", pullRangedOn)
    end
end
publishPullRanged()

-- === TRUESHOT AURA (2026-11-23, tester request) ===========================
-- A talent, so spells.lua binds it by fixed ids (ns.trueshotRanks); the first one
-- the spellbook confirms is the one cast, and an untalented character knows none.
-- 60 s between tries: should the aura's id ever read differently from the spell's,
-- a "missing" that never clears costs one global a minute, not one a tick.
local trueshotTriedAt = -100
local function trueshotSpell()
    local list = ns.trueshotRanks
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        local sp = list[i]
        if sp and sp.Known and sp:Known() then return sp end
    end
    return nil
end

-- === FEIGN DEATH: HAND THE MOB TO THE PET (2026-11-23, tester request) =====
--
-- With a mob on us, health at or under hunter_feign_hp and the pet alive and
-- fighting, Feign Death drops our threat so the pet takes the mob. FD drops the
-- COMBAT FLAG too, which the rest of the bot reads as "fight won" (loot, rest,
-- next pull, StartAttack -- and any action stands us up). So the hold is
-- published on the host first (C.Feign = AA.Feign, aa/classic/framework.lua):
-- looting, rest, defend, PvE targeting, no-pull and the quest engine stand down
-- while it is set, and Classic.Fleeing() refuses casts at other units, facing
-- and StartAttack. It expires by itself (max hold + 1 s) if this stops ticking.
--
-- While down: the pet is kept on the mob (PetAttack, Growl; a TargetUnit does
-- not stand us up). Over when the mob reads as on the PET and not on us (stand
-- up: the normal list's next shot does it), when it is still on US after
-- FEIGN_RESIST_SECS (resisted: the normal list carries on), when the pet is gone,
-- or at the max hold. One try per FEIGN_RETRY_SECS (the cooldown, which may not
-- read: an unreadable cooldown is 0 to Spell:Cooldown, so this is our own clock).
local FEIGN_RETRY_SECS  = 30
local FEIGN_SETTLE_SECS = 0.5
local FEIGN_RESIST_SECS = 1.2
local feignDown          -- { at, maxT } while we lie there
local feignTriedAt = -100

local function feignApi()
    local Fg = C.Feign
    if type(Fg) == "table" and type(Fg.Set) == "function" and type(Fg.Clear) == "function"
            and type(Fg.Active) == "function" then
        return Fg
    end
    return nil
end

local function feignLog(fmt, ...)
    if AA.Log and AA.Log.Info then pcall(AA.Log.Info, AA.Log, "Rotation", fmt, ...) end
end

-- true = a mob reads as targeting the pet, false = none does, nil = cannot tell.
local function mobOnPet()
    local on = false
    pcall(function()
        on = (UnitExists("targettarget") and UnitIsUnit("targettarget", "pet")) and true or false
    end)
    if on then return true end
    if not platesReadable() then return nil end
    local plates = plateTokens()
    for i = 1, #plates do
        local t = plates[i]
        local hit = false
        pcall(function()
            hit = (UnitCanAttack("player", t) and not UnitIsDead(t)
                and UnitIsUnit(t .. "target", "pet")) and true or false
        end)
        if hit then return true end
    end
    return false
end

-- Keep the pet on the mob while we are down. No cast of ours: that stands us up.
local function feignKeepPet()
    local H = petCare()
    if not (target.exists and target.enemy and not target.dead) then
        local fight = false
        pcall(function()
            fight = UnitExists("pettarget") and UnitCanAttack("player", "pettarget")
                and not UnitIsDead("pettarget") and true or false
        end)
        if fight then targetUnit("pettarget") end
        return
    end
    if H and H.CombatTick then
        pcall(H.CombatTick, H, { attack = true, mode = setting("hunter_pet_attack_mode", "send"),
            growl = enabled("hunter_pet_growl"), targetOk = true })
    end
end

local function feignEnd(why)
    local d = feignDown
    feignDown = nil
    local Fg = feignApi()
    if Fg then pcall(Fg.Clear, Fg, why) end
    feignLog("feign death: over after %.1fs, %s", ((GetTime and GetTime()) or 0) - ((d and d.at) or 0), tostring(why))
end

-- true while the feign owns this tick.
local function feignTick()
    local now = (GetTime and GetTime()) or 0
    if feignDown then
        if not feignApi() then feignDown = nil; return false end
        if not hasPet() then feignEnd("the pet is gone: fighting on"); return false end
        local el = now - feignDown.at
        if el < FEIGN_SETTLE_SECS then feignKeepPet(); return true end
        local onMe = beingAttacked()            -- true / false / nil (cannot tell)
        if onMe == true and el >= FEIGN_RESIST_SECS then
            feignEnd("resisted (still on us): normal rotation")
            return false
        end
        if onMe ~= true and mobOnPet() == true then
            feignEnd("the mob is on the pet: standing up to shoot")
            return false
        end
        if el >= feignDown.maxT then
            feignEnd(("held %.0fs without the mob turning to the pet"):format(feignDown.maxT))
            return false
        end
        feignKeepPet()
        return true
    end

    if not enabledOff("hunter_feign_death") then return false end
    if not player.combat or player.casting or player.channeling then return false end
    if (now - feignTriedAt) < FEIGN_RETRY_SECS then return false end
    if not hasPet() or not S.feignDeath:Known() then return false end
    local Fg = feignApi()
    if not Fg then return false end                 -- an engine with no hold: never feign
    if C.Fleeing and C.Fleeing() then return false end   -- a retreat / hold-fire / hold already runs
    local hp = player.hp
    if not (type(hp) == "number" and player.hpMax > 0) then return false end   -- unreadable is 0, not low
    if hp > number("hunter_feign_hp", 50) then return false end
    if beingAttacked() ~= true then return false end
    local petFighting = false
    pcall(function() petFighting = UnitAffectingCombat("pet") and true or false end)
    if not petFighting then return false end
    -- Not in an escort, when the engine can say (the escorted NPC would be left).
    local QE = AA.QuestEngine or (AA.Engine and AA.Engine.QuestEngine)
    if QE and QE.EscortKeep then
        local okE, keep = pcall(QE.EscortKeep, "feign death")
        if okE and keep == true then return false end
    end
    local maxT = number("hunter_feign_max_hold", 6)
    if maxT < 2 then maxT = 2 elseif maxT > 10 then maxT = 10 end
    feignTriedAt = now
    -- The hold goes up BEFORE the cast, so nothing in between reads "combat over".
    pcall(Fg.Set, Fg, maxT + 1, "hunter feign death: handing the mob to the pet")
    if S.feignDeath:Cast(player, "feign death: hand the mob to the pet") then
        feignDown = { at = now, maxT = maxT }
        feignLog("feign death at %d%% health with a mob on us: waiting up to %ds for it to turn to the pet",
            math.floor(hp), maxT)
        return true
    end
    pcall(Fg.Clear, Fg, "cast refused")
    return false
end

local tickBody
local combatSince, antiIdleSaid
-- === NEVER IDLE IN A FIGHT (2026-11-09) =================================
-- In combat, a live attackable target within 12 yd, nothing of ours landed for 1.5 s, no
-- retreat / hold, no step walking: cast the best attack there is (Raptor Strike / Wing Clip
-- in melee reach, Arcane Shot from 8 yd, else start the auto attack) and say once why the
-- normal path did nothing. Every cast here is refused for free when out of range.
local function antiIdle()
    if not player.combat then combatSince = nil; antiIdleSaid = nil; return end
    local t = (GetTime and GetTime()) or 0
    combatSince = combatSince or t
    if not (target.exists and target.enemy) or target.dead then return end
    if player.casting or player.channeling then return end
    local d = target.distance
    if type(d) ~= "number" or d > 12 then return end
    local ref = combatSince
    local lc
    pcall(function() lc = player.lastCastAt end)
    if type(lc) == "number" and lc > ref then ref = lc end
    -- ...and any cast the framework issued (the body's own, this tick included).
    local fc = C._lastCast
    if type(fc) == "table" and type(fc.at) == "number" and fc.at > ref then ref = fc.at end
    if (t - ref) < 1.5 then return end
    if AA.combatHold then return end
    if C.Fleeing and C.Fleeing() then return end
    if kiteWillStep() then return end
    local Kt = AA.Kiting or (AA.Engine and AA.Engine.Kiting)
    if Kt and Kt._step then return end
    -- Already shooting from range is not idle.
    if d >= DEAD_ZONE_MAX_YD and S.autoShot:AutoRepeating() == true then return end
    if antiIdleSaid ~= combatSince then
        antiIdleSaid = combatSince
        local why
        pcall(function()
            local RT = AA.RotationTrace
            if RT and RT._reason and RT._reasonAt and (t - RT._reasonAt) <= 5 then why = RT._reason end
        end)
        if not why then
            why = (d < 8) and "dead zone, no backpedal step, melee path did nothing" or "no spell attempted"
        end
        if AA.Log and AA.Log.Info then
            pcall(AA.Log.Info, AA.Log, "Rotation",
                "no cast for %.1fs in combat with %s at %.0f yd (%s): casting the best attack available",
                t - ref, tostring((function() local n; pcall(function() n = target.name end); return n end)() or "target"), d, tostring(why))
        end
    end
    if d <= MELEE_REACH_YD and meleeSpellOk() and enabled("hunter_melee") then
        if enabled("hunter_wing_clip") and debuffMissing(S.wingClip) and S.wingClip:Cast(target) then return end
        if d <= MELEE_REACH_YD and C.StartAttack then pcall(C.StartAttack, "target") end
        if enabled("hunter_raptor_strike") and S.raptorStrike:Cast(target) then return end
        if enabled("hunter_mongoose_bite") and S.mongooseBite:Cast(target) then return end
    end
    if d >= DEAD_ZONE_MAX_YD then
        if enabled("hunter_arcane_shot") and haveMana() and S.arcaneShot:Cast(target) then return end
        if enabled("hunter_auto_shot") and S.autoShot:AutoRepeating() ~= true and S.autoShot:Cast(target) then return end
    elseif C.StartAttack and d <= MELEE_REACH_YD then
        pcall(C.StartAttack, "target")
    end
end

hunter:Init(function()
    tickBody()
    pcall(antiIdle)
end)

tickBody = function()
    noteTargetChange()
    publishPullRanged()

    -- BACK AWAY TO KEEP SHOOTING: publish the switch and the minimum distance to
    -- aa/systems/kiting.lua, which does the stepping (the engine owns the feet).
    -- Every tick, so the panel's change lands at once and a stale value expires.
    local Kt = AA.Kiting or (AA.Engine and AA.Engine.Kiting)
    if Kt and Kt.SetBackoff then
        -- ...plus whether a slow (Concussive Shot, or Wing Clip in reach) is
        -- castable right now on a mob that is not slowed, so the kite lets that
        -- instant through BEFORE it steps (a step holds fire).
        local slowReady = false
        if target.exists and target.enemy and not target.dead then
            pcall(function()
                local d = target.distance
                if type(d) ~= "number" then return end
                if enabled("hunter_conc_shot") and d >= 8 and d <= 20 and debuffMissing(S.concussiveShot)
                    and haveMana() and S.concussiveShot:Castable(target) then slowReady = true end
                if enabled("hunter_wing_clip") and d <= 5 and debuffMissing(S.wingClip)
                    and S.wingClip:Castable(target) then slowReady = true end
            end)
        end
        pcall(Kt.SetBackoff, Kt, enabled("hunter_backpedal"), number("hunter_backpedal_yd", 11),
            number("hunter_backpedal_start", 12), slowReady)
    end

    -- FEIGN DEATH: while down, nothing below runs (any cast stands us up).
    do
        local okF, owned = pcall(feignTick)
        if okF and owned then return end
        if not okF then
            feignDown = nil
            local Fg = feignApi()
            if Fg then pcall(Fg.Clear, Fg, "error") end
        end
    end

    -- === ENGAGE =========================================================
    -- Before the combat gate: when a party member pulls we are not in combat
    -- yet, and that is exactly when a target should be picked.
    local engageMob
    if enabled("hunter_auto_engage") then
        engageMob = findAttacker(defendTokens())
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    -- === THE PET IS FIGHTING AND WE HOLD NO USABLE FOE ===================
    -- Live 2026-11-09 ("why is bot not helping pet"): the pet's mob never read as
    -- targeting US (the engage scan above looks at "player" only), so a nil, dead or
    -- FRIENDLY target (a quest NPC) was left in place and the list below returned at
    -- "no enemy target". "pettarget" is the one thing that reads on this client: when it
    -- is a live attackable unit, target it. All reads are definite-or-nothing.
    if enabled("hunter_auto_engage") and not engageSuppressed()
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
        -- AMMO IN THE BAGS BUT NOT ON (issue 20: "does not recognise Sharp
        -- Arrows in the bag"). Instant, no global, so it never replaces a cast;
        -- AA.Buying throttles it, skips combat, and gives an item up after three
        -- tries. The engine table, as the rogue bundle reads PullControl.
        if enabled("hunter_ammo_equip") then
            local Bu = AA.Buying or (AA.Engine and AA.Engine.Buying)
            if Bu and Bu.EnsureAmmo then pcall(Bu.EnsureAmmo, Bu) end
        end
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a
        -- definite not-mounted lets upkeep through (nil counts as mounted). Covers
        -- Revive / Call Pet, the aspects, Mend Pet and pet care below.
        if player.mounted ~= false then return end
        -- A dead pet is the hunter's biggest levelling problem, and Revive is a
        -- long cast that cannot be used in combat -- so it goes first, where the
        -- cast time is free. Cast already refuses if it is unknown or on
        -- cooldown.
        local lifeAct = resurrectAction()
        pcall(logPetLife, lifeAct, playerMounted())
        if lifeAct == "revive" then
            local H0 = petCare()
            if H0 and H0.RevivePet then
                if H0:RevivePet() then noteLifeCast() return end
            elseif S.revivePet:Cast(player) then noteLifeCast() return end
        end

        -- No pet at all: call the one you own back. Does nothing if you have
        -- never tamed one -- the client refuses the cast, which is cheaper and
        -- more honest than this rotation guessing whether a stable slot is full.
        -- By SPELL ID (883): the spellbook shows it as "Call <pet name>", so the name
        -- "Call Pet" may not resolve. The old by-name path is the fallback.
        if lifeAct == "call" then
            local H0 = petCare()
            if H0 and H0.CallPet then
                if H0:CallPet() then noteLifeCast() return end
            elseif S.callPet:Known() and S.callPet:Cast(player) then noteLifeCast() return end
        end

        if enabled("hunter_aspect_keep") then
            -- TRAVEL ASPECT, and only while actually moving. Cheetah dazes you
            -- when you are hit, so it never runs in combat; the combat aspect
            -- goes back up the moment a fight starts, or as soon as you stop.
            -- Aspect of the Pack is the group version of the same effect and so
            -- SATISFIES this one -- passing it as `extra` stops the rotation
            -- fighting a group buff somebody else keeps re-applying.
            -- A stop of a second or two (a waypoint, an interact, a nav loop)
            -- must not drop Cheetah for Hawk and back: each swap costs mana
            -- (issue 50). Moving refreshes the stamp; Cheetah is held 4 s past it.
            local nowT = (GetTime and GetTime()) or 0
            if player.moving then travelMovedAt = nowT end
            local travelling = enabledOff("hunter_travel_aspect")
                and (player.moving or (nowT - travelMovedAt) < 4)
                and S.aspectCheetah:Known()
            if travelling then
                if buffMissing(S.aspectCheetah, { S.aspectPack }) then
                    if S.aspectCheetah:Cast(player) then return end
                end
            else
                local aspect = aspectSpell()
                if aspect and buffMissing(aspect) then
                    if aspect:Cast(player) then return end
                end
            end
        end

        -- TRUESHOT AURA (talent, 30 min): out of combat, where the global is free.
        -- Any rank in the list counts as present (rank-aware buffMissing, `extra`).
        if enabled("hunter_trueshot_aura") then
            local ts = trueshotSpell()
            local nowT = (GetTime and GetTime()) or 0
            if ts and (nowT - trueshotTriedAt) >= 60 and buffMissing(ts, ns.trueshotRanks) then
                if ts:Cast(player) then trueshotTriedAt = nowT; return end
            end
        end

        -- Top the pet up between pulls, where the channel costs nothing.
        --
        -- CAST ON "player", NOT ON THE PET -- see the in-combat branch below for
        -- what casting it on the pet token does. Same guard on pet.hp too: 0 is
        -- what an unreadable bar answers, not nil.
        --
        -- (`<` here and `<=` in combat: the out-of-combat slider has always been
        -- exclusive, so the threshold is lowered by a hair to keep that.)
        if mendWanted(number("hunter_mend_pet_ooc_hp", 95) - 0.001) then
            if S.mendPet:Cast(player) then return end
        end

        -- FEED THE PET, TRAIN IT, set its stance (aa/systems/hunter_pet_care.lua).
        -- After Mend Pet: a hurt pet is healed before it is fed. True = a Feed
        -- Pet channel or the Beast Training window owns this tick.
        local H = petCare()
        if H and H.CareTick and not playerMounted() then
            local okC, owned = pcall(H.CareTick, H, {
                feed = enabled("hunter_pet_feed"), train = enabled("hunter_pet_train"),
                stance = setting("hunter_pet_stance", "assist"),
            })
            if okC and owned then return end
        end
        return
    end

    -- === IN COMBAT ======================================================

    -- PET FIRST. It is holding the mob; if it dies we are a bad melee class.
    -- The channel costs damage rather than much mana, which is why the threshold
    -- rather than the mana floor is the interesting control.
    --
    -- !! CAST ON "player", NEVER ON THE PET TOKEN. This branch is the FIRST thing
    -- checked in combat, and it used to be `S.mendPet:Cast(pet)`. Spell:Cast does
    -- two things for any token but "player" (framework:1416-1490): it turns the
    -- character to face the token and burns the tick, and then inside the cast it
    -- calls P.TargetUnit(token) -- so the hunter SPUN TO FACE ITS OWN PET and
    -- then SELECTED it. The next tick hit `if not target.exists or target.dead or
    -- not target.enemy then return end` and the whole rotation did nothing; with
    -- enemy nameplates off the engage branch cannot recover it either, so it is a
    -- permanent stall. Mend Pet heals your pet wherever your target is pointed.
    -- `{ face = false }` would NOT have been enough: that opt suppresses only the
    -- turn, and the TargetUnit call is not gated by it. The warlock bundle solved
    -- the identical shape by casting Health Funnel on `player` (actor.lua:1654).
    --
    -- !! AND pet.hp IS GUARDED. Unit.hp launders an unreadable bar to 0, not nil
    -- (framework:454-458), so `pet.hp <= 60` read "cannot tell" as 0% -- and this
    -- branch RETURNS on success, so the hunter channelled a heal at a pet it could
    -- not read and fired not one shot for the whole fight. The same guard is
    -- thirty lines below for the player's own health; it simply never reached the
    -- pet. Unreadable pet health means LEAVE IT ALONE.
    if mendWanted(number("hunter_mend_pet_hp", 60)) then
        if S.mendPet:Cast(player) then return end
    end

    -- A DEAD OR MISSING PET, IN A FIGHT (usually after the hunter died): Call Pet / Revive
    -- Pet are legal in combat; the client refuses if not and HPC throttles the retry. Only
    -- when it is safe to stand still for the cast: health at 50% or more and nothing inside
    -- 8 yd. Revive first, never mounted.
    do
        local H = petCare()
        local hpNow = player.hp
        local d = target.exists and target.distance or nil
        if H and H.Resurrect and type(hpNow) == "number" and hpNow >= 50
                and not (type(d) == "number" and d < 8) then
            local act = H.Resurrect({
                keep = enabled("hunter_pet_keepalive"), revive = enabled("hunter_pet_revive"),
                summon = enabled("hunter_pet_summon"), petState = petStateNow(),
                mounted = playerMounted(), playerDead = false, combat = true, combatOk = true,
            })
            if act == "revive" and H.RevivePet and H:RevivePet() then return end
            if act == "call" and H.CallPet and H:CallPet() then return end
        end
    end

    -- THE ASPECT, IN COMBAT TOO, because travelling swapped it for Cheetah and a
    -- fight fought in the travel aspect is a fight fought without the attack
    -- power. Costs one global once, since BuffMissing then reads present -- and
    -- reads present on an UNREADABLE aura as well, so this can never loop.
    if enabled("hunter_aspect_keep") then
        local aspect = aspectSpell()
        if aspect and buffMissing(aspect) then
            if aspect:Cast(player) then return end
        end
    end

    if not target.exists or target.dead or not target.enemy then return end

    -- SEND THE PET AT WHAT WE SHOOT (PetAttack, protected; once per target every
    -- few seconds, and not at all while "pettarget" already reads this target).
    do
        local H = petCare()
        if H and H.CombatTick then
            pcall(H.CombatTick, H, { attack = enabled("hunter_pet_attack"),
                mode = setting("hunter_pet_attack_mode", "send"),
                growl = enabled("hunter_pet_growl"), targetOk = true })
        end
    end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    -- Hunter's Mark: one cast, whole fight, more damage on everything after.
    -- It is a DEBUFF ON THE TARGET, not a buff on us.
    -- ONCE PER TARGET PER 30 S (live 2026-11-09: five casts on three flip-flopping targets). The
    -- mark is per target and long, and a cast on a new target MOVES it, so a target we marked is
    -- not marked again inside 30 s whatever the aura read says (an unreadable aura reads as
    -- "missing"); a new target is marked as before.
    if enabled("hunter_mark") and debuffMissing(S.huntersMark) then
        local mg, mnow
        pcall(function() mg = target.guid end)
        mnow = (GetTime and GetTime()) or 0
        if mg == nil or markedAt[mg] == nil or (mnow - markedAt[mg]) >= 30 then
            if S.huntersMark:Cast(target) then
                if mg ~= nil then markedAt[mg] = mnow end
                return
            end
        end
    end

    -- THE ESCAPE TRAP. Off by default, and a gamble rather than a defence: the
    -- trap lands at your feet, arms after a moment, and catches whatever walks
    -- over it next. Only worth a global with something already inside melee --
    -- a trap laid while everything is at range catches nothing.
    --
    -- HEALTH IS SECRET AND Unit.hp ANSWERS 0 WHEN IT CANNOT BE READ, so the
    -- readability test comes first. Without it an unreadable bar would look like
    -- 0% and drop a trap on every pull.
    local hp = player.hp
    local hpOk = type(hp) == "number" and player.hpMax > 0
    if enabledOff("hunter_trap_escape") and hpOk and S.freezingTrap:Known()
        and hp <= number("hunter_trap_hp", 35) and addsInMelee() >= 1 then
        if S.freezingTrap:Cast(player) then return end
    end

    -- === IN MELEE =======================================================
    --
    -- Shots do not work in the dead zone, so this is swinging or standing still
    -- failing to shoot. Nothing here moves us out -- see the header.
    --
    -- DISTANCE ANSWERS 999 WHEN IT CANNOT BE READ (Unit.distance), which falls
    -- out on the ranged side. That is the right way round: a shot fired from
    -- inside the dead zone is refused by the client and costs nothing, whereas
    -- swinging a melee weapon at something 30 yards away costs the whole fight.
    local casterFar, casterNm = false, nil
    if target.distance <= meleeRange() and target.distance > MELEE_REACH_YD then
        casterFar, casterNm = rangedFoe()
        -- REGRESSION 2026-11-09 (Idont died without a single hit): the caster rule skipped the
        -- melee block while the backpedal step was REFUSED (another mob's aggro ring, LoS,
        -- escort), so the hunter neither shot (dead zone), swung, nor moved. The ranged-fight
        -- stance only stands when the kite really has a step; otherwise melee as before.
        if casterFar and not kiteWillStep() then
            casterFar = false
            local g0
            pcall(function() g0 = target.guid end)
            if g0 ~= nil and g0 ~= casterMeleeSaid then
                casterMeleeSaid = g0
                if AA.Log and AA.Log.Info then
                    pcall(AA.Log.Info, AA.Log, "Rotation",
                        "%s is a caster at %.0f yd but no backpedal step is available: meleeing instead of standing idle",
                        tostring(casterNm or "target"), target.distance)
                end
            end
        end
        if casterFar then
            local g
            pcall(function() g = target.guid end)
            if g ~= nil and g ~= casterSaid then
                casterSaid = g
                if AA.Log and AA.Log.Info then
                    pcall(AA.Log.Info, AA.Log, "Rotation",
                        "%s is a caster at %.0f yd: staying at range (shots, pet on it, backing out of the dead zone), not meleeing",
                        tostring(casterNm or "target"), target.distance)
                end
            end
        end
    end
    if target.distance <= math.min(meleeRange(), MELEE_REACH_YD) and meleeSpellOk() and not casterFar then
        if not enabled("hunter_melee") then return end

        -- Wing Clip first: it is the only tool that turns a melee fight back
        -- into a ranged one. Gated on the debuff so it costs one global, not one
        -- per tick -- and it only slows the mob, it does not move you.
        if enabled("hunter_wing_clip") and debuffMissing(S.wingClip) then
            if S.wingClip:Cast(target) then return end
        end

        -- MELEE AUTO-ATTACK, ONCE, only with the mob in reach (5 yd): C.StartAttack
        -- asks AutoAttacking() first and never toggles a running swing off. Beyond
        -- 5 yd a melee swing cannot land and would only compete with Auto Shot.
        if target.distance <= MELEE_REACH_YD and C.StartAttack then
            pcall(C.StartAttack, "target")
        end

        -- Counterattack is only usable in the seconds after a PARRY, which
        -- nothing can predict. Spell:Usable answers for us; the rest of the time
        -- this is one refused check.
        if enabled("hunter_counterattack") and S.counterattack:Known() then
            if S.counterattack:Cast(target) then return end
        end

        -- Carve is the rune melee sweep, so it shares the pack count rather than
        -- firing at a single mob that wandered in.
        if enabled("hunter_carve") and S.carve:Known()
            and addsInMelee() >= number("hunter_aoe_min_adds", 3) then
            if S.carve:Cast(target) then return end
        end

        -- Flanking Strike needs a LIVE pet for its second half.
        if enabled("hunter_flanking_strike") and S.flankingStrike:Known() and hasPet() then
            if S.flankingStrike:Cast(target) then return end
        end

        -- THE MELEE BASELINE. These two shipped with no control at all, on a page
        -- whose stated promise is that every branch is behind one -- two abilities
        -- the user could watch fire and could not switch off. They have checkboxes
        -- now (both default true): Mongoose Bite is the on-next-swing hit and
        -- Raptor Strike the filler, and turning both off is a real choice for
        -- somebody whose driving script would rather we stood still than swung.
        if enabled("hunter_mongoose_bite") then
            if S.mongooseBite:Cast(target) then return end
        end
        if enabled("hunter_raptor_strike") then
            if S.raptorStrike:Cast(target) then return end
        end
        -- NO `return` HERE (issue 21). The melee setting is 8 yd and Raptor
        -- Strike / Wing Clip reach about 5, so a mob at 5-8 yd matched this branch,
        -- had every melee cast refused by range, and then RETURNED -- with Auto
        -- Shot never tried because the shots below do not fire inside 8 either:
        -- a dead band where the hunter stood and did nothing at all. Falling
        -- through costs nothing (Cast() refuses an out-of-range shot for free)
        -- and lets Auto Shot start the moment the mob is at 8.0 yd or more.
    end

    -- INSIDE MELEE REACH NO SHOT CAN FIRE (Auto Shot, Arcane, stings, Concussive
    -- all have an 8 yd minimum), so the list below would only be refused. A
    -- distance that will not read answers 999 and falls through as before.
    local tooClose = target.distance < DEAD_ZONE_MAX_YD

    -- === AT RANGE =======================================================

    -- Concussive Shot to slow something closing on us, so the pet keeps it and
    -- we keep shooting. Gated on the DEBUFF rather than on a timer, which is
    -- what stops it being re-applied every tick at a mob that is merely walking.
    --
    -- HONEST LIMIT: `moving` does not say which DIRECTION, so this also fires at
    -- something walking away. The debuff gate makes that cost one shot, not a
    -- loop.
    if not tooClose and enabled("hunter_conc_shot") and target.moving and haveMana()
        and debuffMissing(S.concussiveShot) then
        if S.concussiveShot:Cast(target) then return end
    end

    -- SUMMON HAWK: the Forever ability the guide's whole loop is built around,
    -- used on cooldown. Dark until the spellbook carries it -- the DB2 dates it
    -- at 25 where the guide says 20, and Known() is the authority on that
    -- rather than either of us.
    if enabled("hunter_summon_hawk") and S.summonHawk:Known() then
        if S.summonHawk:Cast(target) then return end
    end

    -- Multi-Shot on a real pack only, counted at the SHOOTING radius rather than
    -- at melee range -- this used to share the melee count, which meant a ranged
    -- AoE gated on mobs already being on top of us.
    if not tooClose and enabled("hunter_multi_shot") and haveMana()
        and addsNear() >= number("hunter_aoe_min_adds", 3) then
        if S.multiShot:Cast(target) then return end
    end

    -- THE STING, one per target, and only on something that will live long
    -- enough for the ticks to happen.
    local sting = stingSpell()
    if not tooClose and sting and haveMana() and worthStinging() and dotNeeded(sting) then
        if sting:Cast(target) then return end
    end

    -- Chimera Shot AFTER the sting on purpose: what it does to a sting already
    -- on the target is the whole point of the shot.
    if not tooClose and enabled("hunter_chimera_shot") and S.chimeraShot:Known() and haveMana() then
        if S.chimeraShot:Cast(target) then return end
    end

    -- Kill Command: the PET does the hitting, so it costs us a global and no
    -- mana -- and so it needs a live pet, exactly like Flanking Strike. Rune, so
    -- dark until engraved.
    if enabled("hunter_kill_command") and S.killCommand:Known() and hasPet() then
        if S.killCommand:Cast(target) then return end
    end

    -- Rapid Fire is a long cooldown; spend it rather than hoard it while
    -- levelling, where every fight is the same size.
    if enabled("hunter_rapid_fire") then
        if S.rapidFire:Cast(player) then return end
    end

    -- Arcane Shot: instant, cheap, on cooldown, and the biggest mana drain in
    -- the list over a grind -- which is what the floor is for.
    if not tooClose and enabled("hunter_arcane_shot") and haveMana() then
        if S.arcaneShot:Cast(target) then return end
    end

    -- AUTO SHOT IS THE BASELINE and is deliberately last. It is a TOGGLE, not
    -- a cast: firing it when it is already running turns it OFF.
    --
    -- !! IT NEEDED AN "IS IT ALREADY GOING" GUARD, and shipped without one. Auto
    -- Shot has no cooldown and is always usable in range, and Spell:Castable only
    -- asks Known/Cooldown/Usable/InRange -- none of which knows the autorepeat is
    -- already running. So on every tick where nothing above fired (the common case
    -- at range) this CANCELLED the autorepeat, and the next tick restarted it: a
    -- stutter that lands almost no shots, on the one ability the whole spec is
    -- built around. Being last in the priority does not help -- last is exactly
    -- where it is reached from.
    --
    -- The guard is Spell:AutoRepeating (the framework's laundered read of
    -- C_Spell.IsAutoRepeatSpell), the same guard as the mage's wand branch.
    -- It answers true / false / nil, and anything but an explicit true (nil
    -- included, e.g. the reader is absent on this build) falls through to the
    -- old behaviour rather than disable the shot entirely. Auto Shot has
    -- exactly one rank ({1, 75}).
    if not tooClose and enabled("hunter_auto_shot") and not player.casting and not player.channeling then
        local repeating = S.autoShot:AutoRepeating() == true
        if not repeating and S.autoShot:Cast(target) then return end
    end
end

return hunter
