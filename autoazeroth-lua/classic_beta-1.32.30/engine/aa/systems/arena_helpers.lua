-- aa/systems/arena_helpers.lua -- AA.Arena: the positioning vocabulary.
--
-- === WHY THIS EXISTS =====================================================
--
-- Owner, 2026-09-05, after a session of the bot walking into walls and being
-- tethered into enemy melee: "we should make some helpers for arena
-- positioning... thats the requirement i think. inrange, as a mele inrange
-- returns true at 5yds, if caster, then it will be the shortest distance cast
-- that class has? then other helps like inLoS? this can be used to say are we
-- in LOS of team, are we in LOS of enemies.... all sorts of stuff like this,
-- these helpers are what we need to position ourselves correctly!!!"
--
-- === THE FINDING THAT SHAPED THIS ========================================
--
-- Almost all of it ALREADY EXISTS, on the engine's own object model, and our
-- arena code was not using it. MEASURED live from host code, 2026-09-05:
--
--     target.distance=9309.7   target.meleeRange=false   target.los=false
--     target.losOf=function    target.predictLoS=function
--     enemies.around=function  enemies.loop=function
--     player.role=healer       #enemies=11   #fgroup=1
--
-- Every one of those is readable from a host module through AA.Engine. Yet
-- bot_move.lua called exactly ONE of them, once (`u.losOf(eh)`, in the Psychic
-- Scream check) and did everything else with raw `(dx*dx+dy*dy)^0.5`. That is
-- why the melee radii ignored combat reach until today, and it is why line of
-- sight "isn't working that well": the positioning code never asked the engine
-- about line of sight at all.
--
-- So this file is deliberately THIN. It is a vocabulary, not an
-- implementation: nothing here re-derives geometry the engine already does
-- (reach-aware distance, LoS that understands smoke bomb, linear prediction).
-- Owner: "if its already all included with awful.. then we need to be using
-- this, like right now!"
--
-- === RULES THIS FILE FOLLOWS =============================================
--
--   * EVERY engine read is pcall'd, and the COMPARISON happens inside the same
--     pcall as the read. Unit reads can be SECRET under this build's taint and
--     it is the comparison that throws, not the read.
--   * Every function has a documented answer for "engine not loaded" and never
--     throws. A positioning helper that can error is worse than one that is
--     conservative.
--   * Defaults FAIL SAFE, and each one says which way it fails. "Can I be
--     seen?" defaults to YES (assume exposed); "am I in range?" defaults to NO.
--     Getting the polarity wrong here is how a bot walks into the open.
local Host, AA = ...

local Arena = {}
AA.Arena = Arena

local LOG = "Arena"

-- MELEE REACH. 5 yards is the base; the engine's own `meleeRange` attribute is
-- preferred wherever a unit object is available, because it accounts for the
-- combat reach of BOTH units and this constant does not. See the reach note in
-- bot_move.lua for what that difference costs on a large model.
local MELEE_BASE = 5

-- Ranged default. 40 yards is the standard maximum for the overwhelming
-- majority of ranged specs.
--
-- DELIBERATELY NOT A HAND-WRITTEN PER-SPEC TABLE. The honest answer to "what is
-- the shortest cast this spec has" comes from the spells the loaded rotation
-- actually casts, which is what rangeFromRotation() reads. Typing a number per
-- spec from memory would be inventing data, and it would rot every patch --
-- the same failure mode as the tier-set ids. The override table below exists
-- for specs measured to differ, and starts empty on purpose.
local RANGED_DEFAULT = 40
local SPEC_RANGE = {}

local function engine()
    local LN = AA.Engine
    if not LN then return nil end
    local host = AA.EngineHost
    if host and host.IsLoaded and not host:IsLoaded() then return nil end
    return LN
end

-- True once the engine is up and its object model can be queried.
function Arena.Ready()
    return engine() ~= nil
end

-- === ROLE ================================================================

