-- aa/classic/framework.lua -- an Awful-shaped rotation framework, native to Classic.
--
-- Owner: "re-create awful but for classic beta?"
--
-- === WHY, RATHER THAN KEEP PATCHING THE VENDORED ONE ====================
--
-- aa/ported/ is Awful built for retail: 179 modules whose assumptions are
-- wrong here, and a day of measurements says the gap is not patchable in
-- place. Concretely, all measured live on 1.60.1.69913:
--
--   * Aura reads are REFUSED for the whole of combat (30329 permitted out of
--     combat / 0 in combat, over 32142 ticks). The vendored aura cache is fed
--     by an index scan, so player.buff() and target.debuff() answer nil in
--     every fight -- the exact moment a rotation needs them.
--   * Its G_UnitAura does not fail honestly: it reports its own error and
--     returns a bare string, so pcall around it is worthless and wrapping it
--     made the error count go UP, 209 to 1361.
--   * UnitHealth/UnitPower are SECRET; arithmetic on one throws. That crashed
--     AA.cooldown 175 times inside Spell:Castable, so nothing with a cooldown
--     could be cast at all.
--   * Spell ids are RANKS here, and the DB2 level table disagrees with the
--     spellbook (Life Tap 1454 reads BaseLevel 6 while IsSpellKnown is false).
--
-- Every one of those is load-bearing for a rotation, and each patch to the
-- vendored code has to be re-applied on the next re-vendor. This file owes
-- nothing to retail: it reads only APIs confirmed present on this client, it
-- launders everything, and it asks AA.CombatAuras for auras so combat does not
-- blind it.
--
-- === IT KEEPS AWFUL'S SHAPE ON PURPOSE ==================================
--
-- Actor:New / :Init, Spell(id):Cast(unit), player/target trait access. Existing
-- bundles read the same way, so a rotation written against Awful is a small
-- edit rather than a rewrite, and the docs at docs.awful.wtf still describe it.
--
-- See MD/classic_beta/client-api.md for the measurements behind every choice.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function secretunwrap(...)
    local f = (AA and AA.Native and AA.Native.secretunwrap) or (AA and AA.Host and AA.Host.secretunwrap)
    return f(...)
end
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end
local function CombatReach(...)
    local f = (AA and AA.Native and AA.Native.CombatReach) or (AA and AA.Host and AA.Host.CombatReach)
    return f(...)
end
local function ObjectBoundingRadius(...)
    local f = (AA and AA.Native and AA.Native.ObjectBoundingRadius) or (AA and AA.Host and AA.Host.ObjectBoundingRadius)
    return f(...)
end

local Classic = {
    _actors = {},
    -- Spells that have callbacks, in the order their FIRST callback was
    -- registered. That order is the rotation's priority list.
    _cbOrder = {},
    _cbErr = {},
    VERSION = 1,
}

-- === LAUNDERING =========================================================
--
-- A secret value reads fine and throws on ARITHMETIC or COMPARISON, and cannot
-- be used as a table key. Laundering at the boundary -- here -- means rotation
-- authors never have to think about it, which is the whole point: the vendored
-- framework leaked secrets into rotation code and the crashes surfaced in
-- files their authors could not fix.
local function clean(v)
    if issecretvalue and issecretvalue(v) then return secretunwrap(v) end
    return v
end

local function num(v)
    local u = clean(v)
    return type(u) == "number" and u or nil
end

