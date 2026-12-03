-- NilName adapter for AutoAzeroth V2 (auto-exec at /scripts/). NilName provides
-- the host API natively, so we stamp capabilities/defaults and hand off to the
-- engine.
--
-- The NilName handle is USERDATA whose NATIVE methods (Require, ...) can't be
-- overridden by field assignment -- the C-side __index shadows any table field of
-- the same name (verified in-game: `Host.Require = fn` does not read back as fn).
-- So we present the engine a PROXY TABLE: our fields/overrides (name, caps,
-- platform, ...) live on the table; everything else falls through to the real
-- handle, with native methods bound to the real handle so `Host:NativeMethod(...)`
-- still calls it with the right self.
-- BOT is the bot directory this payload was loaded OUT OF, handed down by the
-- stub (adapters/nilname/_autoazerothV2.lua), which is the only code that runs
-- earlier and the only code that can know. It is per GAME FLAVOUR --
-- /scripts/autoazerothV2/<flavour> -- so a retail client and a Classic client
-- sharing one scripts\ folder stop overwriting each other's loader, logs and
-- agent bridge.
--
-- === WHEN NOBODY HANDS ONE DOWN, DERIVE IT ==============================
--
-- tools/bundle_loader.py builds the shipped one-file loader out of THIS FILE
-- plus the pre-auth modules baked in as __AA_PRELOAD chunks. The stub is NOT in
-- it -- this file IS the auto-executed chunk there -- and NilName passes an
-- auto-exec chunk only the handle, so vararg #2 does not exist on a customer
-- install.
--
-- It used to fall back to the flat path there, and the comment that defended
-- that was WRONG ON ITS FACTS. It argued a customer install "has nothing on
-- disk to be per-flavour anyway (the engine is delivered to memory, never
-- written down)". The ENGINE is. config/, logs/ and agent/ are not: they are
-- created on disk by the bot itself, and they are precisely the three things
-- two clients sharing one scripts\ folder fight over. So EVERY CUSTOMER was
-- still on the shared layout that 274d03eb (2026-09-21) exists to end, while
-- the owner's own dev install -- the one place the stub does hand a root down
-- -- was the only install that ever got the fix. Measured and fixed
-- 2026-09-25.
--
-- The derivation is a COPY of aa/core/flavour.lua's RULES table, for the same
-- reason the stub carries one: nothing is loaded yet, and this file is part of
-- what loads it. aa/core/flavour.lua stays the authority; the three copies are
-- held in step by tools/check_flavour_rules.py, which fails the build if they
-- drift.
--
-- NIL IS NOT RETAIL. An unrecognised build falls back to the FLAT layout rather
-- than guessing a directory -- the same rule the stub follows, and the reason
-- every customer on the old layout keeps booting.
local rawHandle, BOT, LD = ...

