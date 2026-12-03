-- Druid Levelling (Classic) -- actor.lua
--
-- Built for a character levelling from 1, so almost every branch below is dark
-- on day one and wakes up on its own as spells are trained. Spell:Known() is
-- what gates them -- an unlearned spell is a branch that does not fire, never an
-- error -- and binding by NAME means each one also tracks its own rank chain
-- (Moonfire has ten ranks on this build, Rejuvenation eleven, Wrath eight).
--
-- === WHY A DRUID'S ACTOR IS SHAPED UNLIKE EVERY OTHER ONE HERE ===========
--
-- No other class has a setting that changes which spells are LEGAL. Bear and Cat
-- block spellcasting outright -- no heal, no root, no Moonfire, nothing. Moonkin
-- blocks healing only. Travel and Aquatic block combat. So this file is not one
-- priority list, it is three, with a form decision in front of them, and the
-- form decision has to be right or the other three never get to run.
--
-- === THE ORDER ==========================================================
--
--   always          engage whatever is attacking me or my party
--   in combat       emergency (Barkskin -> Frenzied Regeneration -> leave form)
--                   -> heal myself -> settle the form -> the form's rotation
--   out of combat   Mark of the Wild -> Thorns -> top up health
--                   -> Prowl -> Travel Form
--
--   caster rotation Nature's Grasp -> Faerie Fire -> Hurricane -> Entangling
--                   Roots -> Moonfire -> Insect Swarm -> Starfire (opener)
--                   -> Wrath
--   bear rotation   Feral Charge -> Growl -> Bash -> Demoralizing Roar
--                   -> Swipe -> Lacerate -> Enrage -> Maul or Mangle
--   cat rotation    Tiger's Fury -> Rip -> Ferocious Bite -> Rake -> Claw
--
-- === THE GUIDE'S ORDER IS AN OPENER, THIS IS A PRIORITY LIST =============
--
-- Wowhead's Forever level-20 Balance overview gives a script: "Open with Wrath
-- from max range. Apply Moonfire. Cast Entangling Roots to hold the target at
-- range. Cast Wrath until the target dies, recasting Entangling Roots if it
-- breaks free." A tick-by-tick rotation cannot be a script -- it is re-evaluated
-- ten times a second and has no memory of being at step two -- so the same
-- intent is expressed as precedence: the things that are either up or not
-- (root, dot, debuff) are checked first and the filler is last. The observable
-- behaviour is the guide's, including the part where Wrath breaks the root and
-- the root goes back up, which the guide asks for by name.
--
-- Starfire replaces the guide's opening Wrath, for the reason the same page
-- gives: it carries a 100% spell coefficient against Wrath's 57.1%. It is gated
-- on target health so it stays an opener -- a three-and-a-half second cast with
-- a mob in melee is how a druid eats a whole rotation for one big number.
--
-- === WHAT IS BOUND BUT NOT DRIVEN, AND WHY ==============================
--
-- Deliberate gaps, not oversights -- an empty branch is easy to mistake for a
-- bug, so each one is named:
--
--   Hibernate / Soothe Animal  Both are single-target crowd control, and crowd
--                              control is only safe once the rotation knows not
--                              to break its OWN -- no dot, no Hurricane, no
--                              stray Moonfire into the sheep. Hibernate also
--                              only works on Beasts and Dragonkin, so it needs
--                              a creature-type gate on top. Until both hold, an
--                              automatic Hibernate breaks itself a second after
--                              casting and is worse than not having one. (The
--                              mage bundle says the same about Polymorph.)
--   Shred                      Requires being BEHIND the target. This bundle
--                              has no positional model, so every Shred would
--                              fail on position and Claw is what lands.
--   Cower / Challenging Roar   Both are threat tools and need a threat model to
--                              decide when. Solo they do nothing.
--   Cure Poison / Abolish      A dispel needs to know the debuff is a POISON,
--   Poison / Remove Curse      and the aura layer here reports by spell id, not
--                              by dispel type -- so there is no honest way to
--                              ask "am I poisoned" yet. A dispel fired blind
--                              wastes a global and the mana every few seconds.
--   Revive / Rebirth /         Group utility. Nothing in a solo levelling
--   Tranquility                rotation should decide to resurrect somebody.
--   Aquatic Form / Teleport:   Movement, which belongs to the mover, not here.
--   Moonglade                  Travel Form is the one exception and it ships
--                              OFF for exactly that reason.
--
-- Each stays bound in spells.lua so it resolves and so adding the logic later
-- is a small edit rather than a new file.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Druid levelling cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Druid levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- Spec is a STUB: 1.60 has no specialisations. 11 is the druid's class index,
-- used here as a constant meaning "the only Druid actor", not a real spec.
local druid = C.Actor:New({ spec = 11, class = "druid" })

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
-- ...and its opposite, for the controls that ship OFF. Same reasoning in
-- reverse: absent must mean the SHIPPED default, not true.
--
-- KEEP THIS IN STEP WITH gui.lua. The default lives in two places -- the
-- declaration the panel paints and the fallback the rotation reads when no
-- settings table was ever built (never built, or nil'd by Bridge:UnloadRotation)
-- -- and a rotation that behaves differently from the box the user is looking at
-- is the worst of both. The SIX that ship off here are drc_travel_form,
-- drc_insect_swarm, drc_growl, drc_demo_roar, drc_rake and drc_prowl -- the
-- count said "five" over a list of six until 2026-09-27, and this comment exists
-- specifically to be trusted, so tools/test_classic_druid.lua now reads both
-- files and fails if the count, the list or gui.lua's defaults drift apart.
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- === POWER, ASKED BY TYPE AND NEVER BY DEFAULT =========================
--
-- THIS IS THE DRUID-SPECIFIC TRAP. UnitPower("player") with no type answers the
-- ACTIVE power bar, which for this class is mana, rage or energy depending on a
-- form that changes three times a fight. The framework's player.mana is exactly
-- that read, so on a druid it silently means "rage" in bear -- and a mana floor
-- compared against a rage value is not wrong by a little, it is wrong by a
-- different unit. Every read below names its type.
local MANA, RAGE, ENERGY = 0, 1, 3

-- The reads are the framework's player.powerPctOf / powerOf (by type, nil when
-- the client will not answer for that bar).
local function powerPct(ptype)
    local pct = player.powerPctOf(ptype)
    if type(pct) ~= "number" then return nil end
    return pct
end

-- nil means CANNOT TELL, everywhere below, and every caller fails open on it.
local function manaPct() return powerPct(MANA) end

-- Rage and energy are read as absolute values, not percentages, because their
-- maximum is 100 and the costs they are compared against are absolute.
local function rageNow()
    local v = player.powerOf(RAGE)
    if type(v) ~= "number" then return nil end
    return v
end

local function energyNow()
    local v = player.powerOf(ENERGY)
    if type(v) ~= "number" then return nil end
    return v
end

-- Combo points, defaulting to 0 when unreadable.
--
-- THE OPPOSITE DEFAULT TO ENERGY, on purpose, and the rogue bundle reached the
-- same conclusion. An unknown that read high would fire finishers with no points
-- behind them -- a wasted global every tick. An unknown that reads low just
-- keeps building, which still does damage. Building is the safe wrong answer
-- here; finishing is not.
local function comboPoints()
    local cp = player.comboPoints            -- the framework's read
    if type(cp) ~= "number" then return 0 end
    return cp