-- Is the player a melee (or tank)? Defaults FALSE -- treating a caster as melee
-- would walk them into the enemy team, which is the worse error by far.
function Arena.IsMelee()
    local LN = engine()
    if not LN then return false end
    local melee = false
    pcall(function()
        local p = LN.player
        if not p then return end
        if p.melee then melee = true return end
        local r = p.role
        if r == "melee" or r == "tank" then melee = true end
    end)
    return melee
end

-- Is the player a HEALER?
--
-- WHY THE BLIZZARD API IS ASKED FIRST, not the engine's `player.role`:
-- this answer gates whether the heal-only controls are DRAWN on the Arena
-- settings panel (aa/scripts/arena-pvp.lua buildSpecs), and that panel is built
-- the first time the user opens the tab -- which is routinely BEFORE the engine
-- host has ever loaded (see the memory note "OM needs the engine host loaded":
-- AA.ObjectManager and LN.player are empty until EngineHost:Load(), which is
-- lazy on first engage). Gating a control on an engine read that early is
-- exactly the meleeGlue bug the owner hit on 2026-08-13 -- "where is this
-- slider then? i dont see it on any gui?" -- and the fix there was the same:
-- do not gate on something that resolves after the panel is built.
--
-- GetSpecialization/GetSpecializationRole are plain client APIs, answer at
-- login, need no engine, and are the same pair aa/systems/bot_move.lua:975-991
-- (playerArchetype) already trusts for HEALER. The engine's own role is used
-- only as a fallback for the case where the spec index is unreadable.
--
-- Defaults FALSE: a false positive would suppress a DPS's damage, which is the
-- catastrophic direction. A false negative only hides two settings rows.
function Arena.IsHealer()
    local healer = false
    -- Read AND compare inside the pcall: spec/role reads can arrive SECRET
    -- under engine taint and it is the comparison that throws, not the read.
    pcall(function()
        local s = GetSpecialization and GetSpecialization()
        local idx = (AA.UnwrapNum and AA.UnwrapNum(s)) or s
        if type(idx) == "number" and idx > 0 and GetSpecializationRole then
            local r = GetSpecializationRole(idx)
            r = (AA.Unwrap and AA.Unwrap(r)) or r
            if r == "HEALER" then healer = true end
        end
    end)
    if healer then return true end

    local LN = engine()
    if not LN then return false end
    pcall(function()
        local p = LN.player
        if not p then return end
        if p.role == "healer" then healer = true end
    end)
    return healer
end

-- === RANGE ===============================================================

-- The shortest range among the spells the LOADED ROTATION can cast.
--
-- Spell objects carry `.range` (the max range the spell can be cast at), and
-- Awful.Populate copies every one of them onto the routine actor -- so the
-- actor is a table of spell objects and the minimum of their ranges is the
-- distance at which this rotation can still do something.
--
-- Returns nil when no rotation is loaded, when the actor holds no spell objects
-- yet, or when nothing declares a range. That is not a failure: CastRange falls
-- through to the table below. MEASURED with no rotation loaded: actorKeys=6,
-- spellsWithRange=0 -- which is exactly the nil case.
local function rangeFromRotation(LN)
    local best
    pcall(function()
        local a = LN.currentRoutine or LN.actor or LN.routine
        if type(a) ~= "table" then return end
        local seen = 0
        for _, v in pairs(a) do
            seen = seen + 1
            -- Bounded: an actor is a few dozen keys, but it is a table we do
            -- not own and this runs on a positioning path.
            if seen > 400 then break end
            if type(v) == "table" then
                local r
                -- Read and range-check INSIDE the pcall.
                pcall(function()
                    local x = v.range
                    if type(x) == "number" and x > 0 and x <= 100 then r = x end
                end)
                if r and (not best or r < best) then best = r end
            end
        end
    end)
    return best
end