-- === THE PRIVATE LOADER TABLE ===========================================
--
-- LD is what used to be five AA-named globals (the verify/flavour report, the
-- native aliases, the loader hash, the preload table). It is handed down by the
-- stub (vararg #3) and travels to the engine on the Host proxy -- Host.loader --
-- so nothing here has to sit on _G where a scan of the client's globals could
-- find it. A customer install is auto-run with only the handle, so the table is
-- made here when nobody handed one down.
--
-- __AA_BUNDLE is a LOCAL that tools/bundle_loader.py declares just above this
-- file in the shipped loader ({ hash, preload }); run unbuilt it is a plain
-- nil global read.
if type(LD) ~= "table" then LD = {} end
LD.native = LD.native or {}
do
    local B = __AA_BUNDLE
    if type(B) == "table" then
        LD.hash = B.hash
        LD.preload = B.preload
    end
end

-- === ONE BOT PER SESSION ================================================
--
-- The bootstrap stub (_aa_boot) downloads and Requires this loader, and a user
-- may ALSO have a manual /scripts/_autoazerothV2.nn: NilName auto-runs both, so
-- without a guard two complete bots start. The first loader to get here claims
-- the shared load state's `booted`; any later one stands down with a single line.
--
-- THIS IS THE FIRST STATEMENT THAT MATTERS: before the AA_LOADER report, the
-- Host proxy, the frames and the engine boot, so the loser has no side effects.
-- _G.name, not rawget(_G, name): rawget(_G) is nil inside bundles. A /reload
-- wipes Lua state, so the flag is gone and both loaders re-run once -- which is
-- right, because the guard only needs to hold within one session.
--
-- WAS THIS BOOT REQUIRED BY THE STUB? _aa_boot sets the load state's `bootstrap` to a
-- table immediately before it Requires us, so it is a table here exactly when
-- the stub is our Requirer. Captured into a per-boot local (handed to the
-- engine as Host.bootedVia below) and the flag is then set to FALSE, so a
-- DIFFERENT loader in the same session -- a manual /scripts .nn that booted
-- first -- never mistakes the stub's flag for its own and keeps its
-- self-update. False, not nil: the stub's own second-copy guard is
-- `bootstrap == nil`, and that guard must keep holding after we clear.
-- The ONE shared record the stub and the loaders use to see each other (they
-- are separate auto-executed chunks; reading Blizzard's globals is all they
-- share). It lives as a neutral-named field on UIParent -- a table Blizzard owns --
-- and NOT as a key on the client's _G: nothing of ours is written to _G.
local function sharedState()
    local ok, st = pcall(function()
        local P = UIParent
        if type(P) ~= "table" then return nil end
        local t = P.layoutState
        if type(t) ~= "table" then t = {}; P.layoutState = t end
        return t
    end)
    if ok and type(st) == "table" then return st end
    return nil
end
-- No UIParent (cannot happen once the UI is loaded): a private table, which just
-- means the cross-chunk guard cannot see the other loaders.
local LOAD_STATE = sharedState() or {}
local VIA_STUB = type(LOAD_STATE.bootstrap) == "table"
if LOAD_STATE.bootstrap ~= nil then LOAD_STATE.bootstrap = false end

-- A LOADER FROM BEFORE THIS GUARD never sets booted, so it is recognised
-- by what every NilName loader since 2.5.1 (2026-07-29) does synchronously at
-- boot: boot.lua publishes the engine table, with `systems` and `UNLOCKER`
-- filled in on the next lines. Nothing sets that shape in a fresh
-- session -- no loader, stub or Blizzard code -- and this payload only sets it
-- LATER (inside the boot.lua Require at the bottom), after `booted`, so it
-- can never make a loader stand down on itself.
local function oldBotRunning()
    local ok, yes = pcall(function()
        local A = LOAD_STATE.engine
        return type(A) == "table" and type(A.systems) == "table" and type(A.UNLOCKER) == "string"
    end)
    return ok and yes
end

if LOAD_STATE.booted or oldBotRunning() then
    pcall(print, "|cffFFD100[AutoAzeroth]|r a bot is already running this session -- "
        .. "this loader is standing down.")
    return
end
LOAD_STATE.booted = true

local BASE = "/scripts/autoazerothV2"

-- `min`/`max` are INCLUSIVE minor bounds within that major, first match wins.
-- Retail is a floor rather than a list so a new expansion needs no edit here.
local FLAVOUR_RULES = {
    { flavour = "classic_era",  major = 1, min = 0,  max = 30 },
    { flavour = "classic_beta", major = 1, min = 31, max = 99 },
    { flavour = "anniversary",  major = 2 },
    { flavour = "classic",      major = 5 },
    { flavour = "retail",       major = 9, open = true },
}

-- Everything is pcall'd because GetBuildInfo may not be resolvable from this
-- chunk environment, and "I could not ask" must not be a boot failure.
local function detectFlavour()
    local ok, version, _, _, iface = pcall(GetBuildInfo)
    if not ok then return nil end
    local maj, min
    if type(version) == "string" then
        maj, min = version:match("^(%d+)%.(%d+)")
        maj, min = tonumber(maj), tonumber(min)
    end
    -- Same arithmetic as the version string, so the two always agree:
    -- interface == major*10000 + minor*100 + patch.
    iface = tonumber(iface)
    if not maj and iface and iface > 0 then
        maj = math.floor(iface / 10000)
        min = math.floor((iface % 10000) / 100)
    end
    if not maj then return nil end
    for i = 1, #FLAVOUR_RULES do
        local r = FLAVOUR_RULES[i]
        if r.open then
            if maj >= r.major then return r.flavour end
        elseif maj == r.major then
            if not r.min then return r.flavour end
            if min and min >= r.min and min <= r.max then return r.flavour end
        end
    end
    return nil
end

local HANDED_DOWN = (type(BOT) == "string" and BOT ~= "")
local OWN_FLAVOUR
if not HANDED_DOWN then
    OWN_FLAVOUR = detectFlavour()
    BOT = OWN_FLAVOUR and (BASE .. "/" .. OWN_FLAVOUR) or BASE
end

-- === THE GUARD THAT MAKES THIS SAFE TO SHIP =============================
--
-- Moving the root is only safe because the preload keys are RELATIVE
-- (tools/bundle_loader.py). Keys baked ABSOLUTELY can only be found under the
-- one root they were baked with, and a preload that misses on a one-file
-- install has nowhere to fall through to -- there is no readable source on
-- disk -- so it would die on the file holding the error handler, in a build
-- nobody can debug.
--
-- The INVARIANT is therefore: relative keys mean any root is safe, absolute
-- keys mean only their own root is. It is cheap to check and it turns the one
-- catastrophic outcome of this change into the previous behaviour.
--
-- This should never fire on a build made by the current tooling. It exists for
-- the mismatch that tooling cannot prevent: a payload and a preload table that
-- did not come from the same build.
if not HANDED_DOWN and BOT ~= BASE then
    local pre = LD.preload
    if type(pre) == "table" then
        local k = next(pre)
        if type(k) == "string" and k:sub(1, 1) == "/" then
            BOT = BASE
            pcall(function()
                print("|cffFFD100[AA]|r preloaded modules are keyed absolutely -- "
                    .. "staying on the flat layout.")
            end)
        end
    end
end

-- Same report the stub publishes, for the case where the stub did not run.
-- aa/core/bootstrap.lua logs this on every boot, and a support question that
-- starts "why is my Classic client using retail's settings" is then one line in
-- aa.log rather than a guess. Never overwrite the stub's own entry.
pcall(function()
    if LD.flavour == nil then
        LD.root = BOT
        LD.flavour = OWN_FLAVOUR or "(unrecognised build)"
        LD.layout = (BOT == BASE) and "flat" or "per-flavour"
    end
end)
local Host
-- UNLOCK UNLOCKS THE FUNCTION IT IS GIVEN, so it must be given the NATIVE and not the
-- wrapper below (owner, 2026-11-16: "the bot isnt moving unless i turn on auto run").
-- Probed live: Unlock(Host.MoveForwardStart) returned ok and moved nothing (0 yd in 1.5 s,
-- speed 0), BugGrabber logging ADDON_ACTION_FORBIDDEN for 'v()' -- the wrapper's own
-- inner call, which runs tainted. The same native from the engine env moved 8.7 yd at
-- speed 7.14. ~130 call sites pass Host.<name> to Unlock, so the unwrapping is done HERE,
-- once: Host.Unlock maps a wrapper it is handed back to the native it wraps.
-- Wrappers are also cached per name (and rebuilt if the native changes), so a read of
-- Host.<name> is no longer a fresh closure and callers that keep one see one identity.
local WRAPS = setmetatable({}, { __mode = "k" })   -- wrapper -> the native it wraps
local BY_NAME = {}                                 -- name -> { raw = native, w = wrapper }
Host = setmetatable({}, {
    __index = function(_, k)
        local v = rawHandle[k]
        if type(v) ~= "function" then return v end
        local c = BY_NAME[k]
        if c and c.raw == v then return c.w end
        local w
        if k == "Unlock" then
            w = function(self, ...)
                if self == Host then return v(rawHandle, ...) end
                return v(WRAPS[self] or self, ...)
            end
        else
            w = function(self, ...)
                if self == Host then return v(rawHandle, ...) end
                return v(self, ...)
            end
        end
        WRAPS[w] = v
        BY_NAME[k] = { raw = v, w = w }
        return w
    end,
})

-- See adapters/HOST-CONTRACT.md for what an adapter must provide. Nothing above
-- this file may reference an unlocker by name.
Host.name = "nilname"
Host.unlocker = "nilname"
-- "stub" when the bootstrap stub Required this boot, else "direct". Per BOOT,
-- never a global: aa/systems/loader_update.lua skips its self-update only for
-- a stub-booted bot (see VIA_STUB at the top).
Host.bootedVia = VIA_STUB and "stub" or "direct"
-- The private loader table (report, native aliases, hash, preload) -- see LD at
-- the top. aa/core/engine_host.lua exposes it as AA.Loader / AA.Native.
Host.loader = LD
Host.native = LD.native

-- === THE ONE SPELLING OF THE BOT ROOT ===
--
-- Every path in the engine is built from this, with a trailing slash, and
-- NOTHING below boot.lua may write the literal again. Before this there were 67
-- hardcoded copies of "/scripts/autoazerothV2" across 45 files, which is why a
-- per-flavour directory was not a configuration change but a refactor.
Host.root = BOT .. "/"
-- What the engine's `__unlocker` must be set to so lock_n.lua activates (it returns
-- immediately unless this matches). Phase 2 reads this rather than hardcoding.
Host.engineUnlocker = "noname"
Host.caps = {}                                  -- native http, ports OK, no proxy
Host.defaults = { ["nav.provider"] = "aanav" }  -- AANav server (direct http://host:port)

-- Combat-log payload reader, captured HERE because this file is the only one
-- that runs in the unlocker's own chunk environment.
--
-- MEASURED 2026-07-28 (/aacleuprobe on V1): COMBAT_LOG_EVENT_UNFILTERED delivers
-- fine once RegisterEvent is routed through Unlock (46-74 events per 20s run,
-- vs 0 and an ADDON_ACTION_FORBIDDEN when registered bare). But
-- CombatLogGetCurrentEventInfo could not be resolved from an ENGINE module by
-- any of five lookups -- bare global, _G, rawget(_G), a C_CombatLog namespace,
-- or Unlock() on it. Engine modules load through Host:Require and evidently do
-- not inherit whatever environment holds it, which matches the known NilName
-- pattern of primitives being present in the chunk fenv rather than on _G.
--
-- So: grab it at the one point that definitely has the unlocker's environment
-- and hand it to the engine explicitly. Purely additive -- nil if it genuinely
-- is not there, and the engine treats absence as "no CLEU payload".
Host.CombatLogGetCurrentEventInfo =
    (type(CombatLogGetCurrentEventInfo) == "function" and CombatLogGetCurrentEventInfo)
    or nil

-- GetInstanceInfo, captured for exactly the same reason and handed over the
-- same way. aa/systems/nav.lua needs the nav MAP ID and could not reach this
-- function from a Required module by ANY path -- bare, _G.X or rawget -- so it
-- resolved no map at all and every path request bailed before it was sent
-- (measured req=0 with the shim provably installed).
--
-- GetMapID would be preferable (it is the nav map id directly, and V1 read it
-- first) but NilName does not expose it -- the boot report lists it under
-- NOT AVAILABLE. The 8th return here is the instance id, which IS the right
-- answer in the open world: map 0 returned a live 12-waypoint path from AANav
-- for a position where map 530 answered "not on navmesh".
Host.GetInstanceInfo =
    (type(GetInstanceInfo) == "function" and GetInstanceInfo)
    or nil

-- Event frames go through Host.CreateEventFrame.
--
-- COMBAT_LOG_EVENT_UNFILTERED registered bare from our tainted code raises
-- ADDON_ACTION_FORBIDDEN and the frame receives nothing, silently. Ordinary
-- events (UNIT_SPELLCAST_SUCCEEDED etc.) do register bare, which is why the
-- opposite belief survived so long on V1. Route CLEU through Unlock.
--
-- SetPropagateKeyboardInput is likewise protected (ADDON_ACTION_BLOCKED from
-- our tainted code, which makes a keybind frame swallow every keystroke), so
-- wrap that one via Unlock. Never touches the global CreateFrame.
Host.CreateEventFrame = function(...)
    local f = CreateFrame(...)
    if f and type(Unlock) == "function" then
        local real = f.SetPropagateKeyboardInput
        if real then
            f.SetPropagateKeyboardInput = function(self, ...) return Unlock(real, self, ...) end
        end
    end
    return f
end

-- === THE NATIVE SWEEP DOES NOT TOUCH THE CLIENT'S _G ========================
--
-- The unlocker's natives (Unlock, Object*, TraceLine, ClickToMove, ... the whole
-- BARE_NATIVES list below, plus the engine-side aliases) used to be written into
-- the REAL _G so that aa/ modules -- which Host.Require compiles with loadstring,
-- i.e. the real _G as their environment -- could read them bare. Every one of
-- those was an unlocker-shaped global sitting on the client for anything to see.
--
-- They now live in NATIVE_FIELDS, the raw fields of NATIVE_ENV: the environment
-- Host.Require gives every aa/ module it compiles. NATIVE_ENV falls through to the
-- real _G for READS of everything else and carries `_G` = itself, so
-- `Unlock(...)`, `_G.ObjectPosition`, `rawget(_G, "Unlock")` and `_G.SlashCmdList`
-- all keep resolving exactly as before while the real _G holds none of the natives.
-- A WRITE by an aa/ module lands in NATIVE_FIELDS, never on the real _G.
--
-- There is no switch and no fallback: nothing in this file writes to the real _G.
local REALG = getfenv(0)           -- the thread's global table: the client's real global table (read only)
local NATIVE_FIELDS = {}
local NATIVE_ENV                   -- built after the sweep

