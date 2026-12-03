-- Shaman Levelling (Classic) -- actor.lua
--
-- Built for a character levelling from 1, so most branches below are dark on day
-- one and wake up on their own as spells are trained. Spell:Known() is what gates
-- them -- an unlearned spell is a branch that does not fire, never an error --
-- and binding by NAME means each one tracks its own rank chain (Lightning Bolt
-- has 11 ranks on this build, Healing Wave 10, Earth Shock 7).
--
-- === THE CENTRAL FACT ABOUT THIS SPEC ==================================
--
-- ENHANCEMENT DOES NOT HAVE A ROTATION IN THE USUAL SENSE. The Wowhead level-20
-- overview for this spec is blunt about it: Enhancement Shamans are "mostly
-- reliant on their auto attacks", base spell damage "has been drastically
-- reduced", and the recommended play is to pull with a shock or Lightning Bolt
-- and then "just utilize your strong auto attacks". So the most important thing
-- this file does is START THE SWING and then get out of the way.
--
-- That inverts the usual priority-list logic. A mage's rotation asks "what is
-- the best thing to cast"; this one asks "is anything worth casting AT ALL".
--
-- SO WHAT DOES A HARD CAST ACTUALLY COST, stated carefully rather than as the
-- usual shorthand. It is not the auto attack: melee swings and spell casts run on
-- separate timers in this era and a cast does not stop the swing. The costs are
-- that it PINS YOU IN PLACE for its duration -- so you cannot reposition, follow
-- a runner or back out of a second pull -- and that it spends the mana the next
-- pull needs, which is the cost the guide talks about and nothing else: "usually
-- preserve mana by not casting anything", and pooling mana "using the 5 Second
-- Rule". Instants (the shocks, Fire Nova, Lava Lash, Molten Blast, Riptide, every
-- totem) pay only the mana and the global, so they sit high; hard casts pay both
-- and sit low or ship off. The mana floor on the Damage page is what decides how
-- much of the fight is spells at all, and it defaults high (35) for that reason.
--
-- === THE ORDER =========================================================
--
--   always          engage whatever is attacking me or my party
--                   heal myself (above the combat split AND above the target
--                   guard -- being beaten on with nothing selected is exactly
--                   when a heal matters)
--   out of combat   weapon imbue -> self shield -> resurrect -> group heal
--                   -> totems (only if the combat-only toggle is off)
--                   -> Ghost Wolf -> pull
--   in combat       shield (only if allowed in combat) -> start auto attack
--                   -> Earth Shock interrupt -> Grounding Totem
--                   -> group heal -> totems -> Fire Nova -> AoE
--                   -> instants (Lava Lash, Molten Blast, Frost Shock on a
--                      runner, Flame Shock, Earth Shock) -> Lava Burst
--                   -> Purge -> Lightning Bolt filler
--
-- === BOUND BUT NOT DRIVEN, AND WHY =====================================
--
-- Cure Poison / Cure Disease. THIS CLIENT CANNOT TELL US A DEBUFF'S DISPEL TYPE.
--   UnitAura is absent from the 1.60 global table (MD/classic_beta/captures/
--   api-capture.md lists no UnitAura among the 6,094 global functions; only the
--   C_UnitAuras family, which is refused outright in combat), and the framework's
--   own aura list carries id, stacks and name and nothing else. A cure driven off
--   that would either never fire or fire at every debuff, and the second wastes
--   the mana this spec cannot spare. Bound so they resolve; left for a build that
--   can answer the question.
-- Tremor Totem. Same shape: it answers fear, and fear is a debuff TYPE we cannot
--   read. Dropping it on every debuff would burn the earth slot.
-- Poison / Disease / Fire / Frost / Nature Resistance Totems, Windwall. Each
--   answers a damage SCHOOL, and knowing the school of what is hitting you needs
--   an incoming-damage model this bundle does not have. A resistance totem
--   dropped at random is strictly worse than the buff totem it replaced.
-- Stoneclaw Totem is offered in the earth dropdown as a maintained choice, which
--   is honest, but there is no reactive "drop Stoneclaw when low" rung: it lasts
--   seconds and taunts one mob, and picking the right moment needs threat data.
-- Flametongue Totem, Mana Tide Totem, Sentry Totem, Totemic Recall, Totemic
--   Projection, Call of the Elements, Spirit of the Alpha, Reincarnation, Far
--   Sight, Astral Recall, Water Breathing, Water Walking. Utility and group
--   cooldowns whose right moment is a judgement about the situation rather than
--   about the character, and a bot that guesses wrong on them is worse than one
--   that leaves them to the player.
--
-- === THREE RUNE ABILITIES ARE NOT BOUND AT ALL, AND ARE NAMED HERE =====
--
-- Decoy Totem, Healing Rain and Ancestral Guidance are all keys in
-- AA.ClassSpells.SHAMAN at BaseLevel 0 -- i.e. live the moment the rune is
-- engraved, which on this build is well inside this bundle's range -- and none of
-- them appears in spells.lua. That is a judgement, not an oversight, and it is
-- written down because everything else absent from this bundle is argued
-- somewhere and a silent omission reads as a gap. (They were outside the 58
-- candidate names this bundle was built from; they are inside it now.)
--
--   Decoy Totem      -- a totem, so it consumes a slot, and WHICH slot is not
--                       something we can answer: the generated table carries
--                       level and id and nothing else, and no capture in
--                       MD/classic_beta records totem elements. Guessing wrong is
--                       the failure spells.lua's totem comment warns about (Frost
--                       Resistance Totem is a FIRE totem), and it would silently
--                       cancel the totem the user chose in a dropdown. It also has
--                       the Stoneclaw shape -- a body for mobs to hit -- and the
--                       argument against a reactive Stoneclaw rung applies
--                       unchanged: picking the moment needs threat data.
--   Healing Rain     -- an AREA heal, and the Healing tab here deliberately only
--                       offers self and single-target: where to put an area heal
--                       is a positioning decision about the group, which is not a
--                       question this bundle can ask.
--   Ancestral Guidance -- a healing cooldown, so its value depends on how much
--                       damage the group is about to take. That is the
--                       incoming-damage model the resistance totems above are
--                       left out for not having.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Shaman levelling cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Shaman levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- Party units come from the framework (C.party, built once there); the group
-- size comes from C.GroupSize().

-- Spec is a STUB: 1.60 has no specialisations. A constant meaning "the only
-- Shaman actor", not a real spec index.
local shaman = C.Actor:New({ spec = 263, class = "shaman" })