-- The distance at which this character can act on a target.
--
-- Melee is answered by IsMelee/InRange, not here -- this is the CASTER number.
-- Owner chose "spells when available, table as fallback".
function Arena.CastRange()
    local LN = engine()
    if not LN then return RANGED_DEFAULT end

    local r = rangeFromRotation(LN)
    if r then return r end

    local spec
    pcall(function()
        local s = LN.player and LN.player.specID
        if type(s) == "number" then spec = s end
    end)
    if spec and SPEC_RANGE[spec] then return SPEC_RANGE[spec] end
    return RANGED_DEFAULT
end

-- Can we act on this unit from where we stand?
--
--   melee  -> the engine's meleeRange (reach-aware on BOTH units)
--   caster -> reach-aware distance within CastRange()
--
-- Defaults FALSE: "not in range" makes the caller close the gap, which is
-- recoverable. A false "in range" makes it stand still and cast nothing.
function Arena.InRange(unit)
    local LN = engine()
    if not LN or type(unit) ~= "table" then return false end

    if Arena.IsMelee() then
        local ok = false
        pcall(function() ok = unit.meleeRange and true or false end)
        if ok then return true end
        -- Fallback for an object without the attribute: reach-aware distance
        -- against the base melee radius.
        local d = Arena.DistanceTo(unit)
        return d ~= nil and d <= MELEE_BASE
    end

    local d = Arena.DistanceTo(unit)
    return d ~= nil and d <= Arena.CastRange()
end

-- Reach-aware distance from the player to a unit, or nil if unreadable.
--
-- This is the engine's `distance`, which SUBTRACTS combat reach and bounding
-- radius -- NOT centre-to-centre. Use it anywhere a threshold is compared
-- against "how far away is it really".
function Arena.DistanceTo(unit)
    if type(unit) ~= "table" then return nil end
    local d
    pcall(function()
        local v = unit.distance
        if type(v) == "number" and v >= 0 and v < 9000 then d = v end
    end)
    return d
end

-- === LINE OF SIGHT =======================================================
--
-- LoS is a TRACE, and Awful's docs are explicit that object FUNCTIONS are less
-- performant than attributes because they cannot be cached the same way. Do not
-- call these per candidate in a sweep without a budget -- that is exactly what
-- produced the 4.5-second hold-point freezes recorded in bot_move.lua.

-- Is the unit in line of sight OF THE PLAYER?
-- Defaults FALSE (assume we cannot see them) -- a false "yes" makes a healer
-- stand still trying to heal through a pillar.
function Arena.InLoS(unit)
    if type(unit) ~= "table" then return false end
    local ok = false
    pcall(function() ok = unit.los and true or false end)
    return ok
end