end

-- === HEALTH ============================================================
--
-- Unit.hp answers 0 both for "dead" and for "the read failed" (max <= 0), so
-- every health gate in this file goes through these, which answer nil for the
-- second case. Without that separation an unreadable health burns Barkskin on
-- the first tick of every pull and the mistake is invisible, because the spell
-- really did go out.
local function hpOf(u)
    local hp = u.hp
    if type(hp) ~= "number" then return nil end
    if u.hpMax <= 0 then return nil end
    return hp
end

local function playerHp() return hpOf(player) end
local function targetHp()
    if not target.exists then return nil end
    return hpOf(target)
end

-- Mana floors FAIL OPEN. An unreadable mana bar must not read as empty: that
-- would stop every nuke, every heal and every buff at once and look exactly
-- like a broken rotation.
local function manaAbove(floor)
    local m = manaPct()
    if m == nil then return true end
    return m >= floor
end

-- === AURAS =============================================================

-- A refresh window rather than a hard "is it up": re-applying a dot with most of
-- it left throws away the remainder. One GCD is the cheapest window that still
-- never lets a dot fall off between ticks.
local DOT_REFRESH = 1.5

-- The rogue bundle's sentinel, for the same reason: AA.CombatAuras reports a
-- very large remaining time for an aura it is tracking but cannot put a clock
-- on, and treating that as "expiring" would re-cast on every tick.
local UNKNOWN_DURATION = 900

-- Does this dot or debuff need (re)applying to the target?
--
-- PRESENCE FIRST, TIMER SECOND. Spell:BuffRemains answers nil when EVERY rank in
-- the chain was positively confirmed absent, and 0 when a rank is up but has no
-- readable clock. Reading the timer first turns unknown into 0 into "missing"
-- into a re-cast every tick -- the bug that made the warlock bundle spam
-- Immolate and starve everything below it.
--
-- ACROSS THE WHOLE RANK CHAIN, not just the rank we would cast. A rank-up
-- mid-fight otherwise reads as "absent" and pays for the dot twice.
local function dotNeeded(spell)
    if not spell:Known() then return false end
    local left = spell:BuffRemains(target)
    if left == nil then return true end           -- confirmed absent
    if left <= 0 then return false end            -- present, no clock
    if left >= UNKNOWN_DURATION then return false end
    return left < DOT_REFRESH
end

-- Is this buff missing from US, counting any rank and any same-slot spell?
--
-- UNKNOWN MEANS LEAVE IT ALONE. Spell:BuffMissing keeps that rule (see
-- aa/classic/framework.lua) and walks the whole rank chain, which is the fix for
-- the bug reported 2026-09-27: a tester's mage span Arcane Intellect for ever
-- because ANOTHER MAGE had cast a HIGHER RANK on him, so the aura present was
-- not the id being checked and the weaker cast could never replace it. Mark of
-- the Wild is the druid's version of that trap exactly -- every druid in the
-- zone can put one on you.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- A time to die that cannot be read counts as LONG ENOUGH, everywhere it gates
-- a "will this live long enough to be worth it" decision. The house rule that an
-- unreadable value must not become a definite negative: an unknown here would
-- silently switch off every dot in the bundle while the panel still claimed they
-- were on.
local function livesAtLeast(secs)
    local ttd = target.ttd
    if type(ttd) ~= "number" then return true end
    return ttd > secs
end

-- How many hostiles are actually close? An entry whose distance cannot be read
-- is not counted (aa/classic/framework.lua, ObjList:Count skips it), so this can
-- only ever under-count -- it will never invent an enemy and fire Hurricane into
-- thin air.
--
-- NIL WHEN THERE IS NO COUNT AT ALL, which is a different answer from 0 and has
-- to be. It used to answer 0 for both. Zero is the right AoE answer -- do not
-- swing at an enemy we invented -- but it is the WRONG answer to "has something
-- closed on me", and two call sites asked exactly that with it: rootsWanted's
-- reactive mode and Nature's Grasp. On the shipped drc_roots_mode = "pull" an
-- unreadable object manager therefore switched off Entangling Roots -- the step
-- Wowhead spells out by name -- while the panel still showed the box ticked.
-- That is a nil turned into a definite negative, the one thing this bundle is
-- not allowed to do. Count questions use `nearbyAdds() or 0`; the melee-proxy
-- question goes through closedOnMe() below, which fails open on the nil.
local function nearbyAdds()
    local ok, n = pcall(function()
        return C.enemies:Count(number("drc_aoe_range", 10))
    end)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

-- === FORMS =============================================================
--
-- READ FROM GetShapeshiftForm FIRST, THE AURA LAYER SECOND, and never guessed.
-- Both are confirmed present on this client (MD/classic_beta/captures/
-- api-capture.md lists GetShapeshiftForm, GetNumShapeshiftForms and
-- GetShapeshiftFormInfo; MD/03-api/aa-api-reference.md documents the returns).
--
-- WHY THE READ MATTERS MORE HERE THAN ANYWHERE ELSE: casting the form you are
-- already in CANCELS it. So a form check that wrongly says "not in form" does
-- not waste a cast, it shifts you OUT, and next tick shifts you back in, for
-- ever, at a mana cost each way. Getting this wrong is not a missed ability, it
-- is a druid spinning in place until the player intervenes.
local FORM_BY_NAME = {
    ["Bear Form"] = S.bearForm,
    ["Dire Bear Form"] = S.direBearForm,
    ["Cat Form"] = S.catForm,
    ["Moonkin Form"] = S.moonkinForm,
    ["Travel Form"] = S.travelForm,
    ["Aquatic Form"] = S.aquaticForm,
}

-- nil    = cannot tell
-- ""     = confirmed no form (caster)
-- string = the active form's name
--
-- THE READ IS NOW THE FRAMEWORK'S (player.formIndex, player.formName). This is
-- the bug fix: the 2nd return of GetShapeshiftFormInfo is a BOOLEAN on this
-- client (MEASURED: icon, active, castable, spellID), so reading the name from
-- it never recognised a form. formName resolves the name from the spell id.
local function currentFormName()
    local idx = player.formIndex
    if type(idx) ~= "number" then return nil end
    if idx <= 0 then return "" end
    local name = player.formName
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