-- NilName ships the NPC-entry reader as `ObjetUnitId` (missing the "c" -- a
-- documented typo); the engine calls `ObjectUnitId`. Alias so the correct
-- spelling resolves.
-- Use BARE names: NilName exposes ObjetUnitId as a fenv global that is NOT in _G, so
-- `_G.ObjetUnitId` reads nil and the alias silently no-ops. The adapter runs in
-- NilName's native env where the bare global IS visible.
if type(ObjectUnitId) ~= "function" and type(ObjetUnitId) == "function" then
    NATIVE_FIELDS.ObjectUnitId = ObjetUnitId
end

-- === TARGETING ===========================================================
--
-- TargetUnit is the one native that must NOT be promoted under its own name and
-- must still be reachable, so it gets an alias of its own.
--
-- Promoting it as `TargetUnit` shadows Blizzard's protected function, and since
-- Unlock(name, ...) resolves names through _G, Unlock("TargetUnit") then finds
-- the promotion and calls itself -- measured as "47x C stack overflow".
--
-- But NOT promoting it is what left the Target button dead: with the name gone
-- from _G, Unlock("TargetUnit") resolves Blizzard's version, which takes a unit
-- TOKEN. Handing that a raw object pointer is a silent no-op -- MEASURED on a
-- unit 1.0 yd away, ok=true and the target stayed nil, through both
-- AA.Engine.protected.TargetUnit and a direct call.
--
-- The fix is a name that collides with nothing. __aa_TargetUnit is NilName's
-- native, pointer-accepting function, reachable without going through the name
-- resolution that caused the recursion.
if type(LD.native.TargetUnit) ~= "function" and type(TargetUnit) == "function" then
    LD.native.TargetUnit = TargetUnit