-- === SETTINGS ==========================================================
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read captures the default
-- for the life of the session and the user's control then silently does nothing.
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
-- ...and its opposite, for the six controls that ship OFF. Same reasoning in
-- reverse: absent must mean the SHIPPED default, not true.
--
-- KEEP THIS IN STEP WITH gui.lua. The default lives in two places -- the
-- declaration the panel paints and the fallback the rotation reads when no
-- settings table was ever built (never built, or nil'd by Bridge:UnloadRotation)
-- -- and a rotation that behaves differently from the box the user is looking at
-- is the worst of both. OFF here: sha_lightning_filler, sha_grounding,
-- sha_earthbind, sha_shield_combat, sha_purge, sha_ghost_wolf.
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- === CLIENT FUNCTIONS WE NEED THAT THE FRAMEWORK DOES NOT WRAP =========
--
-- GetTotemInfo and GetWeaponEnchantInfo are confirmed global functions on this
-- build (checked in MD/classic_beta/captures/api-capture.md, not assumed). The
-- off-hand read now comes from the framework (C.EquippedItem); the totem bar and
-- the weapon-imbue timer stay on this bundle's own reads because their semantics
-- differ from the framework's (see totemActive and handImbueSecs below).
--
-- RESOLVED THROUGH getfenv(1), NOT AS A BARE GLOBAL, for two reasons. The first
-- is that a bare read is a GETGLOBAL and tools/check_undefined_globals.py exists
-- to flag exactly that shape -- a bundle excused from that detector is a bundle
-- whose next real typo goes unseen. The second matters more: aa/ported/lock/n.lua
-- writes SECRET-LAUNDERED wrappers for GetTotemInfo into the engine environment
-- (:765), and the engine host points every rotation chunk at that same table, so
-- getfenv reaches the WRAPPED function while _G would hand back the raw
-- Blizzard one and bypass the launder.
--
-- Memoised, with `false` meaning "looked, absent" so we do not re-resolve every
-- tick. The resto PvP bundle does the same thing for the same reason.
local envCache = {}
local function envFn(name)
    local hit = envCache[name]
    if hit ~= nil then
        if hit == false then return nil end
        return hit
    end
    local fn
    pcall(function()
        local env = getfenv(1)
        local f = env and env[name]
        if type(f) == "function" then fn = f end
    end)
    envCache[name] = fn or false
    return fn
end

-- Launder a possibly-SECRET engine value into a plain number, or nil.
--
-- NOT plain tonumber, and NOT a `type(v) == "number"` fast path: aa/core/taint.lua
-- records the measurement that kills both -- type() returns "number" FOR A SECRET,
-- and tonumber(secret) returns nil, which silently turns a real value into a
-- default. Going through issecretvalue/secretunwrap first is the only path that
-- actually works from a rotation file, and the whole thing is pcall'd so a value
-- that survives neither yields nil instead of throwing through the tick.
-- THE PROJECT HELPER FIRST. AA.UnwrapNum is the house launder (aa/core/taint.lua
-- :348) and doing the issecretvalue/secretunwrap dance locally meant two launder
-- paths in the tree: a future change to UnwrapNum's semantics would silently miss
-- this bundle. The local pair stays as the FALLBACK rather than being deleted,
-- because a rotation chunk can load before aa/core/taint.lua has published it and
-- the totem bar is not worth losing over load order.
-- === MANA FLOORS FAIL OPEN =============================================
--
-- player.mana is Unit.power, and aa/classic/framework.lua:460-467 launders it the
-- same way Unit.hp is laundered: `powerMax = safeNum(UnitPowerMax, token) or 0`,
-- and Unit.power returns 0 when max <= 0. A REFUSED READ AND AN EMPTY BAR ARE
-- THEREFORE THE SAME 0, so a raw `player.mana < floor` reads "cannot tell" as
-- "empty" -- the house rule's own trap, and this file already applies the rule to
-- health twice (:263 and :763 both guard with type(hp) and hpMax > 0).
--
-- THIRTEEN FLOORS GATED EVERY RUNG OF THIS BUNDLE with that raw comparison --
-- totems, the shield, both heals, the interrupt, the instants and the hard casts.
-- A power read refused under combat taint would have answered 0% to all of them at
-- once and switched the entire shaman off while the panel still showed every box
-- ticked -- the same presentation as the totem-bar defect: "it feels weak", not
-- "it is broken".
--
-- UNREADABLE COUNTS AS ABOVE THE FLOOR. Every caller is a SPEND floor ("do I have
-- enough to be worth casting this?"), so failing open costs at worst one cast at a
-- genuinely low bar, and failing closed costs the rotation. Same direction and same
-- wording as the druid and priest bundles.
local function manaAbove(floor)
    local m, max = player.mana, player.powerMax
    if type(m) ~= "number" or type(max) ~= "number" or max <= 0 then
        return true                     -- a nil is a question, not an empty bar
    end
    return m >= floor
end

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

-- === HELPERS ===========================================================

-- Is this buff missing from us, counting EVERY rank and every same-slot spell?
--
-- UNKNOWN MEANS LEAVE IT ALONE. Spell:BuffMissing walks the whole rank chain and
-- counts an unreadable aura as present, so "missing" means every rank was
-- positively confirmed absent. Treating unknown as missing re-casts on every tick
-- and starves everything below -- the failure the framework's own header warns
-- about, and the reason player.buff(spell:Id()) is never written here: Id() is the
-- ONE rank we would cast, which is not the id of an aura somebody else applied.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- The same question for a DEBUFF we applied. There is no Spell:DebuffMissing, so
-- this is built from the two pieces that make BuffMissing work: the rank chain,
-- and unit.debuffFrom, whose anyFrom counts an unreadable aura as PRESENT by
-- construction (framework.lua's own note: two aura queries that disagree about
-- the same spell would be worse than either answer alone).
--
-- Returns false when we cannot even resolve the chain, so an unresolvable spell
-- never looks like a dot that needs refreshing.
local function dotMissing(spell, unit)
    if not spell or not spell.RankIds or not spell:Known() then return false end
    local ids = spell:RankIds()
    if not ids then return false end
    local present
    pcall(function() present = unit.debuffFrom(ids) end)
    return present == nil
end

-- How many hostiles are within the user's chosen radius?
local function meleeAdds()
    local ok, n = pcall(function() return C.enemies:Count(number("sha_aoe_range", 10)) end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- Target health as a percentage, or nil when it cannot be read.
--
-- nil IS A QUESTION. Every caller below treats it as "high" -- dot it, totem it,
-- shock it -- because the alternative is a rotation that silently stops doing
-- anything the moment health reads are refused, which is a bot that looks broken
-- with nothing on screen to explain why.
local function targetHp()
    local hp = target.hp
    if type(hp) ~= "number" or target.hpMax <= 0 then return nil end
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

-- === THE TOTEM BAR =====================================================
--
-- Totems are the class, and the one thing a totem rotation must not do is drop a
-- second totem on top of its own live one: same element means REPLACEMENT, so
-- that is one totem and one wasted global, not two totems. Vanilla totems have no
-- cooldown of their own either, so `Cooldown() <= 0` is no guard at all here --
-- the totem bar is the only source that knows.
--
-- Returns active, secondsRemaining, readable. The third value is what keeps this
-- honest: false means the bar could not be read at all, which is a different
-- statement from "no totem is down" and the callers act on the difference.
--
-- NOT MIGRATED ONTO Spell:TotemActive, deliberately. The framework's match is
-- stricter in two ways this scan's comments depend on: (1) an id that was compared
-- against the rank list and did not match is FINAL there, while this scan falls
-- back to the NAME, so a totem whose slot id is not in the rank list is still seen
-- as down here and would read as absent (and be re-dropped every tick) there; (2) a
-- nil `have` is unreadable there and an empty slot here.
local TOTEM_SLOTS = 4       -- earth, fire, water, air. Vanilla has exactly four.

local function totemActive(spell)
    local fn = envFn("GetTotemInfo")
    if not (fn and spell) then return false, 0, false end

    local ids = spell:RankIds()
    local wantName = (type(spell.name) == "string" and #spell.name > 0) and spell.name or nil
    if not (ids or wantName) then return false, 0, false end

    local active, left = false, 0
    -- WHETHER THE CLOCK ITSELF COULD BE READ, tracked separately from whether the
    -- totem is on the bar. GetTotemInfo hands back SECRET numbers under taint, so
    -- plainNum can launder the `have`/`name`/`spellID` triple (proving the totem IS
    -- down) and still answer nil for start/duration. `left` then stayed 0 while
    -- `active` was true, totemDown evaluated `active and 0 > sha_totem_refresh` =
    -- false, dropTotem cast, runTotems returned true and combat() returned out of
    -- the whole actor above runFireNova, runAoE, runInstants and runHardCasts --
    -- on every tick, with the totem VISIBLY on the bar. Because the answer was
    -- readable=true the lastDropAt / BLIND_REDROP brake was never consulted
    -- either, so there was not even a 30s floor. Measured 2026-09-27.
    --
    -- THE BUNDLE ALREADY ANSWERS THIS QUESTION THE OTHER WAY FOUR FUNCTIONS DOWN:
    -- handImbueSecs treats a 0 timer on a PRESENT enchant as unreadable and reports
    -- 99999, with a comment saying that reading it as 0 "would re-imbue on every
    -- single tick and never let the rotation reach anything below it". Identical
    -- failure, so the same decision is taken here.
    local timerRead = false
    -- THE READABLE FLAG MUST COME FROM THE READS, NOT FROM A CONSTANT. It ended
    -- `return active, left, true` -- hardcoded -- so the only way it ever went
    -- false was the envFn-absent early return above, which is a LOAD-time
    -- condition. The runtime condition is the one that matters: GetTotemInfo is
    -- refused under taint in combat, and that is precisely the case this flag
    -- exists to detect. Every slot's pcall then failed silently, `active` stayed
    -- false, and the answer was (false, 0, TRUE) -- "the bar is readable and no
    -- totem is down". totemDown took its `if readable` branch, the lastDropAt /
    -- BLIND_REDROP fallback below was never consulted, dropTotem cast and
    -- returned true, and runTotems `return`ed out of the whole actor on EVERY
    -- tick -- starving Fire Nova, the AoE rung, all three shocks, Lava Burst,
    -- Purge and the filler. The auto attack kept killing things, so it presented
    -- as "the shaman feels weak" rather than as a break. Reported 2026-09-27.
    local readable = true
    for slot = 1, TOTEM_SLOTS do
        local ok = pcall(function()
            local have, name, startTime, duration, _icon, _canDestroy, spellID = fn(slot)
            if not have then return end
            local matched = false
            local gotId = plainNum(spellID)
            if gotId and ids then
                for i = 1, #ids do
                    if ids[i] == gotId then matched = true break end
                end
            end
            -- NAME FALLBACK USES A PLAIN FIND, NOT string.match: match treats the
            -- needle as a Lua PATTERN, so any name carrying a magic character
            -- would match something other than itself.
            if not matched and wantName then
                local str
                pcall(function() str = tostring(name) end)
                if type(str) == "string" and #str > 0
                    and string.find(str, wantName, 1, true) then
                    matched = true
                end
            end
            if not matched then return end
            active = true
            local st, du = plainNum(startTime), plainNum(duration)
            if st and du then
                timerRead = true
                local r = (st + du) - ((GetTime and GetTime()) or 0)
                if r > left then left = r end
            end
        end)
        if not ok then readable = false end
    end
    if left < 0 then left = 0 end
    -- A MATCH STAYS AUTHORITATIVE even when another slot threw. A slot whose read
    -- failed cannot be proven EMPTY -- that is the whole point of the flag -- but
    -- a slot that answered with our totem in it is proof the totem IS down,
    -- whatever the other three did.
    if active then
        -- A PRESENT TOTEM WITH NO READABLE CLOCK IS "UP, NO IDEA HOW LONG" -- never
        -- "up with nothing left". Reported as a large number so no refresh window
        -- can mistake it for one about to lapse; the totem being on the bar is
        -- itself the proof, and re-dropping it costs a global and starves the rest
        -- of the actor behind runTotems' `return`.
        if not timerRead then return true, 99999, true end
        return true, left, true
    end
    return false, 0, readable
end

-- WHEN THE TOTEM BAR CANNOT BE READ we fall back to remembering what we dropped
-- and when. 30 seconds is not arbitrary: it is the shortest real totem duration
-- at low level, so the worst case is one wasted global per half minute instead of
-- a re-drop on every tick.
--
-- FAIL OPEN, deliberately. Refusing to drop totems because the bar is unreadable
-- would silently switch off the defining feature of the class, which is the exact
-- failure mode the house rules single out; a dropped duplicate costs a global.
local BLIND_REDROP = 30
local lastDropAt = {}

local function totemDown(spell)
    local active, left, readable = totemActive(spell)
    if readable then
        return active and left > number("sha_totem_refresh", 5)
    end
    local at = lastDropAt[spell.name]
    if not at then return false end
    return (((GetTime and GetTime()) or 0) - at) < BLIND_REDROP
end

-- Drop one totem, subject to every gate on the Totems page.
local function dropTotem(spell)
    if not spell or not spell:Known() then return false end
    if enabled("sha_totem_combat_only") and not player.combat then return false end
    if not manaAbove(number("sha_totem_mana_floor", 30)) then return false end

    -- A totem dropped on a mob that is about to die contributes almost nothing.
    -- An unreadable health value counts as HIGH so the totem still goes down.
    local hp = targetHp()
    if hp and target.exists and target.enemy and not target.dead then
        if hp < number("sha_totem_min_target_hp", 50) then return false end
    end

    if totemDown(spell) then return false end
    if spell:Cast(player) then
        lastDropAt[spell.name] = (GetTime and GetTime()) or 0
        return true
    end
    return false
end

-- === A SITUATIONAL TOTEM OWNS ITS ELEMENT ==============================
--
-- Grounding Totem is an AIR totem and Earthbind Totem is an EARTH totem, but both
-- are driven by CHECKBOXES that sit outside the sha_totem_air / sha_totem_earth
-- dropdowns. Nothing reconciled the two, and the result was not a one-time trade
-- but a permanent oscillation:
--
--   tick N    target starts casting; runGrounding drops Grounding into the air
--             slot and returns true.
--   tick N+1  runGrounding sees it is down and stands aside; runTotems reaches
--             airTotem() = Windfury, totemDown(Windfury) is false BECAUSE
--             GROUNDING REPLACED IT, so Windfury is dropped -- destroying the
--             Grounding Totem that was there to eat the incoming spell.
--   tick N+2  Grounding is gone and the target is still casting, so it goes
--             down again.
--
-- Two globals per cycle for the whole cast, and Grounding very likely replaced
-- before it ever absorbed anything. Earthbind has the same loop with the order
-- reversed (runTotems at the combat list sits ABOVE runAoE), so Strength of Earth
-- wins outright and Earthbind never stays up. sha_totem_air DEFAULTS to
-- "windfury", so no unusual configuration is needed -- just the ticked box.
--
-- The claim below is what makes the code deliver the trade the tooltips describe:
-- the maintained totem stands aside while the situational one is alive. The
-- dropdowns own the slot; a checkbox cannot -- so instead the checkbox takes a
-- LEASE on it, and the lease is short.
local slotClaim = {}            -- element -> { expires = ts, at = ts }
local SITUATIONAL_SECS = 45     -- vanilla duration of Grounding AND Earthbind
local CLAIM_GRACE = 2           -- see slotClaimed

local function claimSlot(element, secs)
    local now = (GetTime and GetTime()) or 0
    slotClaim[element] = { expires = now + (secs or SITUATIONAL_SECS), at = now }
end

-- Is a situational totem holding this element? `holder` is the spell that took
-- the lease, so the lease can be released EARLY when the bar says it is gone
-- (consumed by a spell, or killed) rather than making the maintained totem wait
-- out a timer that already ran down.
--
-- THE GRACE WINDOW IS LOAD BEARING. The totem bar does not show a totem on the
-- same tick it was cast, so an early-release check with no grace would read that
-- gap as "already gone", hand the slot straight back, and reinstate the exact
-- oscillation this guard exists to stop -- on the very first tick, every time.
local function slotClaimed(element, holder)
    local claim = slotClaim[element]
    if not claim then return false end
    local now = (GetTime and GetTime()) or 0
    if now >= claim.expires then
        slotClaim[element] = nil
        return false
    end
    if holder and (now - claim.at) >= CLAIM_GRACE then
        -- UNREADABLE IS NOT ABSENT: only a positively READ empty slot releases
        -- the lease. A refused GetTotemInfo must leave it standing, or combat
        -- taint alone would undo the whole fix.
        local active, _, readable = totemActive(holder)
        if readable and not active then
            slotClaim[element] = nil
            return false
        end
    end
    return true
end

-- === WHICH TOTEM PER ELEMENT ===========================================
--
-- One dropdown per element, resolved against what is actually trained. A
-- preference that is not trained yet falls back rather than dropping nothing,
-- which is what makes "Strength of Earth" a sane default at level 4 (Stoneskin)
-- as well as at level 10.
local function earthTotem()
    local want = setting("sha_totem_earth", "strength")
    if want == "none" then return nil end
    if want == "stoneclaw" and S.stoneclawTotem:Known() then return S.stoneclawTotem end
    if want == "stoneskin" and S.stoneskinTotem:Known() then return S.stoneskinTotem end
    if want == "strength" and S.strengthOfEarthTotem:Known() then return S.strengthOfEarthTotem end
    if S.strengthOfEarthTotem:Known() then return S.strengthOfEarthTotem end
    if S.stoneskinTotem:Known() then return S.stoneskinTotem end
    return nil
end

-- Which way the auto swap last went. See the deadband note in fireTotem.
local lastFireWasMagma = false

local function fireTotem(adds)
    local want = setting("sha_totem_fire", "auto")
    if want == "none" then return nil end
    if want == "magma" and S.magmaTotem:Known() then return S.magmaTotem end
    if want == "searing" and S.searingTotem:Known() then return S.searingTotem end
    -- AUTO: Searing normally, Magma once the pack is big enough -- the shape the
    -- guide describes for dungeons. Tied to the AoE toggle so one switch turns
    -- every multi-target behaviour off together.
    --
    -- WITH A DEADBAND, because a bare threshold thrashes. adds is re-counted every
    -- tick from C.enemies:Count over a 10-yard radius, and mobs walk in and out of
    -- that radius constantly: at 3 adds Magma replaces Searing, one mob steps out
    -- and at 2 adds Searing replaces Magma, it steps back in and they swap again.
    -- Each swap is a global and a full mana payment and neither totem is up long
    -- enough to pulse. So once Magma is the choice it takes a pack one SMALLER
    -- than the threshold to go back, not merely a pack at the line.
    if want == "auto" and enabled("sha_aoe") and S.magmaTotem:Known() then
        -- CLAMPED AT THE SLIDER'S OWN MINIMUM, because the deadband subtracts one
        -- and there is no floor under the result. gui.lua:240 declares min = 2, so
        -- the panel cannot produce 1 -- but a hand-edited or migrated saved value
        -- can, and at minAdds = 1 the lower arm becomes `adds >= 0`, which is true
        -- at ZERO enemies and out of combat. One tick with a single mob latched
        -- lastFireWasMagma and Magma then stayed the maintained fire totem for
        -- ever, with no way back: the deadband exists to stop a swap firing on
        -- jitter and at 1 it instead pinned the wrong totem permanently.
        local minAdds = number("sha_aoe_min_adds", 3)
        if minAdds < 2 then minAdds = 2 end
        local threshold = lastFireWasMagma and (minAdds - 1) or minAdds
        -- ONE assignment, not one per arm: two writes to the same name read as a
        -- duplicate-key collision to tools/check_dup_keys.py, and a gate that
        -- cries wolf on this bundle is a gate nobody reads on the next one.
        lastFireWasMagma = (adds >= threshold)
        if lastFireWasMagma then return S.magmaTotem end
    end
    if S.searingTotem:Known() then return S.searingTotem end
    if S.magmaTotem:Known() then return S.magmaTotem end
    return nil
end

local function waterTotem()
    local want = setting("sha_totem_water", "manaspring")
    if want == "none" then return nil end
    if want == "healingstream" and S.healingStreamTotem:Known() then return S.healingStreamTotem end
    if want == "manaspring" and S.manaSpringTotem:Known() then return S.manaSpringTotem end
    if S.manaSpringTotem:Known() then return S.manaSpringTotem end
    if S.healingStreamTotem:Known() then return S.healingStreamTotem end
    return nil
end

local function airTotem()
    local want = setting("sha_totem_air", "windfury")
    if want == "none" then return nil end
    if want == "windwall" and S.windwallTotem:Known() then return S.windwallTotem end
    if want == "grace" and S.graceOfAirTotem:Known() then return S.graceOfAirTotem end
    if want == "windfury" and S.windfuryTotem:Known() then return S.windfuryTotem end
    if S.windfuryTotem:Known() then return S.windfuryTotem end
    if S.graceOfAirTotem:Known() then return S.graceOfAirTotem end
    return nil
end

-- FIRE FIRST, because it is the only element that contributes damage on its own
-- and the only one Fire Nova depends on. Then earth (attack power or mitigation),
-- then water (the resource), then air (nothing before level 32).
--
-- EARTH AND AIR ARE SKIPPED WHILE A SITUATIONAL TOTEM HOLDS THEM -- Earthbind
-- holds earth, Grounding holds air. Without that, the maintained totem is dropped
-- straight back on top of the situational one and the pair oscillate for the whole
-- fight; see the lease note above.
local function runTotems(adds)
    local fire = fireTotem(adds)
    if fire and dropTotem(fire) then return true end
    if not slotClaimed("earth", S.earthbindTotem) then
        local earth = earthTotem()
        if earth and dropTotem(earth) then return true end
    end
    local water = waterTotem()
    if water and dropTotem(water) then return true end
    if not slotClaimed("air", S.groundingTotem) then
        local air = airTotem()
        if air and dropTotem(air) then return true end
    end
    return false
end

-- === WEAPON IMBUES =====================================================
--
-- The enhancement damage source at low level, and the one buff whose absence
-- costs more than any spell in this file.
--
-- GetWeaponEnchantInfo IS NOT A SOURCE OF "ABSENT" ON THIS CLIENT. Measured live
-- 2026-10-19 (classic_beta, level 6 shaman, out of combat), in the bundle's own
-- environment AND at the bridge: it returned
--     false, nil, nil, nil, false, nil, nil, nil, false, nil, nil, nil
-- while the main-hand tooltip, read in the same second, carried the line
--     "Rockbiter 1 (58 min)".
-- The old check believed the `false`, so every out-of-combat tick re-cast
-- Rockbiter (it LANDED every time -- the tooltip shows it), the casts drained
-- the mana bar, and in combat manaAbove(sha_mana_floor) then refused Earth
-- Shock and everything else: "only melee". The function is still asked first,
-- because a `true` from it is trustworthy; only its `false` is not.
--
-- THE TOOLTIP IS THE MEASURED SIGNAL. A temporary enchant is printed on the item
-- tooltip as "<Name> <rank> (<n> <unit>)". A private, hidden, named GameTooltip
-- WAS used; a named frame (and the GameTooltipTemplate children it makes) writes into _G, so the
-- scan now borrows Blizzard's own GameTooltip and backs off while it is showing.
-- Measured in the bundle env: CreateFrame/UIParent resolve, SetInventoryItem
-- fills 8 lines, and the enchant line reads as plain text out of combat. A
-- SECRET line (taint) or a throw is "cannot tell" (nil), never "absent".
--
-- Seconds left on a hand, 0 for "definitely absent", nil for "cannot tell".
local IMBUE_UNIT_SECS = {
    sec = 1, secs = 1, min = 60, mins = 60, hr = 3600, hrs = 3600,
    hour = 3600, hours = 3600,
}
local imbueTipFrame = nil          -- nil = not built yet, false = cannot build

local function imbueTip()
    if imbueTipFrame ~= nil then return imbueTipFrame or nil end
    local tip
    pcall(function()
        local env = getfenv(1)
        -- Blizzard's own tooltip: a GameTooltipTemplate frame of ours writes ~36 TopTextureN globals into _G.
        tip = env.GameTooltip
    end)
    imbueTipFrame = tip or false
    return tip
end

-- One tooltip line -> seconds left, or nil when it is not an enchant timer.
-- "(1.1 damage per second)" does not match (no text before the bracket), and
-- Use:/Equip: lines are skipped so an item's own cooldown text is never read
-- as an imbue.
local function imbueLineSecs(text)
    if type(text) ~= "string" then return nil end
    if text:find("^Use:") or text:find("^Equip:") or text:find("^Chance on hit") then
        return nil
    end
    local n, unit = text:match("^.- %((%d+) (%a+)%)$")
    local mult = unit and IMBUE_UNIT_SECS[unit:lower()]
    if not mult then return nil end
    return (tonumber(n) or 0) * mult
end

local function tipImbueSecs(slot)
    local tip = imbueTip()
    if not tip then return nil end
    local secs, scanned, borrowed = nil, false, false
    pcall(function()
        local env = getfenv(1)
        local iss = env.issecretvalue
        if tip:IsShown() then return end           -- the shared tooltip is in use: cannot tell, retry next tick
        borrowed = true
        tip:SetOwner(env.UIParent, "ANCHOR_NONE")
        tip:ClearLines()
        tip:SetInventoryItem("player", slot)
        local n = tip:NumLines()
        if iss and iss(n) then return end
        if type(n) ~= "number" or n < 1 then return end
        -- Lines are read through the tooltip's own regions, not its TextLeftN globals. Its
        -- FontStrings interleave left and right text, so they are all read and the imbue
        -- pattern (text, then "(n unit)") picks the line out.
        local regions = { tip:GetRegions() }
        local read = 0
        for i = 1, #regions do
            local fs = regions[i]
            if fs and fs.GetObjectType and fs:GetObjectType() == "FontString" then
                read = read + 1
                local t = fs:GetText()
                if t ~= nil and iss and iss(t) then return end    -- cannot tell
                local s = imbueLineSecs(t)
                if s then
                    -- An enchant line with a 0 timer is still an enchant on the
                    -- weapon; reading it as 0 would re-imbue on every tick.
                    secs = (s > 0) and s or 99999
                    return
                end
            end
        end
        if read < n then return end            -- fewer FontStrings than lines: cannot tell
        scanned = true
    end)
    if borrowed then pcall(function() tip:Hide() end) end
    if secs then return secs end
    if scanned then return 0 end
    return nil
end

local function handImbueSecs(offhand)
    local secs
    local fn = envFn("GetWeaponEnchantInfo")
    if fn then
        pcall(function()
            local hasMH, mhExp, _mhCharges, _mhId, hasOH, ohExp = fn()
            local has, exp
            if offhand then has, exp = hasOH, ohExp else has, exp = hasMH, mhExp end
            -- ONLY A PLAIN true IS USED. A secret makes the comparison throw
            -- (caught), and false is not trusted -- see the header.
            if has == true then
                local ms = plainNum(exp)
                if ms and ms > 0 then secs = ms / 1000 else secs = 99999 end
            end
        end)
    end
    if secs then return secs end
    return tipImbueSecs(offhand and 17 or 16)
end

-- Is a WEAPON equipped in the off hand? Not just "anything": a shield or a
-- held-in-off-hand item cannot take an imbue, so it reads "no enchant" for
-- ever and, before this check, made the off-hand branch re-cast every tick.
-- Measured 2026-10-19: the level 6 shaman's off hand was item 2211, and
-- C_Item.GetItemInfoInstant(2211) answers classID 4 (Armor / Shields); the
-- main-hand mace (36) answers classID 2 (Weapon). Unreadable answers false --
-- nothing is imbued on a guess.
local function offHandEquipped()
    local readable, id = C.EquippedItem(C.SLOT.OFFHAND)
    if not readable or id == nil then return false end
    local isWeapon = false
    pcall(function()
        local CI = getfenv(1).C_Item
        local classID = select(6, CI.GetItemInfoInstant(id))
        isWeapon = (classID == 2)
    end)
    return isWeapon
end

local function wantedImbue()
    local want = setting("sha_imbue", "auto")
    if want == "windfury" and S.windfuryWeapon:Known() then return S.windfuryWeapon end
    if want == "frostbrand" and S.frostbrandWeapon:Known() then return S.frostbrandWeapon end
    if want == "flametongue" and S.flametongueWeapon:Known() then return S.flametongueWeapon end
    if want == "rockbiter" and S.rockbiter:Known() then return S.rockbiter end
    -- AUTO follows the guide: Rockbiter's free attack power is what it credits
    -- for making the early levels easy, and Windfury replaces it at 30. It does
    -- NOT guess at weapon speed -- that would be a silent decision the user
    -- cannot see, and the dropdown exists so they can make it themselves.
    if want == "auto" and S.windfuryWeapon:Known() then return S.windfuryWeapon end
    if S.rockbiter:Known() then return S.rockbiter end
    if S.flametongueWeapon:Known() then return S.flametongueWeapon end
    if S.frostbrandWeapon:Known() then return S.frostbrandWeapon end
    return nil
end

-- WHAT WE LAST APPLIED. This is the only way to act on a changed dropdown: the
-- rotation does not map the tooltip's enchant name back to a spell, so
-- switching from Rockbiter to Flametongue would otherwise do nothing until the
-- old imbue lapsed. nil means we have applied nothing this session and
-- therefore have no grounds to overwrite whatever is on the weapon.
local lastImbueName = nil

-- THE BACK-OFF: A FAILING IMBUE CAN NEVER STARVE THE ROTATION AGAIN.
--
-- Every attempt on a hand arms a wait before that hand may be tried again:
-- sha_imbue_retry seconds after the first, doubling on each consecutive
-- attempt that is NOT followed by the imbue being seen, capped at five
-- minutes. Seeing the imbue on the hand resets the count. So whatever goes
-- wrong -- a cast the server refuses, a hand that cannot hold an imbue, a read
-- that keeps answering "absent" -- costs one global every 10 s, then 20, 40 ...
-- instead of every global for ever.
local IMBUE_BACKOFF_MAX = 300
local imbueFails = { main = 0, off = 0 }
local imbueRetryAt = { main = 0, off = 0 }

local function imbueNow()
    return (GetTime and GetTime()) or 0
end

local function imbueWaiting(hand)
    return imbueNow() < imbueRetryAt[hand]
end

local function imbueAttempt(hand, imbue)
    if imbueWaiting(hand) then return false end
    if not imbue:Cast(player) then return false end
    lastImbueName = imbue.name
    local fails = imbueFails[hand] + 1
    imbueFails[hand] = fails
    local wait = number("sha_imbue_retry", 10) * (2 ^ (fails - 1))
    if wait > IMBUE_BACKOFF_MAX then wait = IMBUE_BACKOFF_MAX end
    imbueRetryAt[hand] = imbueNow() + wait
    return true
end

local function runImbue()
    local imbue = wantedImbue()
    if not imbue then return false end

    local refresh = number("sha_imbue_refresh", 60)

    -- A DELIBERATE OVERWRITE: the user changed the dropdown, so apply the new
    -- choice once rather than waiting out the old one.
    if lastImbueName and lastImbueName ~= imbue.name then
        return imbueAttempt("main", imbue)
    end

    -- nil is "cannot tell" and is left alone.
    local mh = handImbueSecs(false)
    if mh and mh >= refresh then imbueFails.main = 0 end
    if mh and mh < refresh then
        if imbueAttempt("main", imbue) then return true end
    end

    -- THE OFF HAND. The client decides which hand a cast lands on -- it takes the
    -- unimbued one -- so this toggle controls whether the off hand is INSPECTED,
    -- not which hand is targeted. Only a WEAPON in the off hand is inspected.
    if enabled("sha_imbue_offhand") and offHandEquipped() then
        local oh = handImbueSecs(true)
        if oh and oh >= refresh then imbueFails.off = 0 end
        if oh and oh < refresh then
            if imbueAttempt("off", imbue) then return true end
        end
    end
    return false
end

-- === THE SELF SHIELD ===================================================
--
-- Lightning, Water and Earth Shield share ONE slot, so this is a choice resolved
-- against what is trained, and the presence check counts all three.
local function wantedShield()
    local want = setting("sha_shield", "auto")
    if want == "none" then return nil end
    if want == "earth" and S.earthShield:Known() then return S.earthShield end
    if want == "water" and S.waterShield:Known() then return S.waterShield end
    if want == "lightning" and S.lightningShield:Known() then return S.lightningShield end
    -- AUTO is Lightning Shield, quoting the guide directly: "You should keep your
    -- Lightning Shield up between pulls, just to optimize your passive damage
    -- while also still using some leftover mana."
    if S.lightningShield:Known() then return S.lightningShield end
    if S.waterShield:Known() then return S.waterShield end
    if S.earthShield:Known() then return S.earthShield end
    return nil
end

local function runShield()
    local shield = wantedShield()
    if not shield then return false end
    -- In combat a refresh spends mana and a global on a buff whose charges are
    -- usually gone by the time it mattered, so it is opt-in. Out of combat the
    -- only thing it costs is the mana, which is what the floor below is for.
    if player.combat and not enabledOff("sha_shield_combat") then return false end
    if not manaAbove(number("sha_shield_mana", 25)) then return false end
    -- ALL THREE COUNT, at any rank: a shield somebody else's higher rank put on
    -- you satisfies the slot, and casting into it would fail for ever.
    if not buffMissing(shield, { S.lightningShield, S.waterShield, S.earthShield }) then
        return false
    end
    return shield:Cast(player) and true or false
end

-- === HEALING ===========================================================
--
-- The guide's own justification for a DPS spec carrying heals: "you can always
-- utilize your healing spells to either support your healer in a dungeon or to
-- quickly convert mana into health during a tough solo adventure."
local function bestHeal()
    local want = setting("sha_heal_pick", "auto")
    if want == "big" and S.healingWave:Known() then return S.healingWave end
    if want == "lesser" and S.lesserHealingWave:Known() then return S.lesserHealingWave end
    -- AUTO: the fast one in combat, the efficient one out of it. A 2.5 second
    -- cast that completes after you are dead heals nobody, and out of combat the
    -- only thing that matters is mana per point of health.
    if want == "auto" then
        if player.combat and S.lesserHealingWave:Known() then return S.lesserHealingWave end
        if S.healingWave:Known() then return S.healingWave end
    end
    if S.healingWave:Known() then return S.healingWave end
    if S.lesserHealingWave:Known() then return S.lesserHealingWave end
    return nil
end

local function runSelfHeal()
    if not enabled("sha_heal_self") then return false end
    local hp = player.hp
    if type(hp) ~= "number" or player.hpMax <= 0 then return false end
    if hp > number("sha_heal_self_hp", 50) then return false end
    -- The healing floor is deliberately almost zero. Mana you die holding was
    -- wasted, and there is no worse use of the last of the bar than saving it.
    if not manaAbove(number("sha_heal_mana", 5)) then return false end

    -- RIPTIDE FIRST: instant, so unlike every other heal here it does not pin you
    -- in place while something is hitting you. Level 40 rune, dark before that.
    if enabled("sha_riptide") and S.riptide:Known() and S.riptide:Cooldown() <= 0 then
        if S.riptide:Cast(player) then return true end
    end
    -- CAST-TIME HEALS NEED US STANDING STILL (owner, 2026-10-20). Moving cancels
    -- the cast; on 2026-10-20 a running shaman started Healing Wave 11 times while
    -- fleeing and landed none. Riptide above is instant and still allowed.
    if player.moving then return false end
    local heal = bestHeal()
    if heal and heal:Cast(player) then return true end
    return false
end

-- Party members under a health threshold. Returns the lowest one and the count.
--
-- A MEMBER WHOSE HEALTH CANNOT BE READ IS SKIPPED, not counted as full and not
-- counted as hurt: healing a unit on a guess spends mana on nothing, and
-- reporting it hurt would drag Chain Heal in on a fabrication.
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
    if not enabled("sha_heal_party") then return false end
    if not manaAbove(number("sha_heal_mana", 5)) then return false end
    local threshold = number("sha_heal_party_hp", 45)
    local unit, hurt = lowestHurtFriend(threshold)
    if not unit then return false end

    -- CHAIN HEAL when several are hurt at once -- that is the only situation in
    -- which its mana cost beats a single-target heal.
    if enabled("sha_chain_heal") and S.chainHeal:Known()
        and hurt >= number("sha_chain_heal_injured", 3) then
        if S.chainHeal:Cast(unit) then return true end
    end
    if enabled("sha_riptide") and S.riptide:Known() and S.riptide:Cooldown() <= 0 then
        if S.riptide:Cast(unit) then return true end
    end
    local heal = bestHeal()
    if heal and heal:Cast(unit) then return true end
    return false
end

-- Resurrect, out of combat only -- Ancestral Spirit is a ten second cast and
-- cannot be used in a fight anyway. ONLY ON A POSITIVE "dead": an unreadable unit
-- is a question, and casting a rez at it every tick is the wrong answer.
local function runRez()
    if not enabled("sha_rez") then return false end
    if not S.ancestralSpirit:Known() then return false end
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
        if isDead and S.ancestralSpirit:Cast(unit) then return true end
    end
    return false
end

-- === GHOST WOLF ========================================================
--
-- FAILS CLOSED ON AN UNREADABLE MOUNT STATE, which is the opposite of everything
-- else in this file, and on purpose: casting Ghost Wolf while mounted DISMOUNTS
-- the player, so being wrong here actively undoes what they were doing. Every
-- other unknown in this bundle costs a wasted global at worst.
local function runGhostWolf()
    if not enabledOff("sha_ghost_wolf") then return false end
    if not S.ghostWolf:Known() then return false end
    if not player.moving then return false end
    -- player.mounted is true / false / nil. ONLY a definite false lets this
    -- through: nil (unreadable) counts as mounted, as it always did.
    if player.mounted ~= false then return false end
    if not buffMissing(S.ghostWolf) then return false end
    return S.ghostWolf:Cast(player) and true or false
end

-- === THE PULL ==========================================================
--
-- A pull is a pull: out of combat and at range only. Once the mob is on you the
-- cast has nothing left to buy -- the mob is already here -- and you have paid
-- mana for it, which is the whole argument of the guide's rotation section.
local function runPull()
    local want = setting("sha_pull", "lightningBolt")
    if want == "none" then return false end
    if not (target.exists and target.enemy) or target.dead then return false end
    local d = targetRange()
    if not d or d < number("sha_pull_range", 25) then return false end
    if not manaAbove(number("sha_mana_floor", 35)) then return false end

    local spell
    if want == "flameShock" then spell = S.flameShock
    elseif want == "earthShock" then spell = S.earthShock
    else spell = S.lightningBolt end
    if not (spell and spell:Known()) then return false end
    return spell:Cast(target) and true or false
end

-- === AUTO ATTACK =======================================================
--
-- NOT A CAST AND NOT A GLOBAL, so this returns nothing and never stops the
-- priority list -- it is called on the way past. On a spec whose damage IS the
-- weapon swing, a rotation that forgets to start swinging does nothing at all
-- however good its spell priority is.
--
-- The command, its rate limit (once per target per 2 s) and its guards (a living
-- enemy target, not known to be out of melee -- unknown range does not refuse --
-- and not while already swinging) now live in C.StartAttack. Only the user's
-- toggle stays here.
local function attackIfNeeded()
    if not enabled("sha_auto_attack") then return end
    C.StartAttack(target)
end

-- === WHO IS ATTACKING US ===============================================
--
-- Nameplates are the only source of a unit TOKEN for an arbitrary nearby mob on
-- this client (object-manager entries carry a guid and a pointer but no token,
-- and ObjectTarget does not exist here). The plate field is `unitToken` on 1.60,
-- not retail's `namePlateUnitToken`; both are read. Same shape as the mage and
-- warlock bundles, which is deliberate -- this is bot-wide behaviour, not a
-- class opinion.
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
    if not enabled("sha_engage_party") then return out end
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
    if not enabled("sha_face_when_attacked") then return nil end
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
    local secs = number("sha_engage_respect_clear", 5)
    if secs <= 0 then return false end
    return (((GetTime and GetTime()) or 0) - manualClearAt) < secs
end

-- === COMBAT RUNGS ======================================================

-- THE INTERRUPT, and it is cheaper to reach than plain shock damage: it ignores
-- the damage mana floor, because an interrupt is worth mana the rotation was
-- saving and a damage shock is not. It still respects its own hard floor.
local function runInterrupt()
    if not enabled("sha_earth_shock_interrupt") then return false end
    if not S.earthShock:Known() then return false end
    if not C.ShouldInterrupt(target) then return false end    -- casting OR channelling
    if not manaAbove(number("sha_interrupt_mana", 10)) then return false end
    return S.earthShock:Cast(target) and true or false
end

-- GROUNDING sits BELOW the interrupt on purpose. Earth Shock stops the cast
-- outright for a shock's worth of mana; Grounding eats one spell and costs the
-- AIR SLOT for its whole duration, so it is the answer when the shock is on
-- cooldown or untrained, not the first answer.
-- It does NOT ask C.ShouldInterrupt, unlike Earth Shock: that helper refuses a
-- cast flagged un-interruptible, which is right for a shock that has to stop
-- the cast and wrong here, because Grounding absorbs the spell whether or not
-- it could have been interrupted. Casting OR channelling is the whole test.
local function runGrounding()
    if not enabledOff("sha_grounding") then return false end
    if not S.groundingTotem:Known() then return false end
    if not (target.casting or target.channeling) then return false end
    if not manaAbove(number("sha_totem_mana_floor", 30)) then return false end
    if totemDown(S.groundingTotem) then return false end
    if S.groundingTotem:Cast(player) then
        lastDropAt[S.groundingTotem.name] = (GetTime and GetTime()) or 0
        -- TAKE THE AIR SLOT, so runTotems below does not put Windfury straight
        -- back on top of the totem we just placed to eat this cast.
        claimSlot("air")
        return true
    end
    return false
end

-- FIRE NOVA. The guide's headline: "Drop a Fire Totem and use Fire Nova on
-- cooldown ... This should yield your highest possible damage output in group
-- dungeons."
--
-- IT NEEDS A FIRE TOTEM ON THE FIELD -- on this build Fire Nova is a spell that
-- detonates your fire totem, not a totem of its own. When the totem bar cannot be
-- read we try anyway and let the client refuse: Spell:Castable already asks
-- C_Spell.IsSpellUsable, which answers false when the requirement is unmet, so
-- the cost of failing open here is one comparison rather than a wasted global.
local function fireTotemOut()
    -- ONLY TOTEMS WE HAVE ACTUALLY TRAINED are worth asking about. Without this
    -- the answer would depend on Magma's rank chain, which the static table
    -- supplies from level 1 whether or not the spell is learned -- so the
    -- "cannot tell" arm would be reached for the wrong reason.
    if not envFn("GetTotemInfo") then return true end     -- cannot tell: try
    -- THE THIRD RETURN VALUE IS USED, and that is the whole fix. These two lines
    -- called a three-value function in BOOLEAN context, so `readable` was thrown
    -- away: when GetTotemInfo is refused under taint both answered false, this
    -- returned false, and runFireNova's `if not fireTotemOut()` refused for ever.
    -- The fail-open the comment above promises was implemented only for the
    -- envFn-absent case; the runtime throw -- the case that actually happens --
    -- fell through and failed CLOSED. Fire Nova is the guide's headline
    -- Enhancement recommendation and the tooltip sells it as exactly that, so the
    -- user ticked the box they were told to tick and nothing happened.
    for _, t in ipairs({ S.searingTotem, S.magmaTotem }) do
        if t:Known() then
            local active, _, readable = totemActive(t)
            if active then return true end
            if not readable then return true end          -- cannot tell: try
        end
    end
    return false
end

local function runFireNova(adds)
    if not enabled("sha_fire_nova") then return false end
    if not S.fireNova:Known() then return false end
    if adds < number("sha_fire_nova_min_adds", 2) then return false end
    if not manaAbove(number("sha_mana_floor", 35)) then return false end
    if not fireTotemOut() then return false end
    return S.fireNova:Cast(player) and true or false
end

local function runAoE(adds)
    if not enabled("sha_aoe") then return false end
    if adds < number("sha_aoe_min_adds", 3) then return false end

    -- EARTHBIND before Chain Lightning: slowing a pack is what stops it killing
    -- you, and damage you cannot survive to deal is worth nothing. It costs the
    -- EARTH slot, which is why it ships off.
    if enabledOff("sha_earthbind") and S.earthbindTotem:Known()
        and adds >= number("sha_earthbind_min_adds", 3)
        and manaAbove(number("sha_totem_mana_floor", 30))
        and not totemDown(S.earthbindTotem) then
        if S.earthbindTotem:Cast(player) then
            lastDropAt[S.earthbindTotem.name] = (GetTime and GetTime()) or 0
            -- TAKE THE EARTH SLOT. runTotems sits ABOVE this rung in the combat
            -- list, so without the lease Strength of Earth replaces Earthbind on
            -- the very next tick and the slow never lands.
            claimSlot("earth")
            return true
        end
    end

    -- CHAIN LIGHTNING is a hard cast, so it pins you in place in the middle of a
    -- pack, which is the worst place to be pinned. Level 32.
    if enabled("sha_chain_lightning") and S.chainLightning:Known()
        and manaAbove(number("sha_mana_floor", 35)) then
        if S.chainLightning:Cast(target) then return true end
    end
    return false
end

-- THE INSTANTS. Everything here is off the global cooldown only -- no cast time,
-- so nothing here stops you moving -- which is the entire reason these rungs sit
-- above the hard casts on a spec whose job is to stay in melee and keep swinging.
local function runInstants()
    local floor = number("sha_mana_floor", 35)
    if not manaAbove(floor) then return false end
    local hp = targetHp()

    -- STORMSTRIKE: the Enhancement talent, two instant weapon strikes and a nature
    -- vulnerability. Bound by id (spells.lua); Known() is false without the talent.
    if enabled("sha_stormstrike") and S.stormstrike:Known() then
        if S.stormstrike:Cast(target) then return true end
    end
    -- LAVA LASH: an off-hand strike, strongest with Flametongue on that hand.
    if enabled("sha_lava_lash") and S.lavaLash:Known() then
        if S.lavaLash:Cast(target) then return true end
    end
    -- MOLTEN BLAST: instant nuke on a short cooldown.
    if enabled("sha_molten_blast") and S.moltenBlast:Known() then
        if S.moltenBlast:Cast(target) then return true end
    end

    -- THE SHOCKS SHARE ONE COOLDOWN in vanilla, so this is a choice between them
    -- rather than a sequence, and the order below is the priority.
    --
    -- FROST SHOCK FIRST, and only on a runner. Classic mobs FLEE at low health
    -- and a fleeing mob pulls its friends on the way out, which is the most
    -- common way a levelling pull becomes a death. An unreadable health value is
    -- NOT treated as low -- inventing a runner would spend the shared shock
    -- cooldown on a slow nobody needed.
    if enabled("sha_frost_shock") and S.frostShock:Known()
        and hp and hp <= number("sha_frost_shock_hp", 25) then
        if S.frostShock:Cast(target) then return true end
    end

    -- FLAME SHOCK: the only dot, and the only shock that pays for itself over
    -- time. Refreshed rank-aware, and skipped on something about to die -- most
    -- of the ticks would never happen. Unreadable health counts as HIGH so the
    -- dot still goes out.
    if enabled("sha_flame_shock") and S.flameShock:Known()
        and (hp == nil or hp >= number("sha_flame_shock_hp", 40))
        and dotMissing(S.flameShock, target) then
        if S.flameShock:Cast(target) then return true end
    end

    -- EARTH SHOCK as plain damage, last of the three: no slow, no dot, just the
    -- shock cooldown spent on a hit.
    if enabled("sha_earth_shock") and S.earthShock:Known() then
        if S.earthShock:Cast(target) then return true end
    end
    return false
end

-- THE HARD CASTS, which all pin you in place for their duration and therefore
-- sit at the bottom of the list.
local function runHardCasts()
    if not manaAbove(number("sha_mana_floor", 35)) then return false end

    if enabled("sha_lava_burst") and S.lavaBurst:Known() then
        if S.lavaBurst:Cast(target) then return true end
    end

    -- PURGE, and only at enemy PLAYERS. This client will not tell us whether a
    -- buff is magic (no dispel type is available anywhere -- see the header), so
    -- against mobs this would fire blind at anything with an aura and spend mana
    -- removing something that did not matter. buffCount is nil when auras cannot
    -- be read, and nil is not a reason to cast.
    if enabledOff("sha_purge") and S.purge:Known() and target.player then
        local n = target.buffCount
        if type(n) == "number" and n > 0 then
            if S.purge:Cast(target) then return true end
        end
    end

    -- LIGHTNING BOLT AS FILLER, off by default. The guide argues against it
    -- directly: standing still for the cast costs the auto attack that is your
    -- real damage, and drains the mana you wanted for the next pull.
    if enabledOff("sha_lightning_filler") and S.lightningBolt:Known() then
        if S.lightningBolt:Cast(target) then return true end
    end
    return false
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off
-- when the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = { ["Frost Shock"] = "sha_frost_shock", ["Earth Shock"] = "sha_earth_shock" }
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

shaman:Init(function()
    noteTargetChange()

    -- === ENGAGE =========================================================
    -- Before the combat gate: when a party member pulls we are not in combat
    -- yet, and that is exactly when a target should be picked.
    local engageMob
    if enabled("sha_auto_engage") then
        engageMob = findAttacker(defendTokens())
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    -- HEALING MYSELF SITS ABOVE THE COMBAT SPLIT AND ABOVE THE TARGET GUARD.
    -- Being beaten on with nothing selected is exactly when a heal matters, and a
    -- dead shaman does no damage at all.
    -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a
    -- definite not-mounted (player.mounted == false) lets upkeep through -- nil
    -- counts as mounted, the runGhostWolf idiom. In combat nothing changes.
    if (player.combat or player.mounted == false) and runSelfHeal() then return end

    -- === OUT OF COMBAT ==================================================
    if not player.combat and not engageMob then
        -- MOUNTED: no imbue, shield, rez, heal or totem (bug #93). The pull is
        -- engagement, not upkeep, and stays: dismounting to fight is wanted.
        if player.mounted ~= false then
            if runPull() then return end
            return
        end
        if runImbue() then return end
        if runShield() then return end
        if runRez() then return end
        if runGroupHeal() then return end
        -- THE TOGGLE IS TESTED HERE AS WELL AS INSIDE dropTotem, which looks
        -- redundant and is not: meleeAdds walks the whole hostile bucket, and
        -- paying for that on every out-of-combat tick to be told "combat only,
        -- refused" is real work for a guaranteed no. dropTotem still enforces it,
        -- so the gate cannot be bypassed by a future caller that forgets.
        if not enabled("sha_totem_combat_only") and runTotems(meleeAdds()) then return end
        if runGhostWolf() then return end
        if runPull() then return end
        return
    end

    -- === IN COMBAT ======================================================
    if runShield() then return end

    if not (target.exists and target.enemy) or target.dead then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    -- FREE, AND THEREFORE FIRST. attackIfNeeded costs no global and returns
    -- nothing, so it never stops the list -- see its own note on why a spec that
    -- forgets to swing does nothing however good its spell priority is.
    attackIfNeeded()

    if runInterrupt() then return end
    if runGrounding() then return end
    if runGroupHeal() then return end

    local adds = meleeAdds()
    if runTotems(adds) then return end
    if runFireNova(adds) then return end
    if runAoE(adds) then return end
    if runInstants() then return end
    if runHardCasts() then return end
end)

return shaman
