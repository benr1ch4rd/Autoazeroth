-- Paladin Levelling (Classic) -- actor.lua
--
-- Built for a character levelling from 1, so most branches below are dark on day
-- one and wake up on their own as spells are trained. Spell:Known() is what gates
-- them -- an unlearned spell is a branch that does not fire, never an error --
-- and binding by NAME means each one tracks its own rank chain (Holy Light has
-- nine real ranks on this build, Holy Strike eight, Seal of Righteousness eight).
--
-- === WHAT THIS SPEC ACTUALLY IS ON THIS BUILD ===========================
--
-- Not a vanilla paladin, and not an auto-attack bot either. Wowhead's level-20
-- Retribution overview for Forever says the change out loud: Holy Strike is "a
-- new baseline instant melee attack, available from level 6", Consecration is
-- "now a baseline spell trained at level 20", and "Judgement no longer consumes
-- your active Seal". The net effect, in its words, is "a spec that finally has a
-- real rotation and identity, instead of an 'auto-attack bot' under Vanilla WoW
-- systems".
--
-- So unlike the shaman bundle next door, this one really is a priority list. The
-- rotation both guides describe is small enough to quote in full:
--
--   keep a Seal up at all times
--   Judgement on cooldown
--   Holy Strike on cooldown
--   Consecration on more than one enemy (expensive)
--   Exorcism on cooldown against Undead and Demons
--   Hammer of Justice on anything dangerous
--   Holy Light to stay alive
--
-- Everything else in this file is either upkeep (aura, blessing, shields),
-- survival, or an ability that does not exist yet at the current cap and is
-- Known()-gated until it does.
--
-- === THE SEAL IS NOT CONSUMED, SO UPKEEP IS A TIMER =====================
--
-- This is the single most load-bearing fact in the file and it cannot be read out
-- of any DB2 in the repo. Vanilla's Judgement spends the seal; this build's does
-- not. Seal upkeep is therefore driven by Spell:BuffRemains against a refresh
-- window, NOT by "re-seal after judging" -- which would have burned one global
-- every ten seconds, for ever, on a class whose mana is its health pool.
--
-- === THE ORDER =========================================================
--
--   always          emergency heal -- ABOVE targeting, above the combat split,
--                   above everything. It stops a cast in flight to do it.
--                   then the panic buttons: Divine Protection, Divine Shield,
--                   Blessing of Protection, Lay on Hands
--                   then engage whatever is attacking me or my party
--   out of combat   aura -> blessing -> Horn -> Righteous Fury -> Inspiration
--                   Exemplar -> Sacred Shield -> resurrect -> top up my health
--                   -> heal the party -> seal (pre-pull, or always if you asked)
--                   -> pull
--   in combat       seal -> aura -> Sacred Shield -> start auto attack
--                   -> interrupt (Rebuke, then Hammer of Justice)
--                   -> Repentance on a second attacker (off by default)
--                   -> Hammer of Justice on a runner
--                   -> party cooldowns (Divine Sacrifice, Blessing of Sacrifice)
--                   -> heal the party -> Avenging Wrath
--                   -> the judgement-debuff swap (off by default)
--                   -> Judgement -> Holy Strike -> Consecration -> Divine Storm
--                   -> Hammer of the Righteous -> Holy Shock -> Exorcism
--                   -> Hammer of Wrath -> Holy Wrath -> Light's Vigil
--
-- === BOUND BUT NOT DRIVEN, AND WHY =====================================
--
-- (UPDATE: Purify and Cleanse ARE NOW DRIVEN -- see runCleanse, which reads
--   Unit.dispellable. The paragraph below is the historical reasoning.)
-- Purify and Cleanse. THIS CLIENT CANNOT TELL US A DEBUFF'S DISPEL TYPE. The
--   framework's aura list carries { id, stacks, name } and no school, and the
--   dispel data in aa/data/classic_beta/lists_pvp.lua is generated from PLAYER
--   spells ("gen = db2:dispel") so it cannot classify a mob's debuff. A cure
--   driven off that either never fires or fires at every debuff. BOTH GUIDES
--   RECOMMEND THESE BUTTONS -- Wowhead calls the utility kit "your primary
--   strength" and names Cleanse first -- and both are talking to a human who can
--   read the debuff. Same position the priest bundle takes on Dispel Magic.
-- Blessing of Freedom. Same wall, from the other side: its trigger is "I am
--   slowed or rooted", which is a debuff TYPE. It gets no GUI control at all,
--   because a toggle for a branch with no trigger is worse than no toggle.
-- Turn Undead. A fear (lists_pvp: type = "cc", dr = "fear"), so our own next
--   swing breaks it. The priest bundle refuses Shackle Undead for this reason and
--   the mage bundle binds Polymorph and never fires it.
-- Divine Intervention. It KILLS THE PALADIN to save somebody else, on an hour
--   cooldown. No rule should ever press that automatically.
-- The five Greater Blessings. Never cast -- they are passed as `extra` to
--   Spell:BuffMissing so a raid's Greater Blessing of Might satisfies our
--   Blessing of Might check. Without that we would try to overwrite a stronger
--   buff the server refuses to replace, on every tick, for ever. That is the
--   exact bug BuffMissing's `extra` parameter was added for.
--
-- === WHAT IS NOT BOUND AT ALL, NAMED SO IT READS AS A DECISION ==========
--
-- Righteous Judgement, Improved Judgement, Lasting Judgement, Improved Seal of
-- Fury, Improved Concentration Aura, Enhanced Blessings, Anticipation, Precision,
-- Vindication, Pursuit of Justice, Unyielding Faith, Eye for an Eye, Holy Power,
-- Exorcist, Twist of Light and Touch of the Grave all resolve as paladin names
-- and all measure as PASSIVES -- no cooldown, no power cost, no duration and no
-- cast time. Icy Veins confirms one of them from the other direction: Touch of
-- the Grave "gives you a chance to deal damage and heal for the damage dealt",
-- i.e. a proc, not a button. Summon Warhorse and Summon Charger are mounts and
-- the bot has its own mounting system. Sense Undead is a tracking toggle.
-- Judgement of Righteousness, Judgement of Fury and Judgement of Martyrdom are
-- not bound because spell_data gives them no duration, so they leave no aura and
-- a debuff reader would have nothing to read; see spells.lua.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Paladin levelling cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Paladin levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- Party units come from the framework (C.party, built once there); the group
-- size comes from C.GroupSize().

-- Spec is a STUB on Classic: 1.60 has no specialisations at all, and
-- Actor:Enabled() only ever compares the CLASS token, so this number is never
-- read by anything. It is not an attested spec index and must not be mistaken
-- for one. Same shape as the priest bundle next door.
local CLASSIC_SPEC = 1

local paladin = C.Actor:New({ spec = CLASSIC_SPEC, class = "paladin" })