-- "caster" | "moonkin" | "bear" | "cat" | "other" | nil
--
-- "other" is Travel or Aquatic: a form in which combat is not possible at all.
-- nil is CANNOT TELL and every caller treats it as "do not shapeshift", which is
-- the direction that cannot oscillate.
local function activeKind()
    local name = currentFormName()
    if name == "" then return "caster" end
    local named = type(name) == "string"
    if named then
        if name == "Bear Form" or name == "Dire Bear Form" then return "bear" end
        if name == "Cat Form" then return "cat" end
        if name == "Moonkin Form" then return "moonkin" end
        -- A readable name that is none of the enUS literals: Travel / Aquatic
        -- Form, OR any form on a non-English client. It falls through to the
        -- aura check below; if that cannot pick exactly one it is "other".
    end

    -- The index could not be read (or the name is not one we recognise). The
    -- aura layer can still answer, and asking it about ALL THREE is what makes the answer usable -- but not for the reason
    -- this comment used to give. It claimed BuffPresent counts an unreadable aura
    -- as present "so asking it about one form would always say yes". TRACED, and
    -- that premise is false for this aura layer: the chain is Spell:BuffPresent ->
    -- anyFrom -> framework remains() -> AA.CombatAuras:Remains, and Remains
    -- (aa/systems/combat_auras.lua, "NO RECORD OF OUR OWN") returns 0 -- never
    -- nil -- for an aura it has no combat-log record of and that the client will
    -- not confirm. framework remains() yields nil only when the pcall itself
    -- fails or AA.CombatAuras is absent outright.
    --
    -- SO THE REAL CONTRACT IS THE OPPOSITE WAY ROUND: in normal operation a
    -- single-form check reads a definite ABSENT, and a form entered before the
    -- engine loaded would be missed. What the three-way rule actually buys is
    -- that a PARTIAL or MISSING aura layer -- every id reading present because
    -- remains() is answering nil -- resolves to n == 3 and therefore to "no
    -- opinion" instead of a guess. You cannot be in two forms, so anything but
    -- exactly one hit is no answer, in both directions.
    --
    -- The code is unchanged: nil here means "do not shapeshift", which is the
    -- direction that cannot oscillate whichever way the aura layer fails.
    local n, hit = 0, nil
    if S.bearForm:BuffPresent(player, { S.direBearForm }) then n, hit = n + 1, "bear" end
    if S.catForm:BuffPresent(player) then n, hit = n + 1, "cat" end
    if S.moonkinForm:BuffPresent(player) then n, hit = n + 1, "moonkin" end
    if n == 1 then return hit end
    if named then return "other" end
    return nil
end

-- Can we cast spells at all? Bear and Cat say no. UNKNOWN SAYS YES: letting the
-- cast be attempted costs one refused cast, which C_Spell.IsSpellUsable catches
-- anyway, while refusing on "cannot tell" stalls the whole rotation silently.
local function canCast()
    local kind = activeKind()
    if kind == nil then return true end
    return kind == "caster" or kind == "moonkin"
end

-- Healing is narrower than casting: Moonkin Form permits damage and forbids
-- heals and resurrection.
local function canHeal()
    local kind = activeKind()
    if kind == nil then return true end
    return kind == "caster"
end

-- Bear prefers Dire Bear where it exists (level 40) -- the same slot and
-- strictly better, so it is resolved rather than offered as a choice. The second
-- return is the same-slot list for the aura check, because a druid in Dire Bear
-- who "is not in Bear Form" would be shifted down a form.
local function bearSpell()
    if S.direBearForm:Known() then return S.direBearForm, { S.bearForm } end
    if S.bearForm:Known() then return S.bearForm, { S.direBearForm } end
    return nil
end

-- Which form does the user want, right now? nil means NO OPINION -- inside the
-- auto band -- and the caller must then leave the character where it is.
local function wantedKind(inCombat)
    local want = setting("drc_form", "auto")

    if want == "auto" then
        -- OUT OF COMBAT AUTO IS ALWAYS CASTER. Buffs, heals, eating and drinking
        -- are all blocked in a combat form, so a druid that stayed in bear
        -- between pulls would never rebuff and never recover mana -- which is
        -- the resource the guide says limits the whole spec.
        if not inCombat then return "caster" end

        local m = manaPct()
        -- Unreadable mana leaves us casting rather than silently trapping the
        -- character in bear for the session.
        if m == nil then return "caster" end
        if m <= number("drc_auto_mana_lo", 30) then
            want = setting("drc_auto_melee_form", "bear")
        elseif m >= number("drc_auto_mana_hi", 70) then
            want = "caster"
        else
            -- INSIDE THE BAND: no opinion. One threshold instead of two would
            -- sit the character exactly on it and shift every other tick.
            return nil
        end
    end

    -- Fall back down the chain rather than asking for a form that is not
    -- trained: Moonkin is 40, Cat is 20, Bear is 10.
    if want == "moonkin" and not S.moonkinForm:Known() then want = "caster" end
    if want == "bear" and not bearSpell() then want = "caster" end
    if want == "cat" and not S.catForm:Known() then
        want = bearSpell() and "bear" or "caster"
    end
    return want
end

-- === SHIFTING ==========================================================
--
-- ONE HARD FLOOR ON HOW OFTEN, whatever anything above decides. Spell:LastCastAt
-- cannot serve here: the framework records only the single most recent cast, so
-- it forgets the shift as soon as a Wrath goes out. This timestamp is the
-- backstop that turns a misread form into one wasted global instead of an
-- infinite loop, and it is the reason drc_shift_gap exists as a control.
local lastShiftAt = -1

-- `force` SKIPS THE GAP, and exactly one caller passes it: emergency()'s last
-- resort. drc_shift_gap is sold in the panel purely as the anti-churn backstop
-- ("Set it to 0 only while debugging"), so a user who raises it to 10 to stop
-- form churn was also delaying the one shift that is life or death -- a bear
-- under drc_emergency_hp with no heal available could be held in a form that
-- cannot heal for up to ten seconds, and nothing in the panel said so.
--
-- It cannot become a loop: formStep already refuses to ENTER a heal-blocking
-- form while the emergency threshold is breached ("DO NOT SHIFT BACK INTO
-- TROUBLE" below), which is the same rule stated there as "leaving one is never
-- refused". The stamp is still written, so the next ORDINARY shift is spaced.
local function shiftTo(spell, force)
    if not spell or not spell:Known() then return false end
    local now = (GetTime and GetTime()) or 0
    if not force and (now - lastShiftAt) < number("drc_shift_gap", 3) then
        return false
    end
    if spell:Cast(player) then
        lastShiftAt = now
        return true
    end
    return false
end

-- Leave whatever form we are in through the client's cancel (leaveForm below).
-- It used to cast the form again on the belief that the toggle IS the cancel; on
-- Forever it is not (measured 2026-11-29, see leaveForm), and the history below is
-- why that belief lasted.
--
-- CORRECTED 2026-09-27. This used to claim "there is no CancelShapeshiftForm on
-- the protected surface", and that is simply false -- both lock builds carry it
-- (aa/ported/lock/l.lua:364 and aa/ported/lock/n.lua:467, each
-- `CancelShapeshiftForm = function() return Unlock('CancelShapeshiftForm') end`),
-- and the list the old comment gave as "the surface" was a small subset of the
-- real table, which also carries StartAttack -- used by attackIfNeeded two hundred
-- lines down. The claim was load bearing: casting the form again is the only
-- reason this function has to NAME the form first, the reason it refuses outright
-- when the name is unreadable, and a large part of why the shift-churn machinery
-- and drc_shift_gap exist at all.
--
-- SWITCHED TO THE PROTECTED CALL 2026-11-29. The name is still read, but only to
-- tell a known form (left even in water, e.g. Aquatic in combat) from an unnamed
-- one (kept in water); drc_shift_gap still paces the cancels.
--
-- REFUSES TO CAST A GUESS WHEN THE FORM CANNOT BE NAMED: that would shift us INTO
-- something rather than out of anything. It no longer refuses to LEAVE, though
-- (2026-11-29, tester: "stuck in shapeshift form as a druid"): a form index that
-- READS above 0 with no name we know (unreadable name, a non-enUS client, the
-- aura vote split) was a druid held in that form for the session. cancelForm is
-- the client's own cancel through the protected table, which needs no name.
--
-- Refused while we are in the water: an unnamed form there may be Aquatic Form,
-- and leaving it underwater drowns us. Same reader as formStep's Aquatic rule.
local function swimmingNow()
    local swimming
    pcall(function()
        if AA.IsSwimming then
            local v = AA.IsSwimming("player")
            if v == true or v == false then swimming = v end
        end
    end)
    if swimming == nil then
        pcall(function()
            if IsSwimming then swimming = IsSwimming() and true or false end
        end)
    end
    return swimming
end

local function cancelForm(force, anyWater)
    local idx = player.formIndex
    if type(idx) ~= "number" or idx <= 0 then return false end
    -- anyWater: a NAMED form the caller chose to leave (Aquatic in combat); the water guard
    -- is for a form we cannot name, which may be Aquatic.
    if not anyWater and swimmingNow() ~= false then return false end
    local now = (GetTime and GetTime()) or 0
    if not force and (now - lastShiftAt) < number("drc_shift_gap", 3) then return false end
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and type(P.CancelShapeshiftForm) == "function") then return false end
    if not pcall(P.CancelShapeshiftForm) then return false end
    lastShiftAt = now
    return true