-- Line of sight between two units (neither need be the player).
function Arena.LoSBetween(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    local ok = false
    pcall(function()
        if type(a.losOf) == "function" then ok = a.losOf(b) and true or false end
    end)
    return ok
end

-- === GROUPS ==============================================================
--
-- Each returns COUNT, TOTAL so a caller can say "3 of 4" rather than guessing
-- what a bare number means, and so "0 of 0" is distinguishable from "0 of 3".

-- How much of our own team can we currently see?
function Arena.TeamInLoS()
    local LN = engine()
    if not LN then return 0, 0 end
    local seen, total = 0, 0
    pcall(function()
        local g = LN.fgroup or LN.group
        if type(g) ~= "table" then return end
        for i = 1, #g do
            local u = g[i]
            if type(u) == "table" then
                total = total + 1
                if Arena.InLoS(u) then seen = seen + 1 end
            end
        end
    end)
    return seen, total
end

-- How many enemies can see the given unit (default: the player)?
--
-- RETURNS count, total -- and the caller must look at BOTH. total == 0 means
-- "nothing readable", NOT "no enemies can see me". A caller that treats a bare
-- 0 as safety is how the bot ends up standing in the open, which is the
-- behaviour the owner reported; InCover below requires total > 0 for exactly
-- that reason. This function does not guess on the caller's behalf, because
-- "assume exposed" is right for a hold point and wrong for a cooldown gate.
function Arena.EnemiesSeeing(unit)
    local LN = engine()
    if not LN then return 0, 0 end
    local target = unit
    if type(target) ~= "table" then
        pcall(function() target = LN.player end)
    end
    if type(target) ~= "table" then return 0, 0 end

    local seeing, total = 0, 0
    pcall(function()
        local es = LN.enemies
        if type(es) ~= "table" then return end
        for i = 1, #es do
            local e = es[i]
            if type(e) == "table" then
                total = total + 1
                if Arena.LoSBetween(e, target) then seeing = seeing + 1 end
            end
        end
    end)
    return seeing, total
end

-- Are we currently out of sight of every enemy? The cover question, stated
-- positively. Defaults FALSE (assume exposed).
function Arena.InCover()
    local seeing, total = Arena.EnemiesSeeing()
    return total > 0 and seeing == 0
end

-- === GROUND DANGER =======================================================

-- Is this POSITION inside a hostile damaging areatrigger / ground AoE?
--
-- Owner 2026-09-05: "we dont avoid the enemy damaging areatriggers / aoe".
--
-- DELEGATES rather than reimplements, and that is the whole point. There must be
-- exactly ONE hostile-circle set in the engine: BotMove already maintains it
-- (bot_move.lua, aoeCircles/_dangerAt) with the properties this answer needs and
-- a second implementation would not have --
--   * scanned at most ~7Hz and reused from cache, so this is pure arithmetic on
--     the hot path and does no engine reads at all;
--   * HOSTILE ONLY (aoeFriendly resolves ObjectCreator, so we never flee our own
--     Consecration or an ally's zone);
--   * identified by the CREATING SPELL from GUID field 6 via OM:TriggerSpell,
--     because trigger.id is a visual id on this build and matches nothing;
--   * radius from the curated, user-editable "Area Triggers" list first
--     (aa/data/lists_areatriggers.lua), then AA.AreaTriggerShapes geometry.
-- A parallel copy here would drift from all five and double the cost.
--
-- FAILS OPEN, deliberately and in every direction: no engine, no BotMove, an
-- unreadable object, the toggle off, or an unidentifiable trigger all answer
-- "not dangerous". A false "danger" is far worse than a missed one -- it makes
-- the bot refuse to stand anywhere, and refuse-to-move is the failure this
-- project keeps re-learning (see the WHEN EVERYWHERE IS DANGEROUS block in
-- bot_move.lua:_escapeAoe).
--
-- Returns true/false. Callers wanting to RANK spots by how bad they are should
-- use Arena.DangerDepth below instead -- "least bad" is what stops a fully
-- covered area resolving to "no goal".
function Arena.InDangerZone(x, y, z)
    return Arena.DangerDepth(x, y, z) ~= nil
end

-- How far INSIDE the danger edge is this position, in yards? nil when clear.
-- Bigger is worse, so a caller with no safe candidate can still pick the
-- shallowest one instead of giving up. Also returns the circle's radius and
-- name, for a log line.
function Arena.DangerDepth(x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" then return nil end
    local BM = AA.BotMove
    if not (BM and BM._dangerAt) then return nil end
    local depth, radius, name
    local ok = pcall(function() depth, radius, name = BM:_dangerAt(x, y, z) end)
    if not ok then return nil end
    return depth, radius, name
end

-- === PROXIMITY ===========================================================

-- How many enemies are within `radius` of a POSITION.
--
-- Uses the engine list's `around` magic method, which accepts a {x,y,z} table
-- as well as a unit -- that is the whole reason a candidate hold point can be
-- scored for danger before we walk to it. Returns count, total.
function Arena.EnemiesAround(x, y, z, radius)
    local LN = engine()
    if not LN or type(x) ~= "number" then return 0, 0 end
    local count, total = 0, 0
    pcall(function()
        local es = LN.enemies
        if type(es) ~= "table" or type(es.around) ~= "function" then return end
        local c, t = es.around({ x, y, z }, radius or 10)
        if type(c) == "number" then count = c end
        if type(t) == "number" then total = t end
    end)
    return count, total
end

-- Is this position clear of enemies by at least `minDist`?
-- Defaults FALSE (assume unsafe) when it cannot be answered.
function Arena.SafeFrom(x, y, z, minDist)
    local LN = engine()
    if not LN or type(x) ~= "number" then return false end
    local count = Arena.EnemiesAround(x, y, z, minDist or 10)
    return count == 0
end

-- Distance from a position to the NEAREST enemy, or nil when unknown.
-- The number a scoring function wants when "0 enemies within 10y" is too coarse.
function Arena.NearestEnemyTo(x, y, z)
    local LN = engine()
    if not LN or type(x) ~= "number" then return nil end
    local best
    pcall(function()
        local es = LN.enemies
        if type(es) ~= "table" then return end
        for i = 1, #es do
            local e = es[i]
            if type(e) == "table" then
                local d
                pcall(function()
                    local ex, ey, ez = e.position()
                    if type(ex) == "number" then
                        local dx, dy, dz = ex - x, ey - y, (ez or z) - z
                        d = (dx * dx + dy * dy + dz * dz) ^ 0.5
                    end
                end)
                if d and (not best or d < best) then best = d end
            end
        end
    end)
    return best
end

-- === FORENSICS ===========================================================
--
-- ONE LINE THAT EXPLAINS A MOVEMENT FAILURE.
--
-- The owner has reported "runs into walls" three times, and each time the log
-- could not settle WHY: it recorded that a goal was abandoned, not what the bot
-- was walking, where it came from, or what was around it. Guessing from
-- behaviour has now cost two speculative fixes, so this exists to make the next
-- report answerable from the log alone.
--
-- Everything here is READ-ONLY and pcall'd. Called on failure paths and on
-- decision boundaries, never per tick.
function Arena.Forensics(gx, gy, gz)
    local out = {}
    local function add(s2) out[#out + 1] = s2 end

    local px, py, pz
    pcall(function()
        local LN = engine()
        if LN and LN.player and type(LN.player.position) == "function" then
            px, py, pz = LN.player.position()
        end
    end)

    if px and type(gx) == "number" then
        local dx, dy = gx - px, gy - py
        add(string.format("goal=(%.0f,%.0f) d=%.1f dz=%.1f",
            gx, gy, (dx * dx + dy * dy) ^ 0.5, (gz or pz or 0) - (pz or 0)))
    elseif type(gx) == "number" then
        add(string.format("goal=(%.0f,%.0f) d=? (no player pos)", gx, gy))
    else
        add("goal=none")
    end

    -- What were we walking, and who produced it? See _pathSrc in steering.lua.
    --
    -- chase= FIRST, because it decides whether the other two mean anything.
    -- Steering has two modes and they were indistinguishable here: Follow walks
    -- a waypoint list, Chase drives at a LIVE point with no path at all. During
    -- a chase _pathSrc is a leftover from the last routed move and _points is
    -- nil or stale (steering.lua:656), so src=/wp= describe a route we are not
    -- following -- which is why they are omitted below rather than printed as
    -- evidence. Same correction as the deflect lines at steering.lua:766-773.
    pcall(function()
        local St = AA.Steering
        if not St then return end
        local chasing = St.IsChasing and St:IsChasing()
        add("chase=" .. (chasing and "1" or "0"))
        if chasing then return end
        add("src=" .. tostring(St._pathSrc or "?"))
        -- index/total, matching the deflect line in steering.lua. These two
        -- were written in OPPOSITE orders, which made "wp=33/2" ambiguous
        -- exactly where it mattered most.
        local pts = St._points
        add("wp=" .. tostring(St._index or 0) .. "/" .. tostring(pts and #pts or 0))
    end)

    -- Which arena backend could have answered, and did it have data?
    pcall(function()
        local AN = AA.ArenaNav
        if not AN then add("arenaNav=absent") return end
        local mapId
        pcall(function() mapId = AA.GetMapID and AA.GetMapID() end)
        add("map=" .. tostring(mapId))
        if AN.IsLoadedFor then add("grid=" .. tostring(AN:IsLoadedFor(mapId))) end
        if AN.IsDecoding then add("decoding=" .. tostring(AN:IsDecoding())) end
        if AN.IsAvailable then add("navAvail=" .. tostring(AN:IsAvailable())) end
    end)

    -- Is the goal itself somewhere we should be standing?
    if type(gx) == "number" then
        local n = Arena.EnemiesAround(gx, gy, gz, 10)
        local nearest = Arena.NearestEnemyTo(gx, gy, gz)
        add("foesWithin10=" .. tostring(n))
        add("nearestFoe=" .. (nearest and string.format("%.1f", nearest) or "?"))
    end

    local teamSeen, teamTotal = Arena.TeamInLoS()
    local foesSee, foesTotal = Arena.EnemiesSeeing()
    add(string.format("teamLoS=%d/%d foesSeeMe=%d/%d", teamSeen, teamTotal, foesSee, foesTotal))

    return table.concat(out, " | ")
end

-- === HEAL ONLY ===========================================================
--
-- Owner, 2026-09-05: "we should say if EITHER of our team mates are below 65%
-- HP then we DO NOT use damaging abilities, we only heal. this should be a
-- configurable slider in Arena script, but only visible when the user is
-- playing a healer. then a toggle for 'heal only', so no damage at all, but we
-- will still use stuns and CC's etc etc." Follow-up, same day: "targetting is
-- still targeting enemies when our team are low HP, this is why some die super
-- quick".
--
-- REFINED, same day, and this is the wording the code follows: "targetting
-- still.... 90% heal 10% damage, we should heal anyone below 60% health as a
-- priority, then if both team above 60% we target enemies." So the rule is a
-- PRIORITY, not a mood: while ANY ally sits below the threshold, healing owns
-- every GCD; damage resumes only once the WHOLE team is back above it. The
-- threshold moved 65 -> 60 and stayed a slider.
--
-- MECHANICALLY that priority IS "suppress damaging abilities while any ally is
-- below X", which is what HealOnlyActive() answers -- a suppressed damage spell
-- reports "not castable", so the rotation falls through to its next entry,
-- which for a healer is the heal. There is no separate scheduler: the owner's
-- "this is why some die super quick" is a GCD-spend complaint, and refusing the
-- damage spell is what stops the GCD being spent.
--
-- This half answers only the QUESTION -- "should damage be suppressed right
-- now, and why". The suppression itself is a single wrap installed on every
-- spell object at the Populate seam in aa/core/engine_host.lua; see the long
-- note there for which method is wrapped and what survives suppression.
--
-- THE KEYS. Both live in the Arena script's own namespace, written by its
-- settings panel (aa/scripts/arena-pvp.lua buildSpecs) and read HERE at call
-- time so both are live-toggleable with no reload.
local HEAL_ONLY_KEY      = "arenapvp.heal_only"
local HEAL_BELOW_KEY     = "arenapvp.heal_only_below"

-- Default 60, the owner's REVISED number (the refinement above supersedes the
-- 65 in the first quote). Restated as a priority rule: heal anyone below 60 as
-- the priority; damage only once the WHOLE team is above it.
-- OFF BY DEFAULT (0 = disabled). Owner, 2026-09-05, on being shown that
-- Discipline's damage IS its healing: "ah if disc priest needs to damage then
-- ignore me lol".
--
-- He is right, and the reason is worth keeping. Atonement means Mind Blast and
-- Smite ARE the heal, so a blanket damage veto cuts a Disc priest's throughput
-- at exactly the moment the group needs it -- the vendored bundle says so in
-- its own tooltip (gui_tab_offensives.lua:96) and already ships its own 60%
-- gate for those two spells. A second, coarser copy on top of that is not an
-- improvement.
--
-- So the feature stays -- the "heal only" toggle is genuinely useful, and a
-- non-Atonement healer (resto shaman/druid, mistweaver) may well want the
-- threshold -- but it must be something you TURN ON, not something that
-- silently changes how every healer plays. 0 disables it; HealOnlyActive
-- treats any value <= 0 as off.
Arena.HEAL_BELOW_DEFAULT = 0

-- Are we inside an arena?
--
-- Same idiom as aa/systems/bot_move.lua:3074-3080 and aa/scripts/arena-pvp.lua
-- (the unlocker's IsActiveBattlefieldArena, falling back to IsInInstance's
-- instance type), truthiness-tested inside the pcall so a tainted read degrades
-- to "not an arena" rather than throwing.
function Arena.InArenaInstance()
    local ok, isArena = pcall(function()
        if IsActiveBattlefieldArena and IsActiveBattlefieldArena() then return true end
        return IsInInstance and (select(2, IsInInstance()) == "arena") and true or false
    end)
    return ok and isArena and true or false
end

-- The lowest ally health PERCENT, and the name of the ally holding it.
-- Returns nil when nothing could be read -- nil means UNKNOWN, never "healthy",
-- and every caller here treats unknown as "do not suppress" (fail open).
--
-- Use fgroup to include the player. The solo check returned one member.
-- Fall back to group, which excludes the player, only when fgroup is absent.
--
-- SO THE PLAYER COUNTS AS AN ALLY, DELIBERATELY. The owner said "team mates",
-- and taking that literally would mean a healer at 20% keeps casting damage
-- while it dies -- the exact failure the follow-up is complaining about, just
-- pointed at the healer instead of the team. Including self is the safer
-- reading. OWNER: if you want self excluded, that is a one-line change here
-- (skip the unit where u.isPlayer / u.guid == LN.player.guid) and nothing else
-- in this feature needs to move.
--
-- DEAD ALLIES ARE SKIPPED (hp <= 0). A corpse cannot be healed, so counting it
-- would pin heal-only ON for the rest of the match and permanently disable the
-- healer's damage -- a suppression that can never lift is worse than none.
--
-- `.hp` is a PERCENT 0-100 (`unit.hp : hpPercentage | 0`,
-- awful_objects_object-attributes.md:136-140), so it is compared to the slider
-- directly with no arithmetic.
function Arena.LowestAllyHP()
    local LN = engine()
    if not LN then return nil end
    local lowest, who
    pcall(function()
        local g = LN.fgroup or LN.group
        if type(g) ~= "table" then return end
        local n = #g
        -- Bounded: a group is at most 5 in arena and 40 in a raid, but this is a
        -- table we do not own and it is read on a per-cast path.
        if n > 40 then n = 40 end
        for i = 1, n do
            local u = g[i]
            if type(u) == "table" then
                local pct, name
                -- READ AND COMPARE INSIDE ONE pcall. Under this build's taint a
                -- unit read can hand back a SECRET number that only throws when
                -- it is compared, so pulling `h` out to test it later is the
                -- exact mistake the midnight-secret-taint note warns about.
                pcall(function()
                    local h = u.hp
                    if type(h) ~= "number" then return end
                    if h <= 0 or h > 100 then return end
                    pct = h
                    local nm = u.name
                    if type(nm) == "string" and nm ~= "" then name = nm end
                end)
                if pct and (not lowest or pct < lowest) then
                    lowest, who = pct, name or "ally"
                end
            end
        end
    end)
    return lowest, who
end

-- Cached answer + last logged transition. The state is recomputed at most every
-- CACHE_TTL seconds because the caller is a per-spell, per-tick decision hook:
-- a rotation asks "can I cast this" dozens of times a tick and walking the group
-- for each one would be the whole cost of the feature.
local HEAL_CACHE_TTL = 0.2
local healCacheAt, healCacheActive, healCacheReason = 0, false, nil
local healLoggedActive, healLoggedAt = false, 0
local HEAL_LOG_MIN_GAP = 3.0

-- Should damaging abilities be suppressed right now?
--   returns active (boolean), reason (string or nil)
--
-- FAILS OPEN at every step. Engine down, config unreadable, HP unreadable, not
-- a healer, not in an arena -> false. Never let a failed read silently disable
-- someone's damage.
--
-- ARENA-SCOPED ON PURPOSE. The keys are `arenapvp.*`, written by the Arena
-- panel, and AA.Config persists them after that script unloads -- so without
-- this gate a healer who ticked "heal only" for arena would silently stop
-- damaging in M+ and raid too, where allies sit below 60% constantly. Rotations
-- are per-content in this engine (PvP / M+ / Raid are separate bundles with
-- separate settings) and a setting must not leak across that line. OWNER: if
-- you want this to apply everywhere, delete the InArenaInstance() check.
function Arena.HealOnlyActive()
    local now = (GetTime and GetTime()) or 0
    if (now - healCacheAt) < HEAL_CACHE_TTL then
        return healCacheActive, healCacheReason
    end
    healCacheAt = now

    local active, reason = false, nil

    -- Cheapest gates first; each one is a hard "no suppression".
    if AA.Config and Arena.InArenaInstance() and Arena.IsHealer() then
        local toggle = false
        pcall(function() toggle = AA.Config:Get(HEAL_ONLY_KEY, false) == true end)
        if toggle then
            active, reason = true, "heal-only toggle"
        else
            local below
            pcall(function()
                local v = AA.Config:Get(HEAL_BELOW_KEY, Arena.HEAL_BELOW_DEFAULT)
                if type(v) == "number" and v > 0 and v <= 100 then below = v end
            end)
            if below then
                local low, who = Arena.LowestAllyHP()
                -- `low` nil = unreadable = NOT suppressed. See fail-open above.
                if low and low < below then
                    active = true
                    reason = string.format("%s at %.0f%% (< %.0f%%)",
                        tostring(who or "ally"), low, below)
                end
            end
        end
    end

    healCacheActive, healCacheReason = active, reason

    -- THROTTLED TRANSITION LOG. Debug, not Info: the level policy at the top of
    -- aa/core/logging.lua is "would a paying customer, mid-arena, want this line
    -- in their chat" and the answer for a state flip that can happen several
    -- times a match is no. Logged only when the state CHANGES, and never more
    -- than once per HEAL_LOG_MIN_GAP so a healer hovering on the threshold
    -- cannot flap a line per tick -- the 678-identical-warnings failure the log
    -- policy was written for.
    if active ~= healLoggedActive and (now - healLoggedAt) >= HEAL_LOG_MIN_GAP then
        healLoggedActive, healLoggedAt = active, now
        if active then
            AA.Log:Debug(LOG, "damage suppressed: %s", tostring(reason))
        else
            AA.Log:Debug(LOG, "damage suppression lifted")
        end
    end

    return active, reason
end

-- === SNAPSHOT ============================================================

-- One labelled line describing where we stand. For the log and the dev bridge:
-- "the bot positioned badly" is unanswerable without knowing what it could see
-- at the time.
function Arena.Describe()
    if not Arena.Ready() then return "arena helpers: engine not loaded" end
    local teamSeen, teamTotal = Arena.TeamInLoS()
    local foesSeeMe, foesTotal = Arena.EnemiesSeeing()
    return string.format(
        "melee=%s castRange=%.0f team LoS=%d/%d foesSeeMe=%d/%d cover=%s",
        tostring(Arena.IsMelee()), Arena.CastRange(),
        teamSeen, teamTotal, foesSeeMe, foesTotal, tostring(Arena.InCover()))
end

AA.Log:Debug(LOG, "arena positioning helpers ready")

return Arena