-- Call a client API and launder the first return. Never lets a throw escape:
-- an API that is refused (auras in combat) must read as "unknown", not crash
-- the tick.
local function safe(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return clean(v)
end

local function safeNum(fn, ...)
    local v = safe(fn, ...)
    return type(v) == "number" and v or nil
end

-- Like safe, but reports WHETHER THE CALL WAS ALLOWED as well as what it said.
--
-- safe() collapses "refused" and "answered nil" into one nil, and for anything
-- three-valued that is precisely the nil-as-an-answer trap. UnitThreatSituation
-- is the example this was written for: it answers nil to mean "not on that
-- unit's threat table", which is a REAL answer, and it throws when the read is
-- refused, which is no answer at all. A trait that cannot tell those apart has
-- to guess, and guessing threat is how a tank stops taunting.
local function call(fn, ...)
    if type(fn) ~= "function" then return false, nil end
    local ok, v = pcall(fn, ...)
    if not ok then return false, nil end
    return true, clean(v)
end

Classic.clean, Classic.num, Classic.safe, Classic.call = clean, num, safe, call

-- The object-manager entry for a GUID, or nil.
--
-- GetObjectWithGUID LIVES ON THE ENGINE TABLE, not on AA.ObjectManager --
-- verified against the API capture and aa/ported/dep/dr.lua, which calls it as
-- AA.GetObjectWithGUID from engine-side code. An earlier cut of Unit.distance
-- looked for it on AA.ObjectManager, found nothing, and so returned 999 for
-- every unit in the game -- a silent always-out-of-range that would have made
-- every range check in every rotation pass or fail wrongly.
local function objectFor(guid)
    if type(guid) ~= "string" then return nil end
    local E = AA.Engine
    if not E then return nil end
    local o
    pcall(function()
        if type(E.GetObjectWithGUID) == "function" then
            o = E.GetObjectWithGUID(guid)
        end
        if not o and type(E.objectsByGUID) == "table" then
            o = E.objectsByGUID[guid]
        end
    end)
    return o
end
Classic.objectFor = objectFor

-- === RESOLVING "SOME OTHER OBJECT" =====================================
--
-- Awful's object FUNCTIONS all take another object. Here a caller may pass a
-- Classic Unit (which is a token), a bare token string, or an object-manager
-- entry -- and an object-manager entry has a guid and a pointer but usually NO
-- TOKEN AT ALL, because most units in the world are not the player's target,
-- focus or party member. So each function below resolves only what it actually
-- needs, and answers nil when the client cannot supply it.
--
-- MEASURED on 1.60.1.69913 (agent bridge, 2026-09-22), and every one of these
-- is the reason the helpers are shaped this way:
--   Object("player") / Object("pet")   -> a numeric handle
--   Object("target") with no target    -> nil (so nil here means "no such
--                                         unit", not "this client lacks it")
--   entry.pointer                      -> a numeric handle the natives accept
--   CombatReach(handle)                -> 1.5 (player), 2.0 (pet), plain
--   ObjectBoundingRadius(handle)       -> 0.306 (player), plain
--   ObjectRotation(handle)             -> radians, plain, == ObjectFacing
--   UnitTokenFromGUID(<an OM guid>)    -> nil, so it is NOT a way back to a
--                                         token and nothing here uses it
local function tokenOf(x)
    if type(x) == "string" then return x end
    if type(x) == "table" then
        local t = rawget(x, "token")
        if type(t) == "string" then return t end
    end
    return nil
end

local function guidOf(x)
    if type(x) == "table" then
        local g = rawget(x, "guid")         -- an object-manager entry (fast path)
        if type(g) == "string" then return g end
        -- MEASURED LIVE 2026-10-07: the raw field is only a cache. The vendored
        -- engine serves `guid` through the entry's metatable and CLEARS the
        -- cache at times, so a raw entry is asked the slower routes too. An
        -- entry-backed Unit keeps its own raw guid (nil for a bare one), and a
        -- token Unit has a token. `Entry` is defined below, so it is reached
        -- through Classic at call time.
        if rawget(x, "token") == nil and rawget(x, "entry") == nil then
            local EN = Classic._entry
            if EN then
                g = EN.guidOf(x)
                if type(g) == "string" then return g end
            end
        end
    end
    local tk = tokenOf(x)
    if tk then return safe(UnitGUID, tk) end
    return nil
end

-- The native pointer, which is what CombatReach / ObjectRotation /
-- ObjectBoundingRadius / ObjectPosition want.
--
-- THE TOKEN BRANCH AND THE TABLE BRANCH ARE MUTUALLY EXCLUSIVE ON PURPOSE. A
-- Classic Unit answers `.pointer` through Unit.__index, which calls the
-- Unit.pointer trait, which calls this -- so reading `x.pointer` on anything
-- that has a token would recurse until the stack ran out.
local function pointerOf(x)
    if type(x) == "number" then return x end
    -- An entry-backed Unit: answer from the ENTRY. Reading `x.pointer` on the
    -- Unit itself would go Unit.__index -> Unit.pointer -> here, forever.
    if type(x) == "table" then
        local e = rawget(x, "entry")
        if e ~= nil then x = e end
    end
    local tk = tokenOf(x)
    if tk then
        local ok, p = call(Object, tk)
        if ok and type(p) == "number" then return p end
        local o = objectFor(guidOf(tk))
        if o then
            local q
            pcall(function() q = o.pointer or o.object end)
            if type(q) == "number" then return q end
        end
        return nil
    end
    if type(x) == "table" then
        -- An object-manager entry: `.pointer` comes from its metatable, so this
        -- is a guarded read and not a rawget.
        local p
        pcall(function() p = x.pointer or x.object end)
        if type(p) == "number" then return p end
    end
    return nil
end

-- x, y, z of any object, or nil. NEVER a substituted position: a ground cast
-- aimed at a position we invented lands somewhere arbitrary.
--
-- pcall(ObjectPosition, p) returns ok, x, y, z -- FOUR values. Capturing three
-- silently hands you y as x (MD/classic_beta/client-api.md [CBAPI-5]).
local function posOf(x)
    local ptr = pointerOf(x)
    if not ptr then return nil end
    local a, b, c
    local ok, p, q, r = pcall(ObjectPosition, ptr)
    if ok then a, b, c = num(p), num(q), num(r) end
    if a and b and c then return a, b, c end
    return nil
end

-- Combat reach, or nil. nil is NOT zero -- callers below fall back to the
-- nominal melee floor rather than pretending a unit has no reach.
local function reachOf(x)
    local ptr = pointerOf(x)
    if not ptr then return nil end
    local ok, r = call(CombatReach, ptr)
    return ok and num(r) or nil
end

-- Straight-line centre-to-centre distance between two objects, or nil.
local function centreDist(a, b)
    local ax, ay, az = posOf(a)
    local bx, by, bz = posOf(b)
    if not (ax and bx) then return nil end
    local dx, dy, dz = bx - ax, by - ay, bz - az
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- WoW judges melee range on the server as
--     range = max(5, reachA + reachB + 4/3)
-- against the centre-to-centre distance. That constant is the client's own
-- nominal melee range; the two reaches are read live, and a reach we could not
-- read contributes NOTHING rather than a made-up number -- which can only ever
-- make the answer stricter, never more permissive.
local NOMINAL_MELEE = 5

local function meleeRangeBetween(a, b)
    local d = centreDist(a, b)
    if not d then return nil end
    local ra, rb = reachOf(a) or 0, reachOf(b) or 0
    local range = ra + rb + (4 / 3)
    if range < NOMINAL_MELEE then range = NOMINAL_MELEE end
    return d <= range
end

-- Signed angle in [-pi, pi] between where `a` is looking and the position
-- given. nil when either half cannot be read, and nil must NOT become "facing
-- the wrong way" -- a unit the object manager has not catalogued would then
-- make us spin on the spot.
local function facingOffsetToPos(a, bx, by)
    local ptr = pointerOf(a)
    if not (ptr and bx and by) then return nil end
    local okf, rot = call(ObjectFacing, ptr)
    rot = okf and num(rot) or nil
    local ax, ay = posOf(a)
    if not (rot and ax and ay) then return nil end
    local d = math.atan2(by - ay, bx - ax) - rot
    -- Normalise, so a 359-degree error reads as -1 degree.
    while d > math.pi do d = d - 2 * math.pi end
    while d < -math.pi do d = d + 2 * math.pi end
    return d
end

local function facingOffsetBetween(a, b)
    local bx, by = posOf(b)
    return facingOffsetToPos(a, bx, by)
end

-- Awful's angle argument is the FULL cone, so the default 180 means "within 90
-- degrees either side", which is the cone the client requires for a cast.
local function withinCone(off, angleDeg)
    if off == nil then return nil end
    local half = (tonumber(angleDeg) or 180) * math.pi / 360
    return math.abs(off) <= half
end

-- Line of sight between two objects.
--
-- PERMISSIVE WHEN UNREADABLE, for the same reason Unit.los is: answering false
-- on a trace we could not run would silently stop a rotation casting anything,
-- which looks exactly like the rotation being broken.
local function losBetween(a, b)
    local ax, ay, az = posOf(a)
    local bx, by, bz = posOf(b)
    if not (ax and bx) then return true end
    local E = AA.Engine
    local flags = E and num(E.losFlags)
    if not flags or type(TraceLine) ~= "function" then return true end
    local ok, hit = pcall(TraceLine, ax, ay, az + 1.7, bx, by, bz + 1.7, flags)
    if not ok or hit == nil then return true end
    hit = clean(hit)
    -- MEASURED 2026-10-06 on 1.60.1.70235: in THIS environment a clear line
    -- comes back as boolean false. The vendored engine's environment gets 0
    -- for the same trace (aa/ported/utils/unit.lua:198). The old test was
    -- `num(hit) == 0`, and num(false) is nil, so every unit in the game read
    -- as out of line of sight. Both spellings of "nothing hit" are clear.
    if hit == false then return true end
    if type(hit) == "number" then return hit == 0 end
    if hit == true then return false end
    return true      -- neither boolean nor number: unreadable, so permissive
end

Classic.posOf, Classic.pointerOf, Classic.losBetween = posOf, pointerOf, losBetween
Classic.tokenOf, Classic.guidOf = tokenOf, guidOf

-- === UNITS ==============================================================
--
-- A unit is a token ("player", "target") plus trait lookups evaluated ON READ.
-- Awful does the same, and it matters here for a specific reason: a cached
-- value would freeze whatever the client happened to allow at cache time, and
-- on this client what is allowed changes the moment combat starts.
-- === ENTRY-BACKED UNITS ================================================
--
-- A list object is an object-manager entry: a guid and a pointer, and usually
-- NO unit token, so none of the token traits below can serve it. But the entry
-- is the vendored engine's own object and carries reads of its own.
--
-- MEASURED LIVE 2026-10-06 (1.60.1.70235, in combat): for two enemies that had
-- both an entry and a token, the entry and the token unit agreed exactly on
-- every field in FIELD below. They DISAGREED on creatureType (entry "None",
-- token "Humanoid"), class (entry gives the mob's name), ttd (entry 9999),
-- casting/channeling and interruptible -- and the entry's stunned/cc come from
-- the retail CC list, of which 63 of 393 ids exist on this build.
--
-- So an entry-backed unit is a WHITELIST. Only the fields proven to agree are
-- read from the entry. CC, DR, position and facing come from the guid and the
-- pointer. Everything else is answered through a live token for that guid when
-- one exists, and is nil when none does. Nothing else leaks through.
--
-- One table, not several locals: helpers live on it to stay well clear of the
-- 200-local limit on this chunk.
local Entry = {}

-- trait -> { key = the entry's field, kind, default }. The defaults are the
-- ones the token traits already use, so both kinds of unit behave alike.
Entry.FIELD = {
    name        = { key = "name" },
    id          = { key = "id" },
    speed       = { key = "speed" },
    threat      = { key = "threat" },
    level       = { key = "level", kind = "num", default = 0 },
    hp          = { key = "hp", kind = "num", default = 0 },
    hpMax       = { key = "hpMax", kind = "num", default = 0 },
    hpCur       = { key = "health", kind = "num", default = 0 },
    distance    = { key = "distance", kind = "num", default = 999 },
    exists      = { key = "exists", kind = "bool" },
    dead        = { key = "dead", kind = "bool" },
    combat      = { key = "combat", kind = "bool" },
    enemy       = { key = "enemy", kind = "bool" },
    player      = { key = "player", kind = "bool" },
    isPlayer    = { key = "player", kind = "bool" },
    moving      = { key = "moving", kind = "bool" },
    visible     = { key = "visible", kind = "tri" },
    aggro       = { key = "aggro", kind = "tri" },
}

-- Traits that resolve through guidOf / pointerOf / posOf and never need a
-- token. The CC and DR traits add themselves to this set where they are made.
Entry.SAFE = {
    pointer = true, rotation = true, combatReach = true, boundingRadius = true,
    position = true, distanceTo = true, distanceToLiteral = true,
    meleeRange = true, meleeRangeOf = true, facing = true,
    facingPosition = true, playerFacing = true, los = true, losOf = true,
    lastCast = true, lastCastAt = true, isUnit = true,
}

-- guid -> live token, rebuilt at most once per distinct GetTime(). Tokens
-- churn (a nameplate is recycled the moment its unit leaves), so nothing is
-- kept across ticks; within one tick every read shares the one scan.
Entry.tokens = {}
Entry.tokensAt = -1

function Entry.tokenFor(guid)
    if type(guid) ~= "string" then return nil end
    local now = GetTime()
    local force = false
    local hit = (now == Entry.tokensAt) and Entry.tokens[guid] or nil
    -- A cached hit is VERIFIED with one read: "target" and "mouseover" change
    -- mid-frame and a nameplate can vanish. A stale hit costs one rescan.
    if hit and safe(UnitGUID, hit) ~= guid then force = true end
    if force or now ~= Entry.tokensAt then
        local names = Entry.tokenNames
        if not names then
            names = { "player", "target", "focus", "pet", "mouseover" }
            for i = 1, 4 do names[#names + 1] = "party" .. i end
            for i = 1, 40 do names[#names + 1] = "nameplate" .. i end
            Entry.tokenNames = names
        end
        local map = {}
        for i = 1, #names do
            local g = safe(UnitGUID, names[i])
            if type(g) == "string" and map[g] == nil then map[g] = names[i] end
        end
        Entry.tokens, Entry.tokensAt = map, now
    end
    return Entry.tokens[guid]
end

-- One shared reader, so a field read allocates no closure. The laundering is
-- inside the same pcall: a throwing unwrap cannot escape.
Entry.rawIndex = function(e, k) return clean(e[k]) end
Entry.pointerIndex = function(e) return clean(e.pointer or e.object) end
Entry.callClean = function(fn, a) return clean(fn(a)) end
Classic._entry = Entry

-- ONE identity helper for a raw entry table; never throws. (a) the raw field,
-- which is only a cache the engine fills and clears; (b) a guarded, laundered
-- index (the engine serves guid through the metatable); (c) the entry's pointer
-- through ObjectGUID. nil when none of the three can say.
function Entry.guidOf(e)
    if type(e) ~= "table" then return nil end
    local g = rawget(e, "guid")
    if type(g) == "string" then return g end
    local ok, v = pcall(Entry.rawIndex, e, "guid")
    if ok and type(v) == "string" then return v end
    local okp, ptr = pcall(Entry.pointerIndex, e)
    if okp and type(ptr) == "number" then
        local fn = AA.Host.ObjectGUID
        if type(fn) == "function" then
            local okg, gg = pcall(Entry.callClean, fn, ptr)
            if okg and type(gg) == "string" then return gg end
        end
    end
    return nil
end

-- One token Unit per token (a small fixed set), so repeated reads through the
-- same token share it and its own per-unit caches.
Entry.tokenUnits = {}
Entry.unitFor = function(tk)
    local t = Entry.tokenUnits[tk]
    if not t then t = Classic.Unit(tk); Entry.tokenUnits[tk] = t end
    return t
end

-- Returns handled, value. handled=false means "use the normal trait".
function Entry.read(u, e, key)
    -- A wrapper held after its entry object was reused for another guid is
    -- stale: it must not answer as the new unit. (`guid` itself is a raw field
    -- of the wrapper and never reaches here.)
    -- Stale means the entry's CURRENT guid is a string that differs from the
    -- wrapper's. A cleared raw cache, or a guid that cannot be read right now,
    -- is not a reuse. A bare wrapper (no guid) has nothing to compare.
    local wg = rawget(u, "guid")
    if wg ~= nil then
        local eg = rawget(e, "guid")
        if eg ~= wg then
            if type(eg) ~= "string" then eg = Entry.guidOf(e) end
            if type(eg) == "string" and eg ~= wg then return true, nil end
        end
    end
    local f = Entry.FIELD[key]
    if f then
        if f.preferToken then
            local tk = Entry.tokenFor(rawget(u, "guid"))
            if tk then return true, Entry.unitFor(tk)[key] end
        end
        local ok, v = pcall(Entry.rawIndex, e, f.key)
        if not ok then v = nil end
        if f.kind == "bool" then return true, (v and true or false) end
        if f.kind == "tri" then
            if v == nil then return true, nil end
            return true, (v and true or false)
        end
        if f.kind == "num" then
            return true, (type(v) == "number") and v or f.default
        end
        return true, v
    end
    if key == "token" then return true, Entry.tokenFor(rawget(u, "guid")) end
    if Entry.SAFE[key] then return false end
    if type(key) == "string" and key:match("^playerFacing%d+$") then return false end
    -- Everything else is a token trait. Ask the token unit when there is one.
    -- With NO token, evaluate the trait on this unit itself: its `u.token` is
    -- nil, so it takes its own unreadable path, exactly as a token unit whose
    -- token resolves to nothing does. The entry's own fields are never read.
    local trait = Entry.traits[key]
    if type(trait) == "function" then
        local tk = Entry.tokenFor(rawget(u, "guid"))
        if tk then return true, Entry.unitFor(tk)[key] end
        local ok, v = pcall(trait, u)
        if ok then return true, v end
        return true, nil
    end
    return true, nil
end

-- Is this reference the player? nil (no unit given) counts as the player, which
-- is the default every list/aura helper has always had. Anything else must say
-- so with the string "player" or a Unit whose own token field is "player".
Entry.isPlayerRef = function(x)
    if x == nil or x == "player" then return true end
    return type(x) == "table" and rawget(x, "token") == "player"
end

-- The token a client call needs for this unit, or nil when there is none.
-- A string is a token. A token Unit carries its own. An entry-backed Unit has
-- one only while its guid is on a live token (target, focus, party, nameplate).
Entry.castToken = function(unit)
    if type(unit) == "string" then return unit end
    if type(unit) ~= "table" then return nil end
    local tk = rawget(unit, "token")
    if type(tk) == "string" then return tk end
    return Entry.tokenFor(guidOf(unit))
end

-- Shared by Spell:Cast and Spell:AoECast. A raw object-manager entry is a list
-- object, so treat it as its Unit. A unit we cannot address cannot be cast at:
-- say no before anything is targeted, faced or spent. Returns unit, refused.
Entry.admit = function(spell, unit)
    if type(unit) == "table" and getmetatable(unit) ~= Entry.traits and rawget(unit, "token") == nil then
        unit = Classic.UnitFor(unit) or unit
    end
    if unit ~= nil and Entry.castToken(unit) == nil then
        Classic.Trace("notoken:" .. tostring(spell.name), 1,
            "%s not cast: the unit has no live token to address", tostring(spell.name))
        return unit, true
    end
    return unit, false
end

local Unit = {}
Entry.traits = Unit
Unit.__index = function(self, key)
    local e = rawget(self, "entry")
    if e ~= nil then
        local handled, v = Entry.read(self, e, key)
        if handled then return v end
    end
    local t = Unit[key]
    if type(t) == "function" and rawget(self, "_isTrait") ~= false then
        -- Traits are properties, not methods: unit.hp, not unit:hp().
        return t(self)
    end
    if t == nil and type(key) == "string" then
        -- Awful's angled facing keys: `target.playerFacing45` asks whether the
        -- player is pointed at the unit within a 45-degree cone. It is spelled
        -- as a KEY rather than a call in its docs, so a rotation ported from
        -- them reads it that way, and only a pattern on the key can serve it.
        local deg = key:match("^playerFacing(%d+)$")
        if deg then
            return withinCone(facingOffsetBetween(Classic.player, self),
                tonumber(deg))
        end
    end
    return t
end

local function auras()
    return AA.CombatAuras or (AA.Engine and AA.Engine.CombatAuras)
end

-- Every trait below is a function of the unit; __index calls it on access.
function Unit.exists(u)   return safe(UnitExists, u.token) and true or false end
function Unit.dead(u)     return safe(UnitIsDead, u.token) and true or false end
function Unit.name(u)     return safe(UnitName, u.token) end
-- Through guidOf, so an entry-backed unit answers from its own guid field and
-- every trait that calls Unit.guid(u) internally works for both kinds.
function Unit.guid(u)     return guidOf(u) end
function Unit.level(u)    return safeNum(UnitLevel, u.token) or 0 end
function Unit.combat(u)   return safe(UnitAffectingCombat, u.token) and true or false end
function Unit.enemy(u)    return safe(UnitCanAttack, "player", u.token) and true or false end
function Unit.friend(u)   return safe(UnitIsFriend, "player", u.token) and true or false end
function Unit.player(u)   return safe(UnitIsPlayer, u.token) and true or false end
function Unit.moving(u)   return (safeNum(GetUnitSpeed, u.token) or 0) > 0 end

-- Yards per second, now (speed) and at full run (speed2). GetUnitSpeed
-- measured PLAIN on this client -- 0 and 7 for a standing gnome -- so no
-- laundering games are needed beyond the usual safeNum.
function Unit.speed(u)  return safeNum(GetUnitSpeed, u.token) end
function Unit.speed2(u)
    local ok, _, run = pcall(GetUnitSpeed, u.token)
    return ok and num(run) or nil
end

-- Within render range, per UnitIsVisible. FALSE IS A REAL ANSWER HERE (the
-- client says the unit is not rendered); nil means the read itself failed.
function Unit.visible(u)
    local ok, v = call(UnitIsVisible, u.token)
    if not ok then return nil end
    return v and true or false
end

-- The ENGLISH race token ("Gnome", "Scourge"), not the localised name, so a
-- rotation can compare it against a literal and still work on a French client.
-- UnitRace returns localised, token, id.
function Unit.race(u)
    local ok, _, token = pcall(UnitRace, u.token)
    if not ok then return nil end
    local t = clean(token)
    return type(t) == "string" and t or nil
end

-- The native pointer. Pass this, never the Unit, to anything outside this
-- framework -- ObjectName, CombatReach, ObjectPosition and friends all want it.
function Unit.pointer(u) return pointerOf(u) end

-- Facing direction in radians. ObjectRotation and ObjectFacing were MEASURED
-- to return the same value on this client; ObjectRotation is used because that
-- is the name Awful's attribute carries.
function Unit.rotation(u)
    local ok, r = call(ObjectRotation, pointerOf(u))
    return ok and num(r) or nil
end

function Unit.combatReach(u)    return reachOf(u) end

function Unit.boundingRadius(u)
    local ok, r = call(ObjectBoundingRadius, pointerOf(u))
    return ok and num(r) or nil
end

-- Creature id (the "npc id"). Meaningless for players, which is why it answers
-- nil rather than 0 for them -- 0 is an id somebody could compare against.
function Unit.id(u)
    local ok, v = call(ObjectID, pointerOf(u))
    return ok and num(v) or nil
end

-- GREY MOB: someone else tagged it, so it owes us nothing -- no loot, no xp,
-- no credit. Owner, 2026-09-22: "we should NEVER target grey mobs".
--
-- UnitIsTapDenied is the real API here (measured present on this client;
-- UnitIsTapped / UnitIsTappedByPlayer / UnitIsTappedByAllThreatList are all
-- nil, so the vanilla trio is gone and this is the only way to ask).
--
-- THREE-VALUED. nil means the read failed, and that must not read as "fine to
-- attack" OR as "grey" -- callers decide. Only an explicit true is a grey mob.
function Unit.tapDenied(u)
    local ok, v = call(UnitIsTapDenied, u.token)
    if not ok then return nil end
    return v and true or false
end

-- === LINE OF SIGHT: THE CLIENT TELLS US, WE REMEMBER ===================
--
-- Owner: rotations "fight without LOS". Spell:Castable has no LOS term, and a
-- TraceLine pre-check is a guess (a nil trace is a question). The CERTAIN signal
-- is the client's own refusal: UI_ERROR_MESSAGE "Target not in line of sight"
-- (SPELL_FAILED_LINE_OF_SIGHT). On that, the guid we were casting at is remembered
-- as blocked for LOS_BLOCK_S seconds; Spell:Cast and MayTarget refuse it, so the
-- priority list falls through to another target. One Info line per episode.
-- Classic only (the listener is inert on any other flavour).
local LOS_BLOCK_S = 4
Classic._losBlocked = {}     -- guid -> expiry time

local function isClassicHere()
    local ok, v = pcall(function() return AA.IsClassicFlavour and AA.IsClassicFlavour() end)
    return ok and v == true
end

function Classic.LosBlocked(unit)
    local blocked = Classic._losBlocked
    if next(blocked) == nil then return false end
    local g = guidOf(unit)
    if type(g) ~= "string" then return false end
    local exp = blocked[g]
    if not exp then return false end
    if GetTime() >= exp then blocked[g] = nil; return false end
    return true
end

function Classic.MarkLosBlocked(guid, name)
    if type(guid) ~= "string" then return end
    local now = GetTime()
    local blocked = Classic._losBlocked
    local fresh = not (blocked[guid] and now < blocked[guid])
    blocked[guid] = now + LOS_BLOCK_S
    for g, exp in pairs(blocked) do if now >= exp then blocked[g] = nil end end
    if fresh and AA.Log and AA.Log.Info then
        pcall(AA.Log.Info, AA.Log, "ClassicRot",
            "target %s is not in line of sight (client refused the cast) -- skipping it for %ds",
            tostring(name or guid), LOS_BLOCK_S)
    end
end

local function isLosMessage(...)
    local want = clean(SPELL_FAILED_LINE_OF_SIGHT)
    for i = 1, select("#", ...) do
        local m = clean((select(i, ...)))
        if type(m) == "string" then
            if type(want) == "string" and want ~= "" and m == want then return true end
            if m:lower():find("line of sight", 1, true) then return true end
        end
    end
    return false
end

-- "You are facing the wrong way!" (ERR_BADATTACKFACING, the auto-attack refusal) and the
-- spell forms of it. The globals are what matter (the client may be deDE); the English words
-- are the fallback. Either UI_ERROR_MESSAGE form, (messageType, message) or (message), matches.
-- When it fired is Classic._facingRefusedAt, which the melee back-off waits for.
Classic._facingRefusedAt = -1e9
local FACING_ERROR_WORDS = { "facing the wrong way", "in front of you" }
local function isFacingMessage(...)
    local wants = { clean(ERR_BADATTACKFACING), clean(SPELL_FAILED_UNIT_NOT_INFRONT),
        clean(SPELL_FAILED_NOT_INFRONT) }
    for i = 1, select("#", ...) do
        local m = clean((select(i, ...)))
        if type(m) == "string" then
            for j = 1, 3 do
                local want = wants[j]
                if type(want) == "string" and want ~= "" and m == want then return true end
            end
            local lm = m:lower()
            for _, w in ipairs(FACING_ERROR_WORDS) do
                if lm:find(w, 1, true) then return true end
            end
        end
    end
    return false
end
Classic._isFacingMessage = isFacingMessage   -- test seam

-- Which guid did the failed cast aim at? The last cast we issued if it was just
-- now, else the current target.
local function losVictim()
    local lc = Classic._lastCast
    if lc and lc.guid and (GetTime() - (lc.at or 0)) < 2 then return lc.guid, lc.targetName end
    local g = safe(UnitGUID, "target")
    if type(g) == "string" then return g, safe(UnitName, "target") end
    return nil
end

-- === LOSS OF CONTROL: DO NOT PRESS BUTTONS WHILE STUNNED =================
--
-- Live 2026-11-19 (Sash, rogue L9-12): 233 "Can't do that while stunned", in
-- bursts of five a second right before deaths. Spell:Cast had no loss-of-control
-- term: player.cc needs the combat log to have SEEN the stun land (nil otherwise,
-- and nil is not true), and the rogue actor reads it only for poisons. A human
-- who is stunned stops pressing; a bot that keeps pressing is a tell and spams
-- the error log. Two signals, both CERTAIN, neither a guess:
--   1. the client's own refusal (UI_ERROR_MESSAGE SPELL_FAILED_STUNNED /
--      FLEEING / CONFUSED / CHARMED): casts are held for CC_HOLD_S after it;
--   2. C_LossOfControl, when it reads PLAIN and lists a stun / fear / charm /
--      confuse / possess (a root or a silence does not stop a melee ability, so
--      they are not in the list). An unreadable answer holds nothing.
-- { whileStunned = true } on the Spell opts opts a spell out (a trinket, an
-- immunity). One Trace line per episode. Classic only (the listener is inert
-- elsewhere and the Cast path is this file's).
local CC_HOLD_S = 1.0
Classic._ccHoldUntil = 0
local CC_LOC_TYPES = { STUN = true, STUN_MECHANIC = true, FEAR = true, FEAR_MECHANIC = true,
    CONFUSE = true, CHARM = true, POSSESS = true }
local CC_ERROR_GLOBALS = { "SPELL_FAILED_STUNNED", "SPELL_FAILED_FLEEING", "SPELL_FAILED_CONFUSED",
    "SPELL_FAILED_CHARMED" }
local CC_ERROR_WORDS = { "while stunned", "while fleeing", "while confused", "while charmed",
    "while incapacitated" }

local function isCcMessage(...)
    for i = 1, select("#", ...) do
        local m = clean((select(i, ...)))
        if type(m) == "string" then
            for _, gname in ipairs(CC_ERROR_GLOBALS) do
                local want = clean(_G[gname])
                if type(want) == "string" and want ~= "" and m == want then return true end
            end
            local lm = m:lower()
            for _, w in ipairs(CC_ERROR_WORDS) do
                if lm:find(w, 1, true) then return true end
            end
        end
    end
    return false
end

function Classic.MarkCcHeld(why)
    local now = GetTime()
    local fresh = now >= (Classic._ccHoldUntil or 0)
    Classic._ccHoldUntil = now + CC_HOLD_S
    Classic._ccRefusedAt = now   -- AA.Rest: a meal used just before this was refused, not eaten
    if fresh then
        Classic.Trace("cchold", 0, "client refused a cast (%s) -- holding every cast for %.1fs",
            tostring(why), CC_HOLD_S)
    end
end

-- The live loss-of-control read, cached a tenth of a second (Cast is called many
-- times a tick). true = a listed CC is on us; false = none / unreadable.
local locCache = { at = -1, held = false }
local function locHeld()
    local now = GetTime()
    if now - locCache.at < 0.1 then return locCache.held end
    locCache.at = now
    local held = false
    local LC = C_LossOfControl
    if type(LC) == "table" and type(LC.GetActiveLossOfControlDataCount) == "function" then
        pcall(function()
            local n = num(LC.GetActiveLossOfControlDataCount())
            if not n or n <= 0 then return end
            for i = 1, n do
                local d = LC.GetActiveLossOfControlData(i)
                local lt = d and clean(d.locType)
                if type(lt) == "string" and CC_LOC_TYPES[lt] then held = true return end
            end
        end)
    end
    locCache.held = held
    return held
end

-- Is this spell held by loss of control right now? Answers the Cast path.
function Classic.CcHeld(spell)
    if spell and spell.opts and spell.opts.whileStunned == true then return false end
    if GetTime() < (Classic._ccHoldUntil or 0) then return true end
    return locHeld()
end
Classic._locHeld = locHeld   -- test seam

-- Spells learned to be channels (UNIT_SPELLCAST_CHANNEL_START): their CastTime
-- reads 0, so only this tells the walk-and-cast refusal they need standing still.
Classic._channelIds = {}

local function onClientEvent(event, ...)
    if not isClassicHere() then return end
    if event == "UI_ERROR_MESSAGE" then
        if isLosMessage(...) then
            local g, name = losVictim()
            Classic.MarkLosBlocked(g, name)
        elseif isFacingMessage(...) then
            Classic._facingRefusedAt = GetTime()
        elseif isCcMessage(...) then
            local why
            for i = 1, select("#", ...) do
                local m = clean((select(i, ...)))
                if type(m) == "string" then why = m end
            end
            Classic.MarkCcHeld(why)
        end
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        local unit, _, spellId = ...
        if clean(unit) == "player" then
            spellId = num(spellId)
            if spellId then Classic._channelIds[spellId] = true end
        end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" or event == "UNIT_SPELLCAST_STOP"
            or event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_FAILED"
            or event == "UNIT_FLAGS" or event == "PLAYER_TARGET_CHANGED" then
        -- a cast finished / the target's flags (tap) changed: look at the target now
        pcall(Classic.TagWatch)
    end
end
Classic._onClientEvent = onClientEvent   -- test seam

-- === ENEMY PETS ARE NOT TARGETS ==========================================
--
-- Owner (2026-11-07): never attack an enemy player's pet while its owner is
-- attackable; totems stay targetable behind combat.attack_pvp_totems (default ON,
-- decided inside AA.IsEnemyPet). Object-manager entries are tokenless, so the
-- compat check also reads a Pet- guid prefix; with a real token it uses the
-- Unit* reads. ESCAPE CLAUSE: a pet that is attacking us while nothing else
-- hostile is (a lone pet) may be fought. Only a DEFINITE enemy-pet read refuses.
local function otherHostileOnUs(petToken)
    for i = 1, 20 do
        local np = "nameplate" .. i
        local ok, ex = pcall(UnitExists, np)
        if ok and ex then
            if safe(UnitIsUnit, np, petToken) ~= true and safe(UnitCanAttack, "player", np) == true
                    and safe(UnitIsDead, np) ~= true
                    and safe(UnitIsUnit, np .. "target", "player") == true
                    and not (AA.IsEnemyPet and AA.IsEnemyPet(np) == true) then
                return true
            end
        end
    end
    return false
end

function Classic.EnemyPetRefused(unit, token)
    if not isClassicHere() then return false end
    if not AA.IsEnemyPet then return false end
    local ok, pet = pcall(AA.IsEnemyPet, token or unit)
    if not (ok and pet == true) then return false end
    -- "Attacking us" is AA.TargetPlayers.AttackingMe: it HIT us lately (owner, 2026-11-10:
    -- being targeted does not count) -- the same test Defend's lone-pet rule uses. Without
    -- the module: the old token read.
    local attacking
    local TPl = AA.TargetPlayers
    if TPl and TPl.AttackingMe then
        local okA, a = pcall(TPl.AttackingMe, unit, token)
        attacking = okA and a == true
    else
        attacking = token ~= nil and safe(UnitIsUnit, token .. "target", "player") == true
    end
    if attacking and safe(UnitAffectingCombat, "player") == true
            and token and not otherHostileOnUs(token) then
        return false
    end
    return true
end

-- === A MOB WE ARE ALREADY ON TURNS GREY (tester request) =================
--
-- MayTarget (below) only stops PICKING a tagged mob. This is the other half: the mob
-- we targeted / pulled / are casting at goes grey because someone else tagged it first.
-- Same toggle (combat.never_target_tapped). Only an explicit `true` from UnitIsTapDenied
-- counts; a nil or secret read is a question, so we keep fighting. If the mob is
-- attacking US (its target reads as the player, or it is in Threat's attacker set --
-- which also covers our pet) it stays ours to fight: dropping a mob that is hitting us
-- would flip-flop. Otherwise: stop the cast, drop the target, and remember the guid for
-- TAG_LOST_S so MayTarget / Spell:Cast / the quest engine's picker do not re-pick it.
local TAG_LOST_S = 30
Classic._tagLost = {}     -- guid -> expiry time

local function tagGuardOn()
    local guard = true
    if AA.Config and AA.Config.Get then
        local ok, v = pcall(AA.Config.Get, AA.Config, "combat.never_target_tapped", true)
        if ok then guard = v and true or false end
    end
    return guard
end

local function attackingUs(guid, token)
    if token and safe(UnitIsUnit, token .. "target", "player") == true then return true end
    local set
    pcall(function()
        if AA.Threat and AA.Threat.AttackerSet then set = AA.Threat:AttackerSet() end
    end)
    return type(set) == "table" and set[guid] ~= nil and set[guid] ~= false
end

function Classic.TagLostBlocked(unit)
    local lost = Classic._tagLost
    if next(lost) == nil then return false end
    local g = guidOf(unit)
    if type(g) ~= "string" then return false end
    local exp = lost[g]
    if not exp then return false end
    if GetTime() >= exp or not tagGuardOn() then lost[g] = nil; return false end
    -- It is on us now: ours to fight (kept in the list, so it re-blocks if it stops).
    local tk = Entry.castToken(unit)
    if attackingUs(g, type(tk) == "string" and tk or nil) then return false end
    return true
end

function Classic.MarkTagLost(guid, name)
    if type(guid) ~= "string" then return end
    local now = GetTime()
    local lost = Classic._tagLost
    local fresh = not (lost[guid] and now < lost[guid])
    lost[guid] = now + TAG_LOST_S
    for g, exp in pairs(lost) do if now >= exp then lost[g] = nil end end
    if fresh and AA.Log and AA.Log.Info then
        pcall(AA.Log.Info, AA.Log, "ClassicRot",
            "target %s was tagged by someone else (grey) -- dropping it for %ds",
            tostring(name or guid), TAG_LOST_S)
    end
end

-- One look at the current target. true when it was dropped. Called every ~0.25s and on
-- cast-end / flag events (below). Only while the bot runs: never clears a hand-picked target.
function Classic.TagWatch()
    if not isClassicHere() or AA.running ~= true or not tagGuardOn() then return false end
    if safe(UnitExists, "target") ~= true then return false end
    if safe(UnitCanAttack, "player", "target") ~= true or safe(UnitIsDead, "target") == true then
        return false
    end
    if safe(UnitIsPlayer, "target") == true then return false end
    local g = safe(UnitGUID, "target")
    if type(g) ~= "string" then return false end
    local denied
    pcall(function() denied = (UnitIsTapDenied("target") == true) end)
    if denied ~= true then return false end
    if attackingUs(g, "target") then return false end
    Classic.MarkTagLost(g, safe(UnitName, "target"))
    pcall(function()
        local casting = safe(UnitCastingInfo, "player") ~= nil or safe(UnitChannelInfo, "player") ~= nil
        local P = AA.Engine and AA.Engine.protected
        if casting and P and P.SpellStopCasting then P.SpellStopCasting() end
    end)
    pcall(function()
        local H = AA.Host
        if H and type(H.ClearTarget) == "function" and type(H.Unlock) == "function" then
            H.Unlock(H.ClearTarget)
        elseif AA.Log then
            AA.Log:Debug("Classic", "ClearTarget refused: no Host.Unlock / Host.ClearTarget")
        end
    end)
    return true
end

-- === CAMP BENEFITS: A BUFF THE CAMP MAKES EXCLUSIVE IS REFUSED ============
--
-- Campsite perks (Forever) are written as EXCLUSIVE with the class buff they overlap:
-- Lodestone / Blessing of Might, Mana Well / Blessing of Wisdom, Sharpening Wheel /
-- Strength of Earth Totem, Enchanted Lute / Mark of the Wild, Incense Candle / Arcane
-- Intellect, Faction Banner / Divine Spirit, Camp Chair / Moonkin Aura. The server
-- refuses that class buff while the camp's buff (Camp Benefits, 1229741, one hour)
-- is on -- no mana spent, nothing applied -- but the aura read still says "missing",
-- so a rotation recasts it every two seconds. A paladin tester's log showed 90
-- refused Blessing of Might casts in twenty minutes (2026-11-10).
--
-- What the camp's buff GRANTS cannot be read: the aura carries no points and no
-- tooltip lines on this client, and the single Camp Benefits aura does not say which
-- perks are in the camp. So this does not guess from the buff alone. It watches for
-- the REFUSAL: with Camp Benefits on, the second self-cast of one of these buffs
-- inside CAMP.windowSecs means the first did not take, and that buff is then held
-- for CAMP.holdSecs, released the moment the camp buff is gone. Only a self-cast
-- counts (a blessing aimed at a party member is somebody else's slot). Camp
-- Benefits unreadable is not "on": nothing is held on a guess.
--
-- Called from Spell:Cast, so every classic rotation has it with no code of its own.
local CAMP = {
    id = 1229741,
    castsNeeded = 2,
    windowSecs = 10,
    holdSecs = 600,
    exclusive = {
        ["Blessing of Might"] = true,       -- Lodestone (melee attack power)
        ["Blessing of Wisdom"] = true,      -- Mana Well (mana regeneration)
        ["Strength of Earth Totem"] = true, -- Sharpening Wheel (Strength)
        ["Mark of the Wild"] = true,        -- Enchanted Lute (armor, stats, resistances)
        ["Arcane Intellect"] = true,        -- Incense Candle (Intellect)
        ["Divine Spirit"] = true,           -- Faction Banner (Spirit)
        ["Moonkin Aura"] = true,            -- Camp Chair (critical strike)
    },
    casts = {},        -- [spell name] = recent self-cast times
    heldUntil = {},    -- [spell name] = time the hold ends
}

-- Does this unit have Camp Benefits? `token` is a unit token ("player", "party1").
-- STRICT: only an aura table back from the client is "up". An absent aura and an
-- unreadable one both answer nothing, so nothing is ever held or skipped on a
-- guess. Public so a rotation can ask about the people it is about to buff (the
-- paladin's party path does): their camp perks are exclusive with our buffs too.
local function campBenefitsUp(token)
    local up = false
    if type(token) ~= "string" then return false end
    pcall(function()
        local a = C_UnitAuras and C_UnitAuras.GetUnitAuraBySpellID
            and C_UnitAuras.GetUnitAuraBySpellID(token, CAMP.id)
        up = type(a) == "table"
    end)
    return up
end
function Classic.CampBenefitsUp(token) return campBenefitsUp(token) end

function Classic.CampReset()
    CAMP.casts, CAMP.heldUntil = {}, {}
end

-- Is this cast pointless right now? Only ever true for a self-cast of a buff the
-- camp can make exclusive, while Camp Benefits is on and a refusal has been seen.
function Classic.CampBlocked(name, selfCast, now)
    if not selfCast or not CAMP.exclusive[name] then return false end
    local untilAt = CAMP.heldUntil[name]
    if not untilAt then return false end
    if now >= untilAt or not campBenefitsUp("player") then
        CAMP.heldUntil[name] = nil
        CAMP.casts[name] = nil
        return false
    end
    return true
end

-- A self-cast of `name` was issued at `now`: count it, and hold the buff when it is
-- the second one inside the window under Camp Benefits.
function Classic.CampNoteCast(name, selfCast, now)
    if not selfCast or not CAMP.exclusive[name] then return end
    if not campBenefitsUp("player") then return end
    local kept = {}
    for _, t in ipairs(CAMP.casts[name] or {}) do
        if now - t <= CAMP.windowSecs then kept[#kept + 1] = t end
    end
    kept[#kept + 1] = now
    if #kept >= CAMP.castsNeeded then
        CAMP.heldUntil[name] = now + CAMP.holdSecs
        CAMP.casts[name] = nil
        if AA and AA.Log and AA.Log.Info then
            pcall(AA.Log.Info, AA.Log, "ClassicRot",
                "%s was cast %d times and did not take while Camp Benefits is on (its perks "
                .. "are exclusive with it) -- not casting it again for %ds",
                tostring(name), #kept, CAMP.holdSecs)
        end
    else
        CAMP.casts[name] = kept
    end
end
-- === END CAMP BENEFITS =================================================

-- === MAY WE TARGET THIS AT ALL? ========================================
--
-- Owner, 2026-09-22: "we should NEVER target grey mobs (someone has already
-- tagged this mob!)" and then, on where it belongs: "the grey mobs toggle
-- should be settings -> combat rather than rotation".
--
-- SO IT LIVES HERE, NOT IN A ROTATION. It is bot-wide policy rather than a
-- per-class preference: no rotation has a reason to disagree with it, and
-- thirty-nine settings per class is already plenty without one that would have
-- to be ticked identically in every bundle. Backed by AA.Config
-- ("combat.never_target_tapped"), surfaced on Settings -> Combat, and read at
-- CALL TIME so the toggle takes effect immediately rather than at next load.
--
-- DEFAULTS TO TRUE. A grey mob owes us nothing -- no loot, no xp, no kill
-- credit -- so attacking one is pure wasted mana, and worse, it parks the
-- rotation on a target it will keep feeding while the thing actually hitting us
-- goes unanswered.
--
-- ONLY AN EXPLICIT `true` FROM UnitIsTapDenied REFUSES. A nil there is a failed
-- read, not a grey mob, and treating unknown as grey would silently refuse to
-- engage anything the moment the API hiccuped -- a bot that stands still with
-- nothing in the log is far harder to diagnose than one that occasionally hits
-- a tapped mob.
function Classic.MayTarget(unit)
    local token = Entry.castToken(unit)
    if Classic.LosBlocked(unit) then return false end
    if Classic.TagLostBlocked(unit) then return false end
    if Classic.EnemyPetRefused(unit, token) then return false end
    if Classic.TameRefused(unit) then return false end
    -- Settings > Combat "Target enemy players" (OFF): no player is auto-targeted, except one
    -- that is attacking us. Unreadable = allowed (aa/systems/target_players.lua).
    do
        local TPl = AA.TargetPlayers
        if TPl and TPl.Refused then
            local okP, refused = pcall(TPl.Refused, unit, token)
            if okP and refused == true then return false end
        end
    end
    if not token then return true end

    local guard = true
    if AA.Config and AA.Config.Get then
        local ok, v = pcall(AA.Config.Get, AA.Config, "combat.never_target_tapped", true)
        if ok then guard = v and true or false end
    end
    if not guard then return true end

    local denied
    pcall(function() denied = UnitIsTapDenied(token) end)
    return denied ~= true
end

-- Another player's pet, per UnitIsOtherPlayersPet. Our own pet is NOT one.
function Unit.isPet(u)
    local ok, v = call(UnitIsOtherPlayersPet, u.token)
    if not ok then return nil end
    return v and true or false
end

-- HEALTH AND POWER ARE SECRET. The division happens after laundering, or it
-- throws -- this is the shape that crashed helpers.lua:63.
function Unit.hpMax(u) return safeNum(UnitHealthMax, u.token) or 0 end
function Unit.hpCur(u) return safeNum(UnitHealth, u.token) or 0 end
function Unit.hp(u)
    local cur, max = Unit.hpCur(u), Unit.hpMax(u)
    if max <= 0 then return 0 end
    return (cur / max) * 100
end

function Unit.powerMax(u) return safeNum(UnitPowerMax, u.token) or 0 end
function Unit.powerCur(u) return safeNum(UnitPower, u.token) or 0 end
function Unit.power(u)
    local cur, max = Unit.powerCur(u), Unit.powerMax(u)
    if max <= 0 then return 0 end
    return (cur / max) * 100
end
Unit.mana = Unit.power

-- With no token the client cannot be asked; Classic._cast (the CAST TRAITS
-- block, before Classic.Unit) asks the combat log by GUID instead.
function Unit.casting(u)
    local tk = u.token
    if type(tk) ~= "string" then return Classic._cast.name(u, false) end
    return safe(UnitCastingInfo, tk)
end
function Unit.channeling(u)
    local tk = u.token
    if type(tk) ~= "string" then return Classic._cast.name(u, true) end
    return safe(UnitChannelInfo, tk)
end

-- Distance comes from the object manager, not a client API: ObjectDistance is
-- nil on this build and unit tokens have no distance function at all.
function Unit.distance(u)
    local o = objectFor(Unit.guid(u))
    if not o then return 999 end
    local d
    pcall(function() d = num(o.distance) end)
    return d or 999
end

-- The unit's own position, laundered. nil when it cannot be read -- callers
-- must not invent a position, because a wrong one aims a ground cast at the
-- floor somewhere else.
--
-- A PLAIN FUNCTION, NOT A TRAIT. Unit.__index is an __index metamethod and
-- those return exactly ONE value, so a trait returning x, y, z would be
-- silently truncated to x at every access site. Internal callers use this;
-- rotation authors get the closure form below, u.position().
local function unitPosition(u)
    return posOf(u)
end

-- u.position() -> x, y, z (or nil). Called, not read, for the reason above.
function Unit.position(u)
    return function() return unitPosition(u) end
end

-- === DISTANCE, FACING AND MELEE, UNIT TO UNIT ==========================
--
-- Unit.distance answers the player-to-unit question from the object manager's
-- own cached `.distance`, which is free. These answer the general question --
-- between ANY two objects -- and that needs two real positions, so they cost a
-- couple of native reads and are functions rather than attributes, exactly as
-- Awful splits them.
--
-- 999 IS THE "CANNOT TELL" ANSWER, matching Unit.distance above, and it is a
-- deliberate choice of failure: a range check that cannot read a position
-- refuses the cast instead of firing one into the floor.

-- u.distanceTo(other) -> yards between their SURFACES (combat reach removed
-- from both), which is the distance the client's own range checks use.
--
-- VERIFIED LIVE 2026-09-22 against the object manager's own cached distance,
-- which is the number Unit.distance already returns: for five units at 27 to
-- 97 yards, centre-to-centre minus both combat reaches matched `entry.distance`
-- to the last reported decimal (64.63, 33.04, 95.49, 27.34, 41.33). So this
-- function and the free attribute agree by construction, and a rotation can
-- mix them without a discontinuity at the player.
function Unit.distanceTo(u)
    return function(other)
        local d = centreDist(u, other)
        if not d then return 999 end
        -- A reach we could not read contributes 0, so the answer can only ever
        -- come out LARGER. It is never invented.
        d = d - (reachOf(u) or 0) - (reachOf(other) or 0)
        if d < 0 then d = 0 end
        return d
    end
end

-- Centre to centre, ignoring reach. Awful calls this distanceToLiteral.
function Unit.distanceToLiteral(u)
    return function(other) return centreDist(u, other) or 999 end
end

-- Is the PLAYER in melee range of this unit? nil when a position could not be
-- read -- callers must not read that as "yes".
function Unit.meleeRange(u)
    return meleeRangeBetween(Classic.player, u)
end

-- u.meleeRangeOf(other) -> is this unit in melee range of that one?
function Unit.meleeRangeOf(u)
    return function(other) return meleeRangeBetween(u, other) end
end

-- u.facing(other[, coneDegrees]) -> is this unit pointed at that one?
-- The default cone is 180 degrees (90 either side), which is what the client
-- requires to let a cast through.
function Unit.facing(u)
    return function(other, angleDeg)
        return withinCone(facingOffsetBetween(u, other), angleDeg)
    end
end

-- u.facingPosition(x, y, z[, coneDegrees]). z is accepted and ignored: facing
-- is a heading, and including height would call a caster on a cliff "not
-- facing" the mob directly below.
function Unit.facingPosition(u)
    return function(x, y, _z, angleDeg)
        return withinCone(facingOffsetToPos(u, num(x), num(y)), angleDeg)
    end
end

-- Is the PLAYER facing this unit? Awful's sister attribute to facing(). The
-- angled form -- `target.playerFacing45` -- is served by the key pattern in
-- Unit.__index, because its docs spell it as a key rather than a call.
function Unit.playerFacing(u)
    return withinCone(facingOffsetBetween(Classic.player, u))
end

-- === AURAS ==============================================================
--
-- Routed through AA.CombatAuras because the direct APIs are refused in combat.
-- The tracker prefers the live API out of combat (exact) and the combat log in
-- combat (the only thing that still answers).
--
-- THE DEFAULT MATTERS MORE THAN THE MECHANISM: an unknown answer must never
-- read as "not present". That inversion is what made a Warlock re-cast Demon
-- Skin and Immolate on every single tick.
--
-- `who` is a token string (the Spell methods) or a Unit. A Unit whose token does
-- not resolve to a string is asked BY GUID, for our own auras: a mob in a pack
-- with no nameplate token still has its dots tracked by the combat log. With no
-- guid, or a tracker without the by-GUID methods, it keeps the old unreadable
-- answer.
local function remains(who, spellId)
    local CA = auras()
    if not CA or type(spellId) ~= "number" then return nil end
    local token = who
    if type(who) == "table" then
        token = who.token
        if type(token) ~= "string" then
            local g = guidOf(who)
            if type(g) == "string" and type(CA.RemainsByGuid) == "function" then
                local okG, vG = pcall(CA.RemainsByGuid, CA, g, spellId)
                if okG and type(vG) == "number" then return vG end
                return nil
            end
        end
    end
    local ok, v = pcall(CA.Remains, CA, token, spellId)
    if not ok or type(v) ~= "number" then return nil end
    return v
end

function Unit.buff(u)
    return function(spellId)
        local r = remains(u, spellId)
        if r == nil then return true end   -- unknown: assume up, do not re-cast
        return r > 0
    end
end

function Unit.debuff(u)
    return function(spellId)
        local r = remains(u, spellId)
        if r == nil then return true end
        return r > 0
    end
end

function Unit.buffRemains(u)
    return function(spellId) return remains(u, spellId) or 0 end
end

function Unit.debuffRemains(u)
    return function(spellId) return remains(u, spellId) or 0 end
end

-- === STACKS ============================================================
--
-- From SPELL_AURA_APPLIED_DOSE, which is the only source that survives combat
-- (C_UnitAuras.applications is an aura READ and is refused for the whole
-- fight). AA.CombatAuras already reports 1 rather than 0 for a tracked aura it
-- has no dose information for, so a stack count is never the thing that makes
-- a present aura read as absent.
--
-- 0 MEANS BOTH "NOT UP" AND "CANNOT TELL", which is Awful's contract and is
-- why presence questions belong to buff()/debuff() and not to this.
local function stacks(who, spellId)
    local CA = auras()
    if not CA or type(spellId) ~= "number" then return nil end
    local token = who
    if type(who) == "table" then
        token = who.token
        if type(token) ~= "string" then
            local g = guidOf(who)
            if type(g) == "string" and type(CA.StacksByGuid) == "function" then
                local okG, vG = pcall(CA.StacksByGuid, CA, g, spellId)
                if okG and type(vG) == "number" then return vG end
                return nil
            end
        end
    end
    local ok, v = pcall(CA.Stacks, CA, token, spellId)
    if not ok or type(v) ~= "number" then return nil end
    return v
end

function Unit.buffStacks(u)
    return function(spellId) return stacks(u, spellId) or 0 end
end

function Unit.debuffStacks(u)
    return function(spellId) return stacks(u, spellId) or 0 end
end

-- === "IS ANY OF THESE UP?" =============================================
--
-- u.buffFrom({id, id, ...}) -> { id, ... } | nil, and buffsFrom -> count.
--
-- SPELL IDS ONLY. Awful accepts names too; here an aura is tracked by id and
-- the only name resolution available (AA.ClassicSpells) answers about OUR
-- spellbook, not about an arbitrary aura somebody else applied -- so a name
-- would resolve to the wrong rank or to nothing, silently. A non-number entry
-- in the list is skipped rather than guessed at.
--
-- AGREES WITH buff()/debuff() BY CONSTRUCTION: an aura whose state is unknown
-- counts as present, because those two say so, and two aura queries that
-- disagree about the same spell would be worse than either answer alone.
-- (`token` may also be a Unit: remains() takes either. The name stays because
-- other tests lift this function by its signature.)
local function anyFrom(token, list)
    if type(list) ~= "table" then return nil end
    local out
    for i = 1, #list do
        local id = list[i]
        if type(id) == "number" then
            local r = remains(token, id)
            if r == nil or r > 0 then
                out = out or {}
                out[#out + 1] = id
            end
        end
    end
    return out
end

function Unit.buffFrom(u)    return function(list) return anyFrom(u, list) end end
function Unit.debuffFrom(u)  return function(list) return anyFrom(u, list) end end

-- The ten aura reads that answer for a unit with no token, by GUID.
do
    local names = { "buff", "debuff", "buffRemains", "debuffRemains",
        "buffStacks", "debuffStacks", "buffFrom", "debuffFrom", "buffsFrom",
        "debuffsFrom" }
    for i = 1, #names do Entry.SAFE[names[i]] = true end
end

function Unit.buffsFrom(u)
    return function(list) local r = anyFrom(u, list) return r and #r or 0 end
end

function Unit.debuffsFrom(u)
    return function(list) local r = anyFrom(u, list) return r and #r or 0 end
end

-- === THE WHOLE AURA LIST ===============================================
--
-- Two sources, and which one answered depends entirely on combat:
--
--   OUT OF COMBAT the unlocker's index scan is permitted and is EXACT.
--     MEASURED 2026-09-22: AA.Engine.protected.GetBuffDataByIndex("player", 1)
--     -> { spellId = 696, name = "Demon Skin", isHarmful = false }, plain.
--   IN COMBAT every aura read is refused (0 permitted / 1,813 refused over
--     32,142 ticks, [CBAPI-1]), so the fallback is what AA.CombatAuras saw the
--     combat log report.
--
-- READ THIS BEFORE USING IT IN COMBAT: the combat-log view can only ever
-- UNDER-report. It knows about an aura because it watched it land, so a buff
-- that was already up before the fight -- or before the engine loaded -- is
-- missing from it. It never invents an aura that is not there. A count from
-- here is therefore a FLOOR, not a total, and `buffCount == 0` is not proof
-- that a unit is unbuffed.
--
-- nil, not {}, when neither source can answer, so a caller can tell "no auras"
-- from "no idea".
local MAX_AURA_INDEX = 40

local function auraList(token, harmful)
    if type(token) ~= "string" then return nil end
    local P = AA.Engine and AA.Engine.protected
    -- NOT `harmful and P.GetDebuffDataByIndex or P.GetBuffDataByIndex`: when
    -- the debuff scanner is missing, that idiom silently falls through to the
    -- BUFF scanner and answers a debuff question with a list of buffs.
    local fn
    if P then
        fn = harmful and P.GetDebuffDataByIndex or nil
        if not harmful then fn = P.GetBuffDataByIndex end
    end
    if type(fn) == "function" then
        local out, refused, done = {}, false, false
        for i = 1, MAX_AURA_INDEX do
            local ok = pcall(function()
                local a = clean(fn(token, i))
                if type(a) ~= "table" then done = true return end
                local id = num(a.spellId)
                if not id then done = true return end
                out[#out + 1] = {
                    id = id,
                    stacks = num(a.applications) or 0,
                    name = clean(a.name),
                }
            end)
            if not ok then refused = true break end
            if done then break end
        end
        if not refused then return out end
    end
    local CA = auras()
    if CA and type(CA.Active) == "function" then
        local ok, list = pcall(CA.Active, CA, token, harmful)
        if ok and type(list) == "table" then return list end
    end
    return nil
end
Classic.auraList = auraList

function Unit.buffs(u)   return auraList(u.token, false) end
function Unit.debuffs(u) return auraList(u.token, true) end

function Unit.buffCount(u)
    local l = auraList(u.token, false)
    return l and #l or nil
end

function Unit.debuffCount(u)
    local l = auraList(u.token, true)
    return l and #l or nil
end

-- Time to die, from the engine's TimeToDie for this guid (aa/ported/utils/tick.lua).
-- HONEST ABOUT NOT KNOWING: only an estimate or overdue (0) is a number. Every
-- sentinel, 7777 and 9999 included, is nil, because a fabricated ttd silently
-- changes every dot decision. Callers treat nil as "long enough".
--
-- The engine only samples with ttd_enabled set, and on retail a bundle's Init sets
-- it. A Classic bundle has no such Init, so the first read here asks for it and
-- answers nil until samples exist. A bundle that set false is obeyed.
function Unit.ttd(u)
    local E = AA.Engine
    local v
    pcall(function()
        local T = E and E.TTD
        local o = objectFor(Unit.guid(u))
        if not (T and T.Classify and o) then return end
        if E.ttd_enabled == nil then E.ttd_enabled = true end
        local raw = num(o.TimeToDie())
        local state = T.Classify(raw)
        if state == "estimate" or state == "overdue" then v = raw end
    end)
    return v
end

-- === IDENTITY AND ROLE ==================================================
function Unit.class(u)
    local c = safe(function() return select(2, UnitClass(u.token)) end)
    return type(c) == "string" and c:upper() or nil
end

function Unit.creatureType(u) return safe(UnitCreatureType, u.token) end
function Unit.isPlayer(u)     return Unit.player(u) end

-- TANK / HEALER / DAMAGER / NONE. Meaningless solo on 1.60 (there is no role
-- system to assign from), so it answers NONE rather than guessing from spec --
-- there are no specs here either.
function Unit.role(u)
    local r = safe(UnitGroupRolesAssigned, u.token)
    return type(r) == "string" and r or "NONE"
end

-- === MELEE OR RANGED, FROM CLASS, AND ONLY WHERE CLASS SETTLES IT ======
--
-- Awful derives these from role. There is no spec system on 1.60 and
-- UnitGroupRolesAssigned answers DAMAGER for a solo player (MEASURED), which
-- is the group frame's default and says nothing about how they fight -- so
-- role cannot settle it here.
--
-- Class can, for five of the nine classes, and for the other four NOTHING
-- AVAILABLE CAN: a Druid is melee or ranged depending on a form we cannot see
-- on another player, and a Priest is a healer or a caster depending on talents
-- we cannot read. Those answer nil, which is the honest answer, and a caller
-- that needs a decision has to make it from something else. A creature with no
-- class at all (every mob) also answers nil rather than the flattering guess
-- that mobs are melee.
local MELEE_CLASSES  = { WARRIOR = true, ROGUE = true }
local RANGED_CLASSES = { MAGE = true, WARLOCK = true, HUNTER = true }

function Unit.isMelee(u)
    local c = Unit.class(u)
    if not c then return nil end
    if MELEE_CLASSES[c] then return true end
    if RANGED_CLASSES[c] then return false end
    return nil
end

function Unit.isRanged(u)
    local c = Unit.class(u)
    if not c then return nil end
    if RANGED_CLASSES[c] then return true end
    if MELEE_CLASSES[c] then return false end
    return nil
end

-- === THREAT ============================================================
--
-- UnitThreatSituation("player", unit) -- the PLAYER's threat on that unit.
--
-- THIS IS THE THREE-VALUED ONE the `call` helper exists for. The API answers
-- nil to mean "the player is not on that unit's threat table", which is a real
-- answer and the reason a taunt is wanted; it THROWS when the read is refused,
-- which is no answer at all. Collapsing those two would make a tank taunt
-- because a read failed, or never taunt because a real nil looked like one.
function Unit.threat(u)
    local ok, v = call(UnitThreatSituation, "player", u.token)
    if not ok then return nil end          -- refused: we do not know
    local n = num(v)
    if n then return n end
    return -1                              -- answered: not on its threat table
end

-- Awful: aggro is threat >= 2 (tanking, or insecurely tanking).
function Unit.aggro(u)
    local t = Unit.threat(u)
    if t == nil then return nil end
    return t >= 2
end

-- === RELATIONS TO ANOTHER UNIT =========================================
--
-- Both need a TOKEN on each side: UnitCanAttack and UnitIsFriend take tokens,
-- and an object-manager entry usually has none (UnitTokenFromGUID was MEASURED
-- to answer nil for one). Rather than guess, they answer nil, and nil here
-- means "ask a different question", not "no".
function Unit.canAttack(u)
    return function(other)
        local tk = tokenOf(other)
        if not tk then return nil end
        local ok, v = call(UnitCanAttack, u.token, tk)
        if not ok then return nil end
        return v and true or false
    end
end

function Unit.friendOf(u)
    return function(other)
        local tk = tokenOf(other)
        if not tk then return nil end
        local ok, v = call(UnitIsFriend, u.token, tk)
        if not ok then return nil end
        return v and true or false
    end
end

-- === ACTIONS ===========================================================
--
-- Through the unlocker's protected surface, which is the only path that works
-- from here -- the plain globals are refused under taint. Both were confirmed
-- present on AA.Engine.protected on this client.
--
-- These CHANGE GAME STATE. They are functions, not attributes, so nothing can
-- trigger one by merely reading a unit.
function Unit.setTarget(u)
    return function()
        local P = AA.Engine and AA.Engine.protected
        if not (P and P.TargetUnit and u.token) then return false end
        return pcall(P.TargetUnit, u.token) and true or false
    end
end

function Unit.setFocus(u)
    return function()
        local P = AA.Engine and AA.Engine.protected
        if not (P and P.FocusUnit and u.token) then return false end
        return pcall(P.FocusUnit, u.token) and true or false
    end
end

function Unit.isUnit(u)
    return function(other)
        local ga, gb = guidOf(u), guidOf(other)
        if type(ga) == "string" and type(gb) == "string" then return ga == gb end
        local token = Entry.castToken(other)
        if not token then return false end
        return safe(UnitIsUnit, Entry.castToken(u), token) and true or false
    end
end

-- === CASTING ============================================================
--
-- UnitCastingInfo returns name, text, texture, startMS, endMS, isTrade,
-- castID, notInterruptible, spellId. The times are MILLISECONDS and are
-- laundered before the subtraction -- an unlaundered one throws, which is
-- exactly the crash that took Spell:Castable down 175 times.
local function castTimes(fn, token)
    local ok, name, _t, _tex, startMS, endMS, _trade, _id, notInt = pcall(fn, token)
    if not ok or name == nil then return nil end
    local s, e = num(startMS), num(endMS)
    if not s or not e then return clean(name), nil, clean(notInt) end
    return clean(name), (e / 1000) - GetTime(), clean(notInt)
end

-- Seconds left on the cast, or 0 when not casting.
function Unit.castRemains(u)
    local tk = u.token
    if type(tk) ~= "string" then return Classic._cast.remains(u, false) end
    local _, left = castTimes(UnitCastingInfo, tk)
    if type(left) ~= "number" or left < 0 then return 0 end
    return left
end

function Unit.channelRemains(u)
    local tk = u.token
    if type(tk) ~= "string" then return Classic._cast.remains(u, true) end
    local _, left = castTimes(UnitChannelInfo, tk)
    if type(left) ~= "number" or left < 0 then return 0 end
    return left
end

-- Can the current cast be kicked?
--
-- UNKNOWN MEANS YES. If the flag cannot be read we would rather try an
-- interrupt and waste it than never interrupt anything -- the house rule that
-- an unreadable value must not become a definite negative.
function Unit.interruptible(u)
    local tk = u.token
    if type(tk) ~= "string" then return Classic._cast.interruptible(u) end
    local name, _, notInt = castTimes(UnitCastingInfo, tk)
    if name == nil then
        -- UnitChannelInfo has no castID before the flag: name, text, texture,
        -- startMS, endMS, isTrade, notInterruptible (7th), spellId. Reading the
        -- cast's 8th return here made every channel look kickable.
        local ok, cname, _t, _tex, _s, _e, _trade, flag = pcall(UnitChannelInfo, tk)
        if not ok then return false end
        -- The launder and the test share a pcall: an unwrap that throws on the
        -- name reads as not channelling, on the flag as unknown (means yes).
        local okN, named = pcall(clean, cname)
        if not okN or named == nil then return false end   -- genuinely not casting
        local okF, res = pcall(function()
            local f = clean(flag)
            if type(f) == "boolean" then return not f end
            return true
        end)
        if not okF then return true end
        return res
    end
    if notInt == nil then return true end
    return not notInt
end

-- === RELATIONS ==========================================================
--
-- The unit's own target, as a Unit. Cached per unit so a rotation reading
-- target.target every tick does not allocate a table each time.
function Unit.target(u)
    local cached = rawget(u, "_targetUnit")
    if cached then return cached end
    local token = (u.token == "player") and "target" or (u.token .. "target")
    local t = Classic.Unit(token)
    rawset(u, "_targetUnit", t)
    return t
end

-- Line of sight from the player.
--
-- PERMISSIVE WHEN UNREADABLE. Returning false on an unreadable trace would
-- silently stop a rotation casting anything, which looks identical to the
-- rotation being broken.
function Unit.los(u)
    if u.token == "player" then return true end
    return losBetween(Classic.player, u)
end

-- u.losOf(other) -> can these two see each other? Same permissive default, and
-- the same trace: there is no LoS-impairing effect on 1.60 for a "literal"
-- variant to ignore, so this framework does not pretend to offer one.
function Unit.losOf(u)
    return function(other) return losBetween(u, other) end
end

-- === WHAT A UNIT JUST CAST, AND WHETHER IT IS BLEEDING =================
--
-- Both come off the combat log, because nothing else answers. There is no way
-- to ask this client what an arbitrary unit last cast, and "is it dotted"
-- needs aura DESCRIPTIONS on retail -- which are an aura read, and so refused
-- here for the whole of a fight.
--
-- THE TABLES ARE PRUNED OR THEY GROW FOR THE WHOLE SESSION. One entry per guid
-- the log ever mentions is a slow leak on a levelling character that kills
-- thousands of mobs, so anything untouched for LOG_MEMORY seconds is dropped.
local LOG_MEMORY = 60      -- seconds a guid's record is kept
local DOT_TICK_WINDOW = 4  -- seconds; every Classic dot ticks at least this often

local lastCastBy = {}      -- guid -> { id = spellId, at = time }
local periodicOn = {}      -- guid -> time of the most recent periodic damage
local dotSpells = {}       -- spellId -> true, LEARNED from periodic damage
local lastPrune = 0
Classic._swingAt = {}     -- guid -> time of the last SWING_DAMAGE / SWING_MISSED

local function pruneLog(now)
    if now - lastPrune < LOG_MEMORY then return end
    lastPrune = now
    for g, t in pairs(Classic._swingAt) do
        if now - t > LOG_MEMORY then Classic._swingAt[g] = nil end
    end
    for g, e in pairs(lastCastBy) do
        if now - (e.at or 0) > LOG_MEMORY then lastCastBy[g] = nil end
    end
    for g, t in pairs(periodicOn) do
        if now - t > LOG_MEMORY then periodicOn[g] = nil end
    end
end

-- CLEU payload indices, the same ones aa/systems/combat_auras.lua uses.
-- GUIDS AND IDS CAN BOTH ARRIVE SECRET, so every field is laundered before it
-- is compared or used as a table key -- a secret used as a key forbids the
-- whole table permanently.
local CLEU_SPELL_ID = 12

local function onCombatLog(info, subevent, rawSrc, rawDst)
    local now = GetTime()
    local srcGuid, dstGuid = clean(rawSrc), clean(rawDst)
    subevent = clean(subevent)
    if subevent == "SPELL_CAST_SUCCESS" then
        local id = num(info[CLEU_SPELL_ID])
        if id and type(srcGuid) == "string" then
            lastCastBy[srcGuid] = { id = id, at = now }
        end
    elseif subevent == "SPELL_PERIODIC_DAMAGE" then
        local id = num(info[CLEU_SPELL_ID])
        -- SELF-TEACHING: a spell that has been seen dealing periodic damage IS
        -- a damage-over-time effect, so no hand-maintained dot list can fall
        -- behind the game. Nothing is ever added on a guess.
        if id then dotSpells[id] = true end
        if type(dstGuid) == "string" then periodicOn[dstGuid] = now end
    elseif subevent == "SWING_DAMAGE" or subevent == "SWING_MISSED" then
        -- Either hand resets it. That is the warrior bundle's own measure and
        -- it errs short: a guard built on it waits for a swing that is at
        -- least this recent.
        if type(srcGuid) == "string" then Classic._swingAt[srcGuid] = now end
    end
    pruneLog(now)
end
Classic._onCombatLog = onCombatLog   -- test seam; the subscription itself is below

-- The last spell id this unit was SEEN to finish casting, or nil.
--
-- nil when the combat log is not running, because then we have no evidence
-- either way and "it cast nothing" would be a fabrication.
function Unit.lastCast(u)
    local CL = AA.ClassicCombatLog
    if not (CL and CL.IsRunning and CL:IsRunning()) then return nil end
    local g = Unit.guid(u)
    local e = (type(g) == "string") and lastCastBy[g] or nil
    return e and e.id or nil
end

function Unit.lastCastAt(u)
    local CL = AA.ClassicCombatLog
    if not (CL and CL.IsRunning and CL:IsRunning()) then return nil end
    local g = Unit.guid(u)
    local e = (type(g) == "string") and lastCastBy[g] or nil
    return e and e.at or nil
end

-- Does this unit have a damage-over-time effect on it?
--
-- Two kinds of evidence, both positive: it has taken periodic damage in the
-- last few seconds, or it carries a harmful aura whose spell we have watched
-- deal periodic damage at some point this session.
--
-- READ THE FALSE CAREFULLY. It means "no evidence of a dot", and a dot that
-- has just landed, has not ticked yet, and whose spell has never ticked in
-- front of us this session will read false. It is nil -- not false -- when the
-- combat log is not running at all, because then there is no evidence to have.
function Unit.dotted(u)
    local CL = AA.ClassicCombatLog
    if not (CL and CL.IsRunning and CL:IsRunning()) then return nil end
    local g = Unit.guid(u)
    if type(g) == "string" then
        local t = periodicOn[g]
        if t and (GetTime() - t) <= DOT_TICK_WINDOW then return true end
    end
    local list = auraList(u.token, true)
    if list then
        for i = 1, #list do
            if dotSpells[list[i].id] then return true end
        end
    end
    return false
end

-- === THE GLOBAL COOLDOWN ===============================================
--
-- NOT VERIFIED IN GAME, and the comment says so rather than the report saying
-- it later: the positive case can only be seen while a spell is actually being
-- cast, and this was built while the owner was playing, where casting anything
-- was off limits. Sampling C_Spell.GetSpellCooldown(686) 550 times over 55s
-- caught no cast at all, so the mechanism is UNCONFIRMED.
--
-- The reasoning: there is no GCD spell id to query on this client (retail's
-- 61304 does not exist here), but a spell with no cooldown of its OWN reports
-- the global cooldown and nothing else. GetSpellBaseCooldown is present and
-- answered 0 for Shadow Bolt (686), and C_Spell.GetSpellCooldown returned a
-- plain -- not secret -- table for it.
--
-- The probe spell is LEARNED FROM OUR OWN CASTS rather than found by scanning
-- the spellbook: whatever the rotation just cast is known to be castable, and
-- if its base cooldown is 0 then whatever cooldown it reports is the GCD.
--
-- nil until we have cast such a spell once, nil for any unit but the player
-- (there is no way to read another unit's GCD here), and nil if the number
-- comes back longer than a GCD can be -- at which point it is measuring
-- something else and must not be reported as a GCD.
local MAX_GCD = 1.6

function Unit.gcdRemains(u)
    if u.token ~= "player" then return nil end
    local id = Classic._gcdProbe
    if not id or not C_Spell or not C_Spell.GetSpellCooldown then return nil end
    local left
    pcall(function()
        local info = C_Spell.GetSpellCooldown(id)
        if type(info) ~= "table" then return end
        local start, dur = num(info.startTime), num(info.duration)
        if not start or not dur or dur <= 0 or start <= 0 then left = 0 return end
        if dur > MAX_GCD then return end       -- not a GCD; say nothing
        local r = (start + dur) - GetTime()
        left = (r > 0) and r or 0
    end)
    return left
end

-- === CROWD CONTROL AND DIMINISHING RETURNS =============================
--
-- aa/classic/cc.lua learns both from the combat log, keyed by GUID, because
-- every aura read is refused in combat on this client. These traits only put
-- its answers on the unit under the names the retail engine uses, so a
-- rotation reads `target.stunned` the same way on both.
--
-- THREE ANSWERS, NOT TWO. nil means there is no evidence to have: the module
-- is missing, the log never attached (cc.lua not subscribed, OR the native
-- combat log not running -- cc.lua reports subscribed even then), the GUID
-- cannot be read, or the module threw. false means "subscribed, and no record of it" -- which is still not
-- proof the unit is free, because a CC applied out of log range was never
-- shown to us. Gate a stun on stunDR, not on `not target.stunned`.
--
-- <family>Remains keeps cc.lua's nil for "active, duration not sourced"
-- (Kidney Shot 408). A caller that wants a number picks its own default.
--
-- Inside a do-block so the helpers do not spend this chunk's local slots.
do
    local function ccModule()
        local CC = AA.ClassicCC or (AA.Engine and AA.Engine.ClassicCC)
        if type(CC) ~= "table" or CC.subscribed ~= true then return nil end
        -- cc.lua's `subscribed` only means Subscribe() returned a handle, and
        -- that always succeeds: it is true even when the native log never
        -- started (registration refused, or retail). The log must be running.
        local CL = AA.ClassicCombatLog
        if not (CL and CL.IsRunning and CL:IsRunning()) then return nil end
        return CC
    end

    -- ok=false means "cannot tell"; ok=true carries the module's own answer,
    -- which may itself be nil (Remains on a durationless CC).
    local function ask(u, method, family)
        local CC = ccModule()
        if not CC or type(CC[method]) ~= "function" then return false, nil end
        local g = guidOf(u)
        if type(g) ~= "string" then return false, nil end
        local ok, v = pcall(CC[method], CC, g, family)
        if not ok then return false, nil end
        return true, v
    end

    -- cc.lua family -> the state trait names Awful uses for it. Spelled out
    -- because they are not a mechanical transform (mc -> charmed).
    local STATES = {
        stun = { "stunned" }, root = { "rooted" }, silence = { "silenced" },
        incap = { "incapacitated", "incapped" },
        disorient = { "disoriented" }, fear = { "feared" },
        mc = { "charmed" }, horror = { "horrified" },
        disarm = { "disarmed" }, cyclone = { "cycloned" },
    }

    local function passthrough(method, family)
        return function(u)
            local ok, v = ask(u, method, family)
            if not ok then return nil end
            return v
        end
    end

    for family, names in pairs(STATES) do
        local function state(u)
            local ok, v = ask(u, "Is", family)
            if not ok then return nil end
            return v and true or false
        end
        for i = 1, #names do Unit[names[i]] = state end
        Unit[family .. "Remains"] = passthrough("Remains", family)
        Unit[family .. "DR"] = passthrough("DR", family)
        Unit[family .. "DRRemains"] = passthrough("DRRemains", family)
    end

    -- Knockback diminishes but is not a state anything can be "under".
    Unit.knockbackDR = passthrough("DR", "knockback")
    Unit.knockbackDRRemains = passthrough("DRRemains", "knockback")

    function Unit.cc(u)
        -- Same family list as ccRemains, so the two cannot disagree. cc.lua's
        -- Any() skips disarm and horror.
        for family in pairs(STATES) do
            local ok, active = ask(u, "Is", family)
            if not ok then return nil end
            if active then return true end
        end
        return false
    end

    -- The longest CC on the unit. nil as soon as one active CC has no sourced
    -- duration, because then the true answer is "at least this, maybe more".
    function Unit.ccRemains(u)
        local longest = 0
        for family in pairs(STATES) do
            local ok, active = ask(u, "Is", family)
            if not ok then return nil end
            if active then
                local okR, left = ask(u, "Remains", family)
                if not okR or type(left) ~= "number" then return nil end
                if left > longest then longest = left end
            end
        end
        return longest
    end

    -- All of these are keyed by GUID, so an entry-backed unit can answer them.
    for family, names in pairs(STATES) do
        for i = 1, #names do Entry.SAFE[names[i]] = true end
        Entry.SAFE[family .. "Remains"] = true
        Entry.SAFE[family .. "DR"] = true
        Entry.SAFE[family .. "DRRemains"] = true
    end
    Entry.SAFE.knockbackDR, Entry.SAFE.knockbackDRRemains = true, true
    Entry.SAFE.cc, Entry.SAFE.ccRemains = true, true
end

-- === PLAYER STATE THE BUNDLES USED TO READ FOR THEMSELVES ==============
--
-- Nine bundles each carried their own copy of these reads, and the copies
-- disagreed: three ways of reaching a global, two shapes assumed for
-- GetShapeshiftFormInfo, and per-call-site defaults for "could not read".
-- One implementation here, laundered here, and THREE-VALUED: nil means the
-- client would not say. The caller picks its own default, knowing which way
-- it fails -- a rogue wants unreadable combo points to read as 0 (keep
-- building), a shaman wants unreadable "mounted" to read as true (do not
-- shapeshift), and neither default belongs in a shared trait.
--
-- Client functions are reached as _G.Name so the undefined-globals check
-- stays quiet. In this (host) environment that is the same function the bare
-- name would find.
do
    local function isPlayer(u)
        return rawget(u, "token") == "player"
    end

    -- Launder without letting a refusal escape: nil when it cannot be done.
    local function soft(v)
        local ok, c = pcall(clean, v)
        if ok then return c end
        return nil
    end

    -- A BOOLEAN read. The truth test is INSIDE the pcall, and AFTER the
    -- launder: a secret boolean throws when tested, and a wrapper that has not
    -- been unwrapped is truthy even when it wraps false.
    -- Exactly the arguments given, no more: a strict C function may reject a
    -- trailing nil, which would make the read permanently nil.
    local function triBody(fn, ...)
        local v = clean(fn(...))
        if type(v) == "nil" then return nil end
        return v and true or false
    end
    local function tri(fn, ...)
        if type(fn) ~= "function" then return nil end
        local ok, out = pcall(triBody, fn, ...)
        if not ok then return nil end
        return out
    end
    Classic.tri = tri

    Classic.POWER = { MANA = 0, RAGE = 1, FOCUS = 2, ENERGY = 3 }

    function Unit.comboPoints(u)
        if not isPlayer(u) then return nil end
        return safeNum(GetComboPoints, "player", "target")
    end
    Unit.cp = Unit.comboPoints

    function Unit.formIndex(u)
        if not isPlayer(u) then return nil end
        return safeNum(GetShapeshiftForm)
    end

    -- The active form: spell id and name. 0 and "" are a CONFIRMED "no form".
    --
    -- MEASURED on 1.60.1 ([CBAPI-30.3], a warrior in Battle Stance):
    --     GetShapeshiftFormInfo(1) -> 132349, true, true, 2457
    -- i.e. icon, active, castable, spellID. Two older shapes are still
    -- accepted because aa/core/compat.lua accepts them and a client patch has
    -- changed this before: a NAME in slot 2, and a spell id in slot 3.
    local function formRead()
        local idx = safeNum(GetShapeshiftForm)
        if not idx then return nil, nil end
        if idx <= 0 then return 0, "" end
        local id, name
        pcall(function()
            local _, r2, r3, r4 = GetShapeshiftFormInfo(idx)
            r2, r3, r4 = soft(r2), soft(r3), soft(r4)
            if type(r2) == "string" and r2 ~= "" then name = r2 end
            if type(r4) == "number" then id = r4
            elseif type(r3) == "number" then id = r3 end
        end)
        if id and not name and C_Spell and C_Spell.GetSpellName then
            local n = safe(C_Spell.GetSpellName, id)
            if type(n) == "string" and n ~= "" then name = n end
        end
        return id, name
    end

    function Unit.formId(u)
        if not isPlayer(u) then return nil end
        local id = formRead()
        return id
    end
    Unit.stance = Unit.formId

    function Unit.formName(u)
        if not isPlayer(u) then return nil end
        local _, name = formRead()
        return name
    end

    function Unit.stealthed(u)
        if not isPlayer(u) then return nil end
        return tri(IsStealthed)
    end

    function Unit.mounted(u)
        if not isPlayer(u) then return nil end
        return tri(IsMounted)
    end

    -- Which resource bar the unit has: 0 mana, 1 rage, 2 focus, 3 energy.
    function Unit.powerType(u)
        local tk = u.token
        if type(tk) ~= "string" then return nil end
        return safeNum(UnitPowerType, tk)
    end

    -- Unit.power / powerCur / powerMax read the ACTIVE bar, so on a druid in
    -- Bear Form `player.mana` silently means rage. These ask for one bar by
    -- type and say nil when the client will not answer for it.
    function Unit.powerOf(u)
        return function(ptype)
            local tk = u.token
            if type(tk) ~= "string" or type(ptype) ~= "number" then return nil end
            return safeNum(UnitPower, tk, ptype)
        end
    end

    function Unit.powerPctOf(u)
        return function(ptype)
            local tk = u.token
            if type(tk) ~= "string" or type(ptype) ~= "number" then return nil end
            local cur = safeNum(UnitPower, tk, ptype)
            local max = safeNum(UnitPowerMax, tk, ptype)
            if not cur or not max or max <= 0 then return nil end
            return (cur / max) * 100
        end
    end
end

-- === SWING TIMING AND AUTO-ATTACK ======================================
do
    local AUTO_ATTACK = 6603
    local ATTACK_RETRY = 2      -- seconds between commands at one target

    -- When this unit last swung (hit or miss), from the combat log. nil when
    -- no swing has been seen, and nil when the log is not running -- because
    -- then there is no evidence, and "just swung" would be a fabrication.
    function Unit.swingAt(u)
        local CL = AA.ClassicCombatLog
        if not (CL and CL.IsRunning and CL:IsRunning()) then return nil end
        local g = Unit.guid(u)
        if type(g) ~= "string" then return nil end
        return Classic._swingAt[g]
    end
    Entry.SAFE.swingAt = true

    -- Main-hand swing time in seconds.
    function Unit.attackSpeed(u)
        local tk = u.token
        if type(tk) ~= "string" then return nil end
        return safeNum(UnitAttackSpeed, tk)
    end

    -- Seconds until the next swing is due, 0 when it is overdue. nil when
    -- either half is unknown: a caller guarding a cast on "is there room
    -- before my next swing" must choose what unknown means for itself.
    --
    -- The record can be up to LOG_MEMORY seconds old, so 0 means "a swing is
    -- due as far as the last one we saw says", NOT "this unit is swinging now".
    function Unit.swingRemains(u)
        local at, speed = u.swingAt, u.attackSpeed
        if not at or not speed or speed <= 0 then return nil end
        local left = speed - (GetTime() - at)
        if left < 0 then left = 0 end
        return left
    end

    -- Is the auto-attack toggle on? MEASURED [CBAPI-30.3]: IsCurrentSpell(6603)
    -- is true while auto-attacking in combat.
    function Classic.AutoAttacking()
        return Classic.tri(C_Spell and C_Spell.IsCurrentSpell, AUTO_ATTACK)
    end

    -- Turn auto-attack on, once. Three of the four bundle copies of this never
    -- asked whether the swing was already on, and StartAttack on a running
    -- swing is a wasted protected call every tick.
    --
    -- `unit` only keys the throttle (so a new target is not held back by the
    -- old one); the command itself always attacks the CURRENT target.
    function Classic.StartAttack(unit)
        local P = AA.Engine and AA.Engine.protected
        if not (P and type(P.StartAttack) == "function") then return false end
        -- Not while a retreat is running: see Classic.Fleeing.
        if Classic.Fleeing() then return false end
        do   -- never the beast being tamed (the command attacks the current target)
            local QE = AA.QuestEngine
            local hg = QE and QE.TameHoldGuid and QE.TameHoldGuid()
            local okG, cg = pcall(UnitGUID, "target")
            if hg and okG and cg == hg then return false end
        end
        -- The command attacks the CURRENT target whatever `unit` says, so the
        -- guards are on Classic.target: a live enemy, and not known to be out
        -- of melee (nil, "cannot tell", does not refuse). With no target a
        -- client that picks the nearest enemy would pull a mob.
        local tgt = Classic.target
        if tgt.exists ~= true or tgt.enemy ~= true or tgt.dead ~= false then
            return false
        end
        if tgt.meleeRange == false then return false end
        if Classic.AutoAttacking() == true then return false end
        local key = guidOf(unit or "target") or "?"
        local now = GetTime()
        if Classic._attackKey == key and Classic._attackAt
            and (now - Classic._attackAt) < ATTACK_RETRY then
            return false
        end
        if not pcall(P.StartAttack) then return false end
        Classic._attackKey, Classic._attackAt = key, now
        return true
    end
end

-- === THE TOTEM BAR AND WEAPON ENCHANTS =================================
--
-- MEASURED 2026-09-27 (recorded in the shaman bundle, which is where this
-- logic came from): GetTotemInfo returns SECRET numbers and can be refused
-- outright in combat. An implementation that reported "readable" and "0
-- seconds left" for a slot it could not read re-dropped every totem on every
-- tick. So unreadable is reported AS unreadable, per slot.
do
    Classic.UNKNOWN_REMAINS = 999
    local TOTEM_SLOTS = 4

    -- readable, have, name, spellId, remains
    function Classic.TotemInfo(slot)
        local fn = GetTotemInfo
        if type(fn) ~= "function" then return false end
        local have, name, id, remains, unreadable
        local ok = pcall(function()
            local h, n, startTime, duration, _, _, spellID = fn(slot)
            -- Tested inside the pcall, after laundering: see Classic.tri.
            h = clean(h)
            -- Only a real false is "no totem here". If the live client answers
            -- nil for an empty slot, this degrades to "unreadable", which makes
            -- a caller keep what it has; the opposite error re-drops a totem
            -- on every tick.
            if h == false then have, remains = false, 0 return end
            if h ~= true then unreadable = true return end
            have = true
            local nm = clean(n)
            if type(nm) == "string" then name = nm end
            id = num(spellID)
            local st, du = num(startTime), num(duration)
            -- A zero start or a zero/negative duration is no clock at all.
            if st and du and st > 0 and du > 0 then
                remains = (st + du) - GetTime()
                if remains < 0 then remains = 0 end
            else
                remains = Classic.UNKNOWN_REMAINS
            end
        end)
        if not ok or unreadable then return false end
        return true, have, name, id, remains
    end

    Classic._totemSlots = TOTEM_SLOTS

    -- Seconds left on a weapon enchant. 0 is a definite "none on that hand".
    local function enchantRemains(offhand)
        local fn = GetWeaponEnchantInfo
        if type(fn) ~= "function" then return nil end
        local secs
        pcall(function()
            local hasMH, mhExp, _, _, hasOH, ohExp = fn()
            local has, exp = hasMH, mhExp
            if offhand then has, exp = hasOH, ohExp end
            has = clean(has)
            -- Only a real false is "no enchant on that hand". If the live
            -- client answers nil, secs stays nil ("cannot tell"), which makes a
            -- caller keep what it has; the opposite error re-applies the
            -- enchant on every tick.
            if has == false then secs = 0 return end
            if has ~= true then return end
            local ms = num(exp)
            -- An enchant with no readable timer is still an enchant. Calling
            -- it 0 would re-apply it on every tick.
            if ms and ms > 0 then secs = ms / 1000
            else secs = Classic.UNKNOWN_REMAINS end
        end)
        return secs
    end

    function Unit.mainHandEnchantRemains(u)
        if rawget(u, "token") ~= "player" then return nil end
        return enchantRemains(false)
    end

    function Unit.offHandEnchantRemains(u)
        if rawget(u, "token") ~= "player" then return nil end
        return enchantRemains(true)
    end
end

-- === CAST TRAITS: THE CLIENT FOR A TOKEN, THE COMBAT LOG FOR A GUID ======
--
-- UnitCastingInfo answers only for a unit with a token, and most units in a
-- fight have none. For those, aa/classic/casts.lua (AA.ClassicCasts) has
-- learned the cast from the combat log, keyed by GUID.
--
--   * A unit WITH a token reads the client exactly as before.
--   * A unit WITHOUT one asks the log -- and only when the module exists and
--     the log is running. Otherwise every log-derived answer is nil: "cannot
--     tell" is never "not casting".
--   * With a running log and no record, "not casting" IS a real answer
--     (casting nil, castRemains 0, interruptible false).
--   * A cast of unknown length (a record with no dur) reads castRemains /
--     castTime / castPct as nil, not 0.
--   * The vendored entry's own casting fields are never read.
--
-- Inside a do-block so the helpers do not spend this chunk's local slots; the
-- token-less halves of the traits above are reached through Classic._cast.
do
    -- The same fallback the CC traits use: the module may sit on the engine
    -- table rather than on AA.
    local function castsModule()
        return AA.ClassicCasts or (AA.Engine and AA.Engine.ClassicCasts)
    end

    local function module()
        local M = castsModule()
        if type(M) ~= "table" then return nil end
        local CL = AA.ClassicCombatLog
        if not (CL and CL.IsRunning) then return nil end
        local ok, running = pcall(CL.IsRunning, CL)
        if not ok or not running then return nil end
        return M
    end

    -- ok=false means "cannot tell"; ok=true carries the module's own answer,
    -- which may itself be nil.
    local function ask(method, ...)
        local M = module()
        if not M or type(M[method]) ~= "function" then return false, nil end
        local ok, v = pcall(M[method], M, ...)
        if not ok then return false, nil end
        return true, v
    end

    -- ok, record. ok=true with a nil record is the log saying "not casting".
    local function current(g)
        if type(g) ~= "string" then return false, nil end
        local ok, rec = ask("Current", g)
        if not ok then return false, nil end
        if type(rec) ~= "table" then return true, nil end
        return true, rec
    end

    local function nameOf(id)
        local SD = AA.SpellData
        if SD and type(SD.Name) == "function" then
            local ok, n = pcall(SD.Name, id)
            if ok and type(n) == "string" then return n end
        end
        return "?"
    end

    local function now()
        return (GetTime and GetTime()) or 0
    end

    local function clamp(p)
        if p < 0 then return 0 end
        if p > 100 then return 100 end
        return p
    end

    -- The client's cast or channel: name, startMS, endMS, castID. All
    -- laundered; times and id are nil unless they are numbers.
    local function clientCast(tk)
        local ok, name, _t, _tex, s, e, _trade, r7, r8, r9 = pcall(UnitCastingInfo, tk)
        local id
        if ok and name ~= nil then
            id = num(r9)
        else
            ok, name, _t, _tex, s, e, _trade, r7, r8 = pcall(UnitChannelInfo, tk)
            if not ok or name == nil then return nil end
            id = num(r8)
        end
        return clean(name), num(s), num(e), id
    end

    local function logId(u)
        local ok, rec = current(guidOf(u))
        if ok and rec then return num(rec.id) end
        return nil
    end

    local function rowOf(id)
        if type(id) ~= "number" then return false, nil end
        -- The lists are static data: a token unit's row does not need the log
        -- to be running, only the module to exist.
        local M = castsModule()
        if type(M) ~= "table" or type(M.Row) ~= "function" then return false, nil end
        local ok, row, src = pcall(M.Row, M, id)
        if not ok then return false, nil end
        if type(row) ~= "table" then row = nil end
        return true, row, src
    end

    -- ok, listed. ok=false: cannot tell (no module, it threw, or the lists
    -- were unreadable).
    local function listedOf(id)
        if type(id) ~= "number" then return false, nil end
        local M = castsModule()
        if type(M) ~= "table" or type(M.Listed) ~= "function" then return false, nil end
        local ok, v = pcall(M.Listed, M, id)
        if not ok or type(v) ~= "boolean" then return false, nil end
        return true, v
    end

    local CAST = {}
    Classic._cast = CAST

    function CAST.name(u, wantChannel)
        local ok, rec = current(guidOf(u))
        if not ok or not rec then return nil end
        if (rec.channel == true) ~= wantChannel then return nil end
        return nameOf(rec.id)
    end

    function CAST.remains(u, wantChannel)
        local g = guidOf(u)
        local ok, rec = current(g)
        if not ok then return nil end
        if not rec then return 0 end
        if (rec.channel == true) ~= wantChannel then return 0 end
        local okR, left = ask("Remains", g)
        if not okR or type(left) ~= "number" then return nil end
        return left
    end

    function CAST.interruptible(u)
        local ok, rec = current(guidOf(u))
        if not ok then return nil end
        return rec ~= nil     -- unknown means yes
    end

    local function castID(u)
        local tk = u.token
        if type(tk) == "string" then
            local name, _, _, id = clientCast(tk)
            if name == nil then return nil end
            if id then return id end
        end
        return logId(u)
    end
    Unit.castID = castID

    function Unit.castTime(u)
        local tk = u.token
        if type(tk) == "string" then
            local name, s, e = clientCast(tk)
            if name == nil or not s or not e or e <= s then return nil end
            return (e - s) / 1000
        end
        local ok, rec = current(guidOf(u))
        if not ok or not rec then return nil end
        return num(rec.dur)
    end

    function Unit.castPct(u)
        local tk = u.token
        if type(tk) == "string" then
            local name, s, e = clientCast(tk)
            if name == nil or not s or not e or e <= s then return nil end
            return clamp((now() * 1000 - s) / (e - s) * 100)
        end
        local ok, rec = current(guidOf(u))
        if not ok or not rec then return nil end
        local dur, at = num(rec.dur), num(rec.at)
        if not dur or dur <= 0 or not at then return nil end
        return clamp((now() - at) / dur * 100)
    end

    function Unit.castType(u)
        local ok, row, src = rowOf(castID(u))
        if not ok or not row then return nil end
        if type(row.type) == "string" then return row.type end
        -- A row from the pve list is an NPC cast whatever fields it carries
        -- (real ones have instance / gen); a pvp row without a type is listed
        -- with the type unknown.
        if src == "pve" then return "npc" end
        return nil
    end

    function Unit.castSchool(u)
        local ok, row = rowOf(castID(u))
        if not ok or not row then return nil end
        if type(row.school) == "string" then return row.school end
        return nil
    end

    -- true: listed as kickable. false: casting something not listed. nil: not
    -- casting, or the id / the lists cannot be read.
    function Unit.kickable(u)
        local ok, listed = listedOf(castID(u))
        if not ok then return nil end
        return listed
    end

    -- A Spell object (recognised by RankIds) is every rank id, or its Id()
    -- when it has no chain. Returns list, isSpell.
    local function rankIds(want)
        if type(want) ~= "table" or type(want.RankIds) ~= "function" then return nil, false end
        local ok, ids = pcall(want.RankIds, want)
        if ok and type(ids) == "table" and #ids > 0 then return ids, true end
        local okI, id = pcall(want.Id, want)
        if okI and type(id) == "number" then return id, true end
        return nil, true
    end

    -- A FUNCTION trait: target.used(133, 5), target.used(spell).
    function Unit.used(u)
        return function(want, window)
            local g = guidOf(u)
            if type(g) ~= "string" then return nil end
            local ids, isSpell = rankIds(want)
            if isSpell then
                if not ids then return nil end
                want = ids
            end
            local ok, v = ask("Used", g, want, window)
            if not ok then return nil end
            return num(v)
        end
    end

    function Unit.cooldown(u)
        return function(want)
            local g = guidOf(u)
            if type(g) ~= "string" then return nil end
            local ids, isSpell = rankIds(want)
            if not isSpell then
                if type(want) ~= "number" then return nil end
                ids = { want }
            end
            if type(ids) == "number" then ids = { ids } end
            if not ids then return nil end
            local best
            for i = 1, #ids do
                local ok, v = ask("Cooldown", g, ids[i])
                v = ok and num(v) or nil
                if v and (not best or v > best) then best = v end
            end
            return best
        end
    end

    function Unit.lockRemains(u)
        local g = guidOf(u)
        if type(g) ~= "string" then return nil end
        local ok, v = ask("LockRemains", g)
        if not ok then return nil end
        return num(v)
    end

    function Unit.locked(u)
        local left = Unit.lockRemains(u)
        if left == nil then return nil end
        return left > 0
    end

    function Unit.lockedSchool(u)
        return function(mask)
            local g = guidOf(u)
            if type(g) ~= "string" then return nil end
            local ok, v = ask("LockRemains", g)
            v = ok and num(v) or nil
            if v == nil then return nil end
            if v <= 0 then return false end
            -- A live lockout: whether it covers the mask depends on the school
            -- the event recorded. No recorded school is "cannot tell".
            local okS, school = ask("LockSchool", g)
            school = okS and num(school) or nil
            if school == nil or type(mask) ~= "number" then return nil end
            local a, b, bitv = school % 128, mask % 128, 64
            while bitv >= 1 do
                local ina, inb = a >= bitv, b >= bitv
                if ina and inb then return true end
                if ina then a = a - bitv end
                if inb then b = b - bitv end
                bitv = bitv / 2
            end
            return false
        end
    end

    -- All of these resolve by GUID, so an entry-backed unit answers them
    -- itself; Entry.read would otherwise send them through a token or nil.
    local names = { "casting", "channeling", "castRemains", "channelRemains",
        "interruptible", "castID", "castTime", "castPct", "castType",
        "castSchool", "kickable", "used", "cooldown", "lockRemains", "locked",
        "lockedSchool" }
    for i = 1, #names do Entry.SAFE[names[i]] = true end
end

-- === INTERRUPT DECISIONS ================================================
--
-- Which cast to stop, and when. They read only the cast traits above, so they
-- work for a token unit (the client) and an entry unit (the combat log) alike.
-- UNKNOWN MEANS YES throughout: an interruptible flag or a remaining time the
-- client would not give never blocks an interrupt.
do
    local function decide(unit, opts)
        opts = type(opts) == "table" and opts or {}
        local u = Classic.UnitFor(unit)
        if not u then return false end
        local casting, channeling = u.casting, u.channeling
        local isCast = casting ~= nil and casting ~= false
        local isChannel = (not isCast) and channeling ~= nil and channeling ~= false
        if not isCast and not isChannel then return false end
        if u.interruptible == false then return false end

        if type(opts.types) == "table" then
            local ct = u.castType
            if ct == nil then
                if opts.unknown ~= true then return false end
            elseif not opts.types[ct] then
                return false
            end
        end

        if isChannel and opts.channels == false then return false end

        -- Only a cast is timed: a channel is already running and ends when it ends.
        if isCast and type(opts.at) == "number" then
            local left = u.castRemains
            if type(left) == "number" and left > opts.at then return false end
        end
        return true
    end

    function Classic.ShouldInterrupt(unit, opts)
        local ok, v = pcall(decide, unit, opts)
        return ok and v == true
    end

    local RANK = { heal = 1, cc = 2 }

    -- ok, rank, remaining for one candidate; any throw skips the candidate.
    local function assess(u, opts, ranged, range, playerGuid)
        local g = guidOf(u)
        if type(g) ~= "string" or g == playerGuid then return nil end
        local tk = Entry.castToken(u)
        if type(tk) ~= "string" or tk == "player" then return nil end   -- must be addressable
        if ranged then
            local d = u.distance
            if type(d) ~= "number" or d > range then return nil end
        end
        if not Classic.MayTarget(u) then return nil end
        if u.enemy ~= true or u.dead == true then return nil end
        if not Classic.ShouldInterrupt(u, opts) then return nil end
        local rem
        if u.channeling ~= nil and u.casting == nil then rem = u.channelRemains
        else rem = u.castRemains end
        if type(rem) ~= "number" then rem = math.huge end
        return RANK[u.castType] or 3, rem
    end

    function Classic.InterruptTarget(opts)
        opts = type(opts) == "table" and opts or {}
        local range = tonumber(opts.range) or 30
        local playerGuid = guidOf(Classic.player)
        local best, bestRank, bestRem
        local seen = {}

        local function consider(u, ranged)
            local ok, rank, rem = pcall(assess, u, opts, ranged, range, playerGuid)
            if not ok or not rank then return end
            if best == nil or rank < bestRank or (rank == bestRank and rem < bestRem) then
                best, bestRank, bestRem = u, rank, rem
            end
        end

        -- The target first, so it wins a full tie.
        local tgt = Classic.target
        if tgt then
            local g = guidOf(tgt)
            if type(g) == "string" then seen[g] = true end
            consider(tgt, false)
        end

        local ok, list = pcall(function() return Classic.enemies:List() end)
        if ok and type(list) == "table" then
            for i = 1, #list do
                local okW, u = pcall(Entry.wrap, list[i])
                if okW and type(u) == "table" then
                    local g = guidOf(u)
                    if type(g) ~= "string" or not seen[g] then
                        if type(g) == "string" then seen[g] = true end
                        consider(u, true)
                    end
                end
            end
        end
        return best
    end
end

-- === AURAS FROM ANY SOURCE: IMMUNITY, SNARES, BREAKABLE CC, DISPEL ========
--
-- aa/classic/auras.lua (AA.ClassicAuras) keeps every aura the combat log shows
-- on every GUID, whoever applied it; aa/data/classic_beta/spell_effects.lua
-- says which spells grant immunity or snare; spell_classification.lua says a
-- spell's mechanic and dispel type. These traits join them.
--
-- POSITIVE EVIDENCE ONLY. The store records auras SEEN to go on, so a trait
-- that finds none answers false ("none recorded"), which is NOT proof the unit
-- is free of it -- an aura applied out of log range was never shown to us.
-- nil is "no evidence to have": the module is missing, the log is not
-- running, the unit has no guid, the data is missing, or a module threw.
-- Nothing here touches buff() / debuff().
--
-- Inside a do-block so the helpers do not spend this chunk's local slots.
do
    Classic.DISPEL = { Magic = 1, Curse = 2, Disease = 3, Poison = 4, Frenzy = 9 }
    local DISPEL_NAME = {}
    for name, id in pairs(Classic.DISPEL) do DISPEL_NAME[id] = name end

    -- The mechanics that break on damage or are otherwise "breakable CC":
    -- charm, disorient, fear, sleep, incapacitate, polymorph, shackle, seduce,
    -- turn, horror, ... Stun (12) and root (7) are deliberately not here.
    local BCC = {}
    do
        -- 13 (frozen) is the mechanic of Freezing Trap 3355 on this client
        -- (cc.lua files it under the incap family); Ice Block shares it.
        local ids = { 1, 2, 5, 10, 13, 14, 17, 20, 22, 23, 24, 30 }
        for i = 1, #ids do BCC[ids[i]] = true end
    end
    local CC_FAMILIES = { "stun", "root", "silence", "incap", "disorient", "fear",
        "mc", "horror", "disarm", "cyclone" }
    local MAGIC_MASK, PHYSICAL_MASK = 126, 1
    local CC_MECHANICS = { 12, 7, 5, 14, 17, 1 }   -- stun root fear incapacitate polymorph charm

    local function engineOr(key)
        return AA[key] or (AA.Engine and AA.Engine[key])
    end

    local function running()
        local CL = AA.ClassicCombatLog
        if not (CL and CL.IsRunning) then return false end
        local ok, r = pcall(CL.IsRunning, CL)
        return ok and r and true or false
    end

    local function module()
        local A = engineOr("ClassicAuras")
        if type(A) ~= "table" or not running() then return nil end
        return A
    end

    -- The data table `key` of SpellEffects / SpellClassification, or nil when
    -- the module or that table is missing ("cannot tell", never "no").
    local function data(modKey, ...)
        local M = engineOr(modKey)
        if type(M) ~= "table" then return nil end
        local out, any = {}, false
        local keys = { ... }
        for i = 1, #keys do
            local t = M[keys[i]]
            if type(t) == "table" then out[keys[i]] = t any = true end
        end
        if not any then return nil end
        return out
    end

    -- Does `mask` contain every bit of `need`? Plain arithmetic: the masks are
    -- small integers and the test interpreter has no bit library.
    local function covers(mask, need)
        if type(mask) ~= "number" or type(need) ~= "number" or need <= 0 then return false end
        local bitv = 256
        while bitv >= 1 do
            local inMask, inNeed = mask >= bitv, need >= bitv
            if inNeed and not inMask then return false end
            if inMask then mask = mask - bitv end
            if inNeed then need = need - bitv end
            bitv = bitv / 2
        end
        return true
    end

    -- Calls fn(id, rec, remains) for every LIVE recorded aura on the unit.
    -- Liveness is asked of the module (Has), not assumed from Each. Returns
    -- false when there is no evidence to have; any throw makes it false too,
    -- so a half-finished scan is never mistaken for an answer.
    local function scan(u, fn)
        local A = module()
        if not A or type(A.Each) ~= "function" or type(A.Has) ~= "function"
            or type(A.Remains) ~= "function" then return false end
        local g = guidOf(u)
        if type(g) ~= "string" then return false end
        local ok = pcall(function()
            A:Each(g, function(id, rec)
                if type(id) ~= "number" or type(rec) ~= "table" then return end
                if A:Has(g, id) ~= true then return end
                local r = A:Remains(g, id)
                if type(r) ~= "number" then r = Classic.UNKNOWN_REMAINS end
                fn(id, rec, r)
            end)
        end)
        return ok
    end

    -- A single-aura question: ok=false for no evidence.
    local function askAura(u, method, id)
        if type(id) ~= "number" then return false end
        local A = module()
        if not A or type(A[method]) ~= "function" then return false end
        local g = guidOf(u)
        if type(g) ~= "string" then return false end
        local ok, v = pcall(A[method], A, g, id)
        if not ok then return false end
        return true, v
    end

    function Unit.hasAura(u)
        return function(id)
            local ok, v = askAura(u, "Has", id)
            if not ok or type(v) ~= "boolean" then return nil end
            return v
        end
    end

    function Unit.auraRemains(u)
        return function(id)
            local ok, v = askAura(u, "Remains", id)
            if not ok or type(v) ~= "number" then return nil end
            return v
        end
    end

    function Unit.auraSource(u)
        return function(id)
            local ok, v = askAura(u, "Source", id)
            if not ok or type(v) ~= "string" then return nil end
            return v
        end
    end

    -- Does any live aura carry an immunity to every bit of `need`?
    -- ok, covered, longest-remaining. ok=false: no evidence or no data.
    local function schoolImmunity(u, need)
        local SE = data("SpellEffects", "schoolImmunity", "damageImmunity")
        if not SE then return false end
        local found, best = false, 0
        local ok = scan(u, function(id, _rec, r)
            local m1 = SE.schoolImmunity and SE.schoolImmunity[id]
            local m2 = SE.damageImmunity and SE.damageImmunity[id]
            if covers(m1, need) or covers(m2, need) then
                found = true
                if r > best then best = r end
            end
        end)
        if not ok then return false end
        return true, found, best
    end

    local function immuneBool(mask)
        return function(u)
            local ok, found = schoolImmunity(u, mask)
            if not ok then return nil end
            return found
        end
    end
    local function immuneLeft(mask)
        return function(u)
            local ok, found, best = schoolImmunity(u, mask)
            if not ok then return nil end
            return found and best or 0
        end
    end

    Unit.immuneMagic = immuneBool(MAGIC_MASK)
    Unit.immunePhysical = immuneBool(PHYSICAL_MASK)
    Unit.magicImmunityRemains = immuneLeft(MAGIC_MASK)
    Unit.physicalImmunityRemains = immuneLeft(PHYSICAL_MASK)

    function Unit.immune(u)
        local m, p = Unit.immuneMagic(u), Unit.immunePhysical(u)
        if m == nil or p == nil then return nil end
        return m and p and true or false
    end

    function Unit.immuneSchool(u)
        return function(mask)
            if type(mask) ~= "number" or mask <= 0 then return nil end
            local ok, found = schoolImmunity(u, mask)
            if not ok then return nil end
            return found
        end
    end

    -- Does any live aura's mechanicImmunity list contain one of `wanted`?
    local function mechanicImmunity(u, wanted)
        local SE = data("SpellEffects", "mechanicImmunity")
        if not SE then return nil end
        local found = false
        local ok = scan(u, function(id)
            local list = SE.mechanicImmunity[id]
            if type(list) ~= "table" then return end
            for i = 1, #list do
                for j = 1, #wanted do
                    if list[i] == wanted[j] then found = true end
                end
            end
        end)
        if not ok then return nil end
        return found
    end

    function Unit.immuneMechanic(u)
        return function(m)
            if type(m) ~= "number" then return nil end
            return mechanicImmunity(u, { m })
        end
    end
    function Unit.immuneStun(u) return mechanicImmunity(u, { 12 }) end
    function Unit.immuneRoot(u) return mechanicImmunity(u, { 7 }) end
    function Unit.immuneFear(u) return mechanicImmunity(u, { 5 }) end
    function Unit.immuneSnare(u) return mechanicImmunity(u, { 11 }) end
    function Unit.immuneCC(u) return mechanicImmunity(u, CC_MECHANICS) end

    -- Snares: a live recorded aura the data lists as a snare.
    local function snareScan(u)
        local SE = data("SpellEffects", "snare")
        if not SE then return false end
        local found, best = false, 0
        local ok = scan(u, function(id, _rec, r)
            if SE.snare[id] == true then
                found = true
                if r > best then best = r end
            end
        end)
        if not ok then return false end
        return true, found, best
    end

    function Unit.snared(u)
        local ok, found = snareScan(u)
        if not ok then return nil end
        return found
    end
    Unit.slowed = Unit.snared

    function Unit.snareRemains(u)
        local ok, found, best = snareScan(u)
        if not ok then return nil end
        return found and best or 0
    end

    -- Breakable CC. The CC module says WHICH states are on the unit and the
    -- spell behind each; the data's mechanic for that spell says whether it
    -- breaks. A state whose source spell is unknown cannot be classified, so
    -- it makes the answer nil unless a classifiable breakable one was found.
    local function ccModule()
        local CC = engineOr("ClassicCC")
        if type(CC) ~= "table" or CC.subscribed ~= true or not running() then return nil end
        return CC
    end

    -- ok, isBcc|nil, longest remaining (nil when a breakable state has no
    -- sourced duration).
    local function bccScan(u)
        local CC = ccModule()
        local SC = engineOr("SpellClassification")
        if not CC or type(SC) ~= "table" or type(SC.mechanic) ~= "table" then return false end
        local g = guidOf(u)
        if type(g) ~= "string" then return false end
        local found, unknown, left, leftUnknown = false, false, 0, false
        local ok = pcall(function()
            for i = 1, #CC_FAMILIES do
                local fam = CC_FAMILIES[i]
                if CC:Is(g, fam) then
                    local spell = CC:SourceSpell(g, fam)
                    local mech = type(spell) == "number" and SC.mechanic[spell] or nil
                    if type(mech) ~= "number" then
                        unknown = true
                    elseif BCC[mech] then
                        found = true
                        local r = CC:Remains(g, fam)
                        if type(r) ~= "number" then leftUnknown = true
                        elseif r > left then left = r end
                    end
                end
            end
        end)
        if not ok then return false end
        if found then return true, true, (not leftUnknown) and left or nil end
        if unknown then return false end
        return true, false, 0
    end

    function Unit.bcc(u)
        local ok, is = bccScan(u)
        if not ok then return nil end
        return is
    end

    function Unit.bccRemains(u)
        local ok, is, left = bccScan(u)
        if not ok then return nil end
        if not is then return 0 end
        return left
    end

    -- Live recorded auras of one harmfulness whose dispel type name passes
    -- `want(name)`. Array of { id, remains, type }, or nil when none; ok=false
    -- for no evidence.
    local function dispelScan(u, harmful, want)
        local SC = engineOr("SpellClassification")
        if type(SC) ~= "table" or type(SC.dispel) ~= "table" then return false end
        local out = {}
        local ok = scan(u, function(id, rec, r)
            if rec.harmful ~= harmful then return end
            local name = DISPEL_NAME[SC.dispel[id]]
            if name and want(name) then
                out[#out + 1] = { id = id, remains = r, type = name }
            end
        end)
        if not ok then return false end
        return true, (#out > 0) and out or nil
    end

    local PLAYER_DISPELS = { Magic = true, Curse = true, Disease = true, Poison = true }

    function Unit.dispellable(u)
        return function(types)
            if types ~= nil and type(types) ~= "table" then return nil end
            local ok, list = dispelScan(u, true, function(name)
                if types == nil then return PLAYER_DISPELS[name] == true end
                return types[name] == true
            end)
            if not ok then return nil end
            return list
        end
    end

    function Unit.purgeable(u)
        local ok, list = dispelScan(u, false, function(name) return name == "Magic" end)
        if not ok then return nil end
        if not list then return nil end
        for i = 1, #list do list[i].type = nil end
        return list
    end

    -- Enraged: a live helpful aura of dispel type Frenzy, or mechanic 31.
    function Unit.enraged(u)
        local SC = engineOr("SpellClassification")
        if type(SC) ~= "table" or type(SC.dispel) ~= "table" then return nil end
        local found = false
        local ok = scan(u, function(id, rec)
            if rec.harmful ~= false then return end
            local mech = type(SC.mechanic) == "table" and SC.mechanic[id] or nil
            if SC.dispel[id] == Classic.DISPEL.Frenzy or mech == 31 then found = true end
        end)
        if not ok then return nil end
        return found
    end

    local names = { "hasAura", "auraRemains", "auraSource", "immuneMagic",
        "immunePhysical", "immune", "immuneSchool", "magicImmunityRemains",
        "physicalImmunityRemains", "immuneMechanic", "immuneStun", "immuneRoot",
        "immuneFear", "immuneSnare", "immuneCC", "snared", "slowed",
        "snareRemains", "bcc", "bccRemains", "dispellable", "purgeable",
        "enraged" }
    for i = 1, #names do Entry.SAFE[names[i]] = true end
end

function Classic.Unit(token)
    return setmetatable({ token = token }, Unit)
end

-- Weak on BOTH sides. A weak-keyed table whose value points back at its key
-- never collects in Lua 5.1, and a character that kills thousands of mobs
-- would keep every one of them. With weak values the wrapper lives exactly as
-- long as something is holding it.
Classic._entryCache = setmetatable({}, { __mode = "kv" })

-- Any of: a token, a Unit, or an object-manager entry -> a Unit. nil for
-- anything else, and for an entry whose guid no route can read (there is
-- nothing to key on).
function Classic.UnitFor(x)
    if type(x) == "string" then return Classic.Unit(x) end
    if type(x) ~= "table" then return nil end
    if getmetatable(x) == Unit then return x end
    local g = Entry.guidOf(x)
    if type(g) ~= "string" then return nil end
    local u = Classic._entryCache[x]
    -- An entry object reused for a different guid must not answer as the old one.
    if u and rawget(u, "guid") ~= g then u = nil end
    if not u then
        u = setmetatable({ entry = x, guid = g }, Unit)
        Classic._entryCache[x] = u
    end
    return u
end

Classic.player = Classic.Unit("player")
Classic.target = Classic.Unit("target")
Classic.pet    = Classic.Unit("pet")
Classic.focus  = Classic.Unit("focus")

-- === THE PARTY =========================================================
--
-- The bundles built this three different ways (token strings, pre-built
-- Units, raw UnitIsUnit compares) around one count idiom,
-- `tonumber(GetNumGroupMembers())` -- which answers nil for a secret and so
-- reads a full party as "solo". It was safe in a bundle only because that
-- environment pre-launders the name. Laundered here, for every caller.
Classic.party = {
    Classic.Unit("party1"), Classic.Unit("party2"),
    Classic.Unit("party3"), Classic.Unit("party4"),
}

-- Members in the group including the player; 0 when solo; nil when the client
-- will not say. Nothing here knows about raid tokens.
function Classic.GroupSize()
    return safeNum(GetNumGroupMembers)
end

-- The player, then the party members that exist by count. An unreadable size
-- gives just the player: inventing party members would aim heals at nothing.
function Classic.PartyUnits()
    local out = { Classic.player }
    local n = Classic.GroupSize() or 0
    local members = n - 1
    if members > 4 then members = 4 end
    for i = 1, members do out[#out + 1] = Classic.party[i] end
    return out
end

-- === SPELLS =============================================================
--
-- NAMED, NOT NUMBERED. On Classic an id is one RANK, and a character levelling
-- through the content out-ranks a hard-coded id within hours. A Spell created
-- by NAME re-resolves to the best rank the SPELLBOOK confirms -- not the best
-- the database predicts, which disagrees.
local Spell = {}
Spell.__index = Spell

local function resolveId(self)
    if self._fixedId then return self._fixedId end
    local CS = AA.ClassicSpells
    if not (CS and CS.Id) then return nil end
    local ok, id = pcall(CS.Id, CS, self.name)
    return ok and id or nil
end

function Spell:Id() return resolveId(self) end

-- === EVERY ID IN THIS SPELL'S RANK CHAIN, HIGHEST FIRST ==================
--
-- Id() answers the ONE rank this character would cast. That is the right answer
-- for casting and the WRONG one for asking "is this buff already up", because
-- the aura on the unit may be a DIFFERENT RANK -- most obviously one somebody
-- else cast.
--
-- The chain is static per class+name, so it is cached on the spell object.
function Spell:RankIds()
    if self._rankIds ~= nil then
        if self._rankIds == false then return nil end
        return self._rankIds
    end

    local ids, seen = {}, {}
    local CS = AA.ClassicSpells
    if CS and CS.Ranks then
        local ok, chain = pcall(CS.Ranks, CS, self.name)
        if ok and type(chain) == "table" then
            -- Highest rank first, matching Id()'s own walk order.
            for i = #chain, 1, -1 do
                local row = chain[i]
                local id = row and row[2]
                if type(id) == "number" and not seen[id] then
                    seen[id] = true
                    ids[#ids + 1] = id
                end
            end
        end
    end

    -- The resolved id always counts, even when the chain is unavailable -- a
    -- missing chain must degrade to today's single-id behaviour rather than to
    -- no check at all.
    local rid = resolveId(self)
    if type(rid) == "number" and not seen[rid] then ids[#ids + 1] = rid end

    if #ids == 0 then self._rankIds = false; return nil end
    self._rankIds = ids
    return ids
end

-- === IS THIS BUFF MISSING, COUNTING ANY RANK =============================
--
-- THE BUG THIS EXISTS FOR, reported 2026-09-27: a tester's mage span Arcane
-- Intellect for ever. Another mage had cast a HIGHER RANK on him. The rotation
-- checked `player.buff(spell:Id())` -- its OWN best rank's id -- which is not
-- the id of the aura actually present, so it read as missing. It cast, and the
-- server does not let a weaker rank replace a stronger one, so the aura never
-- changed and the check never passed. Removing the other mage's buff made it
-- work instantly, which is the tell.
--
-- Six classic rotations had their own copy of this narrow check (hunter, mage,
-- priest, rogue, warlock, warrior), so it lives here once.
--
-- UNKNOWN MEANS LEAVE IT ALONE, which anyFrom already gives us: it counts a rank
-- as present when remains() is nil (cannot tell) as well as when it is positive.
-- So "missing" means EVERY rank in the chain was positively confirmed absent.
-- The alternative -- treating an unreadable aura as missing -- re-casts on every
-- tick and is the failure this framework's own header warns about.
--
-- `extra` is an optional list of spells whose ranks ALSO satisfy this buff, for
-- the several cases where two different spells occupy one slot (Arcane
-- Brilliance over Arcane Intellect; Prayer of Fortitude over Fortitude).
-- Every id worth asking about: this spell's whole chain, plus any same-slot
-- spells the caller named. Built fresh so the cached chain is never appended to.
local function buffIdList(self, extra)
    local ids = self:RankIds()
    if not ids then return nil end
    local list = {}
    for i = 1, #ids do list[#list + 1] = ids[i] end
    if type(extra) == "table" then
        for i = 1, #extra do
            local other = extra[i]
            local oids = type(other) == "table" and other.RankIds and other:RankIds() or nil
            if oids then
                for j = 1, #oids do list[#list + 1] = oids[j] end
            elseif type(other) == "number" then
                list[#list + 1] = other
            end
        end
    end
    return list
end

-- The token to read auras from: "player" when no unit was given, the unit's own
-- token when it has one, and nil when a unit WAS given and cannot be addressed
-- (a list unit with no live token). Never "player" for a unit that is not.
-- (tools/test_classic_buff_ranks.lua and test_classic_hunter.lua lift this
-- function by name; the rawget fast path keeps it free of other upvalues for
-- the plain token units those tests use.)
local function tokenOf(u)
    if u == nil then return "player" end
    if type(u) == "string" then return u end
    if type(u) == "table" then
        local tk = rawget(u, "token")
        if type(tk) == "string" then return tk end
    end
    return Entry.castToken(u)
end

-- Which of this spell's ranks are present on `u` (a list), or nil for none.
-- Counts an unreadable aura as present, exactly as anyFrom does.
function Spell:BuffPresent(u, extra)
    local list = buffIdList(self, extra)
    if not list then return nil end
    local token = tokenOf(u)
    -- No token for a unit that WAS given: we cannot read its auras. The file's
    -- rule is that an unreadable aura counts as PRESENT, never as missing, so
    -- answer with every id and let BuffMissing be false.
    if not token then return list end
    local present = anyFrom(token, list)
    if present and #present > 0 then return present end
    return nil
end

function Spell:BuffMissing(u, extra)
    if not self:Known() then return false end
    if not self:RankIds() then return false end
    return self:BuffPresent(u, extra) == nil
end

-- Seconds left on whichever present rank has the MOST time, or nil when no rank
-- is present. nil is "nothing is up"; a caller wanting "up but unreadable" gets
-- 0, which is what remains() answers for a tracked aura with no timer -- the
-- same distinction the rogue's Slice and Dice refresh depends on.
function Spell:BuffRemains(u, extra)
    local present = self:BuffPresent(u, extra)
    if not present then return nil end
    local token, best = tokenOf(u), nil
    if not token then return 0 end   -- up, unreadable: the same 0 as a timerless aura
    for i = 1, #present do
        local r = remains(token, present[i])
        if type(r) == "number" and (best == nil or r > best) then best = r end
    end
    return best or 0
end

-- Known, asked of the client rather than inferred. This is the check the owner
-- pushed for: "learned spells are important ... they tell you what i can
-- actually cast and not".
function Spell:Known()
    local id = resolveId(self)
    if not id then return false end
    local CS = AA.ClassicSpells
    if CS and CS.Known then
        local ok, k = pcall(CS.Known, CS, id)
        if ok then return k and true or false end
    end
    return safe(IsSpellKnown, id) and true or false
end

function Spell:Usable()
    local id = resolveId(self)
    if not id then return false end
    if not C_Spell or not C_Spell.IsSpellUsable then return true end
    local ok, usable = pcall(C_Spell.IsSpellUsable, id)
    if not ok then return true end        -- unreadable: let the cast decide
    return usable and true or false
end

-- Seconds of cooldown left. LAUNDERED: C_Spell.GetSpellCooldown returns a
-- table of SECRET numbers and subtracting one throws.
function Spell:Cooldown()
    local id = resolveId(self)
    if not id or not C_Spell or not C_Spell.GetSpellCooldown then return 0 end
    local left = 0
    pcall(function()
        local info = C_Spell.GetSpellCooldown(id)
        if type(info) ~= "table" then return end
        local start = num(info.startTime)
        local dur = num(info.duration)
        if not start or not dur or dur <= 0 or start <= 0 then return end
        local r = (start + dur) - GetTime()
        if r > 0 then left = r end
    end)
    return left
end

function Spell:InRange(unit)
    local id = resolveId(self)
    if not id or not C_Spell or not C_Spell.IsSpellInRange then return true end
    local token = Entry.castToken(unit)
    if unit == nil then token = "target" end
    if not token then return true end            -- no way to ask: unknown
    local ok, r = pcall(C_Spell.IsSpellInRange, id, token)
    if not ok or r == nil then return true end   -- unknown: try it
    return r and true or false
end

-- Everything that must be true before a cast is worth attempting.
--
-- A LEARNED IMMUNITY COUNTS, and only a learned one: Immune() answers false
-- for "never seen it refuse", so an unknown target is still castable.
function Spell:Castable(unit)
    if not self:Known() then return false end
    if self:Cooldown() > 0 then return false end
    if not self:Usable() then return false end
    if unit and not self:InRange(unit) then return false end
    if unit and self:Immune(unit) then return false end
    return true
end

-- CASTING GOES THROUGH THE UNLOCKER. protected.CastSpellByID is the only path
-- that works from here; the plain global is refused under taint.
-- === AUTO FACING ========================================================
--
-- Owner: "Auto facing for rotations too" -- and earlier, about the scripts'
-- version: "this is because the char cant attack mobs behind it lol".
--
-- A spell cast at something behind you fails with "You are facing the wrong
-- way", which from the rotation's side looks exactly like the spell not
-- working: Cast returns, nothing happens, the priority list runs again next
-- tick and does the same thing forever.
--
-- THIS IS AN ACTION, NOT A SETTING. The scripts' auto-face had to hold and
-- release a persisted setting, because the owner was explicit: "i dont want
-- this setting accidently saved forever". Here nothing is stored at all -- the
-- character is turned for this cast and that is the whole of it.
--
-- Measured available on this client: ObjectFacing (read), SetPlayerFacing
-- (write), ObjectPosition. FaceDirection and ObjectIsFacing are ABSENT, so the
-- angle is computed here rather than asked for.
local FACE_TOLERANCE = 0.6   -- rad, ~34 deg either side; the cast cone is wider

-- Signed angle between where we are looking and where the unit is, in
-- [-pi, pi]. nil when either position cannot be read -- and nil must NOT be
-- treated as "facing wrong", or a unit the object manager has not catalogued
-- would make us spin on the spot.
--
-- ONE IMPLEMENTATION, SHARED WITH unit.facing() (facingOffsetToPos, up with
-- the resolution helpers). It used to compute the angle inline here, which
-- meant the cast path's idea of "facing" and the trait's could drift apart --
-- and a rotation whose facing() says yes while Cast() says no is unfixable
-- from the rotation's side. The two keep their own TOLERANCES on purpose:
-- FACE_TOLERANCE is tight because Cast is spending a GCD on the answer, while
-- unit.playerFacing reports the 180-degree cone the client actually enforces.
function Classic.FacingOffset(unit)
    if unit == nil then return 0 end
    -- Entry.castToken: a list unit has no token of its own and must not read
    -- as the player.
    if Entry.castToken(unit) == "player" then return 0 end
    local bx, by = posOf(unit)
    return facingOffsetToPos(Classic.player, bx, by)
end

function Classic.IsFacing(unit)
    local off = Classic.FacingOffset(unit)
    if off == nil then return true end   -- unreadable: assume fine, do not spin
    return math.abs(off) <= FACE_TOLERANCE
end

-- Turn to a unit. Prefers the engine's own Face on the object -- it knows the
-- unlocker's preferred path -- and falls back to SetPlayerFacing with a
-- computed angle.
-- === IS A RETREAT RUNNING? =============================================
--
-- aa/systems/fleeing.lua (Fleeing:QuestTick) runs the character away from a
-- fight it is losing, and for as long as it does NOTHING HERE MAY HIT OR TURN:
--
--   * a hit keeps the mob in combat with us -- owner, 2026-10-07: "if we hit a
--     target every 10 seconds we then keep that enemy in combat with us" -- and
--     the run only ends when combat drops;
--   * a turn is a turn away from the way out. The retreat drops the target,
--     and the client hands the attacker straight back (measured 2026-10-07
--     10:40:07 and every second of the 19:29 run: target=false, target=true).
--
-- So Face, StartAttack, AoECast and any Cast at something that is not the
-- player are refused while this is true. A cast ON OURSELVES is not: a heal or
-- a defensive is exactly what a retreat wants.
--
-- A throw is "not fleeing". This must never be the reason a rotation stops.
--
-- ALSO TRUE WHILE A PULL IS BEING WALKED BACK (aa/systems/pull_control.lua,
-- HoldFire): the quest engine has aggroed a mob at the edge of a camp and is
-- walking it to clear ground. That is not a retreat -- the target is kept and
-- it ends in a fight a few seconds later -- but for those seconds a cast or a
-- turn stops the walk and the fight happens inside the camp after all. A
-- separate state on purpose: the retreat's own rules do not apply to it.
-- Is the Rest system sitting and eating or drinking right now? A DEFINITE true only
-- (an unreadable answer is not "resting"): any spell cast stands the character up and
-- ends the Food / Drink buff, so a rotation must not cast out of combat meanwhile.
function Classic.Resting()
    local R = AA.Rest
    if not R then return false end
    if R.IsResting then
        local ok, v = pcall(R.IsResting, R)
        if ok and v == true then return true end
    end
    if R.MealOn then
        local ok, v = pcall(R.MealOn, R)
        if ok and v == true then return true end
    end
    return false
end

--- Rest's "start a rest below this mana %" (rest.mana_below), so a rotation's
--- out-of-combat spending can stay clear of it (issue #112: conjuring after a rest
--- sat the mage straight back down). nil when it cannot be read.
function Classic.RestManaBelow()
    local R = AA.Rest
    if not (R and R._cfg) then return nil end
    local ok, c = pcall(R._cfg)
    return ok and type(c) == "table" and tonumber(c.mana_below) or nil
end

-- THE TAME TARGET IS NEVER ATTACKED (QuestEngine._tameHold, by guid): true for the
-- unit the Taming Rod is being used on. Applies to the current target too.
function Classic.TameRefused(unit)
    local QE = AA.QuestEngine
    local tk = Entry.castToken(unit)
    if not tk or tk == "player" then return false end
    local g = QE and QE.TameHoldGuid and QE.TameHoldGuid()
    local ug = guidOf(unit)
    if g and ug == g then return true end
    -- a taming quest's beast anywhere (by creature id / name), while a tame is wanted
    if QE and QE._tameProtected and type(ug) == "string" then
        local okP, hit = pcall(QE._tameProtected, nil, ug, nil)
        if okP and hit then return true end
    end
    return false
end

-- === A FEIGN DEATH HOLD (2026-11-23, hunter levelling) ====================
--
-- Feign Death drops the hunter's combat flag while the mob lives on, beating on
-- the pet. Every system that reads "out of combat" as "fight won" would then
-- loot, rest, pull the next mob or StartAttack -- and any action stands the
-- hunter up. A rotation that feigns says so here: AA.Feign:Set(secs, why).
-- The hold EXPIRES by itself (at most MAX_SECS), so a rotation that stops
-- ticking leaves nothing behind; the rotation clears it as soon as it stands.
-- Readers: AA.Feign:Active() (looting, rest, defend, PvE targeting, no-pull,
-- the quest engine's tick) and Classic.Fleeing() below, which refuses casts at
-- other units, StartAttack and facing while it is set. Unset = no effect.
local Feign = (type(AA.Feign) == "table" and AA.Feign) or {}
Feign.MAX_SECS = 15
function Feign:Set(secs, why)
    local t = (GetTime and GetTime()) or 0
    local s = tonumber(secs) or 8
    if s < 1 then s = 1 end
    if s > Feign.MAX_SECS then s = Feign.MAX_SECS end
    self.at, self.untilT, self.why = t, t + s, tostring(why or "feign death")
    return true
end
function Feign:Active()
    local u = self.untilT
    if type(u) ~= "number" then return false end
    local t = (GetTime and GetTime()) or 0
    if t < u then return true end
    self.untilT, self.at, self.why = nil, nil, nil
    return false
end
function Feign:Clear(why)
    local was = self.untilT ~= nil
    self.untilT, self.at, self.why = nil, nil, nil
    return was
end
AA.Feign = Feign
Classic.Feign = Feign

function Classic.Fleeing()
    do
        local okF, fz = pcall(Feign.Active, Feign)
        if okF and fz then return true end
    end
    local F = AA.Fleeing
    if F and F.IsFleeing then
        local ok, fleeing = pcall(F.IsFleeing, F)
        if ok and fleeing then return true end
    end
    local P = AA.PullControl
    if P and P.IsHoldingFire then
        local ok, holding = pcall(P.IsHoldingFire, P)
        if ok and holding then return true end
    end
    return false
end

-- Ask the retreat to start (aa/systems/fleeing.lua, Fleeing:Force): for a
-- rotation that knows the fight is lost whatever the health says, e.g. right
-- after a defensive or an escape spell. Takes effect on the quest engine's next
-- tick in combat; false when there is no retreat system or one is running.
-- Spell:ThenFlee(reason) is the same thing fired by a cast of that spell.
function Classic.Flee(reason, secs)
    local F = AA.Fleeing
    if not (F and F.Force) then return false end
    local ok, taken = pcall(F.Force, F, reason, secs)
    return ok and taken == true
end

-- End a running retreat now (the character is handed back to the rotation).
function Classic.EndFlee(reason)
    local F = AA.Fleeing
    if not (F and F.EndRetreat) then return false end
    return pcall(F.EndRetreat, F, reason or "ended by the rotation")
end

function Classic.Face(unit)
    -- An unaddressed list unit has no token but still has a guid and a pointer.
    if unit == nil or Entry.castToken(unit) == "player" then return false end
    -- Not while a retreat is running: see Classic.Fleeing above. Every Classic
    -- rotation turns through this one function.
    if Classic.Fleeing() then return false end
    -- ONE FACING OWNER (aa/systems/face_owner.lua). This claim is what holds
    -- Steering's route turn off while we turn to cast -- without it the two
    -- swung the view back and forth every tick of a fight on the move. Refused
    -- while the player holds right-mouse, and while a walked route has its
    -- guaranteed turn window. Unloaded arbiter: behave as before.
    local FO = AA.FaceOwner
    if FO and FO.ClaimCombat then
        local okC, may = pcall(FO.ClaimCombat, FO)
        if okC and may == false then return false end
    end
    local done = false
    pcall(function()
        local them = objectFor(guidOf(unit))
        if them and type(them.Face) == "function" then
            them:Face()
            done = true
            return
        end
        local me = Object("player")
        local tp = pointerOf(unit) or (them and (them.pointer or them.object or them))
        if not (me and tp) then return end
        local okA, ax, ay = pcall(ObjectPosition, me)
        local okB, bx, by = pcall(ObjectPosition, tp)
        ax, ay, bx, by = num(ax), num(ay), num(bx), num(by)
        if not (okA and okB and ax and ay and bx and by) then return end
        local want = math.atan2(by - ay, bx - ax)
        -- Through Steering's rate limiter (eased sweep) rather than a raw
        -- one-frame snap; Cast retries every tick, so it converges.
        --
        -- NO DISTANCE, deliberately. With one, FaceAngle widens its deadzone
        -- for a close target (safety.near_deadzone, an owner slider), and a
        -- melee target 34-60 deg off would sit inside it: FaceAngle answers
        -- "already on it", Cast refuses on FACE_TOLERANCE, and the rotation
        -- never casts. Without one the deadzone is the tight default, which is
        -- well inside FACE_TOLERANCE.
        local S = AA.Steering
        if S and S.FaceAngle then
            local okF, took = pcall(S.FaceAngle, S, want)
            if okF and took then done = true; return end
        end
        local H = AA.Host
        if not (H and type(H.Unlock) == "function" and type(H.SetPlayerFacing) == "function") then
            if AA.Log then AA.Log:Debug("Classic", "SetPlayerFacing refused: no Host.Unlock / Host.SetPlayerFacing") end
            return
        end
        H.Unlock(H.SetPlayerFacing, want)
        done = true
    end)
    if done then Classic._lastFace = GetTime() end
    return done
end

-- Is this unit known to REFUSE this spell?
--
-- Learned from the combat log (aa/classic/immunity.lua) because immunity cannot
-- be read on this client -- every C_UnitAuras path is refused in combat. Keyed
-- on the spell NAME, since an id here is one rank and the record would other-
-- wise have to be re-learned at every rank of the same spell.
--
-- ONLY A POSITIVE RECORD BLOCKS. No record means "never seen it refuse", which
-- is not evidence of anything and must not become a refusal -- that would be the
-- nil-as-an-answer trap in the direction that silently disables the rotation.
function Spell:Immune(unit)
    local Imm = AA.ClassicImmunity or (AA.Engine and AA.Engine.ClassicImmunity)
    if not (Imm and Imm.IsImmune) then return false end
    if unit == nil then return false end
    if Entry.castToken(unit) == "player" then return false end
    local guid = guidOf(unit)
    if type(guid) ~= "string" then return false end
    local ok, immune = pcall(Imm.IsImmune, Imm, guid, self.name)
    return (ok and immune) and true or false
end

-- Is this spell the client's "current" one (queued, or a toggle that is on)?
-- nil when the spell has no castable rank or the client will not say.
function Spell:Current()
    local id = resolveId(self)
    if not id then return nil end
    return Classic.tri(C_Spell and C_Spell.IsCurrentSpell, id)
end

-- Is this auto-repeat (Shoot, Auto Shot) already going? Casting it again
-- while it is CANCELS it, which is why four bundles each guard on this. nil
-- is "cannot tell", and each of them treats that as "not repeating".
function Spell:AutoRepeating()
    local id = resolveId(self)
    if not id then return nil end
    return Classic.tri(C_Spell and C_Spell.IsAutoRepeatSpell, id)
end

-- === WHAT A SPELL COSTS, HOW LONG IT TAKES, WHAT SCHOOL IT IS ============
--
-- Every read is three-valued: nil is "cannot tell", never 0 or "ready".
-- Client values are laundered before any comparison and the whole read sits
-- in a pcall, so a refused or secret answer degrades to nil.
do
    -- cost, powerType. nil, nil: cannot tell. 0, nil: no row costs anything.
    function Spell:Cost()
        local id = resolveId(self)
        if not id then return nil end
        local fn = C_Spell and C_Spell.GetSpellPowerCost
        if type(fn) ~= "function" then return nil, nil end
        local gotList, cost, ptype, unreadable = false, nil, nil, false
        local ok = pcall(function()
            local list = clean(fn(id))
            if type(list) ~= "table" then return end
            gotList = true
            for i = 1, #list do
                local row = clean(list[i])
                local c = (type(row) == "table") and num(row.cost) or nil
                if c == nil then
                    unreadable = true
                elseif c > 0 then
                    cost, ptype = c, num(row.type)
                    return
                end
            end
        end)
        if not ok or not gotList then return nil, nil end
        if cost == nil then
            -- Free only when every row was READ and none cost anything.
            if unreadable then return nil, nil end
            return 0, nil
        end
        return cost, ptype
    end

    -- Can the player pay for it right now? nil when the cost or the bar cannot
    -- be read.
    function Spell:Affordable()
        local cost, ptype = self:Cost()
        if cost == nil then return nil end
        if cost == 0 then return true end
        local have
        if type(ptype) == "number" then
            have = Classic.player.powerOf(ptype)
        else
            have = safeNum(UnitPower, "player")
        end
        if type(have) ~= "number" then return nil end
        return have >= cost
    end

    -- Seconds; 0 is instant; nil unknown. The client first, the data after.
    function Spell:CastTime()
        local id = resolveId(self)
        if not id then return nil end
        local fn = C_Spell and C_Spell.GetSpellInfo
        if type(fn) == "function" then
            local ms
            pcall(function()
                local info = clean(fn(id))
                if type(info) == "table" then ms = num(info.castTime) end
            end)
            if ms then return ms / 1000 end
        end
        local SD = AA.SpellData
        if SD and type(SD.Get) == "function" then
            local ok, row = pcall(SD.Get, id)
            if ok and type(row) == "table" then
                if type(row.c) == "number" then return row.c end
                return 0
            end
        end
        return nil
    end

    -- The spell's own cooldown in seconds (0 for none), before haste or
    -- talents; nil when the client will not say.
    function Spell:BaseCooldown()
        local id = resolveId(self)
        if not id then return nil end
        local fn = GetSpellBaseCooldown
        if type(fn) ~= "function" then return nil end
        local ms
        pcall(function() ms = num(fn(id)) end)
        if ms == nil then return nil end
        return ms / 1000
    end

    -- The school mask from the client's own data, or nil.
    function Spell:School()
        local id = resolveId(self)
        if not id then return nil end
        local SD = AA.SpellData
        if not (SD and type(SD.Get) == "function") then return nil end
        local ok, row = pcall(SD.Get, id)
        if ok and type(row) == "table" and type(row.s) == "number" then return row.s end
        return nil
    end
end

-- Is one of this spell's totems on the bar? -> active, remains, readable.
--
-- `readable` false means at least one slot could not be read, so a false
-- `active` is NOT proof the totem is down. A caller must not re-drop on it.
-- Matched by rank id first. The name is the fallback ONLY when there was no id
-- to compare (the slot gave none, or the spell has no rank list): an id that
-- was compared against the rank list and did not match is FINAL, and a name
-- never overrides it. A plain find, not a pattern, because totem names carry
-- no ranks consistently across clients.
function Spell:TotemActive()
    if type(GetTotemInfo) ~= "function" then return false, 0, false end
    local ids = self:RankIds()
    local active, left, readable = false, 0, true
    for slot = 1, Classic._totemSlots do
        local ok, have, name, id, remains = Classic.TotemInfo(slot)
        if not ok then
            readable = false
        elseif have then
            local matched = false
            local compared = false
            if id and type(ids) == "table" then
                compared = true
                for i = 1, #ids do
                    if ids[i] == id then matched = true break end
                end
            end
            if not matched and not compared and type(name) == "string"
                and type(self.name) == "string"
                and string.find(name, self.name, 1, true) then
                matched = true
            end
            if matched then
                active = true
                if remains and remains > left then left = remains end
            end
        end
    end
    return active, left, readable
end

-- === ROTATION DEBUG: SAY WHAT YOU ARE DOING ============================
--
-- Owner, 2026-10-02, after a tester turned debugging on and saw nothing:
-- "rotation stuff like this should go through debugging prints in chat so we
-- can identify issues... what auras we have, what we are trying to cast, when.
-- why." Nothing in any Classic rotation said anything at all.
--
-- ONE SWITCH, Settings > Combat > "Rotation debug" (combat.rotation_debug),
-- read at CALL time so it takes effect without a reload:
--
--   ON   -> AA.Log:Info, which reaches the player's chat.
--   OFF  -> AA.Log:Debug, which reaches only the log file and the in-game
--           viewer, so a report can still be read after the fact.
--
-- `key` + `every` throttle a line that would otherwise repeat on every tick:
-- the same key is reported at most once per `every` seconds.
--
-- Spell:Cast reports every cast it issues through this, so every Classic
-- bundle gets the "what did it cast, at what" trail for free; a bundle calls
-- Classic.Trace itself for the WHY.
local traceLast = {}

function Classic.DebugOn()
    local on = false
    pcall(function()
        on = AA.Config:Get("combat.rotation_debug", false) and true or false
    end)
    return on
end

function Classic.Trace(key, every, fmt, ...)
    local L = AA.Log
    if not (L and L.Info and L.Debug) then return end
    local now = (GetTime and GetTime()) or 0
    local last = traceLast[key]
    if last and (now - last) < (every or 0) then return end
    traceLast[key] = now
    local on = Classic.DebugOn()
    pcall(function(...)
        if on then L:Info("Rotation", fmt, ...) else L:Debug("Rotation", fmt, ...) end
    end, ...)
end

-- A channel? Opt { channel = true }, or learned from the client's own
-- UNIT_SPELLCAST_CHANNEL_START for this id. Unknown is "not known to be".
function Spell:IsChannel()
    if self.opts.channel == true then return true end
    local id = resolveId(self)
    return id ~= nil and Classic._channelIds[id] == true
end

-- === A CAST IN FLIGHT IS NEVER CANCELLED BY THE BOT =====================
--
-- Owner, 1.26.x: "rogue poisons and hunter pet revive are being cast, but just
-- as they are about to complete they are cancelled? can we ensure that all
-- channeled / stand still cast spells are COMPLETED before we do anything else?"
--
-- ONE predicate for every system that moves, jumps, interacts or stops a cast:
-- true while the player has ANY cast or channel up -- a rotation spell, an ITEM
-- use (a poison on a weapon reads in UnitCastingInfo like any spell), Revive
-- Pet, a channel. Bounded, so a cast flag that never clears cannot freeze the
-- character (issue 40):
--
--   * end time readable  -> held until that end (+CAST_GRACE for the server to
--     land it), never past it;
--   * end time unreadable -> held at most CAST_HOLD_MAX s from when THIS cast
--     was first seen (>= the longest cast the bot starts: Revive Pet is 10 s).
--
-- THE HOLE IT CLOSES (1.26.0): Steering kept its own "first seen" stamp and only
-- cleared it on a tick that read NOT casting. A cast that ended while Steering
-- was stopped or blocked for another reason (the rogue's movement lock returns
-- "movementLocked" before the cast was ever asked) left the stamp behind, so
-- the NEXT cast read as already 12 s old and was not held at all -- the walk
-- resumed the moment the poison's 3 s lock lapsed, ~0.4 s before the cast
-- landed. Here the stamp belongs to the cast itself (its start time, or its
-- name when that does not read): a new cast is a new stamp.
--
-- An unreadable cast state is NOT casting (a nil is a question; never freeze).
-- (A do-block, so its locals do not spend this chunk's slots.)
do
local CAST_HOLD_MAX, CAST_GRACE, CAST_HOLD_CEIL = 15, 0.3, 60
Classic.CAST_HOLD_MAX, Classic.CAST_GRACE = CAST_HOLD_MAX, CAST_GRACE
local castHold = { key = nil, since = nil }

-- kind ("cast" | "channel"), name, startS, endS -- or nil when no cast or
-- channel reads. Times are seconds (GetTime clock), nil when they do not read.
local function readCast(kind, fn)
    if type(fn) ~= "function" then return nil end
    local ok, name, _t, _tex, s, e = pcall(fn, "player")
    if not ok then return nil end
    local okN, n = pcall(clean, name)
    if not okN or n == nil or n == false or n == "" then return nil end
    local okS, sv = pcall(num, s)
    local okE, ev = pcall(num, e)
    sv = okS and sv or nil
    ev = okE and ev or nil
    return kind, n, sv and sv / 1000 or nil, ev and ev / 1000 or nil
end

function Classic.PlayerCast()
    local kind, n, s, e = readCast("cast", UnitCastingInfo)
    if kind then return kind, n, s, e end
    return readCast("channel", UnitChannelInfo)
end

function Classic.CastInFlight()
    local okR, kind, name, s, e = pcall(Classic.PlayerCast)
    if not okR or not kind then castHold.key, castHold.since = nil, nil; return false end
    local t = (GetTime and GetTime()) or 0
    local key = kind .. ":" .. tostring(name) .. ":" .. tostring(s)
    if castHold.key ~= key then castHold.key, castHold.since = key, t end
    if e then
        if t >= e + CAST_GRACE then return false end
        -- A readable end is the bound, but never a runaway one: a cast cannot
        -- be held longer than its own length (or CAST_HOLD_MAX) from first seen.
        local len = (s and e > s) and (e - s) or 0
        -- ...and an end time that reads absurd (a minute and more) is not a
        -- cast the bot started: nothing it casts is longer than a fishing line.
        local cap = math.min(math.max(CAST_HOLD_MAX, len + CAST_GRACE), CAST_HOLD_CEIL)
        return (t - castHold.since) <= cap
    end
    return (t - castHold.since) <= CAST_HOLD_MAX
end

-- Kept for the 1.26.0 callers: the same bounded answer.
Classic.HardCastInFlight = Classic.CastInFlight
AA.HardCastInFlight = Classic.CastInFlight
AA.CastInFlight = Classic.CastInFlight

-- THE GATE every mover asks: "may I move / jump / interact / stop a cast?"
-- true = no, a cast is in flight. Classic flavours only (retail unchanged:
-- false there, and false on an unknown flavour). Never throws.
function AA.CastHold()
    local classic = false
    pcall(function() classic = AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
    if not classic then return false end
    local ok, on = pcall(Classic.CastInFlight)
    return ok and on == true
end
end

-- === COMBAT TRACE GLUE (aa/classic/combat_trace.lua) ===================
--
-- Why a spell was NOT cast, as one short string, or nil (say nothing). Only
-- called from CT:Refusal: at most once per spell per 2 s, in combat, with the
-- trace on. Every read is a question -- an unreadable one names nothing.
function Spell:WhyNot(unit)
    local parts = {}
    pcall(function()
        if not self:Known() then return end            -- not learned yet: not news
        local cost, ptype = self:Cost()
        if type(cost) == "number" and cost > 0 then
            local have
            if type(ptype) == "number" then have = Classic.player.powerOf(ptype)
            else have = safeNum(UnitPower, "player") end
            if type(have) == "number" and have < cost then
                local CT = AA.CombatTrace
                parts[#parts + 1] = string.format("not enough %s: have %d need %d",
                    CT and CT.powerLabel(ptype) or "power", have, cost)
            end
        end
        local cd = self:Cooldown()
        if type(cd) == "number" and cd > 0 then
            parts[#parts + 1] = string.format("on cooldown %.1fs", cd)
        end
        if self:Usable() == false then parts[#parts + 1] = "not usable (client)" end
        if unit ~= nil then
            local okE, exists = pcall(function() return unit.exists end)
            if not okE then parts[#parts + 1] = "target unreadable"
            else
                local okD, dead = pcall(function() return unit.dead end)
                if okD and dead == true then
                    parts[#parts + 1] = "target dead"
                elseif okD and exists == false then
                    parts[#parts + 1] = "target gone"
                end
            end
            if not self:InRange(unit) then
                local okR, d = pcall(function() return unit.distance end)
                parts[#parts + 1] = (okR and type(d) == "number" and d < 999)
                    and string.format("out of range (%d yd)", math.floor(d + 0.5))
                    or "out of range (? yd)"
            end
        end
    end)
    if #parts == 0 then return nil end
    return table.concat(parts, "; ")
end

function Classic.TraceBegin(token)
    local CT = AA.CombatTrace
    if not CT then return nil end
    local ok, pre = pcall(CT.Begin, CT, token)
    return ok and pre or nil
end

function Classic.TraceRefusal(spell, unit, fixed)
    local CT = AA.CombatTrace
    if not CT then return end
    pcall(CT.Refusal, CT, spell.name, resolveId(spell), spell, unit, fixed)
end

-- The rule that chose this cast: the reason the caller passed, else the
-- callback label running, else "-". The call site is the actor line that
-- called Cast: from inside the pcall'd function below, level 1 is that
-- function, 2 pcall, 3 TraceIssued, 4 Spell:Cast, 5 the caller of Cast.
function Classic.TraceIssued(spell, id, reason, pre)
    local CT = AA.CombatTrace
    if not CT then return end
    pcall(function()
        local why = reason
        if type(why) ~= "string" or why == "" then
            local c = Classic._cbCur
            if c and Classic._cbSpell == spell then why = "cb:" .. tostring(c.label or "default")
            else why = "-" end
        end
        local site
        local dbg = debug
        if dbg and dbg.getinfo then
            local info = dbg.getinfo(5, "Sl")
            if info then site = CT.site(info.short_src or info.source, info.currentline) end
        end
        CT:Issued({ name = spell.name, id = id, reason = why, site = site }, pre)
    end)
end

pcall(function()
    if AA.CombatTrace and AA.CombatTrace.Bind then
        AA.CombatTrace:Bind({
            safeNum = safeNum, safe = safe,
            why = function(spell, unit) return spell:WhyNot(unit) end,
            inCombat = function() return Classic.player.combat == true end,
        })
    end
end)

-- reason (optional string): why the rotation chose this cast, for the combat
-- trace ("rage dump", "execute phase"). Absent -> the callback label + call site.
function Spell:Cast(unit, reason)
    local refused
    unit, refused = Entry.admit(self, unit)
    if refused then return false end
    -- Nothing is cast AT anything while a retreat is running (Classic.Fleeing).
    -- Refused like any other "not now": the priority list carries on to the
    -- next branch, so a self-heal further down still gets its turn.
    if Entry.castToken(unit) ~= "player" and Classic.Fleeing() then return false end
    -- Stunned / feared / charmed: nothing is pressed (see LOSS OF CONTROL above).
    if Classic.CcHeld(self) then
        Classic.Trace("cchold:" .. tostring(self.name), 2,
            "%s not cast: the character is stunned or otherwise out of control", tostring(self.name))
        return false
    end
    if Classic.TameRefused(unit) then return false end
    -- Never retarget onto a mob the bot must not target (a tap-denied one). The
    -- current target is exempt, by guid, so casting at it behaves as before.
    -- Line of sight (client-reported) and the enemy-pet rule apply to the current
    -- target too, so they sit outside the "current target is exempt" block below.
    do
        local tk = Entry.castToken(unit)
        if tk ~= "player" then
            if Classic.LosBlocked(unit) then
                Classic.Trace("los:" .. tostring(self.name), 1,
                    "%s not cast: %s is out of line of sight", tostring(self.name), tostring(tk))
                return false
            end
            if Classic.TagLostBlocked(unit) then
                Classic.Trace("taglost:" .. tostring(self.name), 1,
                    "%s not cast: %s was tagged by someone else", tostring(self.name), tostring(tk))
                return false
            end
            if Classic.EnemyPetRefused(unit, tk) then
                Classic.Trace("enemypet:" .. tostring(self.name), 1,
                    "%s not cast: %s is an enemy player's pet", tostring(self.name), tostring(tk))
                return false
            end
        end
    end
    do
        local tk = Entry.castToken(unit)
        if tk and tk ~= "player" and tk ~= "target" then
            local g, tg = guidOf(unit), safe(UnitGUID, "target")
            if not (type(g) == "string" and g == tg) and not Classic.MayTarget(tk) then
                Classic.Trace("maytarget:" .. tostring(self.name), 1,
                    "%s not cast: %s may not be targeted", tostring(self.name), tostring(tk))
                return false
            end
        end
    end
    if not self:Castable(unit) then
        Classic.TraceRefusal(self, unit)
        return false
    end
    -- REFUSING HERE MAKES THE PRIORITY LIST CONTINUE, which is the entire point.
    -- Returning false lets the caller fall through to the next branch, so an
    -- immune target costs one comparison instead of stalling every spell below
    -- it for the whole fight.
    if self:Immune(unit) then return false end
    local id = resolveId(self)
    local P = AA.Engine and AA.Engine.protected
    if not (P and (P.CastSpellByID or P.CastSpellByName)) then return false end

    -- NEVER CAST OVER A CAST IN FLIGHT. Re-issuing mid-cast is what made the
    -- Warlock cast Immolate twice back to back.
    if Classic.player.casting or Classic.player.channeling then return false end

    -- WHEN CASTING, DON'T MOVE (owner, 2026-11-07, a warlock walking to the
    -- questing area: "it tries to create a healthstone and spams error codes
    -- cause the char needs to stand still for it but it kept moving"). A spell with
    -- a cast time fails while the character is moving, and the priority list tried
    -- it again every tick. So a hard cast is refused while we move -- the list
    -- carries on, nothing is issued, no error. Only a DEFINITE "moving" and a
    -- DEFINITE cast time refuse ('a nil is a question'). { whileMoving = true } on
    -- the Spell opts opts a spell out. Instant spells (cast time 0) are untouched.
    -- ...AND WHEN EATING, DON'T CAST (issue 41, tester: the paladin sat, ate, then stood
    -- up again). The paladin's out-of-combat Holy Light top-up cast right over the
    -- meal: a cast stands the character up and breaks the Food / Drink aura, and Rest
    -- then waits 15 s before another item. Out of combat only; { whileResting = true }
    -- on the Spell opts opts a spell out (nothing needs it today).
    if self.opts.whileResting ~= true and not Classic.player.combat and Classic.Resting() then
        Classic.Trace("restcast:" .. tostring(self.name), 5,
            "%s not cast: Rest is sitting and eating", tostring(self.name))
        return false
    end

    if self.opts.whileMoving ~= true and Classic.player.moving == true then
        local ct = self:CastTime()
        if (type(ct) == "number" and ct > 0) or self:IsChannel() then
            Classic.Trace("castmove:" .. tostring(self.name), 5,
                "%s not cast: it has a cast time and the character is moving", tostring(self.name))
            return false
        end
    end

    local token = Entry.castToken(unit)

    -- A buff the camp makes exclusive and the server has already refused: leave it
    -- (see CAMP BENEFITS above). Self-casts only -- a blessing aimed at somebody
    -- else is their slot, not ours.
    local selfCast = (token == nil or token == "player")
    if selfCast and Classic.CampBlocked(self.name, true, GetTime()) then
        Classic.Trace("campheld:" .. tostring(self.name), 5,
            "%s not cast: Camp Benefits is on, its perk is exclusive with this, and it "
            .. "was already refused", tostring(self.name))
        return false
    end

    -- THE CLIENT SAID "NOT IN FRONT" SINCE OUR LAST CAST (#115, 2026-11-29). Our own angle reads
    -- facing, the server's does not (a stationary turn it never heard about), so re-pressing the
    -- same cast every second fails every second. Once per refusal: push the facing to the server
    -- and skip this tick; the next tick casts.
    if token and token ~= "player" and self.opts.face ~= false then
        local ra, lc = Classic._facingRefusedAt, Classic._lastCast
        if ra ~= Classic._facingSyncedFor and (GetTime() - ra) < 1.0 and lc and ra >= (lc.at or 0) then
            Classic._facingSyncedFor = ra
            Classic.TraceRefusal(self, unit, "client refused on facing (syncing)")
            if AA.SyncMovement then pcall(AA.SyncMovement, true) end
            return false
        end
    end

    -- FACE IT FIRST, and skip the cast this tick.
    --
    -- Turning is not instant, so casting in the same tick we turn would fire
    -- while still side-on and fail. Returning false lets the priority list try
    -- again next tick, by which point we are facing -- a tick is ~0.1s, which
    -- is far cheaper than a failed cast plus a wasted GCD.
    --
    -- Opt out per spell with { face = false } for anything that genuinely does
    -- not care where you are pointed.
    if token and token ~= "player" and self.opts.face ~= false then
        if not Classic.IsFacing(unit) then
            Classic.TraceRefusal(self, unit, "not facing target (turning)")
            -- CLASSIC.SHOULDFACE -- an opt-in seam so a bundle can stop the
            -- rotation turning the player's character (owner, 2026-09-22: "can
            -- we also only use auto face when i am being attacked").
            --
            -- DEFAULT IS UNCHANGED BEHAVIOUR. The slot is nil unless a bundle
            -- installs it, so every other Classic rotation keeps facing exactly
            -- as before. This is deliberately not a setting read in here: the
            -- framework has no settings table and should not grow one.
            --
            -- ONLY AN EXPLICIT `false` SUPPRESSES THE TURN. A gate that errors,
            -- or that answers nil because it could not tell, falls through to
            -- facing -- the old behaviour. Refusing to turn on "cannot tell"
            -- would stall the whole rotation silently, which is the worst of the
            -- available failures: the bot looks switched off and nothing says
            -- why.
            --
            -- The cast is skipped either way. Not facing means the cast would
            -- fail with "You are facing the wrong way", so returning false is
            -- right whether we turned or chose not to.
            local gate = Classic.ShouldFace
            if type(gate) == "function" then
                local ok, allowed = pcall(gate, token)
                if (not ok) or allowed ~= false then Classic.Face(unit) end
            else
                Classic.Face(unit)
            end
            return false
        end
    end

    -- The "before" picture for the combat trace: nil (and free) when it is off.
    local tracePre = Classic.TraceBegin(token)

    local ok = false
    pcall(function()
        if token and token ~= "player" and P.TargetUnit and not UnitIsUnit(token, "target") then
            -- Only retarget when we genuinely must; stealing the player's
            -- target is rude and breaks anything else that set it.
            P.TargetUnit(token)
        end
        if P.CastSpellByID then P.CastSpellByID(id)
        else P.CastSpellByName(self.name) end
        ok = true
    end)
    if ok then
        local aimed = token and token ~= "player"
        Classic.CampNoteCast(self.name, not aimed, GetTime())
        Classic._lastCast = { id = id, at = GetTime(), name = self.name,
            guid = aimed and (guidOf(unit) or safe(UnitGUID, token)) or nil,
            targetName = aimed and safe(UnitName, token) or nil }
        -- Spell:AfterCast hooks, run once the cast is issued (not accepted).
        local after = self._after
        if after then
            for i = 1, #after do pcall(after[i], self, unit) end
        end
        -- ISSUED, not accepted: the server may still refuse it. "aimed at" is
        -- the unit the rotation asked for; "selected" is what the client had
        -- targeted at that moment -- and for a helpful spell aimed at "player",
        -- a friendly selected is where it really went.
        Classic.Trace("cast:" .. tostring(self.name), 1,
            "cast %s (id %s) aimed at %s -- selected: %s",
            tostring(self.name), tostring(id), tostring(token or "nothing"),
            tostring(safe(UnitName, "target") or "nothing"))
        if tracePre then Classic.TraceIssued(self, id, reason, tracePre) end
        -- LEARN A GCD PROBE. A spell with no cooldown of its own reports the
        -- global cooldown and nothing else, so the first such spell we cast
        -- becomes the thing Unit.gcdRemains reads. See that trait for why this
        -- is the only route available on this client -- and that it is
        -- unverified.
        if not Classic._gcdProbe and id then
            local base = safeNum(GetSpellBaseCooldown, id)
            if base == 0 then Classic._gcdProbe = id end
        end
    end
    return ok
end

-- Run fn(spell, unit) every time this spell's cast is issued:
--     S.Vanish:AfterCast(function() ... end)
-- Returns the spell, so it chains. A hook that errors is skipped.
function Spell:AfterCast(fn)
    if type(fn) ~= "function" then return self end
    self._after = self._after or {}
    self._after[#self._after + 1] = fn
    return self
end

-- Ask for a retreat as soon as this spell is cast (Classic.Flee):
--     S.Vanish:ThenFlee("vanished")
function Spell:ThenFlee(reason)
    local name = self.name
    return self:AfterCast(function() Classic.Flee(reason or name) end)
end

function Spell:LastCastAt()
    local lc = Classic._lastCast
    if lc and lc.name == self.name then return lc.at end
    return nil
end

-- === GROUND-TARGETED CASTS =============================================
--
-- CastSpellByID then ClickPosition(x, y, z). ClickPosition is a confirmed
-- function global on this client (checked against the API capture, not
-- assumed), and it is the only ground-cast primitive available -- the
-- protected surface exposes CastSpellByID, CastSpellByName, TargetUnit,
-- ClearTarget, Click, SpellStopCasting and SpellStopTargeting, and nothing
-- that places a reticle.
--
-- REFUSES RATHER THAN GUESSES when the position cannot be read: a ground cast
-- aimed at a position we invented lands somewhere arbitrary and is worse than
-- not casting at all.
function Spell:AoECast(unit)
    local refused
    unit, refused = Entry.admit(self, unit)
    if refused then return false end
    -- A ground effect hits what stands in it: not during a retreat.
    if Classic.Fleeing() then return false end
    if not self:Castable(unit) then return false end
    if not (AA.Host and type(AA.Host.ClickPosition) == "function") then return false end
    if Classic.player.casting or Classic.player.channeling then return false end

    local at = unit or Classic.target
    if type(at) ~= "table" or not at.token then return false end
    local x, y, z = unitPosition(at)
    if not (x and y and z) then return false end

    local id = resolveId(self)
    local P = AA.Engine and AA.Engine.protected
    if not (P and P.CastSpellByID) or not id then return false end

    local ok = false
    pcall(function()
        local H = AA.Host
        if not (H and type(H.Unlock) == "function" and type(H.ClickPosition) == "function") then
            if AA.Log then AA.Log:Debug("Classic", "ClickPosition refused: no Host.Unlock / Host.ClickPosition") end
            return
        end
        P.CastSpellByID(id)
        H.Unlock(H.ClickPosition, x, y, z)
        ok = true
    end)
    if ok then
        Classic._lastCast = { id = id, at = GetTime(), name = self.name }
    end
    return ok
end

-- === CALLBACKS =========================================================
--
-- Awful's priority mechanism: a spell carries callbacks, optionally LABELLED,
-- and the actor runs them in DEFINITION ORDER. A callback receives the spell
-- and returns true to mean "I cast something, stop here".
--
--     shadowBolt:Callback(function(spell) return spell:Cast(target) end)
--     shadowBolt:Callback("burst", function(spell) ... end)
--
-- Definition order is global across spells, not per spell, which is what makes
-- it a priority list rather than a set: the first spell given a callback is the
-- first considered. Registration order is captured once per spell, on its first
-- callback, so adding a second callback to an early spell does not demote it.
function Spell:Callback(labelOrFn, maybeFn)
    local label, fn
    if type(labelOrFn) == "function" then
        label, fn = nil, labelOrFn
    else
        label, fn = labelOrFn, maybeFn
    end
    if type(fn) ~= "function" then return self end

    if not self._callbacks then
        self._callbacks = {}
        Classic._cbOrder[#Classic._cbOrder + 1] = self
    end
    self._callbacks[#self._callbacks + 1] = { label = label, fn = fn }
    return self
end

-- Run this spell's callbacks for `label` (nil = the unlabelled ones).
-- Returns true as soon as one reports it acted.
--
-- EACH CALLBACK IS PCALL'D. Rotation code is user-editable; one bad line must
-- not stop every later priority from ever being considered.
function Spell:RunCallbacks(label)
    local cbs = self._callbacks
    if not cbs then return false end
    for i = 1, #cbs do
        local c = cbs[i]
        if c.label == label then
            -- Which rule is running, for the combat trace (combat_trace.lua).
            Classic._cbCur, Classic._cbSpell = c, self
            local ok, acted = pcall(c.fn, self)
            Classic._cbCur, Classic._cbSpell = nil, nil
            if ok and acted then return true end
            if not ok and not Classic._cbErr[c] then
                Classic._cbErr[c] = true
                if AA.Log then
                    AA.Log:Error("ClassicRot", "%s callback error (once): %s",
                        tostring(self.name), tostring(acted):sub(1, 140))
                end
            end
        end
    end
    return false
end

-- Spell("Shadow Bolt") by name (re-ranks itself), or Spell(686) for a fixed id.
function Classic.Spell(nameOrId, opts)
    local s = setmetatable({ opts = opts or {} }, Spell)
    if type(nameOrId) == "number" then
        s._fixedId = nameOrId
        s.name = safe(function() return C_Spell.GetSpellName(nameOrId) end) or tostring(nameOrId)
    else
        s.name = nameOrId
    end
    return s
end

-- Bind a table of names in one go, the way a bundle wants them.
function Classic.Spells(defs)
    local out = {}
    for key, def in pairs(defs or {}) do
        local name, opts
        if type(def) == "table" then name, opts = def[1], def[2] else name = def end
        out[key] = Classic.Spell(name, opts)
    end
    return out
end

-- === OBJECT LISTS =======================================================
--
-- Awful exposes `enemies`, `friends`, `group`, `dead` and the rest as lists
-- with magic methods; this is the same idea over our own object manager, whose
-- `enemies` bucket is hostile units INCLUDING players
-- (aa/systems/object_manager.lua BUCKETS).
--
-- A LIST ENTRY IS AN OBJECT-MANAGER ENTRY, NOT A Classic.Unit. It has a guid
-- and a pointer but no token, so the attributes above -- which are token-based
-- -- do not apply to it. Every helper here takes that into account; a caller
-- that wants trait access must have a token to build a Unit from.
--
-- ENTRY DISTANCE IS DISTANCE FROM THE PLAYER. That is what the object manager
-- stores, and it is exact and free -- so Count(range) and Nearest(range) use
-- it directly. Around(unit, range) for a NON-player unit needs real positions
-- on both sides and is handled separately below. MEASURED: that distance is
-- reach-adjusted and can be NEGATIVE when two units overlap (-0.31 for a pet
-- standing on the player), so nothing here assumes it is positive.
--
-- ObjectDistance is nil on this client, which is why nothing here calls it.
--
-- Every bucket is the same shape, so ONE metatable serves them all and
-- Classic.enemies is just the one bound to "enemies". The left column is the
-- name a rotation author reaches for (Awful's spelling); the right is the
-- object manager's own key for it, which is V1's naming in places.
local BUCKETS = {
    enemies      = "enemies",
    allEnemies   = "allEnemies",
    friends      = "friendlies",
    players      = "players",
    group        = "group",
    fullGroup    = "fullGroup",
    units        = "units",
    pets         = "pets",
    dead         = "dead",
    totems       = "totems",
    triggers     = "areaTriggers",
    objects      = "gameobjects",
}

local ObjList = {}

-- A list is either a live view of an object-manager bucket, or a fixed array
-- produced by filter(). Nothing is cached between reads: a bucket's contents
-- change under us, and a list held across ticks is exactly the staleness
-- Awful's docs warn about.
local function listItems(self)
    local fixed = rawget(self, "items")
    if fixed then return fixed end
    local bucket = rawget(self, "bucket")
    local OM = AA.ObjectManager
    if not (bucket and OM) then return {} end
    local ok, list = pcall(function() return OM:List(bucket) end)
    if not ok or type(list) ~= "table" then return {} end
    return list
end

function ObjList:List() return listItems(self) end

-- === UPTIME, FOR loop() AND stomp() ====================================
--
-- "How long have we been seeing this object" is Awful's third loop argument,
-- and a totem stomp is written against it. It is measured from the first time
-- a list iteration saw the guid, which is the same thing Awful measures.
--
-- PRUNED. One entry per guid ever iterated leaks for the whole session on a
-- character that kills thousands of mobs.
local seen = {}
local seenPrune = 0

local function pruneSeen(now)
    if now - seenPrune < 60 then return end
    seenPrune = now
    for g, s in pairs(seen) do
        if now - (s.last or 0) > 60 then seen[g] = nil end
    end
end

-- MEASURED LIVE 2026-10-07: an OM entry's `guid` is served by its metatable and
-- cached as a raw field, and the engine CLEARS that cache at times (7 of 170
-- samples of the units bucket had an entry with no raw guid). So the rawget is
-- only the fast path; Entry.guidOf falls back to the slower routes.
local function uptimeOf(e, now)
    if type(e) ~= "table" then return nil end
    local g
    if getmetatable(e) == Unit then g = rawget(e, "guid") else g = Entry.guidOf(e) end
    if type(g) ~= "string" then return nil end
    local s = seen[g]
    if not s then s = { first = now } seen[g] = s end
    s.last = now
    return now - s.first
end

-- Distance of an entry from the player, or nil when unreadable.
local function entryDist(e)
    local d
    pcall(function() d = num(e.distance) end)
    return d
end

local function entryPos(e)
    local x, y, z
    pcall(function()
        local ptr = e.pointer or e.object or e
        local ok, a, b, c = pcall(ObjectPosition, ptr)
        if ok then x, y, z = num(a), num(b), num(c) end
    end)
    if x and y and z then return x, y, z end
    return nil
end

-- How many hostiles within `range` yards of the PLAYER (default 8, melee-ish).
--
-- An entry whose distance cannot be read is NOT counted. That is deliberate and
-- it is the one place a missing value is allowed to reduce a number: counting
-- it would be inventing an enemy, and an invented enemy triggers AoE that hits
-- nothing. It can only ever under-count, never over-count.
function ObjList:Count(range)
    range = tonumber(range) or 8
    local list, n = listItems(self), 0
    for i = 1, #list do
        local d = entryDist(list[i])
        if d and d <= range then n = n + 1 end
    end
    return n
end

-- Entries of THIS list within `range` of an arbitrary unit, as a list of
-- object-manager entries. For the player this is the cheap distance read; for anything else it
-- needs both positions, and entries whose position cannot be read are skipped.
function ObjList:Around(unit, range)
    range = tonumber(range) or 8
    local list, out = listItems(self), {}
    if Entry.isPlayerRef(unit) then
        for i = 1, #list do
            local d = entryDist(list[i])
            if d and d <= range then out[#out + 1] = list[i] end
        end
        return out
    end

    local ux, uy, uz = posOf(unit)
    if not ux then return out end
    for i = 1, #list do
        local x, y, z = entryPos(list[i])
        if x then
            local dx, dy, dz = x - ux, y - uy, z - uz
            if (dx * dx + dy * dy + dz * dz) <= (range * range) then
                out[#out + 1] = list[i]
            end
        end
    end
    return out
end

-- Nearest entry of this list within `range`, or nil.
function ObjList:Nearest(range)
    range = tonumber(range) or 40
    local list, best, bestD = listItems(self), nil, nil
    for i = 1, #list do
        local d = entryDist(list[i])
        if d and d <= range and (not bestD or d < bestD) then
            best, bestD = list[i], d
        end
    end
    return best, bestD
end

-- === MAGIC METHODS =====================================================
--
-- Awful's lists are called with a DOT, not a colon -- `enemies.loop(fn)` --
-- and a rotation ported from its docs will be written that way. These are
-- therefore handed out as closures already bound to the list, while the
-- PascalCase methods above stay colon-called so the bundles already using
-- `C.enemies:Count(8)` keep working unchanged.
-- What a rotation is handed for a list object: a Unit, always. An entry whose
-- guid cannot be read arrives as a BARE entry-backed Unit (no guid, not cached)
-- rather than as the raw vendored object, whose metatable would answer for it
-- with the vendored values the whitelist exists to block. A non-table item is
-- passed through as is.
Entry.wrap = function(e)
    local u = Classic.UnitFor(e)
    if u then return u end
    if type(e) == "table" then return setmetatable({ entry = e }, Unit) end
    return e
end

local MAGIC = {}

-- loop(fn) -> fn(object, index, uptime); any truthy return breaks the loop.
-- EACH CALL IS pcall'D: rotation code is user-editable and one bad line must
-- not stop every later object from being considered.
MAGIC.loop = function(self, fn)
    if type(fn) ~= "function" then return true end
    local list, now = listItems(self), GetTime()
    pruneSeen(now)
    for i = 1, #list do
        local e = list[i]
        local ok, acted = pcall(fn, Entry.wrap(e), i, uptimeOf(e, now))
        if ok and acted then break end
    end
    return true
end
MAGIC.forEach = MAGIC.loop

-- stomp(fn) -> fn(object, uptime). Awful's version drops totems that are
-- despawning; there is no despawn flag to read on this client, so this one is
-- loop() without the index and SAYS SO rather than pretending to filter.
MAGIC.stomp = function(self, fn)
    if type(fn) ~= "function" then return true end
    local list, now = listItems(self), GetTime()
    pruneSeen(now)
    for i = 1, #list do
        local e = list[i]
        local ok, acted = pcall(fn, Entry.wrap(e), uptimeOf(e, now))
        if ok and acted then break end
    end
    return true
end

-- filter(fn) -> a NEW list holding the objects fn accepted.
MAGIC.filter = function(self, fn)
    local out = {}
    if type(fn) == "function" then
        local list = listItems(self)
        for i = 1, #list do
            local w = Entry.wrap(list[i])
            local ok, keep = pcall(fn, w)
            if ok and keep then out[#out + 1] = w end
        end
    end
    return setmetatable({ items = out }, getmetatable(self))
end

-- around(unitOrPosition, distance[, criteria]) -> matched, total, objects.
--
-- The position form takes { x, y, z }, as Awful's does.
MAGIC.around = function(self, at, distance, criteria)
    distance = tonumber(distance) or 8
    local list, out, matched, total = listItems(self), {}, 0, 0

    local ax, ay, az
    if type(at) == "table" and tonumber(at[1]) then
        ax, ay, az = tonumber(at[1]), tonumber(at[2]), tonumber(at[3])
    elseif Entry.isPlayerRef(at) then
        ax = nil                               -- use the cached player distance
    else
        ax, ay, az = posOf(at)
        if not ax then return 0, 0, out end    -- unreadable: claim nothing
    end

    for i = 1, #list do
        local e, near = list[i], false
        if ax then
            local x, y, z = entryPos(e)
            if x then
                local dx, dy, dz = x - ax, y - ay, z - az
                near = (dx * dx + dy * dy + dz * dz) <= (distance * distance)
            end
        else
            local d = entryDist(e)
            near = (d ~= nil) and d <= distance
        end
        if near then
            total = total + 1
            local keep = true
            if type(criteria) == "function" then
                local ok, v = pcall(criteria, Entry.wrap(e))
                keep = ok and v and true or false
            end
            if keep then
                matched = matched + 1
                out[#out + 1] = Entry.wrap(e)
            end
        end
    end
    return matched, total, out
end

MAGIC.sort = function(self, cmp)
    if type(cmp) ~= "function" then return true end
    pcall(table.sort, listItems(self), function(a, b)
        return cmp(Entry.wrap(a), Entry.wrap(b))
    end)
    return true
end

-- find(fn) -> the first object fn accepts, or nil. A throwing callback is a
-- "no" for that object, as in loop().
MAGIC.find = function(self, fn)
    if type(fn) ~= "function" then return nil end
    local list = listItems(self)
    for i = 1, #list do
        local w = Entry.wrap(list[i])
        local ok, hit = pcall(fn, w)
        if ok and hit then return w end
    end
    return nil
end

-- within(range) -> a new list of the objects within `range` yards of the
-- player. An object whose distance cannot be read is left out, as in Count().
MAGIC.within = function(self, range)
    range = tonumber(range) or 8
    local list, out = listItems(self), {}
    for i = 1, #list do
        local d = entryDist(list[i])
        if d and d <= range then out[#out + 1] = Entry.wrap(list[i]) end
    end
    return setmetatable({ items = out }, getmetatable(self))
end

-- The living object with the lowest health percent, or nil. A PROPERTY in
-- Awful (`fgroup.lowest`), so it is served from the key, not called.
Entry.lowest = function(self)
    local list, best, bestHp = listItems(self), nil, nil
    for i = 1, #list do
        local w = Entry.wrap(list[i])
        local ok, hp, dead, exists = pcall(function() return w.hp, w.dead, w.exists end)
        if ok and exists and not dead and type(hp) == "number" and hp > 0
            and (not bestHp or hp < bestHp) then
            best, bestHp = w, hp
        end
    end
    return best
end

-- Numeric indexing and `.length` read through to the live contents, so
-- `list[1]` and `list.length` behave as the Awful docs describe. `#list` does
-- NOT -- a bucket-backed list has no array part of its own -- which is exactly
-- the caveat Awful carries too.
local ObjListMeta = {}
ObjListMeta.__index = function(self, key)
    if type(key) == "number" then
        local e = listItems(self)[key]
        if e == nil then return nil end
        return Entry.wrap(e)
    end
    if key == "length" then return #listItems(self) end
    if key == "lowest" then return Entry.lowest(self) end
    local m = ObjList[key]
    if m then return m end
    local magic = MAGIC[key]
    if magic then
        return function(...) return magic(self, ...) end
    end
    return nil
end

function Classic.List(bucket)
    return setmetatable({ bucket = bucket }, ObjListMeta)
end

for name, bucket in pairs(BUCKETS) do
    Classic[name] = Classic.List(bucket)
end

-- === BAGS AND EQUIPMENT ================================================
--
-- Three-valued like everything that reads the client: nil is "cannot tell"
-- (the API is missing, or nothing could be read), never "not there". Every
-- field is laundered before it is compared, inside a pcall.
do
    Classic.SLOT = { MAINHAND = 16, OFFHAND = 17, RANGED = 18 }

    local CACHE_FOR = 0.5
    local cache = {}

    function Classic.InvalidateBags() cache = {} end

    -- One scan of bags 0-4. found, bag, slot, itemId, count. found is nil
    -- when no bag could be read at all.
    local function scan(match)
        local C = C_Container
        if not (C and type(C.GetContainerNumSlots) == "function"
            and type(C.GetContainerItemInfo) == "function") then return nil end
        local wantId = (type(match) == "number") and match or nil
        local wantName = (type(match) == "string") and match:lower() or nil
        local anyBagRead = false
        local fBag, fSlot, fId, total = nil, nil, nil, 0
        local unreadable = false
        for bag = 0, 4 do
            local n
            local okN = pcall(function() n = num(C.GetContainerNumSlots(bag)) end)
            -- A bag or slot that will not read may hold the item: it is marked
            -- unread (nil is a question), so "not found" is not a definite false.
            if not (okN and n) then unreadable = true end
            if okN and n then
                local bagRead = (n <= 0)
                for slot = 1, n do
                    local info
                    local okI = pcall(function() info = clean(C.GetContainerItemInfo(bag, slot)) end)
                    if not okI then unreadable = true end
                    if okI then
                        bagRead = true
                        if type(info) == "table" then
                            local hit = false
                            pcall(function()
                                if wantId then
                                    local got = num(info.itemID)
                                    if got == nil then unreadable = true end
                                    hit = (got == wantId)
                                else
                                    local nm = clean(info.itemName)
                                    if type(nm) ~= "string" then unreadable = true end
                                    hit = type(nm) == "string"
                                        and nm:lower():find(wantName, 1, true) ~= nil
                                end
                            end)
                            if hit then
                                local id, cnt
                                pcall(function()
                                    id = num(info.itemID)
                                    cnt = num(info.stackCount)
                                end)
                                if fBag == nil then fBag, fSlot, fId = bag, slot, id end
                                total = total + (cnt or 1)
                            end
                        end
                    end
                end
                if bagRead then anyBagRead = true end
            end
        end
        if not anyBagRead then return nil end
        -- Nothing matched: a definite false only if every relevant field was read.
        if fBag == nil then
            if unreadable then return nil end
            return false
        end
        -- 6th: complete -- false when some bag, slot or field would not read
        -- (the total is then a floor, and another stack may be in the unread part).
        return true, fBag, fSlot, fId, total, not unreadable
    end

    -- found, bag, slot, itemId, count. true: the first match's position and
    -- the TOTAL over every matching slot. false: every bag and slot was read
    -- and nothing matched. nil: cannot tell (one bag or slot would not read).
    -- With true, a 6th return `complete` (false: the total is only a floor).
    function Classic.FindItem(match)
        if type(match) ~= "number" and type(match) ~= "string" then return nil end
        if match == "" then return nil end
        local key = type(match) .. ":" .. tostring(match)
        local now = GetTime()
        local hit = cache[key]
        if hit and now - hit.at < CACHE_FOR then
            return hit[1], hit[2], hit[3], hit[4], hit[5], hit[6]
        end
        local a, b, c, d, e, f = scan(match)
        cache[key] = { a, b, c, d, e, f, at = now }
        return a, b, c, d, e, f
    end

    -- readable, itemId, classId, subclassId, equipLoc. readable false: the
    -- client would not say. true with no id: the slot is empty.
    function Classic.EquippedItem(slot)
        local fn = GetInventoryItemID
        if type(fn) ~= "function" then return false end
        -- EMPTY is decided from the RAW return being nil. A value that is there
        -- but launders to nil (or to a non-number) is unreadable, not empty.
        local ok, id, bad = pcall(function()
            local raw = fn("player", slot)
            if raw == nil then return nil, false end
            local v = clean(raw)
            if type(v) ~= "number" then return nil, true end
            return v, false
        end)
        if not ok or bad then return false end
        if id == nil then return true, nil end
        local item = C_Item
        local classId, subId, loc
        if item and type(item.GetItemInfoInstant) == "function" then
            pcall(function()
                local _id, _t, _st, equipLoc, _icon, cls, sub = item.GetItemInfoInstant(id)
                equipLoc, cls, sub = clean(equipLoc), clean(cls), clean(sub)
                if type(equipLoc) == "string" then loc = equipLoc end
                if type(cls) == "number" then classId = cls end
                if type(sub) == "number" then subId = sub end
            end)
        end
        return true, id, classId, subId, loc
    end

    -- === THE ITEM OBJECT ================================================
    --
    -- FINDING 7: item USE on this client. _G.UseItemByName does not exist on
    -- Classic Beta, and the engine's own binding (the string form of Unlock)
    -- is a no-op there. MEASURED 2026-09-22 against Ice Cold Milk in the bags
    -- (the full table is in aa/core/engine_host.lua, "ITEM USE ON CLASSIC"):
    --
    --   AA.protected.UseItemByName(1179, "")         11 -> 11   no-op
    --   C_Item.UseItemByName(1179, "") called raw    10 -> 10   no-op
    --   Unlock(C_Item.UseItemByName, 1179, "")       10 ->  9   WORKS
    --
    -- engine_host.lua rebinds AA.Engine.protected.UseItemByName to the third
    -- form, so that one entry point is the ONLY way an item is used here.
    --
    -- Use() reports SENT, not USED: the command went out through the engine.
    -- Whether the item was consumed is only knowable by reading the count
    -- afterwards, and a caller that needs it should do that.
    local Item = {}
    Item.__index = Item

    local DEFAULT_THROTTLE = 1.5

    function Classic.Item(idOrName, opts)
        local it = setmetatable({ opts = (type(opts) == "table") and opts or {} }, Item)
        if type(idOrName) == "number" then
            it._fixedId = idOrName
        elseif type(idOrName) == "string" then
            it.name = idOrName
        end
        return it
    end

    -- Bind a table of items in one go; the same convention as Classic.Spells.
    function Classic.Items(defs)
        local out = {}
        for key, def in pairs(defs or {}) do
            local what, opts
            if type(def) == "table" then what, opts = def[1], def[2] else what = def end
            out[key] = Classic.Item(what, opts)
        end
        return out
    end

    -- The id, or nil when a name cannot be resolved (not in the bags, or the
    -- bags cannot be read). A name resolves through the bags and is
    -- re-resolved whenever the id it resolved to has left them -- a better
    -- rank replaces the old one.
    function Item:Id()
        if self._fixedId then return self._fixedId end
        if type(self.name) ~= "string" then return nil end
        if self._id then
            local present = Classic.FindItem(self._id)
            if present ~= false then return self._id end   -- true, or cannot tell
            self._id = nil
        end
        local found, _bag, _slot, id = Classic.FindItem(self.name)
        if found == true and type(id) == "number" then
            self._id = id
            return id
        end
        return nil
    end

    -- A number, or nil when it cannot be told.
    function Item:Count()
        if self._fixedId then
            local id = self._fixedId
            local fn = C_Item and C_Item.GetItemCount
            if type(fn) == "function" then
                local n
                pcall(function() n = num(fn(id)) end)
                if n then return n end
            end
            local found, _b, _s, _i, total = Classic.FindItem(id)
            if found == true then return total end
            if found == false then return 0 end
            return nil
        end
        if type(self.name) ~= "string" then return nil end
        local found, _b, _s, _i, total = Classic.FindItem(self.name)
        if found == true then return total end
        if found == false then return 0 end
        return nil
    end

    -- Seconds left, 0 when ready, nil when it cannot be told. Both numbers are
    -- laundered and the arithmetic is inside the pcall.
    function Item:Cooldown()
        local id = self:Id()
        if not id then return nil end
        local fn = C_Item and C_Item.GetItemCooldown
        if type(fn) ~= "function" then return nil end
        local left
        pcall(function()
            local start, duration = fn(id)
            start, duration = num(start), num(duration)
            if not start or not duration then return end
            if duration <= 0 or start <= 0 then left = 0 return end
            left = start + duration - GetTime()
            if left < 0 then left = 0 end
        end)
        return left
    end

    -- false: it cannot be used (none left, or on cooldown). true: it can.
    -- nil: something is unknown and nothing known blocks it.
    function Item:Ready()
        local count, cd = self:Count(), self:Cooldown()
        if count == 0 then return false end
        if cd ~= nil and cd > 0 then return false end
        if count ~= nil and count > 0 and cd == 0 then return true end
        return nil
    end

    -- true when a use command was SENT by this call.
    function Item:Use()
        if self._fixedId == nil and type(self.name) ~= "string" then return false end
        if self:Ready() == false then return false end
        local now = GetTime()
        local throttle = tonumber(self.opts.throttle) or DEFAULT_THROTTLE
        if self._usedAt and now - self._usedAt < throttle then return false end
        local pl = Classic.player
        if pl.casting or pl.channeling then return false end
        local P = AA.Engine and AA.Engine.protected
        local fn = P and P.UseItemByName
        if type(fn) ~= "function" then return false end
        local ok = pcall(fn, self:Id() or self.name, "")
        if not ok then return false end
        self._usedAt = now
        Classic.InvalidateBags()
        return true
    end

    function Item:LastUsedAt() return self._usedAt end
end

-- === POPULATE ===========================================================
--
-- Awful's Populate drops spell objects into the rotation's namespace so the
-- rotation can say `shadowBolt` rather than `ns.spells.shadowBolt`.
--
-- Accepts either a definition table (name strings, built here) or spells that
-- are already Spell objects, so a bundle can call it after Classic.Spells.
-- Existing keys in the namespace are NEVER overwritten -- silently replacing
-- something a bundle already defined is the kind of action-at-a-distance this
-- framework exists to remove.
function Classic.Populate(ns, defs)
    if type(ns) ~= "table" then return ns end
    local built = defs
    if type(defs) == "table" then
        local needsBuilding = false
        for _, v in pairs(defs) do
            if type(v) == "string" or (type(v) == "table" and v[1]) then
                needsBuilding = true
                break
            end
        end
        if needsBuilding then built = Classic.Spells(defs) end
    end
    for k, v in pairs(built or {}) do
        if rawget(ns, k) == nil then ns[k] = v end
    end
    return ns
end

-- === ACTORS =============================================================
local Actor = {}
Actor.__index = Actor

function Actor:Init(fn, tickRate)
    self.fn = fn
    self.tickRate = tickRate or 0.1
    self._nextTick = 0
    return self
end

-- Run every registered callback for `label` in DEFINITION ORDER, stopping at
-- the first that reports it acted. This is the Awful priority model: a
-- rotation can be written as a list of callbacks instead of one big Init body,
-- and labelled groups ("burst", "maintain") are run when the rotation chooses.
function Actor:RunCallbacks(label)
    local order = Classic._cbOrder
    for i = 1, #order do
        if order[i]:RunCallbacks(label) then return true end
    end
    return false
end

function Actor:Enabled()
    if type(self.fn) ~= "function" then return false end
    local myClass = safe(function() return select(2, UnitClass("player")) end)
    if type(myClass) ~= "string" then return false end
    return myClass:upper() == tostring(self.class):upper()
end

function Classic.Actor_New(def)
    local a = setmetatable({
        class = (def and def.class) or "",
        spec = (def and def.spec) or 1,
    }, Actor)
    Classic._actors[#Classic._actors + 1] = a
    return a
end

Classic.Actor = { New = function(_, def) return Classic.Actor_New(def) end }

-- === THE TICK ===========================================================
--
-- One frame, gated the same way the rest of the bot is. Each actor keeps its
-- own tick rate so a rotation cannot be starved by another.
--
-- EVERY ACTOR RUNS IN A PCALL. A rotation is user-editable code; one bad line
-- must not take the framework -- or the bot -- down with it. The error is
-- reported once per actor rather than every tick, which is what made the
-- vendored aura bug produce 2908 identical lines.
-- === KEEP FACING IN MELEE (2026-11-22) ====================================
-- Measured live: a level 7 warrior stood 33 s in melee with 3 murlocs behind it and dealt 0 damage
-- ("You are facing the wrong way!" x6, "Idle 17.4s in combat ... nothing castable"). No swings means
-- no rage, no rage means no cast, and Classic.Face only runs inside a cast -- so nothing ever turned
-- it, with Auto Face on. In combat, a live hostile target in melee range that we are not facing is
-- turned to here, cast or no cast, through the same Classic.Face (FaceOwner claim, retreat guard,
-- Steering's eased turn). An unreadable facing reads "facing" (IsFacing), an unreadable distance
-- "not in melee": a nil is a question, never a reason to spin. tools/test_classic_framework.lua.
Classic.KEEP_FACE_YD = 6
Classic.KEEP_FACE_EVERY = 0.25
function Classic.KeepFacingWanted(st)
    if type(st) ~= "table" then return false end
    if st.fleeing or not st.combat or not st.exists or not st.enemy or st.dead or st.facing then return false end
    return type(st.dist) == "number" and st.dist <= Classic.KEEP_FACE_YD
end
-- A MOB STANDING INSIDE US (2026-11-22 01:40, measured with a 5 Hz probe on the warrior): edge
-- distance -0.2, facing offset 0.03 rad -> IsFacing "yes" -- and the game said "You are facing the
-- wrong way!" and no swing landed (14 damage in 34 s, dead). With the centres that close the angle
-- means nothing. A player steps back a yard: back off BACK_OFF_S, at most once every
-- BACK_OFF_EVERY, then face it. Through Steering's own key setter; only while Steering is not
-- driving (a Follow or Chase re-sets the keys every frame and owns the feet).
-- CORRECTED 2026-11-22 (bug 95): on Forever edge distance runs ~2.3 yd under centre distance, so
-- ordinary melee reads <= 0 (88 of 105 "target in melee" lines) and every melee fight stepped
-- back, even with the player positioning by hand. Edge <= 0 alone is not overlap. Now it needs the
-- client's own refusal too: a facing error (Classic._facingRefusedAt) within BACK_OFF_FACING_S,
-- and never while the player steers (FaceOwner.PlayerSteering).
Classic.BACK_OFF_S = 0.5
Classic.BACK_OFF_EVERY = 3
Classic.BACK_OFF_FACING_S = 2
-- st.refusedAgo: seconds since the last facing refusal (nil = none seen).
function Classic.BackOffWanted(st)
    if type(st) ~= "table" then return false end
    if st.fleeing or not st.combat or not st.exists or not st.enemy or st.dead then return false end
    if st.steering then return false end
    local ago = st.refusedAgo
    if type(ago) ~= "number" or ago < 0 or ago > Classic.BACK_OFF_FACING_S then return false end
    return type(st.dist) == "number" and st.dist <= 0
end
function Classic._backOff(now, dist, ago)
    local S = AA.Steering
    if not (S and S._reconcile) then return false end
    -- A melee GLUE (Steering:Glue, the quest engine's in-reach hold on Forever) keeps Steering
    -- active for the whole fight; parked, it takes the step back itself (GlueBack). Any other
    -- active Steering owns the feet, as before.
    local glued = false
    if S._active then
        local okG, g = pcall(function() return S.GlueBack and S:GlueBack(Classic.BACK_OFF_S) end)
        glued = okG and g == true
        if not glued then return false end
    end
    Classic._backOffAt = now
    -- Info at most once a minute (#115: at Debug a report could not show whether it fired).
    local L = AA.Log
    local lvl = L and L.Debug
    if L and L.Info and (now - (Classic._backOffLoggedAt or -1e9)) >= 60 then
        Classic._backOffLoggedAt = now
        lvl = L.Info
    end
    if lvl then
        pcall(lvl, AA.Log, "ClassicRot",
            "stepping back %.1fs: target overlapping (edge %s yd) and the client refused on facing %.1fs ago",
            Classic.BACK_OFF_S, tostring(dist), tonumber(ago) or -1)
    end
    if glued then return true end   -- the glue's own tick backs and faces (Steering:GlueBack)
    pcall(S._reconcile, S, { back = true })
    C_Timer.After(Classic.BACK_OFF_S, function()
        pcall(function() if not S._active then S:_reconcile(nil) end end)
        pcall(Classic.Face, Classic.target)
    end)
    return true
end
function Classic._keepFacingTick(now)
    if (now - (Classic._backOffAt or -1e9)) >= Classic.BACK_OFF_EVERY then
        local bo = {}
        pcall(function()
            local t = Classic.target
            bo.combat, bo.exists = Classic.player.combat, t.exists
            bo.enemy = bo.exists and t.enemy
            bo.dead = bo.exists and t.dead
            bo.dist = bo.exists and t.distance or nil
            bo.fleeing = Classic.Fleeing()
        end)
        -- A throw reads "steering": a nil is a question, and moving the player is the wrong guess.
        local okS = pcall(function()
            local FO = AA.FaceOwner
            bo.steering = FO and FO.PlayerSteering and FO.PlayerSteering() == true
        end)
        if not okS then bo.steering = true end
        local ra = Classic._facingRefusedAt
        if type(ra) == "number" and ra > -1e8 then bo.refusedAgo = GetTime() - ra end
        if Classic.BackOffWanted(bo) and Classic._backOff(now, bo.dist, bo.refusedAgo) then return true end
    end
    if (now - (Classic._keepFaceAt or -1e9)) < Classic.KEEP_FACE_EVERY then return false end
    local st = {}
    pcall(function()
        local t = Classic.target
        st.combat = Classic.player.combat
        st.exists = t.exists
        st.enemy = st.exists and t.enemy
        st.dead = st.exists and t.dead
        st.dist = st.exists and t.distance or nil
        st.facing = (not st.exists) or Classic.IsFacing(t)
        st.fleeing = Classic.Fleeing()
    end)
    if not Classic.KeepFacingWanted(st) then return false end
    Classic._keepFaceAt = now
    pcall(Classic.Face, Classic.target)
    return true
end

local reported = {}
local ticker = CreateFrame("Frame")
ticker:SetScript("OnUpdate", function()
    if AA.running ~= true or AA.paused then return end
    -- AA.combatHold: somebody needs the character NOT to fight for a while,
    -- with the rest of the bot still running -- which AA.paused cannot say,
    -- because it stops the quest engine too. Set by the quest engine's death
    -- skip ("Die and respawn at the Spirit Healer") and cleared by it.
    if AA.combatHold then return end
    -- === NO-PULL REACHES US TOO =========================================
    --
    -- aa/systems/combat.lua's no-pull supervisor holds `AA.Engine.enabled` false
    -- while the player is demonstrably out of a fight, and releases it the
    -- instant one starts. Every caller that wants "do not pick fights, but do
    -- defend yourself" -- questing's yield toggle, the gatherer, fishing --
    -- goes through it.
    --
    -- A classic-native actor is not ticked by the engine, so `AA.Engine.enabled`
    -- never reached it and no-pull was a SILENT NO-OP on this whole flavour:
    -- the rotation kept pulling whatever wandered past, and the toggle in the
    -- UI did nothing. Found 2026-09-25 alongside the HasRotation defect, which
    -- had the same root -- two registries, one of them invisible to the rest
    -- of the bot.
    --
    -- The supervisor sets this; it is NOT a second combat-edge mechanism, which
    -- combat.lua's header explicitly forbids. It is the same decision, written
    -- where this loop can see it.
    if Classic._suppressed then return end
    if not (AA.IsClassicFlavour and AA.IsClassicFlavour()) then return end
    local now = GetTime()
    for i = 1, #Classic._actors do
        local a = Classic._actors[i]
        if a.fn and now >= (a._nextTick or 0) and a:Enabled() then
            a._nextTick = now + (a.tickRate or 0.1)
            local ok, err = pcall(a.fn)
            if not ok and not reported[a] then
                reported[a] = true
                if AA.Log then
                    AA.Log:Error("ClassicRot", "%s actor error (reported once): %s",
                        tostring(a.class), tostring(err):sub(1, 160))
                end
            end
        end
    end
    -- After the rotations: the melee facing they cannot ask for (see KEEP FACING IN MELEE).
    if #Classic._actors > 0 then pcall(Classic._keepFacingTick, now) end
end)

function Classic:Describe()
    local o = { ("actors=%d"):format(#self._actors) }
    for i = 1, #self._actors do
        local a = self._actors[i]
        o[#o + 1] = ("  %s spec=%s enabled=%s rate=%.2f")
            :format(tostring(a.class), tostring(a.spec), tostring(a:Enabled()), a.tickRate or 0)
    end
    return table.concat(o, "\n")
end

-- === SAY SO IF THE AURA TRACKER IS MISSING ==============================
--
-- Without AA.CombatAuras every aura read answers "unknown", and the house rule
-- makes unknown mean "leave it alone" -- so no dot is ever applied and no buff
-- ever re-cast. That is the CORRECT default, but the symptom is a rotation that
-- quietly casts nothing but its filler, which reads as bad DPS rather than a
-- missing dependency.
--
-- Checked once, a moment after load, because the tracker is a separate module
-- and may not have been required yet when this file runs.
local warned = false
function Classic:_WarnNoAuras()
    if warned then return end
    local CA = AA.CombatAuras or (AA.Engine and AA.Engine.CombatAuras)
    if CA then return end
    warned = true
    if AA.Log then
        AA.Log:Error("ClassicRot", "AA.CombatAuras is MISSING -- every aura reads "
            .. "as unknown, so no dot will be applied and no buff re-cast. "
            .. "Rotations will appear to cast only their filler spell. "
            .. "Check aa/systems/combat_auras.lua loaded.")
    end
end
if C_Timer and C_Timer.After then
    C_Timer.After(3, function() pcall(function() Classic:_WarnNoAuras() end) end)
end

-- === SUBSCRIBE TO THE COMBAT LOG ========================================
--
-- Feeds Unit.lastCast and Unit.dotted, and nothing else. aa/classic/combatlog.lua
-- is required before this file (aa/core/load_engine.lua), so the dispatcher is
-- already up; the guard is here because "already up" is an assumption about
-- load order and this file should not break if that order ever changes.
--
-- SILENT WHEN THERE IS NO LOG. Both traits answer nil in that case, which is
-- the honest "no evidence" and is already documented where they are defined --
-- a warning here would fire on retail, where this module is inert anyway.
do
    local CL = AA.ClassicCombatLog
    if CL and type(CL.Subscribe) == "function" then
        pcall(function() Classic._logHandle = CL:Subscribe(onCombatLog) end)
    end
end

do
    local ef = CreateFrame("Frame")
    pcall(function()
        ef:RegisterEvent("UI_ERROR_MESSAGE")
        ef:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
        ef:SetScript("OnEvent", function(_, event, ...)
            pcall(onClientEvent, event, ...)
        end)
    end)
    -- Tag-lost watch (see Classic.TagWatch): each registration on its own pcall so one
    -- unknown event name cannot cancel the rest.
    for _, ev in ipairs({ "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_STOP",
            "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED", "UNIT_FLAGS",
            "PLAYER_TARGET_CHANGED" }) do
        pcall(function() ef:RegisterEvent(ev) end)
    end
    local acc = 0
    pcall(function()
        ef:SetScript("OnUpdate", function(_, elapsed)
            acc = acc + (tonumber(elapsed) or 0)
            if acc < 0.25 then return end
            acc = 0
            pcall(Classic.TagWatch)
        end)
    end)
end

AA.Classic = Classic
return Classic