end

-- === CASTING =============================================================
--
-- Same escape as TargetUnit, and for the same reason -- see the long note at
-- the "Casting" entry in BARE_NATIVES below for the measurement.
--
-- Short version: CastSpellByName/CastSpellByID DO exist and are PROTECTED. Our
-- promotion guard uses rawget(_G, n), and inside this chunk `_G` is not the
-- table the engine reads (see resolve() below), so the guard cannot see them,
-- reads nil for functions that exist, and promotes the unlocker's natives over
-- the top of Blizzard's -- exactly where the unlocker's Unlock() name
-- resolution looks. It finds the promotion, calls it, and recurses until the C
-- stack blows -- swallowed by pcall, so it presents as "cast silently does
-- nothing".
--
-- Aliased under names nothing resolves by, so the loop cannot form. The host
-- seeds these into the vendored engine's environment under the plain names, so
-- lock/n.lua:21-22's file-scope hoist picks them up without _G ever carrying
-- them.
if type(LD.native.CastSpellByName) ~= "function" and type(CastSpellByName) == "function" then
    LD.native.CastSpellByName = CastSpellByName
end
if type(LD.native.CastSpellByID) ~= "function" and type(CastSpellByID) == "function" then
    LD.native.CastSpellByID = CastSpellByID
end

-- Secret Values, combat reach and bounding radius: NilName's fenv-only natives
-- the engine reads BARE. They used to be promoted into the real _G; they now ride
-- the private table (LD.native -> Host.native -> AA.Native) so no
-- secretunwrap/issecretvalue/CombatReach/ObjectBoundingRadius global is left on
-- the client. secretunwrap LAUNDERS a Secret Value into its real plain value
-- (verified in-game on V1: UnitHealth secret -> real 116430/158040) -- the
-- foundation of the taint-safe read layer.
--
-- Who reads them now: aa/ modules take a file-top local from AA.Native; the
-- vendored engine (ported/ + rotations) runs in the engine environment, which
-- chains through this chunk env and is also seeded from Host.native
-- (engine_host.lua), so a bare read there still resolves.
--
-- CombatReach(object) IS documented and the engine NilName adapter localises it
-- as a bare global -- found live on V1 2026-07-28. NOTE the bare reads below:
-- a bare global read is exactly an fenv lookup, which is the PROVEN mechanism
-- here. Bounding radius is NOT a substitute for combat reach -- a collision
-- sphere is not an attack reach.
--
do
    local function keep(name, fn)
        if type(fn) ~= "function" then return end
        if type(LD.native[name]) ~= "function" then LD.native[name] = fn end
    end
    keep("secretunwrap", secretunwrap)
    keep("issecretvalue", issecretvalue)
    keep("CombatReach", CombatReach)
    keep("ObjectBoundingRadius", ObjectBoundingRadius)
    if type(LD.native.CombatReach) == "function" then LD.native.promotedReach = true end
    -- A bare read in an aa/ module resolves through NATIVE_ENV as well, so the
    -- AA.Native wrappers and a plain `CombatReach(...)` agree.
    for _, n in ipairs({ "secretunwrap", "CombatReach", "ObjectBoundingRadius" }) do
        if type(LD.native[n]) == "function" then NATIVE_FIELDS[n] = LD.native[n] end
    end
end
-- Only when the engine environment cannot reach the chunk env (engine_host.lua
-- chains LNENV through it, and every reader of this name is a rotation running in
-- LNENV): a native with no reader on the real _G is not put there. Measured live
-- 2026-11-13: the chunk env resolves it.
do
    if type(GetUnitBoundingRadius) == "function" then
        NATIVE_FIELDS.GetUnitBoundingRadius = GetUnitBoundingRadius
    end
end