-- === SETTINGS ==========================================================
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read captures the default
-- for the life of the session and the user's control then silently does nothing.
-- Same three helpers as the shaman, druid, priest and warlock bundles, so the
-- bijection gate recognises them (it looks for `local function f(key, ...)` whose
-- body indexes `settings[key]`).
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
-- ...and its opposite, for the twelve controls that ship OFF. Same reasoning in
-- reverse: absent must mean the SHIPPED default, not true.
--
-- KEEP THIS IN STEP WITH gui.lua. The default lives in two places -- the
-- declaration the panel paints and the fallback the rotation reads when no
-- settings table was ever built (never built, or nil'd by Bridge:UnloadRotation)
-- -- and a rotation that behaves differently from the box the user is looking at
-- is the worst of both. OFF here: pal_seal_ooc, pal_lights_vigil,
-- pal_blessing_of_protection, pal_heal_party, pal_blessing_of_sacrifice,
-- pal_divine_sacrifice, pal_blessing_party, pal_blessing_combat,
-- pal_righteous_fury, pal_inspiration_exemplar, pal_repentance,
-- pal_emergency_concentration.
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- === SAY WHAT YOU ARE DOING ============================================
--
-- The WHY behind a decision, through the framework's Classic.Trace: to chat
-- when Settings > Combat > "Rotation debug" is on, to the log file when it is
-- off. The framework already reports every cast this bundle issues (what, at
-- whom, with what selected); these lines add the reasoning.
--
-- `key` + `every` throttle a line that would otherwise repeat on every tick.
local function dbg(key, every, fmt, ...)
    if C.Trace then C.Trace("paladin:" .. key, every, fmt, ...) end
end

local function unitName(token)
    local name
    pcall(function() name = UnitName(token) end)
    return type(name) == "string" and name or "?"
end

-- Launder a possibly-SECRET engine value into a plain number, or nil.
--
-- NOT plain tonumber, and NOT a `type(v) == "number"` fast path: aa/core/taint.lua
-- records the measurement that kills both -- type() returns "number" FOR A SECRET,
-- and tonumber(secret) returns nil, which silently turns a real value into a
-- default. THE PROJECT HELPER FIRST (AA.UnwrapNum, aa/core/taint.lua), with the
-- issecretvalue/secretunwrap pair kept only as a fallback for the case where a
-- rotation chunk loads before taint.lua has published it.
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

-- === MANA FLOORS FAIL OPEN =============================================
--
-- player.mana is Unit.power, and aa/classic/framework.lua launders it the same way
-- Unit.hp is laundered: powerMax is `safeNum(UnitPowerMax, token) or 0`, and
-- Unit.power returns 0 when max <= 0. A REFUSED READ AND AN EMPTY BAR ARE
-- THEREFORE THE SAME 0, so a raw `player.mana < floor` reads "cannot tell" as
-- "empty" -- the house rule's own trap.
--
-- Eleven floors gate rungs in this file. A power read refused under combat taint
-- would otherwise answer 0% to all of them at once and switch the entire paladin
-- off while the panel still showed every box ticked.
--
-- UNREADABLE COUNTS AS ABOVE THE FLOOR. Every caller is a SPEND floor ("do I have
-- enough to be worth casting this?"), so failing open costs at worst one cast at a
-- genuinely low bar, and failing closed costs the rotation. Same direction and
-- wording as the shaman, druid and priest bundles.
local function manaAbove(floor)
    local m, max = player.mana, player.powerMax
    if type(m) ~= "number" or type(max) ~= "number" or max <= 0 then
        return true                     -- a nil is a question, not an empty bar
    end
    return m >= floor
end

-- === THE PAIRED-RANK PIN ===============================================
--
-- FOUR CHAINS ON THIS BUILD PAIR EVERY REAL RANK WITH A ZERO-COST TWIN at the
-- same level, and the framework's resolver walks a chain from the END and takes
-- the first id the spellbook confirms. The twin sits LAST at each level, so if the
-- client reports it known the rotation would cast the effect instead of the
-- spell. Measured 2026-09-30 through tools/agent.ps1 with
-- C_Spell.GetSpellPowerCost:
--
--   Holy Light      635 costs 35 / 19982 costs nil     ... 25292 / 1313352
--   Flash of Light  19750 costs 35 / 19993 costs nil   ... 19943 / 1313346
--   Holy Shock      20473 costs 225 / 25912, 25914 cost nil
--   Divine Storm    407778 cd 10s costs 46 / 407784 cd 0 costs nil
--
-- THIS GUARD IS SELF-DISABLING. It asks what the framework would cast and only
-- acts if that id has NO power cost, which is the positive signature of the
-- hazard. If resolution is already right it does nothing at all, and on any build
-- without the pairing it is dead weight and no more.
--
-- WHY IT WAS WRITTEN WITHOUT BEING ABLE TO TEST IT: the owner's character is a
-- Warlock, so no paladin spellbook could be read. Whether the zero-cost twins are
-- actually reported known is therefore UNKNOWN, and the emergency heal -- the
-- headline feature of this bundle -- is one of the four spells at risk. A guard
-- that costs nothing when it is unnecessary is the right trade against silently
-- casting a no-op in place of Holy Light.
--
-- `_fixedId` is the framework's own documented seam for pinning an id
-- (Classic.Spell(number) sets exactly this field), so nothing here is reaching
-- past an interface. 0 is the refusal sentinel: resolveId returns it, Known()
-- then asks the client about spell 0 and gets false, and the branch goes dark --
-- which is the correct answer when the only id we can resolve is one we have
-- positively measured as not being the spell.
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
            -- Start from the framework's own answer every time, so levelling out
            -- of a pinned rank re-opens the question instead of freezing it.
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
                    AA.Log:Warn("Rotation", "Paladin levelling: %s resolved to a zero-cost "
                        .. "variant (%s); pinned to %s. This is the paired-rank "
                        .. "hazard described in actor.lua.",
                        tostring(spell.name), tostring(plain), tostring(pick))
                end
            end
        end
    end
end

-- === HELPERS ===========================================================

-- Is this buff missing from us, counting EVERY rank and every same-slot spell?
--
-- UNKNOWN MEANS LEAVE IT ALONE. Spell:BuffMissing walks the whole rank chain and
-- counts an unreadable aura as present, so "missing" means every rank was
-- positively confirmed absent. Treating unknown as missing re-casts on every tick
-- and starves everything below -- and `player.buff(spell:Id())` is never written
-- here for the same reason: Id() is the ONE rank we would cast, which is not the
-- id of an aura somebody else applied.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

local function buffMissingOn(spell, unit, extra)
    if not spell or not spell.BuffMissing or not unit then return false end
    return spell:BuffMissing(unit, extra)
end

-- Seconds left on a buff of ours, or nil for "no rank of it is up". A present
-- aura whose timer cannot be read answers 0 from the framework, which is why the
-- seal refresh below distinguishes nil from 0 rather than comparing blindly.
local function buffSecs(spell)
    if not spell or not spell.BuffRemains then return nil end
    local left
    pcall(function() left = spell:BuffRemains(player) end)
    return left
end

-- Is one of OUR judgement debuffs on this unit, counting every rank?
--
-- Built from the two pieces that make BuffMissing work -- the rank chain, and
-- unit.debuffFrom, whose anyFrom counts an unreadable aura as PRESENT by
-- construction. So this answers TRUE when it cannot tell, which is the safe
-- direction for every caller here: the only thing gated on it is an optional seal
-- swap, and an unreadable target must not make us swap seals on a guess.
local function debuffPresent(spell, unit)
    if not spell or not spell.RankIds or not unit then return true end
    if not spell:Known() then return false end
    local ids = spell:RankIds()
    if not ids then return true end
    local present
    pcall(function() present = unit.debuffFrom(ids) end)
    return present ~= nil
end

-- How many hostiles are within the user's chosen radius?
local function meleeAdds()
    local ok, n = pcall(function() return C.enemies:Count(number("pal_aoe_range", 10)) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- Target health as a percentage, or nil when it cannot be read.
--
-- nil IS A QUESTION. Callers below each state which way they read it, and they do
-- not all read it the same way: a dot-shaped decision treats unknown as HIGH so
-- it still acts, while an execute window treats unknown as NOT low so a cooldown
-- is not thrown at a fabrication.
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

-- Distance to the target, or nil for "cannot tell".
--
-- Unit.distance answers 999 when the object manager has no entry, and 999 is a
-- SENTINEL rather than a measurement -- so it must not be read as "very far
-- away", which is precisely the reading that would make the pull fire at a mob
-- standing on top of us.
local function targetRange()
    local d = target.distance
    if type(d) ~= "number" or d >= 999 then return nil end
    return d
end

local function haveFoe()
    return (target.exists and target.enemy and not target.dead) and true or false
end

-- === SEALS =============================================================
--
-- ONE SLOT, SEVEN SPELLS, and the whole class hangs off keeping it filled. Both
-- guides open with the same instruction and this bundle's brief repeated it: keep
-- Seal of Righteousness up at all times in combat.
local function wantedSeal()
    local want = setting("pal_seal_pick", "righteousness")
    if want == "none" then return nil end
    -- 2026-11-10, tester sso866: "The ret pally rotation has no option to cast Seal
    -- of Command." It is the Retribution talent (spells.lua binds it by id 20375),
    -- so Known() is false until the talent is taken and the fall-through below hands
    -- an untalented character Righteousness instead of leaving it unsealed.
    -- NOTHING COMMAND-SPECIFIC WAS MEASURED ON THIS BUILD: no proc behaviour, no
    -- weapon-speed rule, no Judgement of Command. It rides the same timer upkeep as
    -- every other seal (30 s per spell_data, not consumed by Judgement) and the
    -- same refresh window; this file asserts no more about it than that.
    if want == "command" and S.sealCommand:Known() then return S.sealCommand end
    if want == "martyrdom" and S.sealMartyrdom:Known() then return S.sealMartyrdom end
    if want == "wisdom" and S.sealWisdom:Known() then return S.sealWisdom end
    if want == "light" and S.sealLight:Known() then return S.sealLight end
    if want == "justice" and S.sealJustice:Known() then return S.sealJustice end
    if want == "fury" and S.sealFury:Known() then return S.sealFury end
    if want == "crusader" and S.sealCrusader:Known() then return S.sealCrusader end
    if want == "righteousness" and S.sealRighteousness:Known() then
        return S.sealRighteousness
    end
    -- A PICK YOU HAVE NOT TRAINED FALLS BACK rather than leaving you unsealed,
    -- which is what makes "Seal of Wisdom" a harmless choice at level 12.
    if S.sealRighteousness:Known() then return S.sealRighteousness end
    return nil
end

-- Which seal is on us right now, if any -- asked per seal rather than as one
-- question, because there is no "any seal" aura to read.
local SEALS = nil
local function sealUp()
    if not SEALS then
        SEALS = { S.sealRighteousness, S.sealCrusader, S.sealFury, S.sealJustice,
                  S.sealLight, S.sealWisdom, S.sealMartyrdom, S.sealCommand }
    end
    for i = 1, #SEALS do
        local s = SEALS[i]
        if s:Known() and not buffMissing(s) then return true end
    end
    return false
end

-- === THE SEAL SLOT CAN BE LEASED ========================================
--
-- The optional judgement-debuff swap puts a DIFFERENT seal up for a moment, and
-- seal upkeep runs above it in the priority order. Without a lease that is a
-- guaranteed oscillation, and it is the shaman bundle's totem-slot bug exactly:
--
--   tick N    runJudgeMaintain casts Seal of the Crusader.
--   tick N+1  runSeal sees the CHOSEN seal missing and casts it straight back,
--             destroying the swap before a judgement ever went out.
--   tick N+2  runJudgeMaintain sees the debuff still absent and swaps again.
--
-- Two globals per cycle for the whole fight and the debuff never lands. So the
-- swap takes a short lease on the slot and upkeep stands aside while it holds.
-- The lease is released the moment the debuff is confirmed applied, so ordinary
-- upkeep restores the chosen seal on the very next tick.
local sealClaimUntil = -1
local SEAL_CLAIM_SECS = 5      -- seal lands, one judgement goes out, done

local function sealClaimed()
    return (((GetTime and GetTime()) or 0) < sealClaimUntil)
end

-- Cast the chosen seal when it is absent or inside the refresh window.
--
-- THE REFRESH WINDOW IS THE ONLY THING THAT RE-SEALS, because Judgement does not
-- consume the seal on this build. nil from buffSecs means no rank of it is up;
-- 0 means up with an unreadable timer, and that must NOT be read as "about to
-- lapse" or the rotation re-seals on every tick and starves everything below.
local function runSeal(force)
    local seal = wantedSeal()
    if not seal then return false end
    if sealClaimed() then return false end
    if not manaAbove(number("pal_seal_mana", 5)) then return false end

    if not player.combat and not force then return false end

    local left = buffSecs(seal)
    if left == nil then
        -- Nothing of ours is up. Confirm through BuffMissing as well, which is
        -- the check that counts an UNREADABLE aura as present -- without it a
        -- refused aura read would look like a missing seal for ever.
        if not buffMissing(seal) then return false end
    else
        local window = number("pal_seal_refresh", 4)
        if window <= 0 then return false end
        if left <= 0 then return false end          -- up, timer unreadable
        if left > window then return false end
    end
    return seal:Cast(player) and true or false
end

-- === AURA ==============================================================
--
-- One slot, permanent duration, so this is one global per login. AUTO IS DEVOTION
-- AURA on Icy Veins' advice -- "have an appropriate Aura active, usually Devotion
-- Aura" -- not on a guess about whether Retribution Aura out-damages armour.
local AURA_EXTRA = nil
local function wantedAura()
    local want = setting("pal_aura", "auto")
    if want == "none" then return nil end
    if want == "shadow" and S.shadowResistanceAura:Known() then return S.shadowResistanceAura end
    if want == "frost" and S.frostResistanceAura:Known() then return S.frostResistanceAura end
    if want == "fire" and S.fireResistanceAura:Known() then return S.fireResistanceAura end
    if want == "concentration" and S.concentrationAura:Known() then return S.concentrationAura end
    if want == "retribution" and S.retributionAura:Known() then return S.retributionAura end
    if want == "devotion" and S.devotionAura:Known() then return S.devotionAura end
    if S.devotionAura:Known() then return S.devotionAura end
    if S.retributionAura:Known() then return S.retributionAura end
    return nil
end

-- EVERY AURA COUNTS AS THE SAME SLOT, and that cuts both ways.
--
-- Checking only the chosen aura's own ranks would mean re-casting over an aura the
-- PLAYER put up by hand, on every tick, for ever. So the slot is treated as full
-- when ANY aura is in it -- which then creates the opposite problem: changing the
-- dropdown would do nothing at all, because the old aura still fills the slot and
-- an aura never expires to make room.
--
-- So a CHANGED CHOICE forces exactly one overwrite, the same shape as the shaman
-- bundle's imbue dropdown. nil means we have applied nothing this session and
-- therefore have no grounds to overwrite whatever is already up.
local lastAuraName = nil

-- CONCENTRATION FOR THE EMERGENCY HEAL (owner suggestion, 2026-12-01): with
-- pal_emergency_concentration ticked, runEmergencyHeal puts Concentration Aura up
-- in combat before the heal, so the mobs hitting us do not push the cast back.
-- concSwapped remembers that WE put it there, and runAura below puts the chosen
-- aura back once the emergency is over: health above the emergency line, or the
-- fight ended. An unreadable health keeps Concentration up -- a nil is a question,
-- and keeping the aura costs nothing while swapping too early costs the heal.
-- With the dropdown on "None" there is nothing to go back to, so it stays.
local concSwapped = false

local function emergencyOver()
    if not player.combat then return true end
    local hp = myHp()
    if hp == nil then return false end
    return hp > number("pal_emergency_hp", 35)
end

local function runAura()
    local aura = wantedAura()
    if concSwapped then
        if not emergencyOver() then return false end
        if not aura or aura == S.concentrationAura then
            concSwapped = false
            return false
        end
        if aura:Cast(player) then
            concSwapped = false
            lastAuraName = aura.name
            return true
        end
        return false
    end
    if not aura then return false end

    if lastAuraName and lastAuraName ~= aura.name then
        if aura:Cast(player) then
            lastAuraName = aura.name
            return true
        end
        return false
    end

    if not AURA_EXTRA then
        AURA_EXTRA = { S.devotionAura, S.retributionAura, S.concentrationAura,
                       S.fireResistanceAura, S.frostResistanceAura,
                       S.shadowResistanceAura }
    end
    if not buffMissing(aura, AURA_EXTRA) then return false end
    if aura:Cast(player) then
        lastAuraName = aura.name
        return true
    end
    return false
end

-- === BLESSINGS =========================================================
--
-- One blessing per target. The GREATER version of the same blessing occupies the
-- same slot and is STRONGER, so it is passed as `extra`: without that, a raid's
-- Greater Blessing of Might makes our check read "missing", we cast, the server
-- refuses to replace a stronger buff, and the rotation does nothing else for the
-- rest of the night.
local function wantedBlessing()
    local want = setting("pal_blessing", "auto")
    if want == "none" then return nil, nil end
    if want == "salvation" and S.blessingOfSalvation:Known() then
        return S.blessingOfSalvation, S.greaterSalvation
    end
    if want == "light" and S.blessingOfLight:Known() then
        return S.blessingOfLight, S.greaterLight
    end
    if want == "kings" and S.blessingOfKings:Known() then
        return S.blessingOfKings, S.greaterKings
    end
    if want == "wisdom" and S.blessingOfWisdom:Known() then
        return S.blessingOfWisdom, S.greaterWisdom
    end
    if want == "might" and S.blessingOfMight:Known() then
        return S.blessingOfMight, S.greaterMight
    end
    -- AUTO IS MIGHT, quoting Icy Veins: "Keep Blessing of Might or Blessing of
    -- Kings active on yourself". Might exists at 4 and Kings not until 20, so
    -- Might is the one that is always there.
    if S.blessingOfMight:Known() then return S.blessingOfMight, S.greaterMight end
    if S.blessingOfKings:Known() then return S.blessingOfKings, S.greaterKings end
    if S.blessingOfWisdom:Known() then return S.blessingOfWisdom, S.greaterWisdom end
    return nil, nil
end

-- === A "SELF" BLESSING IS NOT AIMED AT SELF =============================
--
-- Reported by testers on 1.10.0, the first build this bundle shipped in: the
-- blessing was cast on the paladin AND on everyone around them, over and over.
--
-- Spell:Cast(player) issues CastSpellByID(id) with NO unit -- the framework only
-- retargets for a token other than "player". The client then aims a helpful
-- spell at whatever friendly unit is SELECTED, and only falls back to the caster
-- when there is none. So with another player targeted the blessing landed on
-- THEM, our own buff still read missing, and the next tick cast it again -- on
-- whoever was selected by then.
--
-- So the self blessing WAITS while anything we cannot attack is selected. It is
-- upkeep, not an emergency: a few seconds late costs nothing, and a blessing on
-- a stranger is the bug. UNREADABLE COUNTS AS "SOMEBODY IS SELECTED" -- casting
-- on a guess is how the stranger gets blessed.
local function selfCastWouldLeak()
    local leak = true
    pcall(function()
        if not UnitExists("target") then leak = false return end
        if UnitIsUnit("target", "player") then leak = false return end
        if UnitCanAttack("player", "target") then leak = false return end
    end)
    return leak
end

-- === TWO SECONDS BETWEEN BLESSINGS =====================================
--
-- Owner, same report: "its double casting, so between casting BOM there needs
-- to be a slight delay, 2s". The aura is learned from the combat log, which
-- lands after the global cooldown has already let the next cast through, so the
-- check still read "missing" for that one tick. The gap is on EVERY blessing
-- cast, self or party, so a party is blessed one member every two seconds.
local BLESSING_GAP_SECS = 2
local lastBlessingAt = nil

local function blessingGapOpen()
    if not lastBlessingAt then return true end
    local now = (GetTime and GetTime()) or 0
    return (now - lastBlessingAt) >= BLESSING_GAP_SECS
end

local function castBlessing(bless, unit)
    if not bless:Cast(unit) then return false end
    lastBlessingAt = (GetTime and GetTime()) or 0
    return true
end

-- === A STRONGER BUFF ALREADY HOLDS THE SLOT =============================
--
-- Reported 2026-11-10 on a level 24 paladin: Blessing of Might was cast 90 times in
-- twenty minutes, every two seconds, and landed once. Every failing cast had CAMP
-- BENEFITS on the character (the one-hour buff from sitting at a player's campfire,
-- spell 1229741); the one cast that landed came after it was gone. The camp's
-- Lodestone grants melee attack power (+32 at tier 1, owner, same day) and its
-- tooltip reads "exclusive with Blessing of Might" -- exclusive, not merely weaker,
-- so a Might of ANY rank can be refused. The refused cast spends no mana and the
-- aura read says "Might missing" again on the next tick. Nothing here noticed a
-- cast that did not take.
--
-- TWO GUARDS, because only one of them can be certain:
--   1. KNOWN CASE. Camp Benefits is on us and what this Might rank grants is no more
--      than the camp's +32: skip the self blessing. The grant is read off the
--      client's own tooltip ("increasing melee attack power by N"). Unreadable is a
--      QUESTION, not a "no" -- it does not skip, it falls through to guard 2.
--   2. ANY OTHER REFUSAL. Two self casts inside FUTILE_WINDOW_SECS that did not
--      clear the "missing" read put the self blessing on hold for FUTILE_HOLD_SECS.
--      That covers every stronger buff this file does not know about by name.
-- Neither guard touches the PARTY path: somebody else can still be blessed.
local CAMP_BENEFITS = { id = 1229741, name = "Camp Benefits", ap = 32 }
local FUTILE_CASTS       = 2
local FUTILE_WINDOW_SECS = 10
local FUTILE_HOLD_SECS   = 120
-- The camp buff lasts an hour and the perks are written as EXCLUSIVE with the class
-- buff they overlap (Mana Well with Blessing of Wisdom, Sharpening Wheel with
-- Strength of Earth, Lute with Mark of the Wild, Incense Candle with Arcane
-- Intellect; the Lodestone's melee attack power is Might's counterpart). So when a
-- refusal happens under Camp Benefits it is by design and stays true until the camp
-- buff runs out, and two minutes of holding would still mean ~30 retries an hour.
local FUTILE_CAMP_HOLD_SECS = 600
local selfCastTimes = {}          -- GetTime() of each recent self cast
local selfHeldUntil = -1

local function campBenefitsUp()
    local up = false
    pcall(function()
        local list = player.buffs
        if type(list) ~= "table" then return end
        for i = 1, #list do
            local b = list[i]
            if b and (b.id == CAMP_BENEFITS.id or b.name == CAMP_BENEFITS.name) then
                up = true
                return
            end
        end
    end)
    return up
end

-- Attack power this spell grants, read from the client's tooltip; nil when it
-- cannot be read.
local function grantedAp(spell)
    local ap
    pcall(function()
        local desc = C_Spell.GetSpellDescription(spell:Id())
        if type(desc) ~= "string" then return end
        local n = desc:match("attack power by (%d+)")
        ap = tonumber(n)
    end)
    return ap
end

-- Is the self blessing pointless right now? true = leave it alone this tick.
local function selfBlessingFutile(bless, now)
    if now < selfHeldUntil then return true end

    if bless.name == "Blessing of Might" and campBenefitsUp() then
        local ap = grantedAp(bless)
        if ap and ap <= CAMP_BENEFITS.ap then
            dbg("self-camp", 30, "blessing: %s grants +%d AP, %s already gives +%d, so it "
                .. "would be refused -- not casting it.", bless.name, ap, CAMP_BENEFITS.name,
                CAMP_BENEFITS.ap)
            return true
        end
    end

    local recent, kept = 0, {}
    for i = 1, #selfCastTimes do
        if (now - selfCastTimes[i]) <= FUTILE_WINDOW_SECS then
            kept[#kept + 1] = selfCastTimes[i]
            recent = recent + 1
        end
    end
    selfCastTimes = kept
    if recent >= FUTILE_CASTS then
        local hold = campBenefitsUp() and FUTILE_CAMP_HOLD_SECS or FUTILE_HOLD_SECS
        selfHeldUntil = now + hold
        selfCastTimes = {}
        dbg("self-futile", 1, "blessing: %s was cast %d times and still reads missing -- "
            .. "something stronger is probably holding the slot%s. Holding it for %ds.",
            bless.name, recent, campBenefitsUp() and " (Camp Benefits is on)" or "", hold)
        return true
    end
    return false
end

-- The names of the buffs on a unit, for a debug line. Never decides anything.
local function buffNames(unit)
    local names = {}
    pcall(function()
        local list = unit.buffs
        if type(list) ~= "table" then return end
        for i = 1, #list do
            if #names >= 12 then break end
            names[#names + 1] = tostring(list[i].name or list[i].id)
        end
    end)
    if #names == 0 then return "none read" end
    return table.concat(names, ", ")
end

-- === PARTY BLESSINGS: ONLY ONTO SOMEBODY WE CAN PROVE WE ARE AIMING AT ===
--
-- Reported on 1.10.1: with "Bless party members too" ON the blessing was still
-- cast over and over; with it OFF everything was fine. So the self check works
-- and the PARTY path is what loops. Not reproduced -- no paladin, no party --
-- so this closes every way the old loop could spin rather than the one that did:
--
-- 1. A MEMBER WHO IS NOT HERE. The framework's range test answers "in range"
--    when it cannot tell (Spell:InRange, "unknown: try it"). For a member in
--    another zone it cannot tell, the cast went ahead, the member could not be
--    selected, and the blessing landed on us or on whoever was selected -- so
--    the member never got it and was tried again for ever. Now the member must
--    be POSITIVELY visible and within range. Unknown is not "here".
--
-- 2. THE SELECTION IS CHECKED BEFORE THE CAST. The member is selected on one
--    tick and blessed on the next, and only if the client agrees the member is
--    the target. A cast is never issued at a target we merely asked for.
--
-- 3. ONE ATTEMPT PER MEMBER PER FIVE MINUTES, whatever the aura check says
--    afterwards. A blessing lasts an hour on this client (spell_data d=3600),
--    so the cost of a wrong "missing" is one cast in five minutes, not one
--    every global cooldown.
local BLESSING_RANGE_YD   = 30
local BLESSING_RETRY_SECS = 300
local SELECT_SETTLE_SECS  = 0.3
local REFUSED_GIVE_UP_SECS = 5
local blessedAt = {}          -- [guid] = GetTime() of our last attempt
local refusedSince = {}       -- [guid] = GetTime() the cast first would not go
local pendingSelect = nil     -- { guid = , at = } while waiting for the target to change
local weSelected = nil        -- guid of a member WE selected, to hand the target back

-- 4. A MEMBER WITH CAMP BENEFITS. Their campsite perks are written as exclusive with
--    the class buff they overlap (see the engine's CAMP BENEFITS block), so our
--    blessing can be refused on THEM exactly as it was on us, and the five-minute
--    retry would go on all night. The first attempt is always made -- nothing
--    readable says which perks their camp has -- and a member who still reads
--    missing after it, with their camp buff up, is left until that buff is gone.
local CAMP_SETTLE_SECS = 5        -- the aura needs a moment to show after a cast
local campRefused = {}            -- [guid] = true: blessed once under camp, still missing

local function campUpOn(unit)
    local up = false
    pcall(function() up = (C.CampBenefitsUp and C.CampBenefitsUp(unit.token)) == true end)
    return up
end

local function memberGuid(unit)
    local g
    pcall(function() g = unit.guid end)
    return type(g) == "string" and g or nil
end

-- Can this party member be blessed right now? -> guid, or nil and the reason.
local function partyBlessable(unit, now, bless, extra)
    local here = false
    pcall(function()
        here = (unit and unit.exists and not unit.dead and unit.player) and true or false
    end)
    if not here then return nil, "missing, dead or not a player" end
    local guid = memberGuid(unit)
    if not guid then return nil, "guid unreadable" end
    local at = blessedAt[guid]
    if at and campUpOn(unit) then
        if campRefused[guid] then
            return nil, "Camp Benefits is on and the blessing did not take last time"
        end
        if (now - at) >= CAMP_SETTLE_SECS and buffMissingOn(bless, unit, extra) then
            campRefused[guid] = true
            return nil, "Camp Benefits is on and the blessing did not take"
        end
    elseif campRefused[guid] then
        campRefused[guid] = nil       -- their camp buff is gone: the normal window applies
    end
    if at and (now - at) < BLESSING_RETRY_SECS then
        local ago = math.floor(now - at)
        return nil, ("tried %ds ago, next attempt in %ds"):format(ago, BLESSING_RETRY_SECS - ago)
    end
    local visible
    pcall(function() visible = unit.visible end)
    if visible ~= true then return nil, "not visible (visible=" .. tostring(visible) .. ")" end
    local dist
    pcall(function() dist = unit.distance end)
    if type(dist) ~= "number" or dist > BLESSING_RANGE_YD then
        return nil, ("out of range (%s yd, need %d)"):format(tostring(dist), BLESSING_RANGE_YD)
    end
    return guid, nil
end

local function targetIs(token)
    local same = false
    pcall(function() same = UnitIsUnit("target", token) and true or false end)
    return same
end

local function blessParty(bless, extra)
    local n = C.GroupSize() or 0
    if n <= 1 then return false end
    local members = n - 1
    if members > 4 then members = 4 end
    local now = (GetTime and GetTime()) or 0
    local P = AA.protected or (AA.Engine and AA.Engine.protected)

    for i = 1, members do
        local unit = C.party[i]
        local token = unit.token
        local guid, why = partyBlessable(unit, now, bless, extra)
        if not guid then
            dbg("party-skip:" .. token, 10, "blessing: skip %s (%s): %s",
                token, unitName(token), tostring(why))
        elseif not buffMissingOn(bless, unit, extra) then
            dbg("party-has:" .. token, 30, "blessing: %s (%s) already has %s. Buffs: %s",
                token, unitName(token), bless.name, buffNames(unit))
        elseif not targetIs(token) then
            -- Asked last time and the target still is not them: they cannot be
            -- selected. Do not ask again until the retry window has passed.
            if pendingSelect and pendingSelect.guid == guid then
                if (now - pendingSelect.at) >= SELECT_SETTLE_SECS then
                    blessedAt[guid] = now
                    pendingSelect = nil
                    dbg("party-nosel:" .. token, 1, "blessing: could not select %s (%s), "
                        .. "leaving them for %ds.", token, unitName(token), BLESSING_RETRY_SECS)
                end
                return false
            end
            if not (P and P.TargetUnit) then return false end
            local ok = pcall(function() P.TargetUnit(token) end)
            if not ok then return false end
            pendingSelect = { guid = guid, at = now }
            weSelected = guid
            dbg("party-sel:" .. token, 1, "blessing: %s (%s) is missing %s, selecting them. "
                .. "Their buffs: %s", token, unitName(token), bless.name, buffNames(unit))
            return true
        else
            pendingSelect = nil
            if castBlessing(bless, unit) then
                blessedAt[guid] = now
                refusedSince[guid] = nil
                dbg("party-cast:" .. token, 1, "blessing: cast %s on %s (%s), %s yd. "
                    .. "Not trying them again for %ds.", bless.name, token, unitName(token),
                    tostring(unit.distance), BLESSING_RETRY_SECS)
                return true
            end
            -- Selected, and the cast will not go. A few ticks of that is normal
            -- (turning to face, the global cooldown); five seconds of it is a
            -- member we cannot reach, and holding the target on them would
            -- starve everyone after them in the list.
            refusedSince[guid] = refusedSince[guid] or now
            if (now - refusedSince[guid]) >= REFUSED_GIVE_UP_SECS then
                blessedAt[guid] = now
                refusedSince[guid] = nil
                dbg("party-giveup:" .. token, 1, "blessing: %s would not cast on %s (%s) for "
                    .. "%ds -- leaving them for %ds.", bless.name, token, unitName(token),
                    REFUSED_GIVE_UP_SECS, BLESSING_RETRY_SECS)
            else
                dbg("party-fail:" .. token, 5, "blessing: %s on %s (%s) was refused (cooldown, "
                    .. "mana, range or facing) -- will retry.", bless.name, token, unitName(token))
            end
            return false
        end
    end

    -- Nobody left to bless. If the target is still a member WE selected, hand
    -- it back: a friendly left selected makes the self blessing wait for ever.
    if weSelected then
        local stillOurs = false
        pcall(function() stillOurs = (UnitGUID("target") == weSelected) end)
        if stillOurs and P and P.ClearTarget then
            pcall(function() P.ClearTarget() end)
            dbg("party-clear", 1, "blessing: party done, cleared the member I had selected.")
        end
        weSelected = nil
    end
    return false
end

local function runBlessing()
    local bless, greater = wantedBlessing()
    if not bless then return false end
    if player.combat and not enabledOff("pal_blessing_combat") then return false end
    if not manaAbove(number("pal_blessing_mana", 20)) then return false end
    if not blessingGapOpen() then return false end

    local extra = greater and { greater } or nil
    local now = (GetTime and GetTime()) or 0
    if buffMissing(bless, extra) and not selfBlessingFutile(bless, now) then
        if selfCastWouldLeak() then
            dbg("self-wait", 10, "blessing: I am missing %s but %s is selected, waiting "
                .. "so it does not land on them.", bless.name, unitName("target"))
            return false
        end
        if castBlessing(bless, player) then
            selfCastTimes[#selfCastTimes + 1] = now
            dbg("self-cast", 1, "blessing: cast %s on myself (it read as missing). "
                .. "My buffs: %s", bless.name, buffNames(player))
            return true
        end
        return false
    end

    -- THE PARTY, and only the blessing YOU chose. Guessing a per-class blessing
    -- from a class token is a decision the panel cannot show the user, so this
    -- applies one blessing or none.
    if not enabledOff("pal_blessing_party") then return false end
    return blessParty(bless, extra)
end

-- === OTHER MAINTAINED BUFFS ============================================
local function runUpkeep()
    if not manaAbove(number("pal_blessing_mana", 20)) then return false end

    -- HORN OF LORDAERON: a rune, two minutes, party-wide. Cheap and additive.
    if enabled("pal_horn") and S.hornOfLordaeron:Known() and buffMissing(S.hornOfLordaeron) then
        if S.hornOfLordaeron:Cast(player) then return true end
    end
    -- RIGHTEOUS FURY multiplies holy threat, which is what you want ONLY when you
    -- are the one holding the mobs. Ships off for that reason.
    if enabledOff("pal_righteous_fury") and S.righteousFury:Known()
        and buffMissing(S.righteousFury) then
        if S.righteousFury:Cast(player) then return true end
    end
    -- INSPIRATION EXEMPLAR is a rune whose effect this bundle cannot name. It is
    -- safe to drive only because lists_pvp records it as a PURGEABLE MAGIC BUFF,
    -- i.e. it applies an aura we can see -- so BuffMissing stops it looping.
    if enabledOff("pal_inspiration_exemplar") and S.inspirationExemplar:Known()
        and buffMissing(S.inspirationExemplar) then
        if S.inspirationExemplar:Cast(player) then return true end
    end
    return false
end

-- SACRED SHIELD is upkeep rather than a reaction: a 60 second self buff from a
-- rune. Kept out of runUpkeep because it has its own mana floor -- it is the one
-- maintained buff expensive enough to be worth refusing.
local function runSacredShield()
    if not enabled("pal_sacred_shield") then return false end
    if not S.sacredShield:Known() then return false end
    if not manaAbove(number("pal_sacred_shield_mana", 25)) then return false end
    if not buffMissing(S.sacredShield) then return false end
    return S.sacredShield:Cast(player) and true or false
end

-- === HEALING ===========================================================
local function emergencyHeal()
    local want = setting("pal_emergency_spell", "holyLight")
    if want == "divineLight" and S.divineLight:Known() then return S.divineLight end
    if want == "flashOfLight" and S.flashOfLight:Known() then return S.flashOfLight end
    if want == "auto" then
        -- A 1.5 second cast that lands beats a 2.5 second cast that finishes
        -- after you are dead; out of combat only mana per point of health matters.
        if player.combat and S.flashOfLight:Known() then return S.flashOfLight end
        if S.holyLight:Known() then return S.holyLight end
    end
    if want == "holyLight" and S.holyLight:Known() then return S.holyLight end
    if S.holyLight:Known() then return S.holyLight end
    if S.flashOfLight:Known() then return S.flashOfLight end
    if S.divineLight:Known() then return S.divineLight end
    return nil
end

-- The big efficient heal, for topping up when nothing is chasing us.
local function efficientHeal()
    if S.holyLight:Known() then return S.holyLight end
    if S.divineLight:Known() then return S.divineLight end
    if S.flashOfLight:Known() then return S.flashOfLight end
    return nil
end

-- === EMERGENCY HOLY LIGHT ==============================================
--
-- THE HEADLINE FEATURE, and the one behaviour the owner specified rather than
-- left to judgement: below the health slider AND above the mana slider, drop
-- everything and heal. They chose "interrupt and heal immediately" explicitly
-- over waiting for an opening.
--
-- HOW THE INTERRUPT WORKS, because it is not obvious: Spell:Cast REFUSES while a
-- cast or channel of ours is in flight (framework.lua -- "NEVER CAST OVER A CAST
-- IN FLIGHT", the fix for the warlock double-Immolate). So without stopping the
-- cast first, a two second Holy Wrath would have to finish before the heal could
-- start. This stops it through the unlocker and returns TRUE, which spends this
-- tick; the heal goes out on the next one, about a tenth of a second later. That
-- is as immediate as this framework can be, and the alternative -- casting into a
-- refusal every tick until the old cast ends -- is the behaviour that was
-- rejected.
local function runEmergencyHeal()
    if not enabled("pal_emergency_heal") then return false end
    local hp = myHp()
    if hp == nil then return false end
    if hp > number("pal_emergency_hp", 35) then return false end
    -- THE MANA FLOOR FAILS OPEN like every other floor here: dying with mana in
    -- the bar is worse than one heal at a low bar.
    if not manaAbove(number("pal_emergency_mana", 15)) then return false end

    local heal = emergencyHeal()
    if not heal then return false end

    if enabled("pal_emergency_interrupt") then
        local busy = false
        pcall(function()
            busy = (player.casting or player.channeling) and true or false
        end)
        if busy then
            local P = AA.Engine and AA.Engine.protected
            if P and P.SpellStopCasting then
                pcall(function() P.SpellStopCasting() end)
                -- TRUE WHETHER OR NOT THE STOP THREW. Either way we must not fall
                -- through to a cast the framework is about to refuse, and spending
                -- one tick is cheaper than a guaranteed failure.
                return true
            end
        end
    end
    -- CONCENTRATION FIRST, when asked for (see concSwapped by the AURA block).
    -- In combat only: out of combat nothing is hitting us to push the cast back.
    -- Instant, so it goes up even while moving. buffMissing counts an unreadable
    -- aura as present, so a refused read never swaps every tick.
    if enabledOff("pal_emergency_concentration") and player.combat
        and S.concentrationAura:Known() and buffMissing(S.concentrationAura) then
        if S.concentrationAura:Cast(player) then
            concSwapped = true
            return true
        end
    end
    -- Cast-time heals: moving cancels them (owner, 2026-10-20) -- don't start one.
    if player.moving then return false end
    return heal:Cast(player) and true or false
end

-- Out of combat, turn leftover mana into health. Icy Veins: "Use your mana pool
-- as an extension of your Health pool." No mana floor at all -- out of combat
-- there is nothing to save it for.
local function runTopUp()
    if not enabled("pal_top_up") then return false end
    if player.combat then return false end
    local hp = myHp()
    if hp == nil or hp > number("pal_top_up_hp", 70) then return false end
    local heal = efficientHeal()
    if not heal then return false end
    -- Cast-time heals: moving cancels them (owner, 2026-10-20) -- don't start one.
    if player.moving then return false end
    return heal:Cast(player) and true or false
end

-- === PANIC BUTTONS =====================================================
--
-- Ordered by the health they fire at, cheapest answer first. Icy Veins names two
-- of these as the spec's selling point: "strong emergency buttons in Divine
-- Protection and Lay on Hands".
--
-- EACH IS GATED ONLY ON ITS OWN COOLDOWN. Several eras of this game share one
-- lockout debuff between the bubbles and Lay on Hands, and nothing measurable in
-- this repo says whether this build does -- so the client is left to refuse
-- rather than a lockout being invented here. A refusal costs a comparison.
local function runPanic()
    local hp = myHp()
    if hp == nil then return false end

    -- DIVINE PROTECTION first: six seconds, level 6, and for most of this
    -- bundle's range the only bubble that exists at all.
    if enabled("pal_divine_protection") and S.divineProtection:Known()
        and hp <= number("pal_divine_protection_hp", 35) then
        if S.divineProtection:Cast(player) then return true end
    end
    -- DIVINE SHIELD: level 34, ten seconds, the real bubble. Lower threshold
    -- because it is the thing you want in hand when a pull goes properly wrong.
    if enabled("pal_divine_shield") and S.divineShield:Known()
        and hp <= number("pal_divine_shield_hp", 20) then
        if S.divineShield:Cast(player) then return true end
    end
    -- BLESSING OF PROTECTION ships OFF. On several builds of this era it also
    -- stops YOU attacking and nothing here can tell us whether this one does. A
    -- defensive that silently ends your damage is worse than no defensive.
    if enabledOff("pal_blessing_of_protection") and S.blessingOfProtection:Known()
        and hp <= number("pal_blessing_of_protection_hp", 15) then
        if S.blessingOfProtection:Cast(player) then return true end
    end
    -- LAY ON HANDS last, at the lowest threshold. Twenty minute cooldown, and no
    -- mana floor applies -- the client reports no power cost for it on this build.
    if enabled("pal_lay_on_hands") and S.layOnHands:Known()
        and hp <= number("pal_lay_on_hands_hp", 12) then
        if S.layOnHands:Cast(player) then return true end
    end
    return false
end

-- === THE PARTY =========================================================
--
-- A MEMBER WHOSE HEALTH CANNOT BE READ IS SKIPPED, not counted as full and not
-- counted as hurt: healing a unit on a guess spends mana on nothing, and
-- reporting it hurt would drag a two minute cooldown in on a fabrication.
local function lowestHurtFriend(threshold)
    local n = C.GroupSize() or 0
    if n <= 1 then return nil, 0 end
    local members = n - 1
    if members > 4 then members = 4 end

    local best, bestHp, hurt = nil, nil, 0
    for i = 1, members do
        local unit = C.party[i]
        if unit and unit.exists and not unit.dead and unit.hpMax > 0 then
            local hp = unit.hp
            if type(hp) == "number" and hp <= threshold then
                hurt = hurt + 1
                if bestHp == nil or hp < bestHp then best, bestHp = unit, hp end
            end
        end
    end
    return best, hurt
end

local function runGroupHeal()
    if not enabledOff("pal_heal_party") then return false end
    local threshold = number("pal_heal_party_hp", 45)
    local unit = lowestHurtFriend(threshold)
    if not unit then return false end
    if not manaAbove(number("pal_emergency_mana", 15)) then return false end
    local heal = emergencyHeal()
    if not heal then return false end
    return heal:Cast(unit) and true or false
end

-- THE TWO PARTY COOLDOWNS THAT MOVE DAMAGE ONTO US. Both refuse while our own
-- health is already under the emergency threshold: volunteering for more damage
-- at 30 percent is how you die with a cooldown up.
local function runPartyCooldowns()
    local mine = myHp()
    if mine ~= nil and mine <= number("pal_emergency_hp", 35) then return false end
    local threshold = number("pal_heal_party_hp", 45)
    local unit, hurt = lowestHurtFriend(threshold)
    if not unit then return false end

    if enabledOff("pal_divine_sacrifice") and S.divineSacrifice:Known()
        and hurt >= number("pal_divine_sacrifice_hurt", 2) then
        if S.divineSacrifice:Cast(player) then return true end
    end
    if enabledOff("pal_blessing_of_sacrifice") and S.blessingOfSacrifice:Known() then
        if S.blessingOfSacrifice:Cast(unit) then return true end
    end
    return false
end

-- Resurrect, out of combat only -- Redemption is a ten second cast and cannot be
-- used in a fight anyway. ONLY ON A POSITIVE "dead": an unreadable unit is a
-- question, and casting a rez at it every tick is the wrong answer.
local function runRez()
    if not enabled("pal_rez") then return false end
    if not S.redemption:Known() then return false end
    local n = C.GroupSize() or 0
    if n <= 1 then return false end
    local members = n - 1
    if members > 4 then members = 4 end
    for i = 1, members do
        local unit = C.party[i]
        local isDead = false
        pcall(function()
            isDead = (unit and unit.exists and unit.dead and unit.player) and true or false
        end)
        if isDead and S.redemption:Cast(unit) then return true end
    end
    return false
end

-- === CLEANSE ===========================================================
--
-- Purify (L8) cures Disease and Poison; Cleanse (L42) cures Disease, Poison and
-- Magic and replaces it, so Cleanse is preferred when known. WHAT TO CURE comes
-- from the framework's Unit.dispellable(types), which reads the dispel type of
-- every aura the client has recorded on the unit (aa/classic/framework.lua). It
-- answers a LIST or nil, and nil covers both "none recorded" and "cannot tell" --
-- so this rung only ever acts on POSITIVE evidence of a curable debuff and never
-- on a guess.
--
-- TWO SWITCHES, because a mob that stacks diseases would otherwise have the
-- paladin spamming Cleanse through the whole fight: pal_cleanse_ooc (default on)
-- and pal_cleanse_combat (default off). Self first, then the party. A cast gap
-- and a mana floor keep it from draining the bar.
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
        if not enabledOff("pal_cleanse_combat") then return false end
    else
        if not enabled("pal_cleanse_ooc") then return false end
    end
    local spell, types = cleanseSpell()
    if not spell then return false end
    local now = GetTime and GetTime() or 0
    if lastCleanseAt and now - lastCleanseAt < CLEANSE_GAP_SECS then return false end
    if not manaAbove(number("pal_cleanse_mana", 30)) then return false end

    local function go(unit, who)
        if not spell:Cast(unit) then return false end
        lastCleanseAt = now
        dbg("cleanse:" .. who, 2, "cleanse on %s", who)
        return true
    end

    if curable(player, types) and go(player, "me") then return true end

    if enabled("pal_cleanse_party") then
        local n = C.GroupSize() or 0
        local members = n - 1
        if members > 4 then members = 4 end
        for i = 1, members do
            local unit = C.party[i]
            if curable(unit, types) and go(unit, "party" .. i) then return true end
        end
    end
    return false
end

-- === THE PULL ==========================================================
--
-- A PALADIN HAS NO REAL RANGED PULL BEFORE LEVEL 20 and Auto says so by doing
-- nothing. Judgement is offered only as the optional pal_pull_judgement opener
-- below, because its range is short enough that the mob usually arrives anyway.

-- OPEN WITH JUDGEMENT (pal_pull_judgement, off by default). Judgement reaches only
-- about 10 yd on this build, so this fires only when the mob is already that
-- close AND a seal is up (an unreadable seal counts as up, see sealUp); otherwise
-- it declines and the normal pull below runs.
local JUDGEMENT_PULL_REACH = 10
local function runJudgementPull()
    if not enabledOff("pal_pull_judgement") then return false end
    if not haveFoe() then return false end
    if not S.judgement:Known() then return false end
    local d = targetRange()
    if not d or d > JUDGEMENT_PULL_REACH then return false end
    if not sealUp() then return false end
    if not manaAbove(number("pal_judgement_mana", 20)) then return false end
    return S.judgement:Cast(target) and true or false
end

local function isUndeadOrDemon()
    local t
    pcall(function() t = target.creatureType end)
    if type(t) ~= "string" then return nil end     -- cannot tell
    return (t == "Undead" or t == "Demon")
end

local function pullSpell()
    local want = setting("pal_pull", "auto")
    if want == "none" then return nil end
    if want == "holyShock" and S.holyShock:Known() then return S.holyShock end
    if want == "exorcism" and S.exorcism:Known() then return S.exorcism end
    if want == "auto" then
        if S.holyShock:Known() then return S.holyShock end
        -- Exorcism only where it is legal. nil from isUndeadOrDemon means "cannot
        -- tell", and for a PULL that is a refusal rather than a try: an invalid
        -- target here means standing still doing nothing while the mob is still
        -- 25 yards away, which is worse than just walking in.
        if S.exorcism:Known() and isUndeadOrDemon() == true then return S.exorcism end
    end
    return nil
end

-- EACH PULL SPELL HAS ITS OWN REACH: Holy Shock 20 yd, Exorcism 30 yd. The pull
-- used to wait for the mob to be BEYOND pal_pull_range (default 25) and then cast,
-- but Spell:Castable refuses an out-of-range target -- so Holy Shock (20 yd) was
-- only ever tried at 25+ yd, where it is out of range, and skipped once the mob
-- came inside 25. It never fired. The window is now [min(setting, reach - 5),
-- reach]: beyond the setting where the spell can reach that far, and always inside
-- the spell's own range.
local PULL_REACH = { holyShock = 20, exorcism = 30 }
local PULL_WINDOW = 5
local function pullReach(spell)
    if spell == S.holyShock then return PULL_REACH.holyShock end
    if spell == S.exorcism then return PULL_REACH.exorcism end
    return nil
end

local function runPull()
    if not haveFoe() then return false end
    local d = targetRange()
    if not d then return false end
    if not manaAbove(number("pal_mana_floor", 30)) then return false end
    local spell = pullSpell()
    if not spell then return false end
    local reach = pullReach(spell)
    local from = number("pal_pull_range", 25)
    if reach then
        if d > reach then return false end               -- out of the spell's range
        if reach - PULL_WINDOW < from then from = reach - PULL_WINDOW end
    end
    if d < from then return false end
    return spell:Cast(target) and true or false
end

-- === AUTO ATTACK =======================================================
--
-- NOT A CAST AND NOT A GLOBAL, so this returns nothing and never stops the
-- priority list -- it is called on the way past. Retribution is no longer "an
-- auto-attack bot" on this build, but the swing is still the floor under every
-- number, and a rotation that forgets to start swinging does nothing at all
-- however good its spell priority is.
--
-- The command, its rate limit (once per target per 2 s) and its guards (a living
-- enemy target, not known to be out of melee -- unknown range does not refuse --
-- and not while already swinging) now live in C.StartAttack. Only the user's
-- toggle stays here.
local function attackIfNeeded()
    if not enabled("pal_auto_attack") then return end
    C.StartAttack(target)
end

-- === WHO IS ATTACKING US ===============================================
--
-- Nameplates are the only source of a unit TOKEN for an arbitrary nearby mob on
-- this client (object-manager entries carry a guid and a pointer but no token,
-- and ObjectTarget does not exist here). The plate field is `unitToken` on 1.60,
-- not retail's `namePlateUnitToken`; both are read. Same shape as the shaman,
-- mage and warlock bundles, which is deliberate -- this is bot-wide behaviour,
-- not a class opinion.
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
    if not enabled("pal_engage_party") then return out end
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
    if not enabled("pal_face_when_attacked") then return nil end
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
    local secs = number("pal_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- === INTERRUPTS ========================================================
--
-- BOTH GUIDES SAY THIS CLASS HAS NO INTERRUPT: "There's still no spellcast
-- interrupt ability, and only one crowd-control ability: Hammer of Justice." So
-- the real interrupt here is a stun, and Rebuke -- a rune ability that the spell
-- data does carry -- is tried first only if the spellbook confirms it.
--
-- CHEAPER TO REACH THAN DAMAGE: this ignores the damage mana floor and uses its
-- own much lower one, because an interrupt is worth mana the rotation was saving
-- and a damage spell is not.
local function runInterrupt()
    if not enabled("pal_interrupt") then return false end
    if not C.ShouldInterrupt(target) then return false end    -- casting OR channelling
    if not manaAbove(number("pal_interrupt_mana", 10)) then return false end

    if S.rebuke:Known() then
        if S.rebuke:Cast(target) then return true end
    end
    -- HAMMER OF JUSTICE SECOND, and Wowhead argues against using it this way in
    -- dungeons -- "save Hammer of Justice for the most dangerous adds of a given
    -- pull, rather than burning it on cooldown". It is on by default because this
    -- is a solo levelling bundle, where the dangerous add and the caster are
    -- usually the same mob; the tooltip says to untick it in a dungeon.
    if enabled("pal_hoj_interrupt") and S.hammerOfJustice:Known() then
        if S.hammerOfJustice:Cast(target) then return true end
    end
    return false
end

-- A STUN ON A RUNNER. Classic mobs FLEE at low health and a fleeing mob pulls its
-- friends on the way out, which is the most common way a levelling pull becomes a
-- death. An unreadable health value is NOT treated as low -- inventing a runner
-- would spend a minute-long cooldown on nothing.
local function runRunnerStun()
    if not enabled("pal_hoj_runner") then return false end
    if not S.hammerOfJustice:Known() then return false end
    if not manaAbove(number("pal_interrupt_mana", 10)) then return false end
    local hp = targetHp()
    if hp == nil or hp > number("pal_hoj_runner_hp", 25) then return false end
    return S.hammerOfJustice:Cast(target) and true or false
end

-- === REPENTANCE ========================================================
--
-- THE ONE RUNG HERE THAT DELIBERATELY BREAKS THE HOUSE RULE ABOUT AUTOMATIC CC,
-- which is why it ships off. Repentance breaks on damage, so it is only ever safe
-- on a mob we are NOT hitting -- and that is exactly what this does: it takes an
-- attacker token from the nameplates, refuses the one we are currently fighting,
-- and only acts when we are losing on both counts the user set.
local function runRepentance()
    if not enabledOff("pal_repentance") then return false end
    if not S.repentance:Known() then return false end
    local hp = myHp()
    if hp == nil or hp > number("pal_repentance_hp", 50) then return false end
    if meleeAdds() < number("pal_repentance_min_adds", 2) then return false end
    if not manaAbove(number("pal_interrupt_mana", 10)) then return false end

    local plates = plateTokens()
    for i = 1, #plates do
        local t = plates[i]
        local ok = false
        pcall(function()
            ok = UnitCanAttack("player", t) and not UnitIsDead(t)
                and not UnitIsUnit(t, "target") and true or false
        end)
        -- The attacker must actually be on US. Controlling a mob fighting
        -- somebody else is a wasted minute-long cooldown.
        if ok and C.MayTarget(t) then
            local onUs = false
            pcall(function() onUs = UnitIsUnit(t .. "target", "player") and true or false end)
            if onUs and S.repentance:Cast(C.Unit(t)) then return true end
        end
    end
    return false
end

-- === THE JUDGEMENT-DEBUFF SWAP =========================================
--
-- OFF BY DEFAULT because the owner asked for Seal of Righteousness kept up and did
-- not ask for seal swapping -- even though both guides recommend it. Wowhead:
-- "Debuff enemy targets with Judgement of the Crusader, especially if they will
-- survive moderately long". Icy Veins: "After the debuff is applied you want to
-- switch back to Seal of Righteousness."
--
-- The switch back is free here: normal seal upkeep does it on the next tick,
-- because runSeal sits ABOVE this rung and will find the wrong seal on us.
local function judgeMaintainPair()
    local want = setting("pal_judge_maintain", "none")
    if want == "crusader" then return S.sealCrusader, S.jotCrusader end
    if want == "wisdom" then return S.sealWisdom, S.jotWisdom end
    if want == "light" then return S.sealLight, S.jotLight end
    return nil, nil
end

-- Is one of the LONG judgement debuffs already doing something useful on this
-- target? Overwriting Judgement of Wisdom with Judgement of the Crusader is a
-- real loss, so the swap stands down when any of the four is present. All four
-- read TRUE when auras cannot be read at all, which stands the swap down too --
-- the safe direction for an optional behaviour.
local JOTS = nil
local function anyJudgementDebuff(unit)
    if not JOTS then
        JOTS = { S.jotCrusader, S.jotLight, S.jotWisdom, S.jotJustice }
    end
    for i = 1, #JOTS do
        if debuffPresent(JOTS[i], unit) then return true end
    end
    return false
end

-- THIS RUNG ONLY EVER CASTS THE SEAL. The judgement itself is left to runJudgement
-- immediately below it, which is already gated on mana and on a seal being up --
-- duplicating the cast here would be two places that can judge and two places to
-- keep in step.
local function runJudgeMaintain()
    local seal, jot = judgeMaintainPair()
    if not (seal and jot) then return false end
    if not (seal:Known() and S.judgement:Known()) then return false end

    -- APPLIED: release the lease so ordinary upkeep restores the chosen seal on
    -- the next tick. Also stands down while ANY of our long judgement debuffs is
    -- on the target -- overwriting Judgement of Wisdom with Judgement of the
    -- Crusader is a real loss, not an upgrade.
    if debuffPresent(jot, target) or anyJudgementDebuff(target) then
        sealClaimUntil = -1
        return false
    end

    if not manaAbove(number("pal_judgement_mana", 20)) then return false end

    -- "Targets that you expect to live long enough", read off target health --
    -- the only proxy available. Unreadable counts as HIGH so the feature still
    -- works rather than silently switching itself off.
    local hp = targetHp()
    if hp ~= nil and hp < number("pal_judge_maintain_hp", 40) then return false end

    -- A SWAP ALREADY IN PROGRESS just holds the slot. Returning false lets
    -- runJudgement below judge with the swapped seal up, which is the whole point.
    if sealClaimed() then return false end

    -- ONLY START A SWAP WHEN JUDGEMENT IS ACTUALLY READY. Without this the lease
    -- would expire while waiting out a judgement cooldown, upkeep would restore
    -- the chosen seal, and the pair would thrash -- the oscillation the lease
    -- exists to prevent, just on a longer period.
    if S.judgement:Cooldown() > 0 then return false end
    if not buffMissing(seal) then return false end
    if seal:Cast(player) then
        sealClaimUntil = ((GetTime and GetTime()) or 0) + SEAL_CLAIM_SECS
        return true
    end
    return false
end

-- === THE DAMAGE RUNGS ==================================================
--
-- The order below is the guides' order, not an invention: Judgement, then Holy
-- Strike, then Consecration on a pack, then Exorcism on the right target.
-- Wowhead notes Judgement and Holy Strike "can be macro'd together", which is
-- another way of saying their relative order barely matters -- but it lists
-- Judgement first and Judgement is the one with a talent that shortens its
-- cooldown, so first it is.
local function runJudgement()
    if not enabled("pal_judgement") then return false end
    if not S.judgement:Known() then return false end
    if not manaAbove(number("pal_judgement_mana", 20)) then return false end
    -- A judgement with no seal up has nothing to convert. UNREADABLE COUNTS AS UP
    -- -- refusing on "cannot tell" would silently stop the rotation's main button
    -- in exactly the fights where auras are hardest to read.
    if enabled("pal_judgement_needs_seal") and not sealUp() then return false end
    return S.judgement:Cast(target) and true or false
end

-- SWIFT JUDGEMENT is free -- no mana cost at all -- and the client's own data
-- types it as a small self buff that lasts until consumed. That is enough to
-- drive it safely (BuffMissing cannot loop on an aura we can see) and not enough
-- to say what it does, which the tooltip admits.
local function runSwiftJudgement()
    if not enabled("pal_swift_judgement") then return false end
    if not S.swiftJudgement:Known() then return false end
    if not S.judgement:Known() then return false end
    if S.swiftJudgement:Cooldown() > 0 then return false end
    if not buffMissing(S.swiftJudgement) then return false end
    return S.swiftJudgement:Cast(player) and true or false
end

local function runBurst()
    if not enabled("pal_avenging_wrath") then return false end
    if not S.avengingWrath:Known() then return false end
    if not manaAbove(number("pal_mana_floor", 30)) then return false end
    local hp = targetHp()
    if hp ~= nil and hp < number("pal_avenging_wrath_hp", 60) then return false end
    if not buffMissing(S.avengingWrath) then return false end
    return S.avengingWrath:Cast(player) and true or false
end

-- AREA DAMAGE. Every rung here is centred on the PALADIN, so all of it requires
-- standing in the pack. Icy Veins: "You will have no form of AoE damage available
-- until Level 20", and at 20 Consecration "deals good AoE damage to 4 targets,
-- and a small amount to additional targets".
local function runAoE(adds)
    if not enabled("pal_aoe") then return false end

    -- CONSECRATION has its own lower add count and its own higher mana floor,
    -- because both guides recommend it and both warn about the cost in the same
    -- breath -- "not worth using against a single enemy generally due to mana
    -- constraints".
    if enabled("pal_consecration") and S.consecration:Known()
        and adds >= number("pal_consecration_min_adds", 2)
        and manaAbove(number("pal_consecration_mana", 40)) then
        if S.consecration:Cast(player) then return true end
    end

    if adds < number("pal_aoe_min_adds", 3) then return false end
    if not manaAbove(number("pal_mana_floor", 30)) then return false end

    if enabled("pal_divine_storm") and S.divineStorm:Known() then
        if S.divineStorm:Cast(target) then return true end
    end
    if enabled("pal_hammer_righteous") and S.hammerOfRighteous:Known() then
        if S.hammerOfRighteous:Cast(target) then return true end
    end
    -- HOLY WRATH is a two second CAST on a sixty second cooldown for 645 mana, so
    -- it has its own higher count: a once-a-fight button for a bad pull.
    if enabled("pal_holy_wrath") and S.holyWrath:Known()
        and adds >= number("pal_holy_wrath_min_adds", 3) then
        if S.holyWrath:Cast(player) then return true end
    end
    return false
end

-- THE INSTANTS. Nothing here has a cast time, so nothing here stops you moving.
local function runInstants()
    if not manaAbove(number("pal_mana_floor", 30)) then return false end
    local hp = targetHp()

    -- HOLY STRIKE: the new baseline melee button. Five mana at rank one, so it
    -- sits under the plain damage floor and nothing else.
    if enabled("pal_holy_strike") and S.holyStrike:Known() then
        if S.holyStrike:Cast(target) then return true end
    end
    -- HOLY SHOCK: instant but expensive, hence its own higher floor.
    if enabled("pal_holy_shock") and S.holyShock:Known()
        and manaAbove(number("pal_holy_shock_mana", 35)) then
        if S.holyShock:Cast(target) then return true end
    end
    -- EXORCISM, and only where it is legal. Here an unreadable creature type
    -- TRIES -- the opposite of the pull, and for a measurable reason: an invalid
    -- target neither consumes the mana nor starts the cooldown, so the cost of
    -- being wrong in melee is one comparison, while refusing would lose the
    -- biggest hit the class has against exactly the dungeon mobs both guides
    -- point at.
    if enabled("pal_exorcism") and S.exorcism:Known() then
        local allowed = true
        if enabled("pal_exorcism_undead_only") then
            allowed = (isUndeadOrDemon() ~= false)
        end
        if allowed and S.exorcism:Cast(target) then return true end
    end
    -- HAMMER OF WRATH: the execute. Unreadable health is NOT low here.
    if enabled("pal_hammer_of_wrath") and S.hammerOfWrath:Known()
        and hp ~= nil and hp <= number("pal_hammer_of_wrath_hp", 20) then
        if S.hammerOfWrath:Cast(target) then return true end
    end
    return false
end

-- THE HARD CASTS. One entry, and it ships OFF because this bundle cannot say what
-- Light's Vigil does -- see gui.lua. It sits last so that turning it on cannot
-- displace anything the guides actually recommend.
local function runHardCasts()
    if not enabledOff("pal_lights_vigil") then return false end
    if not S.lightsVigil:Known() then return false end
    if not manaAbove(number("pal_mana_floor", 30)) then return false end
    return S.lightsVigil:Cast(target) and true or false
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off
-- when the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = { ["Hammer of Justice"] = "pal_hoj_runner" }
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

paladin:Init(function()
    noteTargetChange()
    -- Re-checked only when the character's level changes; see the pin note.
    pinCostBearingRanks()

    -- === STAYING ALIVE COMES FIRST ======================================
    -- Above targeting, above the combat split, above the target guard. Being
    -- beaten on with nothing selected is exactly when a heal matters, and a dead
    -- paladin does no damage at all.
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a
    -- definite not-mounted lets upkeep through (nil counts as mounted). In
    -- combat these are unchanged.
    local oocMounted = not player.combat and player.mounted ~= false
    if not oocMounted and runEmergencyHeal() then return end
    if not oocMounted and runPanic() then return end

    -- === ENGAGE =========================================================
    -- Before the combat gate: when a party member pulls we are not in combat
    -- yet, and that is exactly when a target should be picked.
    local engageMob
    if enabled("pal_auto_engage") then
        engageMob = findAttacker(defendTokens())
        if engageMob and not haveFoe() and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    -- === OUT OF COMBAT ==================================================
    if not player.combat and not engageMob then
        -- MOUNTED (bug #93): no aura, blessing, seal, heal, rez or cleanse. The
        -- pulls are engagement, not upkeep, and stay.
        if oocMounted then
            if runJudgementPull() then return end
            if runPull() then return end
            return
        end
        if runAura() then return end
        if runBlessing() then return end
        if runUpkeep() then return end
        if runSacredShield() then return end
        if runRez() then return end
        if runCleanse(false) then return end
        if runTopUp() then return end
        if runGroupHeal() then return end
        -- SEALING OUT OF COMBAT is two separate permissions: always (off by
        -- default, because a 30 second buff re-cast across a whole zone is pure
        -- waste) or only with an enemy selected, which is the pre-pull case.
        if enabledOff("pal_seal_ooc") then
            if runSeal(true) then return end
        elseif enabled("pal_seal_prepull") and haveFoe() then
            if runSeal(true) then return end
        end
        if runJudgementPull() then return end
        if runPull() then return end
        return
    end

    -- === IN COMBAT ======================================================
    -- THE SEAL IS THE FIRST THING, every tick, before any damage. Both guides
    -- open with it and the brief repeated it: a seal up at all times.
    if runSeal(false) then return end
    if runAura() then return end
    if runSacredShield() then return end

    if not haveFoe() then return end

    -- FREE, AND THEREFORE FIRST among the damage rungs. attackIfNeeded costs no
    -- global and returns nothing, so it never stops the list.
    attackIfNeeded()

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    if runInterrupt() then return end
    if runRepentance() then return end
    if runRunnerStun() then return end
    if runPartyCooldowns() then return end
    if runGroupHeal() then return end
    if runCleanse(true) then return end
    if runBurst() then return end
    if runSwiftJudgement() then return end
    if runJudgeMaintain() then return end
    if runJudgement() then return end

    local adds = meleeAdds()
    if runAoE(adds) then return end
    if runInstants() then return end
    if runHardCasts() then return end
end)

return paladin