end

local function leaveForm(force)
    -- MEASURED on Forever 2026-11-29 (druid 60, owner's GM server, every form): casting the
    -- form we are in does NOT leave it. The client drops the form (UPDATE_SHAPESHIFT_FORM ->
    -- 0), the cast then SUCCEEDS and the server shifts us straight back in -- the recast this
    -- used to send held the druid in its form for good ("stuck in shapeshift form").
    -- Unlock("CancelShapeshiftForm") left Bear, Cat and Travel every time, so that is the way
    -- out, named form or not.
    local name = currentFormName()
    if name == "" then return false end
    local k = activeKind()
    local named = (type(name) == "string" and FORM_BY_NAME[name] ~= nil) or k == "bear" or k == "cat" or k == "moonkin"
    return cancelForm(force, named)
end
-- GRINDING IS HIDING FROM A PVP-FLAGGED ENEMY PLAYER (Settings > Combat, off by
-- default; aa/systems/flagged_response.lua): it put us in Cat Form and Prowl, so
-- out of combat the form is left alone until it lets go. Anything unreadable: no hold.
local function flaggedHold()
    local held = false
    pcall(function()
        local FR = AA and AA.FlaggedResponse
        held = (FR and FR.HoldsStealth and FR:HoldsStealth() == true) and true or false
    end)
    return held
end

-- Settle the form. Returns true when it spent the tick shapeshifting.
local function formStep(inCombat)
    if not inCombat and flaggedHold() then return false end
    local kind = activeKind()

    -- Travel and Aquatic cannot fight. Get out before anything else.
    if kind == "other" then
        if inCombat then return leaveForm() end

        -- === AQUATIC FORM IS NOT TRAVEL FORM ==============================
        --
        -- activeKind() answers "other" for both -- they are both in
        -- FORM_BY_NAME -- and the cancel below used to take both with it. That
        -- is pure damage: Aquatic Form is not driven by this bundle AT ALL
        -- (spells.lua lists it under "movement, which belongs to the mover"),
        -- and drc_travel_form ships OFF, so on the shipped defaults a druid
        -- swimming underwater was shifted out on the next out-of-combat tick and
        -- started drowning. With the box ON it was still cancelled the moment
        -- the character stopped swimming, which is mid-lake.
        --
        -- KEPT WHILE WE ARE IN THE WATER. AA.IsSwimming (aa/core/compat.lua)
        -- reads the unit's movement flags first -- MEASURED at 0x100000 on a
        -- druid sitting in a lake -- and falls back to the client's IsSwimming(),
        -- which MD/classic_beta/captures/api-capture.md confirms exists on this
        -- build. A read we could not make AT ALL leaves `swimming` nil and keeps
        -- the form: this is the branch where the wrong answer drowns us.
        --
        -- Confirmed-not-swimming still cancels, so a druid who ends up in
        -- Aquatic Form on dry land is not left there with the buffs and the
        -- top-up heal blocked for the rest of the session.
        -- ONLY A LITERAL `false` COUNTS AS "NOT SWIMMING", which is the right shape
        -- and does NOT deliver the protection this used to claim. MEASURED
        -- 2026-09-27, and worth writing down rather than leaving as a comfortable
        -- belief: AA.IsSwimming (aa/core/compat.lua:174-190) CANNOT ANSWER NIL. When
        -- movementFlags are unreadable or look like a coordinate it ends in
        -- `AA.SafeBool(false, _G.IsSwimming)`, and safeBool (aa/core/taint.lua:
        -- 118-124) returns its DEFAULT -- false -- for a pcall failure, a secret
        -- value and a nil alike; compat.lua:128 documents that choice in as many
        -- words ("Defaults FALSE when neither is readable"). SO AN UNREADABLE SWIM STATE
        -- ARRIVES HERE AS A CONFIRMED "DRY LAND" and Aquatic Form is cancelled
        -- underwater -- the nil-into-a-definite-negative, one layer down where this
        -- file cannot see it.
        --
        -- THE THREE-VALUED SHAPE IS KEPT ANYWAY, for two reasons: it costs nothing,
        -- and it is what makes the fix a one-line change in compat.lua rather than a
        -- rewrite here the day that reader learns to say "cannot tell". Fixing
        -- compat.lua is outside this bundle; both readers failing at once is the
        -- only way in, which on 1.60 is unlikely -- but it is not a protection this
        -- file provides today and it must not be read as one.
        if currentFormName() == "Aquatic Form" then
            local swimming
            pcall(function()
                if AA.IsSwimming then
                    local v = AA.IsSwimming("player")
                    if v == true or v == false then swimming = v end
                end
            end)
            if swimming == nil then
                pcall(function()
                    if IsSwimming then swimming = IsSwimming() and true or false end
                end)
            end
            if swimming ~= false then return false end
        end

        -- Out of combat, Travel Form is a choice SOMEBODY made -- the box, the
        -- mover, or the player's own keybind -- but only worth keeping while it is
        -- doing something. Standing still in it blocks the buffs and the top-up
        -- heal for no speed at all, so that is the one case that cancels.
        --
        -- THE TOGGLE GOVERNS ENTERING, NOT CANCELLING, and until 2026-09-27 the
        -- code disagreed with its own panel. This read
        -- `enabledOff("drc_travel_form") and player.moving`, and the box SHIPS OFF
        -- -- so the first half was false unconditionally and Travel Form was
        -- cancelled on the next out-of-combat tick even at a dead run. On 1.60
        -- Travel Form is a ground speed boost (class_spells.lua:1265, 783 at level
        -- 30), so a player who cast it themselves to get somewhere had it stripped
        -- from under them, and the tooltip only ever promised the rotation would
        -- not ENTER it. `player.moving` alone is what the panel describes:
        -- "Only entered while you are actually moving, and dropped the moment you
        -- stop".
        if player.moving then return false end
        return leaveForm()
    end

    local want = wantedKind(inCombat)
    if want == nil then return false end        -- inside the band: leave it be
    -- Cannot tell WHICH form: never cast a guess. But a form index that reads
    -- above 0 is still a form, and caster needs no name to get to (cancelForm).
    if kind == nil then
        if want == "caster" then return leaveForm() end
        return false
    end
    if kind == want then return false end

    -- === DO NOT SHIFT BACK INTO TROUBLE ==================================
    --
    -- emergency() leaves a melee form to make a heal possible. Without this
    -- guard the very next tick shifts straight back in -- the mana band still
    -- says melee, because being out of mana is why we were in bear -- and the
    -- tick after that leaves again. drc_shift_gap bounds how fast that spins but
    -- does not stop it, and each turn of it costs the shift's mana and a global
    -- while something is beating on us at low health.
    --
    -- So while the emergency threshold is breached, entering a form that cannot
    -- heal is refused outright. Leaving one is never refused.
    if want ~= "caster" and enabled("drc_shift_to_heal") then
        local hp = playerHp()
        if hp ~= nil and hp <= number("drc_emergency_hp", 30) then return false end
    end

    if want == "caster" then return leaveForm() end
    if want == "bear" then return shiftTo((bearSpell())) end
    if want == "cat" then return shiftTo(S.catForm) end
    if want == "moonkin" then return shiftTo(S.moonkinForm) end
    return false
end

-- === WHO IS ATTACKING US ===============================================
--
-- Lifted from the mage bundle, which lifted it from the warlock: nameplates are
-- the only source of a unit TOKEN for an arbitrary nearby mob on this client
-- (object-manager entries carry no token, and ObjectTarget does not exist here).
-- The plate field is `unitToken` on 1.60, not retail's `namePlateUnitToken`;
-- both are read.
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
    if not enabled("drc_engage_party") then return out end
    local n = 0
    pcall(function() n = C.GroupSize() or 0 end)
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

-- HAS SOMETHING CLOSED ON ME? The melee-proxy question, and deliberately not the
-- same question as nearbyAdds() -- that one is a COUNT, for deciding whether AoE
-- is worth a global, and a count of 0 is a perfectly good reason not to fire
-- Hurricane. "Nothing is on me" is a much stronger claim, and neither of the two
-- readers here can always make it:
--
--   nearbyAdds()     nil when the object manager cannot be counted at all
--   beingAttacked()  nil when nameplates are unreadable (the cvar is off)
--
-- So: a positive count settles it; otherwise the nameplates get asked, and if
-- THEY cannot tell either the answer is YES. Failing open costs one Entangling
-- Roots or one Nature's Grasp that was not needed. Failing closed silently
-- removed both from the rotation, which is the bug this exists to prevent.
local function closedOnMe(adds)
    if type(adds) == "number" and adds >= 1 then return true end
    local attacked = beingAttacked()
    if attacked == nil then return true end
    return attacked
end

-- Is the current target hitting somebody else in the party rather than us? The
-- only question Growl needs, and the reason Growl is not simply "taunt things".
local function targetOnParty()
    if not enabled("drc_engage_party") then return false end
    local onMe = false
    pcall(function() onMe = UnitIsUnit("targettarget", "player") and true or false end)
    if onMe then return false end

    local n = 0
    pcall(function() n = C.GroupSize() or 0 end)
    if n <= 1 then return false end
    local members = n - 1
    if members > 4 then members = 4 end
    for i = 1, members do
        local hit = false
        pcall(function()
            hit = UnitIsUnit("targettarget", "party" .. i) and true or false
        end)
        if hit then return true end
    end
    return false
end

-- Only turn the character when something is actually on us. nil (or the toggle
-- off) leaves the framework's default always-face behaviour alone, so an
-- unreadable answer can never stall the rotation.
C.ShouldFace = function()
    if not enabled("drc_face_when_attacked") then return nil end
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
    local secs = number("drc_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- === AUTO ATTACK =======================================================
--
-- NOTHING ELSE IN THIS FILE STARTS ONE, and on a druid that is not a cosmetic
-- gap. targetUnit() above calls P.TargetUnit and nothing more, so on the
-- rotation's own drc_auto_engage path the character selects a mob and never
-- swings at it. Three places then break:
--
--   bear    rage comes almost entirely from swinging, and the only strike is
--           gated on having rage (drc_maul_rage). No swing, no rage, no Maul --
--           one Enrage's worth per cooldown and idle in between.
--   cat     energy regenerates either way, but the whole point of the auto mana
--           band is "autoattacking in a form beats standing still".
--   caster  under drc_mana_floor every casterCombat branch is closed and the
--           function returns false with no fallback whatsoever.
--
-- Masked when the bot engages through aa/systems/pve_targeting.lua, which does
-- call StartAttack -- which is also the evidence that the call is the right one
-- and that it INITIATES rather than toggles.
--
-- NOT A CAST AND NOT A GLOBAL, so it returns nothing and never consumes the
-- tick -- it is called on the way past. RATE LIMITED and re-armed on a target
-- change, because calling it ten times a second is noise on the wire for
-- nothing. Lifted from the shaman bundle, which has the same shape for the same
-- reason.
--
-- THE DECISION IS NOW C.StartAttack(target) (framework). It refuses without a
-- living enemy target, when the target is KNOWN to be out of melee range (nil,
-- "could not read a position", does not refuse: StartAttack on something
-- slightly out of reach costs nothing, while refusing on unknown would leave us
-- standing there), while already auto-attacking, while a retreat is running, and
-- within 2 s of the last command at that target. Only the toggle stays here.
local function attackIfNeeded()
    if not enabled("drc_auto_attack") then return end
    C.StartAttack(target)
end

-- === EMERGENCIES =======================================================
--
-- One health threshold, three answers, cheapest first. Barkskin costs a global
-- and nothing else and works in EVERY form; Frenzied Regeneration keeps the bear
-- armour that got us this far and only costs rage; leaving the form costs the
-- shift's mana, the global and the whole rage bar, and is the only one of the
-- three that makes a heal possible at all.
local function emergency()
    local hp = playerHp()
    if hp == nil then return false end
    if hp > number("drc_emergency_hp", 30) then return false end

    if enabled("drc_barkskin") and S.barkskin:Known()
        and buffMissing(S.barkskin) and S.barkskin:Cast(player) then
        return true
    end

    local kind = activeKind()

    if kind == "bear" and enabled("drc_frenzied_regen") and S.frenziedRegen:Known() then
        -- Rage IS the heal here, so an empty bar makes it a wasted global. An
        -- unreadable bar is allowed through: one refused cast is cheaper than
        -- never healing.
        local r = rageNow()
        if (r == nil or r > 0) and S.frenziedRegen:Cast(player) then return true end
    end

    -- THE DRUID'S ACTUAL PANIC BUTTON. In Bear or Cat there is no heal, no root
    -- and no escape -- shifting out is the whole of the option set, and it is
    -- why drc_shift_to_heal ships on. Moonkin counts too: it can nuke and it
    -- cannot heal.
    -- FORCED PAST drc_shift_gap. See shiftTo: the slider is presented as the
    -- anti-churn backstop, and letting it hold this shift for up to ten seconds
    -- is how a bear at 15% health dies with a full heal bar available.
    if enabled("drc_shift_to_heal") and kind ~= nil and kind ~= "caster" then
        if leaveForm(true) then return true end
    end
    return false
end

-- === HEALING ===========================================================
--
-- Three heals with three different costs, so they are ordered by how much
-- trouble you are in rather than by size. Healing Touch has the LOWEST
-- threshold despite being the biggest, because its cast time is long enough that
-- a mob in melee interrupts it repeatedly -- it is the emergency heal and the
-- between-fights heal, and the wrong answer everywhere in between.
--
-- Rejuvenation is checked against its own aura: it heals over twelve seconds, so
-- re-applying it while it ticks throws the remainder away. The direct heals need
-- no such check -- the global cooldown is what stops them chaining, and if the
-- health is still low after one lands then casting another is correct.
local function healSelf(inCombat)
    local hp = playerHp()
    if hp == nil then return false end
    if not canHeal() then return false end
    -- CAST-TIME HEALS NEED US STANDING STILL (owner, 2026-10-20: "druid keeps
    -- trying to spam cast healing touch"). Moving cancels the cast, and the
    -- quest engine walks between pulls, so Healing Touch was started and broken
    -- once a second for as long as the walk lasted. Rejuvenation is instant.
    local still = not player.moving

    if not inCombat then
        -- Topping up SPENDS MANA THAT WOULD OTHERWISE COME BACK ON ITS OWN while
        -- eating. Worth it before a pull, which is the only time this runs.
        if still and enabled("drc_heal_ooc") and hp < number("drc_heal_ooc_hp", 90) then
            if S.healingTouch:Cast(player) then return true end
        end
        return false
    end

    if still and enabled("drc_healing_touch") and hp <= number("drc_healing_touch_hp", 35) then
        if S.healingTouch:Cast(player) then return true end
    end
    if still and enabled("drc_regrowth") and hp <= number("drc_regrowth_hp", 55) then
        if S.regrowth:Cast(player) then return true end
    end
    if enabled("drc_rejuv") and hp <= number("drc_rejuv_hp", 75)
        and buffMissing(S.rejuvenation) then
        if S.rejuvenation:Cast(player) then return true end
    end
    return false
end

-- === THE CASTER ROTATION ===============================================
--
-- The guide's spec, with the pieces it does not mention slotted where their cost
-- puts them rather than where their damage would.
local function rootsWanted(adds)
    if not enabled("drc_roots") then return false end
    if not S.entanglingRoots:Known() then return false end

    -- A 1.5 second cast and real mana. Spending both on something that dies to
    -- the next Wrath is worse than taking one more melee swing. An UNREADABLE
    -- target health does not block it -- refusing on "cannot tell" would
    -- silently disable the guide's own rotation step.
    local thp = targetHp()
    if thp ~= nil and thp < number("drc_roots_min_hp", 35) then return false end

    if not dotNeeded(S.entanglingRoots) then return false end

    -- NOT WITH TWO ON US, AND NOT WITH THE LAST OF THE MANA (2026-12-01, Daemonic,
    -- Tauren L8, death 3): a Prairie Stalker and a Prairie Wolf closed together;
    -- Roots went on BOTH at 50 mana each -- 100 of a 185 bar -- while the engine
    -- stood and fought ("fights from range -- no drag, fighting here"), so neither
    -- root bought distance, Wrath broke them, mana read 0 by the second Moonfire
    -- and the character died at full kill time with nothing left to heal with. A
    -- root is a kite tool; with a second mob on us there is no kite, and a root
    -- that takes the bar under the floor costs the whole fight.
    if (adds or 0) >= 2 then return false end
    if not manaAbove(number("drc_roots_min_mana", 50)) then return false end

    -- REACTIVE waits until the target is inside the melee radius; the guide's
    -- own order roots immediately. Either way the rotation keeps nuking the
    -- rooted target, which breaks it, and the root goes back up -- that is what
    -- the guide asks for in as many words.
    if setting("drc_roots_mode", "pull") == "pull" and not closedOnMe(adds) then
        return false
    end
    return true
end

local function casterCombat(adds)
    local count = adds or 0
    local floor = number("drc_mana_floor", 20)
    local manaOk = manaAbove(floor)

    -- OUT OF MANA IN CASTER FORM IS STILL A FIGHT. Every branch below is gated
    -- on manaOk, so an explicit caster under drc_mana_floor used to return false
    -- and do nothing at all for the rest of the fight. The swing is free.
    if not manaOk then attackIfNeeded() end

    -- NATURE'S GRASP FIRST, and only with something on top of us. Instant, so it
    -- costs no cast time at the one moment cast time is what is killing you.
    -- Burning it on an empty field means not having it when two things arrive.
    if enabled("drc_natures_grasp") and closedOnMe(adds) and S.naturesGrasp:Known()
        and buffMissing(S.naturesGrasp) and S.naturesGrasp:Cast(player) then
        return true
    end

    -- Faerie Fire pays back into PHYSICAL damage, so for a caster it is nearly
    -- free upkeep and for the melee forms it is real. Applied once, checked
    -- across every rank so it is not re-applied over somebody else's.
    if enabled("drc_faerie_fire") and manaOk and dotNeeded(S.faerieFire) then
        if S.faerieFire:Cast(target) then return true end
    end

    -- HURRICANE IS GROUND-TARGETED AND CHANNELLED: AoECast, not Cast, and it
    -- must not be re-issued while it runs or the channel restarts and never
    -- lands a tick.
    if enabled("drc_aoe") and manaOk and S.hurricane:Known()
        and count >= number("drc_aoe_min_adds", 3)
        and not player.channeling then
        if S.hurricane:AoECast(target) then return true end
    end

    if rootsWanted(adds) and manaOk then
        if S.entanglingRoots:Cast(target) then return true end
    end

    if enabled("drc_moonfire") and manaOk
        and livesAtLeast(number("drc_dot_min_ttd", 6)) and dotNeeded(S.moonfire) then
        if S.moonfire:Cast(target) then return true end
    end

    -- MOONFIRE IS THE ONLY INSTANT DAMAGE A CASTER DRUID HAS, so it is also the
    -- only thing to do while moving -- every other nuke has a cast time and
    -- movement cancels it.
    --
    -- THE DIFFERENCE FROM THE BRANCH ABOVE IS THE TIME-TO-DIE GATE, which this
    -- one does not apply: while running you cannot cast anything else at all, so
    -- a dot on something that dies early still beats nothing. It is NOT a
    -- free-refresh branch -- it still waits for the dot to be confirmed gone,
    -- because at a global and 40-odd mana a clipped Moonfire every 1.5 seconds
    -- would empty the bar in a single kite.
    if enabled("drc_moonfire_moving") and manaOk and player.moving
        and dotNeeded(S.moonfire) then
        if S.moonfire:Cast(target) then return true end
    end

    if enabledOff("drc_insect_swarm") and manaOk and S.insectSwarm:Known()
        and livesAtLeast(number("drc_dot_min_ttd", 6)) and dotNeeded(S.insectSwarm) then
        if S.insectSwarm:Cast(target) then return true end
    end

    -- STARFIRE AS AN OPENER ONLY. A target above the health threshold has not
    -- been hit yet, so it is still at range and the long cast is safe. An
    -- UNREADABLE target health does not count as full here -- that is the one
    -- place in this file where unknown blocks rather than allows, because the
    -- expensive mistake is a three-second cast with a mob chewing on you.
    if enabled("drc_starfire") and manaOk and S.starfire:Known() then
        local thp = targetHp()
        if thp ~= nil and thp >= number("drc_starfire_hp", 90) then
            if S.starfire:Cast(target) then return true end
        end
    end

    if enabled("drc_wrath") and manaOk then
        if S.wrath:Cast(target) then return true end
    end
    return false
end

-- === THE BEAR ROTATION =================================================
local function bearCombat(adds)
    local count = adds or 0

    -- THE BEAR'S DAMAGE AND ITS RAGE BOTH COME FROM THE SWING. Nothing else in
    -- this file starts one, and Maul is gated on rage the swing is what earns:
    -- without this a bear lands roughly one Maul per Enrage cooldown and spends
    -- every other tick doing nothing at all. Costs no global, so it is first.
    attackIfNeeded()

    -- FERAL CHARGE ONLY ON A DISTANCE WE CAN ACTUALLY READ. The framework
    -- answers 999 when the object manager has no entry, and a charge aimed at a
    -- position we invented either fails or throws us somewhere we did not mean
    -- to go. Its band is 8 to 25 yards.
    if enabled("drc_feral_charge") and S.feralCharge:Known() then
        local d = target.distance
        if type(d) == "number" and d >= 8 and d <= 25 then
            if S.feralCharge:Cast(target) then return true end
        end
    end

    if enabledOff("drc_growl") and S.growl:Known() and targetOnParty() then
        if S.growl:Cast(target) then return true end
    end

    -- The only interrupt this class has. target.interruptible answers TRUE on an
    -- unreadable flag, deliberately (see the framework) -- a levelling druid
    -- wants every cast stopped, and a wasted Bash is cheaper than a landed
    -- Frostbolt. C.ShouldInterrupt is casting OR channelling and not known
    -- un-interruptible (target.casting alone is nil during a channel).
    if enabled("drc_bash") and S.bash:Known() and C.ShouldInterrupt(target) then
        if S.bash:Cast(target) then return true end
    end

    local r = rageNow()
    local rageFloor = number("drc_maul_rage", 15)
    local addFloor = number("drc_aoe_min_adds", 3)

    if enabledOff("drc_demo_roar") and count >= addFloor
        and dotNeeded(S.demoralizingRoar) then
        if S.demoralizingRoar:Cast(player) then return true end
    end

    -- TWO SWITCHES, NOT ONE: drc_aoe is "do I ever want AoE" and drc_swipe is
    -- "do I want this one". Swipe hits in FRONT, so it is cast at the target and
    -- the framework turns us for it.
    if enabled("drc_aoe") and enabled("drc_swipe") and count >= addFloor then
        if S.swipe:Cast(target) then return true end
    end

    if enabled("drc_lacerate") and S.lacerate:Known()
        and livesAtLeast(number("drc_dot_min_ttd", 6)) and dotNeeded(S.lacerate) then
        if S.lacerate:Cast(target) then return true end
    end

    -- ENRAGE REDUCES ARMOUR, which is a real cost in the form whose job is not
    -- dying -- so it is only used at the one moment the bear has nothing else to
    -- do with a global: not enough rage to strike with.
    if enabled("drc_enrage") and S.enrage:Known() and r ~= nil and r < rageFloor then
        if S.enrage:Cast(player) then return true end
    end

    -- MANGLE OVER MAUL WHERE IT EXISTS -- same slot, strictly better, so it is
    -- resolved here rather than being a second box the user could get wrong.
    --
    -- TWO ATTEMPTS, NOT ONE, AND THE SECOND ONE IS THE POINT. This was a single
    -- `local strike = (S.mangle:Known() and S.mangle) or S.maul`, with a comment
    -- claiming that a refused Mangle let "Maul take the branch". It did not:
    -- picking the spell and casting it were the same expression, so a refusal
    -- ended the branch and bearCombat returned false with the bear striking
    -- NOTHING. Spell:Cast refuses through Castable (aa/classic/framework.lua:
    -- 1312-1318) on Cooldown() > 0, Usable() false and out of range, and again on
    -- Immune -- so the frequent case was never the exotic cat-only Mangle it
    -- described: bear Mangle is a real four-rank trained chain on this build
    -- (aa/data/classic_beta/class_spells.lua:1227, 25/36/48/60) AND IT CARRIES A
    -- COOLDOWN WHERE MAUL HAS NONE, so from level 25 the bear landed one strike
    -- per Mangle cooldown and idled in between. Measured 2026-09-27.
    --
    -- RAGE THAT CANNOT BE READ COUNTS AS ENOUGH. Reading it as zero would look
    -- like a permanently starved bear and stop it attacking for the session.
    if enabled("drc_maul") and (r == nil or r >= rageFloor) then
        if S.mangle:Known() and S.mangle:Cast(target) then return true end
        if S.maul:Cast(target) then return true end
    end
    return false
end

-- === THE CAT ROTATION ==================================================
local function catCombat()
    -- Same reason as the bear: no other line in this file starts a swing, and
    -- Claw between energy ticks is not the cat's damage on its own.
    attackIfNeeded()

    local cp = comboPoints()
    local e = energyNow()
    local finishAt = number("drc_finish_cp", 4)
    -- ENERGY THAT CANNOT BE READ COUNTS AS ENOUGH, the opposite of the combo
    -- point default and for the same reason in reverse: an unknown read as zero
    -- looks like a permanently starved cat and stops the builder for ever, while
    -- one refused cast costs a tick.
    local energyOk = (e == nil or e >= number("drc_cat_energy", 30))
    local dotTtd = number("drc_dot_min_ttd", 6)

    if enabled("drc_tigers_fury") and S.tigersFury:Known() and energyOk
        and buffMissing(S.tigersFury) then
        if S.tigersFury:Cast(player) then return true end
    end

    -- RIP IS A BLEED, so it is gated on the dot time-to-die as well as on combo
    -- points: ripping something that dies in two seconds throws the whole
    -- finisher away, and a finisher is four builders.
    if enabled("drc_rip") and cp >= finishAt and S.rip:Known()
        and livesAtLeast(dotTtd) and dotNeeded(S.rip) then
        if S.rip:Cast(target) then return true end
    end

    -- Immediate damage instead of Rip's tail, so it is what the points are for
    -- once Rip is ticking -- or on anything too short-lived to bleed.
    if enabled("drc_ferocious_bite") and cp >= finishAt and S.ferociousBite:Known() then
        if S.ferociousBite:Cast(target) then return true end
    end

    if enabledOff("drc_rake") and S.rake:Known() and energyOk
        and livesAtLeast(dotTtd) and dotNeeded(S.rake) then
        if S.rake:Cast(target) then return true end
    end

    -- Capped against the CONFIGURED finisher threshold rather than a hardcoded
    -- 5: with the slider at 4 a cat sitting on 4 points must stop building and
    -- spend, or it banks a fifth point the finisher was never going to use.
    if enabled("drc_claw") and cp < finishAt and energyOk then
        if S.claw:Cast(target) then return true end
    end
    return false
end

-- === OUT OF COMBAT =====================================================
local function outOfCombat()
    -- BUFFS NEED A FORM THAT CAN CAST -- canCast(), NOT canHeal().
    --
    -- This was canHeal(), which is true in caster form ONLY, and Mark of the
    -- Wild and Thorns have nothing whatsoever to do with healing. canHeal is
    -- narrow on purpose and says so at its own definition: "Moonkin Form permits
    -- damage and forbids heals and resurrection". Both buffs are legal in
    -- Moonkin, which is exactly why canCast admits it.
    --
    -- THE CONSEQUENCE WAS TOTAL, not marginal. With drc_form = "moonkin",
    -- wantedKind(false) answers "moonkin" -- the always-caster rule above applies
    -- only to "auto" -- formStep leaves us there, and the old gate then never
    -- opened again for the rest of the session. An explicit-Moonkin druid never
    -- buffed at all, including out of combat, where the mana this gate was
    -- implicitly spending does not even matter.
    --
    -- It still does NOT shift to get a castable form. With Auto we are already
    -- in caster out of combat; with an explicit Bear or Cat the user asked to
    -- stay in form, and a shift each way to re-apply Thorns costs more mana than
    -- Thorns is worth. Bear and Cat therefore still go unbuffed -- said in the
    -- drc_form tooltip rather than left for the user to discover.
    if canCast() then
        -- GIFT OF THE WILD SUPERSEDES MARK OF THE WILD -- same slot, group
        -- version -- and either satisfies the other. Without the same-slot list,
        -- a druid who knows only Mark re-casts for ever under a party's Gift,
        -- and the weaker cast cannot replace it either.
        local mark = (S.giftOfTheWild:Known() and S.giftOfTheWild) or S.markOfTheWild
        if enabled("drc_motw")
            and buffMissing(mark, { S.giftOfTheWild, S.markOfTheWild }) then
            if mark:Cast(player) then return true end
        end
        if enabled("drc_thorns") and S.thorns:Known() and buffMissing(S.thorns) then
            if S.thorns:Cast(player) then return true end
        end
    end

    if healSelf(false) then return true end

    -- === AND IF THE FORM IS WHY THE HEAL DID NOT HAPPEN ==================
    --
    -- emergency() is only reached under `if inCombat` in the tick, so out of
    -- combat NOTHING shifted a heal-blocking form off. A Moonkin or a Bear
    -- standing still at 20% health did nothing at all: no heal, no shift, and no
    -- eating either, since a combat form blocks that too.
    --
    -- ONLY INSIDE THE EMERGENCY BAND, and that bound is what makes it safe
    -- rather than a churn machine. formStep(false) runs BEFORE this function and
    -- would shift straight back on the next tick -- one shift each way for ever,
    -- never spending a tick on the heal -- except below drc_emergency_hp, where
    -- formStep already refuses to ENTER a form that cannot heal. So this is the
    -- one band in which leaving is stable. Above it, an explicit melee form goes
    -- untopped-up, which the drc_form tooltip now states.
    --
    -- Not forced past drc_shift_gap, unlike emergency()'s: out of combat nothing
    -- is hitting us, so the gap costs seconds rather than a life.
    if enabled("drc_shift_to_heal") and enabled("drc_heal_ooc") then
        local kind = activeKind()
        if kind == "bear" or kind == "cat" or kind == "moonkin" then
            local hp = playerHp()
            if hp ~= nil and hp <= number("drc_emergency_hp", 30) then
                if leaveForm() then return true end
            end
        end
    end

    -- PROWL IS CHECKED AS A BUFF, not as a form -- GetShapeshiftForm does not
    -- report stealth, only the shapeshift. If the aura read ever fails this
    -- toggles stealth on and off between mobs, which is why it ships OFF and why
    -- it is confined to out of combat, where the cost of that is a slower walk
    -- rather than a lost fight.
    -- Never while Grinding hides from a flagged player (flaggedHold): its Prowl is its own,
    -- and a second cast would toggle it off.
    if enabledOff("drc_prowl") and S.prowl:Known() and activeKind() == "cat"
        and not flaggedHold() and buffMissing(S.prowl) then
        if S.prowl:Cast(player) then return true end
    end

    -- TRAVEL FORM BLOCKS COMBAT, so it is only ever entered out of combat, only
    -- while actually moving, and only from a caster form -- entering it from bear
    -- would be two shifts for one speed boost.
    if enabledOff("drc_travel_form") and S.travelForm:Known() and player.moving
        and activeKind() == "caster" then
        if shiftTo(S.travelForm) then return true end
    end
    return false
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off
-- when the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = { ["Entangling Roots"] = "drc_roots", Moonfire = "drc_moonfire" }
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

-- OPEN ON A TARGET WE ARE CLOSING ON (issues 16 and 18: "it waits for the mob
-- to attack first, and for 20 s does nothing"). Out of combat the tick only did
-- its buffs and returned, so a caster druid never cast at the mob it was walking
-- up to; the fight began when the mob reached it. A live hostile within
-- OPEN_RANGE_YD skips the housekeeping and falls to the damage list. A distance
-- that will not read (nil, or 999) is not "close": the buffs run as before.
-- CASTER FORMS ONLY (canCast): a druid kept in Bear or Cat walks to melee as
-- before and starts the fight on contact, so its form is not disturbed here.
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
    if not (type(d) == "number" and d < 999 and d <= OPEN_RANGE_YD) then return false end
    return canCast()
end

druid:Init(function()
    noteTargetChange()

    -- === ENGAGE =========================================================
    -- Before the combat gate: when a party member pulls we are not in combat
    -- yet, and that is exactly when a target should be picked.
    local engageMob
    if enabled("drc_auto_engage") then
        engageMob = findAttacker(defendTokens())
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    local inCombat = player.combat or (engageMob ~= nil)

    -- === SURVIVAL FIRST =================================================
    -- Above the target guard, because being beaten on with nothing selected is
    -- exactly when it matters, and above the form step, because Barkskin and
    -- Frenzied Regeneration are the two answers that do NOT cost a shift.
    if inCombat and emergency() then return end

    if not player.combat and not engageMob and not closingOnFoe() then
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a
        -- definite not-mounted lets upkeep through (nil counts as mounted). That
        -- covers the form shift too: shifting off a mount is a dismount.
        if player.mounted ~= false then return end
        if formStep(false) then return end
        outOfCombat()
        return
    end

    if healSelf(true) then return end

    -- === SETTLE THE FORM ================================================
    -- After the heal, because a heal is why we would be leaving a form, and
    -- before the rotation, because the form decides which rotation exists.
    if formStep(true) then return end

    if not (target.exists and target.enemy) or target.dead then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    local adds = nearbyAdds()

    -- WHICH ROTATION? The form we are actually in. When that cannot be read, the
    -- form we ASKED for, because formStep has already tried to put us there --
    -- defaulting to caster while in bear would run a list of spells that are all
    -- illegal and cast nothing at all.
    --
    -- If neither answers (the auto band has no opinion AND the form is
    -- unreadable) the caster list runs, because canCast below has then said that
    -- spells are either legal or unknowable, and one refused cast is cheaper than
    -- a tick that does nothing.
    local kind = activeKind()
    if kind == nil then kind = wantedKind(true) end

    if kind == "bear" then
        bearCombat(adds)
    elseif kind == "cat" then
        catCombat()
    elseif canCast() then
        casterCombat(adds)
    end
end)

return druid