-- SYSTEMATIC SWEEP, rather than discovering these one combat log at a time.
-- Every name below is a documented NilName native that engine code calls BARE.
-- If NilName exposes it only in this chunk's fenv, the loadstring'd engine
-- (env = _G) sees nil and the feature degrades silently -- which is exactly how
-- ObjectUnitId, secretunwrap, the CLEU payload reader and CombatReach were each
-- found on V1, separately, the hard way.
--
-- Promotion is guarded and idempotent: a name already present in _G is left
-- alone, and a name NilName genuinely does not have is skipped. Adding a name
-- here can only ever make a bare call resolve that would otherwise have been nil.
--
-- ORDER MATTERS: this must run BEFORE Host.platform below, which captures
-- several of these by value as `_G.X`. Promoting afterwards would leave those
-- labelled tables holding nils.
do
    -- THIS LIST IS DERIVED FROM the engine's OWN SOURCE, NOT GUESSED.
    --
    -- These names were used on NilName. Check module-scope native bindings in
    -- aa/lock/n.lua and engine-field fallbacks throughout the modules.
    --
    -- That correction mattered: an earlier version of this list asked for
    -- GetCameraPosition (the engine uses CameraPosition), ObjectId (the engine uses
    -- ObjectID, capital D) and GetDistance3D (a V1/AA name the engine never uses),
    -- so the sweep reported them missing and made the report look like noise.
    -- A NOT-AVAILABLE list that cries wolf gets ignored, which defeats the
    -- entire reason it always prints.
    local BARE_NATIVES = {
        -- secretunwrap, issecretvalue, ObjectBoundingRadius and CombatReach are NOT
        -- promoted here any more: they ride LD.native (above), and the engine
        -- environment resolves them through the chunk env. lock_n.lua:658 reads
        -- `local secretunwrap = secretunwrap` BARE -- if that resolved nil, the engine's
        -- ENTIRE laundering layer would silently fail to install -- so they stay in
        -- the "still missing" check at the end of this block (MUST_RESOLVE).

        -- Protected-call wrappers
        "Unlock", "UnlockObject",

        -- Object model (lock_n file scope + corpus ambient fallback)
        "Object", "Objects", "ObjectManager", "ObjectExists", "ObjectName",
        "ObjectID", "ObjectType", "ObjectGUID", "ObjectCreator", "ObjectHeight",
        "GameObjectType",

        -- Position / geometry
        "ObjectPosition", "ObjectRawPosition", "ObjectRotation",
        -- ObjectRotation is the NilName name and it resolves. ObjectRawRotation
        -- is NOT a NilName name -- it appears nowhere in the vendor reference
        -- (unlocker-apis.md documents ObjectRotation at [UNL-2.7]) -- so asking
        -- for it only ever produced a false "NOT AVAILABLE" every boot.
        "ObjectFacing", "TraceLine",

        -- Interaction
        "Interact", "InteractUnit", "ObjectInteract",

        -- "TargetUnit" REMOVED FROM PROMOTION -- promoting it CREATED an
        -- infinite recursion, seen twice as "C stack overflow" with an endless
        -- Unlock -> Unlock trace.
        --
        -- Unlock(name, ...) resolves its name THROUGH _G. Blizzard defines
        -- TargetUnit and NilName's native shares that exact name, so promoting
        -- the native SHADOWED Blizzard's function -- and Unlock("TargetUnit")
        -- then found the native, which is itself reached by unlocking that same
        -- name. They called each other until the stack blew. We built the loop.
        --
        -- Leaving _G.TargetUnit as Blizzard's own restores correct resolution:
        -- Unlock("TargetUnit", obj) reaches the protected API and NilName's
        -- unlock layer handles the object argument -- exactly how the engine's own
        -- AA.protected.TargetUnit is used (dep/control.lua:54).
        --
        -- GENERAL RULE, apply before adding anything to this list: never
        -- promote a native whose name Blizzard ALSO defines and that anything
        -- reaches through Unlock-by-name. Shadowing it turns one unlock into an
        -- infinite one.

        "UnitTarget",            -- HANDLE-only on this unlocker:
                                 -- UnitTarget("party1") reads nil SILENTLY
                                 -- (resolve via Object(token) first).

        -- SERVICE NPCs on NilName: DynamicFlags is the unit-flags reader
        -- (documented: `dynamicFlags = DynamicFlags(object)`, "holds
        -- interesting information about the Unit (NPC/Player)"). Promoted so a
        -- Required module can reach it -- measured nil from AA's environment
        -- before this, which is the chunk-fenv split, not absence.
        -- ObjectFlags and the UnitFlags variants come along for the same reason;
        -- the sweep reports any that do not exist rather than us guessing.
        "DynamicFlags", "ObjectFlags", "UnitFlags1", "UnitFlags2", "UnitFlags3",

        -- UnitNpcFlags REMOVED -- it is DAEMONIC-ONLY.
        --
        -- I added it here believing it was a NilName native, and it stayed nil
        -- after promotion. unlocker-apis.md settles it: [UNL-1.4] lists it in
        -- the "only on Daemonic" column and it is documented under [UNL-3.x],
        -- the Daemonic surface. There is no NilName equivalent.
        --
        -- Consequence, already handled: service NPCs (banker/vendor/repair/
        -- auctioneer/innkeeper/flightmaster) cannot be found by flag on this
        -- unlocker. ObjectManager:NearestService falls back to matching the
        -- NPC's <Title> via C_TooltipInfo.GetUnit, which is verified working --
        -- see SERVICE_TITLES. That path is locale-bound, which the flag would
        -- not have been; that trade is forced by the unlocker, not chosen.

        -- Casting
        --
        -- "CastSpellByID" and "CastSpellByName" REMOVED FROM PROMOTION 2026-07-31.
        -- Promoting them is what stopped the bot casting, and it is the SAME
        -- defect as TargetUnit above -- see the general rule there.
        --
        -- CastSpellByName/ByID are NOT removed from WoW. They exist and are
        -- PROTECTED ("can only be called from Blizzard code"). An earlier version
        -- of this note claimed Midnight deleted them -- wrong, and it mattered,
        -- because it pointed at the game instead of at our guard.
        --
        -- The real trigger is the guard at the top of the promotion loop:
        --
        --     if type(rawget(_G, n)) ~= "function" then  <promote>
        --
        -- and the MEASURED fact recorded at `resolve()` below: inside THIS chunk
        -- `_G` is not the table the engine ends up reading, so rawget cannot see
        -- Blizzard's globals here at all. The guard therefore reads nil for a
        -- function that exists, decides the name is free, and promotes the
        -- unlocker's native over the top of Blizzard's -- which is exactly where
        -- the unlocker's Unlock() name resolution looks. It finds the promotion,
        -- calls it, and that is the loop:
        --
        --     [NnLua]:1 -> [tail call] -> [C] -> [NnLua]:1 -> ...  C stack overflow
        --
        -- Measured cleanly: with the engine UNLOADED, one bare
        -- pcall(CastSpellByName, "Moonfire") raises the overflow count by
        -- exactly one, while idling and pcall(Unlock, ClearTarget) do not move
        -- it at all. pcall SWALLOWS the overflow and returns ok=true, so every
        -- cast looked like a silent no-op for a whole session.
        --
        -- THE GUARD CANNOT BE TRUSTED IN THIS CHUNK, so this list must be
        -- hand-curated against Blizzard's API rather than left to the runtime
        -- check. Any entry here whose name Blizzard ALSO defines is a latent
        -- shadow of the same kind. `HasFullControl` is a Blizzard API and is
        -- still on this list -- it has not been shown to misbehave, but it has
        -- not been cleared either. Auditing the whole list against the Blizzard
        -- API surface is outstanding work, not a completed task.
        --
        -- V1 carries the same two cast entries. Whether it is bitten too is
        -- UNVERIFIED -- do not assume it is safe just because it shipped.
        --
        -- Reachable without _G via the aliases at the top of this file, which is
        -- the same escape TargetUnit uses.
        "CastTarget",

        -- Movement / state
        "SetPlayerFacing", "SendMovementHeartbeat", "UnitMovementFlag",
        "HasFullControl", "ClickToMove", "ClickPosition", "GetPitch", "SetPitch",

        -- MoveTo is THE movement primitive for the whole nav stack:
        --   bg-bot.lua:507  AA.MovePath(path)
        --   nav.lua:368     MovePath -> smartMoveTo
        --   nav.lua:362     MoveTo(x, y, z)      <- bare global, resolved here
        -- Without it every path-following call dies on "attempt to call a nil
        -- value" and the bot cannot move a step. It was absent from this list,
        -- so it was never promoted out of the chunk env.
        --
        -- GenerateLocalPath/GeneratePath are what AA.Engine.path calls to BUILD a
        -- path (nav.lua:157 on this unlocker). They already resolve, but they
        -- are listed so the boot report proves it rather than us assuming.
        "MoveTo", "GenerateLocalPath", "GeneratePath",

        -- GetMapID REMOVED -- it is DAEMONIC-ONLY.
        --
        -- unlocker-apis.md is explicit ([UNL-1.2] Map id row): Daemonic has
        -- GetMapID() -> number, and "NilName routes through GetInstanceInfo".
        -- So it was never going to resolve here and reported missing on every
        -- single boot.
        --
        -- Already handled: aa/systems/nav.lua ResolveMapId tries GetMapID first
        -- (so Daemonic gets the better path for free) and falls back to
        -- Unlock(GetInstanceInfo)'s 8th return, which is what actually answers
        -- on NilName -- measured working in [NAV-11.11], including the
        -- Silvermoon map-0 case.

        -- Draw. NilName provides GetCameraPosition; the engine reads CameraPosition.
        -- BOTH are listed -- the alias block below bridges them. Listing only
        -- the engine's name (as this file did briefly) meant the real native was
        -- never promoted and world-space drawing had no camera at all.
        "WorldToScreen", "GetCameraPosition", "CameraPosition",

        -- Battleground queue state
        "GetBattlefieldStatus", "GetMaxBattlefieldID",

        -- Input
        "GetKeyState",

        -- SetNPCObject and ClearNPCObject were absent from the NilName build checked
        -- in MD/source-engine-adoption.md section 0. Consumers fall back to the ambient
        -- name, so report the missing natives without failing the load.
        "SetNPCObject", "ClearNPCObject",
    }
    -- THE CHUNK ENVIRONMENT, captured correctly.
    --
    -- This was the bug that made the sweep useless. It used to do:
    --     local ok, env = pcall(getfenv, 1)
    -- getfenv(1) means "the environment of MY CALLER". Called through
    -- pcall, the caller is pcall itself -- a C function -- so it never
    -- returned this chunk's environment and every dynamic lookup failed. The
    -- only name that ever got promoted was CombatReach, because that one is a
    -- hard-coded BARE read a few lines above.
    --
    -- V1's comment predicted the disagreement exactly: "the sweep uses
    -- getfenv(1)[name] for dynamic names, which SHOULD be equivalent -- if the
    -- two ever disagree, trust [the bare read]". They disagreed because of this,
    -- not because the mechanism is unsound.
    --
    -- Called directly at chunk scope, getfenv(1) is this chunk's env, which is
    -- where NilName puts its natives.
    local CHUNK_ENV = getfenv(1)

    -- Exported so the host can chain the vendored engine's environment through
    -- it. This is the environment the engine's OWN product runs in, where a bare read
    -- resolves unlocker-native first and falls through to Blizzard second.
    -- Reproducing that order is the difference between hosting their engine and
    -- re-deriving its dependencies one in-game bug at a time.
    --
    -- Type is NOT assumed. A previous attempt guarded on `type(x) == "table"`,
    -- which rejected it and silently fell back to plain _G, so the chain never
    -- activated and the experiment produced a false negative. Record what it
    -- actually is so the host can decide, and so this is never re-guessed.
    Host.ChunkEnv = CHUNK_ENV
    Host.ChunkEnvType = type(CHUNK_ENV)

    local promoted = {}
    for i = 1, #BARE_NATIVES do
        local n = BARE_NATIVES[i]
        -- A name the client's own _G already holds as a function is never
        -- shadowed (the Blizzard-name rule at the top of this list).
        local taken = type(rawget(REALG, n)) == "function"
        if not taken then
            local fn = CHUNK_ENV and CHUNK_ENV[n]
            if type(fn) == "function" then
                NATIVE_FIELDS[n] = fn
                promoted[#promoted + 1] = n
            end
        end
    end
    if LD.native.promotedReach then promoted[#promoted + 1] = "CombatReach(bare)" end
    -- ALWAYS report, including "nothing to do". Silent success and silent
    -- failure are indistinguishable otherwise -- which is precisely why
    -- CombatReach went unnoticed on V1 until a combat log surfaced it, and why
    -- the first version of this very block could not tell us whether it worked.
    --
    -- REPORTED, BUT NOT INTO CHAT (2026-09-05). The requirement above is about
    -- the report EXISTING, not about it being in the chat frame -- and it does
    -- exist: Host.bootReport below is re-emitted by bootstrap.lua through the
    -- logger, at Debug for the routine cases and Warn for anything missing.
    -- These two prints were an unconditional duplicate of that, in every
    -- customer's chat, on every single login, on the healthy path. The
    -- actionable half (natives that resolved NOWHERE) still prints below,
    -- because that one is worth interrupting someone for and is also the case
    -- where boot may not get far enough to re-emit anything.

    -- Stash for the log file. This runs before AA.Log exists, so print() is the
    -- only output available here -- and a chat-only diagnostic is one a
    -- developer has to screenshot. bootstrap re-emits this through the logger.
    Host.bootReport = { promoted = promoted, checked = #BARE_NATIVES }

    -- === NAME BRIDGING, BEFORE the missing list is computed =================
    -- the engine and NilName use different names for the same primitive. Both sides
    -- are right; nothing is wrong with either. Measured on NilName:
    --
    --   NilName has          the engine reads             purpose
    --   GetCameraPosition    CameraPosition          world-space drawing
    --   ObjectInteract       Interact / InteractUnit interaction
    --
    -- The engine can fall back to the ambient global for each name. Check them
    -- explicitly so a missing camera binding is visible in diagnostics.
    --
    -- Same idiom as the ObjetUnitId -> ObjectUnitId alias above: define the name
    -- the consumer expects, pointing at the native that exists. This must run
    -- BEFORE the missing list below, or the report names things it just fixed.
    -- Resolve a native from wherever it actually lives.
    --
    -- MEASURED, and it is not what you would assume: inside this chunk,
    -- `_G[name] = fn` does NOT land in the table `rawget(_G, name)` reads back
    -- from. The promotion loop above reported GetCameraPosition and
    -- ObjectInteract as promoted, yet a few lines later both read nil via
    -- rawget(_G, ...) -- while the agent, running later in the real global
    -- table, sees them as functions. So `_G` in this chunk's environment is not
    -- the same table the engine ends up reading.
    --
    -- Rather than depend on which table `_G` refers to here, resolve through the
    -- chunk environment, which is where NilName actually puts its natives and
    -- which the promotion loop already proved readable.
    local function resolve(name)
        local v = CHUNK_ENV and CHUNK_ENV[name]
        if type(v) == "function" then return v end
        return nil
    end

    local aliased = {}
    local aliasProbe = {}
    local function alias(wanted, actual)
        local haveWanted = resolve(wanted)
        local fn = resolve(actual)
        aliasProbe[#aliasProbe + 1] = ("%s(%s)<-%s(%s)"):format(
            wanted, haveWanted and "fn" or "nil", actual, fn and "fn" or "nil")
        if not haveWanted and fn then
            -- Into the chunk env, which the engine environment chains through, and
            -- into NATIVE_FIELDS for the aa/ modules. Never into the real _G.
            if CHUNK_ENV then pcall(function() CHUNK_ENV[wanted] = fn end) end
            NATIVE_FIELDS[wanted] = fn
            aliased[#aliased + 1] = wanted .. "=" .. actual
        end
    end
    alias("CameraPosition", "GetCameraPosition")
    alias("Interact", "ObjectInteract")
    alias("InteractUnit", "ObjectInteract")
    -- Same reasoning as the sweep report above: bootstrap re-emits this at
    -- Debug from Host.bootReport.aliased, so a chat line here is a duplicate.
    -- (Data still recorded on the next line -- only the chat print is gone.)
    Host.bootReport.aliased = aliased
    Host.bootReport.aliasProbe = aliasProbe

    -- Name the ones that are STILL missing after promotion AND aliasing -- that
    -- is the actionable half. A native the engine calls bare and that resolves
    -- nowhere will degrade some feature silently, so it should be visible at
    -- LOAD rather than in a combat log an hour later.
    -- Check BOTH tables for the same reason resolve() exists: a name present in
    -- the chunk env but not readable back through _G here is still available to
    -- the engine, and reporting it missing would be a false alarm.
    local missing = {}
    for i = 1, #BARE_NATIVES do
        local n = BARE_NATIVES[i]
        if not resolve(n) then missing[#missing + 1] = n end
    end
    for _, n in ipairs({ "secretunwrap", "issecretvalue", "CombatReach", "ObjectBoundingRadius" }) do
        if not (resolve(n) or type(LD.native[n]) == "function") then missing[#missing + 1] = n end
    end
    if #missing > 0 then
        print("|cffff8800AA V2|r [nilname] not available on NilName: "
            .. table.concat(missing, ", "))
    end
    Host.bootReport.missing = missing

    -- === NATIVE_ENV: what every aa/ module is compiled against ==============
    --
    -- Raw fields = the natives; anything else READS through to the client's real global table; a
    -- write lands in NATIVE_FIELDS and never on the real one. There is NO `_G` key in this table
    -- any more: nothing of ours spells that name, and a stray use now fails loudly instead of
    -- resolving. The table is published as Host.NativeEnv for the code that must write into it.
    NATIVE_ENV = setmetatable(NATIVE_FIELDS, { __index = REALG })
    Host.NativeEnv = NATIVE_ENV
    -- REMOVAL ONLY. The one way aa/ code may touch the real _G: delete a key that
    -- somebody else put there (a vendored engine's slash binding, a legacy config
    -- global). It never creates or replaces anything.
    -- ONLY names that are ours (taint audit 2026-11-30), same allow-list as the
    -- Daemonic adapter: the legacy nav config globals (aa/systems/nav.lua), the
    -- vendored slash file's SLASH_<id>n strings (id = ten alphanumerics with a
    -- lower-case letter, a shape no Blizzard slash id has), and frame names in
    -- Host.ownFrameNames. Anything else -- any Blizzard global -- is refused.
    local CLEARABLE = { AANAV_HOST = true, AANAV_PORT = true }
    local function clearable(name)
        if CLEARABLE[name] or (Host.ownFrameNames and Host.ownFrameNames[name]) then return true end
        local id = name:match("^SLASH_(%w+)[1-9]$")
        return id ~= nil and #id == 10 and id:find("%l") ~= nil
    end
    Host.ClearGlobal = function(name)
        if type(name) ~= "string" or not clearable(name) then return false end
        if rawget(REALG, name) == nil then return false end
        rawset(REALG, name, nil)
        return true
    end

    -- FRAMES LEAVE NO GLOBAL BEHIND. A named frame is a key on _G. aa/ code names
    -- its frames with random names (AA.FrameName, which records them here), and
    -- this CreateFrame -- the one aa/ modules see -- deletes the frame's global
    -- entries (the name itself and the $parentX children a template made from it)
    -- the moment the frame exists. The frame is held by reference from then on.
    -- Removal only; it never creates or replaces a global.
    Host.ownFrameNames = {}
    local realCreateFrame = REALG.CreateFrame
    if type(realCreateFrame) == "function" then
        NATIVE_FIELDS.CreateFrame = function(ftype, name, ...)
            local f = realCreateFrame(ftype, name, ...)
            if type(name) == "string" and Host.ownFrameNames[name] then
                local n = #name
                local doomed = {}
                for k in pairs(REALG) do
                    if type(k) == "string" and k:sub(1, n) == name then doomed[#doomed + 1] = k end
                end
                for i = 1, #doomed do rawset(REALG, doomed[i], nil) end
            end
            return f
        end
    end
end

-- === Labeled NilName platform primitives (AA.Nil) ===========================
-- One place a developer sees BOTH which unlocker (NilName) and what each op
-- does. boot.lua publishes this to AA.Platform + AA.Nil.
Host.platform = {
    label    = "Nil",
    name     = "nilname",
    secretunwrap = LD.native.secretunwrap,   -- so AA.Platform.secretunwrap exists as a fallback path
}

-- === Labeled semantic ops (AA.Platform.Nav/File/Object/Draw) ================
-- Harvest the native globals into labeled domain sub-tables so a developer can
-- address them as AA.Platform.<Domain>.<Op>. On NilName these names ARE the
-- natives; the globals stay usable unchanged. These point at the SAME function
-- refs. nil-tolerant if a native is absent.
-- Natives are read from NATIVE_ENV (the real _G no longer carries them).
local NE = NATIVE_ENV

Host.platform.Nav = {
    Trace             = NE.TraceLine,
    GetPitch          = NE.GetPitch,
    SetCharacterPitch = NE.SetPitch,   -- NN SetPitch(object,pitch) = character flight pitch
    ClickToMove       = NE.ClickToMove,
    ClickPosition     = NE.ClickPosition,
    LocalPath         = NE.GenerateLocalPath,
}
Host.platform.File = {
    Read      = NE.ReadFile,
    Write     = NE.WriteFile,
    Exists    = NE.FileExists,
    Delete    = NE.DeleteFile,
    MakeDir   = NE.CreateDirectory,
    DirExists = NE.DirectoryExists,
    List      = NE.ListFiles,
}
Host.platform.Object = {
    Manager  = NE.ObjectManager,
    SetFocus = NE.SetFocus,
}
Host.platform.Draw = {
    WorldToScreen   = NE.WorldToScreen,
    -- NilName's name is CameraPosition. V1's adapter read GetCameraPosition,
    -- which does not exist here, so this table held a nil.
    CameraPosition  = NE.CameraPosition or NE.GetCameraPosition,
}

-- V2 ships plaintext. There is no encrypted-delivery pipeline here, so no
-- aacrypto install and no key -- the field exists only so consumers that check
-- for it read a defined nil rather than an undefined global.
Host._cryptoKey = nil

-- === Host.Require -- LOAD FILES OURSELVES, DO NOT USE NATIVE REQUIRE ========
--
-- NilName's native Require AUTO-INJECTS THE RAW HANDLE as the first vararg,
-- discarding whatever the caller passed. Our Host is a PROXY TABLE (the raw
-- handle is userdata whose native methods cannot be overridden by field
-- assignment), so with native Require every module receives the raw handle
-- instead of the proxy -- and every field we set here (name, unlocker,
-- engineUnlocker, caps, defaults, platform, CreateEventFrame) is invisible.
--
-- A raw host handle can lack both unlocker and name, making boot.lua select
-- the unknown adapter and refuse to load. HP reads and auth use other fields
-- and can still work in that state.
--
-- V1 avoided this only as a side effect: its aacrypto layer replaced
-- Host.Require to decrypt framed files, and that replacement happened to pass
-- the proxy through. Removing the crypto block for V2 removed the fix with it.
-- Doing it explicitly here means it does not depend on an unrelated feature.
--
-- This is also the seam encryption hooks into later: Phase 3 wraps THIS
-- function to decrypt, rather than reintroducing native Require.
-- CALLING CONVENTION: the chunk receives (Host, <caller's args...>).
--
-- Every engine module opens `local Host, AA = ...`, because NilName's native
-- Require injected the handle as vararg #1 and the codebase was written around
-- that. The replacement MUST keep injecting a first argument or every module
-- silently shifts by one: bootstrap.lua got Host=AA and AA=nil, and died on
-- "attempt to index upvalue 'AA' (a nil value)".
--
-- We inject the PROXY rather than the raw handle, which is the whole point --
-- see the note above.
-- === DELIVERED SOURCE BEATS DISK ===
--
-- Once AA.Delivery has fetched and decrypted the bundle, every subsequent
-- Require is served from MEMORY. Nothing is written to disk, which is the whole
-- point of encrypted delivery: a customer's install contains the stub and the
-- payload, and nothing else readable.
--
-- DISK IS THE FALLBACK, NOT THE ERROR PATH. A dev deploy has no delivery and
-- reads plaintext exactly as before -- so this file behaves identically on the
-- dev box and in a customer install, and one code path serves both. Making
-- delivery mandatory would mean the thing we test daily is not the thing we
-- ship.
--
-- Ordered delivery-first rather than disk-first on purpose: after an update the
-- disk copy is the STALE one, and preferring it would silently run old code
-- while reporting the new version.
Host.Require = function(self, path, ...)
    -- === RESOLUTION ORDER: PRELOAD -> DELIVERED -> DISK ===
    --
    -- PRELOAD first. tools/bundle_loader.py bakes the ~45 pre-auth modules into
    -- the shipped single file as compiled chunks, so a customer install is ONE
    -- FILE and nothing readable sits on disk before login. Those chunks are
    -- also the only way the download can happen at all: they contain auth,
    -- config, logging and delivery itself, and a file cannot arrive in the
    -- bundle that makes fetching the bundle possible.
    --
    -- === KEYED RELATIVE TO THE BOT ROOT, NOT ABSOLUTELY ===
    --
    -- They used to be keyed by the ABSOLUTE flat path, and that is what pinned
    -- every customer to the flat layout: Host.Require is called with
    -- Host.root .. "aa/core/logging.lua", so the moment Host.root became
    -- per-flavour every lookup missed, fell through to disk, found nothing (a
    -- one-file install has no readable source) and the bot died on the very
    -- file holding the error handler. Baking the root into the key made the
    -- root unchangeable.
    --
    -- Relative keys have no such coupling. AA.Delivery:Source already strips
    -- AA.ROOT for exactly this reason (aa/core/engine_delivery.lua), so this
    -- makes the two halves of "where does source come from" agree.
    --
    -- The absolute key is still tried as a fallback. It costs one table lookup
    -- and it means a loader built before this change still resolves if one is
    -- ever run against this payload.
    local pre = LD.preload
    if pre then
        -- Plain prefix compare, never a gsub pattern: the root is data, and a
        -- path pattern is the wrong tool for stripping a literal prefix.
        local rel = path
        local root = Host.root
        if type(root) == "string" and root ~= ""
            and string.sub(path, 1, #root) == root then
            rel = string.sub(path, #root + 1)
        end
        local chunk = pre[rel] or pre[path]
        if chunk then return chunk(self, ...) end
    end

    local src
    local eng = rawget(Host, "engine")
    local D = eng and eng.Delivery
    if D and D.state == "ready" then
        local ok, delivered = pcall(D.Source, D, path)
        if ok then src = delivered end
    end

    if not src then
        local ok, disk = pcall(ReadFile, path)
        if ok and type(disk) == "string" and disk ~= "" then src = disk end
    end

    if type(src) ~= "string" or src == "" then
        error("Require: cannot read " .. tostring(path), 2)
    end
    local chunk, err = loadstring(src, "@" .. tostring(path))
    if not chunk then
        error("Require: compile failed for " .. tostring(path) .. ": " .. tostring(err), 2)
    end
    -- loadstring compiled the chunk against the client's real _G. Point it at
    -- NATIVE_ENV instead, so a bare `Unlock` / `ObjectPosition` / `_G.TraceLine`
    -- resolves WITHOUT the natives ever having been written to that table.
    if NATIVE_ENV then pcall(setfenv, chunk, NATIVE_ENV) end
    return chunk(self, ...)
end

-- Host is injected as vararg #1 by Require itself, so no second argument here.
Host:Require(Host.root .. "boot.lua")
