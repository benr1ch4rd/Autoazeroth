-- @name Gatherer
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Gathers herb and ore nodes -- flies a route, dives, loots, repeats
-- @icon retail=Professions_Tracking_Ore,classic_beta=Interface\Icons\Trade_Mining
-- @status WIP
--
-- === WHAT THIS IS ========================================================
--
-- V1's herb_and_miner.lua, ported to V2. The GATHERING BODY is unchanged --
-- node detection, the flight/dive approach, the gather cycle, Route Mode,
-- combat yield, the consumable/tea logic are the same code that ships in V1,
-- transliterated to ASCII and otherwise untouched. Every V1 comment below is
-- theirs, including the ones that explain a bug you cannot see any more.
--
-- What changed is only the OUTER WRAPPER, and it is worth being precise about
-- what "only" covers, because it is the part that decides whether this runs:
--
--   1. Registration.  V1 gated on a slug ("__herb_and_miner__") and a global
--                     re-entry flag. V2 registers through AA.API:RegisterScript
--                     and takes its active/inactive state from the four
--                     lifecycle hooks instead of polling the manager.
--   2. Paths.         V1's /scripts/autoazeroth/... became this folder.
--   3. Settings.      AA.Config has no RegisterDefaults in V2, so the shim
--                     carries the default to each :Get instead.
--   4. Teardown.      OnStop drives the same teardown() V1 ran, but now from a
--                     hook rather than an inferred edge, plus a generation
--                     stamp so nothing scheduled outlives the stop.
--
-- === THE AA.* SURFACES THIS FILE NEEDS ===================================
--
-- The first cut of this port shipped with five of these MISSING and warned
-- about it at load, on the reasoning that every call site is guarded so the
-- script could run degraded. That was rejected (owner, 2026-08-01: "herb and
-- miner had full settings, flight control, mounting, item usage... we need to
-- port it all correctly"), and all five were built in 2.53.0:
--
--   AA.Navigation   aa/systems/navigation.lua -- ported for this. Movement and
--                   arrival reporting. Now includes the flying-mount summon.
--   AA.Actions      aa/systems/actions.lua    -- teas / Darkmoon Firewater /
--                   KP items, and Dismount before a node interact.
--   AA.Combat       aa/systems/combat.lua     -- :SetNoPull (defensive-only
--                   while gathering) and :GetRotation (Wild's duel guard).
--   AA.Threat       aa/systems/threat.lua     -- :GetEngagedCount, the combat
--                   yield's "how many are actually on me" signal.
--   AA.Inspector    aa/systems/inspector.lua  -- node-flag descriptor dumps.
--                   Diagnostics only, off by default.
--   AA.SettingsRenderer  aa/ui/settings_renderer.lua -- the settings controls.
--
--   AA.Upkeep, AA.Plugins  named only in V1 comments. Nothing calls them.
--
-- The warnOnce() block further down is KEPT rather than deleted: it is what
-- turns a future regression (a module that fails to load) back into a named
-- log line instead of a feature that silently stops happening.
local Host, AA = ...

local script = AA.API:RegisterScript({
    name = "Gatherer",
    version = "1.0.0",
    author = "AutoAzeroth",
    slug = "gatherer",
    description = "Gathers herb and ore nodes -- flies a route, dives, loots, repeats",
    icon = "retail=Professions_Tracking_Ore,classic_beta=Interface\\Icons\\Trade_Mining",
})
if not script then return end
AA.GathererScript = script

-- Where this script's own files live. A folder script's siblings are not
-- discovered as scripts (docs/script-authoring.md section 3) -- we load them
-- ourselves, from here.
local SELF_DIR = AA.ROOT .. "aa/scripts/gatherer"

pcall(function() Host:Require(SELF_DIR .. "/route_file.lua", AA) end)
-- The Expansion > Zone > Species tree builder. PURE (no WoW API, no config, no
-- frames) so tools/test_gatherer_node_tree.lua can run it offline against the
-- real node data -- see its header. Loaded here, beside route_file.lua, for
-- the same reason: a folder script's siblings are not discovered as scripts.
pcall(function() Host:Require(SELF_DIR .. "/node_tree.lua", AA) end)

local LOG = "Gatherer"

-- === ACTIVE STATE ========================================================
--
-- V1 asked the manager every tick whether its slug was still the active
-- script. V2 does not need to ask: OnStart and OnStop are called for exactly
-- the transitions that poll was inferring, including the two asymmetric cases
-- the docs call out (load while already running fires OnStart immediately;
-- unload while running fires OnStop before OnUnload). So this is a flag the
-- hooks set, and the tick reads.
--
-- _runGen is the generation stamp. Anything scheduled through C_Timer captures
-- it and drops itself if it no longer matches -- the pattern
-- aa/systems/interact.lua uses. OnStop bumps it, which is what makes a stop
-- reach work that was already in the air. Two bugs in this project came from a
-- stop path not reaching something (AA.HaltMovement in 2.48.0, Interact's retry
-- loop in 2.50.2); this is the countermeasure, not an optimisation.
local _running = false
local _runGen = 0

local function isActiveScript()
    return _running == true
end

-- ============================================================
-- ForceTaint_Strong safety helpers. Every raw WoW-API read used by this
-- plugin goes through one of these -- pcall-guarded, never a bare compare on
-- a possibly-secret value.
-- ============================================================
-- MUST BE DECLARED BEFORE safePos/safeId/safeName, and this is not style.
--
-- It used to sit ~55 lines BELOW them, next to the accessor commentary it
-- belongs to. Lua locals are not hoisted: at the point safePos/safeId/safeName
-- were COMPILED, `objPtr` was not yet a declared local, so the name inside them
-- compiled as a GLOBAL lookup -- and the global was never set, because the
-- definition below was `local function objPtr`. All three therefore threw
-- "attempt to call a nil value" the moment they took their native fallback
-- path (owner, 2026-08-04, seeing it at script.lua:129).
--
-- It hid for so long because the fallback is the SECOND half of each accessor:
-- the fast path reads obj.x / obj.id / obj.name off the engine's object table and
-- returns early, and that normally succeeds. Only a stale or despawning entry,
-- whose lazy field no longer resolves, reaches line 129 at all. The zone leash
-- (2.82.0) made that common -- the live scan no longer commits to the first
-- candidate and returns, so it iterates further down the bucket and meets those
-- entries.
--
-- safeExists was always fine: it is declared AFTER the old position, so it
-- captured the real local as an upvalue. Same bug class as the Gui:Tab /
-- `local Tab` forward reference fixed earlier this session.
local function objPtr(obj)
    if type(obj) == "table" then return obj.pointer end
    return obj
end

local function safePos(obj)
    if type(obj) == "table" then
        local x, y, z
        pcall(function() x, y, z = obj.x, obj.y, obj.z end)
        if type(x) == "number" then return x, y, z end
    end
    local ok, x, y, z = pcall(ObjectPosition, objPtr(obj))
    if ok then return x, y, z end
    return nil
end

local function safeId(obj)
    if type(obj) == "table" then
        local i
        pcall(function() i = obj.id end)
        if i ~= nil then return i end
    end
    local ok, id = pcall(ObjectId, objPtr(obj))
    if ok then return id end
    return nil
end

local function safeName(obj)
    if type(obj) == "table" then
        local n
        pcall(function() n = obj.name end)
        if type(n) == "string" and n ~= "" then return n end
    end
    local ok, name = pcall(ObjectName, objPtr(obj))
    if ok and type(name) == "string" then return name end
    return nil
end

-- === THE FOUR ACCESSORS, AND WHY THEY LOOK LIKE THIS =====================
--
-- These take EITHER a raw pointer (what the natives want) OR one of the engine's
-- object tables (what V2's ObjectManager buckets actually contain).
--
-- V1's ObjectManager handed out {object=<pointer>, distance=...} wrappers, so
-- this file was ported calling ObjectExists/ObjectPosition/ObjectName/ObjectId
-- on entry.object. V2's ObjectManager is a READER over the engine's own lists, so a
-- bucket entry IS the engine's object -- a TABLE carrying .x .y .z .name .id .exists
-- .pointer .distance plus its methods.
--
-- Two failures stacked, and each hid the next:
--   1. entry.object was nil on every entry, so safeExists(nil) was false and
--      the scan skipped everything.
--   2. Passing the TABLE straight to the natives does not work either --
--      measured: ObjectPosition(entry) returns nil, while entry.x reads
--      7466.82. So fixing (1) alone still found nothing.
--
-- Net effect: "ESP: 0 nodes in range" in every zone at every altitude, with
-- real ore and herbs sitting in the bucket. Measured while flying route_2395:
-- Tranquility Bloom at d=117 (range gate 200), vertBelow=53 (gate 350), an
-- EXACT name match -- and still reported as nothing.
--
-- Field first, native second. The engine computes these already, they cost no call,
-- and they track the build. The native path stays for a raw pointer.
--
-- objPtr itself is defined ABOVE safePos -- see the note there. It used to live
-- here, which silently broke the three accessors declared before it.

local function safeExists(obj)
    if type(obj) == "table" then
        local v
        pcall(function() v = obj.exists end)
        if v ~= nil then return v and true or false end
    end
    local ok, r = pcall(ObjectExists, objPtr(obj))
    if ok then return r and true or false end
    return false
end

-- ============================================================
-- Ghost-node FLAG filter -- a depleted/tapped-out gather node can linger in
-- ObjectManager for a while (still visible/selectable-looking) before it
-- actually despawns, and the position-based ghost-blacklist below only
-- catches a spot AFTER we've already flown there and failed. This classifies
-- a candidate node from its raw object flags BEFORE we ever commit a flight
-- to it:
--   DynamicFlags   bit 0x10 (NOT_SELECTABLE) -> already looted/tapped
--   GameObjectFlags bit 0x20 (NODESPAWN)      -> currently despawning
-- Prefers the engine's native flag accessors (DynamicFlags(obj) -- same one
-- systems/object_inspector.lua reads for units; ObjectFlags(obj) on
-- unlockers that expose it), falling back to the raw descriptor-offset
-- primitive ObjectField(obj, offset, DWORD) this engine already uses
-- elsewhere (systems/fishing.lua's animation-flag fallback) when a named
-- accessor isn't available. ForceTaint_Strong throws on arithmetic/bitops
-- over a secret value, so every read AND every bit.band is pcall-guarded;
-- an unreadable/secret/error result FAILS OPEN (treated as "not depleted")
-- so we never skip a real node we simply couldn't classify this tick.
-- ============================================================
local FLAG_DWORD = 3 -- ObjectField cast type (see MD/03-api/aa-api-reference.md "Lua Data Types")
-- MEASURED 2026-07-16 via the /aanodeflags probe (Inspector:DumpDescriptors +
-- DiffDescriptors), NOT guessed -- the two previous guesses (0x14/0x10) were
-- reading the wrong field and false-positived on LIVE nodes. Diffing a node's
-- raw descriptors across a CONFIRMED gather (fresh -> depleted) gave, identically
-- for a HERB (Tranquility Bloom 516932) and an ORE (Brilliant Silver 523295):
--   off=0x094  before=0x00008000  after=0x00008010  xor=0x10  <- NOT_SELECTABLE
--   off=0x110  before=0x00000001  after=0x00000000  xor=0x01
--   off=0x114  before=0x00000011  after=0x00000013  xor=0x02  (TRANSIENT)
--   off=0x1A8  before=0x00044000  after=0x00244000  xor=0x200000
-- 0x114 reverted by t+1/t+3 (a momentary "being looted" state) -> ruled out.
-- 0x094/0x110/0x1A8 persisted at t+0, t+1 AND t+3. We use 0x094 bit 0x10: it's
-- the only persistent candidate that also carries the documented NOT_SELECTABLE
-- semantic, and it reads CLEAR on a fresh node / SET the instant it's gathered.
-- The named natives (DynamicFlags/GameObjectFlags/ObjectFlags) did NOT change at
-- all across the transition -- they don't read this field on this build, which is
-- exactly why they false-positived. Read the RAW descriptor only.
local OFFSET_DYNAMIC_FLAGS = 0x094
local DEPLETED_DYNFLAG_NOT_SELECTABLE = 0x10

-- bit.band without assuming a bit lib is present (mirrors core/wow_compat.lua's
-- local `bandy` helper -- kept self-contained here rather than exported, to
-- avoid touching that file). Returns nil (never throws) on any bad input.
local function safeBand(a, b)
    if type(a) ~= "number" or type(b) ~= "number" then return nil end
    local ok, r = pcall(function()
        if type(bit) == "table" and bit.band then return bit.band(a, b) end
        local res, bitv = 0, 1
        while bitv <= a and bitv <= b do
            if (a % (bitv * 2)) >= bitv and (b % (bitv * 2)) >= bitv then res = res + bitv end
            bitv = bitv * 2
        end
        return res
    end)
    if ok then return r end
    return nil
end

-- Reads the RAW descriptor dword at `offset` off `obj`. Deliberately does NOT
-- consult the named natives (DynamicFlags/GameObjectFlags/ObjectFlags): the
-- /aanodeflags probe proved none of them change when a node is gathered, i.e.
-- they don't read this field on this build -- trusting them is what produced the
-- two earlier false-positive rounds. Returns a plain number, or nil if
-- unreadable (secret value, missing accessor, or any thrown error).
-- MEASURED 2026-08-04 (agent bridge, Eversong Woods, live objects). This
-- function could never read a single byte before today, for TWO independent
-- reasons, and each hid the other:
--
--   1. It was handed an engine OBJECT TABLE. Every Object* native on this build
--      rejects a table and returns nil -- measured on the same handle:
--        ObjectName(tbl)=nil        ObjectName(ptr)="Orb of Translocation"
--        GameObjectType(tbl)=nil    GameObjectType(ptr)=22
--      So the pointer is mandatory. objPtr() above already extracts it.
--   2. `ObjectDescriptor` DOES NOT EXIST on this build (type()=="nil"), and
--      neither does the `FLAG_DWORD` constant -- so the fallback ran as
--      ObjectField(tbl, offset, nil), three wrong arguments at once.
--
-- What actually works, measured on a live Lightfused Brilliant Silver:
--      ObjectField(ptr, 0x094)     -> nil     (no type arg: unreadable)
--      ObjectField(ptr, 0x094, 0)  -> 32784   (0x8010)
--      ObjectField(ptr, 0x094, 1)  -> 16      (narrow read of the same field)
-- Types 2/3/6/7/8 return the same dword as 0. We ask for 0 first and accept
-- any other type that answers, so a build that renumbers them still reads.
-- (The candidate list is a literal rather than a hoisted local purely because
-- this file is at PUC-Lua 5.1's 200-locals-per-chunk ceiling.)
local function readObjectFlags(obj, offset)
    if obj == nil then return nil end
    local ptr = objPtr(obj)
    if ptr == nil then return nil end
    -- THE COMPARISON GOES INSIDE THE PCALL THAT READS.
    --
    -- This used to pcall only the read and then test `v == nil` outside it,
    -- with the issecretvalue() guard two lines further down still. Under this
    -- build's ForceTaint_Strong a descriptor read can come back SECRET, and
    -- COMPARING a secret is what throws -- so the guard sat behind the very
    -- comparison it was there to protect, and the error escaped the pcall into
    -- the gatherer's tick. Reading is safe; touching is not.
    --
    -- (No new file-scope locals: this chunk is at the 200-locals ceiling.)
    local n
    local function grab(get)
        n = nil
        local ok = pcall(function()
            local raw = get()
            local isv = (AA.Native and AA.Native.issecretvalue) or (AA.Host and AA.Host.issecretvalue)
            if type(isv) == "function" and isv(raw) then
                return
            end
            if raw == nil then return end
            n = tonumber(raw)
        end)
        return ok and n ~= nil
    end

    if type(ObjectDescriptor) == "function" then
        if grab(function() return ObjectDescriptor(ptr, offset) end) then
            return n
        end
    end
    if type(ObjectField) == "function" then
        for _, ft in ipairs({ 0, 2, 3, 6, 7, 8 }) do
            if grab(function() return ObjectField(ptr, offset, ft) end) then
                return n
            end
        end
    end
    return nil
end

-- Depleted == descriptor 0x094 has NOT_SELECTABLE (0x10) set. See the measured
-- evidence at OFFSET_DYNAMIC_FLAGS above: fresh reads 0x00008000 (bit clear),
-- gathered reads 0x00008010 (bit set), identically for herb and ore, and it
-- stays set. Unreadable -> nil -> false (fail-open: never skip a node we simply
-- couldn't classify).
-- Depleted = "no longer gatherable".
--
-- The engine's OWN FLAG FIRST, raw offsets only as a fallback (owner, 2026-08-03).
-- An engine gameobject carries `lootable` / `canLoot` already computed -- probed
-- live on a real Refulgent Copper node: lootable=true canLoot=true. A depleted
-- node reads false. That is the engine's own answer, so it tracks the build;
-- the offset path below is a fixed byte offset into the object and goes wrong
-- silently the moment Blizzard moves a field.
--
-- Order matters. The offset read is kept -- not deleted -- because it is the
-- only signal available if a future build stops populating these fields, and
-- because it distinguishes NOT_SELECTABLE specifically. But it must never
-- OVERRIDE the engine's own flag: an unreadable/garbage offset must not
-- declare a live node depleted and make the bot skip real ore.
--
-- Both reads are pcall-guarded and each defaults to "not depleted" when it
-- cannot be read. That polarity is deliberate: a wrong "not depleted" costs one
-- wasted approach, which the interact retry then abandons. A wrong "depleted"
-- makes the bot ignore a node it should have mined, silently, forever.
-- ORDER REVERSED AGAIN, 2026-08-04, ON A MEASUREMENT (not a theory).
--
-- The 2026-08-03 change put the engine's `lootable`/`canLoot` FIRST and made it
-- authoritative ("if seen then return not flag"). That is what produced the
-- reported false abandons -- two live nodes called depleted inside 36s:
--
--   23:58:03  arrival rescan - Sanguithorn 516934 flags show it's already
--             depleted/despawning (ghost node) - skipping
--   23:58:39  Umbral Tin 523288 is depleted/despawning (flags) - abandoning
--
-- Why it false-positives, measured live on the agent bridge:
--   * `lootable` is the engine's cached ObjectLootable (aa/utils/objects.lua:2260,
--     0.5s cache) -- and ObjectLootable returns nil for EVERY object on this
--     build, table or pointer. So the true/false it yields is not a read of
--     the node's gather state at all. (See the 2026-10-31 note at
--     nodeCurrentlyLootable on what that nil may have been.)
--   * It is NOISY AT RANGE. The SAME node id, two passes apart:
--        Tranquility Bloom 516932  d=177  lootable=false   <- live, not gathered
--        Tranquility Bloom 516967  d=176  lootable=true    <- live, not gathered
--     A node detected at the divert radius therefore reads "depleted" on a
--     coin-flip. Meanwhile chairs, stools and Orbs of Translocation at 900+ yd
--     all read lootable=true, which no one would call a loot state.
--
-- The RAW DESCRIPTOR, by contrast, was measured tracking depletion exactly,
-- distance-independently, across two real gathers the owner performed while
-- this was being written:
--     Refulgent Copper 523281        d=2    0x8000 -> (owner mines it) -> 0x8010
--     Lightfused Tranquility Bloom   d=176  0x8000 -> (owner picks it) -> 0x8010
--     Orbs / Runestones / swarms at 190-990 yd: 0x8000, never the bit.
-- Bit 0x10 of 0x094 is set exactly when the node has been taken. It only
-- started working today because readObjectFlags above was fixed (it was being
-- handed a table, and ObjectDescriptor/FLAG_DWORD do not exist here) -- which
-- is also why the offset path looked dead and lootable looked like the only
-- option on 2026-08-03.
--
-- So: descriptor first and authoritative. `lootable` is KEPT, not deleted, but
-- demoted to a POINT-BLANK-ONLY fallback used only when the descriptor cannot
-- be read at all -- at 2 yd it was measured flipping correctly with the gather
-- (loot=true -> loot=false), so it is worth something there and nothing at
-- range. Everything else still fails open ("not depleted"): a wrong "not
-- depleted" costs one wasted interact; a wrong "depleted" silently skips real
-- ore, which is the bug we are fixing.
-- (12 yd is inlined below rather than hoisted to a named local purely because
-- this file sits at PUC-Lua 5.1's 200-locals-per-chunk ceiling.)
local function isNodeDepletedInner(obj)
    -- CLASSIC: "not interactable right now" -- the measured 0x8000 flag, which
    -- means a loot window is open on this object. Either way we must not fire
    -- an interact this instant. See AA._HerbMinerClassic.gatherableNow.
    -- Note this is a narrower claim than the function's name: real depletion on
    -- these builds is the object LEAVING the object manager, which needs no
    -- test because a vanished object is never a candidate.
    -- The retail bit-0x10 test below is NOT used there: that bit is clear on
    -- every object on 1.60, so it would answer "never depleted" forever.
    -- MEASURED 2026-09-22, GUID-locked, on an uncontested Copper Vein: a node
    -- reading 0x094 = 0 / lootable = false / canLoot = false was mined for real
    -- loot ("You receive loot: [Copper Ore]", "[Rough Stone]"). So a CLEARED
    -- 0x8000 bit does NOT mean "cannot be gathered" -- it means a loot window is
    -- open on the object, OURS OR ANOTHER PLAYER'S, and it re-arms the moment
    -- that window closes (same vein, mined once, read 0x8000 again immediately
    -- afterwards and was still standing).
    --
    -- Answering "depleted" here is therefore actively destructive, and not by
    -- one tick: EVERY caller treats a true as a ghost node and punishes the
    -- SPOT with a 60s GATHERED_UNCONFIRMED_TTL position blacklist. A vein that
    -- was merely mid-loot -- including mid-OUR-loot, one tick after our own
    -- cast succeeds -- got locked out for a minute, which discards exactly the
    -- remaining uses this whole multi-mine path exists to collect. That defeats
    -- the 6s regatherTTL completely, one layer further down than anyone looked.
    --
    -- So: NEVER depleted on this lineage. Real depletion here is the object
    -- LEAVING the object manager, and that needs no flag test -- measured twice,
    -- start to finish: every field zeroes in a SINGLE tick (0x090, the entry id,
    -- 1731 -> 0; ObjectExists true -> false) and the object is gone from the
    -- manager ~1s later. A vanished object is never a candidate.
    --
    -- The flag still earns its keep, but at HARVEST time only -- see
    -- nodeCurrentlyLootable, which runs immediately before ObjectInteract where
    -- being wrong costs one tick instead of 60 seconds of blacklist.
    if AA._HerbMinerClassic.noFlight() then
        return false
    end
    local dyn = readObjectFlags(obj, OFFSET_DYNAMIC_FLAGS)
    if dyn then
        local hit = safeBand(dyn, DEPLETED_DYNFLAG_NOT_SELECTABLE)
        return (hit ~= nil and hit ~= 0)
    end

    if type(obj) == "table" then
        local dist, flag, seen
        pcall(function() dist = obj.distance end)
        if type(dist) == "number" and dist >= 0 and dist <= 12 then
            pcall(function()
                local v = obj.lootable
                if v == nil then v = obj.canLoot end
                if v ~= nil then seen = true; flag = v and true or false end
            end)
            if seen then return not flag end
        end
    end
    return false
end

-- Public entry point: outer pcall is belt-and-suspenders on top of the
-- already-guarded reads above -- ANY failure classifying this node (thrown
-- error, unreadable flags, secret value) returns false ("not depleted"), the
-- fail-open contract this filter must honor.
-- RE-ENABLED 2026-07-16 on the MEASURED offset (0x094 bit 0x10 -- see the
-- evidence block at OFFSET_DYNAMIC_FLAGS). It was disabled twice before because
-- both offsets were GUESSED (0x14/0x10) and read a field that has the bit set on
-- LIVE nodes, so the gatherer skipped nodes it could see were fine. The probe
-- settles it: a fresh node reads the bit CLEAR, so a live node can no longer
-- trip this. Still fail-open, and a skip only earns the SHORT
-- GATHERED_UNCONFIRMED_TTL ghost-blacklist (never a permanent one), so even a
-- hypothetical misread comes back into rotation on the next lap rather than
-- being lost.
local function isNodeDepleted(obj)
    local ok, depleted = pcall(isNodeDepletedInner, obj)
    if not ok then return false end
    return depleted == true
end

-- ESP icon for a node def: the icon of the first item it yields, so a Copper
-- node shows copper ore. Memoised on the def's own key because the ESP pass
-- calls this for every drawn node every pass and C_Item.GetItemIconByID is a
-- real lookup. `false` is cached alongside real answers so an item whose icon
-- will not resolve is not re-queried forever.
--
-- DELIBERATELY a field of AA inside a do-block, not two file-level locals. This chunk
-- sits at the PUC-Lua 5.1 ceiling of 200 locals in the main function -- adding
-- the pair as locals overflowed it and refused to compile. The do-block keeps
-- the cache as an upvalue (still private) while the function itself costs no
-- main-chunk local slot, the same shape startGatherApproach already uses.
do
    local iconCache = {}
    function AA.GathererEspIcon(nodeDef)
        if type(nodeDef) ~= "table" then return nil end
        local key = nodeDef.key or nodeDef.name
        if key == nil then return nil end
        local cached = iconCache[key]
        if cached ~= nil then
            if cached == false then return nil end
            return cached
        end
        local icon
        -- An explicit def-level icon wins, so a def can override the
        -- item-derived one (Rich Soil yields seeds, whose icon says nothing
        -- about the soil).
        if nodeDef.icon then
            icon = nodeDef.icon
        else
            local itemId = nodeDef.items and nodeDef.items[1]
            if itemId then
                pcall(function()
                    local f = C_Item and C_Item.GetItemIconByID
                    if f then icon = f(itemId) end
                end)
            end
        end
        icon = AA.UnwrapNum(icon) or icon
        if type(icon) ~= "number" and type(icon) ~= "string" then
            iconCache[key] = false
            return nil
        end
        iconCache[key] = icon
        return icon
    end
end

-- ============================================================
-- Live-position sanity guard (Bug 2) -- a node's live ObjectManager position
-- occasionally reads back as (0,0,0), or another wildly-wrong value (a
-- transient ObjectManager/read-layer glitch, not a real node move -- gathering
-- nodes don't teleport). Blindly handing a read like that straight to
-- Navigation:MoveTo/AA.Flight:StartFlight as a gather-approach destination
-- sent the bot flying 8700+ yards toward the map origin chasing dest
-- (0,0,0) after a failed-gather retry re-read the node's position. EVERY
-- place a gather approach/flight destination is taken from a node's LIVE
-- position must be guarded through this first.
--
-- `refX/refY/refZ` (optional) = the last-known-good position for this same
-- node/target (e.g. Gather.targetPos) -- if given, a read that jumped more
-- than MAX_NODE_POS_JUMP yards from it is ALSO rejected: a real node
-- standing still can never legitimately move that far between two reads of
-- the SAME handle/spot.
-- ============================================================
local MAX_NODE_POS_JUMP = 300 -- yd; a live re-read of a node we were already tracking should never move farther than this between reads
local function isValidLivePos(x, y, z, refX, refY, refZ)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return false end
    -- Non-finite guard (NaN/inf) -- a NaN self-compare is always false, so a
    -- garbage float can slip past a naive numeric check otherwise.
    if x ~= x or y ~= y or z ~= z then return false end
    local huge = math.huge
    if x == huge or x == -huge or y == huge or y == -huge or z == huge or z == -huge then return false end
    if x == 0 and y == 0 and z == 0 then return false end
    if type(refX) == "number" and type(refY) == "number" and type(refZ) == "number" then
        local dx, dy, dz = x - refX, y - refY, z - refZ
        local dist = (dx * dx + dy * dy + dz * dz) ^ 0.5
        if dist > MAX_NODE_POS_JUMP then return false end
    end
    return true
end

-- GetItemIcon returns a fileID (or nil on failure) -- used both for the ESP
-- node dots and for the herb/ore checkbox label icons.
local function safeItemIcon(itemId)
    if not itemId then return nil end
    local ok, icon = pcall(GetItemIcon, itemId)
    if ok and icon then return icon end
    return nil
end

local _warned = {}
local function warnOnce(key, msg)
    if _warned[key] then return end
    _warned[key] = true
    AA.Log:Warn(LOG, msg)
end

-- ============================================================
-- Feature availability -- degrade gracefully instead of erroring.
-- ============================================================
local HAVE_NAV = AA.Navigation ~= nil
local HAVE_ACTIONS = AA.Actions ~= nil
local HAVE_OM = AA.ObjectManager ~= nil
local HAVE_MAP = C_Map ~= nil and C_Map.GetWorldPosFromMapPos ~= nil and type(CreateVector2D) == "function"
-- Avoid Caves used to depend on AA.AANavClient:RequestPlanLanding (an async
-- nav-server round trip) -- on some setups that query never resolves, which
-- silently blocked EVERY divert forever ("flies past all nodes"). Avoid
-- Caves is now a local, synchronous upward TraceLine raycast from the node
-- (see raycastIsIndoor below) with no server dependency at all, so it only
-- needs the native TraceLine global.
local HAVE_TRACELINE = type(TraceLine) == "function"
local HAVE_WRITEFILE = type(WriteFile) == "function"
local HAVE_NOPULL = AA.Combat ~= nil and type(AA.Combat.SetNoPull) == "function"

if not HAVE_NAV then warnOnce("nav", "AA.Navigation not found, so gathering movement and treasure routes are disabled.") end
if not HAVE_ACTIONS then warnOnce("actions", "AA.Actions not found, so tea drinking is disabled.") end
if not HAVE_OM then warnOnce("om", "AA.ObjectManager not found, so node scanning and ESP are disabled.") end
if not HAVE_MAP then warnOnce("map", "C_Map.GetWorldPosFromMapPos not found, so treasure routes are disabled.") end
if not HAVE_TRACELINE then warnOnce("traceline", "TraceLine not found, so Avoid Caves is disabled (nodes won't be indoor-checked).") end
if not HAVE_WRITEFILE then warnOnce("writefile", "WriteFile not found, so the persistent underground/cave blacklist won't survive a reload or relog this session.") end
if not HAVE_NOPULL then warnOnce("nopull", "AA.Combat:SetNoPull not found, so defensive-only mode is unavailable; the rotation could auto-pull out of combat while gathering.") end

-- V2 PORT: three more surfaces the V1 body calls that V2 does not have. Every
-- one of their call sites is already guarded (`if AA.Inspector and ...`) or
-- pcall'd in the code below, so none of them can break the load -- but a
-- feature silently not happening is worse than a feature that says why it
-- isn't, which is what warnOnce exists for. Named individually rather than as
-- one lumped message so the log line points at the exact thing to build next.
if not AA.Threat then
    warnOnce("threat", "AA.Threat not found. Combat yield can't count engaged attackers, so it falls back to its coarser in-combat check.")
end
if not AA.Inspector then
    warnOnce("inspector", "AA.Inspector not found, so node-flag descriptor dumps are disabled. Diagnostics only; gathering is unaffected.")
end
if not AA.SettingsRenderer then
    warnOnce("settingsrenderer", "AA.SettingsRenderer not found, so the settings panel can't draw its controls. Every setting still applies at its default; edit them via AA.Config key 'herbminer.*'.")
end

-- Defensive-only / no-pull mode (see AA.Combat:SetNoPull in systems/combat.lua):
-- while WE'RE actively gathering, the rotation must never pick a fight on its
-- own -- it may only fight back once AA.Threat confirms a mob is genuinely
-- attacking the player, or the player manually tabs a target themselves. ON
-- whenever this script is actually driving (AA.running + enable_gather), OFF
-- the instant either stops (gatherFullReset) or the script deactivates (teardown)
-- -- never left on for other consumers/contexts.
-- Rotation suppression now goes through AA.RotationControl, never to AA.Combat
-- directly -- see aa/systems/rotation_control.lua for why the seam exists.
-- Kept as a local wrapper so the ~4 call sites below read unchanged.
local function setNoPull(on)
    local RC = AA.RotationControl
    if not RC then return end
    if on then RC:Disable() else RC:Enable() end
end

-- Gathering with NO rotation loaded is a legitimate way to run this script --
-- but a SILENT one is how "why did it just die" happens. Said once, by name,
-- at start, so the log carries the reason a run never fought back.
local function warnIfUndefended()
    local RC = AA.RotationControl
    if RC and not RC:IsAvailable() then
        warnOnce("undefended", "No rotation loaded, so gathering will not fight back if attacked.")
    end
end

-- Airborne = actually flying (native flying-mount check) OR in flight form
-- (the bird -- still flying). Grounded = travel form (the stag, dazed/knocked
-- down out of flight) or plain dismounted humanoid -- either way we couldn't
-- escape and need to fight. Every read pcall/SafeBool-guarded. Defined this
-- early (rather than down in the Combat Yield section that originally owned
-- it) because the node-detection scan gate (passesScanGate, below) also
-- needs to know airborne-vs-grounded to pick its vertical tolerance.
local function isAirborne()
    if AA.SafeBool(false, IsFlying) then return true end
    local ok, form = pcall(function()
        if AA.Unit and AA.Unit.Form then return AA.Unit.Form("player") end
        return nil
    end)
    if ok and form == "flight" then return true end
    return false
end

-- CONFIRMED-GROUNDED (Fix 1 - don't fire the harvest interact until we're
-- actually standing on the ground). Deliberately NOT just `not isAirborne()`:
-- isAirborne() defaults an unreadable IsFlying to "not airborne" (the right
-- fail-safe direction for the scan gate / combat-yield callers that already
-- use it), which is the WRONG direction for an interact gate - an interact
-- must never fire on an uncertain read, so every check here defaults toward
-- "still airborne/falling" on failure instead. Covers both:
--   IsFlying()  - actual flight (mount or Travel/flight form)
--   IsFalling() - mid-fall (e.g. just dismounted, knocked off a ledge, or a
--                 dive/landing that hasn't actually touched down yet) -
--                 isAirborne() alone doesn't check this at all, so a plugin
--                 that only gated on isAirborne() could still interact while
--                 physically dropping through the air.
-- A secret/errored/missing read on EITHER check -> treated as NOT grounded
-- (AA.SafeBool default = true = "assume still airborne/falling"), per
-- ForceTaint_Strong: never risk a mid-air interact on a bad read.
-- Position-stability fallback (Bug 3): on some landings IsFlying/IsFalling
-- keeps reading truthy (airborne/falling) forever with nothing to clear it --
-- a slope/ledge landing, or the read itself simply stuck under
-- ForceTaint_Strong -- so the checks above alone never return true. Without
-- this, that held the interact for the full 8s hard timeout (see
-- GATHER_GROUND_HOLD_HARD_TIMEOUT below) before falling through to a retry
-- that could itself go on to re-read a bad node position (Bug 2). If the
-- player's position has been essentially unchanged (X/Y/Z delta ~0) for
-- GROUND_STABILITY_HOLD_SECS, that's proof we're standing still ON
-- something solid -- a genuinely still-falling/still-flying player's
-- position is never stable that long -- so trust it over a stuck
-- airborne/falling read. Mirrors the existing job-level
-- GATHER_GROUND_HOLD_STATIONARY_SECS concept in the gather sub-state below,
-- but lives INSIDE isConfirmedGrounded() itself so it resolves the hold
-- faster (1.5s vs. the job-level fallback's 3s/8s) and benefits every
-- caller, not just the one gather sub-state. Requires GENUINE sustained
-- stability (reset the instant real movement is seen), never just one tick,
-- so an actual still-descending fall never gets short-circuited.
local GROUND_STABILITY_HOLD_SECS = 1.5   -- seconds of near-zero movement before trusting "grounded" over a stuck airborne/falling read
local GROUND_STABILITY_MOVE_EPS = 0.5    -- yd; position delta below this between checks counts as "stationary" (same epsilon as GATHER_GROUND_HOLD_MOVE_EPS below)
local _groundStability = { pos = nil, since = nil }

local function isConfirmedGrounded()
    local flying = AA.SafeBool(true, IsFlying)
    local formOk, form = pcall(function()
        if AA.Unit and AA.Unit.Form then return AA.Unit.Form("player") end
        return nil
    end)
    local falling = AA.SafeBool(true, IsFalling)

    if not flying and formOk and form ~= "flight" and not falling then
        -- Clean, unambiguous grounded read on every signal -- no need for the
        -- stability fallback. Reset its tracking so a later genuine takeoff
        -- can't reuse a stale "was stable" window.
        _groundStability.pos = nil
        _groundStability.since = nil
        return true
    end

    -- At least one signal above reads (or failed to read) as
    -- airborne/falling/unknown -- fall back to position stability before
    -- giving up and reporting not-grounded.
    local px, py, pz
    if HAVE_OM and AA.ObjectManager.GetPlayerPosition then
        pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    end
    if px then
        local now = GetTime()
        local prev = _groundStability.pos
        if prev then
            local dx, dy, dz = px - prev.x, py - prev.y, pz - prev.z
            local moved = (dx * dx + dy * dy + dz * dz) ^ 0.5
            if moved > GROUND_STABILITY_MOVE_EPS then
                _groundStability.pos = { x = px, y = py, z = pz }
                _groundStability.since = now
            end
        else
            _groundStability.pos = { x = px, y = py, z = pz }
            _groundStability.since = now
        end
        if _groundStability.since and (now - _groundStability.since) >= GROUND_STABILITY_HOLD_SECS then
            return true -- position genuinely stable long enough -> trust it over the stuck sensor read
        end
    else
        -- Can't even read a position to judge stability -> fail toward "not
        -- grounded", the original safe default; don't let a stale stability
        -- window survive an unreadable-position gap.
        _groundStability.pos = nil
        _groundStability.since = nil
    end

    return false
end

-- ============================================================
-- Route Mode data -- ALREADY-OPTIMIZED (dedupe + nearest-neighbor + 2-opt)
-- node routes per zone, shipped as a separate sibling file (no @plugin
-- header, so the plugin manager ignores it) that just sets a global table:
--   AA.HerbminerRoutes = { [mapID] = { all={{x,y},...}, herb={...}, ore={...} } }
-- Loaded once at plugin load; if it's missing/invalid, Route Mode
-- feature-flags itself off and falls back to the existing live-scan behavior.
-- ============================================================
-- [Route data inlined from herb_and_miner_nodes.lua for the single-file
--  marketplace build. Regenerate via the Route Optimizer, then re-inline.]
-- Auto-generated by the Route Optimizer plugin from live GatherMate data.
-- Real-world-yard clustering (80yd) + multi-start NN / 2-opt / Or-opt tour.
-- Do not hand-edit; re-run Route Optimizer to regenerate. x,y are map%.
AA.HerbminerRoutes = {
 [2393]={
all={{33.57,43.23},{33.82,35.49},{27.92,27.53},{26.65,50.07},{21.45,58.67},{18.95,74.60},{22.70,87.70},{35.52,92.45},{53.29,92.50},{64.50,93.21}},
herb={{33.57,43.23},{33.82,35.49},{27.92,27.53},{26.65,50.07},{21.45,58.67},{18.95,74.60},{22.70,87.70},{35.52,92.45},{53.29,92.50},{64.50,93.21}},
ore={},
},
 [2395]={
all={{62.85,24.05},{64.87,22.26},{64.32,19.67},{63.14,16.43},{61.65,20.01},{59.95,18.40},{58.38,17.06},{60.45,15.05},{58.76,14.08},{57.28,12.47},{56.48,15.66},{54.38,13.62},{43.60,13.20},{42.34,9.76},{41.60,7.55},{39.76,7.35},{39.22,10.48},{37.14,9.61},{35.58,13.64},{38.46,13.58},{40.70,13.40},{40.23,16.24},{40.47,18.79},{41.70,20.30},{42.83,17.85},{43.50,20.40},{42.52,23.82},{39.85,21.47},{37.76,21.39},{37.37,17.95},{35.95,16.40},{35.12,20.25},{35.60,23.60},{38.71,23.44},{40.73,26.38},{42.57,28.48},{42.22,31.86},{40.10,30.36},{40.80,33.62},{41.84,35.86},{43.50,37.92},{43.54,40.15},{45.13,38.17},{46.63,40.30},{48.53,39.39},{48.07,36.77},{47.57,34.07},{51.96,37.06},{53.41,35.45},{55.09,37.85},{56.32,35.78},{58.68,37.71},{60.29,37.22},{62.29,36.55},{61.77,39.73},{59.40,40.35},{59.07,44.51},{61.46,44.65},{60.97,47.30},{60.53,49.05},{57.76,47.87},{55.65,45.29},{56.62,42.83},{54.88,42.62},{52.49,42.02},{50.87,39.48},{49.26,42.19},{47.57,43.53},{48.47,46.34},{50.55,46.60},{49.39,49.56},{46.91,50.95},{46.06,54.06},{45.84,56.86},{45.93,59.40},{44.57,60.46},{42.53,60.55},{42.77,57.68},{42.59,55.02},{44.00,54.82},{43.55,51.70},{44.88,48.73},{44.77,44.19},{41.92,44.60},{41.84,42.52},{40.04,39.44},{38.93,35.28},{37.04,36.61},{37.43,39.44},{37.90,41.80},{39.20,45.00},{37.57,45.80},{34.93,43.57},{34.83,46.32},{35.94,48.61},{37.32,48.48},{39.70,48.95},{40.64,46.99},{41.44,49.54},{40.95,53.12},{40.44,55.54},{39.86,58.66},{38.03,57.22},{37.74,54.07},{38.27,51.51},{36.00,51.62},{32.94,50.79},{33.90,54.10},{36.15,56.63},{34.70,61.45},{34.64,64.44},{33.51,66.69},{36.53,68.28},{35.50,71.62},{36.34,75.22},{34.26,77.71},{35.17,81.41},{35.00,85.75},{34.15,88.82},{29.73,91.39},{30.26,94.14},{32.45,92.35},{33.74,92.58},{34.35,90.97},{42.11,89.03},{41.66,84.81},{40.20,83.47},{38.03,82.95},{37.23,79.69},{39.08,79.54},{39.16,76.84},{38.36,73.92},{38.69,71.10},{39.84,68.43},{41.21,69.94},{42.63,70.99},{40.75,73.52},{42.65,75.04},{41.76,78.19},{44.15,78.50},{45.56,76.73},{47.73,74.85},{46.10,74.10},{44.98,72.62},{45.95,70.20},{44.08,67.55},{41.90,66.96},{38.87,64.57},{36.98,64.21},{37.51,61.01},{41.14,62.73},{42.50,64.09},{44.48,63.48},{46.13,65.33},{46.81,62.69},{49.35,63.40},{50.16,59.21},{48.00,58.77},{48.40,54.50},{50.40,54.30},{52.77,58.61},{55.18,57.81},{56.53,57.69},{53.49,54.82},{51.77,52.20},{52.00,49.10},{53.58,47.23},{54.16,50.95},{55.57,52.83},{57.33,51.46},{57.70,54.65},{59.83,57.15},{60.56,59.65},{58.28,60.60},{55.93,61.90},{53.49,61.50},{51.32,63.88},{50.40,65.90},{53.84,64.28},{55.10,65.47},{55.60,68.20},{53.51,68.06},{54.65,70.55},{55.55,72.96},{56.70,71.01},{57.90,73.88},{56.74,77.04},{55.96,79.38},{54.31,76.67},{52.70,73.65},{51.33,72.21},{51.70,68.97},{49.30,69.70},{48.77,71.85},{50.19,74.37},{49.72,77.52},{47.93,78.55},{46.64,80.71},{47.20,83.30},{44.38,83.84},{44.18,86.23},{45.19,87.66},{47.03,89.87},{47.53,86.03},{49.88,84.36},{49.38,81.29},{51.72,80.65},{53.72,81.57},{52.23,84.07},{53.14,87.02},{55.56,84.72},{56.50,86.78},{62.20,86.50},{62.70,80.40},{61.10,77.75},{59.40,80.65},{59.06,76.55},{60.28,74.99},{59.34,71.29},{61.56,71.92},{61.60,68.72},{63.45,67.72},{60.68,66.21},{58.18,66.33},{58.96,64.43},{61.04,62.86},{62.42,64.68},{63.30,62.37},{62.45,59.35},{62.28,56.29},{60.73,54.62},{60.39,51.78},{63.03,52.72},{66.30,51.10},{65.40,49.05},{63.45,48.83},{63.83,43.05},{64.20,38.45},{67.11,39.27},{66.55,35.46},{64.76,34.54},{62.31,33.41},{64.60,31.10},{66.30,31.60},{65.55,28.60},{65.11,25.90},{63.13,28.27},{61.53,30.42},{61.45,27.90}},
herb={{41.92,44.60},{41.84,42.52},{44.77,44.19},{43.54,40.15},{43.50,37.92},{45.21,37.68},{46.32,40.03},{47.57,34.07},{48.07,36.77},{48.69,39.52},{49.53,42.31},{47.43,43.63},{48.27,46.78},{50.55,46.60},{52.00,49.10},{53.56,46.60},{55.81,46.14},{54.05,50.93},{53.49,54.82},{55.41,53.18},{57.70,54.65},{57.67,51.46},{57.54,48.27},{60.36,49.19},{60.63,51.84},{60.76,54.32},{59.93,57.07},{60.66,59.41},{62.60,59.23},{62.36,56.27},{63.04,52.76},{63.43,48.80},{60.88,46.90},{61.77,44.13},{58.92,43.99},{56.77,42.69},{54.88,42.62},{52.39,41.83},{50.81,39.28},{51.96,37.06},{53.41,35.45},{55.09,37.85},{56.32,35.78},{58.33,37.83},{59.16,39.95},{60.54,37.42},{61.73,39.60},{62.36,36.29},{62.39,32.64},{65.14,33.80},{66.70,35.36},{66.30,31.60},{64.60,31.10},{65.47,28.83},{65.34,26.03},{63.13,28.27},{62.93,23.48},{65.10,22.03},{64.31,19.54},{63.12,15.75},{60.47,15.12},{58.92,14.13},{57.41,12.46},{54.37,13.27},{43.60,13.20},{42.34,9.76},{41.60,7.55},{39.58,7.29},{37.17,9.40},{39.43,10.52},{38.46,13.58},{40.70,13.40},{40.23,16.24},{40.47,18.79},{41.70,20.30},{42.65,17.54},{43.50,20.40},{42.52,23.82},{39.85,21.47},{37.88,20.90},{37.59,17.36},{35.47,13.28},{35.10,16.43},{34.74,21.00},{35.60,23.60},{40.73,26.38},{42.57,28.48},{42.30,31.57},{39.65,30.42},{40.06,33.21},{41.80,35.80},{40.04,39.44},{37.90,41.80},{37.44,39.43},{36.48,37.38},{34.51,43.48},{34.83,46.32},{32.94,50.79},{33.90,54.10},{36.15,56.63},{34.70,61.45},{37.44,61.33},{38.93,64.22},{36.43,64.04},{33.70,67.16},{36.53,68.28},{35.60,71.04},{36.26,74.58},{38.19,74.20},{38.65,70.85},{39.64,68.39},{41.21,69.94},{42.90,71.07},{40.73,74.06},{42.65,75.04},{41.64,78.48},{39.61,76.78},{39.08,79.54},{37.23,79.69},{34.26,77.71},{35.17,81.41},{30.60,91.20},{30.93,94.27},{32.20,92.10},{34.00,93.30},{34.35,90.97},{37.90,83.00},{41.64,84.75},{42.07,89.03},{44.38,83.72},{44.22,86.21},{45.10,87.45},{47.03,89.87},{47.86,86.23},{49.58,83.78},{52.03,84.47},{53.14,87.02},{56.50,86.78},{55.59,84.83},{56.07,79.38},{56.57,76.79},{57.47,74.20},{60.06,74.74},{61.50,71.05},{61.23,68.44},{59.34,71.29},{57.05,71.80},{55.69,73.25},{52.55,74.15},{54.31,76.67},{53.93,81.03},{51.72,80.41},{50.10,77.64},{50.52,74.51},{49.30,69.70},{48.77,71.85},{47.73,74.85},{48.02,78.30},{48.67,81.13},{46.64,80.71},{44.15,78.50},{45.20,76.42},{46.10,74.10},{45.12,72.20},{45.95,70.20},{44.08,67.55},{45.95,65.68},{46.94,62.55},{49.35,63.40},{50.40,65.90},{51.32,63.88},{53.64,64.41},{55.00,65.73},{53.51,68.06},{54.65,70.55},{55.60,68.20},{58.05,66.36},{58.96,64.43},{60.33,66.01},{62.38,64.28},{63.30,62.37},{61.05,62.73},{58.37,60.93},{56.61,58.01},{55.28,58.09},{55.94,61.97},{53.67,61.33},{52.71,58.42},{50.16,59.21},{48.00,58.77},{45.96,59.26},{44.71,60.59},{44.48,63.48},{42.65,63.95},{41.14,62.73},{42.53,60.55},{42.70,57.49},{44.06,54.75},{46.20,56.50},{46.28,54.30},{48.40,54.50},{50.40,54.30},{51.77,52.20},{49.39,49.56},{47.10,50.34},{44.88,48.73},{42.94,51.16},{41.14,53.06},{40.56,55.37},{39.74,58.84},{38.28,57.00},{37.77,54.61},{36.05,51.49},{38.22,52.03},{39.70,48.95},{37.38,48.41},{37.57,45.80},{39.20,45.00}},
ore={{29.36,91.47},{29.75,94.05},{32.90,92.29},{42.13,89.03},{44.73,88.06},{45.72,85.22},{47.20,83.30},{47.50,79.70},{46.00,77.12},{49.83,74.99},{49.49,77.44},{49.52,81.32},{50.18,84.94},{51.74,81.37},{52.65,83.35},{55.51,84.54},{55.76,79.37},{57.60,78.30},{59.40,80.65},{62.20,86.50},{62.70,80.40},{61.10,76.56},{59.25,76.16},{57.89,73.52},{61.57,72.07},{62.85,68.55},{62.45,64.92},{62.48,58.82},{66.30,51.10},{65.40,49.05},{63.50,48.90},{62.99,52.61},{60.92,55.41},{60.20,57.34},{58.49,58.07},{59.90,61.30},{61.00,63.67},{60.91,66.33},{58.47,66.27},{57.18,69.84},{56.01,71.73},{53.00,72.70},{50.89,72.40},{51.70,68.97},{53.08,61.26},{55.22,63.85},{55.99,61.29},{55.28,56.62},{55.83,50.93},{57.30,52.92},{59.20,51.50},{61.30,48.69},{58.92,46.85},{61.00,45.42},{62.06,41.12},{63.83,43.05},{67.11,39.27},{65.94,35.23},{64.20,38.45},{62.13,37.79},{60.90,39.10},{59.73,40.92},{59.48,37.09},{62.98,34.71},{61.53,30.42},{61.45,27.90},{65.80,27.90},{64.57,25.60},{62.78,24.57},{64.41,22.02},{64.18,18.97},{61.65,20.01},{59.95,18.40},{60.44,14.99},{58.52,14.00},{58.38,17.06},{56.48,15.66},{57.09,12.49},{54.40,14.04},{43.30,18.70},{39.97,7.41},{38.50,9.72},{36.53,10.44},{35.68,14.00},{36.46,16.38},{36.11,19.41},{38.29,23.36},{40.20,28.80},{42.00,30.52},{41.46,33.18},{42.05,36.18},{39.90,36.10},{38.09,35.44},{36.50,37.60},{37.43,39.45},{35.56,43.70},{36.76,47.74},{35.92,49.78},{38.30,51.20},{36.94,52.88},{37.75,57.46},{40.60,56.66},{40.51,53.53},{41.44,49.54},{40.64,46.99},{45.00,38.90},{48.08,39.82},{48.64,42.36},{49.90,39.30},{52.33,41.67},{55.64,44.34},{53.60,47.75},{48.83,45.70},{47.53,49.07},{46.54,51.77},{43.98,52.07},{42.98,54.97},{42.42,58.38},{45.13,57.16},{44.82,60.01},{46.39,64.17},{42.45,64.15},{41.11,67.15},{38.89,65.84},{37.79,64.39},{37.59,60.66},{34.64,64.44},{33.30,66.17},{35.26,72.93},{36.45,76.22},{38.87,76.88},{38.75,72.67},{39.74,69.90},{40.80,72.32},{42.50,70.95},{44.40,74.30},{41.99,77.64},{43.52,83.79},{41.75,85.64},{40.91,83.35},{38.10,82.93},{35.00,85.75},{34.15,88.82}},
},
 [2405]={
all={{22.85,64.68},{23.85,67.43},{25.31,70.15},{27.79,69.05},{27.64,73.12},{29.18,73.35},{31.21,74.41},{35.11,74.77},{37.47,76.65},{36.53,77.96},{35.10,79.43},{32.94,77.52},{31.84,78.86},{33.41,80.28},{33.30,85.85},{34.83,84.31},{36.82,86.39},{36.19,88.58},{35.30,91.70},{37.80,91.55},{38.77,87.79},{40.40,87.50},{40.37,85.04},{42.50,84.15},{43.10,86.92},{45.20,88.20},{46.85,88.43},{49.14,87.78},{51.17,87.20},{50.98,84.66},{55.15,80.83},{55.49,78.55},{56.54,74.81},{57.61,76.81},{58.85,79.60},{59.20,83.00},{57.70,84.60},{58.43,86.60},{64.32,87.80},{62.76,85.84},{62.19,83.92},{61.22,80.91},{62.36,80.36},{63.27,82.07},{64.71,79.24},{63.63,76.68},{65.33,74.65},{63.36,74.01},{61.48,73.77},{60.07,75.03},{59.30,72.83},{58.71,70.52},{56.97,70.52},{55.60,71.98},{54.45,73.75},{53.50,71.40},{53.80,67.53},{52.31,65.30},{50.30,66.25},{49.02,67.84},{50.39,71.36},{49.49,74.41},{47.86,75.08},{49.09,78.29},{50.22,77.28},{52.16,74.80},{53.51,77.27},{53.16,80.10},{50.16,81.27},{47.66,80.94},{48.73,83.68},{47.06,85.81},{45.07,84.41},{45.26,82.12},{42.45,81.13},{40.33,82.12},{37.30,82.01},{38.44,78.67},{39.73,76.10},{41.19,78.45},{43.10,77.00},{43.93,79.17},{45.60,79.70},{46.88,77.95},{45.85,75.28},{43.52,74.27},{45.31,71.47},{43.15,66.50},{41.58,65.23},{42.86,63.81},{47.60,63.07},{49.60,61.74},{52.40,60.15},{52.30,56.55},{54.12,56.32},{53.45,58.55},{54.05,61.00},{53.80,63.83},{56.12,65.40},{55.62,67.42},{57.55,67.35},{60.25,65.85},{61.31,68.94},{62.57,67.80},{61.92,64.42},{59.91,62.07},{58.01,60.41},{57.30,57.87},{59.64,57.76},{61.82,57.81},{64.55,58.38},{63.53,60.33},{63.60,63.04},{65.60,63.95},{68.40,61.60},{66.50,58.82},{66.42,54.96},{64.85,54.45},{63.22,55.52},{58.58,51.95},{57.98,54.90},{56.16,54.50},{56.10,51.25},{56.93,48.21},{59.47,48.90},{59.80,44.35},{57.57,45.53},{55.61,45.69},{53.45,43.41},{51.40,45.08},{48.60,45.90},{47.36,49.17},{44.77,48.40},{41.36,47.94},{39.73,49.18},{38.30,51.47},{36.44,49.09},{37.68,47.36},{37.31,44.46},{38.31,42.21},{40.75,44.53},{40.10,40.42},{41.70,38.00},{40.13,37.59},{38.38,38.13},{36.67,36.20},{35.03,38.40},{36.27,40.41},{35.53,43.53},{33.64,43.43},{30.80,43.30},{29.57,45.49},{27.63,44.90},{27.66,41.77},{26.10,41.68},{25.80,44.40},{25.35,46.60},{24.20,49.40},{26.57,50.17},{24.96,52.40},{23.00,54.30},{24.51,57.43},{25.10,60.10},{27.16,58.51},{26.50,55.26},{28.99,56.05},{29.21,53.79},{30.56,51.36},{28.62,49.76},{30.51,46.99},{32.76,47.56},{34.98,46.93},{34.28,50.55},{35.38,51.57},{33.33,53.18},{34.20,55.82},{31.64,55.79},{30.89,58.86},{33.29,61.05},{34.60,62.66},{33.95,65.69},{35.60,65.25},{37.08,63.03},{36.11,60.46},{35.82,57.66},{36.48,54.30},{39.02,57.57},{39.90,55.62},{41.50,51.44},{46.20,52.89},{48.60,51.30},{50.11,48.49},{52.20,49.05},{50.88,51.68},{51.70,53.45},{50.55,54.85},{48.59,54.15},{47.63,58.35},{46.60,60.87},{44.98,59.23},{44.77,56.37},{42.70,55.76},{42.85,58.25},{41.93,61.39},{39.52,60.59},{39.57,64.30},{38.76,66.53},{37.10,66.65},{38.06,69.07},{40.44,66.98},{41.97,68.40},{42.70,70.15},{41.09,72.73},{38.26,73.74},{36.25,71.81},{34.70,69.35},{34.41,71.73},{31.52,71.25},{31.81,67.60},{30.36,66.38},{32.03,65.05},{31.80,62.74},{29.82,62.38},{27.88,62.99},{25.91,62.89},{26.16,65.82}},
herb={{23.30,63.70},{25.85,63.25},{26.46,65.93},{27.85,69.23},{30.07,66.53},{29.82,62.38},{27.91,62.39},{27.16,58.51},{24.76,56.70},{26.30,55.30},{28.99,56.05},{29.31,53.91},{30.56,51.36},{29.13,50.06},{26.57,50.17},{25.00,52.40},{25.35,46.60},{27.53,42.13},{29.10,45.43},{30.51,46.99},{32.76,47.56},{34.98,46.93},{34.00,43.75},{36.27,40.41},{36.67,36.20},{38.38,38.13},{40.30,36.85},{41.70,38.00},{40.10,40.42},{38.31,42.21},{37.21,44.36},{40.75,44.53},{41.36,47.94},{41.50,51.44},{39.73,49.18},{37.68,47.36},{36.69,48.95},{35.70,51.80},{34.60,50.77},{33.64,52.99},{31.70,55.63},{31.11,58.86},{33.33,60.90},{32.23,62.60},{32.03,65.05},{31.60,67.50},{31.60,71.78},{34.39,71.63},{35.18,74.90},{36.41,71.92},{38.39,73.76},{39.70,75.90},{41.19,78.45},{43.10,77.00},{43.52,74.27},{45.31,71.47},{42.70,70.15},{41.09,72.73},{40.33,66.86},{41.64,65.84},{43.15,66.50},{42.86,63.81},{41.82,61.34},{39.52,60.59},{39.67,64.31},{38.61,66.16},{38.05,68.98},{34.70,68.55},{34.11,65.29},{34.47,62.97},{35.60,65.25},{37.06,63.14},{36.25,60.40},{38.62,56.43},{37.20,53.60},{38.30,51.47},{40.17,55.30},{42.70,55.76},{42.85,58.25},{44.98,59.23},{46.20,61.63},{47.60,63.07},{49.40,61.80},{47.53,58.80},{44.77,56.37},{46.20,52.89},{48.80,54.05},{51.70,53.45},{50.92,51.63},{48.60,51.30},{47.36,49.17},{44.77,48.40},{48.60,45.90},{50.08,48.27},{51.40,45.08},{53.47,43.61},{55.61,45.69},{57.57,45.53},{59.80,44.35},{59.47,48.90},{58.58,51.95},{56.10,51.25},{56.10,54.47},{53.91,56.29},{53.45,58.55},{52.40,60.15},{54.05,61.00},{53.80,63.83},{52.31,65.30},{50.30,66.25},{49.02,67.84},{50.39,71.36},{53.50,71.40},{53.80,67.53},{55.62,67.42},{55.98,65.53},{57.30,67.30},{60.13,65.74},{59.96,62.00},{58.03,60.50},{57.30,57.87},{57.98,54.90},{59.20,57.50},{61.46,57.63},{62.63,55.37},{64.85,54.45},{66.30,55.20},{64.07,57.67},{61.92,64.42},{62.93,67.27},{61.60,69.17},{61.53,73.65},{63.36,74.01},{65.33,74.65},{63.60,76.77},{64.73,79.49},{62.62,80.08},{63.27,82.07},{64.32,87.80},{62.85,86.10},{61.68,83.80},{61.22,80.91},{58.92,79.35},{59.27,83.13},{57.70,84.60},{55.15,80.83},{55.40,78.14},{57.49,76.77},{59.70,75.12},{59.04,70.39},{56.93,70.47},{55.52,71.67},{56.50,74.10},{54.45,73.75},{52.16,74.80},{53.20,77.57},{53.16,80.10},{50.89,84.65},{49.60,88.00},{46.73,88.13},{47.18,85.65},{48.75,83.14},{47.48,81.13},{49.93,80.68},{49.12,78.48},{50.38,76.97},{49.49,74.41},{47.82,75.15},{45.85,75.28},{46.83,78.03},{45.60,79.70},{43.82,79.58},{45.26,82.12},{45.07,84.41},{43.00,86.80},{42.52,84.27},{42.58,81.09},{40.32,81.98},{40.49,85.46},{38.77,87.79},{37.06,86.50},{36.15,88.95},{34.91,84.44},{36.85,81.79},{38.37,79.10},{37.47,76.65},{36.60,77.95},{35.40,79.43},{33.41,80.26},{32.94,77.52},{31.52,74.33},{29.33,73.20},{27.20,73.50},{25.25,70.08}},
ore={{34.87,73.47},{35.60,71.40},{34.33,69.90},{34.20,66.95},{33.17,65.10},{32.70,67.85},{30.87,66.75},{31.38,62.88},{33.68,62.06},{35.40,62.80},{36.00,60.50},{35.82,57.66},{36.12,54.65},{34.20,55.82},{32.28,57.83},{30.10,58.83},{27.83,64.05},{26.00,62.40},{25.22,65.28},{27.00,66.50},{27.73,68.81},{31.45,70.72},{30.73,74.52},{27.94,73.18},{25.35,70.20},{23.85,67.43},{22.70,65.00},{24.35,59.00},{23.00,54.30},{24.20,49.40},{24.92,52.40},{26.00,54.45},{27.30,56.00},{29.00,53.55},{30.77,55.10},{32.58,53.62},{35.24,50.61},{33.80,50.23},{27.90,49.34},{27.63,44.90},{25.80,44.40},{26.10,41.68},{28.10,40.46},{29.92,45.52},{30.80,43.30},{33.10,42.95},{35.53,43.53},{35.03,38.40},{39.90,38.57},{38.03,45.20},{39.63,55.93},{39.28,58.33},{37.10,62.86},{37.32,66.40},{38.07,69.32},{39.16,67.48},{39.42,64.28},{41.51,64.53},{42.85,61.80},{46.77,60.54},{47.73,57.90},{48.00,54.42},{50.55,54.85},{50.65,51.90},{50.20,49.15},{52.20,49.05},{53.43,43.17},{56.93,48.21},{56.20,54.52},{58.00,60.35},{59.83,62.20},{60.23,58.10},{62.48,58.50},{64.62,59.66},{63.80,55.67},{66.60,54.60},{66.50,58.82},{68.40,61.60},{65.60,63.95},{63.60,63.04},{62.30,68.20},{60.80,68.00},{57.80,67.40},{56.70,64.90},{54.60,56.40},{52.30,56.55},{50.10,61.60},{41.83,68.32},{44.02,78.84},{47.90,80.68},{47.00,77.70},{48.00,74.80},{49.57,77.63},{53.93,76.87},{56.20,75.52},{58.25,77.00},{57.65,74.80},{55.80,72.80},{57.73,70.77},{59.70,73.32},{61.06,75.09},{63.66,76.58},{64.67,78.67},{62.02,80.70},{62.70,84.74},{58.43,86.60},{59.00,81.02},{57.35,79.08},{54.90,79.30},{50.62,82.98},{51.35,86.65},{48.83,87.63},{48.67,85.13},{46.88,86.06},{47.30,89.30},{45.48,88.05},{43.15,86.97},{42.46,83.94},{41.87,81.77},{39.99,83.28},{38.39,82.29},{40.50,86.76},{37.80,91.55},{35.30,91.70},{36.22,88.28},{36.43,86.20},{33.30,85.85},{34.43,83.70},{31.84,78.86},{33.91,79.87},{36.06,78.73},{39.26,76.73},{37.97,73.70}},
},
 [2413]={
all={{65.56,60.73},{66.06,63.99},{68.52,61.24},{68.30,57.70},{69.19,54.87},{71.67,54.47},{72.28,58.26},{73.55,63.12},{71.89,63.98},{69.10,64.92},{67.72,67.93},{69.95,67.90},{73.33,68.64},{77.10,63.45},{77.80,59.40},{75.80,54.70},{79.00,52.25},{76.50,48.07},{74.42,51.89},{70.96,50.51},{67.76,50.23},{64.87,52.40},{66.70,55.47},{64.21,57.14},{62.28,54.96},{61.38,57.89},{57.63,56.74},{55.51,53.48},{54.23,48.66},{56.32,50.16},{58.89,48.79},{59.50,53.03},{62.01,50.42},{62.40,46.90},{64.76,47.49},{64.21,42.96},{61.98,41.88},{60.85,37.60},{62.47,35.45},{65.40,35.54},{67.87,38.80},{67.20,42.70},{68.29,45.92},{70.53,43.93},{75.60,39.20},{72.50,38.15},{70.39,39.17},{70.93,36.19},{71.38,33.90},{69.57,31.60},{68.44,33.90},{65.88,30.57},{63.78,28.64},{66.63,27.90},{69.16,26.71},{71.48,28.32},{73.40,26.60},{71.60,19.40},{68.36,20.08},{67.39,23.83},{64.45,23.77},{60.80,17.34},{60.78,22.68},{60.79,26.83},{60.80,31.45},{58.57,32.30},{56.44,28.77},{54.54,31.34},{51.78,31.29},{52.75,26.85},{49.09,22.15},{48.33,16.00},{43.80,16.60},{44.70,21.10},{42.83,23.47},{39.88,23.44},{38.80,17.30},{35.40,15.00},{33.73,22.40},{31.20,22.70},{33.20,27.67},{33.10,31.60},{34.45,35.65},{37.42,36.77},{39.88,37.30},{41.93,34.17},{36.90,32.20},{36.93,25.92},{39.30,29.60},{40.53,27.24},{42.18,29.66},{44.70,27.97},{47.58,24.69},{47.23,27.08},{49.00,29.60},{47.20,31.47},{45.27,34.55},{47.50,36.25},{49.83,32.73},{51.61,35.77},{54.66,36.44},{56.20,34.90},{58.72,38.36},{58.00,42.43},{55.37,40.59},{55.45,44.65},{53.38,43.92},{52.06,41.30},{49.97,40.37},{49.23,43.76},{49.73,48.48},{45.95,47.91},{44.30,44.00},{45.19,40.14},{42.66,38.11},{41.96,41.28},{40.51,45.04},{42.74,47.51},{40.92,50.58},{43.50,51.58},{45.75,54.21},{43.73,58.19},{41.67,55.32},{40.48,60.30},{37.24,60.76},{38.81,56.68},{36.80,53.97},{38.10,51.12},{37.67,46.57},{35.55,43.26},{32.00,41.85},{34.81,47.52},{35.92,50.51},{33.60,52.80},{34.10,56.90},{33.80,60.77},{31.20,59.82},{29.13,59.09},{27.88,62.94},{26.45,67.80},{28.67,67.09},{29.90,69.60},{27.98,74.60},{26.80,78.55},{23.77,78.57},{26.90,81.47},{26.63,85.23},{29.45,82.85},{28.89,79.24},{31.01,75.61},{32.67,77.92},{32.07,81.79},{34.47,80.86},{34.63,84.72},{33.25,87.30},{30.93,86.94},{34.20,90.40},{36.80,88.20},{39.35,83.45},{37.16,81.09},{37.35,75.97},{35.32,74.14},{31.72,72.57},{33.31,70.21},{34.24,65.89},{36.23,64.27},{35.95,69.27},{38.55,71.07},{39.31,67.46},{41.93,67.30},{42.23,72.63},{44.24,70.17},{44.65,66.05},{45.49,61.97},{47.45,57.80},{50.93,59.46},{50.17,65.76},{49.60,68.82},{47.01,68.58},{47.45,71.95},{47.21,76.09},{50.03,75.58},{49.90,80.24},{53.05,79.07},{54.19,75.05},{52.60,71.40},{53.21,68.53},{55.45,65.78},{53.82,63.73},{54.92,59.74},{57.93,60.27},{59.60,65.30},{62.88,61.97}},
herb={{49.00,29.60},{47.17,27.33},{47.50,24.63},{49.33,22.17},{52.75,26.85},{56.97,28.44},{60.60,20.90},{60.85,17.95},{68.23,19.83},{69.12,26.96},{71.63,28.63},{69.54,31.43},{68.16,34.02},{71.63,33.87},{70.93,36.19},{72.50,38.15},{70.57,39.60},{68.07,39.18},{70.57,44.25},{68.18,45.92},{67.76,50.23},{70.55,49.60},{71.90,53.95},{74.62,51.96},{75.80,54.70},{72.05,58.11},{73.41,62.73},{72.04,64.29},{73.26,68.04},{69.50,69.80},{67.80,68.16},{69.10,64.92},{66.06,63.99},{62.86,62.04},{59.60,65.30},{57.40,60.50},{57.63,56.74},{55.80,53.74},{59.45,52.31},{59.19,48.49},{62.01,50.42},{62.50,54.95},{61.37,58.03},{64.33,57.36},{65.56,60.73},{68.52,61.24},{68.30,57.70},{69.46,55.01},{66.70,55.47},{64.87,52.40},{64.65,47.58},{62.40,46.90},{63.94,42.49},{62.40,40.70},{62.54,35.53},{65.10,35.30},{65.88,30.40},{66.03,27.53},{64.33,24.27},{60.79,26.83},{60.80,31.45},{58.60,32.77},{58.85,37.81},{58.36,42.56},{55.67,40.07},{55.45,44.65},{54.14,48.92},{52.47,41.25},{49.87,40.45},{49.20,43.75},{45.64,47.71},{44.30,44.00},{45.19,40.14},{43.11,38.00},{41.96,41.28},{40.51,45.04},{42.74,47.51},{40.92,50.58},{43.50,51.58},{45.10,53.57},{41.67,55.32},{43.28,58.53},{41.00,60.02},{38.88,56.22},{37.53,60.54},{36.39,64.16},{34.24,65.89},{36.25,68.60},{38.47,71.22},{39.50,67.53},{41.96,67.63},{44.55,65.95},{46.75,68.20},{49.60,68.82},{50.93,65.37},{46.50,62.70},{47.57,59.00},{54.92,59.74},{53.82,63.73},{55.45,65.78},{53.31,68.14},{51.80,71.24},{53.90,74.84},{53.05,79.60},{49.68,79.88},{50.03,75.58},{46.72,75.50},{47.06,71.88},{44.46,70.72},{42.23,72.63},{36.82,80.93},{34.35,80.88},{34.63,84.37},{36.80,88.20},{33.25,87.30},{30.78,86.67},{27.00,84.95},{28.94,82.70},{28.81,79.39},{32.13,81.98},{32.78,78.19},{35.26,73.59},{33.07,70.25},{31.40,72.77},{30.94,75.44},{27.18,73.60},{28.70,67.15},{27.48,62.04},{29.83,59.75},{33.80,60.77},{35.54,51.51},{38.10,51.12},{37.93,46.81},{35.03,47.59},{35.40,42.62},{39.66,37.52},{41.96,34.07},{42.18,29.66},{40.53,27.24},{39.30,29.60},{36.93,25.92},{34.05,28.20},{34.20,22.10},{39.88,23.44},{43.80,16.60},{44.70,21.10},{42.83,23.47},{44.70,27.97},{47.15,30.98},{45.27,34.55},{47.50,36.25},{51.64,35.52},{54.35,36.26},{56.20,34.90},{54.54,31.34},{52.25,30.80},{49.83,32.73}},
ore={{49.73,48.48},{46.47,48.23},{46.83,53.67},{47.33,56.60},{44.88,56.66},{45.29,61.83},{45.00,66.40},{41.91,67.01},{43.70,68.80},{47.98,71.12},{49.60,66.05},{53.30,70.79},{54.67,75.40},{52.40,77.15},{53.70,80.45},{50.16,80.66},{48.10,77.16},{38.77,82.50},{34.62,80.84},{32.17,76.46},{35.43,75.13},{37.35,75.97},{38.15,70.65},{38.20,67.00},{35.80,65.38},{34.76,69.74},{32.83,72.70},{30.90,70.78},{29.15,73.15},{28.65,76.41},{26.80,78.55},{28.29,80.16},{30.89,79.80},{30.08,83.03},{33.38,83.72},{35.40,86.40},{34.20,90.40},{31.35,87.67},{25.90,85.80},{23.77,78.57},{26.45,67.80},{28.50,66.70},{28.14,63.50},{28.20,58.20},{31.20,59.82},{34.10,56.90},{36.71,61.64},{39.60,60.77},{38.70,57.42},{36.80,53.97},{34.80,52.73},{36.37,48.48},{37.60,46.12},{34.30,46.60},{32.00,41.85},{36.42,42.44},{41.48,36.95},{37.42,36.77},{36.90,32.20},{34.45,35.65},{33.10,31.60},{32.77,27.40},{32.00,22.85},{35.40,15.00},{38.80,17.30},{48.33,16.00},{48.67,22.12},{47.50,26.40},{47.38,33.07},{51.64,31.43},{51.56,36.09},{51.36,40.56},{48.54,43.42},{51.41,44.40},{53.90,43.43},{54.40,48.20},{57.09,49.92},{55.21,52.84},{55.20,55.20},{60.10,54.47},{61.73,57.41},{64.29,56.59},{68.65,54.57},{71.20,55.50},{72.89,51.64},{69.52,46.48},{70.46,43.50},{67.35,44.70},{64.97,47.30},{64.88,44.12},{61.92,42.03},{61.64,36.10},{58.37,39.83},{56.41,42.07},{54.20,39.83},{55.04,36.66},{58.53,31.75},{55.91,29.10},{60.83,23.12},{60.78,17.10},{64.48,23.62},{64.40,27.83},{66.87,30.05},{67.42,25.63},{68.41,20.19},{71.60,19.40},{73.40,26.60},{71.04,26.76},{71.50,29.50},{72.77,33.67},{69.74,33.50},{66.08,36.21},{70.35,39.05},{75.60,39.20},{76.50,48.07},{79.00,52.25},{77.80,59.40},{77.10,63.45},{73.40,61.20},{73.24,57.74},{71.00,61.32},{72.75,64.51},{73.40,69.25},{70.04,67.52},{67.53,67.43},{62.93,61.85},{58.20,60.15},{50.93,59.46}},
},
 [2437]={
all={{39.09,91.18},{38.70,87.50},{36.88,86.30},{35.10,85.88},{34.88,88.88},{32.50,89.36},{32.80,85.02},{34.89,83.19},{37.70,81.84},{39.39,84.02},{42.24,82.83},{43.94,81.84},{43.72,78.86},{45.96,77.91},{47.24,79.96},{47.93,82.47},{49.18,79.07},{52.63,79.96},{51.07,76.14},{52.94,75.31},{51.99,72.43},{48.17,73.53},{46.29,74.27},{44.66,74.12},{43.02,75.77},{40.84,80.33},{39.52,78.35},{38.83,74.87},{36.72,77.07},{36.81,72.72},{35.45,71.50},{33.91,69.76},{32.60,71.40},{30.90,72.53},{29.58,74.83},{32.24,74.50},{33.43,78.42},{34.60,80.20},{32.02,80.72},{29.81,84.55},{29.33,79.71},{26.77,81.05},{26.33,83.57},{25.90,86.63},{24.06,81.84},{21.94,79.77},{19.60,77.90},{19.50,75.03},{21.78,74.14},{23.37,73.57},{22.88,76.47},{25.76,77.73},{26.40,74.90},{27.72,73.43},{27.23,69.97},{25.52,72.15},{24.36,68.12},{22.80,70.75},{21.19,69.77},{21.65,67.12},{21.92,64.48},{23.09,60.87},{24.16,63.35},{25.90,60.86},{26.92,63.37},{28.23,65.51},{30.45,69.03},{31.48,66.02},{32.55,62.88},{34.54,64.59},{37.16,64.93},{36.60,68.53},{39.06,70.91},{39.58,66.37},{39.41,62.35},{39.41,60.28},{41.00,55.82},{40.60,52.75},{39.99,48.82},{41.88,47.88},{43.66,45.90},{39.52,44.37},{37.20,45.55},{34.32,45.40},{31.22,45.37},{28.84,45.82},{27.70,43.37},{29.89,41.60},{28.28,40.77},{26.80,37.73},{28.68,34.98},{29.56,31.67},{28.85,28.74},{29.09,24.74},{31.72,22.60},{32.01,16.21},{30.40,11.03},{29.45,8.53},{35.38,17.44},{37.32,19.40},{39.88,20.19},{41.42,21.25},{40.42,24.26},{34.70,23.20},{34.70,26.15},{32.00,27.33},{31.58,30.58},{31.56,33.69},{30.86,36.45},{32.58,40.47},{33.80,35.25},{36.01,37.17},{37.30,40.93},{40.80,39.80},{41.54,37.46},{39.12,35.96},{37.60,34.60},{35.32,32.34},{34.70,30.47},{37.47,31.87},{38.58,28.81},{40.25,27.82},{41.50,28.20},{39.97,31.56},{41.80,33.70},{43.54,32.22},{44.38,30.64},{47.40,29.90},{48.11,25.36},{46.48,26.94},{44.93,24.97},{46.60,22.10},{47.90,19.90},{49.70,23.02},{51.50,19.05},{53.00,13.90},{59.20,21.40},{56.30,23.80},{54.62,22.55},{51.46,24.64},{52.49,29.09},{54.25,33.07},{52.36,34.33},{50.00,31.93},{48.78,34.61},{46.54,33.07},{45.76,34.96},{44.39,38.39},{44.36,42.11},{46.92,40.49},{47.24,37.75},{49.26,37.86},{49.44,41.82},{47.47,43.68},{49.09,44.74},{51.12,45.00},{49.83,46.97},{48.99,50.13},{47.70,54.10},{46.51,51.11},{45.71,48.56},{43.70,50.17},{43.06,52.77},{44.94,56.25},{42.95,57.42},{41.84,59.28},{42.67,61.98},{42.37,64.41},{43.64,67.42},{42.10,69.98},{41.86,72.34},{44.57,71.11},{46.77,69.36},{48.64,70.02},{48.63,65.27},{47.50,61.57},{44.81,60.69},{47.18,57.88},{49.80,58.03},{52.18,57.03},{53.30,60.62},{52.32,63.17},{50.34,62.82},{50.76,66.01},{52.93,66.96},{54.65,66.43},{59.60,70.37},{55.90,70.85},{54.36,72.18},{56.25,74.98},{55.26,77.21},{58.16,80.36},{60.28,80.67},{59.50,83.10},{56.98,83.47},{54.45,82.92},{53.27,84.60},{55.10,86.60},{54.80,90.90},{51.54,87.58},{51.72,83.90},{49.90,82.73},{49.51,85.81},{47.30,88.10},{46.60,90.83},{44.01,91.43},{42.20,86.47},{40.43,86.80},{41.26,91.22}},
herb={{21.33,67.25},{22.00,69.64},{23.50,73.25},{21.93,74.11},{23.17,76.73},{22.30,80.05},{24.22,82.74},{26.74,83.31},{27.07,81.10},{25.89,77.88},{29.03,79.69},{31.94,80.91},{30.57,84.80},{33.23,85.00},{32.39,89.16},{38.92,91.17},{41.10,91.60},{43.30,91.70},{46.60,90.83},{47.37,88.27},{48.50,85.20},{47.93,82.47},{49.90,82.73},{51.14,87.31},{53.35,85.25},{55.10,86.60},{56.58,83.58},{60.47,81.00},{57.95,81.20},{54.37,82.55},{52.23,83.43},{52.20,80.23},{55.17,76.61},{56.25,74.90},{54.55,71.60},{56.10,69.90},{54.54,66.23},{52.51,66.43},{50.65,65.95},{50.25,63.02},{52.43,62.97},{52.36,57.41},{49.90,57.59},{48.13,54.49},{46.59,51.29},{49.05,50.95},{49.88,46.90},{49.08,44.59},{47.61,43.79},{46.88,40.47},{49.35,41.72},{49.37,38.27},{47.59,37.61},{48.68,34.55},{49.97,31.74},{52.15,34.30},{54.14,32.86},{52.13,29.13},{51.46,25.09},{54.43,22.10},{51.77,19.02},{50.06,22.51},{47.35,21.57},{48.11,25.36},{44.90,25.58},{45.93,28.10},{44.47,30.63},{41.35,29.10},{40.12,32.34},{38.38,28.54},{40.06,27.49},{40.42,24.26},{40.16,19.99},{37.32,19.40},{35.38,17.44},{32.32,16.10},{31.83,22.43},{34.70,26.15},{34.53,30.34},{35.54,32.36},{34.17,34.38},{32.01,33.94},{31.92,30.18},{31.86,26.99},{28.88,24.38},{28.85,28.74},{29.53,31.96},{28.68,34.98},{30.80,37.15},{26.94,38.09},{28.62,40.45},{29.65,42.38},{28.77,45.85},{31.22,45.37},{32.58,40.47},{34.32,45.40},{37.20,45.55},{39.52,44.37},{37.30,40.93},{36.01,37.17},{37.60,34.60},{39.12,35.96},{41.05,39.74},{41.49,37.59},{41.80,33.70},{43.24,32.02},{45.88,34.72},{44.72,38.19},{44.26,42.12},{43.70,45.87},{45.41,48.56},{42.05,48.17},{40.35,48.70},{40.36,52.48},{42.71,52.85},{44.66,56.24},{42.95,57.42},{41.92,59.18},{39.81,60.20},{39.52,62.23},{42.32,61.88},{44.81,60.69},{47.03,58.21},{47.57,61.72},{48.28,65.21},{46.76,68.53},{48.64,70.02},{51.65,72.04},{53.09,75.21},{50.93,76.55},{49.18,79.07},{47.01,80.23},{44.13,81.95},{43.57,78.76},{43.58,76.54},{46.41,74.55},{44.23,73.48},{44.57,71.11},{41.86,72.34},{42.34,69.72},{43.64,67.42},{42.42,64.40},{40.43,66.20},{36.80,64.88},{34.15,63.25},{32.55,62.88},{25.57,60.79},{23.09,61.21},{26.94,64.17},{29.30,65.20},{30.53,68.10},{32.04,66.22},{33.70,68.90},{36.80,69.00},{36.87,72.91},{38.90,71.67},{39.23,75.28},{36.64,76.63},{39.56,78.45},{40.70,79.92},{41.60,83.08},{39.32,83.86},{37.28,80.97},{34.93,82.78},{34.60,80.20},{33.53,78.20},{33.50,74.80},{32.60,71.40},{31.25,73.00},{29.60,75.57},{27.91,73.54},{25.34,72.34},{24.25,67.89}},
ore={{41.00,55.82},{41.68,59.45},{38.82,61.25},{37.44,64.98},{36.53,68.36},{34.67,65.03},{31.02,65.85},{27.80,65.64},{26.94,61.81},{24.16,63.35},{23.10,59.86},{21.92,64.48},{22.26,66.88},{20.78,69.83},{22.80,70.75},{24.70,68.84},{25.16,72.72},{22.90,75.10},{21.48,74.20},{19.50,75.03},{19.60,77.90},{21.45,79.40},{23.83,80.65},{25.90,86.63},{25.70,83.95},{25.90,80.90},{25.30,77.24},{26.90,73.80},{26.83,70.43},{29.20,69.44},{31.45,69.30},{31.74,73.62},{29.66,73.78},{30.39,79.19},{28.60,80.60},{29.61,84.48},{32.45,85.45},{32.90,90.07},{34.88,88.88},{36.88,86.30},{34.97,85.07},{32.56,81.50},{33.12,79.10},{36.81,77.63},{36.08,72.04},{38.70,74.13},{42.46,75.00},{41.90,70.20},{39.20,69.86},{39.15,66.45},{39.98,63.20},{42.30,64.43},{43.70,62.30},{46.80,70.43},{48.17,73.53},{45.31,74.09},{46.30,77.14},{47.42,79.75},{44.03,78.96},{43.27,82.19},{41.44,80.66},{39.44,78.14},{38.78,80.89},{37.57,83.56},{40.00,84.19},{42.20,86.47},{40.43,86.80},{38.70,87.50},{39.43,91.20},{41.37,90.97},{44.10,91.40},{46.84,87.25},{48.10,89.54},{54.80,90.90},{52.10,87.96},{49.61,85.87},{51.10,84.46},{53.10,83.30},{54.73,84.30},{57.25,83.40},{59.50,83.10},{58.65,79.77},{55.38,77.95},{53.45,79.45},{51.70,75.50},{53.59,72.79},{56.27,75.07},{59.60,70.37},{55.80,71.32},{53.85,67.43},{51.02,66.14},{52.02,63.73},{53.30,60.62},{50.41,62.69},{49.03,65.33},{47.30,61.10},{49.23,59.49},{51.01,56.44},{49.09,49.12},{49.28,45.95},{51.12,45.00},{50.00,42.56},{47.94,41.76},{47.07,43.71},{46.50,47.40},{46.45,50.26},{47.36,53.79},{47.60,57.00},{45.43,57.27},{44.66,53.97},{44.15,51.15},{41.73,47.63},{43.60,45.94},{44.75,43.05},{44.06,40.10},{44.07,36.20},{46.21,35.94},{46.85,38.75},{49.24,37.76},{48.86,34.65},{50.04,32.20},{53.00,34.20},{54.70,32.60},{52.80,29.05},{55.43,23.57},{59.20,21.40},{53.00,13.90},{51.20,19.09},{51.46,24.20},{49.20,23.74},{47.90,19.90},{45.76,22.76},{46.71,26.44},{47.40,29.90},{46.54,33.07},{44.22,31.56},{41.58,36.24},{40.99,39.31},{37.47,31.87},{39.82,29.34},{41.60,27.60},{41.42,21.25},{39.38,20.55},{29.45,8.53},{30.40,11.03},{31.52,16.40},{30.50,22.95},{29.23,24.98},{30.52,27.32},{32.82,22.76},{34.70,23.20},{33.00,26.20},{32.56,28.62},{35.14,31.59},{33.51,35.92},{30.83,35.72},{31.54,33.00},{30.15,31.39},{28.28,35.57},{26.25,37.69},{27.50,42.48},{28.30,40.77},{30.02,41.16},{28.94,45.78},{39.49,49.01},{41.40,52.70}},
},
 [2444]={
all={{41.63,70.51},{43.14,77.64},{38.97,74.78},{35.72,82.57},{36.97,98.77},{44.95,83.29},{50.33,85.23},{54.45,80.51},{49.83,75.86},{55.22,73.47},{58.10,63.43},{58.72,58.08},{64.03,60.10},{63.36,67.10},{65.88,73.05},{68.51,76.37},{61.48,75.96},{59.36,82.75},{62.34,86.36},{65.84,83.21},{72.20,86.67},{72.51,79.81},{78.33,77.50},{73.44,72.76},{70.35,67.90},{69.66,61.73},{74.98,66.61},{77.64,58.04},{72.68,56.68},{68.28,51.70},{64.36,47.74},{61.70,52.72},{57.86,46.20},{54.89,55.07},{50.83,49.42},{48.38,43.36},{44.71,40.17},{45.35,34.90},{52.07,37.25},{54.48,38.65},{56.29,16.46},{53.26,12.31},{51.61,18.13},{33.25,31.19},{31.26,35.14},{38.08,37.76},{38.34,44.03},{44.12,46.07},{43.73,52.13},{38.52,51.67},{35.31,56.39},{30.63,56.83},{26.37,51.39},{30.80,49.59},{34.40,49.18},{31.52,42.80},{27.15,42.83},{23.89,45.76},{19.75,50.84},{21.54,58.73},{28.52,61.56},{33.15,64.87},{29.44,68.77},{33.38,73.78},{36.06,69.52},{38.50,64.71},{40.89,57.36},{44.43,58.85},{48.14,55.08},{52.31,60.69},{50.86,67.42},{45.72,66.35}},
herb={{49.63,75.01},{50.86,67.42},{51.81,61.07},{54.89,55.07},{58.55,62.94},{63.36,67.10},{68.87,76.33},{72.58,79.72},{72.20,86.67},{66.22,84.47},{62.34,86.36},{59.36,82.75},{61.48,75.96},{54.95,73.41},{54.67,79.54},{50.33,85.23},{45.36,83.13},{36.97,98.77},{33.38,73.78},{29.44,68.77},{28.52,61.56},{21.54,58.73},{19.89,50.88},{26.37,51.39},{23.82,45.51},{26.98,42.73},{31.26,35.14},{33.25,31.19},{31.52,42.80},{30.80,49.59},{34.40,49.18},{35.31,56.39},{30.66,57.47},{33.15,64.87},{35.87,68.35},{38.50,64.71},{40.89,57.36},{38.23,52.01},{37.91,44.56},{38.08,37.76},{51.61,18.13},{53.26,12.31},{55.95,16.36},{64.36,47.74},{68.56,51.98},{72.36,56.39},{77.64,58.04},{75.16,66.05},{78.33,77.50},{73.44,72.76},{70.35,67.90},{69.85,62.34},{63.40,60.88},{61.70,52.72},{57.86,46.20},{54.48,38.65},{51.60,36.04},{48.47,43.12},{44.71,40.17},{44.12,46.07},{43.37,51.94},{50.83,49.42},{48.14,55.08},{44.43,58.85},{45.72,66.35},{41.63,70.51},{38.97,74.78},{43.14,77.64}},
ore={{56.43,65.27},{53.93,59.44},{45.31,52.96},{48.28,43.65},{52.49,38.30},{56.96,16.66},{45.35,34.90},{39.71,42.37},{40.16,49.72},{27.37,42.96},{24.00,46.14},{18.40,50.45},{30.57,55.60},{36.45,71.87},{35.72,82.57},{43.31,83.94},{50.41,78.38},{53.87,83.08},{56.93,73.87},{67.31,75.40},{65.18,80.34},{66.20,85.06},{72.34,80.04},{74.65,67.65},{73.10,57.06},{69.03,59.78},{66.96,50.44},{65.20,58.64},{58.72,58.08}},
},
 [2536]={
all={{41.31,9.04},{60.85,16.18},{73.92,39.51},{74.45,54.37},{75.05,78.57},{65.01,82.60},{60.26,66.39},{49.63,56.78},{57.18,44.32},{47.02,33.29},{32.30,45.82},{22.91,57.24},{28.77,68.83},{13.84,82.74},{8.52,62.12},{6.09,34.65},{7.96,17.01},{16.38,5.31},{24.87,27.39}},
herb={{12.64,36.86},{9.19,18.31},{16.92,5.64},{22.73,25.64},{41.31,9.04},{60.85,16.18},{73.92,39.51},{74.45,54.37},{75.05,78.57},{65.01,82.60},{60.26,66.39},{49.63,56.78},{57.18,44.32},{47.02,33.29},{32.30,45.82},{20.65,56.89},{28.77,68.83},{13.86,82.55},{7.88,62.36}},
ore={{13.50,86.50},{9.99,61.58},{3.90,33.91},{6.52,15.48},{15.53,4.78},{26.21,15.47},{25.94,33.27},{25.04,57.57}},
},
}
local HAVE_ROUTE_DATA = (type(AA.HerbminerRoutes) == "table")

-- ============================================================
-- Node / item data
-- ============================================================
local HERB_NODES = {
    { key = "herb_tranquility", id = 516932, item = 236761, name = "Tranquility Bloom" },
    { key = "herb_argentleaf",  id = 516936, item = 236776, name = "Argentleaf" },
    { key = "herb_manalily",    id = 516937, item = 236778, name = "Mana Lily" },
    { key = "herb_sanguithorn", id = 516934, item = 236771, name = "Sanguithorn" },
    { key = "herb_azeroot",     id = 516935, item = 236774, name = "Azeroot" },
}

local ORE_NODES = {
    { key = "ore_copper", id = 523281, items = { 237361, 237359 }, name = "Refulgent Copper" },
    { key = "ore_tin",    id = 523288, items = { 237362, 237363 }, name = "Umbral Tin" },
    { key = "ore_silver", id = 523295, items = { 237364, 237365 }, name = "Brilliant Silver" },
    -- Rich Soil is NOT an ore (no metal, no pick animation) -- it's its own
    -- ESP category (purple), see `kind` below and ESP_COLORS/espTick. Kept in
    -- this table (rather than a fourth module-level node list) so it rides
    -- the existing enabledBaseNames()/NODE_DEF_BY_KEY/id-fallback plumbing
    -- unmodified; only the explicit `kind` field changes how it's colored.
    { key = "soil_rich", id = 248114, items = { 237497, 237498 }, name = "Rich Soil", kind = "soil" },
}

-- Species key -> its HERB_NODES/ORE_NODES def, for the id-first matcher
-- (NODE_VARIANT_IDS/idNodeMatch) below to resolve a variant's species id
-- straight back to the same def shape enabledBaseNames()/matchNodeName
-- already returns (item ids, display name, icon source).
local NODE_DEF_BY_KEY = {}
for _, n in ipairs(HERB_NODES) do NODE_DEF_BY_KEY[n.key] = n end
for _, n in ipairs(ORE_NODES) do NODE_DEF_BY_KEY[n.key] = n end

-- ============================================================
-- Explicit gameobject-ID table (Midnight gameobject_template type=50) -- every
-- variant (Lush, Seam, Voidbound, Wild, Lightfused, Primal, Transplanted,
-- Rich, ...) of every herb/ore is a DIFFERENT object id; this maps EACH of
-- those ids straight to its species + variant, so a candidate can be matched
-- EXACTLY by id instead of relying on a name-read (ObjectName can miss/fail
-- under ForceTaint_Strong). Not exhaustive of every future variant -- that's
-- what the matchNodeName() substring fallback below is for; anything NOT in
-- this table still gets caught by name, exactly as before this table existed.
-- (621685 deliberately excluded: a decorative type=5 duplicate, not a node.)
-- ============================================================
local NODE_VARIANT_IDS = {
    -- herb_tranquility (item 236761)
    [516932] = { species = "herb_tranquility", variant = "base" },
    [516988] = { species = "herb_tranquility", variant = "lush" },
    [516968] = { species = "herb_tranquility", variant = "wild" },
    [516973] = { species = "herb_tranquility", variant = "primal" },
    [516979] = { species = "herb_tranquility", variant = "voidbound" },
    [516967] = { species = "herb_tranquility", variant = "lightfused" },
    [612102] = { species = "herb_tranquility", variant = "transplant" },
    [612112] = { species = "herb_tranquility", variant = "transplant_lush" },

    -- herb_argentleaf (236776)
    [516936] = { species = "herb_argentleaf", variant = "base" },
    [516985] = { species = "herb_argentleaf", variant = "lush" },
    [516971] = { species = "herb_argentleaf", variant = "wild" },
    [516976] = { species = "herb_argentleaf", variant = "primal" },
    [516982] = { species = "herb_argentleaf", variant = "voidbound" },
    [516964] = { species = "herb_argentleaf", variant = "lightfused" },
    [612101] = { species = "herb_argentleaf", variant = "transplant" },
    [612111] = { species = "herb_argentleaf", variant = "transplant_lush" },

    -- herb_manalily (236778)
    [516937] = { species = "herb_manalily", variant = "base" },
    [516984] = { species = "herb_manalily", variant = "lush" },
    [516972] = { species = "herb_manalily", variant = "wild" },
    [516977] = { species = "herb_manalily", variant = "primal" },
    [516983] = { species = "herb_manalily", variant = "voidbound" },
    [516963] = { species = "herb_manalily", variant = "lightfused" },
    [612103] = { species = "herb_manalily", variant = "transplant" },
    [612113] = { species = "herb_manalily", variant = "transplant_lush" },

    -- herb_sanguithorn (236771)
    [516934] = { species = "herb_sanguithorn", variant = "base" },
    [516987] = { species = "herb_sanguithorn", variant = "lush" },
    [516969] = { species = "herb_sanguithorn", variant = "wild" },
    [516974] = { species = "herb_sanguithorn", variant = "primal" },
    [516980] = { species = "herb_sanguithorn", variant = "voidbound" },
    [516966] = { species = "herb_sanguithorn", variant = "lightfused" },
    [612105] = { species = "herb_sanguithorn", variant = "transplant" },
    [612115] = { species = "herb_sanguithorn", variant = "transplant_lush" },

    -- herb_azeroot (236774)
    [516935] = { species = "herb_azeroot", variant = "base" },
    [516986] = { species = "herb_azeroot", variant = "lush" },
    [516970] = { species = "herb_azeroot", variant = "wild" },
    [516975] = { species = "herb_azeroot", variant = "primal" },
    [516981] = { species = "herb_azeroot", variant = "voidbound" },
    [516965] = { species = "herb_azeroot", variant = "lightfused" },
    [612104] = { species = "herb_azeroot", variant = "transplant" },
    [612114] = { species = "herb_azeroot", variant = "transplant_lush" },

    -- ore_copper (items 237361/237359)
    [523281] = { species = "ore_copper", variant = "base" },
    [523282] = { species = "ore_copper", variant = "rich" },
    [523283] = { species = "ore_copper", variant = "seam" },
    [523286] = { species = "ore_copper", variant = "wild" },
    [523285] = { species = "ore_copper", variant = "primal" },
    [523287] = { species = "ore_copper", variant = "voidbound" },
    [523284] = { species = "ore_copper", variant = "lightfused" },

    -- ore_tin (237362/237363)
    [523288] = { species = "ore_tin", variant = "base" },
    [523289] = { species = "ore_tin", variant = "rich" },
    [523290] = { species = "ore_tin", variant = "seam" },
    [523292] = { species = "ore_tin", variant = "wild" },
    [523291] = { species = "ore_tin", variant = "primal" },
    [523293] = { species = "ore_tin", variant = "voidbound" },
    [523294] = { species = "ore_tin", variant = "lightfused" },

    -- ore_silver (237364/237365)
    [523295] = { species = "ore_silver", variant = "base" },
    [523297] = { species = "ore_silver", variant = "rich" },
    [523298] = { species = "ore_silver", variant = "seam" },
    [523300] = { species = "ore_silver", variant = "wild" },
    [523299] = { species = "ore_silver", variant = "primal" },
    [523301] = { species = "ore_silver", variant = "voidbound" },
    [523303] = { species = "ore_silver", variant = "lightfused" },
}

-- ============================================================
-- Overload (infused-node bonus sequence) -- PHASE 1 shipped Lightfused (cast
-- Overload -> ~10 Blooming Burst circles -> gather -> ~2 more circles).
-- PHASE 2 added Voidbound (cast Overload -> spawns EXTRA normal herb/ore
-- gather nodes right next to the player -> gather the original -> the
-- existing opportunistic detector sweeps the spawns). PHASE 3 adds Primal
-- (same shape as Voidbound: cast -> gather original -> detector sweeps the
-- summoned Motes, UNVERIFIED as a recognized gather object -- see
-- Gather.nextSubAfterApproach's primal branch) and Wild (cast -> starts a
-- DUEL, existing combatYieldTick pause/resume handles the fight, hard-gated
-- behind Gather.rotationLoaded -- see nextSubAfterApproach's wild branch).
-- All four now share Gather.overloadReady/castOverload/overloadPrecastTick
-- (Lightfused alone keeps its own circle-collection phase on top). One
-- table (not one local per variant/kind) for the 200-local-ceiling reason
-- every other small constant table in this file already follows
-- (NODE_VARIANT_IDS, VARIANT_SETTING, ESP_COLORS, ...).
-- ============================================================
local OVERLOAD_SPELLS = {
    lightfused = { herb = 1225128, ore = 1225818 },
    voidbound  = { herb = 1225144, ore = 1225820 },
    wild       = { herb = 1225150, ore = 1225819 },
    primal     = { herb = 1225137, ore = 1225817 },
    infused    = { herb = 1223014, ore = 1225392 }, -- generic/base fallback, unused
}

-- Lightfused "Blooming Burst" (object id 259948, Type Friendly) bonus-circle
-- sequence config. Every bound below exists so the sequence can NEVER hang
-- the route waiting on a circle that despawned/never spawned -- see
-- Gather.lfCirclesTick further down for how each is used. Bundled into one
-- table for the same reason as OVERLOAD_SPELLS above.
local LIGHTFUSED_CIRCLE = {
    objectId = 259948,   -- "Blooming Burst"
    preTarget = 10,       -- best-effort target BEFORE the node gather (overload ON only)
    postTarget = 2,        -- best-effort target AFTER the node gather (always, ON or OFF)
    holdRadius = 4,        -- yd -- "standing in" the circle
    scanRadius = 60,        -- yd -- how far to look for the next nearest circle
    seekTimeout = 12,        -- seconds -- give up chasing ONE particular circle, try another
    standTimeout = 10,        -- seconds -- give up waiting for a stood-in circle to despawn
    perCircleBudget = 4,       -- seconds folded into the overall phase deadline per target circle
    graceSeconds = 6,           -- seconds -- flat grace added on top of perCircleBudget*target
}

-- NOTE: the `.id` fields on HERB_NODES/ORE_NODES above are each species'
-- BASE object id only -- detection now matches ID-FIRST via NODE_VARIANT_IDS
-- (idNodeMatch, defined after the settings/VARIANT_SETTING table below,
-- since it needs those toggles), falling back to NAME SUBSTRING (every
-- variant's ObjectName contains its base name -- matchNodeName()) for any id
-- not in that table. GetNodesByType(ids) is not used for detection anywhere
-- in this file.

-- ============================================================
-- Treasure routes -- {name, uiMap, x%, y%}. Converted map% -> world on use via
-- C_Map.GetWorldPosFromMapPos (see mapPercentToWorld below).
-- ============================================================
local MINING_TREASURES = {
    { name = "Solid Ore Punchers",         uiMap = 2395, x = 37.96, y = 45.35 },
    { name = "Spare Expedition Torch",     uiMap = 2413, x = 38.79, y = 65.89 },
    { name = "Spelunker's Lucky Charm",    uiMap = 2437, x = 41.99, y = 46.51 },
    { name = "Amani Expert's Chisel",      uiMap = 2536, x = 33.62, y = 65.74 },
    { name = "Star Metal Deposit",         uiMap = 2405, x = 41.80, y = 38.25 },
    { name = "Glimmering Void Pearl",      uiMap = 2444, x = 28.23, y = 38.59 },
    { name = "Lost Voidstorm Satchel",     uiMap = 2444, x = 54.17, y = 51.49 },
    { name = "Miner's Guide to Voidstorm", uiMap = 2444, x = 30.48, y = 69.07 },
}

local HERB_TREASURES = {
    { name = "Simple Leaf Pruners",         uiMap = 2393, x = 48.86, y = 75.93 },
    { name = "A Spade",                     uiMap = 2395, x = 64.19, y = 30.41 },
    { name = "Blooming Bud",                uiMap = 2413, x = 38.17, y = 66.97 },
    { name = "Lightbloom Root",             uiMap = 2413, x = 36.60, y = 25.08 },
    { name = "Planting Shovel",             uiMap = 2413, x = 51.23, y = 55.65 },
    { name = "Harvester's Sickle",          uiMap = 2413, x = 76.06, y = 51.10 },
    { name = "Peculiar Lotus",              uiMap = 2405, x = 34.65, y = 57.00 },
    { name = "Sweeping Harvester's Scythe", uiMap = 2437, x = 41.91, y = 46.03 },
}

-- ============================================================
-- Settings -- declared as data; the Plugins panel renders them. Two action
-- buttons drive the treasure routes; forward-declare their toggle functions
-- so the settings table (defined before the route logic below) can close
-- over them.
-- ============================================================
local treasureMiningToggle, treasureHerbToggle

-- Prefix a checkbox label with the item's inline icon (|T<fileID>:14:14|t),
-- falling back to the plain name if the icon can't be resolved (item not yet
-- cached client-side, etc).
local function checkboxLabel(name, itemId)
    local icon = safeItemIcon(itemId)
    if icon then
        return "|T" .. icon .. ":14:14|t " .. name
    end
    return name
end

-- Travel Form (Druid, spell 783) label icon -- resolved once at load. Works on
-- either API shape (C_Spell.GetSpellTexture on modern clients, GetSpellTexture
-- as a NilName-style global fallback).
local TRAVEL_FORM_SPELL_ID = 783
local function travelFormLabel()
    local ic
    pcall(function()
        if C_Spell and C_Spell.GetSpellTexture then
            ic = C_Spell.GetSpellTexture(TRAVEL_FORM_SPELL_ID)
        end
    end)
    if not ic then
        pcall(function()
            if type(GetSpellTexture) == "function" then
                ic = GetSpellTexture(TRAVEL_FORM_SPELL_ID)
            end
        end)
    end
    return ic and ("|T" .. ic .. ":14:14|t Use Travel Form") or "Use Travel Form"
end

-- Flight-tuning slider/checkbox defaults, mirroring AA.Flight.config's own
-- DEFAULT_CONFIG so the settings panel always starts in sync with the flight
-- engine even before AA.Flight has loaded.
-- flight_max_dive default lowered 83 -> 40 (moderate-glide dive method, see
-- AA.Flight's GATHER_MAX_DIVE_PITCH/SetMaxDive) -- a near-vertical node dive
-- destabilizes the Dragonriding momentum model and bounces off nodes
-- instead of landing; SetMaxDive itself allows the full 5-90deg range
-- (user-controlled), this is just the default.
local FLIGHT_SETTINGS_FALLBACK = {
    flight_max_dive = 40, flight_max_climb = 40, flight_cruise_altitude = 40,
    flight_vigor_reserve = 1, flight_use_second_wind = true,
    flight_approach_speed = 55, flight_flare_altitude = 6, flight_turn_rate = 180,
}

-- Read a live default from AA.Flight's config API if available, else fall
-- back to the hardcoded value above (e.g. AA.Flight not loaded yet/at all).
local function flightDefault(getter, fallback)
    if AA.Flight and AA.Flight[getter] then
        local ok, v = pcall(AA.Flight[getter], AA.Flight)
        if ok and type(v) == "number" then return v end
        if ok and type(v) == "boolean" then return v end
    end
    return fallback
end

-- ============================================================
-- Settings shim: AA.Config-backed accessor exposing the SAME :Get/:Set/
-- :OnChange contract AA.Plugins:DefineSettings used to return (see
-- systems/plugin_settings.lua's Handle), so every S:Get(...) call in the
-- body below (~150 call sites, unmodified) keeps working verbatim. Specs are
-- data-only (same shape the old Plugins-panel spec renderer consumed); this
-- script's own inline settings panel (near the bottom of this file) renders
-- them the same way plugins.lua's detail view did.
-- ============================================================
local CFG_NS = "herbminer"
local function cfgKey(key) return CFG_NS .. "." .. key end

local SETTINGS_SPECS = {
    { type = "header", label = "Navigation", column = 2 },
    -- The single Route control (replaces the old "Route Mode" toggle): pick a
    -- route and the bot flies+gathers it; leave it on "None" and the bot stays
    -- idle. "Auto" = the built-in route for whatever zone you're currently in;
    -- any other value is a RouteRegistry key (builtin: or user:). Options are
    -- resolved live so freshly-recorded user routes appear without a reload;
    -- built-in zone names come from C_Map.GetMapInfo.
    { type = "tree", key = "route_select", label = "Route", default = "none", column = 2,
      optionsFn = function()
          -- Blank leaf = off; "Auto" = built-in for the current zone; then
          -- "My Routes" (user recordings) at the top, then one expandable group
          -- PER EXPANSION newest-first (Midnight..Classic) -- every expansion is
          -- listed even with no routes yet ("(no routes yet)" placeholder).
          -- Routes drop into their @expansion group; unknown labels fall to "Other".
          -- Vanilla-lineage builds: recorded routes only. Auto and the built-in
          -- groups are retail map-% data that lands nowhere on these clients.
          local userOnly = false
          pcall(function() userOnly = AA._HerbMinerClassic.noFlight() end)
          local opts = { { key = "none", text = "" } }
          if not userOnly then opts[2] = { key = "auto", text = "Auto (current zone)" } end
          -- Newest-first display order (Midnight at top, Classic at bottom).
          local EXPANSIONS = { "Midnight", "The War Within", "Dragonflight", "Shadowlands",
              "Battle for Azeroth", "Legion", "Warlords of Draenor", "Mists of Pandaria",
              "Cataclysm", "Wrath of the Lich King", "The Burning Crusade", "Classic" }
          local byExp, userKids, otherKids = {}, {}, {}
          local reg = AA.HerbMinerRouteRegistry
          if reg then
              reg:Discover()  -- fresh scan so routes recorded mid-session appear
              for _, e in ipairs(reg:List()) do
                  local nm = e.name or "Route"
                  if e.source ~= "user" and C_Map and C_Map.GetMapInfo then
                      -- pcall per the ForceTaint_Strong rule: a bad/edited @map id
                      -- must not throw out of optionsFn and abort the panel render.
                      local ok, info = pcall(C_Map.GetMapInfo, e.map)
                      if ok and info and info.name and info.name ~= "" then nm = info.name end
                  end
                  local leaf = { key = e.key, text = nm }
                  if e.source == "user" then
                      userKids[#userKids + 1] = leaf
                  else
                      local exp, known = e.expansion or "Other", false
                      for _, x in ipairs(EXPANSIONS) do if x == exp then known = true break end end
                      if known then byExp[exp] = byExp[exp] or {}; table.insert(byExp[exp], leaf)
                      else otherKids[#otherKids + 1] = leaf end
                  end
              end
          end
          local PLACEHOLDER = { text = "(no routes yet)", color = { 0.5, 0.5, 0.5 } }  -- no key = non-selectable
          opts[#opts + 1] = { group = "My Routes", children = (#userKids > 0) and userKids or { PLACEHOLDER } }
          if userOnly then return opts end
          for _, exp in ipairs(EXPANSIONS) do
              local kids = byExp[exp]
              opts[#opts + 1] = { group = exp, children = (kids and #kids > 0) and kids or { PLACEHOLDER } }
          end
          if #otherKids > 0 then opts[#opts + 1] = { group = "Other", children = otherKids } end
          return opts
      end },
    -- --- Navigation (left column, under the "Navigation" header above) ---
    -- Default ON: a Druid flies by Travel Form out of the box (no mount needed).
    -- Untick to use the flying mount from Navigation -> Settings. Hidden + forced
    -- off for non-Druids (druidOnly), who always use the selected flying mount.
    { type = "checkbox", key = "use_travel_form", label = travelFormLabel(), default = true, druidOnly = true, column = 2 },
    { type = "checkbox", key = "avoid_caves", label = "Avoid Caves", default = true, column = 2 },
    -- Elite avoidance (owner, 2026-08-04). Skips a node with a living
    -- hostile-or-neutral elite within Gather.ELITE_RADIUS (40yd). Default ON --
    -- the setting was asked for to AVOID them, so shipping it off would mean the
    -- feature does nothing until found. Untick to gather regardless.
    { type = "checkbox", key = "avoid_elites", label = "Avoid Elites", default = true, column = 2 },
    -- Owner/users 2026-11-08 -- see Gather.nodeSkipReason. Skip a node another
    -- player is gathering (unreadable = not skipped).
    { type = "checkbox", key = "skip_busy_nodes", label = "Skip Nodes Others Are Gathering", default = true, column = 2 },
    -- Skip a node more than this many yards above/below the walked route
    -- (0 = off). Walked routes only, so hidden where the bot flies. Literal 15
    -- mirrors Gather.ROUTE_HEIGHT_DEFAULT (Gather is declared below this table).
    { type = "slider", key = "max_route_height", label = "Max Height From Route (yd, 0 = off)",
      min = 0, max = 60, step = 1, default = 15, column = 2,
      visibleIf = function() return AA._HerbMinerClassic.noFlight() end },
    -- User suggestion 2026-11-08 -- see Gather.onTheWayDecide. While walking to
    -- a node, gather a closer one lying on the way first. Width = yards either
    -- side of the line to the target (0 = off). Literal 15 mirrors
    -- Gather.ONTHEWAY_WIDTH_DEFAULT (Gather is declared below this table).
    { type = "checkbox", key = "gather_on_the_way", label = "Gather Nodes On The Way", default = true, column = 2 },
    { type = "slider", key = "on_the_way_width", label = "On The Way Width (yd, 0 = off)",
      min = 0, max = 100, step = 1, default = 15, column = 2 },
    -- Flight tuning (AA.Flight config API). Dive/climb/approach/flare/turn are
    -- hardcoded (see the FLIGHT_DISPATCH block); only these four stay user-facing.
    { type = "header", label = "Flight Tuning", column = 2 },
    { type = "input", key = "flight_cruise_altitude", label = "Cruise Altitude (yd)", min = 15, max = 100, numeric = true, maxLength = 3,
      default = flightDefault("GetCruiseAltitude", FLIGHT_SETTINGS_FALLBACK.flight_cruise_altitude), column = 2 },
    { type = "input", key = "flight_vigor_reserve", label = "Vigor Reserve", min = 0, max = 2, numeric = true, maxLength = 1,
      default = flightDefault("GetVigorReserve", FLIGHT_SETTINGS_FALLBACK.flight_vigor_reserve), column = 2 },
    { type = "checkbox", key = "flight_use_second_wind", label = "Use Second Wind",
      default = flightDefault("GetUseSecondWind", FLIGHT_SETTINGS_FALLBACK.flight_use_second_wind), column = 2 },

    -- ===== Herbs (LEFT column) ===== per-species detection (ticked = gather).
    { type = "header", label = "Herbs" },
    { type = "checkbox", key = "herb_tranquility", label = checkboxLabel("Tranquility Bloom", 236761), default = true },
    { type = "checkbox", key = "herb_argentleaf",  label = checkboxLabel("Argentleaf", 236776), default = true },
    { type = "checkbox", key = "herb_manalily",    label = checkboxLabel("Mana Lily", 236778), default = true },
    { type = "checkbox", key = "herb_sanguithorn", label = checkboxLabel("Sanguithorn", 236771), default = true },
    { type = "checkbox", key = "herb_azeroot",     label = checkboxLabel("Azeroot", 236774), default = true },
    -- Species-agnostic: matches ANY node whose name contains "transplant".
    { type = "checkbox", key = "transplant_plants", label = "Transplanted Plants", default = true },
    -- Rich Soil + seeds are herbalism (plant seeds in Rich Soil -> herbs).
    { type = "checkbox", key = "soil_rich",  label = checkboxLabel("Rich Soil", 237497), default = true },
    -- Gates spending seeds at a Rich Soil. Off => Rich Soil skipped entirely.
    { type = "checkbox", key = "use_seeds",  label = "Use Seeds", default = true },
    { type = "action", key = "treasure_herb", label = "Gather Herbalism Treasures",
      onClick = function() if treasureHerbToggle then treasureHerbToggle() end end },
    -- ===== Ores (LEFT column) =====
    { type = "header", label = "Ores" },
    { type = "checkbox", key = "ore_copper", label = checkboxLabel("Refulgent Copper", 237361), default = true },
    { type = "checkbox", key = "ore_tin",    label = checkboxLabel("Umbral Tin", 237362), default = true },
    { type = "checkbox", key = "ore_silver", label = checkboxLabel("Brilliant Silver", 237364), default = true },
    { type = "action", key = "treasure_mining", label = "Gather Mining Treasures",
      onClick = function() if treasureMiningToggle then treasureMiningToggle() end end },
    -- ===== Overload (LEFT column) ===== per-variant "infused" node handling.
    -- Each checkbox is BOTH a detection gate (OFF = that infused variant is
    -- never targeted at all, unchanged since before this feature -- see
    -- idNodeMatch/matchNodeName's VARIANT_SETTING gate) AND, for all FOUR
    -- variants now live (Lightfused: PHASE 1, Voidbound/Primal: PHASE 2/3,
    -- Wild: PHASE 3), the "overload this node when we reach it" switch: ON
    -- casts Overload (OVERLOAD_SPELLS, spell id per herb/ore) -- Lightfused
    -- then works the Blooming Burst circle sequence; Voidbound/Primal's cast
    -- spawns extra nearby gather objects (nodes / Motes of Primal Energy --
    -- the latter UNVERIFIED as a recognized gather object, see
    -- Gather.nextSubAfterApproach's primal branch) that the existing
    -- opportunistic detector sweeps up on its own; Wild's cast starts a
    -- DUEL with the Avatar of Nalorakk, paused/resumed by the existing
    -- combatYieldTick exactly like any other combat interruption -- see
    -- Gather.overloadPrecastTick. OFF (only reachable if toggled off
    -- mid-approach, after detection already accepted the node) just gathers
    -- it normally either way. See Gather.nextSubAfterApproach below.
    -- Wild defaults OFF (opt-in, unlike the other three) -- it's the only
    -- variant that risks starting a fight, and additionally hard-requires a
    -- loaded combat rotation (Gather.rotationLoaded) before it will EVER
    -- cast, regardless of this toggle.
    { type = "header", label = "Overload" },
    { type = "checkbox", key = "enable_voidbound",  label = "Enable Voidbound",  default = true },
    { type = "checkbox", key = "enable_wild",       label = "Enable Wild",       default = false },
    { type = "checkbox", key = "enable_lightfused", label = "Enable Lightfused", default = true },
    { type = "checkbox", key = "enable_primal",     label = "Enable Primal",     default = true },
    -- ===== General (RIGHT column) ===== shared display / consumables.
    { type = "header", label = "General", column = 2 },
    { type = "checkbox", key = "show_esp", label = "Show Node ESP", default = true, column = 2 },
    { type = "checkbox", key = "use_teas", label = "Use Teas", default = false, column = 2 },
    { type = "checkbox", key = "use_firewater", label = "Use Darkmoon Firewater", default = false, column = 2 },
    -- Default ON (owner, 2026-08-04: "we should be using all KP items the same
    -- way we do teas and darkmoon firewater" -- and teas/firewater are the
    -- things the user ticks on). Count-gated and use-until-gone, so it is a
    -- no-op for anyone carrying none.
    { type = "checkbox", key = "use_kp_items", label = "Use KP Items", default = true, column = 2 },
}

-- V1 pre-seeded AA.Config here with every spec's default, via
-- AA.Config:RegisterDefaults(CFG_NS, defaults). V2's Config has :Get(path,
-- default) and :Set(path, value) and no bulk-defaults call at all.
--
-- Nothing is lost and nothing needs adding, because S:Get (below) ALREADY
-- falls back to the spec's own `default` field when the config key is unset --
-- that fallback is V1's code, not something written for this port. The
-- pre-seed only ever mattered for a reader going at AA.Config directly rather
-- than through S, and this file has none.
--
-- Deliberately not reimplemented as a loop of :Set calls: that would WRITE a
-- copy of every default into the character profile on first load, which then
-- stops tracking any later change to the default in this file. An unset key
-- meaning "use the current default" is the better behaviour, and it is what
-- happens now.

-- ============================================================
-- CLASSIC PER-SPECIES NODE TABLES -- built from the flavour lists [CBGATH-4.11]
-- ============================================================
-- MEASURED 2026-09-21 on Classic Beta 1.60.1.69913 (Elwynn Forest, live nodes
-- streamed in). THE GATHERER DETECTED NOTHING ON THIS CLIENT AT ALL, and the
-- reason was not the subtype work in [CBGATH-4.9] -- it was that every piece of
-- species data in this file is MIDNIGHT's:
--
--   HERB_NODES / ORE_NODES  Tranquility Bloom, Argentleaf, Mana Lily,
--                           Sanguithorn, Azeroot / Refulgent Copper, Umbral
--                           Tin, Brilliant Silver. None of these exist in 1.60.
--   NODE_VARIANT_IDS        object ids 516932-612115 / 523281-523303. A vanilla
--                           node id (Copper Vein 1731) is not in the table.
--   catchAllNodeMatch       hardcoded off, so the type-3 path never runs.
--
-- All three matchers therefore miss, every pass, for every node. Measured in
-- the same probe: Copper Vein id=1731 at 149yd and Silverleaf id=1617 at 183yd
-- were both sitting in AA.ObjectManager.gameobjects the whole time.
--
-- === HOW A NODE IS IDENTIFIED HERE, AND WHY NOT BY SUBTYPE =================
--
-- On this client the gathering-node subtype is 3 (CHEST) and 3 IS SHARED. In
-- the same 12-object sample: Copper Vein 1731 t=3, Silverleaf 1617 t=3,
-- *Water Barrel 3658 t=3*, *Clara's Fresh Apples 142076 t=3*. `lootable` and
-- `canLoot` read TRUE on all twelve -- chairs, campfires and NPCs included --
-- so neither carries any information either.
--
-- So identification is ENTRY ID FIRST, name second, and the subtype is only
-- ever a veto:
--
--   1. id    NODE_VARIANT_IDS[id], rebuilt below from the per-flavour lists
--            (aa/data/classic_beta/herb_nodes.lua 28 ids, mining_nodes.lua 26).
--            This is exact: 1731 and 1617 match, 3658 and 142076 cannot.
--   2. name  matchNodeName's substring fallback, against the SAME species
--            names, for an id the list has not got yet (the list is inherited
--            vanilla data and NOT VERIFIED -- see the generated files' header).
--   3. veto  classicSubtypePlausible() below rejects a candidate whose subtype
--            is READ and is not 3. An unreadable subtype does not reject -- a
--            nil is a question, not an answer.
--
-- The subtype is never a positive signal on its own, which is the whole point:
-- a rule that said "type 3 = node" would have the bot mining the Water Barrel.
--
-- === MANY IDS PER SPECIES =================================================
--
-- The vein lists carry several ids for one name (Copper Vein 1731 AND 103714;
-- Iron Deposit 1735, 103710, 103712; Rich Thorium Vein 175404, 176644 ...), so
-- the tables are grouped BY NAME and every id for a name maps to that one
-- species key. Reading the data's own `byName` instead would silently keep only
-- the LAST id per name -- and for Copper Vein that discards 1731, the one id
-- actually measured live.
--
-- === WHAT IS NOT DONE ======================================================
--
-- * No skill gate. The rows' `skillLevel` is 1 for every node including Small
--   Thorium Vein, so it cannot be used to skip a vein this character cannot
--   mine. A too-hard node fails its cast and is ghost-blacklisted instead.
-- * No route data. aa/data/gather_herb.lua / gather_mine.lua (AA.GatherCoords)
--   have no classic_beta variant, so Route Mode has retail coordinates only.
--   Live scanning is the path that works here; route_select defaults to "none".
-- ============================================================
AA._HerbMinerClassic = {
    built       = false, -- the decision has been made (and applied, if classic)
    active      = false, -- the classic tables are the ones installed
    flavour     = nil,   -- the client's flavour string, memoised by getFlavour()
    flavourDone = false,
    attempts = 0,
    herbs    = 0,
    ores     = 0,
    ids      = 0,
}

-- Settings key fragment for a species name. ASCII, lowercase, deterministic --
-- the key is persisted in the character profile, so it must not drift between
-- sessions. "Khadgar's Whisker" -> "khadgar_s_whisker".
function AA._HerbMinerClassic.slug(name)
    -- ONE implementation, shared with the tree builder. The tree's leaves
    -- toggle the settings key detection reads, so if these two ever disagreed
    -- the panel would silently control nothing.
    if AA.GathererNodeTree and AA.GathererNodeTree.Slug then
        local okS, v = pcall(AA.GathererNodeTree.Slug, name)
        if okS and type(v) == "string" and v ~= "" then return v end
    end
    local out
    pcall(function()
        local t = tostring(name):lower():gsub("[^a-z0-9]+", "_")
        out = (t:gsub("^_+", ""):gsub("_+$", ""))
    end)
    if type(out) == "string" and out ~= "" then return out end
    return nil
end

-- The per-flavour list rows, id -> row. AA.Lists:Entries is preferred (it is
-- the user-editable view, so an edit in the Lists panel reaches the gatherer);
-- the raw harvest table is the fallback for a build where Lists is absent.
-- RETURNS A MAP KEYED BY ID -- `#rows` is ALWAYS 0 on it. Counting with `#` is
-- the exact mistake that once produced a confident "the gathering lists are
-- EMPTY" finding against lists holding 417 rows.
function AA._HerbMinerClassic.rows(listKey, harvestKey)
    -- ONE implementation, shared with questing's Exploration errands (which
    -- pick herbs and mine nodes with this script NOT loaded): the body below
    -- was moved to aa/systems/gather_nodes.lua and this delegates to it. The
    -- body stays as the fallback for a build where that module is absent --
    -- the same arrangement as slug() above. Same rows, same count.
    if AA.GatherNodes and AA.GatherNodes.Rows then
        local okR, r, c = pcall(AA.GatherNodes.Rows, listKey, harvestKey)
        if okR then return r, c or 0 end
    end
    local rows
    pcall(function()
        if AA.Lists and AA.Lists.Entries then rows = AA.Lists:Entries(listKey) end
    end)
    local n = 0
    if type(rows) == "table" then for _ in pairs(rows) do n = n + 1 end end
    if n > 0 then return rows, n end
    pcall(function()
        local t = AA[harvestKey]
        if type(t) == "table" and type(t.info) == "table" then rows = t.info end
    end)
    n = 0
    if type(rows) == "table" then for _ in pairs(rows) do n = n + 1 end end
    if n > 0 then return rows, n end
    return nil, 0
end

-- Item ids a species yields, for confirm_loot's bag delta and the ESP icon.
-- The row's `loot` is the generator's filtered, pct-sorted strip ({i=,f=,p=});
-- `contents` is the raw Wowhead scrape and is full of 0%-chance junk (Copper
-- Vein's contents lists Tough Jerky and Murloc Fin), so it is not used. Only
-- the real yields are kept: an empty list is fine -- nodeItemIds() then falls
-- through to its no-items case and confirm_loot succeeds on cast completion.
function AA._HerbMinerClassic.itemsFor(row)
    local items = {}
    if type(row) ~= "table" or type(row.loot) ~= "table" then return items end
    for _, l in ipairs(row.loot) do
        if type(l) == "table" and type(l.i) == "number" then
            local p = tonumber(l.p) or 0
            if p >= 20 then items[#items + 1] = l.i end
        end
    end
    if #items == 0 then
        local first = row.loot[1]
        if type(first) == "table" and type(first.i) == "number" then items[1] = first.i end
    end
    return items
end

-- Group `rows` by species NAME and append one def per species to `out`, filling
-- NODE_DEF_BY_KEY and NODE_VARIANT_IDS for every id that carries that name.
-- `kind` is set EXPLICITLY ("herb"/"ore") rather than inferred from the
-- presence of `.items`: these defs all have items, and espTick's
-- `nodeDef.kind or (nodeDef.items and "ore" or "herb")` would colour every
-- classic herb as ore without it.
function AA._HerbMinerClassic.build(rows, prefix, kind, out)
    local byName, order = {}, {}
    for id, row in pairs(rows) do
        local nm = (type(row) == "table") and row.name or nil
        if type(id) == "number" and type(nm) == "string" and nm ~= "" then
            if not byName[nm] then
                byName[nm] = { ids = {}, row = row }
                order[#order + 1] = nm
            end
            local b = byName[nm].ids
            b[#b + 1] = id
        end
    end
    table.sort(order)
    local added = 0
    for _, nm in ipairs(order) do
        local b = byName[nm]
        local key = prefix .. (AA._HerbMinerClassic.slug(nm) or "")
        if key ~= prefix and not NODE_DEF_BY_KEY[key] then
            table.sort(b.ids)
            local def = {
                key   = key,
                id    = b.ids[1],
                name  = nm,
                kind  = kind,
                items = AA._HerbMinerClassic.itemsFor(b.row),
            }
            out[#out + 1] = def
            NODE_DEF_BY_KEY[key] = def
            for _, id in ipairs(b.ids) do
                NODE_VARIANT_IDS[id] = { species = key, variant = "base" }
                AA._HerbMinerClassic.ids = AA._HerbMinerClassic.ids + 1
            end
            added = added + 1
        end
    end
    return added
end

-- Rewrite SETTINGS_SPECS in place: drop every retail species checkbox and every
-- Midnight-only mechanic (Rich Soil / seeds / Transplanted / the four Overload
-- variants / the two treasure-route buttons -- none of which exist in 1.60),
-- then insert the generated per-species checkboxes under the existing Herbs and
-- Ores headers. In place, because S:Get resolves an unset key's default by
-- scanning this very table (see the shim below) and HerbMinerPanel:Create
-- renders it.
function AA._HerbMinerClassic.spliceSettings()
    local DROP = {
        transplant_plants = true, soil_rich = true, use_seeds = true,
        enable_voidbound = true, enable_wild = true, enable_lightfused = true,
        enable_primal = true, treasure_herb = true, treasure_mining = true,
    }
    -- route_select STAYS on these builds: recorded (My Routes) routes work
    -- here. Its optionsFn hides Auto and the built-in groups instead, which
    -- are the only entries with no usable coordinates on this lineage.
    -- === THE RETAIL BLOCK, HIDDEN NOT DELETED (owner, 2026-09-22) ==========
    -- Every one of these still ships and still works on retail; they are only
    -- taken off the panel where they cannot do anything. Verdict per row, all
    -- traced to the code that reads the setting:
    --
    --   flight_cruise_altitude  -> AA.Flight:SetCruiseAltitude -> flight.lua's
    --       GATHER_CRUISE_MARGIN. Not a dragonriding concept, but on these
    --       builds noFlight() forces walkIt/groundOnly and blocks the
    --       ground->flight escalation, so no flight leg is ever taken and
    --       nothing reads it. HIDDEN: dead in context, not retail-only.
    --   flight_vigor_reserve    -> Flight.config.ASCENT_RESERVE, read by
    --       _vigorAvailable (PowerType 25 "AlternateMount") and Skyward
    --       Ascent. Neither exists on 1.60. HIDDEN: no equivalent.
    --   flight_use_second_wind  -> gates a cast of spell 459214. Does not
    --       exist on 1.60. HIDDEN: no equivalent. (Note there IS a Warrior
    --       "Second Wind" on classic -- a name collision, not a reason to
    --       keep a dragonriding toggle.)
    --   use_teas    -> Azeroot / Sanguithorn / Argentleaf Tea, matched BY
    --       NAME, granting "Relaxed". Midnight gathering consumables.
    --       HIDDEN: nothing on 1.60 can match those names.
    --   use_kp_items -> 42 rows matched by NUMERIC item id 237496-263463,
    --       all Midnight Knowledge Point items. HIDDEN: no id can resolve.
    --       This is the one that shipped default=true, so it was costing a
    --       count read per item per consumable pass for nothing.
    --   use_firewater -> "Darkmoon Firewater", matched BY NAME, not by a
    --       retail id. I COULD NOT PROVE THIS ONE EITHER WAY: GetItemInfo by
    --       name answers nil for an item not in the local cache, and the
    --       shipped item_names tables do not contain it on EITHER flavour --
    --       the retail control is also a miss, so the table simply does not
    --       cover it and its absence proves nothing. Hidden on the owner's
    --       explicit instruction, and flagged here as the one of the seven
    --       that is unproven rather than measured.
    --   use_travel_form -> Druid Travel Form (783), which DOES exist in 1.60.
    --       But its only consumer is opts.flightForm inside the flight branch
    --       that noFlight() forces past, so it renders and is never read.
    --       HIDDEN: dead in context.
    --
    -- The "Flight Tuning" header goes with its three rows, or it would sit
    -- over an empty section.
    if AA._HerbMinerClassic.noFlight() then
        DROP.flight_cruise_altitude = true
        DROP.flight_vigor_reserve = true
        DROP.flight_use_second_wind = true
        DROP.use_teas = true
        DROP.use_firewater = true
        DROP.use_kp_items = true
        DROP.use_travel_form = true
    end
    local kept = {}
    for _, spec in ipairs(SETTINGS_SPECS) do
        local k, drop = spec.key, false
        if type(k) == "string" and (DROP[k] or k:find("^herb_") or k:find("^ore_")) then
            drop = true
        end
        if spec.type == "header" and spec.label == "Overload" then drop = true end
        if spec.type == "header" and spec.label == "Flight Tuning"
           and AA._HerbMinerClassic.noFlight() then drop = true end
        if not drop then kept[#kept + 1] = spec end
    end
    local rebuilt = {}
    for _, spec in ipairs(kept) do
        rebuilt[#rebuilt + 1] = spec
        local list
        if spec.type == "header" and spec.label == "Herbs" then list = HERB_NODES
        elseif spec.type == "header" and spec.label == "Ores" then list = ORE_NODES end
        if list then
            -- ONE tree picker per kind, not 28 + 19 loose checkboxes (owner,
            -- 2026-09-22: "rather than a list of checkboxes, can we show a
            -- dropdown ... with expansions, they can then be clicked to expand
            -- all zones, then click into zones to show all herbs in that
            -- zone"). Falls back to the flat checkbox list if the tree module
            -- or the widget is missing, so a degraded build still exposes
            -- every species rather than none.
            local kind = (list == HERB_NODES) and "herb" or "ore"
            if AA.GathererNodeTree and AA.UI and AA.UI.TreeCheckDropdown then
                rebuilt[#rebuilt + 1] =
                    AA._HerbMinerClassic.pickerSpec(kind, spec.label)
            else
                for _, n in ipairs(list) do
                    rebuilt[#rebuilt + 1] = {
                        type = "checkbox", key = n.key, default = true,
                        label = checkboxLabel(n.name, n.items and n.items[1]),
                    }
                end
            end
        end
    end
    for i = #SETTINGS_SPECS, 1, -1 do SETTINGS_SPECS[i] = nil end
    for i = 1, #rebuilt do SETTINGS_SPECS[i] = rebuilt[i] end
end

-- Expansion > Zone > Species picker state, one per kind. Built once and cached
-- because the panel's valuesFn/onChange both need the leafKey -> species index,
-- and a leaf must resolve to the same species key every time it is clicked.
AA._HerbMinerClassic.trees = {}

function AA._HerbMinerClassic.treeFor(kind)
    local C = AA._HerbMinerClassic
    local cached = C.trees[kind]
    if cached then return cached.tree, cached.byKey end
    local T = AA.GathererNodeTree
    if not T then return {}, {} end
    local listKey, harvest, prefix
    if kind == "herb" then
        listKey, harvest, prefix = "herb_nodes", "HerbNodes", "herb_"
    else
        listKey, harvest, prefix = "mining_veins", "MiningNodes", "ore_"
    end
    local rows = C.rows(listKey, harvest)
    local tree = {}
    if rows then tree = T.Build(rows, { prefix = prefix }) end
    local byKey = {}
    for _, leaf in ipairs(T.Leaves(tree)) do byKey[leaf.key] = leaf end
    C.trees[kind] = { tree = tree, byKey = byKey }
    return tree, byKey
end

-- The settings spec for one picker. The species setting is the single source
-- of truth; every leaf's tick is DERIVED from it, so a species that grows in
-- eleven zones shows the same state under all eleven and one click moves all
-- of them. MISSING = TICKED is the widget's own rule, which is why an
-- untouched species reads as enabled without writing anything.
-- NOTE: the settings shim `S` is a module local declared FURTHER DOWN this
-- file, so it is not in this closure's lexical scope -- referencing it here
-- would compile fine and then read a nil GLOBAL at runtime, and the picker
-- would silently control nothing. Reach it through AA._HerbMinerSettings,
-- which is the same table, resolved when the callback actually runs.
function AA._HerbMinerClassic.pickerSpec(kind, label)
    local C = AA._HerbMinerClassic
    return {
        type = "treecheck",
        key = "__nodetree_" .. kind,
        label = label,
        visibleRows = 14,
        tooltip = "Expansion > Zone > species. Untick a species (or a whole "
            .. "zone or expansion) to stop gathering it. These are inherited "
            .. "vanilla node ids and only four are confirmed to exist in this "
            .. "client, so a species listed here may simply never appear.",
        optionsFn = function()
            local tree = C.treeFor(kind)
            return tree
        end,
        valuesFn = function()
            local _, byKey = C.treeFor(kind)
            local vals, SS = {}, AA._HerbMinerSettings
            if not SS then return vals end
            for key, leaf in pairs(byKey) do
                vals[key] = (SS:Get(leaf.species) ~= false)
            end
            return vals
        end,
        onChange = function(changes)
            local _, byKey = C.treeFor(kind)
            local SS = AA._HerbMinerSettings
            if not SS then return end
            for key, on in pairs(changes or {}) do
                local leaf = byKey[key]
                if leaf and leaf.species then SS:Set(leaf.species, on and true or false) end
            end
            -- Drop the memoised base list so the overlay follows the click on
            -- the very next frame instead of up to 0.25s later.
            C._bases, C._basesUntil = nil, nil
        end,
    }
end

-- Idempotent. Returns true once the classic tables are installed, false on
-- retail (or on an unrecognised flavour -- AA.IsClassicFlavour answers false
-- there, and falling back to the retail tables is the safe direction: they
-- simply match nothing, whereas guessing classic would install vanilla ids on
-- a client whose enum we have not measured).
--
-- NOT CACHED AT LOAD. The lists are engine data and may not be populated when
-- this script is first required, so a "no rows" answer is retried rather than
-- frozen -- a nil is a question. After NODE_LIST_MAX_ATTEMPTS it gives up once,
-- loudly, instead of re-reading the config forever.
function AA._HerbMinerClassic.ensure()
    local C = AA._HerbMinerClassic
    if C.built then return C.active end

    -- The FLAVOUR STRING, not just a classic/retail boolean. The three
    -- decisions below do not share a boundary:
    --   node tables   every non-retail flavour (the lists are per-flavour)
    --   ground-only   only the vanilla-lineage builds, which have no flying
    --   subtype veto  only classic_beta, the one build where 3 was MEASURED
    -- `classic` is Mists 5.5.4: it has flying and a post-Cataclysm world, so
    -- lumping it in with 1.60 would ground a character that can fly and veto
    -- nodes on an enum nobody has read. Unknown flavour -> nil -> retail
    -- behaviour, which matches nothing rather than guessing wrongly.
    local f = C.getFlavour()
    if not f or f == "retail" then
        C.built, C.active = true, false
        return false
    end

    local herbRows, nHerb = C.rows("herb_nodes", "HerbNodes")
    local oreRows, nOre = C.rows("mining_veins", "MiningNodes")
    if not herbRows and not oreRows then
        C.attempts = C.attempts + 1
        if C.attempts < 20 then return false end
        warnOnce("classic_lists_empty",
            "Classic flavour, but the herb_nodes/mining_veins lists are empty, so there are "
            .. "no node species to detect. The retail species tables are not a fallback here; "
            .. "they cannot match anything on this client.")
        C.built, C.active = true, false
        return false
    end

    for i = #HERB_NODES, 1, -1 do HERB_NODES[i] = nil end
    for i = #ORE_NODES, 1, -1 do ORE_NODES[i] = nil end
    for k in pairs(NODE_DEF_BY_KEY) do NODE_DEF_BY_KEY[k] = nil end
    for k in pairs(NODE_VARIANT_IDS) do NODE_VARIANT_IDS[k] = nil end
    C.ids = 0
    C.herbs = herbRows and C.build(herbRows, "herb_", "herb", HERB_NODES) or 0
    C.ores = oreRows and C.build(oreRows, "ore_", "ore", ORE_NODES) or 0
    C.spliceSettings()

    C.built, C.active = true, true
    AA.Log:Debug(LOG,
        "%s node tables installed: %d herb species (%d rows), "
        .. "%d ore species (%d rows), %d object ids. groundOnly=%s routeBlocked=%s",
        tostring(C.flavour), C.herbs, nHerb, C.ores, nOre, C.ids,
        tostring(C.noFlight()), tostring(C.routeBlocked()))
    return true
end

-- The vanilla-lineage builds. No flying mounts exist in any of them, and
-- [CBGATH-4.10] measured that none of them has a single usable gathering
-- coordinate either (0 of 241,051 retail positions land on a uiMap these
-- clients ship -- they use the classic id space, where Elwynn is 1429, not
-- retail's 37). `classic` (Mists 5.5.4) is in NEITHER set: it has flying and
-- 34,546 herb / 24,295 mine positions that were verified to resolve.
--
-- MEMOISED SEPARATELY FROM ensure(). noFlight/routeBlocked are asked by
-- gatherTick's master gate, which runs BEFORE anything on that path calls
-- ensure() -- so reading a `flavour` field that ensure() fills would answer
-- "retail" on the first tick and take the classic branches out from under
-- themselves. Measured as exactly that: routeBlocked() read false on a
-- classic_beta client immediately after a reload. The flavour is a property
-- of the CLIENT, not of whether the node tables have been built yet.
function AA._HerbMinerClassic.getFlavour()
    local C = AA._HerbMinerClassic
    if C.flavourDone then return C.flavour end
    local f
    pcall(function() f = AA.Flavour and AA.Flavour.Get and AA.Flavour:Get() end)
    if type(f) ~= "string" then return nil end   -- not resolvable yet: ask again
    C.flavour, C.flavourDone = f, true
    return f
end

function AA._HerbMinerClassic.noFlight()
    local f = AA._HerbMinerClassic.getFlavour()
    return f == "classic_beta" or f == "classic_era" or f == "anniversary"
end

-- ============================================================
-- WHAT "DEPLETED" ACTUALLY MEANS HERE -- MEASURED 2026-09-22 [CBGATH-4.12]
-- ============================================================
-- Captured live with a 5Hz sweep of every dword from 0x000 to 0x2E0 on a
-- GUID-LOCKED node (locked first, so this cannot be two objects being mistaken
-- for one -- a sweep over "the nearest node" once reported 68 changed offsets
-- that were only a different object becoming nearest).
--
-- On one Peacebloom, GUID ...0000322D5D:
--
--   t+0.0   baseline               0x094 = 0x8000   lootable = true
--   t+15.6  gather cast SUCCEEDS   0x094 = 0        lootable = false
--           LOOT WINDOW OPENS, and is closed 15s later WITHOUT looting
--   t+31.2  loot window closed ->  0x094 = 0x8000   lootable = true   (REARMED)
--   t+32.1  second gather cast on the SAME GUID
--   t+37.4  it succeeds            0x094 = 0        lootable = false
--           loot window opens, and THIS time the item is taken:
--           "You receive loot: [Peacebloom]x3"   <- the ONLY loot message
--   t+48.6  the object is freed and leaves the object manager
--
-- === THE CORRECTION THAT MATTERS =========================================
--
-- Two gather casts, ONE loot message. The node was not gathered twice. The
-- first cast opened a loot window that was closed without taking anything,
-- which returned the node to its armed state; the second cast re-opened it and
-- the herb was taken. HERBS ARE ONE USE, exactly as the owner reports -- and
-- he notes the in-game UI implies otherwise, so the client's own hint is not a
-- source. Counting CAST cycles instead of LOOT events is what made this look
-- like a multi-use node on the first reading; it is not.
--
-- So 0x094 bit 0x8000 is NOT a "uses remaining" flag. It means
-- "INTERACTABLE RIGHT NOW / no loot window open on me". It clears while the
-- window is open and returns when it closes, whether or not anything was
-- taken. `lootable` and `canLoot` track it exactly -- which also corrects
-- [CBGATH-4.9]'s "lootable is meaningless, true on 54 of 54": it is
-- meaningful, those samples merely contained no node mid-loot. A Sack of Oats
-- reads false at 6yd AND at 154yd, while every live node read true.
--
-- === THE DEPLETION SIGNAL IS DISAPPEARANCE ===============================
--
-- For a herb there is no partial state to detect. It is gatherable, and then
-- its memory is freed and it leaves the object manager -- measured on a
-- Bruiseweed (GUID ...0000322518) whose 147 readable fields did not change
-- once in 270 seconds and then all went to zero in a single tick, with
-- ObjectExists flipping true -> false. An object the manager no longer has is
-- never a candidate, so that case needs no code at all.
--
-- === ORE: MEASURED, AND THERE IS NO USE COUNTER TO READ ==================
--
-- One Copper Vein (GUID ...0000322E44) followed start to finish: mined (spell
-- 2575), loot taken, loot window closed, and then STILL STANDING AND STILL
-- ARMED a minute later -- a vein survives being mined, which is the thing that
-- breaks the retail model. It was mined again and then every field went to
-- zero in a single tick, entry id included, and it left the object manager.
--
-- Two negative results matter more than the positive one:
--   * Nothing changed on the object between cast start and cast success. The
--     only movement was the loot window.
--   * A once-mined vein compared against a fresh one had ZERO differing
--     small-integer fields (the only small ints in either were 0x110, 0x1F8
--     and 0x248, all equal). A "uses left" counter would read 4 vs 3. There
--     is none, so there is no point hunting further offsets for one.
--
-- The end condition is the same as the herb's: the object is freed. There is
-- no "depleted but still standing" state to detect.
--
-- === SO THE RULE IS REACTIVE, AND COUNTS NOTHING =========================
--
-- Nothing below tries to know how many uses a node has left. It asks only
-- "can this be gathered right now", which the object answers directly, and
-- "is it still there at all". That is correct for a one-use herb and for a
-- four-use vein alike, on any of these builds, without a table to drift and
-- without needing the ore measurement we do not have.
--
-- 0x094 IS THE OFFSET THE FILE ALREADY HAD -- OFFSET_DYNAMIC_FLAGS above. What
-- was wrong was the TEST: it looks for bit 0x10 (NOT_SELECTABLE) being SET,
-- and that bit is clear on everything here, node and chair alike, which is why
-- [CBGATH-4.11] recorded the check as inert. The live signal is bit 0x8000
-- being CLEARED. Both readings of that probe were right; only the conclusion
-- drawn from the first was wrong.
-- 0x8000 is written inline below rather than hoisted to a named local: this
-- chunk is AT PUC-Lua 5.1's 200-locals-per-function ceiling, and adding one
-- more made luac refuse the whole file ("main function has more than 200 local
-- variables"), which in the client means loadstring returns nil and the
-- gatherer silently does not exist. The check_lua51.py gate caught it.

-- true = interactable right now, false = a loot window is open on it (ours or
-- somebody else's), nil = could not tell. NIL IS A QUESTION: every caller must
-- fail toward attempting the gather, never toward skipping it.
-- NOT a "has uses left" test -- see the block above for why that distinction
-- cost a wrong reading once already.
function AA._HerbMinerClassic.gatherableNow(obj)
    local raw = readObjectFlags(obj, OFFSET_DYNAMIC_FLAGS)
    if type(raw) == "number" then
        local hit = safeBand(raw, 0x8000)   -- ARMED; see the note above
        if hit ~= nil then return hit ~= 0 end
    end
    -- Fallback: the engine's own flag, measured to track 0x094 exactly.
    if type(obj) == "table" then
        local v
        pcall(function()
            v = obj.lootable
            if v == nil then v = obj.canLoot end
        end)
        if v ~= nil then return v and true or false end
    end
    return nil
end

-- How long to suppress a spot after a SUCCESSFUL gather.
--
-- The retail default is GHOST_BL_TTL, 180s, and it encodes "a gathered node is
-- finished". On the vanilla lineage that is wrong for ORE: the owner reports a
-- vein takes 1-4 mines, so the object is still standing there with yield left
-- in it, and a 180s blacklist on the spot throws all of it away silently --
-- the bot would never look at that position again to find out.
--
-- 6s. Short enough that a vein comes straight back into play, long enough not
-- to spend the loot window hammering interact at an object that is mid-loot.
-- It is only a rate limiter: gatherableNow() and "is it still in the object
-- manager" are the real gates. For a one-use herb it is moot -- the object is
-- freed and gone before the timer matters.
--
-- Returns nil on retail, where 180s is right and nothing here should change.
function AA._HerbMinerClassic.regatherTTL()
    if AA._HerbMinerClassic.noFlight() then return 1.5 end
    return nil
end

-- ============================================================
-- STAY AT A VEIN UNTIL IT IS GONE (owner wishlist 2026-10-15: "bot approaches
-- node, mines, runs away and returns -- depletion check to be reviewed").
-- ============================================================
-- What the bot USED to do after a successful swing on a classic vein: end the
-- cycle and rely on a 1.5s "recent" + 1.5s ghost TTL (regatherTTL/
-- regatherRecentTTL) so the NEXT SCAN would pick the still-standing vein back
-- up. But the cycle ending hands control back to the idle tick, and during
-- those 1.5s the vein is invisible to every selector -- so the idle tick does
-- something else: with a recorded route, routeLineFollowTick walks on to the
-- next waypoint; with no route, the live scan commits to the next nearest
-- node. 1.5s later the vein is eligible again, it is now the nearest node,
-- and findOpportunisticNode / the moving-state re-divert sends the bot BACK.
-- Mine, run away, return -- once per remaining use of the vein.
--
-- The fix: the job does not end after a swing on a vein. It waits at the
-- vein (sub "vein_wait") and asks one question each tick -- is it still in
-- the object manager? -- and swings again while it is, leaving only when it
-- is gone, when it refuses a swing (spent, waiting to be freed), or after a
-- swing cap. Leaving books the spot for the full GHOST_BL_TTL, so a vein
-- that is somehow still standing after we leave is NOT re-approached in a
-- loop. Herbs are one use ([CBGATH-4.12]) and are excluded; so is soil.
--
-- All of it hangs off AA._HerbMinerClassic (this chunk is at the 200-local
-- ceiling). Times are seconds.
AA._HerbMinerClassic.VEIN = {
    settle = 1.0,       -- after a swing, before the next (loot window ~0.6s + measured 0.4s re-arm); was 1.5
    -- 5 -> 2.0 (owner 2026-11-07: "mining needs to be quicker", someone took the
    -- other two swings). Measured: 11 of 17 swing gaps were 8-9s against a 5s
    -- floor, because the flag often stays false between swings and the swing is
    -- accepted anyway. The flag is a delay, never a verdict, so wait only past settle.
    armWait = 1.2,      -- a vein still reading "not gatherable" is waited on this long, then tried anyway
    fastArm = 0.8,      -- armed AND readable this long after a swing: swing now, do not sit out the full settle
    unreadWait = 3,     -- an unreadable presence read is waited on this long, then the swing asks instead
    goneConfirm = 0.5,  -- "gone" must hold this long (one-tick read lag) before we believe it
    despawnWait = 2,    -- a vein that refused a swing is given this long to be freed before we leave it (was 8; a spent vein now reads gone within ~1s, so a refusal means another player has it)
    maxSwings = 6,      -- hard cap; a vein is 1-4 uses
}

-- Does a successful gather on this job keep us at the node? Classic lineage
-- only, never a herb (one use) or soil, never the retail lightfused path.
function AA._HerbMinerClassic.staysAtNode(job)
    if not (job and job.handle) then return false end
    local C = AA._HerbMinerClassic
    if not (C.noFlight and C.noFlight()) then return false end
    if job.variant == "lightfused" then return false end
    local kind = job.nodeDef and job.nodeDef.kind
    return kind ~= "herb" and kind ~= "soil"
end

-- Tri-state presence: true / false / nil (could not tell). NIL IS A QUESTION:
-- the gatherer's safeExists() folds an error into false, which here would
-- read as "depleted" and walk us off a live vein.
function AA._HerbMinerClassic.veinPresent(obj)
    if obj == nil then return nil end
    -- The native answers first. Measured live 2026-11-07: a vein's cached
    -- the engine `.exists` stayed true for 12-20s after the object was freed, while
    -- ObjectExists(ptr) flipped false ~1s after the last swing (and the entry
    -- id read 0). Reading the cached field first meant the "gone" exit never
    -- fired and the bot stood at a vanished vein until the despawn wait ran out.
    local ptr = objPtr(obj)
    if type(ObjectExists) == "function" and ptr ~= nil then
        local ok, r = pcall(ObjectExists, ptr)
        if ok and r == false then return false end
    end
    local v, id
    if type(obj) == "table" then pcall(function() v, id = obj.exists, obj.id end) end
    if v == false or id == 0 then return false end
    if type(ObjectExists) == "function" and ptr ~= nil then
        local ok, r = pcall(ObjectExists, ptr)
        if ok and r == true then return true end
    end
    if v == true then return true end
    return nil
end

-- THE DEPLETION DECISION. Pure (offline-tested: tools/test_gatherer_vein_depletion.lua).
--   s.present   true / false / nil   (veinPresent)
--   s.gatherable true / false / nil  (gatherableNow -- a DELAY only, never a verdict:
--                                    a vein reading false was mined for real loot)
--   s.since     seconds since the last swing ended (or since the refusal)
--   s.goneFor   seconds "present == false" has held (0 on the first such read)
--   s.swings    successful swings on this vein so far
--   s.refused   true once a swing after a successful one started no cast
-- Returns "gone" | "wait" | "again" | "leave".
function AA._HerbMinerClassic.veinDecision(s, V)
    V = V or AA._HerbMinerClassic.VEIN
    local since = s.since or 0
    if s.present == false then
        if (s.goneFor or 0) >= V.goneConfirm then return "gone" end
        return "wait"
    end
    if (s.swings or 0) >= V.maxSwings then return "leave" end
    if s.refused then
        -- Spent and lingering until the server frees it: give it time to go,
        -- then leave it (booked long, so it cannot pull us back).
        if since < V.despawnWait then return "wait" end
        return "leave"
    end
    if since < V.settle and not (s.gatherable == true and since >= V.fastArm) then return "wait" end
    if s.present == nil and since < V.unreadWait then return "wait" end
    if s.gatherable == false and since < V.armWait then return "wait" end
    return "again"
end

-- THE ONLY NODE IDS EVER SEEN IN THIS CLIENT.
--
-- The classic node lists are inherited VANILLA ids, and Classic Beta is WoW
-- Forever -- a redesign of vanilla -- so a node vanilla had may be absent,
-- moved or renumbered here. Entry ids cannot be sourced from client data on
-- any of these builds ([CBGATH-4.10]); they are server-side and reach the
-- client only when one spawns nearby. These four were measured in-world:
--
--   1731 Copper Vein   1618 Peacebloom   1617 Silverleaf   1622 Bruiseweed
--
-- FOUR OF FIFTY-FOUR. The ESP marks everything else "?id", because a user
-- looking at the overlay cannot otherwise tell a measured node from a guess,
-- and fifty of them are guesses. Add an id here only when it has actually been
-- seen in the world -- never because a list contains it.
AA._HerbMinerClassic.CONFIRMED_IDS = {
    [1731] = true, [1618] = true, [1617] = true, [1622] = true,
}

-- Route Mode needs coordinates. On the vanilla-lineage builds the BUILT-IN
-- routes have none (retail map-% data), so Auto and every builtin: route stay
-- hard-closed there -- a stale persisted route_select must not put the bot on
-- a retail-keyed line.
--
-- A route the owner RECORDED is different (owner, 2026-09-30: "i have recorded
-- a route for gatherer script, but gathererscript has no logic to follow a
-- route"). The Route Recorder writes `@coord world` points captured on this
-- very client, so they need no map projection and are valid here. Selecting
-- one opens the route gates; the follower then WALKS it (see
-- routeLineFollowTick) and diverts onto nodes along the way as on retail.
function AA._HerbMinerClassic.userRouteSelected()
    local C = AA._HerbMinerClassic
    local sel = C.S and C.S:Get("route_select")
    if type(sel) ~= "string" or sel:sub(1, 5) ~= "user:" then return false end
    local reg = AA.HerbMinerRouteRegistry
    local r = reg and reg:Get(sel)
    return (r and r.meta and r.meta.coord ~= "map" and type(r.points) == "table"
            and #r.points > 0) and true or false
end

function AA._HerbMinerClassic.routeBlocked()
    if not AA._HerbMinerClassic.noFlight() then return false end
    return not AA._HerbMinerClassic.userRouteSelected()
end

-- Subtype VETO (never a positive signal -- see the block header). Only a
-- subtype that was actually READ and is not the classic gathering-node subtype
-- rejects the candidate. Unreadable/absent -> true (do not reject).
-- 3 is written out rather than read from GATHERING_NODE_SUBTYPE.classic
-- because that local is declared FURTHER DOWN this file and so is not in this
-- closure's lexical scope. Same measured value, one source of truth in prose:
-- see the GATHERING_NODE_SUBTYPE block for the histogram it came from.
--
-- ONLY ON classic_beta. 3 was measured on build 69913 and nowhere else. On
-- classic_era / anniversary / classic the enum has not been read, and a veto
-- built on an unmeasured number would reject every node -- the same class of
-- mistake as the 0x094 depletion offset below. No measurement, no veto.
function AA._HerbMinerClassic.subtypePlausible(obj)
    if AA._HerbMinerClassic.getFlavour() ~= "classic_beta" then return true end
    if not AA._HerbMinerClassic.active then return true end
    if type(GameObjectType) ~= "function" then return true end
    local ptr = objPtr(obj)
    if ptr == nil then return true end
    local ok, sub = pcall(GameObjectType, ptr)
    if not ok or type(sub) ~= "number" then return true end
    return sub == 3
end

-- (The built-in per-zone route files in scripts/herb_miner_routes/ are
--  generated OFFLINE from the previously-inlined map-% data -- no in-game bake.
--  They carry `-- @coord map`; the follower converts them via mapPercentToWorld.
--  User-recorded routes are `-- @coord world` and used directly.)

-- ============================================================
-- Route registry: discovers built-in + pack + user route files. Consumed
-- by the Route Mode UI/logic (Tasks 4-6) to list/select/load named routes
-- instead of the inline AA.HerbminerRoutes table.
-- ============================================================
-- Built-in routes ship BESIDE this file, inside the script's own folder
-- (<script>/routes/*.lua -- not discovered as scripts of their own, see
-- docs/script-authoring.md section 3). The folder is EMPTY today: Gatherer is a
-- free engine and its routes are content, sold as packs.
--
-- PACK routes (2026-10-28): the seven Midnight routes that used to sit in
-- routes/ moved to the midnight-gathering-routes content pack. They are found
-- through AA.ContentPacks:List("gatherer"), which applies flavour and
-- entitlement, so a free user simply lists none -- and this file never names a
-- pack's path (tools/check_free_core.py). Each pack's *.lua files register with
-- source "pack" and key "pack:<slug>:<file>", and are treated exactly like the
-- built-ins (map name in the picker, eligible for Auto).
--
-- User recordings go OUTSIDE the script folder on purpose. Anything under
-- aa/scripts/gatherer/ is ours and a marketplace update is entitled to replace
-- it; a route the user recorded is theirs and must survive that.
local BUILTIN_DIR = SELF_DIR .. "/routes"
local USER_DIR    = AA.ROOT .. "user_routes"

local RouteRegistry = { _cache = {} }

-- keyPrefix defaults to `source`; a pack passes "pack:<slug>" so two packs
-- shipping the same filename cannot collide.
local function scanDir(dir, source, out, keyPrefix)
    -- AA.ListSource is the union of disk and delivered (aa/systems/
    -- source_index.lua); a raw ListFiles saw only the disk, so a route that
    -- arrived delivered was never listed. Same basename shape, "." / ".."
    -- skipped below. ListFiles is the fallback for a build without it -- it
    -- wants a GLOB, the bare dir returns nothing.
    local ok, files
    if AA.ListSource then
        ok, files = pcall(AA.ListSource, dir)
    else
        ok, files = pcall(ListFiles, dir .. "/*")
    end
    if not ok or type(files) ~= "table" then return end
    for _, fn in ipairs(files) do
        if type(fn) == "string" and fn:match("%.lua$") and fn ~= "." and fn ~= ".." then
            local path = dir .. "/" .. fn
            local r = AA.HerbMinerRouteFile.LoadFile(path)
            -- The user folder is SHARED with Fishing and Mount Farms since the
            -- Route Recorder (2026-09-15): list only routes that serve
            -- gathering (purpose gathering/general, or a legacy file with none).
            if r and source == "user" and AA.Routes and AA.Routes.Serves
                and not AA.Routes.Serves(r.meta, "gathering") then
                r = nil
            end
            if r then
                out[#out + 1] = { key = (keyPrefix or source) .. ":" .. fn, name = r.meta.name,
                                  map = r.meta.map, source = source, path = path,
                                  expansion = r.meta.expansion or "Other" }
            end
        end
    end
end

function RouteRegistry:Discover()
    self._list = {}
    self._cache = {}
    scanDir(BUILTIN_DIR, "builtin", self._list)
    local okP, packs = pcall(function()
        return AA.ContentPacks and AA.ContentPacks:List("gatherer") or {}
    end)
    if okP and type(packs) == "table" then
        for _, pack in ipairs(packs) do
            scanDir(pack.dir, "pack", self._list, "pack:" .. tostring(pack.slug))
        end
    end
    pcall(CreateDirectory, USER_DIR)
    scanDir(USER_DIR, "user", self._list)
    -- Shipped routes (built-in and pack, one group) first, then the user's.
    table.sort(self._list, function(a, b)
        local sa, sb = a.source == "user", b.source == "user"
        if sa ~= sb then return sb end
        return (a.name or "") < (b.name or "")
    end)
    return self._list
end

function RouteRegistry:List() if not self._list then self:Discover() end return self._list end

-- Exposed so the route_select dropdown (declared above RouteRegistry) and any
-- other UI can list/select routes without a forward-reference.
AA.HerbMinerRouteRegistry = RouteRegistry

function RouteRegistry:Get(key)
    if self._cache[key] then return self._cache[key] end
    for _, e in ipairs(self:List()) do
        if e.key == key then
            local r = AA.HerbMinerRouteFile.LoadFile(e.path)
            self._cache[key] = r
            return r
        end
    end
    -- A route_select saved before the Midnight routes moved into a pack still
    -- reads "builtin:route_<id>.lua". Resolve it to the pack route with the
    -- same filename, so an owner's saved pick keeps working once they own the
    -- pack (and quietly finds nothing when they do not).
    local legacy = type(key) == "string" and key:match("^builtin:(.+)$")
    if legacy then
        for _, e in ipairs(self:List()) do
            if e.source == "pack" and e.key:sub(-(#legacy + 1)) == ":" .. legacy then
                local r = AA.HerbMinerRouteFile.LoadFile(e.path)
                self._cache[key] = r
                return r
            end
        end
    end
    return nil
end

-- Shipped (built-in or pack) route for a given map id (for "Auto").
function RouteRegistry:ForMap(mapId)
    for _, e in ipairs(self:List()) do
        if e.source ~= "user" and e.map == mapId then return self:Get(e.key) end
    end
    return nil
end

-- Settings come from this script's OWN store (config/scripts/<Char>/
-- gatherer.json) first, falling back to the legacy "herbminer.*" profile keys.
-- `script` is assigned near the top of this file but `AA.GathererScript` is
-- read at call time anyway, matching the pattern used by every other script
-- store lookup (mplus-danger, delves, battlegrounds-pvp) for consistency.
local S = { _listeners = {} }
-- routeBlocked/userRouteSelected sit ABOVE this local, so they reach it here.
AA._HerbMinerClassic.S = S
function S:Get(key)
    local v
    pcall(function()
        local h = AA.GathererScript
        local s = h and h.Settings and h:Settings()
        if s then v = s:Get(key, nil) end
    end)
    if v == nil then v = AA.Config:Get(cfgKey(key)) end
    if v ~= nil then return v end
    for _, spec in ipairs(SETTINGS_SPECS) do
        if spec.key == key then return spec.default end
    end
    return nil
end
function S:Set(key, value)
    local wrote = false
    pcall(function()
        local h = AA.GathererScript
        local s = h and h.Settings and h:Settings()
        if s then s:Set(key, value) wrote = true end
    end)
    if not wrote then AA.Config:Set(cfgKey(key), value) end
    for _, fn in ipairs(self._listeners) do
        local ok, err = pcall(fn, key, value)
        if not ok then
            AA.Log:Error(LOG, "A settings change handler raised an error: %s", tostring(err))
        end
    end
end
function S:OnChange(fn)
    if type(fn) == "function" then table.insert(self._listeners, fn) end
end

-- ============================================================
-- Flight tuning settings -> AA.Flight config API. AA.Flight.config is a
-- persistent module table (not polled per tick), so plugin settings must be
-- explicitly PUSHED into it: once at load (so the flight engine picks up
-- whatever the user last set, even across a reload where AA.Flight.config
-- rebuilds from its own defaults) and again live via S:OnChange whenever the
-- user moves a slider/toggles a checkbox in the settings panel.
-- ============================================================
-- Numeric fields come through the text boxes as numbers, but tonumber() guards
-- any legacy string value persisted from the old sliders. The two booleans pass
-- their checkbox value straight through.
local FLIGHT_DISPATCH = {
    flight_cruise_altitude = function(v) if AA.Flight then AA.Flight:SetCruiseAltitude(tonumber(v)) end end,
    flight_vigor_reserve   = function(v) if AA.Flight then AA.Flight:SetVigorReserve(tonumber(v)) end end,
    flight_use_second_wind = function(v) if AA.Flight then AA.Flight:SetUseSecondWind(v) end end,
}

if AA.Flight then
    -- Hardcoded flight profile (no longer user-exposed): dive 45, climb 90,
    -- approach 35 yd/s, flare 10 yd, turn 90 deg/s. Pushed once at load; the
    -- four settings above stay user-adjustable via FLIGHT_DISPATCH below.
    pcall(function()
        AA.Flight:SetMaxDive(45)
        AA.Flight:SetMaxClimb(90)
        AA.Flight:SetApproachSpeed(35)
        AA.Flight:SetFlareAltitude(10)
        AA.Flight:SetTurnRate(90)
    end)
    for key, apply in pairs(FLIGHT_DISPATCH) do
        local v = S:Get(key)
        if v ~= nil then pcall(apply, v) end
    end
end

S:OnChange(function(key, value)
    local apply = FLIGHT_DISPATCH[key]
    if apply then pcall(apply, value) end
end)

-- Exported for the inline settings panel near the bottom of this file.
AA._HerbMinerSettings = S
AA._HerbMinerSettingsSpecs = SETTINGS_SPECS

-- ============================================================
-- NAME-based node detection. Every herb/ore has multiple VARIANTS (Lush,
-- Seam, Voidbound, Wild, Lightfused, Primal, Transplanted, Rich, ...), each
-- a DIFFERENT object id -- GetNodesByType(baseIds) only ever matched the
-- base id and missed almost every variant in the wild (the bot would fly to
-- a "Lush Argentleaf" / "Voidbound Refulgent Copper" / "Brilliant Silver
-- Seam", see nothing matching, and treat it as empty/ghost). Every variant's
-- ObjectName CONTAINS its base name though, so we match by NAME SUBSTRING
-- instead -- this is the actual detector used everywhere below (the
-- opportunistic detector, the arrival rescan, the live-scan pick, and ESP).
-- ============================================================

-- Transplanted plants (Midnight): a species-agnostic herb node type -- the
-- exact in-game name isn't confirmed yet, so "transplant" is a broad
-- catch-all substring that matches ANY node containing "transplant"/
-- "Transplanted", independent of whether it also shares a name with one of
-- the 5 known herb species above (e.g. a "Transplanted <something>" that
-- ISN'T Argentleaf/Azeroot/etc. would otherwise never match anything). No
-- known item id yet, so loot-confirm just succeeds on interact completion
-- instead of polling a specific item count (see nodeItemIds's empty-list
-- case / confirm_loot's "#job.itemIds == 0" branch -- already handles this).
local TRANSPLANT_DEF = { key = "transplant_plants", name = "Transplanted Plant" }

-- {def, lower} for every ENABLED herb/ore checkbox -- build once per scan,
-- reuse across every candidate object in that scan.
local function enabledBaseNames()
    -- Swap in the classic species tables the first time anything asks. This is
    -- the scan-side entry point (every detection pass calls this); the other
    -- two are matchNodeCandidate and HerbMinerPanel:Create. See [CBGATH-4.11].
    AA._HerbMinerClassic.ensure()

    -- MEMOISED, 0.25s. espTick is a nav DRAW HOOK and draw hooks run at FRAME
    -- RATE, so this ran 60-144 times a second: one S:Get per species -- 47 of
    -- them on classic, each a pcall into the settings store, an AA.Config read
    -- and possibly a linear scan of SETTINGS_SPECS for the default -- plus a
    -- table.sort with a comparator, rebuilt from scratch every frame and
    -- thrown away. It was the dominant cost of the whole ESP pass.
    --
    -- 0.25s is the staleness a checkbox tick can suffer before the overlay
    -- follows it, which nobody can perceive. The tree picker clears the cache
    -- outright on change (see pickerSpec.onChange) so a click is immediate
    -- anyway; the timer is only the safety net for any other writer.
    -- Cached on AA._HerbMinerClassic rather than in new file-locals: this
    -- chunk is AT PUC-Lua 5.1's 200-locals ceiling and one more breaks the
    -- whole file.
    local C = AA._HerbMinerClassic
    if C._bases and C._basesUntil and GetTime() < C._basesUntil then
        return C._bases
    end
    -- `~= false`, NOT a truthy test. MISSING MEANS ENABLED.
    --
    -- This is a regression I caused and then caught with a draw capture, so it
    -- is worth spelling out. S:Get falls back to the spec's own `default` by
    -- scanning SETTINGS_SPECS for a row whose key matches. The classic panel
    -- replaced 47 per-species checkbox rows with two tree pickers, so there is
    -- no longer a row keyed "herb_silverleaf" for that fallback to find --
    -- S:Get returns nil, a truthy test drops the species, and detection
    -- quietly shrank to only the species someone had explicitly ticked.
    -- Measured: enabledBaseNames returned 2 entries where it should return 47.
    --
    -- "Missing = enabled" is also exactly the convention the tree widget uses
    -- for its tick boxes (values[key] == nil reads as ticked), so this makes
    -- the detector agree with what the panel is showing. Retail is unchanged:
    -- every species there still has a checkbox spec with default = true, so
    -- S:Get never answers nil and `~= false` and truthy mean the same thing.
    local out = {}
    for _, n in ipairs(HERB_NODES) do
        if S:Get(n.key) ~= false then out[#out + 1] = { def = n, lower = n.name:lower() } end
    end
    for _, n in ipairs(ORE_NODES) do
        if S:Get(n.key) ~= false then out[#out + 1] = { def = n, lower = n.name:lower() } end
    end
    if S:Get(TRANSPLANT_DEF.key) then
        out[#out + 1] = { def = TRANSPLANT_DEF, lower = "transplant" }
    end
    -- LONGEST NAME FIRST, so matchNodeName's substring walk returns the MOST
    -- SPECIFIC species rather than whichever happened to be registered first.
    -- Classic's vein names nest: "Rich Thorium Vein" is a substring of "Ooze
    -- Covered Rich Thorium Vein", "Truesilver Deposit" of "Ooze Covered
    -- Truesilver Deposit", "Mithril Deposit" of "Ooze Covered Mithril
    -- Deposit". Unsorted, an Ooze-Covered vein could be credited to the plain
    -- species -- and gathered while its own checkbox was off. Retail is
    -- unaffected either way (its nested names share a species def anyway), so
    -- this is not gated on flavour.
    table.sort(out, function(a, b)
        if #a.lower ~= #b.lower then return #a.lower > #b.lower end
        return a.lower < b.lower  -- stable, deterministic tiebreak
    end)
    C._bases, C._basesUntil = out, GetTime() + 0.25
    return out
end

-- True if either master catch-all toggle is on - callers use this alongside
-- (or instead of) an empty enabledBaseNames() result to decide whether a
-- scan is worth running at all (see the "#bases == 0" early-outs below,
-- each now also checks this so turning off every species checkbox but
-- leaving All Herbs/All Ores on still scans).
local function catchAllEnabled()
    -- Catch-all removed (the old "All Herbs/All Ores" master toggles are gone):
    -- the per-species checkboxes are the control now. Hardcoded off so a stale
    -- persisted all_herbs/all_ores value can't silently re-enable it.
    return false
end

-- Does this raw ObjectName contain any ENABLED base name (case-insensitive
-- substring)? Returns the matched node def (item ids / display name / icon
-- source) or nil. `bases` = enabledBaseNames(), passed in so callers build
-- it once per scan instead of once per candidate.
-- Infused-variant name word -> its settings key. A node whose (lowercased)
-- name contains one of these words is REJECTED outright if that variant's
-- toggle is OFF -- even if it also contains an enabled base herb/ore name.
-- Non-infused variants (base, Lush, Seam, Rich, Transplanted, ...) aren't in
-- this table so they're unaffected -- always allowed as long as their
-- herb/ore type checkbox is enabled.
local VARIANT_SETTING = {
    voidbound = "enable_voidbound",
    wild = "enable_wild",
    lightfused = "enable_lightfused",
    primal = "enable_primal",
}

local function matchNodeName(name, bases)
    if not name or not bases or #bases == 0 then return nil end
    local ok, lower = pcall(string.lower, name)
    if not ok then return nil end

    -- Variant gate first: any disabled-infused-variant word anywhere in the
    -- name disqualifies it, regardless of base-name match.
    --
    -- SKIPPED ENTIRELY ON CLASSIC. The infused variants are a Midnight
    -- mechanic; 1.60 has none of them, their checkboxes are spliced out of the
    -- settings (so S:Get answers nil = "disabled" for all four), and the words
    -- collide with real vanilla species names. "Wild Steelbloom" (herb 1623)
    -- contains "wild", and enable_wild's default is FALSE -- so with this loop
    -- live, a Wild Steelbloom could never be matched by name on a client where
    -- Wild Steelbloom is an ordinary herb.
    if not AA._HerbMinerClassic.active then
        for word, settingKey in pairs(VARIANT_SETTING) do
            if not S:Get(settingKey) then
                local okFind, found = pcall(string.find, lower, word, 1, true)
                if okFind and found then return nil end
            end
        end
    end

    for _, b in ipairs(bases) do
        local okFind, found = pcall(string.find, lower, b.lower, 1, true)
        if okFind and found then return b.def end
    end
    return nil
end

-- ============================================================
-- ID-FIRST matcher -- looks a candidate's ObjectId up in NODE_VARIANT_IDS
-- (exact, immune to a name-read miss). Only reached when the id IS in that
-- table; matchNodeCandidate below falls back to matchNodeName (NAME
-- SUBSTRING, exactly as before this table existed) for anything not in it.
-- Applies the SAME toggle semantics matchNodeName already enforces: the
-- species checkbox must be on, an infused-variant id additionally needs its
-- VARIANT_SETTING toggle on, and a transplant/transplant_lush id needs
-- transplant_plants on. base/lush/rich/seam ids have no extra gate beyond
-- the species checkbox. Returns the SAME def shape matchNodeName returns
-- (the species' HERB_NODES/ORE_NODES entry) or nil.
-- ============================================================
local function idNodeMatch(id)
    local v = id and NODE_VARIANT_IDS[id]
    if not v then return nil end
    local def = NODE_DEF_BY_KEY[v.species]
    if not def then return nil end
    -- `== false`, not `not ...`: an unset species key reads nil on classic
    -- because the tree picker replaced the per-species checkbox specs S:Get
    -- took its defaults from. Missing means enabled -- see enabledBaseNames.
    if S:Get(v.species) == false then return nil end
    local variantSetting = VARIANT_SETTING[v.variant]
    if variantSetting and not S:Get(variantSetting) then return nil end
    if (v.variant == "transplant" or v.variant == "transplant_lush") and not S:Get(TRANSPLANT_DEF.key) then
        return nil
    end
    return def
end

-- ============================================================
-- Type/lootable CATCH-ALL - identifies ANY gathering-node GameObject
-- regardless of name/species, so a herb/ore that isn't in NODE_VARIANT_IDS
-- and whose name doesn't match an enabled base (a brand-new variant, a
-- localization difference, a name-read that failed under ForceTaint_Strong,
-- ...) still gets found. Every native read pcall-guarded and type-checked -
-- a missing global or a failed read degrades to "not a catch-all node",
-- never a crash.
--   GetObjectType(obj) == 8   -- GObjectType.GameObject (defensive; entries
--                                from AA.ObjectManager.gameobjects already
--                                come from a GAME_OBJECT-only query, so this
--                                should always be true, but never assume)
--   GameObjectType(obj) == 50 -- GAMEOBJECT_TYPE_GATHERING_NODE (the actual
--                                herb/ore/gathering subtype, distinct from
--                                GetObjectType)
--   ObjectLootable(obj)       -- harvestable RIGHT NOW (not already
--                                depleted/looted)
-- ============================================================
-- THE SUBTYPE IS NOT THE SAME NUMBER ON EVERY FLAVOUR.
--
-- 50 (GAMEOBJECT_TYPE_GATHERING_NODE) is a MODERN type. On Classic the enum is
-- the vanilla one and gathering nodes are plain CHESTs. MEASURED live on
-- Classic Beta 1.60.1.69913, in Goldshire, with real nodes streamed in:
--
--     Copper Vein  id=1731  d=181.0  GameObjectType = 3
--     Peacebloom   id=1618  d=108.6  GameObjectType = 3
--     ...and type 50 appears NOWHERE in the bucket (54 objects sampled).
--
-- The rest of the histogram matches the vanilla enum exactly and is worth
-- recording, because it is how the values above were confirmed rather than
-- guessed: 7 = CHAIR (26 Wooden Chairs), 8 = SPELL_FOCUS (Anvil, Forge),
-- 17 = FISHINGNODE (the Fishing Bobber, id 35591), 19 = MAILBOX.
--
-- *** TYPE 3 IS SHARED WITH ORDINARY CONTAINERS. *** Also measured as type 3
-- in the same sample: Storage Chest (1560), Water Barrel (3658), Fishing Net
-- (694772). So on Classic the subtype ALONE is not sufficient identification --
-- it must be paired with a discriminator (the node lists, NODE_VARIANT_IDS, or
-- classifyCatchAllKind's name sniff) or the bot would try to harvest barrels.
-- On retail, 50 is specific to gathering nodes and needs no such pairing.
--
-- One local, not two, deliberately: this file sits at PUC-Lua 5.1's
-- 200-locals-per-chunk ceiling (see the 12yd note above).
local GATHERING_NODE_SUBTYPE = { retail = 50, classic = 3 }

-- POINTER, not the engine table (measured: GameObjectType(tbl)=nil,
-- GameObjectType(ptr)=22 on the same handle). And `GetObjectType` reads nil
-- here (retail 2026-10-31: it is Nn only, not missing; classic unmeasured), so the old hard `if type(GetObjectType) ~=
-- "function" then return nil end` guard made this function return nil for
-- EVERY object -- the catch-all could never have identified a single node.
-- The GetObjectType==8 check is now a filter when the native is present and
-- skipped when it is not, rather than a gate that fails everything closed.
local function safeGatheringNodeSubtype(obj)
    local ptr = objPtr(obj)
    if ptr == nil then return nil end
    if type(GetObjectType) == "function" then
        local ok, t = pcall(GetObjectType, ptr)
        if ok and type(t) == "number" and t ~= 8 then return nil end
    end
    if type(GameObjectType) ~= "function" then return nil end
    local ok2, sub = pcall(GameObjectType, ptr)
    if not ok2 or type(sub) ~= "number" then return nil end
    return sub
end

-- DETECTION-time check ONLY (type + subtype). Deliberately does NOT check
-- ObjectLootable here anymore -- a node that isn't flagged lootable RIGHT
-- NOW (freshly seen at range, another player mid-gathering it, a brief
-- re-populate flicker, etc) was being silently dropped from detection
-- entirely, which is exactly why nodes clearly visible on the minimap never
-- got picked up: "if it's a gather node the ObjectManager knows about, the
-- bot must see it and go for it." The lootable state is now only checked at
-- HARVEST time, right before the actual interact -- see
-- nodeCurrentlyLootable() below, used in gatherStepTickInner's "interact"
-- sub-state.
-- Resolved PER CALL rather than once at load: this file is a script and may be
-- required before AA.Flavour exists, and a wrong answer cached at load time
-- would be wrong for the whole session with nothing to show why.
--
-- An UNRECOGNISED flavour falls back to retail's 50. That is the conservative
-- direction: 50 is specific to gathering nodes, so a wrong guess detects
-- nothing, whereas falling back to 3 on a client whose enum we have not
-- measured could have the bot interacting with every barrel and chest in range.
local function isCatchAllGatheringNode(obj)
    local sub = safeGatheringNodeSubtype(obj)
    if type(sub) ~= "number" then return false end
    local classic = false
    pcall(function()
        local f = AA.Flavour and AA.Flavour.Get and AA.Flavour:Get()
        classic = (type(f) == "string" and f ~= "retail")
    end)
    return sub == (classic and GATHERING_NODE_SUBTYPE.classic
                           or GATHERING_NODE_SUBTYPE.retail)
end

-- HARVEST-time lootable check. Only a CLEAR, definitively-false read counts
-- as "not lootable right now" -- nil/secret/error/missing-API fails TOWARD
-- attempting the interact anyway (fail-toward-gather, same philosophy as
-- avoidCavesBlocks' indoor read above). Used right before ObjectInteract
-- fires, so a node that turned out to already be depleted (ghost, still
-- lingering in ObjectManager) is caught fast instead of burning interact
-- attempts against it.
-- MEASURED 2026-08-04: ObjectLootable returns nil for every object on this
-- build -- table OR pointer, near OR far -- so on its own this always said
-- "lootable" and never gated anything. It is kept (a build that starts
-- answering gets the check back for free) but the REAL harvest-time gate is
-- now the descriptor bit via isNodeDepleted, which was measured flipping
-- exactly when a node is taken. Pointer, not table, for the same reason as
-- every other native here.
-- NOTE 2026-10-31: on retail 12.1.5.70575 ObjectLootable is Nn only, so a bare
-- read in this file is nil whatever the native would answer, and that may be
-- what the measurement above saw. Host.ObjectLootable is unmeasured on any
-- flavour, so "returns nil for every object" is not proven of the native.
local function nodeCurrentlyLootable(obj)
    -- CLASSIC lineage: this is where the 0x094 bit belongs, and the ONLY place
    -- it belongs. isNodeDepleted no longer consults it (see the evidence block
    -- there): answering "depleted" from a transient loot-window flag cost a 60s
    -- position blacklist, whereas being wrong HERE costs one tick -- we simply
    -- do not fire this interact and try again on the next pass.
    --
    -- A cleared bit means somebody has a loot window open on this node right
    -- now. Firing ObjectInteract into that does nothing useful, so skipping the
    -- instant is right; writing the node off is not. nil (unreadable) still
    -- fails TOWARD attempting the gather -- a nil is a question, never a no.
    -- CLASSIC lineage: NEVER gate on the 0x094 / lootable flag. Not here, not
    -- anywhere. Two independent live observations kill it as a gatherability
    -- signal, and they point the same way:
    --   * a Copper Vein reading 0x094 = 0 / lootable = false / canLoot = false
    --     was mined for real loot ([Copper Ore] + [Rough Stone]);
    --   * a vein in that same state shows the MINING CURSOR on mouseover --
    --     the client's own UI says it is gatherable while the flag says it is
    --     not (owner, 2026-09-22).
    -- So a cleared bit carries no information about whether we can gather:
    -- it tracks a loot window somewhere, and the node stays usable through it.
    -- Gating on it here refuses live veins, which is the original bug wearing
    -- a different hat.
    --
    -- The only honest gates on this lineage are "is it still in the object
    -- manager" and "did the interact/cast actually work" -- the latter already
    -- has a home in the strike ladder (nodeFailure / NODE_RETRY_BUDGET), which
    -- needs no flag to work. So: always attempt.
    if AA._HerbMinerClassic and AA._HerbMinerClassic.noFlight
       and AA._HerbMinerClassic.noFlight() then
        return true
    end
    if type(ObjectLootable) ~= "function" then return true end
    local ok, lootable = pcall(ObjectLootable, objPtr(obj))
    if not ok then return true end
    if lootable == false then return false end
    return true
end

-- GameObjectType()==50 alone can't tell HERB from ORE (Midnight's gathering-
-- node subtype is shared by both), so this is a best-effort NAME-word sniff
-- used ONLY to pick which master toggle governs an unrecognized node and to
-- color/label it for ESP - it never gates whether the node is detected at
-- all. An unclassifiable name (unreadable, or matches neither word list)
-- still passes the catch-all as long as at least one of All Herbs/All Ores
-- is on: better to over-detect a genuinely new gathering node than silently
-- drop it, same "fix the miss" intent as the rest of this pass.
local CATCHALL_ORE_WORDS = {
    "ore", "vein", "seam", "deposit", "lode", "copper", "tin", "silver",
    "iron", "gold", "mithril", "thorium",
}
local CATCHALL_HERB_WORDS = {
    "herb", "bloom", "flower", "weed", "root", "leaf", "bud", "lily",
    "thorn", "lotus", "fern", "moss", "plant",
}

local function classifyCatchAllKind(name)
    if not name then return nil end
    local ok, lower = pcall(string.lower, name)
    if not ok then return nil end
    for _, w in ipairs(CATCHALL_ORE_WORDS) do
        local okFind, found = pcall(string.find, lower, w, 1, true)
        if okFind and found then return "ore" end
    end
    for _, w in ipairs(CATCHALL_HERB_WORDS) do
        local okFind, found = pcall(string.find, lower, w, 1, true)
        if okFind and found then return "herb" end
    end
    return nil
end

-- Generic defs for a catch-all match - same shape enabledBaseNames()/
-- matchNodeName return (display name + optional item ids). No known item
-- id for an unrecognized node, so nodeItemIds() falls through to its
-- empty-list case exactly like TRANSPLANT_DEF already does (confirm_loot
-- just succeeds on interact completion instead of polling an item count).
-- CATCHALL_ORE_DEF carries an explicit `kind = "ore"` (also a deliberately
-- empty `.items` table, kept for nodeItemIds() shape parity) so espTick's
-- ESP_COLORS[kind] lookup still colors it as ore.
local CATCHALL_HERB_DEF = { key = "__catchall_herb", name = "Herb Node", kind = "herb" }
local CATCHALL_ORE_DEF  = { key = "__catchall_ore",  name = "Ore Node", items = {}, kind = "ore" }

-- Returns a node def if `obj` qualifies as a catch-all gathering node under
-- the current All Herbs/All Ores master toggles, else nil. `name` = the
-- caller's already-resolved safeName() result (reused, not re-read).
local function catchAllNodeMatch(obj, name)
    -- Catch-all removed -> never matches; per-species detection is the control.
    -- (Hardcoded false, not S:Get, so a stale persisted value can't re-enable it.)
    local allHerbs = false
    local allOres = false
    if not allHerbs and not allOres then return nil end
    if not isCatchAllGatheringNode(obj) then return nil end
    local kind = classifyCatchAllKind(name)
    if kind == "ore" then
        return allOres and CATCHALL_ORE_DEF or nil
    elseif kind == "herb" then
        return allHerbs and CATCHALL_HERB_DEF or nil
    end
    -- Unclassifiable - accept under whichever master toggle is on (the
    -- choice of def here only affects the ESP icon/color/label).
    if allHerbs then return CATCHALL_HERB_DEF end
    if allOres then return CATCHALL_ORE_DEF end
    return nil
end

-- Every detection call site routes through this: the type/lootable
-- CATCH-ALL first (if its master toggle is on - see catchAllNodeMatch),
-- then id-first via NODE_VARIANT_IDS/idNodeMatch when the object's id is
-- known, else the existing name-substring matchNodeName fallback (`bases` =
-- the caller's enabledBaseNames() result, same as before). `obj` is the
-- live object handle (for safeId); `name` is the caller's already-resolved
-- safeName() result, reused here rather than re-read.
local function matchNodeCandidate(obj, name, bases)
    AA._HerbMinerClassic.ensure()
    local cm = catchAllNodeMatch(obj, name)
    if cm then return cm end
    local id = safeId(obj)
    local def
    if id and NODE_VARIANT_IDS[id] then
        def = idNodeMatch(id)
    else
        def = matchNodeName(name, bases)
    end
    -- SUBTYPE VETO, LAST AND ONLY AS A VETO (classic). Identification above is
    -- entry-id-first / name-second against the per-flavour lists; this only
    -- throws out something that matched but whose GameObjectType was READ and
    -- is not 3. On this client 3 is CHEST and is shared with Water Barrel
    -- (3658), Storage Chest (1560), Fishing Net (694772) and Clara's Fresh
    -- Apples (142076) -- which is exactly why the subtype can never be the
    -- thing that says "node", only the thing that says "definitely not".
    -- An unreadable subtype does NOT veto: a nil is a question, not an answer.
    if def and not AA._HerbMinerClassic.subtypePlausible(obj) then return nil end
    return def
end

-- DIAGNOSTICS HOOK. The live detector, reachable from the agent bridge, so a
-- session can ask the running client "would this object be detected, and as
-- what?" instead of re-deriving the answer by reading this file. Nothing in
-- the script calls it. It runs the REAL path -- enabledBaseNames() included --
-- so it cannot drift from what detection actually does, which is the only
-- reason it is worth having.
function AA._HerbMinerClassic.matchProbe(obj)
    local def = matchNodeCandidate(obj, safeName(obj), enabledBaseNames())
    if not def then return nil end
    return def.key, def.name, def.kind
end

-- ============================================================
-- Horizontal + vertical scan gate (split geometry). A plain 3D-
-- distance sphere shrinks its USABLE horizontal reach as altitude rises
-- (sqrt(range^2 - alt^2)) - cruising high above the ground used to only see
-- nodes almost straight below. Split the gate into a HORIZONTAL distance
-- (the scan_range setting) plus a vertical tolerance: generous DOWNWARD
-- while airborne (vertical_scan_below, default 280yd - zones with huge
-- vertical relief, e.g. Voidstorm-style pits several hundred yards deep,
-- otherwise gate out nodes the top-down minimap has no vertical limit on -
-- a node under the flight path should be visible across the WHOLE
-- horizontal band, not a narrow cone), tight while grounded
-- (GROUND_VERTICAL_TOLERANCE, ~35yd,
-- close to a plain 3D sphere since horizontal and 3D distance are basically
-- the same number down there anyway). All arithmetic pcall-guarded per
-- ForceTaint_Strong.
--
-- Because AA.ObjectManager.gameobjects is sorted by 3D distance, a caller
-- can no longer `break` on the first entry whose 3D distance exceeds range
-- (a node straight below a high flyer can look "far" in 3D yet still pass
-- this horizontal+vertical gate) - every call site below now iterates the
-- whole list instead, capped at SCAN_LOOP_CAP entries as a safety valve.
-- ============================================================
local GROUND_VERTICAL_TOLERANCE = 35 -- yd, vertical tolerance while NOT airborne
local SCAN_LOOP_CAP = 400            -- safety valve for a pathologically large nearby-object count

-- Player position via AA.ObjectManager, pcall-guarded (mirrors the read
-- already inline in resolveGroundZ/espTick below, hoisted here so every scan
-- call site shares one implementation).
local function safePlayerPos()
    if not HAVE_OM or not AA.ObjectManager.GetPlayerPosition then return nil end
    local px, py, pz
    local ok = pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    if ok and px then return px, py, pz end
    return nil
end

-- ============================================================
-- ZONE LEASH -- do not divert to a node in a DIFFERENT zone.
--
-- OWNER DIRECTIVE 2026-08-04: "the gatherer has ended up in a different zone,
-- we dont really want this?", then, on watching it path around an obstacle to
-- reach a node: "its just found a node across a wall and went for it, fair
-- play... but we dont want it doing that across maps". Observed: Eversong Woods
-- -> Zul'Aman.
--
-- So the divert itself is wanted. What is not wanted is the ZONE change.
--
-- === WHY IT DRIFTED =====================================================
--
-- No single hop was wrong. The live scan caps a divert at 200yd horizontal, and
-- every one of those is a reasonable move. But each gather ENDS 200yd from where
-- it started, so the hops compound: an hour of legal 200yd steps walks the
-- character out of the zone and keeps going. Nothing anywhere asked which zone a
-- candidate was in.
--
-- Measured live before writing this, standing in Atal'Aman (map 2536): of 9
-- streamed gameobjects, 7 were inside the zone and 2 were OUTSIDE it -- object
-- streaming is radius-based, not zone-based, so near a border the scan is simply
-- handed the neighbouring zone's nodes and had no reason to refuse them.
--
-- === HOW A ZONE IS BOUNDED ==============================================
--
-- NOT by a bounding box. The first cut of this used one and it would not have
-- fixed anything -- measured before shipping: standing in Eversong Woods, that
-- zone's own world rect is x[3888..10165] y[-9271..144], the whole Quel'Thalas
-- landmass, and Zul'Aman, Atal'Aman and Silvermoon all sit INSIDE it. A rect
-- test would have allowed the exact crossing this is meant to stop. Live count
-- at the time of writing: of 36 streamed gameobjects, 13 were in Silvermoon City
-- (map 2393) rather than Eversong (2395), and a rect leash passes all 13.
--
-- So the real zone shape is used instead, via C_Map.GetMapInfoAtPosition(map,
-- nx, ny), which answers "which map is actually at this point" and respects the
-- irregular border -- it returns nil for a point inside the rect but outside the
-- zone.
--
-- That call needs NORMALISED MAP coordinates and we have WORLD coordinates.
-- There is no world->map API (C_Map.GetWorldPosFromMapPos exists; the inverse
-- does not), so the transform is derived and inverted here. It is affine, so
-- three corners give it: (0,0), (1,0) and (0,1).
--
-- DO NOT "simplify" this into two per-axis divisions. WoW's map and world axes
-- are SWAPPED, measured on this build: map-x moves world Y only
-- (A = (0, -9414.6)) and map-y moves world X only (B = (-6277.1, 0)). A
-- naive (wx - x0) / (x1 - x0) silently computes the wrong axis. The 2x2 solve
-- below makes no assumption about orientation and round-trips the player's own
-- position to 0.0000 error against C_Map.GetPlayerMapPosition -- which is the
-- self-test that caught the axis swap in the first place.
--
-- Sub-maps of the current zone are ALLOWED (Silvermoon City is a child of
-- Eversong Woods; a node there is still "in this zone" as far as the map is
-- concerned). Only a genuinely different zone is refused.
--
-- === IT FAILS OPEN ======================================================
--
-- Every failure to determine the box returns true. If the map API is briefly
-- unreadable -- and on this build "nil" means "not visible from here", never
-- "gone" -- the gatherer must keep gathering rather than refuse every node in
-- the world. A leash that silently stops all work when it cannot see is worse
-- than no leash.
-- ============================================================
-- ONE file-scope local on purpose. This chunk is at PUC-Lua 5.1's hard ceiling
-- of 200 locals in a main function -- the first cut of this block used four
-- (margin, cache, two functions) and would not compile. Everything therefore
-- hangs off a single table.
local ZoneLeash = {
    map = nil,   -- map id the cached transform belongs to
    t   = nil,   -- {ox,oy,ax,ay,bx,by,det}; nil = unusable here, leash open
    ok  = nil,   -- mapId -> true for maps accepted as "this zone" (self + children)
}

-- Solve the affine map->world transform for the CURRENT map and cache it.
-- Recomputed only when the player's map changes.
function ZoneLeash:Transform()
    if not HAVE_MAP then return nil end
    local map
    pcall(function() map = C_Map.GetBestMapForUnit("player") end)
    if not map then return nil end
    if self.map == map then return self.t end

    local t
    pcall(function()
        local function wp(px, py)
            local _, v = C_Map.GetWorldPosFromMapPos(map, CreateVector2D(px, py))
            return v
        end
        local v00, v10, v01 = wp(0, 0), wp(1, 0), wp(0, 1)
        if not (v00 and v10 and v01) then return end
        local ax, ay = v10.x - v00.x, v10.y - v00.y
        local bx, by = v01.x - v00.x, v01.y - v00.y
        local det = ax * by - ay * bx
        -- A zero determinant means the corners are degenerate and the transform
        -- cannot be inverted. Leave t nil so the leash fails OPEN rather than
        -- dividing by zero or refusing every node on the continent.
        if det == 0 then return end
        t = { ox = v00.x, oy = v00.y, ax = ax, ay = ay, bx = bx, by = by, det = det }
    end)

    -- Which maps count as "still in this zone": the map itself plus its direct
    -- children (Silvermoon City is a child of Eversong Woods).
    local ok = { [map] = true }
    pcall(function()
        for _, k in ipairs(C_Map.GetMapChildrenInfo(map) or {}) do
            if k.mapID then ok[k.mapID] = true end
        end
    end)

    self.map, self.t, self.ok = map, t, ok
    AA.Log:Debug(LOG, "Zone leash: map %s, transform %s, %d accepted sub-map(s).",
        tostring(map), t and "ready" or "unavailable (leash open here)", #(C_Map.GetMapChildrenInfo(map) or {}))
    return t
end

function ZoneLeash:Allows(wx, wy)
    if type(wx) ~= "number" or type(wy) ~= "number" then return true end
    local t = self:Transform()
    if not t then return true end                          -- unknown: fail open

    -- Invert the 2x2: solve [A B] * [nx ny]' = (w - origin).
    local dx, dy = wx - t.ox, wy - t.oy
    local nx = (dx * t.by - dy * t.bx) / t.det
    local ny = (t.ax * dy - t.ay * dx) / t.det

    -- Outside the unit square is outside the map outright -- skip the API call.
    if nx < 0 or nx > 1 or ny < 0 or ny > 1 then return false end

    local answered, info = false, nil
    pcall(function()
        info = C_Map.GetMapInfoAtPosition(self.map, nx, ny)
        answered = true
    end)
    -- Threw: we could not see, so do not block on ignorance.
    if not answered then return true end
    -- Answered nil: a real "no map here" -- inside the rect, outside the zone.
    if not info or not info.mapID then return false end
    return self.ok and self.ok[info.mapID] and true or false
end

-- Exposed for diagnosis, the same way AA._HerbMinerSettingsSpecs is below: this
-- is a file-local in a 6000-line chunk and there is otherwise no way to ask it a
-- question from tools/agent.ps1. Assignment, not a new local -- this chunk is at
-- PUC-Lua 5.1's 200-local ceiling.
AA._HerbMinerZoneLeash = ZoneLeash

-- Does node (nx,ny,nz) pass the split horizontal+vertical gate relative to
-- player (px,py,pz)? `range` = horizontal cap (scan_range or a fixed
-- constant like GATHER_DETECT_RADIUS); `vertBelow` = how far below the
-- player to accept while airborne (nil falls back to 120); `flying` =
-- isAirborne() result, passed in so a caller checks it once per scan
-- instead of once per candidate.
--
-- The zone leash lives HERE rather than at each commit site because all four
-- scan call sites (arrival re-scan, opportunistic detector, live scan, treasure
-- scan) funnel through this one gate -- adding it per-caller is how one of them
-- gets missed.
local function passesScanGate(px, py, pz, nx, ny, nz, range, vertBelow, flying)
    if not (px and py and nx and ny and range) then return false end
    if not ZoneLeash:Allows(nx, ny) then return false end
    local ok, result = pcall(function()
        local dx, dy = nx - px, ny - py
        local horiz = math.sqrt(dx * dx + dy * dy)
        if horiz > range then return false end
        if not pz or not nz then return true end -- no altitude to judge - horizontal already passed
        local vdelta = pz - nz -- positive: node is BELOW the player
        if flying then
            local below = vertBelow or 120
            if vdelta > below then return false end        -- too far below
            if vdelta < -GROUND_VERTICAL_TOLERANCE then return false end -- too far above
            return true
        end
        local absV = vdelta
        if absV < 0 then absV = -absV end
        return absV <= GROUND_VERTICAL_TOLERANCE
    end)
    if not ok then return false end
    return result and true or false
end

-- ============================================================
-- Map% -> world conversion (mirrors questing.lua's ResolveStepPos pattern):
-- C_Map.GetWorldPosFromMapPos for XY, then a tall TraceLine to find the
-- ground Z (the map API has no Z of its own).
-- ============================================================
local function resolveGroundZ(wx, wy)
    local refZ = 0
    pcall(function()
        if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
            local _, _, pz = AA.ObjectManager:GetPlayerPosition()
            if pz then refZ = pz end
        end
    end)
    local gz
    pcall(function()
        local ok, _, _, hz = pcall(AA.Host.Unlock, TraceLine, wx, wy, refZ + 300, wx, wy, refZ - 300, 0x111)
        if ok and hz then gz = hz end
    end)
    return gz or refZ
end

local function mapPercentToWorld(uiMap, xPct, yPct)
    if not HAVE_MAP then return nil end
    local wx, wy
    local ok = pcall(function()
        local v2d = CreateVector2D(xPct / 100.0, yPct / 100.0)
        local _, wp = C_Map.GetWorldPosFromMapPos(uiMap, v2d)
        if wp then wx = wp.x; wy = wp.y end
    end)
    if not ok or wx == nil then return nil end
    return wx, wy, resolveGroundZ(wx, wy)
end

-- Forward declaration: Route Mode's cache table (defined further below) is
-- referenced from startGatherApproach (defined further up, in the Gather
-- section) so an opportunistic divert can invalidate the line-follower's
-- "already issued" marker. Lua locals aren't hoisted, so this must be
-- declared here and merely ASSIGNED (no "local") where Route Mode itself is
-- defined below.
local RouteMode

-- ============================================================
-- Gathering -- watcher-driven, ~10Hz. Only issues MoveTo with owner=
-- "interaction" so it never fights the main bot's own travel/combat.
--
-- ONE state machine drives EVERY actual gather (live-scan AND Route Mode's
-- opportunistic divert onto a real node):
--   idle -> moving -> gathering -> cooldown -> idle
-- Route Mode's LINE-FOLLOWING (further below) is deliberately NOT part of
-- this machine -- it's a continuous "keep flying the path" background loop
-- that only runs while Gather.state == "idle" and no real node is in range.
-- The moment a real node is detected we divert into this machine; once the
-- divert finishes we fall back to "idle" and the line resumes on its own
-- from wherever it was (its index is never touched by a divert).
-- ============================================================
local Gather = {
    -- === TUNABLES THAT LIVE ON THE TABLE, NOT AS FILE LOCALS =============
    --
    -- This file sits at PUC-Lua 5.1's 200-local main-chunk ceiling: one more
    -- file-scope `local` fails the BUILD, not a test ("main function has more
    -- than 200 local variables"). Both of these were written as locals first
    -- and had to be moved here.
    --
    -- Defined rather than left to an `or` fallback at the call site.
    -- LANDED_SHORT_HANDOFF was read as `Gather.LANDED_SHORT_HANDOFF or 25`
    -- and never assigned anywhere, so the named constant did not exist and
    -- the literal 25 at the call site was the real value -- which is exactly
    -- the sort of thing that reads as configured and is not.
    LANDED_SHORT_HANDOFF = 25,  -- yd: hand a landing gap this size to walk-to-interact
    -- Radius around the hold's ANCHOR that still counts as standing still.
    -- Bigger than the old per-tick epsilon because it has to swallow a yard of
    -- position jitter without ever swallowing a real step.
    GROUND_HOLD_ANCHOR_EPS = 3.0,
    DISMOUNT_MAX_DROP = 20,     -- yd above a node at which dismounting to land is sane, not a fall

    state = "idle",    -- idle | moving | gathering | cooldown
    targetKey = nil,   -- identity of the current move target (the live handle's tostring key)
    targetPos = nil,   -- {x,y,z} of the node/spot we're currently approaching/gathering
    targetName = nil,  -- display name of that node (deliverable-1 logging + combat-resume)
    targetId = nil,    -- ObjectId of that node (deliverable-1 logging + combat-resume)
    movingSince = nil, -- GetTime() of the last (re-)issue of the current "moving" divert (see the stuck-divert watchdog in gatherTick)
    approachStartedAt = nil, -- GetTime() this node was FIRST committed to (see the never-arrived bounded retry in gatherTick) -- NOT touched by a same-node watchdog re-issue, only by a genuinely new node commit or cycle end
    movingReissues = 0, -- consecutive moving-watchdog re-issues for the CURRENT node without ever leaving "moving" (see gatherTick) -- resets alongside approachStartedAt
    approachIsFlight = false, -- true when the current "moving" divert is a flight leg (hop > WALK_INSTEAD_OF_FLY), set in startGatherApproach -- gates the overshoot/bounce recovery below (ground hops have their own reliable arrival logic)
    approachMinDist = nil, -- closest horizontal distance-to-target seen since this approach was (re-)issued (see the overshoot/bounce recovery in gatherTick)
    approachMinDistAt = nil, -- GetTime() that minimum was last set
    job = nil,         -- active gather sub-machine (see beginGatherJob)
    heldNode = nil,    -- {x,y,z,targetKey,name,id} -- the node we're currently COMMITTED to, from the
                       -- instant startGatherApproach commits it through beginGatherJob's live-position
                       -- refinement, until finishGatherCycle ends the cycle (gathered, genuinely failed
                       -- out past NODE_RETRY_BUDGET, or depleted). Deliberately independent of
                       -- Gather.state/targetPos/targetKey -- those get reset to "idle"/nil by
                       -- combatYieldTick's "not jobActive" branch the instant combat is detected, but
                       -- this field is NOT, so combatYieldTick can always recover the exact node no
                       -- matter which transient state we were in the instant combat hit: still mid-flight
                       -- transit, just landed but beginGatherJob hasn't run yet, or deep in interact/cast.
    cooldownUntil = 0,
    lastGatherEndedAt = nil, -- GetTime() finishGatherCycle last ran. combatYieldTick uses it to
                       -- recognise "the gather that JUST ended" -- at that instant Gather.job has
                       -- already been cleared, so the tick is indistinguishable from "no job, still
                       -- in transit" without it, and the transit branch would freeze us in the fight
                       -- we were told to fly away from.
    recent = {},       -- handleKey -> time until which we skip re-targeting that handle
    recentN = 0,
    ghostBL = {},      -- posKey ("x:y:z" rounded to ~1yd) -> time until which that SPOT is blacklisted
    ghostBLN = 0,
    pendingResume = nil, -- {x,y,z,targetKey,name,id} preserved across a combat yield so we finish THIS node first
    pendingResumeKey = nil,       -- posKey of the node pendingResume tracks (survives consume/re-arm cycles)
    pendingResumeAttempts = 0,    -- consecutive combats re-armed for pendingResumeKey (bounded retry budget)
    strikes = {},        -- posKey -> consecutive GENUINE (non-combat) failure count (see nodeFailure) toward NODE_RETRY_BUDGET, in-memory only
    persistentBL = {},   -- posKey -> absolute time() expiry; loaded from/saved to disk, survives reload/relog. ONLY the underground/cave path writes here.
    indoorCache = {},    -- posKey -> false only (confirmed OUTDOOR, cached permanently since it never needs a re-check); a confirmed-indoor read is NEVER cached true here so the spot naturally re-queries once its short-TTL ghost-skip lapses (Avoid Caves)
    indoorConfirmCount = {}, -- posKey -> consecutive INDOOR confirmations seen so far (Avoid Caves); reset to nil the moment a read comes back outdoor. Only once this reaches CAVE_CONFIRM_THRESHOLD do we apply the long-TTL skip instead of the short one.
}

-- Consumables (teas/Darkmoon Firewater) state -- forward-declared here
-- (rather than down at the Consumables section further below) so gatherTick
-- can hold all movement while a channeled drink is in progress (see
-- Consumable.drinking there). Fields are filled in fully at the Consumables
-- section; this is just the shared table identity.
local Consumable = {
    nextGlobalAttempt = 0,
    nextTry = {},
    drinking = nil, -- {item, buffs, startedAt} while a channeled tea drink is in progress
    -- Top-up hold: "stand still, we want to drink". See RequestTopUp below.
    topUpHold = nil,
    topUpDeadline = nil,
}

-- === TOP-UP: DRINK AT A NODE, AND BEFORE THE FIRST MOVE =================
--
-- OWNER DIRECTIVE 2026-08-04: "we should check for Relaxed whilst we are on the
-- ground to herb or mine :), we should do it first thing in this script too and
-- drink before moving anywhere!" -- then, on efficiency: "id rather be more
-- efficient and drink when at a node".
--
-- 2.82.2's diagnostic proved why nothing was ever drunk: "blocked by airborne",
-- over and over. These are food/drink consumables that do not work in the air
-- and the gatherer flies almost continuously, so it only ever got the accidental
-- idle gaps -- and over an hour it got none.
--
-- The answer is to use the windows we ALREADY HAVE rather than make new ones. We
-- are grounded and stationary at every single node. Requesting a top-up there
-- costs no travel time at all: we had to be there anyway.
--
-- The hold is what makes it work. Without it, gatherTick issues the next move on
-- the very next tick and the ~11s tea channel never gets its window -- the
-- character walks off mid-drink and wastes the tea, which is the exact failure
-- the TEA_CHANNEL_HOLD comment further below describes. So this sets a flag,
-- gatherTick freezes on it exactly as it already freezes on Consumable.drinking,
-- and consumableTick clears it once a full pass finds nothing left to use.
--
-- DEADLINE IS MANDATORY, not defensive padding. Every clear-path here depends on
-- consumableTick reaching the end of its item loop, and it has several early
-- returns (global throttle, one-apply-per-tick, dismount/deform steps). A state
-- that can only be cleared from a code path that might not run is a wedged bot.
-- The deadline is the backstop that guarantees the freeze ends.
-- A table FIELD, not a module-level local: this chunk is at PUC-Lua 5.1's hard
-- 200-local ceiling and adding one more stops it compiling (it did).
Consumable.TOPUP_DEADLINE = 60.0   -- s. Safety valve, NOT a schedule.

function Consumable.RequestTopUp(reason)
    -- Never extend an active hold -- re-requesting at every node would push the
    -- deadline out forever and defeat the backstop above.
    if Consumable.topUpHold then return end
    Consumable.topUpHold = reason or "top-up"
    Consumable.topUpDeadline = GetTime() + Consumable.TOPUP_DEADLINE
    -- Clear the throttles so the check happens NOW rather than waiting out a
    -- stale floor stamped while we were flying past.
    Consumable.nextGlobalAttempt = 0
    Consumable.nextTry = {}
end

function Consumable.EndTopUp()
    Consumable.topUpHold = nil
    Consumable.topUpDeadline = nil
end

local RECENT_TTL = 8.0
-- Fix 2 (less hesitation): this is the ONLY throttle standing between
-- finishing one gather cycle (success, skip, or failure) and the very next
-- scan pass that can commit to the next node - it does NOT protect against
-- re-picking the spot we just left (Gather.recent + the ghost-blacklist are
-- stamped synchronously in finishGatherCycle/confirm_loot/nodeFailure,
-- BEFORE this cooldown even starts, and cover that independently). Was
-- 1.0s of dead standing-still time between every consecutive node - with
-- clustered nodes (the common case) that reads as "hesitation". Trimmed to
-- just above the ~10Hz watcher tick (TICK_INTERVAL=0.1) - enough to avoid
-- committing to the next node on the SAME tick a job just tore down (a
-- settle margin for the state teardown above, not an anti-thrash need,
-- since nothing here re-evaluates faster than one tick anyway).
local POST_GATHER_COOLDOWN = 0.25
local RECENT_MAX = 500

-- ============================================================
-- Ghost-node blacklist -- keyed by a STABLE WORLD POSITION (rounded to
-- ~1yd), NOT by handle. A "ghost" is a node we've already gathered: the
-- object STAYS in ObjectManager (still visible to other players, despawns
-- ~1-2 min later) but can no longer be interacted with. Gather.recent
-- (handle-keyed via tostring(handle)) doesn't catch this reliably -- the
-- handle's tostring() can churn, so the same just-gathered spot kept getting
-- re-selected ("no cast started after 3 attempts" = we re-pathed to a
-- ghost). This blacklists the SPOT itself for GHOST_BL_TTL seconds,
-- independent of any particular handle, layered on top of Gather.recent.
-- ============================================================
local GHOST_BL_TTL = 180.0 -- 3 min: the node hasn't actually despawned from ObjectManager yet at 45s, so a shorter TTL just flew us right back to it
local GHOST_BL_MAX = 300

-- Rounds to ~1yd so tiny float jitter in repeated position reads still maps
-- to the same key.
local function ghostPosKey(x, y, z)
    if not x then return nil end
    local ok, key = pcall(string.format, "%.0f:%.0f:%.0f", x, y, z)
    if ok then return key end
    return nil
end

local function ghostBlacklist(x, y, z, now, ttl)
    local key = ghostPosKey(x, y, z)
    if not key then return end
    if not Gather.ghostBL[key] then
        Gather.ghostBLN = Gather.ghostBLN + 1
    end
    Gather.ghostBL[key] = now + (ttl or GHOST_BL_TTL)
    if Gather.ghostBLN > GHOST_BL_MAX then
        wipe(Gather.ghostBL)
        Gather.ghostBLN = 0
    end
end

-- True if this position is currently ghost-blacklisted. Prunes lazily: an
-- expired entry is dropped the moment it's checked, so the table can't grow
-- with stale spots forever even without a dedicated sweep pass.
--
-- AND THE SHARED LIST (2026-10-10). Every node picker in this file asks this
-- one question, so this is the one place AA.Unreachable is read: a spot a WALK
-- ended "stuck" / "blocked: ..." at is passed over while that list holds it
-- (30 s, then 2 min, then 5 for one that keeps failing). It is Steering's
-- evidence, so it only ever speaks for nodes that were walked to. No list, or
-- one that cannot be read, answers as before.
local function isGhostBlacklisted(x, y, z, now)
    local heldElsewhere = false
    pcall(function()
        local U = AA.Unreachable
        if U and U.Check then heldElsewhere = U:Check(nil, x, y, z) ~= nil end
    end)
    if heldElsewhere then return true end
    local key = ghostPosKey(x, y, z)
    if not key then return false end
    local untilT = Gather.ghostBL[key]
    if not untilT then return false end
    if now >= untilT then
        Gather.ghostBL[key] = nil
        return false
    end
    return true
end

-- ============================================================
-- Bounded genuine-failure retry -- "if we identify a node, we MUST get it,
-- unless it's underground." Tracks GENUINE non-combat gather failures per
-- position (Gather.strikes, in-memory, reset each session). Below
-- NODE_RETRY_BUDGET, a failure blacklists NOTHING at all -- the node simply
-- falls back to Gather.recent's short RECENT_TTL cooldown and gets picked
-- right back up by the detector on a later pass, so the bot keeps trying it
-- for "several cycles" as required. Only once NODE_RETRY_BUDGET is exhausted
-- do we DEFER it: a SHORT temporary blacklist (NODE_DEFER_TTL, 60-120s) so
-- the route keeps moving now but the node is retried on the next lap instead
-- of being abandoned. A successful gather clears the strike counter.
-- The longest-TTL skip in this file is the underground/cave path
-- (persistentBlacklist + CAVE_BL_TTL, see avoidCavesBlocks below) -- it uses
-- a REAL wall-clock time() blacklist that survives reload/relog, BUT it is
-- never applied off a single indoor read. A first indoor read only earns the
-- node a SHORT ghost-blacklist skip (CAVE_SKIP_TTL, same mechanism as a
-- genuinely-gathered ghost node) so a misclassified outdoor node becomes
-- eligible again a few minutes later instead of vanishing for the whole
-- session. Only once a spot has read back indoor CAVE_CONFIRM_THRESHOLD
-- separate times (i.e. it keeps re-testing indoor every time its short skip
-- lapses) do we apply the long CAVE_BL_TTL skip -- still a bounded TTL, never
-- truly permanent.
-- ============================================================
local NODE_RETRY_BUDGET = 3  -- owner 2026-08-04 "max 3 tries, not 8": consecutive genuine failures an above-ground node gets before we defer it to next lap. The 8 was covering for a cast detector that never fired; with the flag check now real, a node that fails 3 times is occupied or gone.
local NODE_DEFER_TTL = 90    -- seconds an exhausted-budget node sits out for (60-120s range) -- long enough to clear the route, short enough to retry this session
local CAVE_SKIP_TTL = 240        -- 4 min: short, non-blacklisting skip after a SINGLE indoor read (Avoid Caves) -- reuses the ghost-blacklist mechanism so a mis-read outdoor node comes back into rotation instead of being gone for the session
local CAVE_CONFIRM_THRESHOLD = 3 -- independent indoor re-confirmations required (each one only happens after the prior short skip lapses and we re-query) before the long skip below kicks in
local CAVE_BL_TTL = 86400    -- 24h skip, only for REPEATEDLY-confirmed indoor spots (Avoid Caves) -- caves don't move, but this requires CAVE_CONFIRM_THRESHOLD independent confirmations first; bounded TTL, not literally permanent
-- Kept OUTSIDE the script folder, alongside user_routes, for the reason given
-- at BUILTIN_DIR: this is learned state about the world, not shipped content,
-- and a marketplace update of aa/scripts/gatherer/ must not wipe it.
local BLACKLIST_FILE = AA.ROOT .. "gatherer_blacklist.lua"
local BLACKLIST_WRITE_THROTTLE = 3.0 -- debounce WriteFile to at most once every few seconds

local _blacklistNextWrite = 0

-- Load the persisted blacklist at plugin load time (companion file has no
-- @plugin header, so the plugin manager ignores it -- same pattern as the
-- Route Mode data file). Prunes anything already expired on load.
do
    local ok = pcall(Host.Require, Host, BLACKLIST_FILE)
    if ok and type(AA_HERBMINER_BLACKLIST) == "table" then
        local nowWall
        local okTime = pcall(function() nowWall = time() end)
        local n = 0
        if okTime and nowWall then
            for posKey, expiry in pairs(AA_HERBMINER_BLACKLIST) do
                if type(posKey) == "string" and type(expiry) == "number" and expiry > nowWall then
                    Gather.persistentBL[posKey] = expiry
                    n = n + 1
                end
            end
        end
        if n > 0 then AA.Log:Debug(LOG, "Loaded %d persistent blacklist entries.", n) end
    end
end

-- Re-writes the companion data file from the current in-memory table.
-- Debounced (BLACKLIST_WRITE_THROTTLE) since an add can happen every few
-- ticks during a bad run of ghost nodes -- the table is tiny either way.
local function saveBlacklist()
    if not HAVE_WRITEFILE then return end
    local now = GetTime()
    if now < _blacklistNextWrite then return end
    _blacklistNextWrite = now + BLACKLIST_WRITE_THROTTLE

    local ok, content = pcall(function()
        local parts = { "AA_HERBMINER_BLACKLIST = {\n" }
        for posKey, expiry in pairs(Gather.persistentBL) do
            parts[#parts + 1] = string.format("    [%q] = %d,\n", posKey, expiry)
        end
        parts[#parts + 1] = "}\n"
        return table.concat(parts)
    end)
    if not ok then
        AA.Log:Warn(LOG, "Failed to build persistent blacklist file content: %s", tostring(content))
        return
    end

    local ok2, err = pcall(WriteFile, BLACKLIST_FILE, content, false)
    if not ok2 then
        AA.Log:Warn(LOG, "Failed to save persistent blacklist: %s", tostring(err))
    end
end

-- Adds/refreshes a posKey in the PERSISTENT blacklist for ttlSeconds (real
-- wall-clock time, via time()) and clears its strike counter. This is the
-- longest-TTL skip mechanism left in this file -- only avoidCavesBlocks
-- (underground/cave) calls it now, and only after CAVE_CONFIRM_THRESHOLD
-- repeated indoor confirmations (never off a single read). Still a bounded
-- TTL (CAVE_BL_TTL), not literally permanent.
local function persistentBlacklist(posKey, ttlSeconds)
    if not posKey then return end
    local nowWall
    local ok = pcall(function() nowWall = time() end)
    if not ok or not nowWall then return end
    Gather.persistentBL[posKey] = nowWall + (ttlSeconds or CAVE_BL_TTL)
    Gather.strikes[posKey] = nil
    saveBlacklist()
end

-- True if posKey is currently persistently blacklisted. Prunes lazily like
-- isGhostBlacklisted. If time() itself is unreadable, fails SAFE (treats an
-- existing entry as still blacklisted rather than silently un-blacklisting).
local function isPersistentlyBlacklisted(posKey)
    if not posKey then return false end
    local expiry = Gather.persistentBL[posKey]
    if not expiry then return false end
    local nowWall
    local ok = pcall(function() nowWall = time() end)
    if not ok or not nowWall then return true end
    if nowWall >= expiry then
        Gather.persistentBL[posKey] = nil
        return false
    end
    return true
end

-- Genuine (non-combat) gather failure at (x,y,z)/name/id -- logs a clear
-- deliverable-1 reason line every time ("<reason> - node=<name> id=<id>
-- attempt=N/BUDGET"). A combat interruption NEVER reaches this --
-- combatYieldTick's grounded-yield branch resets Gather.state to "idle" and
-- drops the job BEFORE gatherStepTick ever runs again for it (see
-- combatYieldTick below), so every call site below is only ever reached for
-- a real non-combat failure.
--
-- Below NODE_RETRY_BUDGET: log-only, no blacklist at all -- "we MUST get it"
-- means the node stays eligible and the detector re-picks it as soon as
-- Gather.recent's short cooldown clears. At NODE_RETRY_BUDGET: log the defer
-- loudly and apply the SHORT temporary blacklist (NODE_DEFER_TTL) so the
-- route continues now and this node is retried on the next lap -- never the
-- long/permanent blacklist (that's reserved for the underground/cave path).
-- Forward-declared: startGatherApproach is defined further below (it needs
-- beginGatherJob/gatherStepTickInner, both defined before it), but
-- retryOrFail (right below nodeFailure) needs to call back into it to
-- stick to a committed node on a genuine miss -- same forward-declare
-- pattern as RouteMode above.
local startGatherApproach
-- Forward-declared: retryOrFail (above) calls finishGatherCycle, which is
-- defined further below -> bind the local upvalue, not a nil global.
local finishGatherCycle

local function nodeFailure(x, y, z, name, id, reason)
    local posKey = ghostPosKey(x, y, z)
    if not posKey then return end
    local n = (Gather.strikes[posKey] or 0) + 1
    Gather.strikes[posKey] = n
    local label = name or "node"
    local idStr = tostring(id or "?")
    if n >= NODE_RETRY_BUDGET then
        -- loglevel-ok: the EVENT is a deferral -- routine, recovered, the node
        -- is simply retried next lap. "failed attempts" is the reason it fires,
        -- not the outcome being reported.
        AA.Log:Debug(LOG, "Gather: deferring %s id=%s to the next lap after %d failed attempts (%s).", label, idStr, n, reason or "?")
        ghostBlacklist(x, y, z, GetTime(), NODE_DEFER_TTL)
        Gather.strikes[posKey] = nil
        return true -- deferred: budget exhausted
    else
        AA.Log:Debug(LOG, "Gather: %s on %s id=%s, attempt %d/%d, retrying.", reason or "failure", label, idStr, n, NODE_RETRY_BUDGET)
        return false -- still within budget: caller should retry the SAME node
    end
end

local function clearStrikes(posKey)
    if not posKey then return end
    Gather.strikes[posKey] = nil
end

-- ============================================================
-- Failure-path depleted/ghost re-check -- NOT the disabled pre-flight filter
-- above (isNodeDepleted stays a no-op). retryOrFail (below) consults this
-- ONLY after a node has already failed one genuine gather attempt, right
-- before deciding whether to retry the same node again or give up. A false
-- positive here just abandons a node we already just failed to reach/gather
-- once -- far cheaper than the disabled pre-flight use -- but the fail-open
-- contract is IDENTICAL: any unreadable flags, secret value, missing
-- ObjectManager/handle, or thrown error returns false ("not confirmed
-- depleted"), leaving the existing retry/defer behavior untouched.
-- (Hung off the Gather table rather than bare locals -- this file is near
-- PUC-Lua 5.1's 200-local main-chunk ceiling.)
-- ============================================================
Gather.FAIL_RECHECK_NEAR_YD = 5 -- fallback match radius (yd) when the failed node's id can't be matched directly

-- Re-acquires (x,y,z,id)'s LIVE ObjectManager handle: prefers an exact
-- ObjectId match (pcall-guarded, mirrors safeId), falling back to the
-- nearest gameobject within Gather.FAIL_RECHECK_NEAR_YD of the last-known
-- position when id is nil/unmatched. Same SCAN_LOOP_CAP-bounded loop shape
-- as findOpportunisticNode below. Returns nil whenever the ObjectManager or
-- a live handle isn't available -- callers below treat nil the same as "not
-- depleted".
function Gather.findLiveGameobjectNear(x, y, z, id)
    if not HAVE_OM or not AA.ObjectManager.gameobjects then return nil end
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    local nearest, nearestDist
    local scanned = 0
    -- `entry` IS the object. Do NOT write entry.object.
    --
    -- V1's ObjectManager handed out wrappers shaped {object=..., distance=...}
    -- and this file was ported using entry.object 36 times. V2's ObjectManager
    -- is a READER over the engine's own lists, so a bucket entry is the engine's object
    -- itself -- a table carrying .x .y .z .name .exists .id .guid .pointer
    -- .distance directly, alongside its methods (Face, LoSOf, arc, ...).
    --
    -- entry.object was therefore nil on EVERY entry, so `safeExists(entry.object)`
    -- was false on every entry and the scan skipped all of them. The gatherer
    -- reported "ESP: 0 nodes in range" in every zone, at every altitude, with
    -- 191 objects sitting in the bucket -- including the ore and herb it was
    -- flying over. Nothing else was wrong: the routes, the flight, the matcher
    -- and the species toggles were all fine.
    --
    -- entry.distance is kept as-is: engine objects carry .distance too.
    for _, entry in ipairs(AA.ObjectManager.gameobjects) do
        scanned = scanned + 1
        if scanned > SCAN_LOOP_CAP then break end
        if safeExists(entry) then
            if id ~= nil and safeId(entry) == id then
                return entry
            end
            local ex, ey, ez = safePos(entry)
            if ex then
                local ok, dist = pcall(function()
                    local dx, dy, dz = ex - x, ey - y, ez - z
                    return (dx * dx + dy * dy + dz * dz) ^ 0.5
                end)
                if ok and dist and (not nearestDist or dist < nearestDist) then
                    nearest, nearestDist = entry, dist
                end
            end
        end
    end
    if nearest and nearestDist and nearestDist <= Gather.FAIL_RECHECK_NEAR_YD then return nearest end
    return nil
end

-- True ONLY when the re-acquired live handle's flags CONFIRM
-- depleted/despawning (via isNodeDepletedInner, guarded exactly as the
-- disabled pre-flight filter above) -- false for every other case, including
-- "couldn't find a live handle this tick".
--
-- RE-ENABLED 2026-07-16 on the MEASURED offset (0x094 bit 0x10). The version
-- that shipped on the GUESSED offsets false-positived on LIVE nodes within
-- hours (bot landed ON a live Refulgent Copper, called it depleted, blacklisted
-- it and flew off) -- see the evidence block at OFFSET_DYNAMIC_FLAGS for what
-- the /aanodeflags probe actually measured, and why a fresh node now reads the
-- bit CLEAR. Same fail-open contract as before: no handle / unreadable / secret
-- / thrown error -> false -> the normal bounded-retry path runs untouched.
function Gather.isFailedNodeConfirmedDepleted(x, y, z, id)
    local obj = Gather.findLiveGameobjectNear(x, y, z, id)
    if obj == nil then return false end
    local ok, depleted = pcall(isNodeDepletedInner, obj)
    if not ok then return false end
    return depleted == true
end

-- Stick-to-committed-node (Problem 3): "if a dive misses, keep working THAT
-- node until gathered or definitively failed" -- NOT bounce to a different,
-- nearer node the instant one approach/dive attempt misses. Every genuine
-- (non-combat) gather-failure call site below routes through this instead
-- of calling nodeFailure + finishGatherCycle directly:
--   - still within NODE_RETRY_BUDGET -> re-approach the EXACT SAME node
--     immediately (never finishGatherCycle, never markRecent's short
--     cooldown) so a closer different node can never opportunistically
--     steal the commit mid-retry.
--   - budget exhausted (nodeFailure already deferred it) -> end the cycle
--     normally, exactly as before.
-- `job` is passed through to finishGatherCycle unchanged (nil is fine, same
-- as every pre-existing call site).
local function retryOrFail(job, x, y, z, name, id, reason, targetKey)
    -- Failure-path depleted re-check (see isFailedNodeConfirmedDepleted
    -- above): only ever run AFTER a genuine failure already happened, so a
    -- CONFIRMED depleted/despawning read here abandons the node immediately
    -- instead of burning the rest of NODE_RETRY_BUDGET flying back to a
    -- looted/despawned spot -- same short defer TTL/outcome nodeFailure uses
    -- once its budget is exhausted, but WITHOUT touching the strike counter
    -- (this isn't a "we tried and missed" strike, it's "this node is gone").
    if Gather.isFailedNodeConfirmedDepleted(x, y, z, id) then
        AA.Log:Debug(LOG, "Gather: %s id=%s is depleted or despawning (flags), abandoning the node.", name or "node", tostring(id or "?"))
        ghostBlacklist(x, y, z, GetTime(), NODE_DEFER_TTL)
        finishGatherCycle(job, targetKey)
        return
    end
    local deferred = nodeFailure(x, y, z, name, id, reason)
    if deferred or not startGatherApproach then
        finishGatherCycle(job, targetKey)
    else
        startGatherApproach(x, y, z, targetKey, name, id)
    end
end

-- ============================================================
-- Avoid Caves -- before the opportunistic detector diverts onto a candidate,
-- check whether it's INDOOR (a cave) with a LOCAL, SYNCHRONOUS upward
-- TraceLine raycast from the node's own position -- no nav-server round trip.
--
-- Previous implementation asked the nav server via
-- AANavClient:RequestPlanLanding(...) and waited (async) for a response.
-- On this setup that query NEVER resolves (see git history / the removed
-- INDOOR_PENDING_TIMEOUT staleness-clear, which fired for every single
-- candidate), and while a query is unresolved the old code SKIPPED the
-- divert -- so every node got permanently hidden from the diverter and the
-- bot flew the whole route past everything it could clearly see. The
-- raycast below has no server dependency, can't time out, and answers the
-- same tick it's asked.
--
-- A ceiling hit within CAVE_RAYCAST_SCAN_HEIGHT straight above the node ->
-- indoor/cave. No hit (clear sky all the way up to the scan height) ->
-- outdoor. A confirmed-OUTDOOR result is cached (Gather.indoorCache) so we
-- never re-raycast a spot we already know is fine. A confirmed-INDOOR
-- result is deliberately NOT cached true and NOT permanently blacklisted
-- off a single read -- see nodeConfirmedIndoor below: it only earns a short
-- ghost-blacklist skip so a misclassified outdoor node keeps coming back
-- into rotation, and only escalates to the long (still bounded) skip after
-- CAVE_CONFIRM_THRESHOLD independent indoor reads.
-- ============================================================

-- Generously large scan height ("scan up unlimited", per design) rather
-- than a tight cap -- the point is to reliably clear legitimately tall
-- outdoor terrain (cliffs, tall trees, mountainsides) without ever
-- mistaking it for a cave ceiling, while still catching a real low cave
-- roof a few yards above the node.
local CAVE_RAYCAST_SCAN_HEIGHT = 1000

-- Called only when the local raycast gave a CLEAR, positive "there's a
-- ceiling above this node" for posKey. Applies the short non-blacklisting
-- ghost-skip, or the long bounded skip once repeatedly confirmed.
local function nodeConfirmedIndoor(posKey, x, y, z, name, id)
    local n = (Gather.indoorConfirmCount[posKey] or 0) + 1
    Gather.indoorConfirmCount[posKey] = n
    if n >= CAVE_CONFIRM_THRESHOLD then
        AA.Log:Debug(LOG, "Gather: underground/cave skip for %s id=%s at %s. Indoor confirmed %d/%d times, long skip (%ds, not permanent).",
            name or "node", tostring(id or "?"), posKey, n, CAVE_CONFIRM_THRESHOLD, CAVE_BL_TTL)
        persistentBlacklist(posKey, CAVE_BL_TTL)
    else
        AA.Log:Debug(LOG, "Gather: underground/cave skip for %s id=%s at %s. Indoor read %d/%d, short skip (%ds), will re-check later.",
            name or "node", tostring(id or "?"), posKey, n, CAVE_CONFIRM_THRESHOLD, CAVE_SKIP_TTL)
        ghostBlacklist(x, y, z, GetTime(), CAVE_SKIP_TTL)
    end
end

-- Synchronous local raycast: TraceLine straight up from just above the
-- node's ground position to CAVE_RAYCAST_SCAN_HEIGHT above it. Follows the
-- exact pcall(Unlock, TraceLine, ...) call shape already used in this file
-- (resolveGroundZ, above) and the same 0x111 (Terrain+WMOCollision) flags.
-- Returns true (hit a ceiling -> indoor), false (clear to the scan height
-- -> outdoor), or nil (TraceLine itself unreadable this tick -> unknown).
local function raycastIsIndoor(x, y, z)
    if not HAVE_TRACELINE then return nil end
    local ok, _, _, hz = pcall(AA.Host.Unlock, TraceLine, x, y, z + 2, x, y, z + CAVE_RAYCAST_SCAN_HEIGHT, 0x111)
    if not ok then return nil end
    if hz then return true end
    return false
end

-- Small per-tick result cache so a candidate sitting in range across many
-- ticks isn't re-raycast every single pass -- keyed by posKey like
-- everything else here. Distinct from Gather.indoorCache (which only ever
-- stores a permanent `false`/outdoor): this cache holds true/false and is
-- cleared whenever indoorCache/ghost-skip logic below already decided the
-- spot's fate, so it never fights the CAVE_CONFIRM_THRESHOLD escalation.
local _raycastCache = {}
local RAYCAST_CACHE_TTL = 30.0 -- seconds; cheap to redo, but no need to hammer it every 0.1s tick

local function avoidCavesBlocks(posKey, x, y, z, name, id)
    if not S:Get("avoid_caves") then return false end
    if not HAVE_TRACELINE or not posKey then return false end

    -- Only a confirmed-OUTDOOR result is ever cached here; a confirmed-
    -- indoor read is handled entirely via nodeConfirmedIndoor's short/long
    -- skip (ghost-blacklist or persistentBlacklist), never via this cache,
    -- so the spot naturally comes back up for re-query once that skip lapses.
    if Gather.indoorCache[posKey] == false then return false end

    local now = GetTime()
    local cached = _raycastCache[posKey]
    local indoor
    if cached and (now - cached.t) < RAYCAST_CACHE_TTL then
        indoor = cached.indoor
    else
        indoor = raycastIsIndoor(x, y, z)
        _raycastCache[posKey] = { indoor = indoor, t = now }
    end

    if indoor == true then
        nodeConfirmedIndoor(posKey, x, y, z, name, id)
        return true -- confirmed ceiling above -> block the divert
    elseif indoor == false then
        Gather.indoorCache[posKey] = false
        Gather.indoorConfirmCount[posKey] = nil -- a clean outdoor read breaks any prior indoor streak
        return false
    end

    -- indoor == nil: TraceLine itself unreadable this tick -> fail OPEN,
    -- allow the divert (never leave a node permanently hidden over an
    -- unreadable raycast; a later tick just tries again).
    return false
end

-- ============================================================
-- Detection/commit diagnostics (deliverable 1) -- trace a node from DETECT
-- (enters range, becomes a real candidate) through COMMIT (we divert onto
-- it) to OUTCOME (gathered, or one of the reason lines wired in throughout
-- this file below, via nodeFailure/finishGatherCycle). DETECT is throttled
-- to print once per live handle so a node sitting in range for minutes
-- doesn't spam the log every tick.
-- ============================================================
local NODE_DETECT_LOG_CAP = 300
local _detectLogged = {}
local _detectLoggedN = 0

local function logNodeDetected(handleKey, name, id, dist, x, y, z)
    if not handleKey or _detectLogged[handleKey] then return end
    _detectLogged[handleKey] = true
    _detectLoggedN = _detectLoggedN + 1
    if _detectLoggedN > NODE_DETECT_LOG_CAP then
        wipe(_detectLogged)
        _detectLoggedN = 0
    end
    AA.Log:Debug(LOG, "Node located: %s id=%s, %.0fyd away at (%.0f, %.0f, %.0f).",
        name or "node", tostring(id or "?"), dist or 0, x or 0, y or 0, z or 0)
end

-- `def` is the node def this candidate MATCHED, and it is on this line for a
-- specific reason: a Rich Soil that fails to match soil_rich is invisible in the
-- log. It is approached and gathered like any ordinary node, and the seed is
-- never planted -- owner, 2026-08-04: "we got a seed and went to soil, but we
-- didnt USE the seed in inventory".
--
-- The whole soil path hangs off `job.nodeDef.kind == "soil"`
-- (Gather.nextSubAfterApproach), so a wrong or missing match silently routes to
-- "interact" instead of "plant". That was invisible before: the plant branch
-- logs "no seeds in bags" / "used seed" / "name unresolved" on every path it
-- takes, and the live log contained NONE of them -- proving the branch was never
-- entered, but not why. Printing the matched key and kind at commit makes the
-- next Rich Soil encounter answer it outright.
-- defKey/defKind are passed as STRINGS by each caller rather than as the def
-- table, so a caller that genuinely does not have the def can say so instead of
-- reporting a match failure it did not observe. "NO-MATCH" must only ever mean
-- "matching ran and found nothing".
local function logNodeApproaching(name, id, dist, defKey, defKind)
    AA.Log:Debug(LOG, "Approaching node %s id=%s, %.0fyd away (def=%s, kind=%s).",
        name or "node", tostring(id or "?"), dist or 0,
        tostring(defKey or "no match"), tostring(defKind or "-"))
end

-- Gather sub-machine timeouts/limits.
local GATHER_ARRIVAL_SCAN_RADIUS = 8    -- how far from our arrival point to look for a live node
-- "close enough to interact" distance to the LIVE handle - the real gate
-- before casting (flight-arrival distance is to the flight DESTINATION, not
-- necessarily the live node). Was 3yd, measured in 3D (dx,dy,dz) - but Nav
-- V2's own ground-arrival tolerance is ~3.1yd, STRICTLY ABOVE that, so the
-- two deadlocked: Nav called itself "arrived" and stopped closing the last
-- inches while this gate still refused to interact (real log: "V2:
-- destination reached (3.1yd)" repeated ~30x/sec, then "couldn't close to
-- 3yd - skipping"). Raised to 5yd (real WoW herb/ore interact range is
-- ~5yd) so it sits comfortably above nav's tolerance, and the distance check
-- itself is now HORIZONTAL-only (see "approach" below) since GetDistance-
-- style 3D center-to-center inflates the reading by whatever Z hover offset
-- a landing settle adds - none of which reflects actual interact range.
local GATHER_INTERACT_RANGE = 5
local GATHER_APPROACH_MOVE_REISSUE = 0.5 -- min seconds between re-issuing the SAME approach MoveTo (was: every ~10Hz tick, pure thrash once nav already believes it arrived)
-- Walk-to-interact-close (NODE OVERHEAD+VERTICAL redesign, deliverable D):
-- the new overhead+straight-down landing typically touches down within a
-- couple yards of the node, but "a bit short" must resolve by walking the
-- rest of the way, not by failing the node. Raised from 3.0s (which used to
-- race a re-issued FLIGHT relaunch for what should be a trivial few-yard
-- ground hop -- see the groundOnly fix on the MoveTo call below) to give a
-- plain ground walk enough time to actually close a short landing gap.
local GATHER_APPROACH_TIMEOUT = 6.0     -- give up closing the gap after this long
-- LANDED-SHORT HANDOFF DISTANCE lives on Gather, not in a new local: this file
-- sits at PUC-Lua 5.1's 200-locals-per-function ceiling and adding one more
-- broke the build outright ("main function has more than 200 local
-- variables"). Any new module-level constant here has to go on a table.
--
-- 25yd is comfortably above the observed landing scatter and well below
-- anything that deserves a real travel leg.
-- OWNER, 2026-08-04: "max 3 tries, not 8." Both ladders come down, and they can
-- afford to: until today the retry ladder was compensating for a cast detector
-- that was hard-wired to false (see the CAST TRACKING block), so it existed to
-- mask a bug rather than to handle a real transient. With a working
-- start/complete signal AND a working gatherable flag check between attempts,
-- a node that has not produced a cast in 3 tries is either occupied or gone,
-- and both are better answered by moving on than by a 4th try.
local GATHER_INTERACT_MAX_ATTEMPTS = 3  -- initial interact + up to 2 retries, with a flag check before each retry
-- Raised from 1.5s. It only ever needs to cover the interact -> server ->
-- UNIT_SPELLCAST_START round trip, but the OLD value was ALSO the interval at
-- which a retry re-fired ObjectInteract, and the gather cast itself is longer
-- than 1.5s on this build (measured: Herb Gathering 1.3-1.4s, Midnight Mining
-- 2.1s) -- so every retry cancelled the cast that was already running. The
-- start signal is now an event edge, so this is pure round-trip margin.
local GATHER_CAST_START_TIMEOUT = 2.0   -- how long to wait for a cast to actually start
local GATHER_CAST_COMPLETE_TIMEOUT = 5.0 -- how long to wait for that cast to finish (mob interrupt/knockback)
-- How long "no cast running and no completion event" must hold before we stop
-- trusting the event stream and fall back to the bag-delta confirmation. Long
-- enough that the SUCCEEDED for a cast that ended this instant has certainly
-- been delivered (measured: SUCCEEDED and STOP land in the same 0.1s sample).
-- Lives on Gather rather than as its own local: this file is at PUC-Lua 5.1's
-- 200-locals-per-chunk ceiling.
Gather.CAST_EVENT_GRACE = 0.6
local GATHER_LOOT_CONFIRM_TIMEOUT = 2.0 -- how long to poll bag counts after the cast completes
-- Confirmed-grounded hold escape hatches (Fix 2 - the gate itself is
-- deliberately NO-TIMEOUT by spec, "settle, don't abandon" - but a landing
-- on a slope/ledge can leave IsFlying/IsFalling reading truthy forever,
-- which with NO escape at all dead-stalls the whole run (real log: held
-- every ~2s until the run had to be manually stopped). Two independent,
-- bounded escapes - neither can hang the run:
--   STATIONARY override - real position deltas ~0 for this long while still
--   "not confirmed grounded" means we're physically settled regardless of
--   what the sensor says - attempt the interact anyway.
--   HARD timeout - still not grounded AND not even stationary after this
--   long - something is genuinely wrong with this spot; fail it through the
--   normal nodeFailure/finishGatherCycle bounded-retry path (same short-TTL
--   defer every other genuine gather failure already uses) so the route
--   continues instead of stalling.
local GATHER_GROUND_HOLD_STATIONARY_SECS = 3.0 -- seconds of near-zero position movement before forcing the interact anyway
local GATHER_GROUND_HOLD_HARD_TIMEOUT = 8.0     -- seconds -- absolute cap on the confirmed-grounded hold before giving up on this node
local GATHER_GROUND_HOLD_MOVE_EPS = 0.5         -- yd; position delta below this between checks counts as "stationary"
-- Route Mode: how far (horizontal, see passesScanGate) to look for a real
-- node to divert onto while flying the route line. Was 100, then 150 - a
-- real run flew straight past a herb node measured at ~103yd, then later a
-- copper node measured at 143yd, because each was JUST outside the gate at
-- the time (never detected in time to divert onto). "If it's a gather node
-- the ObjectManager knows about (what the minimap tracking reflects), the
-- bot must see it and go for it" - minimap tracking range comfortably
-- exceeds 150yd, so raised substantially to 300 for real breathing room.
-- This is the DETECT-and-divert radius only - it has nothing to do with
-- GATHER_INTERACT_RANGE (the <=yd close-range interact gate above), which is
-- untouched.
local GATHER_DETECT_RADIUS = 300
local PENDING_RESUME_MAX_ATTEMPTS = 5   -- consecutive combats a resumed node survives before we give up on it
-- Stuck-in-"moving" self-heal (see the Gather.state == "moving" branch in
-- gatherTick) -- bounded so a silently-dropped async MoveTo/StartFlight
-- callback can't leave the aircraft flying the OLD route leg forever while
-- the plugin believes it already committed to a node.
local GATHER_MOVING_WATCHDOG_SECS = 4.0

-- Never-arrived bounded retry (real log: "Lightfused Sanguithorn" on an
-- elevated spot AANav ground-nav could never actually reach -- the watchdog
-- above kept re-issuing startGatherApproach for the SAME node every 4s for
-- MINUTES straight, but a re-issue alone never calls nodeFailure, so
-- Gather.strikes/NODE_RETRY_BUDGET never advanced and the node could never
-- defer. Cap consecutive re-issues (Gather.movingReissues) AND total time
-- committed to one node without ever leaving "moving" (Gather.approachStartedAt,
-- set once per genuine node commit -- see startGatherApproach -- and left
-- untouched by same-node re-issues); once EITHER cap is hit, route through
-- retryOrFail (same nodeFailure/NODE_RETRY_BUDGET bounded-retry-then-defer
-- path "arrived but node not found" already uses) instead of blindly
-- re-issuing forever.
local GATHER_MOVING_REISSUE_CAP = 6   -- consecutive same-node re-issues (~24s at GATHER_MOVING_WATCHDOG_SECS)
local GATHER_MOVING_TOTAL_CAP_SECS = 30 -- absolute cap on time committed to one node without arriving

-- Overshoot/bounce recovery (flight approaches only, see Gather.approachIsFlight):
-- "if we bounced on the node whilst flying and didn't actually land on it
-- first try, we need to go back to it". The flight controller's own
-- committed node dive can carry the aircraft PAST the node without ever
-- settling (see flight.lua's DESCENDING/GATHER_OVERHEAD overshoot notes) --
-- when that happens, MoveTo's callback never fires because the leg never
-- actually completes, so nothing else here would notice on its own. Track
-- the closest horizontal distance reached to the live target since this
-- approach was (re-)issued (Gather.approachMinDist, updated every tick in
-- the "moving" branch below); once that minimum got genuinely close (within
-- GATHER_OVERSHOOT_NEAR_YD of the node -- comfortably inside the flight
-- controller's own flare/braking radius, so this can only be true if a real
-- landing attempt was underway) and then grew back out by
-- GATHER_OVERSHOOT_GROWTH_YD without the state ever leaving "moving" (i.e.
-- never actually landed/gathered), that is a bounce -- go back to it via the
-- SAME bounded retry machinery every other genuine gather failure already
-- uses (retryOrFail -> nodeFailure -> NODE_RETRY_BUDGET), so it can't loop
-- forever and eventually defers exactly like any other repeated miss.
local GATHER_OVERSHOOT_NEAR_YD = 12    -- yd; must have gotten at least this close to count as a real landing attempt
local GATHER_OVERSHOOT_GROWTH_YD = 12  -- yd; growth beyond the closest point reached that counts as a genuine bounce (not braking/flare wobble)
local GATHER_OVERSHOOT_MIN_ELAPSED = 0.2 -- seconds; cheap debounce against a single-tick position glitch

local function markRecent(key, now, ttl)
    if not key then return end
    if not Gather.recent[key] then Gather.recentN = Gather.recentN + 1 end
    Gather.recent[key] = now + (ttl or RECENT_TTL)
    if Gather.recentN > RECENT_MAX then
        wipe(Gather.recent)
        Gather.recentN = 0
    end
end

-- How long to keep the node we just finished OUT of the candidate list.
--
-- MEASURED 2026-09-22, bot-driven, GUID-locked on one Copper Vein: the node
-- re-arms 0.4 SECONDS after its loot window closes (LOOT_CLOSED t+8.8,
-- 0x094 back to 0x8000 and lootable=true at t+9.2), and it is still standing
-- with its entry id intact. The default RECENT_TTL is 8s -- twenty times
-- longer than the node actually needs, and it OUTLASTS the 6s ghost TTL, so it
-- (not the ghost blacklist) was the real floor on re-mining.
--
-- That 8s gap is not merely slow, it MISROUTES: in the run that measured this,
-- the bot finished mine 1 on a vein at 1.7yd, was blocked from re-picking it,
-- committed instead to a Peacebloom 138yd away, and spent 34 seconds failing
-- to reach it (nav is refused on this flavour) before coming back for mine 2.
-- On a route with reachable nodes it would simply have walked away from a vein
-- that still had ore in it.
--
-- So: when the node we just finished is STILL THERE and STILL GATHERABLE, book
-- the short TTL and let the very next scan pick it straight back up. That is
-- the reactive rule this whole path is built on -- "can it be gathered right
-- now" plus "is it still in the object manager" -- and it counts nothing.
--
-- Returns nil (meaning: use the full RECENT_TTL) on retail, and on any node
-- that is gone, unreadable or genuinely not gatherable -- so the only
-- behaviour that changes is the one case we measured.
-- 1.5 is inlined below, not hoisted to a named local: this chunk sits at
-- PUC-Lua 5.1's 200-locals-per-chunk ceiling and one more overflows it.
function Gather.regatherRecentTTL(job)
    if not (job and job.handle) then return nil end
    -- 2026-10-15: a vein is now worked to the end INSIDE one job (vein_wait,
    -- see AA._HerbMinerClassic.VEIN), so a cycle that ends after a swing is
    -- FINISHED with the node -- a short TTL here is what pulled the bot back.
    -- A herb is one use; its looted object lingers ~11s, and 1.5s brought the
    -- bot back to it too.
    if job.veinDone or (job.nodeDef and job.nodeDef.kind == "herb") then return nil end
    if not (AA._HerbMinerClassic and AA._HerbMinerClassic.noFlight
            and AA._HerbMinerClassic.noFlight()) then return nil end
    if not safeExists(job.handle) then return nil end   -- despawned: it is finished
    -- DELIBERATELY NOT gated on gatherableNow here. MEASURED: a cycle ends on
    -- "cast completed" at t+8.0 while the loot window is still open (it closes
    -- t+8.6), so at THIS instant the flag is guaranteed to read "not
    -- gatherable" -- our own loot window is the thing clearing it. An earlier
    -- version of this function tested it here and therefore never once returned
    -- the short TTL on a successful gather, which is the whole point of it.
    -- Still being in the object manager is the only thing worth asking at this
    -- moment; whether it is actually gatherable is settled ~1.2s later, and the
    -- next scan reads it then -- guarded by nodeCurrentlyLootable, where a
    -- wrong answer costs one tick.
    return 1.5   -- outlasts the ~0.6s loot window + the measured 0.4s re-arm
end

local function safeItemCount(itemId)
    if not itemId then return nil end
    local ok, n = pcall(GetItemCount, itemId)
    if ok then return tonumber(n) or 0 end
    return nil
end

-- Total item quantity across all bags (backpack 0..4 + reagent bag 5). A node-def
-- INDEPENDENT loot signal: herbs/ore stack and a node's expected-item-id list can
-- miss variant/bonus drops, so confirm_loot also just watches whether the bag
-- total went UP since the pre-gather snapshot. Returns nil if the bag API is
-- unreadable (never yields a false "gained").
local function bagTotalQty()
    local numSlots = C_Container and C_Container.GetContainerNumSlots
    local itemInfo = C_Container and C_Container.GetContainerItemInfo
    if not (numSlots and itemInfo) then return nil end
    local total, any = 0, false
    for bag = 0, 5 do
        local okS, slots = pcall(numSlots, bag)
        if okS and type(slots) == "number" and slots > 0 then
            for slot = 1, slots do
                local okI, cnt = pcall(function()
                    local i = itemInfo(bag, slot)
                    return (i and tonumber(i.stackCount)) or 0
                end)
                if okI and cnt then total = total + cnt; any = true end
            end
        end
    end
    return any and total or nil
end

-- Cooldown for a node we cast gather on but couldn't confirm loot for (bags full,
-- or a genuinely different item). Shorter than the 180s success ghost-TTL so a
-- bags-full node can come back once space clears, but long enough that we never
-- fly straight back to it (the 8s RECENT_TTL did -- the Sanguithorn re-visit bug).
local GATHERED_UNCONFIRMED_TTL = 60.0

local function nodeItemIds(nodeDef)
    if not nodeDef then return {} end
    if nodeDef.items then return nodeDef.items end
    if nodeDef.item then return { nodeDef.item } end
    return {}
end

-- ============================================================
-- CAST TRACKING -- THE ROOT CAUSE OF "no cast started after N attempts"
-- ============================================================
--
-- What this used to be:
--
--     if not AA.Unit or not AA.Unit.Casting then return false end
--
-- V1's AA.Unit is a full unit module and owns a Casting(). V2's AA.Unit is the
-- three-function compat shim in aa/core/compat.lua -- it defines Form (line
-- 169) and Power (line 207) and NOTHING ELSE. Measured on the live client:
--
--     AA.Unit=table   AA.Unit.Casting=nil
--
-- So isCastingNow() returned FALSE on its very first line, every single time,
-- for the entire life of this port. The consequences are the whole reported
-- bug:
--
--   * "confirm_cast" could never observe a cast starting, so it always timed
--     out after GATHER_CAST_START_TIMEOUT and re-fired ObjectInteract.
--   * The gather cast is LONGER than that timeout -- measured on this build:
--     Herb Gathering 1.3-1.4s, Midnight Mining 2.1s -- so each retry
--     re-interacted straight through the cast that was already running and
--     restarted it. Six attempts, six cancellations, zero herbs. That is
--     literally "its also not interacting with the herb": it was interacting
--     repeatedly, and cancelling itself each time.
--   * "wait_cast" and therefore "confirm_loot" were UNREACHABLE. Nothing in
--     this file has ever confirmed a gather via loot, because control never
--     got that far.
--
-- WHICH API. Measured, not assumed -- probe installed on the live client while
-- the owner gathered (agent bridge, 2026-08-04):
--
--   UNIT_SPELLCAST_* events   WORK, and carry a clean unit token + spellId:
--       317867.5  UNIT_SPELLCAST_START      u=player id=471013 Midnight Mining
--       317869.6  UNIT_SPELLCAST_SUCCEEDED  u=player id=471013 Midnight Mining
--       317869.6  UNIT_SPELLCAST_STOP       u=player id=471013 Midnight Mining
--       317895.9  UNIT_SPELLCAST_START      u=player id=32605  Herb Gathering
--       317897.2  UNIT_SPELLCAST_SUCCEEDED  u=player id=32605  Herb Gathering
--   UnitCastingInfo("player")  WORKS, returns a plain (non-Secret) name for
--       the full duration of the cast and nil when idle.
--   UnitChannelInfo("player")  WORKS (verified on a Convoke channel).
--   Direct access to the raw engine global is unavailable from
--       this scope. AA.Engine exposes the host-side engine handle.
--
-- CHOICE: UNIT_SPELLCAST_SUCCEEDED is the success signal, because it is the
-- cast bar COMPLETING -- exactly what the owner asked for -- and it is a
-- positive edge, so unlike "isCastingNow() went false" it can never be
-- confused with "the cast was cancelled". UnitCastingInfo/UnitChannelInfo stay
-- as the level/redundant "am I casting right now" poll (isCastingNow below),
-- which also covers a cast that began before we started watching.
--
-- Events are recorded by a passive frame: it only ever writes timestamps and
-- counters, never schedules anything and never acts, so it has no "kept going
-- after STOP" exposure (nothing here is a C_Timer continuation). The gather
-- state machine reads it and does all the deciding.
Gather.cast = {
    startAt = 0, startId = nil, startName = nil,
    doneAt  = 0, doneId  = nil,
    failAt  = 0, failId  = nil,
    stopAt  = 0, stopId  = nil,
    installed = false,
}

-- Cast events can carry Secret values under ForceTaint_Strong; the unit token
-- is a string compare and the spell id is numeric, both launderable exactly as
-- aa/systems/object_manager.lua:1339 already does for its own cast watcher.
function Gather.onCastEvent(ev, unit, _, spellId)
    local u = (AA.Unwrap and AA.Unwrap(unit)) or unit
    if u ~= "player" then return end
    local id = (AA.UnwrapNum and AA.UnwrapNum(spellId)) or tonumber(spellId)
    local C, now = Gather.cast, GetTime()
    if ev == "UNIT_SPELLCAST_START" or ev == "UNIT_SPELLCAST_CHANNEL_START" then
        C.startAt, C.startId = now, id
        local nm
        if id and C_Spell and C_Spell.GetSpellName then nm = C_Spell.GetSpellName(id) end
        C.startName = (AA.Unwrap and AA.Unwrap(nm)) or nm
    elseif ev == "UNIT_SPELLCAST_SUCCEEDED" then
        C.doneAt, C.doneId = now, id
    elseif ev == "UNIT_SPELLCAST_INTERRUPTED" or ev == "UNIT_SPELLCAST_FAILED"
        or ev == "UNIT_SPELLCAST_FAILED_QUIET" then
        C.failAt, C.failId = now, id
    elseif ev == "UNIT_SPELLCAST_STOP" or ev == "UNIT_SPELLCAST_CHANNEL_STOP" then
        -- STOP fires immediately AFTER a successful cast too, so it is only a
        -- failure signal when no SUCCEEDED for the same id preceded it -- the
        -- state machine makes that call, not this recorder.
        C.stopAt, C.stopId = now, id
    end
end

function Gather.installCastWatch()
    if Gather.cast.installed then return end
    local ok = pcall(function()
        local f = (Host and Host.CreateEventFrame and Host.CreateEventFrame("Frame"))
                  or CreateFrame("Frame")
        f:RegisterEvent("UNIT_SPELLCAST_START")
        f:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
        f:RegisterEvent("UNIT_SPELLCAST_STOP")
        f:RegisterEvent("UNIT_SPELLCAST_FAILED")
        f:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
        f:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
        f:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
        f:SetScript("OnEvent", function(_, ev, unit, castGUID, spellId)
            pcall(Gather.onCastEvent, ev, unit, castGUID, spellId)
        end)
        Gather.cast.frame = f
    end)
    Gather.cast.installed = ok and true or false
    if not ok then
        AA.Log:Warn(LOG, "Gather: could not install the cast watcher, falling back to UnitCastingInfo polling only.")
    end
end

-- Level "am I casting/channeling right now" read. Both natives measured
-- working on this build (see the block above); AA.SafeBool launders a Secret
-- return and defaults FALSE, so an unreadable tick reads "not casting" -- which
-- only ever costs a retry, never a false success (success is decided by the
-- SUCCEEDED edge, not by this).
local function isCastingNow()
    if AA.SafeBool(false, UnitCastingInfo, "player") then return true end
    if AA.SafeBool(false, UnitChannelInfo, "player") then return true end
    return false
end

-- Did a cast START (or is one visibly running) since `since`? Used by
-- confirm_cast to tell "the interact landed" from "the interact was dropped".
-- Every helper below tolerates a nil fence. A job could in principle reach
-- confirm_cast/wait_cast without having passed through the interact branch
-- that stamps job.castFence, and a nil-vs-number compare would throw straight
-- into gatherStepTick's error path and skip the node. A MISSING fence is read
-- as +infinity, i.e. "no recorded event is newer than it" -- so an unstamped
-- job falls back to the level isCastingNow() read and can never be handed a
-- fabricated success off some unrelated earlier cast.
function Gather.castStartedSince(since)
    if Gather.cast.startAt > (since or math.huge) then return true end
    return isCastingNow()
end

-- Did a cast COMPLETE since `since`? THE authoritative "we got it" signal.
-- `id` (optional) pins it to the spell we saw start, so a rotation instant
-- going off mid-gather can never be mistaken for the gather finishing.
function Gather.castCompletedSince(since, id)
    local C = Gather.cast
    if C.doneAt <= (since or math.huge) then return false end
    if id and C.doneId and C.doneId ~= id then return false end
    return true
end

-- Did the tracked cast get interrupted/cancelled since `since`? A STOP with no
-- SUCCEEDED for the same id counts (knockback, moved, mob hit).
function Gather.castInterruptedSince(since, id)
    local C = Gather.cast
    since = since or math.huge
    if C.failAt > since and (not id or not C.failId or C.failId == id) then return true end
    if C.stopAt > since and (not id or not C.stopId or C.stopId == id) then
        if C.doneAt >= C.stopAt and (not id or not C.doneId or C.doneId == id) then return false end
        return true
    end
    return false
end

-- Ends the current gather cycle: books the target key into Gather.recent
-- (whether or not we ended up with a live handle, so we never instantly
-- re-target the same spot) and returns the state machine to "idle" via a
-- short cooldown. Route Mode's line index is untouched -- it simply resumes
-- on its own next idle tick.
function finishGatherCycle(job, targetKey)
    -- Stamped FIRST, unconditionally: combatYieldTick reads this to tell
    -- "the gather that just ended" apart from "no job, still in transit".
    -- Every exit from a cycle goes through here, so every one is stamped.
    Gather.lastGatherEndedAt = GetTime()
    -- Every exit from a cycle clears the ground->flight escalation latch too.
    -- It is keyed to a node, so a stale one would only bite if that exact node
    -- came round again on a later lap -- but "came round again" is precisely
    -- what a route does, and re-flying a node the ground could reach by then is
    -- a silent regression. Cleared here rather than only on success.
    Gather._escalatedToFlight = nil
    local key = (job and job.handleKey) or targetKey
    if key then markRecent(key, GetTime(), Gather.regatherRecentTTL(job)) end
    -- Ending the cycle while still "moving" (a flight-leg/ground-hop abandon
    -- -- e.g. retryOrFail's depleted-node bail, or the moving-watchdog's
    -- "never arrived" unreachable-node bail) can leave a stale,
    -- never-completing nav session still nominally holding the character --
    -- Stop() cancels it and clearing RouteMode.lastMoveKey forces
    -- routeLineFollowTick to re-issue a fresh MoveTo to the next waypoint on
    -- the very next idle tick, instead of the bot silently standing at the
    -- abandoned spot forever (real bug: "depleted... abandoning node" with
    -- no further movement/flight logs after it). A normal successful gather
    -- always finishes this from "gathering" (nav already completed on
    -- arrival, nothing left to stop), so this never touches that
    -- already-working path.
    if Gather.state == "moving" then
        if HAVE_NAV then pcall(function() AA.Navigation:Stop() end) end
        if RouteMode then RouteMode.lastMoveKey = nil end
    end
    Gather.state = "cooldown"
    Gather.cooldownUntil = GetTime() + POST_GATHER_COOLDOWN
    Gather.targetKey = nil
    Gather.targetPos = nil
    Gather.targetName = nil
    Gather.targetId = nil
    Gather.movingSince = nil
    Gather.approachStartedAt = nil
    -- Re-divert budget is PER CYCLE, not per session: reset wherever the
    -- approach clock is, so a fresh node always gets its full allowance.
    Gather.redivertCount = 0
    if Gather.onTheWayReset then Gather.onTheWayReset() end
    Gather.movingReissues = 0
    Gather.approachMinDist = nil
    Gather.approachMinDistAt = nil
    Gather.job = nil
    -- Cycle is genuinely over (gathered, skipped, or failed out) - drop the
    -- pending-resume retry counter so it doesn't leak into some unrelated
    -- future node that happens to land on the same rounded position.
    Gather.pendingResumeKey = nil
    Gather.pendingResumeAttempts = 0
    -- Genuinely done with this node (success, deferred past NODE_RETRY_BUDGET,
    -- or depleted) -- release the combat-hold record too. This is the ONLY
    -- normal-flow place that clears Gather.heldNode; a combat interruption
    -- never reaches here (retryOrFail keeps retrying the SAME node while
    -- still within budget instead of calling this).
    Gather.heldNode = nil
end

-- Runs on arrival at a real node's position. Rescans for the live handle
-- nearby and -- if it's still there -- starts the interact/cast/loot
-- sub-machine against it. If it vanished in transit, the cycle ends
-- immediately so we move on (this, plus the detector never targeting
-- anything but a live handle in the first place, is the ghost-safety net).
local function beginGatherJob(targetKey)
    local now = GetTime()
    local bases = enabledBaseNames()
    local handle, matchedDef = nil, nil
    if HAVE_OM and AA.ObjectManager.gameobjects and (#bases > 0 or catchAllEnabled()) then
        local px, py, pz = safePlayerPos()
        local flying = isAirborne()
        local vertBelow = 350  -- hardcoded vertical scan (slider removed)
        local scanned = 0
        for _, entry in ipairs(AA.ObjectManager.gameobjects) do
            scanned = scanned + 1
            if scanned > SCAN_LOOP_CAP then
                warnOnce("scan_cap_arrival", "Arrival rescan hit the " .. SCAN_LOOP_CAP .. "-entry scan cap this pass.")
                break
            end
            if safeExists(entry) then
                local ex, ey, ez = safePos(entry)
                if ex and passesScanGate(px, py, pz, ex, ey, ez, GATHER_ARRIVAL_SCAN_RADIUS, vertBelow, flying) then
                    local def = matchNodeCandidate(entry, safeName(entry), bases)
                    -- Rich Soil with no seed to plant (or "Use Seeds" off) is not
                    -- a gatherable target at all -- see Gather.soilBlocked.
                    if Gather.soilBlocked(def) then def = nil end
                    if def then
                        -- Skip point 2/3: don't pick a ghost-blacklisted OR
                        -- persistently-blacklisted (cave) spot on the arrival
                        -- rescan either.
                        if not isGhostBlacklisted(ex, ey, ez, now)
                           and not isPersistentlyBlacklisted(ghostPosKey(ex, ey, ez)) then
                            -- Ghost-node FLAG filter, re-checked on arrival
                            -- (a node can tap out to another player between
                            -- detection and landing): skip it and keep
                            -- scanning for another live candidate nearby
                            -- instead of committing to a dead handle.
                            if isNodeDepleted(entry) then
                                AA.Log:Debug(LOG, "Gather: arrival rescan shows %s id=%s is already depleted or despawning (ghost node), skipping.",
                                    safeName(entry) or "node", tostring(safeId(entry)))
                                ghostBlacklist(ex, ey, ez, now, GATHERED_UNCONFIRMED_TTL)
                            else
                                handle, matchedDef = entry, def
                                break
                            end
                        end
                    end
                end
            end
        end
    end

    -- LANDED SHORT IS NOT "GONE" -- WALK TO IT.
    --
    -- Owner, 2026-08-06: "it landed no where near the node? we were like 10y
    -- away? once we land we should check, are we close to the node, close
    -- enough to interact? if yes.. interact.. if no... move closer using
    -- object manager XYZ?"
    --
    -- Exactly right, and the gap was a radius mismatch between two pieces that
    -- were each behaving correctly. The landed-short handoff fires up to 25 yd
    -- (LANDED_SHORT_HANDOFF) -- but the arrival rescan it hands to only looks
    -- GATHER_ARRIVAL_SCAN_RADIUS (8 yd) for a live node. Land 24 yd out and the
    -- handoff correctly says "walk the rest", the rescan correctly finds
    -- nothing 8 yd away, and the node is then reported GONE:
    --
    --   15:08:57 landed 24yd short of Tranquility Bloom -- handing off to walk-to-interact.
    --   15:08:57 arrived but node not found (gone, or landed short?) attempt=2/3
    --   15:09:01 deferring Tranquility Bloom after 3 failed attempts
    --
    -- A perfectly good node, twenty-four yards away, given up on three times.
    --
    -- So before declaring it gone, look for OUR node specifically -- by id,
    -- out to the same distance the handoff is willing to walk -- and if the
    -- object manager can still see it, take its live position and walk there.
    -- Widening the general rescan instead would have been wrong: that scan
    -- accepts ANY matching node, and at 25 yd it would happily swap targets
    -- to a different herb and call that success.
    if not handle and Gather.targetId and AA.ObjectManager
       and AA.ObjectManager.gameobjects then
        local ppx, ppy, ppz = safePlayerPos()
        local far = (Gather.LANDED_SHORT_HANDOFF or 25)
        if ppx then
            for _, entry in ipairs(AA.ObjectManager.gameobjects) do
                if safeExists(entry) and safeId(entry) == Gather.targetId
                   and not isNodeDepleted(entry) then
                    local ex, ey, ez = safePos(entry)
                    if ex then
                        local dx, dy = ppx - ex, ppy - ey
                        if ((dx * dx + dy * dy) ^ 0.5) <= far then
                            AA.Log:Debug(LOG,
                                "Gather: %s id=%s is %.0fyd away, not gone, walking to it.",
                                safeName(entry) or "node", tostring(Gather.targetId),
                                (dx * dx + dy * dy) ^ 0.5)
                            -- Refresh the target to the LIVE position before
                            -- walking: the position we flew to was read at
                            -- detection time and is what put us 24 yd out.
                            Gather.targetPos = { x = ex, y = ey, z = ez }
                            -- matchedDef MUST be set alongside handle. The
                            -- scan loop above always sets them as a pair, and
                            -- everything downstream reads nodeDef = matchedDef
                            -- for the item ids, the kind (soil plants rather
                            -- than interacts) and the variant precast. Setting
                            -- only the handle would have produced a job with a
                            -- nil def -- caught here rather than in game.
                            handle = entry
                            matchedDef = matchNodeCandidate(entry, safeName(entry), bases)
                            break
                        end
                    end
                end
            end
        end
    end

    if not handle then
        -- The flight/nav reported arrival (success), but no live node was
        -- found within the arrival-scan radius, and the wider by-id search
        -- above could not see it either -- so it really is gone rather than
        -- merely far. Bounded genuine failure at the ORIGINAL approach target
        -- (still sitting in Gather.targetPos here, since this function only
        -- overwrites it once a handle IS found, below) -- logs the reason and
        -- only defers (short temp blacklist) once NODE_RETRY_BUDGET is
        -- exhausted; below budget we simply try again on a later pass.
        if Gather.targetPos then
            retryOrFail(nil, Gather.targetPos.x, Gather.targetPos.y, Gather.targetPos.z,
                Gather.targetName, Gather.targetId, "arrived but node not found (gone, or landed short?)", targetKey)
        else
            finishGatherCycle(nil, targetKey)
        end
        return
    end

    -- matchedDef came straight from the NAME match, so it's correct even for
    -- a variant object id that isn't in HERB_NODES/ORE_NODES directly.
    local nodeDef = matchedDef
    local itemIds = nodeItemIds(nodeDef)
    local before = {}
    for _, id in ipairs(itemIds) do before[id] = safeItemCount(id) or 0 end
    local beforeTotal = bagTotalQty()   -- node-def-independent loot baseline (see confirm_loot)

    local handleKey = tostring(handle)

    -- Fix B: this is the moment we COMMIT to landing on this specific node --
    -- refresh Gather.targetPos/targetKey to the handle's own LIVE position
    -- (not the original flight-destination guess from startGatherApproach).
    -- If combat interrupts anywhere from here on (interact/cast/loot), the
    -- pendingResume captured by combatYieldTick will carry this precise
    -- live position, so the post-combat resume re-approaches and finishes
    -- THIS exact node instead of a stale/approximate spot.
    local hx0, hy0, hz0 = safePos(handle)
    if hx0 then
        Gather.targetPos = { x = hx0, y = hy0, z = hz0 }
        Gather.targetKey = handleKey
        Gather.targetName = safeName(handle) or (nodeDef and nodeDef.name)
        Gather.targetId = safeId(handle)
        -- Keep the combat-hold record (Gather.heldNode) in sync with the
        -- refined live position too -- a combat interruption from here on
        -- resumes against this precise spot, not the original approach guess.
        Gather.heldNode = { x = hx0, y = hy0, z = hz0, targetKey = handleKey,
                             name = Gather.targetName, id = Gather.targetId }
    end

    -- === ELITE AVOIDANCE, SECOND GATE (ON ARRIVAL) ======================
    --
    -- The gate in startGatherApproach is NOT ENOUGH, and shipping it alone was
    -- my mistake. Owner, minutes after 2.84.0 landed: "the bot just flew me
    -- right into a elite... Irradiant Thronmaw."
    --
    -- WHY THE COMMIT-TIME CHECK MISSES. It runs when we DECIDE to go, which is
    -- from up to 200yd away (the live-scan range) and further on a route detour.
    -- WoW streams objects by proximity: measured this session, the whole unit
    -- bucket was 21 entries and the gameobject bucket 9-36. An elite standing on
    -- a node 200yd away is simply NOT IN THE BUCKET yet, so Gather.eliteNear
    -- truthfully answers "nothing there" -- and we commit, fly the whole leg, and
    -- land on top of it.
    --
    -- The detector was verified in isolation (it found a mob by name, respected
    -- the radius, and restored cleanly). What was never verified was the TIMING,
    -- and that is the entire bug: a correct answer to a question asked too early.
    --
    -- So it is asked AGAIN here, on arrival, against the node's own live
    -- position. By this point we are standing at the node and everything near it
    -- is streamed, which is the first moment the question can actually be
    -- answered. Cheap: this runs once per gather, not per tick.
    --
    -- Blacklisted rather than retried. retryOrFail would send us straight back
    -- to the same node and the same elite; the ghost TTL lets a patrolling elite
    -- free the node again on its own, exactly as the commit-time gate does.
    if S:Get("avoid_elites") ~= false then
        local ex = hx0 or (Gather.targetPos and Gather.targetPos.x)
        local ey = hy0 or (Gather.targetPos and Gather.targetPos.y)
        local ez = hz0 or (Gather.targetPos and Gather.targetPos.z)
        local elite = ex and Gather.eliteNear(ex, ey, ez)
        if elite then
            AA.Log:Info(LOG, "Gather: abandoning %s id=%s on arrival, %s (elite) is within %dyd.",
                tostring(Gather.targetName or "node"), tostring(Gather.targetId or "?"),
                tostring(elite), Gather.ELITE_RADIUS)
            ghostBlacklist(ex, ey, ez, now, GATHERED_UNCONFIRMED_TTL)
            finishGatherCycle(nil, targetKey)
            return
        end
    end

    -- Overload/Lightfused: resolve this handle's variant ("lightfused",
    -- "wild", ..., or nil for base/lush/rich/seam/transplant/unknown) off the
    -- SAME id-first table detection already used (NODE_VARIANT_IDS) -- a
    -- function-local, not a new module-level local, per this chunk's
    -- 200-local ceiling. See Gather.nextSubAfterApproach/lfCirclesTick below
    -- for what actually consumes it (Phase 1: lightfused only).
    local variant
    do
        local vid = safeId(handle)
        local v = vid and NODE_VARIANT_IDS[vid]
        variant = v and v.variant
    end

    Gather.state = "gathering"
    Gather.job = {
        handle = handle,
        handleKey = handleKey,
        nodeDef = nodeDef,
        itemIds = itemIds,
        before = before,
        beforeTotal = beforeTotal,
        targetKey = targetKey,
        sub = "approach",
        subAt = GetTime(),
        interactAttempts = 0,
        variant = variant,
    }

    -- NODEFLAGS diagnostic (default OFF -- see systems/object_inspector.lua
    -- Inspector.nodeFlagProbe / DumpDescriptors / DiffDescriptors, toggled via
    -- /aanodeflags). Snapshot this node's raw descriptors BEFORE we ever
    -- interact with it -- diffed against an AFTER snapshot once the gather is
    -- CONFIRMED (see the confirm_loot branch below) to empirically find the
    -- depleted flag/offset on this build. pcall-guarded end to end; any probe
    -- failure just means no flagsBefore, gathering is entirely unaffected.
    if AA.Inspector and AA.Inspector.nodeFlagProbe and handle then
        local flagsOk, flagsDump = pcall(function() return AA.Inspector:DumpDescriptors(handle) end)
        if flagsOk and flagsDump then
            Gather.job.flagsBefore = flagsDump
        else
            AA.Log:Debug(LOG, "Node flags probe: the before-dump failed or was unreadable: %s", tostring(flagsDump))
        end
    end
end

-- ============================================================
-- Rich Soil (kind == "soil") seed-planting path -- owner's own description,
-- verbatim: "we stand next to Rich Soil, and USE the seed in the bag,
-- that's it. Then the plant grows, near instantly, then we gather the
-- plant, carry on." No targeting/reticle/ground-click at all -- just
-- UseItem, a short poll, then the EXISTING interact/confirm_cast/wait_cast
-- machinery harvests whatever grew. See the "plant"/"wait_plant" sub-states
-- in gatherStepTickInner below, and the soil branch in "confirm_loot".
--
-- Hung off Gather (function Gather.xxx, not `local function`) rather than
-- new file-scope locals -- this file is at PUC-Lua 5.1's 200-local
-- main-chunk ceiling -- exactly like Gather.findLiveGameobjectNear /
-- Gather.isFailedNodeConfirmedDepleted above. Each of these gets its OWN
-- (small) upvalue budget separate from gatherStepTickInner's, which only
-- ever calls through "Gather" (already one of its upvalues via
-- Gather.flagProbe) -- so none of this adds a single upvalue to that
-- already-large function.
-- ============================================================

-- PRE-FLIGHT gate for Rich Soil (owner: "if the toggle is ON we should ONLY go
-- to rich soil IF the user has seeds in bags... otherwise we skip soil, no
-- point wasting time"). A Rich Soil is worthless without a seed to plant, so a
-- seedless bot must never even DIVERT to one -- checking at arrival would mean
-- a full flight there to then bail. Consulted by every node-SELECTION site
-- (beginGatherJob's arrival rescan, findOpportunisticNode's divert, gatherTick's
-- live scan); deliberately NOT consulted by espTick, so Rich Soil still draws
-- its purple line/label while you're out of seeds -- drawing costs no time.
-- Seeds drop from normal herb nodes, so the route restocks them by itself and
-- soil comes back into rotation on its own.
function Gather.soilSkipReason()
    if S:Get("use_seeds") == false then return "Use Seeds is off" end
    if not Gather.pickAvailableSeed(NODE_DEF_BY_KEY.soil_rich and NODE_DEF_BY_KEY.soil_rich.items) then
        return "no seeds in bags"
    end
    return nil -- plantable: soil is eligible
end

-- True when this candidate is a Rich Soil we should NOT commit to right now.
-- Fail-open on an unreadable def (nil kind -> not soil -> never blocks a herb/ore).
-- ALWAYS ON, no toggle (owner, 2026-08-05: "stay in current zone does not need
-- a toggle, this should always be true ... remove all these toggles and ensure
-- they are all true by default"). The checkbox and its S:Get gate are gone; the
-- only remaining escape is the fail-open path below, which is about not being
-- ABLE to answer rather than about being asked not to.

-- === ELITE AVOIDANCE ====================================================
--
-- Owner directive 2026-08-04: "lets add a setting to now avoid elites please".
--
-- Returns the NAME of a hostile-or-neutral, living elite standing within
-- ELITE_RADIUS of (x,y,z), or nil. Name rather than a boolean so the skip line
-- can say what it dodged -- "skipped, elite nearby" is not a diagnosable log.
--
-- WHAT COUNTS AS AN ELITE. classification is read straight off the engine's object
-- table (measured live: "normal", "minus", and the elite family). "minus" is a
-- trivial mob and is deliberately NOT avoided.
--
-- REACTION <= 4 INCLUDES NEUTRAL, on purpose. A neutral elite will not attack
-- while you walk past, but gathering next to one is how you get pulled by a
-- stray AoE or a pathing bump -- and the whole point of the setting is not being
-- in that spot. Friendly elites (5+) are ignored: a city guard is not a threat.
--
-- Table fields, not module locals -- this chunk is at PUC-Lua 5.1's 200-local
-- ceiling and adding one more stops it compiling.
-- === EARLY RE-DIVERT (T5) ===============================================
--
-- Owner 2026-08-05, after being shown that the gatherer does no re-diverting
-- at all: "yes!! do that!!"
--
-- The investigation found a HARD COMMIT LOCK, not a thrash problem: the scan
-- paths are unreachable unless Gather.state == "idle", so once a node is
-- committed nothing can switch away from it. That is safe but wasteful -- spot a
-- node 30yd away two seconds into a 300yd flight and it is ignored for the whole
-- leg, then flown back to afterwards.
--
-- So the lock is RELAXED, narrowly, with the two guards that stop a relaxation
-- becoming the oscillation the original lock was protecting against:
--
--   MIN_GAIN  the new node must be meaningfully closer, not marginally. This is
--             also what makes a switch CHAIN terminate: every switch strictly
--             reduces distance-to-target by at least this much, so the sequence
--             is monotonic and bounded by the map, not by luck.
--   MAX_COMMIT_SECS  only switch EARLY. Past this we have sunk real travel into
--             the current node and abandoning it wastes more than it saves.
--             Gather.approachStartedAt is the right clock: it is stamped on a
--             genuinely new commit and deliberately NOT touched by same-node
--             watchdog re-issues, so a re-issued approach cannot silently
--             reopen the window.
--   MAX_PER_CYCLE  belt and braces. MIN_GAIN already bounds the chain; this
--             makes the bound obvious and observable rather than an argument.
--
-- ALWAYS ON, no toggle (owner, 2026-08-05). The guards below are the control
-- surface; a checkbox on top of them was one dial too many.
--
-- NEVER applies once a job is committed (Gather.state == "gathering"). This runs
-- only in the "moving" branch, where Gather.job is still nil by construction, so
-- the "stick to the committed node" contract and the combat-yield freeze are
-- both untouched.
Gather.REDIVERT_MIN_GAIN_YD     = 40    -- yd the new node must beat the current one by
Gather.REDIVERT_MAX_COMMIT_SECS = 3.0   -- s: only switch this early into an approach
Gather.REDIVERT_MAX_PER_CYCLE   = 3     -- hard cap on switches before the node is gathered

function Gather.ReDivertAllowed(now)
    if Gather.state ~= "moving" then return false end     -- never mid-job
    if Gather.job then return false end                   -- belt: job implies committed
    if (Gather.redivertCount or 0) >= Gather.REDIVERT_MAX_PER_CYCLE then return false end
    local started = Gather.approachStartedAt
    if not started then return false end
    return (now - started) < Gather.REDIVERT_MAX_COMMIT_SECS
end

-- === GATHER NODES ON THE WAY (2026-11-08) ================================
--
-- User: "Mine/collect the closest ore/herb if they appear on the way. Now
-- it's targeting one ore/herb and running to it, ignoring the nearest
-- ore/herb on the way." The early re-divert above only looks during the
-- first REDIVERT_MAX_COMMIT_SECS, so a node that comes into view later in a
-- long walk was run past and walked back to afterwards.
--
-- Rule (Gather.onTheWayDecide, PURE): while walking to a committed node T,
-- switch to candidate C when ALL of
--   * C lies AHEAD on the straight line player -> T (projection 0 < t < |PT|)
--     and within `width` yd of it (setting on_the_way_width, 0 = off);
--   * C is at most ONTHEWAY_RATIO of the remaining distance (|PC| <= 0.8|PT|)
--     AND at least ONTHEWAY_MIN_GAIN_YD closer (|PT| - |PC| >= 10);
--   * at least ONTHEWAY_MIN_INTERVAL s since the last such switch, fewer than
--     ONTHEWAY_MAX_PER_CYCLE switches this cycle, and C is not a node this
--     cycle already switched AWAY from.
-- No flip-flop: every switch strictly shortens the distance to the target by
-- >= 10yd, so the old target (farther) can never qualify against the new one;
-- the "left" set and the per-cycle cap make that bound explicit. T itself is
-- not blacklisted -- once C is gathered the normal scan picks T up again.
--
-- WALKED approaches only (not Gather.approachIsFlight): a mid-leg flight
-- switch would cut into a dive/flare, and retail's early re-divert already
-- covers flight. Candidates come from findOpportunisticNode, so every gate
-- (enabled lists, blacklists, depleted flags, height/busy skips, caves) is
-- inherited; elites are re-checked by startGatherApproach on the new key.
Gather.ONTHEWAY_WIDTH_DEFAULT  = 15    -- yd either side of the line (slider default)
Gather.ONTHEWAY_RATIO          = 0.8   -- new node <= this fraction of the remaining distance
Gather.ONTHEWAY_MIN_GAIN_YD    = 10    -- and at least this many yd closer
Gather.ONTHEWAY_MIN_INTERVAL   = 3.0   -- s between two on-the-way switches
Gather.ONTHEWAY_MAX_PER_CYCLE  = 4     -- switches before a node is gathered
Gather.ONTHEWAY_SCAN_SECS      = 0.5   -- s between scans while walking
Gather.onTheWayState = { lastAt = nil, count = 0, left = {} }

-- PURE. p/t/c = { x, y } (player, current target, candidate; c.key optional).
-- st = { lastAt, count, left = { [key] = true } }. -> true, info | false, why.
-- info = { dCur, dNew, lateral, along, detour }.
function Gather.onTheWayDecide(p, t, c, width, st, now)
    width = tonumber(width)
    if not width or width <= 0 then return false, "off" end
    if type(p) ~= "table" or type(t) ~= "table" or type(c) ~= "table" then return false, "no position" end
    local px, py, tx, ty, cx, cy = p.x, p.y, t.x, t.y, c.x, c.y
    if type(px) ~= "number" or type(py) ~= "number" or type(tx) ~= "number"
       or type(ty) ~= "number" or type(cx) ~= "number" or type(cy) ~= "number" then
        return false, "no position"
    end
    st = st or {}
    if c.key ~= nil and st.left and st.left[c.key] then return false, "left this cycle" end
    if (st.count or 0) >= (Gather.ONTHEWAY_MAX_PER_CYCLE or 4) then return false, "cap" end
    if st.lastAt and now and (now - st.lastAt) < (Gather.ONTHEWAY_MIN_INTERVAL or 3) then
        return false, "too soon"
    end
    local ux, uy = tx - px, ty - py
    local dCur = (ux * ux + uy * uy) ^ 0.5
    if dCur < 1 then return false, "at target" end
    local vx, vy = cx - px, cy - py
    local dNew = (vx * vx + vy * vy) ^ 0.5
    local along = (vx * ux + vy * uy) / dCur
    if along <= 0 then return false, "behind" end
    if along >= dCur then return false, "beyond target" end
    local lateral = math.abs(vx * uy - vy * ux) / dCur
    if lateral > width then return false, "off the path" end
    if dNew > dCur * (Gather.ONTHEWAY_RATIO or 0.8) then return false, "not closer enough" end
    if (dCur - dNew) < (Gather.ONTHEWAY_MIN_GAIN_YD or 10) then return false, "not closer enough" end
    local wx, wy = tx - cx, ty - cy
    local detour = dNew + (wx * wx + wy * wy) ^ 0.5 - dCur
    return true, { dCur = dCur, dNew = dNew, lateral = lateral, along = along, detour = detour }
end

function Gather.onTheWayReset()
    local st = Gather.onTheWayState
    st.lastAt, st.count, st.left = nil, 0, {}
    Gather.onTheWayScanAt = nil
end

Gather.ELITE_RADIUS = 40   -- yd from the NODE, not from the player

Gather.ELITE_CLASSES = {
    elite     = true,
    rareelite = true,
    worldboss = true,
}

function Gather.eliteNear(x, y, z)
    if not HAVE_OM then return nil end
    local units = AA.ObjectManager and AA.ObjectManager.units
    if type(units) ~= "table" then return nil end
    if type(x) ~= "number" or type(y) ~= "number" then return nil end

    local r2 = Gather.ELITE_RADIUS * Gather.ELITE_RADIUS
    local scanned = 0
    for _, e in ipairs(units) do
        scanned = scanned + 1
        if scanned > SCAN_LOOP_CAP then break end
        -- One pcall for the whole read: every field here can be a Secret Value
        -- under ForceTaint_Strong, and a bare compare on one throws.
        local cls, reaction, dead, ux, uy, uz
        pcall(function()
            cls, reaction, dead = e.classification, e.reaction, e.dead
            ux, uy, uz = e.x, e.y, e.z
        end)
        if Gather.ELITE_CLASSES[cls] and not dead
                and type(reaction) == "number" and reaction <= 4
                and type(ux) == "number" and type(uy) == "number" then
            local dx, dy = ux - x, uy - y
            -- Vertical term only when the unit's z is readable, so a missing z
            -- degrades to a horizontal check rather than silently passing.
            local dz = (type(uz) == "number" and type(z) == "number") and (uz - z) or 0
            if (dx * dx + dy * dy + dz * dz) <= r2 then
                local nm
                pcall(function() nm = e.name end)
                return (type(nm) == "string" and nm ~= "") and nm or "elite"
            end
        end
    end
    return nil
end

-- Same diagnostic purpose as the ZoneLeash and Consumable exports: Gather is a
-- file-local in a 6000-line chunk and eliteNear/state/blacklists cannot
-- otherwise be questioned from tools/agent.ps1.
--
-- DECLARED HERE, not up beside the other two exports -- that spot is ~100 lines
-- ABOVE `local Gather`, so the name would have compiled as a global read and
-- exported nil. That is precisely the objPtr bug fixed in 2.82.1, caught this
-- time by checking before shipping rather than after.
AA._HerbMinerGather = Gather

function Gather.soilBlocked(nodeDef)
    if not nodeDef or nodeDef.kind ~= "soil" then return false end
    return Gather.soilSkipReason() ~= nil
end

-- Whichever seed id from `itemIds` (soil_rich's node-def .items list,
-- 237497 Resilient Seed then 237498 Glowing Resilient Seed) we actually
-- have in bags right now -- first match wins. nil if we have neither.
function Gather.pickAvailableSeed(itemIds)
    for _, id in ipairs(itemIds or {}) do
        local cnt = safeItemCount(id)
        if cnt and cnt > 0 then return id end
    end
    return nil
end

-- AA.Actions:UseItem is NAME-based (UseItemByName under the hood), not
-- id-based -- resolve the seed's locale item name via GetItemInfo. Returns
-- nil (never throws) if the item's info isn't cached client-side yet this
-- tick; the caller just tries again next tick rather than spinning on it.
function Gather.safeItemName(itemId)
    if not itemId then return nil end
    local ok, name = pcall(GetItemInfo, itemId)
    if ok and type(name) == "string" and name ~= "" then return name end
    return nil
end

-- Finds the plant that grew from the seed: scans gameobjects for a live
-- handle within RICH_SOIL_PLANT_SCAN radius of the soil that ISN'T the soil
-- itself, skipping ghost/persistently-blacklisted spots, preferring one
-- that isn't depleted (per isNodeDepletedInner, via the guarded isNodeDepleted
-- wrapper -- same fail-open contract as every other use of it in this file).
-- Falls back to a depleted-looking candidate only if nothing fresher is
-- found (better than reporting nothing at all). Returns nil if nothing has
-- grown yet this poll (NOT a failure -- wait_plant just polls again).
--
-- On finding it, logs the plant's name+id at Info -- THE DELIVERABLE: we
-- deliberately do not know this id ahead of time (a previous feature
-- shipped on guessed ids and had to be reverted twice), so this is how the
-- owner reports it back.
function Gather.findGrownPlant(soilHandle, hx, hy, hz, now)
    if not HAVE_OM or not AA.ObjectManager.gameobjects then return nil end
    local soilKey = tostring(soilHandle)
    local candidate, candidateDepleted
    local scanned = 0
    for _, entry in ipairs(AA.ObjectManager.gameobjects) do
        scanned = scanned + 1
        if scanned > SCAN_LOOP_CAP then break end
        local obj = entry
        if obj and tostring(obj) ~= soilKey and safeExists(obj) then
            local ex, ey, ez = safePos(obj)
            if ex then
                local ok, dist = pcall(function()
                    local dx, dy, dz = ex - hx, ey - hy, ez - hz
                    return (dx * dx + dy * dy + dz * dz) ^ 0.5
                end)
                if ok and dist and dist <= 8 then -- RICH_SOIL_PLANT_SCAN_RADIUS (yd)
                    if not isGhostBlacklisted(ex, ey, ez, now)
                       and not isPersistentlyBlacklisted(ghostPosKey(ex, ey, ez)) then
                        if isNodeDepleted(obj) then
                            candidateDepleted = candidateDepleted or obj
                        else
                            candidate = obj
                            break
                        end
                    end
                end
            end
        end
    end
    local plant = candidate or candidateDepleted
    if plant then
        AA.Log:Info(LOG, "Rich Soil: a plant grew, name '%s' id %s (please report this id).",
            tostring(safeName(plant) or "?"), tostring(safeId(plant) or "?"))
    end
    return plant
end

-- Soil-path harvest confirmation (see the "confirm_loot" soil branch below):
-- the normal bag-delta/bagTotalQty checks watch job.itemIds, which for
-- soil_rich are the SEED ids we just consumed to grow this plant (only ever
-- goes DOWN, never up) -- we don't know the grown plant's actual yield
-- item(s) at all, so those checks would never fire for this path. Confirm
-- instead directly on the plant handle: gone (picked up/despawned) or its
-- depleted flag now set. No handle at all -> nothing left to confirm ->
-- treat as done rather than hang.
function Gather.soilHarvestConfirmed(handle)
    if handle == nil then return true end
    if not safeExists(handle) then return true end
    return isNodeDepleted(handle)
end

-- ============================================================
-- Overload / Lightfused + Voidbound + Primal + Wild -- PHASE 1 shipped
-- Lightfused, PHASE 2 added Voidbound, PHASE 3 adds Primal and Wild.
-- Everything below is hung off Gather (function Gather.xxx, not `local
-- function`) for the same reason as Gather.findGrownPlant/
-- soilHarvestConfirmed above: each gets its OWN small upvalue budget
-- instead of adding to gatherStepTickInner's already-large one, and none of
-- it costs a new module-level local (this chunk is near PUC-Lua 5.1's
-- 200-local ceiling).
--
-- Sequence (see Gather.nextSubAfterApproach for the entry gate):
--   Lightfused, overload ON + spell ready -> "lf_precast" (cast Overload) ->
--       "lf_circles" phase=pre (~10 Blooming Bursts, best-effort) ->
--       "interact" (normal gather, unchanged machinery) -> on confirmed
--       loot, "lf_circles" phase=post (~2 more) -> finish
--   Lightfused, overload OFF (or spell on cooldown, or mid-approach
--       toggle-off) -> straight to "interact" -> on confirmed loot,
--       "lf_circles" phase=post (~2) -> finish
--   Voidbound/Primal, overload ON + spell ready -> "overload_precast" (cast
--       Overload -- Voidbound spawns extra normal herb/ore nodes right next
--       to the player, Primal channels a self-damaging spell that summons
--       Motes of Primal Energy, UNVERIFIED as a recognized gather object --
--       see this function's primal branch) -> "interact" (gather the
--       ORIGINAL node, unchanged machinery) -> finish. NO dedicated sweep
--       phase for the spawned objects -- see Gather.overloadPrecastTick's
--       header for why the EXISTING opportunistic detector already collects
--       them once Gather.state returns to "idle" (verified for Voidbound's
--       real gather nodes; unverified whether Primal's Motes are the same
--       kind of object at all).
--   Wild, ALL of: toggle ON (defaults OFF, opt-in) + Gather.rotationLoaded()
--       + spell ready -> "overload_precast" (cast Overload, which starts a
--       DUEL with the Avatar of Nalorakk) -> "interact" (gather the
--       ORIGINAL node) -> finish. The duel itself is NOT plugin-driven --
--       the existing combatYieldTick freezes gatherStepTick the instant
--       UnitAffectingCombat flips true (same as any other combat
--       interruption) and the player's already-loaded rotation fights it;
--       resume/gather/sweep afterward is the SAME generic flow as
--       Voidbound/Primal. See this function's wild branch for why ANY guard
--       failing means "gather normally, never duel" -- no plugin-side
--       combat is ever added.
--   Voidbound/Primal/Wild, overload OFF (or spell on cooldown, or -- Wild
--       only -- no rotation loaded, or mid-approach toggle-off) -> straight
--       to "interact" -> finish, exactly as any ordinary node.
-- ============================================================

-- Overload has a real (~1hr) cooldown, refunded per-gather of that node kind
-- -- usually ready, but MUST be checked: firing it on cooldown wastes the
-- interact and would still run whatever precast sequence follows for a cast
-- that never landed (Lightfused's 10-circle PRE phase; Voidbound/Primal's
-- spawn; Wild's duel). Routes through AA.Spells' own secretunwrap-laundered
-- cooldown reader (systems/spell.lua GetCooldownInfo/IsOnCooldown -- the same
-- unwrap-safe path every other cooldown check in this engine uses), never a
-- raw Unlock(GetSpellCooldown) here; C_Spell.GetSpellCooldown accepts a
-- numeric spell id directly, same as a name. Fails OPEN (ready=true) in TWO
-- cases: AA.Spells itself unavailable (defensive only -- it's a core system
-- that always loads), OR the cooldown-read pcall itself errors -- the latter
-- is a genuine read failure, not an expected path, so it's logged at Debug
-- rather than silently assumed (fully-back-or-fail-loud: a failure must be
-- visible, even though the fail-open DIRECTION here is deliberate -- better
-- to attempt a cast that turns out to still be on cooldown than to silently
-- skip Overload forever on an unreadable cooldown). A successful read
-- reporting "on cooldown" is authoritative and skips the overload, per spec.
-- Shared by every Overload variant (any spell id) -- was Gather.lfOverloadReady
-- in Phase 1, generalized in Phase 2.
function Gather.overloadReady(spellId)
    if not spellId then return false end
    if not (AA.Spells and AA.Spells.IsOnCooldown) then return true end
    local ok, onCd = pcall(function() return AA.Spells:IsOnCooldown(spellId) end)
    if not ok then
        AA.Log:Debug(LOG, "Overload: the cooldown read failed for spell %s, assuming ready.", tostring(spellId))
        return true
    end
    return not onCd
end

-- Wild's hard guard: "a combat rotation is loaded and will actually fire" --
-- required before EVER starting the Avatar duel (a duel with nothing to
-- fight it back is a guaranteed loss the owner explicitly wants blocked).
-- Investigated (Phase 3 design question) what a dependable "rotation
-- loaded" signal looks like from code: AA.Combat:GetRotation() (systems/
-- spell.lua's sibling systems/combat.lua) returns Combat._rotation, the
-- exact same table Combat:update's own OOC-pull decision gates on
-- ("#self._rotation > 0 -- Out of combat with a rotation loaded: pull
-- nearest hostile", combat.lua ~line 3025) -- i.e. this is the SAME
-- criterion the engine's own combat system already trusts to decide "a
-- rotation exists and will drive fights", not a bespoke check invented for
-- Wild. Combat:update ticks independently of which downloadable script is
-- active (confirmed: the gather plugin's own setNoPull merely tells Combat
-- not to PROACTIVELY pull, it doesn't stop Combat ticking or fighting back
-- once something engages the player), so this signal is live and accurate
-- at the moment Wild's precast checks it. NOTE this only confirms a
-- rotation is LOADED and will be GIVEN THE CHANCE to fight -- it cannot
-- confirm the rotation will actually WIN the duel (per the owner: "the
-- rotation must win the duel" is an assumption, not something this file can
-- verify). Fails CLOSED (false) on any missing API/thrown error -- unlike
-- Gather.overloadReady's deliberate fail-open, a "can't tell" answer here
-- must never be read as "safe to duel".
function Gather.rotationLoaded()
    if not (AA.Combat and AA.Combat.GetRotation) then return false end
    local ok, rot = pcall(function() return AA.Combat:GetRotation() end)
    if not ok or type(rot) ~= "table" then return false end
    return #rot > 0
end

-- Shared "is Overload actually castable right now" check + sub-state pick
-- for every "cast Overload -> gather normally, existing systems handle the
-- aftermath" variant (Voidbound/Primal always; Wild only after its extra
-- hard guards in Gather.nextSubAfterApproach already passed). Returns
-- "overload_precast" (having stashed job.overloadSpellId/overloadLabel) when
-- the spell is off cooldown, else "interact" (gather the node normally, no
-- overload this time) after logging why.
function Gather.tryOverloadPrecast(job, variantKey, label, kind)
    local row = OVERLOAD_SPELLS[variantKey]
    local spellId = row and row[kind]
    if Gather.overloadReady(spellId) then
        job.overloadSpellId = spellId
        job.overloadLabel = label
        -- The VARIANT, not just the spell. combatYieldTick has to tell a Wild
        -- duel (combat we started on purpose, which must be fought at the node)
        -- apart from incidental combat (which we push through to finish a short
        -- cast). Only the variant key carries that, and it was not being stored
        -- at all -- the duel check added on 2026-08-04 read a field nothing
        -- wrote, so it silently never fired.
        job.overloadVariant = variantKey
        return "overload_precast"
    end
    AA.Log:Debug(LOG, "%s: Overload is on cooldown, gathering %s normally.",
        label, (job.nodeDef and job.nodeDef.name) or safeName(job.handle) or "node")
    return "interact"
end

-- Decides the sub-state right after the "approach" gap closes (or can't be
-- measured this tick, the existing "just try the interact" fallback) --
-- called from BOTH spots gatherStepTickInner used to hardcode
-- plant-or-interact. Rich Soil (unchanged) plants a seed first.
-- job.overloadPrecastDone (shared across every variant -- a job only ever
-- has ONE job.variant, so at most one branch below can ever apply to it)
-- guards this from re-deciding/re-casting if a combat interruption rolls
-- job.sub back to "approach" (see combatYieldTick's wait_cast/confirm_cast
-- rollback) after the precast decision already ran once for this job.
function Gather.nextSubAfterApproach(job)
    if job.nodeDef and job.nodeDef.kind == "soil" then return "plant" end
    if job.overloadPrecastDone then return "interact" end
    local kind = (job.nodeDef and job.nodeDef.items) and "ore" or "herb"

    if job.variant == "lightfused" and S:Get("enable_lightfused") ~= false then
        job.overloadPrecastDone = true
        local row = OVERLOAD_SPELLS.lightfused
        local spellId = row and row[kind]
        if Gather.overloadReady(spellId) then
            job.lfOverloadSpellId = spellId
            return "lf_precast"
        end
        AA.Log:Debug(LOG, "Lightfused: Overload is on cooldown, gathering %s normally.",
            (job.nodeDef and job.nodeDef.name) or safeName(job.handle) or "node")
        return "interact"
    end

    if job.variant == "voidbound" and S:Get("enable_voidbound") ~= false then
        job.overloadPrecastDone = true
        return Gather.tryOverloadPrecast(job, "voidbound", "Voidbound", kind)
    end

    -- Primal: same shape as Voidbound (cast -> gather original -> existing
    -- detector sweeps whatever Overload summoned). UNVERIFIED from code:
    -- whether "Motes of Primal Energy" are a standard gatherable GameObject
    -- (type=50, GAMEOBJECT_TYPE_GATHERING_NODE -- see isCatchAllGatheringNode/
    -- NODE_VARIANT_IDS/matchNodeCandidate above) that the opportunistic
    -- detector will actually recognize, the same way Voidbound's spawned
    -- nodes were CONFIRMED to be plain herb/ore nodes (Phase 2). If Motes
    -- are a different object type/subtype (a loot-only prop, a unit, a
    -- different gameobject subtype entirely), the detector will simply
    -- never see them and they'll be left ungathered -- this is the #1 thing
    -- to verify in-game per the owner.
    if job.variant == "primal" and S:Get("enable_primal") ~= false then
        job.overloadPrecastDone = true
        return Gather.tryOverloadPrecast(job, "primal", "Primal", kind)
    end

    -- Wild: HARD guards, ALL required, else gather normally and NEVER cast --
    -- overloading a Wild node challenges the Avatar of Nalorakk to a duel;
    -- casting with no way to confirm something will fight it back is exactly
    -- what the owner ruled out. enable_wild defaults FALSE (opt-in, unlike
    -- the other three) and is checked with a strict `== true` (not the
    -- fail-open `~= false` every other variant uses) -- an unreadable/nil
    -- toggle read must NEVER be treated as "on" here.
    if job.variant == "wild" and S:Get("enable_wild") == true then
        job.overloadPrecastDone = true
        if not Gather.rotationLoaded() then
            AA.Log:Warn(LOG, "Wild: no combat rotation is loaded, so not dueling the Avatar of Nalorakk. Gathering %s normally.",
                (job.nodeDef and job.nodeDef.name) or safeName(job.handle) or "node")
            return "interact"
        end
        return Gather.tryOverloadPrecast(job, "wild", "Wild", kind)
    end

    return "interact"
end

-- Fire-and-forget cast (best-effort, matches the rest of this sequence) --
-- Overload is reported (owner) as an instant/self-buff at the node, not a
-- channel, so this doesn't wait on a cast-bar/GCD confirmation the way the
-- real gather interact does. `label` is only for the log line. Shared by
-- every Overload variant -- was Gather.lfCastOverload in Phase 1, generalized
-- in Phase 2.
function Gather.castOverload(spellId, label)
    if not spellId then return false end
    -- Host.Unlock with the Host's CastSpellByID, resolved at call time -- never the
    -- bare global Unlock (ban risk) and never a bare-call fallback.
    local H = AA.Host
    if not (H and type(H.Unlock) == "function" and type(H.CastSpellByID) == "function") then
        AA.Log:Debug(LOG, "%s: Overload refused, no Host.Unlock / Host.CastSpellByID.", label or "Overload")
        return false
    end
    local ok = pcall(H.Unlock, H.CastSpellByID, spellId)
    AA.Log:Debug(LOG, "%s: cast Overload (spell %s), %s.", label or "Overload", tostring(spellId), ok and "sent" or "failed")
    return ok and true or false
end

-- "lf_precast" sub-state: brief settle (reuses isConfirmedGrounded -- bounded
-- to 3s, never hangs) so the cast doesn't fire mid-landing-bounce, cast
-- Overload once, hold a short beat for it to actually land, then hand off to
-- the PRE circle phase.
function Gather.lfPrecastTick(job, now)
    if not job.lfCastAt then
        if not isConfirmedGrounded() and (now - job.subAt) < 3.0 then
            return
        end
        Gather.castOverload(job.lfOverloadSpellId, "Lightfused")
        job.lfCastAt = now
        return
    end
    if (now - job.lfCastAt) < 0.5 then return end
    Gather.lfEnterCircles(job, now, "pre")
end

-- "overload_precast" sub-state: shared by every "cast Overload -> gather the
-- ORIGINAL node normally, let existing systems handle the aftermath"
-- variant (Voidbound, Primal, and Wild once its extra hard guards already
-- passed). Same brief grounded settle as lf_precast, cast once via
-- job.overloadSpellId/job.overloadLabel (set by
-- Gather.nextSubAfterApproach/tryOverloadPrecast), hold a short beat, then
-- hand off straight to "interact" -- NO dedicated sweep/duel-outcome phase.
--
-- Investigated (Phase 2 design question, still holds for Primal/Wild here)
-- whether the EXISTING opportunistic detector already handles whatever
-- Overload spawns/leaves behind, rather than duplicating the Lightfused
-- circle-phase machinery: for Voidbound, YES, CONFIRMED -- findOpportunisticNode
-- (called every idle tick, BEFORE Route Mode's line-follow -- see gatherTick,
-- "the opportunistic detector always wins over the line") scans the ENTIRE
-- AA.ObjectManager.gameobjects list (sorted nearest-first) out to
-- GATHER_DETECT_RADIUS=300yd for ANY enabled node matching
-- matchNodeCandidate (id-first via NODE_VARIANT_IDS, exactly like Voidbound's
-- spawned nodes) that isn't ghost-/persistently-blacklisted or in
-- Gather.recent; the spawned nodes are brand-new handles at a DIFFERENT
-- position than the original (the only spot ghostBlacklist stamps on
-- confirm_loot) and standing-distance from the player when the original
-- finishes, so they're the very first candidate the nearest-first scan
-- returns, ~POST_GATHER_COOLDOWN (0.25s) later. For Primal's Motes and
-- Wild's post-duel gather objects this is UNVERIFIED (Primal: might not be
-- gatherable GameObjects at all, see nextSubAfterApproach's primal branch;
-- Wild: mob id/duel-outcome signal/whether "corpses you herb/mine" are
-- detectable gather objects are ALL unverified -- see this file's own
-- report to the coordinator). If either turns out NOT to be swept by this
-- existing flow, that's a follow-up dedicated sweep phase, deliberately not
-- pre-built speculatively here (same "prefer the minimal solution" the
-- coordinator asked for in Phase 2).
function Gather.overloadPrecastTick(job, now)
    if not job.overloadCastAt then
        if not isConfirmedGrounded() and (now - job.subAt) < 3.0 then
            return
        end
        Gather.castOverload(job.overloadSpellId, job.overloadLabel)
        job.overloadCastAt = now
        return
    end
    if (now - job.overloadCastAt) < 0.5 then return end
    job.sub = "interact"
    job.subAt = now
end

-- Arms the circle-collection state for `phase` ("pre" or "post") and
-- switches the job into "lf_circles". `deadline` is the OVERALL bound for
-- this phase (on top of every per-circle bound in Gather.lfCirclesTick) --
-- the sequence can never hang the route waiting on this node.
function Gather.lfEnterCircles(job, now, phase)
    local target = (phase == "pre") and LIGHTFUSED_CIRCLE.preTarget or LIGHTFUSED_CIRCLE.postTarget
    job.lfCircle = {
        phase = phase,
        target = target,
        collected = 0,
        seen = {},
        startedAt = now,
        deadline = now + LIGHTFUSED_CIRCLE.graceSeconds + (target * LIGHTFUSED_CIRCLE.perCircleBudget),
        current = nil,
        currentSince = nil,
        currentStandSince = nil,
        lastMoveAt = nil,
    }
    job.sub = "lf_circles"
    job.subAt = now
    AA.Log:Debug(LOG,
        "Lightfused: collecting Blooming Bursts (%s phase, target %d, %.0fs budget).",
        tostring(phase), target, job.lfCircle.deadline - now)
end

-- Nearest live, not-yet-`seen` Blooming Burst within LIGHTFUSED_CIRCLE.scanRadius
-- of (px,py) -- HORIZONTAL only (consistent with the rest of this file's
-- scan-gate philosophy; the actual travel target re-reads the live full
-- x,y,z fresh every tick in Gather.lfCirclesTick below, never cached here).
-- Same bounded AA.ObjectManager.gameobjects scan shape as
-- Gather.findGrownPlant/findLiveGameobjectNear above. Returns nil if none in
-- range -- the caller treats that as "best-effort done", not a failure.
function Gather.lfFindNearestCircle(job, px, py)
    if not HAVE_OM or not AA.ObjectManager.gameobjects then return nil end
    local best, bestDist
    local scanned = 0
    for _, entry in ipairs(AA.ObjectManager.gameobjects) do
        scanned = scanned + 1
        if scanned > SCAN_LOOP_CAP then break end
        local obj = entry
        if obj and safeExists(obj) and safeId(obj) == LIGHTFUSED_CIRCLE.objectId then
            local key = tostring(obj)
            if not job.lfCircle.seen[key] then
                local ex, ey = safePos(obj)
                if ex then
                    local ok, dist = pcall(function()
                        local dx, dy = ex - px, ey - py
                        return (dx * dx + dy * dy) ^ 0.5
                    end)
                    if ok and dist and dist <= LIGHTFUSED_CIRCLE.scanRadius
                       and (not bestDist or dist < bestDist) then
                        best, bestDist = obj, dist
                    end
                end
            end
        end
    end
    return best
end

-- Phase complete (target reached, overall deadline hit, or nothing left in
-- range) -- "pre" hands off to the normal gather interact; "post" (and
-- everything else) ends the whole gather cycle exactly as before this
-- feature existed.
function Gather.lfFinishCircles(job, now, phase)
    job.lfCircle = nil
    if phase == "pre" then
        job.sub = "interact"
        job.subAt = now
        return
    end
    finishGatherCycle(job, job.targetKey)
end

-- "lf_circles" sub-state: nearest-first, best-effort -- path INTO each
-- circle's live position and hold there until it despawns (safeExists turns
-- false), then move to the next. Every wait is bounded (see LIGHTFUSED_CIRCLE
-- above): a single circle we can't reach or that never despawns is abandoned
-- (seekTimeout / standTimeout) rather than stalling the whole route, and the
-- overall phase itself has a hard deadline on top of that.
function Gather.lfCirclesTick(job, now)
    local lf = job.lfCircle
    if not lf then
        -- Defensive: state lost somehow -- fail safe into whatever comes next
        -- rather than wedge the gather state machine on a nil.
        Gather.lfFinishCircles(job, now, "post")
        return
    end

    -- Current circle consumed (despawned) since the last tick -- count it.
    if lf.current and not safeExists(lf.current) then
        lf.collected = lf.collected + 1
        lf.current, lf.currentSince, lf.currentStandSince = nil, nil, nil
    end

    if lf.collected >= lf.target or now >= lf.deadline then
        Gather.lfFinishCircles(job, now, lf.phase)
        return
    end

    local px, py = safePlayerPos()

    if lf.current then
        local cx, cy, cz = safePos(lf.current)
        if not cx or not px then
            -- Unreadable this tick -- next tick's safeExists check above will
            -- catch a genuinely despawned handle; don't spin on it here.
            return
        end
        local dx, dy = px - cx, py - cy
        local dist = (dx * dx + dy * dy) ^ 0.5
        if dist <= LIGHTFUSED_CIRCLE.holdRadius then
            -- `lf`, not `c` -- the table in this scope is `lf`, as every
            -- line below it uses. My first draft indexed a `c` that does not
            -- exist here, which would have thrown on the first circle the bot
            -- ever stood in, inside the very phase we were trying to observe.
            if not lf.currentStandSince then
                AA.Log:Debug(LOG, "Lightfused: standing in a Blooming Burst (%.1fyd).", dist)
            end
            lf.currentStandSince = lf.currentStandSince or now
            if (now - lf.currentStandSince) >= LIGHTFUSED_CIRCLE.standTimeout then
                -- Never despawned while we stood in it -- best-effort: we DID
                -- stand in it, count it and move to the next rather than hang.
                lf.collected = lf.collected + 1
                lf.current, lf.currentSince, lf.currentStandSince = nil, nil, nil
            end
            return
        end
        if (now - lf.currentSince) >= LIGHTFUSED_CIRCLE.seekTimeout then
            -- Couldn't close the gap in time -- give up on THIS one (not
            -- counted) and let the next tick pick a fresh nearest candidate.
            lf.seen[tostring(lf.current)] = true
            lf.current, lf.currentSince, lf.currentStandSince = nil, nil, nil
            return
        end
        if HAVE_NAV and (not lf.lastMoveAt or (now - lf.lastMoveAt) >= GATHER_APPROACH_MOVE_REISSUE) then
            lf.lastMoveAt = now
            pcall(function()
                AA.Navigation:MoveTo(cx, cy, cz, nil, nil,
                    { owner = "interaction", gather = true, groundOnly = true })
            end)
        end
        return
    end

    if not px then return end
    local found = Gather.lfFindNearestCircle(job, px, py)
    if not found then
        -- Nothing left within scan range -- best-effort exit, don't hang
        -- waiting for a circle that may never (re)spawn near us.
        Gather.lfFinishCircles(job, now, lf.phase)
        return
    end
    lf.current = found
    lf.currentSince = now
    lf.currentStandSince = nil
    lf.seen[tostring(found)] = true
end

-- ============================================================
-- ONE place that books a node as GATHERED, whichever signal proved it.
--
-- This body used to live inline inside confirm_loot's `gained` branch, which
-- meant the ONLY way to be credited with a gather was a bag-count delta polled
-- for up to GATHER_LOOT_CONFIRM_TIMEOUT (2s) AFTER the cast. Two things wanted
-- fixing there and both are the owner's asks:
--
--   "we should be able to confirm its worked by the cast bar for the
--    interaction of herbing or mining is completed"
--       -> `how` is now "cast completed" on the normal path. The bag delta is
--          still here as "loot confirmed", but it is the FALLBACK, not the
--          decider.
--   "as soon as node is used, can we fly off really fast too?"
--       -> the cast-completion path reaches finishGatherCycle at t+0 instead of
--          t+~2s of bag polling, and finishGatherCycle stamps
--          Gather.lastGatherEndedAt, which combatYieldTick's existing 5s
--          "node taken in combat -- leaving rather than lingering" window keys
--          off. Nothing parallel invented; the leave path just gets reached
--          about two seconds sooner, and on every gather rather than only the
--          ones the bag poll happened to catch.
-- ============================================================
function Gather.finishGathered(job, now, how)
    local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
    local objId = safeId(job.handle)
    local shx, shy, shz = safePos(job.handle)
    -- CLASSIC VEIN: not finished after one swing ([CBGATH-4.12], 1-4 uses).
    -- Stay at it -- the vein_wait sub decides when it is really done. This
    -- replaces the old "end the cycle, 1.5s TTL, let the next scan re-pick it",
    -- which walked the bot away and back between swings (see VEIN above).
    local stay = AA._HerbMinerClassic.staysAtNode(job)
    -- The spot is empty until it respawns -- ghost-blacklist it (the ordinary
    -- 180s "just gathered" cooldown, NOT a failure defer). Also clear its
    -- strike counter: a successful gather -- including a node resumed after a
    -- combat interruption -- wipes any prior failures.
    if shx then
        -- A staying vein is booked when we LEAVE it (Gather.leaveVein), not
        -- per swing. Everything else -- retail, and a one-use classic herb --
        -- gets the full GHOST_BL_TTL: a looted herb lingers ~11s in the object
        -- manager, and the old 1.5s here brought the bot straight back to it.
        if not stay then ghostBlacklist(shx, shy, shz, now) end
        clearStrikes(ghostPosKey(shx, shy, shz))
    end
    -- SUCCESS-ONLY marker. lastGatherEndedAt is stamped by finishGatherCycle on
    -- EVERY exit -- abandon, defer, depleted, timeout -- by design, because
    -- combatYieldTick needs to know a cycle ended. It does NOT mean we got the
    -- node, and the leave-in-combat branch was reading it as though it did.
    Gather.lastGatherSucceededAt = GetTime()
    AA.Log:Info(LOG, "Gathered %s id=%s (%d attempt(s), %s).",
        nm or "node", tostring(objId or "?"), job.interactAttempts, how or "confirmed")

    -- THE cheap window (owner: "check for Relaxed whilst we are on the ground to
    -- herb or mine", "id rather be more efficient and drink when at a node").
    -- We are grounded and stationary right here because the node required it, so
    -- a top-up costs no travel time -- unlike landing on purpose. Almost always
    -- a no-op: it only drinks when a buff is actually down, and releases on the
    -- same tick when there is nothing to do.
    Consumable.RequestTopUp("node")
    -- NODEFLAGS diagnostic follow-up (see beginGatherJob's before-dump): diff
    -- RIGHT NOW (t+0), then hand off to gatherTick to re-dump+diff at +1s/+3s
    -- -- the depleted flag may not flip until slightly after the loot event
    -- itself. pcall-guarded; a probe failure never blocks finishGatherCycle.
    if AA.Inspector and AA.Inspector.nodeFlagProbe and job.flagsBefore then
        local dumpOk, dumpAfter = pcall(function() return AA.Inspector:DumpDescriptors(job.handle) end)
        if dumpOk and dumpAfter then
            pcall(function() AA.Inspector:DiffDescriptors(job.flagsBefore, dumpAfter, "t+0") end)
        else
            AA.Log:Debug(LOG, "Node flags probe (t+0): the handle is no longer readable (node despawned?).")
        end
        Gather.flagProbe = { handle = job.handle, before = job.flagsBefore, at = now, fired = {} }
    end
    Consumable.ResetThrottles()  -- re-check tea/firewater buffs right after a gather (owner: 100% uptime)
    -- Lightfused: ALWAYS collect the trailing ~2 Blooming Bursts after a
    -- successful gather -- both the overload ON path (already did ~10 before
    -- this) and the OFF path (never precast) end up here.
    if job.variant == "lightfused" then
        Gather.lfEnterCircles(job, now, "post")
        return
    end
    if stay then
        job.swings = (job.swings or 0) + 1
        job.swingEndedAt = now
        job.refused, job.refusedAt, job.goneSince = nil, nil, nil
        job.sub = "vein_wait"; job.subAt = now
        AA.Log:Debug(LOG, "Gather: %s id=%s swing %d done, staying until the vein is gone.",
            nm or "node", tostring(objId or "?"), job.swings)
        return
    end
    finishGatherCycle(job, job.targetKey)
end

-- Leave a vein we stayed at. Booked for the full GHOST_BL_TTL by position and
-- (via job.veinDone -> regatherRecentTTL nil) RECENT_TTL by handle: whether it
-- is gone or still standing, we are finished with it, and a still-standing
-- one must not pull the bot back on the next scan.
function Gather.leaveVein(job, now, why)
    local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
    local hx, hy, hz = safePos(job.handle)
    if not hx and Gather.targetPos then
        hx, hy, hz = Gather.targetPos.x, Gather.targetPos.y, Gather.targetPos.z
    end
    if hx then ghostBlacklist(hx, hy, hz, now) end
    job.veinDone = true
    AA.Log:Debug(LOG, "Gather: leaving %s id=%s after %d swing(s) (%s).",
        nm or "node", tostring(Gather.targetId or "?"), job.swings or 0, why or "done")
    finishGatherCycle(job, job.targetKey)
end

-- One tick of "vein_wait": read the vein, ask veinDecision, act.
function Gather.veinWaitTick(job, now)
    local C = AA._HerbMinerClassic
    local present = C.veinPresent(job.handle)
    if present == false then
        job.goneSince = job.goneSince or now
    else
        job.goneSince = nil
    end
    local gatherable
    if present ~= false then
        local ok, g = pcall(C.gatherableNow, job.handle)
        if ok then gatherable = g end
    end
    local d = C.veinDecision({
        present = present, gatherable = gatherable,
        since = now - (job.refusedAt or job.swingEndedAt or now),
        goneFor = job.goneSince and (now - job.goneSince) or 0,
        swings = job.swings, refused = job.refused,
    })
    if d == "gone" then
        Gather.leaveVein(job, now, "depleted (gone from the object manager)")
    elseif d == "leave" then
        Gather.leaveVein(job, now, job.refused
            and "it took no swing and was not freed in time (spent)"
            or "swing cap reached")
    elseif d == "again" then
        -- Fresh loot baseline for this swing's confirm_loot fallback; the
        -- last swing's loot is already in the bags.
        local before = {}
        for _, id in ipairs(job.itemIds or {}) do before[id] = safeItemCount(id) or 0 end
        job.before = before
        job.beforeTotal = bagTotalQty()
        job.interactAttempts = 0
        job.sub = "interact"; job.subAt = now
    end
    -- "wait": stand still, nothing to do this tick.
end

-- The actual per-tick sub-state advance. Any thrown/secret-read error inside
-- here is caught by the caller (gatherStepTick), which fails the node
-- through to the next one rather than wedging the machine.
local function gatherStepTickInner(job, now)
    local sub = job.sub

    if sub == "approach" then
        local hx, hy, hz = safePos(job.handle)
        -- Bug 2 guard: a garbage live read (0,0,0, non-finite, or an
        -- implausible jump from where we last saw this exact handle) must
        -- NEVER be handed to Navigation:MoveTo below -- that's what sent the
        -- bot flying 8700+ yards toward the map origin on a failed-gather
        -- retry. `not hx` alone doesn't catch this: 0 is truthy in Lua, so a
        -- (0,0,0) read sailed straight past the old nil-only check. Reject
        -- it the exact same way as an unreadable position (fall through to
        -- "can't measure distance, just try the interact").
        if hx and job.lastGoodPos and not isValidLivePos(hx, hy, hz, job.lastGoodPos.x, job.lastGoodPos.y, job.lastGoodPos.z) then
            hx, hy, hz = nil, nil, nil
        elseif hx and not isValidLivePos(hx, hy, hz) then
            hx, hy, hz = nil, nil, nil
        end
        local px, py, pz
        pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
        if not hx or not px then
            -- Rich Soil (kind=="soil"): plant the seed instead of interacting
            -- directly with the soil itself -- see the "plant" sub below.
            -- Lightfused (overload ON): precast Overload first instead -- see
            -- Gather.nextSubAfterApproach/the Overload/Lightfused section above.
            job.sub = Gather.nextSubAfterApproach(job)
            job.subAt = now -- can't measure distance, just try
            return
        end
        job.lastGoodPos = { x = hx, y = hy, z = hz }
        -- HORIZONTAL-only gate (was 3D dx/dy/dz) - a landing hover/settle
        -- offset adds a few yards of Z that has nothing to do with whether
        -- we're actually standing on the node; gating on the full 3D
        -- distance made the tolerance tighter than intended on top of the
        -- Nav-tolerance deadlock described at GATHER_INTERACT_RANGE above.
        local dx, dy = px - hx, py - hy
        local dist = (dx * dx + dy * dy) ^ 0.5
        local walkLineage = AA._HerbMinerClassic.noFlight()
        if dist <= GATHER_INTERACT_RANGE then
            -- In range is the end of the walk, wherever the walk had got to:
            -- stop it so the cast is not broken by Steering still heading for
            -- its stand point (#81). Walk lineage only; a flyer's leg here is
            -- already handled by the grounded gate in "interact".
            if walkLineage and AA.HaltMovement then
                local navBusy = false
                pcall(function() navBusy = AA.Navigation:IsNavigating() and true or false end)
                if navBusy then pcall(AA.HaltMovement, "gather in range") end
            end
            -- Rich Soil (kind=="soil"): plant the seed instead of interacting
            -- directly with the soil itself -- see the "plant" sub below.
            -- Lightfused (overload ON): precast Overload first instead -- see
            -- Gather.nextSubAfterApproach/the Overload/Lightfused section above.
            job.sub = Gather.nextSubAfterApproach(job)
            job.subAt = now
        elseif (now - job.subAt) >= GATHER_APPROACH_TIMEOUT then
            -- Couldn't close to GATHER_INTERACT_RANGE within the cap -- a
            -- genuine (non-combat; see nodeFailure's comment) approach
            -- failure. Bounded retry: logs the reason every time, only
            -- defers (short temp blacklist) once NODE_RETRY_BUDGET is spent.
            local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
            local id = safeId(job.handle)
            retryOrFail(job, hx, hy, hz, nm, id, string.format("couldn't close to %dyd", GATHER_INTERACT_RANGE), job.targetKey)
        elseif not job.lastMoveAt or (now - job.lastMoveAt) >= GATHER_APPROACH_MOVE_REISSUE then
            -- Re-issue at most every GATHER_APPROACH_MOVE_REISSUE seconds -
            -- was every ~10Hz tick regardless of whether nav had already
            -- accepted/was still working the same destination, which spammed
            -- dozens of "AANav ground: MoveTo" + "V2: destination reached"
            -- log lines per second for no effect once nav believed it had
            -- arrived (real log: ~30 in one second before the timeout gave up).
            --
            -- groundOnly=true (walk-to-interact-close, deliverable D): this
            -- gap is a landed-a-few-yards-short correction, not a fresh
            -- travel leg -- gather=true here used to let Navigation:MoveTo
            -- decide to RELAUNCH A FULL FLIGHT (takeoff/climb/cruise/dive)
            -- for what's typically a <8yd hop (beginGatherJob's own arrival
            -- scan radius), which routinely burned the whole
            -- GATHER_APPROACH_TIMEOUT window without ever actually closing
            -- the gap -- "arrived but node not found" for a node that was
            -- right there. A short ground MoveTo (same "walk instead of fly"
            -- policy startGatherApproach already uses for <=20yd hops)
            -- reliably closes a short landing gap instead.
            if walkLineage then
                -- WALK LINEAGE (#81): one walk to a stand point beside the
                -- node, left alone while Nav is still driving it. Re-issuing
                -- every 0.5 s replanned the corridor each time (25, 68, 26, 18
                -- waypoints in six seconds) and the bot never closed from
                -- 17 yd; aiming at the node's centre walked it into the vein.
                -- Re-asked only once the previous walk has ended (arrived
                -- short, stalled, refused), still under GATHER_APPROACH_TIMEOUT.
                -- No `gather` flag: it meant nothing on a ground leg except a
                -- "gather flight" log line for a walk.
                local navBusy = false
                pcall(function() navBusy = AA.Navigation:IsNavigating() and true or false end)
                if not (navBusy and job.lastMoveAt) then
                    job.lastMoveAt = now
                    local sx, sy, sz = Gather.standOffPoint(hx, hy, hz, job.handle)
                    pcall(function()
                        AA.Navigation:MoveTo(sx, sy, sz, nil, nil,
                            { owner = "interaction", groundOnly = true, arriveWithin = Gather.STAND_OFF_YD })
                    end)
                end
                return
            end
            job.lastMoveAt = now
            pcall(function()
                AA.Navigation:MoveTo(hx, hy, hz, nil, nil,
                    { owner = "interaction", gather = true, groundOnly = true })
            end)
        end
        return
    end

    if sub == "plant" then
        -- Rich Soil (owner, verbatim): "we stand next to Rich Soil, and USE
        -- the seed in the bag, that's it. Then the plant grows, near
        -- instantly, then we gather the plant, carry on." No targeting, no
        -- reticle, no ground-click -- just UseItem. job.itemIds here are the
        -- SEED ids off soil_rich's node def (237497 Resilient Seed, 237498
        -- Glowing Resilient Seed as fallback) -- NOT a yield list.
        --
        -- "Use Seeds" off => never spend a seed. A Rich Soil yields nothing
        -- without planting, so this skips the node entirely (same bounded
        -- defer path as "no seeds in bags") rather than walking up to it and
        -- doing nothing. Seeds drop from normal herb nodes, so the bot
        -- restocks them just by running its route.
        local seedId = (S:Get("use_seeds") ~= false) and Gather.pickAvailableSeed(job.itemIds) or nil
        if not seedId then
            -- Throttled per-job (not a global warnOnce -- avoids a new
            -- file-scope local) so this doesn't spam every tick while we
            -- keep retrying the same soil within budget.
            local why = (S:Get("use_seeds") == false) and "Use Seeds is off" or "no seeds in bags"
            if not job.noSeedLoggedAt or (now - job.noSeedLoggedAt) >= 30.0 then
                job.noSeedLoggedAt = now
                AA.Log:Debug(LOG, "Rich Soil: %s, skipping.", why)
            end
            local hx, hy, hz = safePos(job.handle)
            local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
            local id = safeId(job.handle)
            if hx then
                retryOrFail(job, hx, hy, hz, nm, id, why, job.targetKey)
            else
                finishGatherCycle(job, job.targetKey)
            end
            return
        end
        local seedName = Gather.safeItemName(seedId)
        if seedName then
            local okUse, used = pcall(function() return AA.Actions:UseItem(seedName) end)
            AA.Log:Debug(LOG, "Rich Soil: used seed '%s' (%s).", seedName,
                (okUse and used) and "ok" or "not applied this tick, will still check for growth")
        else
            -- Item info not cached yet this tick -- don't spin on it, just
            -- move on; wait_plant's own timeout/retry bounds this exactly
            -- like a UseItem miss would.
            AA.Log:Debug(LOG, "Rich Soil: the name of seed id %s is unresolved this tick.", tostring(seedId))
        end
        -- ANCHOR THE SEARCH BEFORE THE SOIL CAN VANISH.
        --
        -- wait_plant used to find the grown plant by reading the SOIL's live
        -- position -- but planting CONSUMES the soil, so by the next poll the
        -- handle is dead and safePos returns nothing. The poll then never even
        -- looked, and six seconds later reported "plant never grew" about a
        -- plant that had grown perfectly well two yards away.
        --
        -- MEASURED, owner watching, 2026-08-06:
        --   14:13:21 rich soil: plant never grew - Rich Soil id=524808 attempt=1/3
        --   14:13:21 rejecting invalid live position for Rich Soil (0, 0, 0)
        -- The (0,0,0) is the same dead handle, read one line later by the retry.
        --
        -- Owner: "we planted a seed, but we didnt gather the herb that spawned?
        -- it just flashes the draws then flys off."
        --
        -- V1 IS IDENTICAL HERE -- checked line by line against
        -- AzerothAuto/AA/engine/scripts/herb_and_miner.lua:2907. This is not a
        -- port regression and there is no older, better version to go back to;
        -- the flaw shipped in both.
        do
            local ax, ay, az = safePos(job.handle)
            if ax then job.plantAnchor = { x = ax, y = ay, z = az } end
        end
        job.sub = "wait_plant"; job.subAt = now
        return
    end

    if sub == "wait_plant" then
        -- Growth is "near instant" (owner) -- short poll, generous bound so
        -- a slow server tick can't be mistaken for "never grew".
        if not job.plantPollAt or (now - job.plantPollAt) >= 0.25 then
            job.plantPollAt = now
            -- Live read first (the soil sometimes lingers a tick), then the
            -- anchor captured before the seed was used. The anchor is the one
            -- that actually carries this, since the soil is normally gone.
            local hx, hy, hz = safePos(job.handle)
            if not hx and job.plantAnchor then
                hx, hy, hz = job.plantAnchor.x, job.plantAnchor.y, job.plantAnchor.z
            end
            if hx then
                local plant = Gather.findGrownPlant(job.handle, hx, hy, hz, now)
                if plant then
                    -- Point the job at the grown plant and fall into the
                    -- EXISTING interact/confirm_cast/wait_cast machinery --
                    -- from here on this runs exactly like any herb/ore node.
                    job.handle = plant
                    job.handleKey = tostring(plant)
                    job.interactAttempts = 0
                    job.lastGoodPos = nil

                    -- WALK TO IT IF WE ARE NOT STANDING AT IT.
                    --
                    -- Owner: "planted seed, stood at new herb, ran away?" and
                    -- "why did we not interact with the transplanted herb?"
                    --
                    -- This used to go straight to "interact" on the assumption
                    -- that we plant from point blank and therefore harvest
                    -- from point blank. The approach can end anywhere: on the
                    -- run that produced the complaint the bot had OVERSHOT and
                    -- bounced out to 17 yd, planted from there, and then fired
                    -- three interacts at a plant well outside interact range:
                    --
                    --   15:53:19 overshot Rich Soil (closest 2yd, now 17yd) -- bounced without landing
                    --   15:53:20 Rich Soil: used seed 'Resilient Seed' (ok)
                    --   15:53:22 Rich Soil: plant grew
                    --   15:53:28 no cast started after 3 attempts, node still reads gatherable
                    --
                    -- "Node still reads gatherable" is the tell: the plant was
                    -- fine, we were simply too far from it. So measure, and go
                    -- through "approach" -- which walks in and then falls into
                    -- the same interact -- when we are not already there.
                    local ppx, ppy = safePlayerPos()
                    local qx, qy, qz = safePos(plant)
                    -- REJECT A GARBAGE POSITION BEFORE ACTING ON IT.
                    --
                    -- MEASURED on the first run with this branch live:
                    --   "Rich Soil: grown plant is 8886yd away -- walking to it"
                    -- 8886 yards is the signature of a (0,0,0) read, the same
                    -- one this file already guards everywhere else. Handing
                    -- that to the approach would aim the bot at the map origin
                    -- -- the exact failure the isValidLivePos guards exist for,
                    -- reintroduced by me in a branch that did not use them.
                    local far = false
                    if ppx and qx and isValidLivePos(qx, qy, qz) then
                        local dx, dy = ppx - qx, ppy - qy
                        far = ((dx * dx + dy * dy) ^ 0.5) > GATHER_INTERACT_RANGE
                    end
                    if far then
                        AA.Log:Debug(LOG,
                            "Rich Soil: the grown plant is %.0fyd away, walking to it before interacting.",
                            (((ppx - qx) ^ 2 + (ppy - qy) ^ 2) ^ 0.5))
                        job.sub = "approach"
                    else
                        job.sub = "interact"
                    end
                    job.subAt = now
                    return
                end
            end
        end
        if (now - job.subAt) >= 6.0 then
            -- Never grew within a generous bound -- genuine (non-combat)
            -- failure, same bounded retry-then-defer every other gather miss
            -- in this file uses. Falls back to the anchor for the same reason
            -- the poll does: without it this reported the failure against a
            -- (0,0,0) position and the retry then refused to travel there.
            local hx, hy, hz = safePos(job.handle)
            if not hx and job.plantAnchor then
                hx, hy, hz = job.plantAnchor.x, job.plantAnchor.y, job.plantAnchor.z
            end
            local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
            local id = safeId(job.handle)
            if hx then
                retryOrFail(job, hx, hy, hz, nm, id, "rich soil: plant never grew", job.targetKey)
            else
                finishGatherCycle(job, job.targetKey)
            end
        end
        return
    end

    -- Overload (Lightfused/Voidbound) precast/circle-collection sub-states --
    -- the whole tick just delegates to the Gather.lf*/vb* helpers above (see
    -- the Overload section, right after Gather.soilHarvestConfirmed) so this
    -- huge function doesn't grow its own upvalue budget; `Gather` is already
    -- one of gatherStepTickInner's upvalues (Gather.flagProbe etc. below).
    if sub == "lf_precast" then
        Gather.lfPrecastTick(job, now)
        return
    end

    if sub == "lf_circles" then
        Gather.lfCirclesTick(job, now)
        return
    end

    if sub == "overload_precast" then
        Gather.overloadPrecastTick(job, now)
        return
    end

    if sub == "interact" then
        -- NOTE: this used to unconditionally ghost-blacklist the spot the
        -- instant an interact was ATTEMPTED, "regardless of what happens
        -- next". That self-inflicted stamp is what broke resume-after-combat
        -- on a SECOND consecutive combat (P1 fix): if combat interrupted us
        -- in the tiny window right after this attempt (before "no cast
        -- started"/"cast never completed" could fire), the spot was already
        -- blacklisted, so both the pendingResume consumer AND
        -- beginGatherJob's live rescan silently refused to go back to the
        -- SAME node - it fell through to Route Mode's line follower instead
        -- (real log: node abandoned for the next route waypoint after the
        -- 2nd combat). The genuine-failure paths below ("no cast started
        -- after N attempts", "cast never completed") already stamp the
        -- blacklist correctly on a CONFIRMED failure, and nothing else can
        -- re-target this handle while Gather.state=="gathering" anyway, so
        -- the early pre-emptive stamp here was redundant AND actively harmful.
        -- Fix 1: CONFIRMED-GROUNDED gate. Interacting with a node while
        -- still airborne (a dive/landing that hasn't actually touched down
        -- yet, or mid-fall after a knockback/dismount) reliably MISSES - the
        -- client just doesn't register it, and the retry loop below then
        -- burns attempts on a node that was never actually reachable. HOLD
        -- here instead: don't fire, don't count an attempt, don't fail the
        -- node - just wait and re-check every tick. The instant we're
        -- confirmed grounded we interact on the very next pass. Per spec
        -- this hold is meant to "settle, don't abandon" - but a landing on
        -- a slope/ledge can leave IsFlying/IsFalling reading truthy forever
        -- with nothing to break it, which used to dead-stall the whole run
        -- (real log: held every ~2s until manually stopped). Fix 2: two
        -- bounded escapes below (see GATHER_GROUND_HOLD_* above) so this can
        -- NEVER hang forever - the outer "approach"/attempt timeouts
        -- elsewhere still bound the overall node on top of these.
        if not isConfirmedGrounded() then
            local px, py, pz
            pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
            if px then
                -- MEASURED FROM AN ANCHOR, NOT FROM THE LAST SAMPLE.
                --
                -- Comparing each tick to the previous one makes JITTER look
                -- like travel: a character standing perfectly still reports z
                -- wobbling by about a yard, every wobble clears the 0.5yd
                -- epsilon, and the "stationary" clock resets forever. The
                -- override that exists precisely to break a stuck sensor could
                -- therefore never fire.
                --
                -- MEASURED, owner watching, 2026-08-06 -- his words were "we
                -- were grounded, it sat there and was saying its not moving
                -- and defered the node":
                --
                --   17:05:50 flying=false falling=true spd=0.0 playerZ=121 nodeZ=122 hDist=3
                --   17:05:52 ... held=2.1s stationary=0.1s playerZ=121
                --   17:05:54 ... held=4.1s stationary=0.0s playerZ=122
                --   17:05:56 ... held=6.2s stationary=0.1s playerZ=122
                --   17:05:58 never confirmed grounded after 8s -- deferred
                --
                -- Speed 0.0 throughout, three yards from the node, at the same
                -- height as it. Standing on it. `stationary` never got past
                -- 0.1s because z flickered between 121 and 122.
                --
                -- Against a fixed anchor, jitter stays inside the epsilon
                -- forever and only real displacement escapes it. Same
                -- correction as the flight wedge in 2.123.0: movement is not
                -- progress, and a wobble is not movement.
                local anchor = job.groundHoldPos
                if not anchor then
                    job.groundHoldPos = { x = px, y = py, z = pz }
                    job.groundHoldStationarySince = now
                else
                    local dx, dy, dz = px - anchor.x, py - anchor.y, pz - anchor.z
                    local moved = (dx*dx + dy*dy + dz*dz) ^ 0.5
                    if moved > (Gather.GROUND_HOLD_ANCHOR_EPS or 3.0) then
                        -- Genuinely somewhere else: re-anchor and restart.
                        job.groundHoldPos = { x = px, y = py, z = pz }
                        job.groundHoldStationarySince = now
                    end
                end
            end
            job.groundHoldSince = job.groundHoldSince or now
            local heldFor = now - job.groundHoldSince
            local stationaryFor = job.groundHoldStationarySince and (now - job.groundHoldStationarySince) or 0

            -- DISMOUNT TO LAND. The hold used to be purely passive: wait
            -- for a grounded read that, hovering over a node, never comes.
            --
            -- Owner: "look at how baneto confirmd we were grounded and how v1
            -- confirmed we were grounded and then moved closer to the node."
            -- Both were read. V1's isConfirmedGrounded is BYTE-IDENTICAL to
            -- this file's, so there is nothing to recover there -- but Baneto
            -- DISMOUNTS as part of gathering (BANETO_GATHER_INTERRUPTS_BEFORE_
            -- DISMOUNT, and dismount-before-UseItem), and neither V1 nor V2
            -- ever did. This file's own header has claimed since 2.53.0 that
            -- AA.Actions provides "Dismount before a node interact"; the
            -- capability was ported and never wired up.
            --
            -- Dismounting out of a hover IS the landing, and it resolves the
            -- read that the hold is waiting on rather than waiting harder.
            --
            -- MEASURED, three cycles on one node at z=196 up a mountain:
            --   arrived -> holding (airborne/falling) x4 -> "never confirmed
            --   grounded after 8s" -> retry -> ...twice more -> deferred.
            --
            -- BOUNDED TWO WAYS. Once per job, so a failed dismount cannot
            -- become a loop; and only when the node is not far below us --
            -- dropping from real height is fall damage, and at that point the
            -- flight controller has mis-landed and the retry is the right
            -- answer instead.
            if not job.dismountedForLanding and heldFor >= 2.0
               and AA.IsMounted and AA.IsMounted() then
                local _, _, nz = safePos(job.handle)
                local _, _, mz = safePlayerPos()
                local drop = (nz and mz) and (mz - nz) or 0
                -- On the Gather TABLE, not a file-scope local: this file
                -- sits at PUC-Lua 5.1's 200-local main-chunk ceiling and
                -- adding one more fails the build outright ("main function
                -- has more than 200 local variables"). Same reason
                -- LANDED_SHORT_HANDOFF lives there.
                if drop <= (Gather.DISMOUNT_MAX_DROP or 20) then
                    job.dismountedForLanding = true
                    AA.Log:Debug(LOG,
                        "Gather: still airborne %.1fs over %s (%.0fyd up), dismounting to land.",
                        heldFor, (job.nodeDef and job.nodeDef.name)
                            or safeName(job.handle) or "node", drop)
                    pcall(function() AA.Actions:Dismount() end)
                    return
                end
            end

            if stationaryFor >= GATHER_GROUND_HOLD_STATIONARY_SECS then
                -- STATIONARY override: physically not moving, sensor stuck.
                AA.Log:Debug(LOG, "Gather: forcing interact, stationary %.1fs while still reading airborne or falling.", stationaryFor)
                job.groundHoldSince = nil
                job.groundHoldPos = nil
                job.groundHoldStationarySince = nil
                job.groundHoldLoggedAt = nil
                -- fall through to the interact below
            elseif heldFor >= GATHER_GROUND_HOLD_HARD_TIMEOUT then
                -- HARD timeout: genuinely stuck (still moving/falling AND
                -- never confirmed grounded) - defer via the normal bounded
                -- retry path instead of stalling the run on this node.
                local fhx, fhy, fhz = safePos(job.handle)
                local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
                local id = safeId(job.handle)
                job.groundHoldSince = nil
                job.groundHoldPos = nil
                job.groundHoldStationarySince = nil
                job.groundHoldLoggedAt = nil
                if fhx then
                    retryOrFail(job, fhx, fhy, fhz, nm, id,
                        string.format("never confirmed grounded after %.0fs (stuck airborne/falling read)", heldFor), job.targetKey)
                else
                    finishGatherCycle(job, job.targetKey)
                end
                return
            else
                if not job.groundHoldLoggedAt or (now - job.groundHoldLoggedAt) >= 2.0 then
                    job.groundHoldLoggedAt = now
                    -- DIAGNOSTIC, added 2026-08-06 after three cycles of this
                    -- on one node ended in it being deferred:
                    --   15:12:13 Flight complete -- arrived at destination
                    --   15:12:13..19 holding interact (airborne/falling)  x4
                    --   15:12:21 never confirmed grounded after 8s, attempt 1/3
                    -- ...twice more, then deferred. Owner: "we flew right past
                    -- the node, TWICE... it vanished on the third try."
                    --
                    -- The bare message could not distinguish the three things
                    -- that produce it -- genuinely hovering, landed on a slope
                    -- with a stuck sensor, or an unreadable IsFlying/IsFalling
                    -- (both of which SafeBool defaults to TRUE, i.e. to "still
                    -- airborne"). The stationary override not firing says we
                    -- were moving, but not how or how far off the ground.
                    -- Guessing between them is how a wrong fix gets shipped.
                    local dFly = tostring(AA.SafeBool(true, IsFlying))
                    local dFall = tostring(AA.SafeBool(true, IsFalling))
                    local dSpd = AA.UnwrapNum(GetUnitSpeed("player")) or -1
                    local gx, gy, gz = safePos(job.handle)
                    local ppx, ppy, ppz = safePlayerPos()
                    local dist = (gx and ppx)
                        and (((ppx-gx)^2 + (ppy-gy)^2) ^ 0.5) or -1
                    AA.Log:Debug(LOG,
                        "Gather: holding interact (flying=%s falling=%s spd=%.1f held=%.1fs stationary=%.1fs playerZ=%.0f nodeZ=%s hDist=%.0f).",
                        dFly, dFall, dSpd, heldFor, stationaryFor,
                        ppz or -1, gz and ("%.0f"):format(gz) or "?", dist)
                end
                return
            end
        else
            job.groundHoldSince = nil
            job.groundHoldPos = nil
            job.groundHoldStationarySince = nil
        end
        -- Harvest-time lootable gate (see nodeCurrentlyLootable/
        -- isCatchAllGatheringNode above): detection no longer requires
        -- lootable==true, so a candidate that turns out to already be
        -- depleted (a ghost still lingering in ObjectManager) is caught
        -- HERE, right before the interact, instead of burning interact
        -- attempts against a dead node. Ghost-blacklisted immediately (same
        -- mechanism/TTL a genuine successful gather uses) -- this is a
        -- "someone/something already got it" case, not a retryable failure.
        if not nodeCurrentlyLootable(job.handle) then
            local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
            local id = safeId(job.handle)
            local hx, hy, hz = safePos(job.handle)
            if hx then
                -- RETAIL ONLY in practice. On the classic lineage
                -- nodeCurrentlyLootable always returns true (the 0x094 flag
                -- carries no gatherability information -- see the block there),
                -- so this branch is never reached and the bare GHOST_BL_TTL
                -- below cannot fire on a live vein.
                ghostBlacklist(hx, hy, hz, now)
                AA.Log:Debug(LOG, "Gather: %s id=%s is already depleted (not lootable), skipping.", nm or "node", tostring(id or "?"))
            end
            finishGatherCycle(job, job.targetKey)
            return
        end
        -- POINTER, not the engine object table. `job.handle` is an engine
        -- gameobject (a TABLE), and every Object* native on this build rejects
        -- a table -- measured on one handle: ObjectName(tbl)=nil while
        -- ObjectName(ptr)="Orb of Translocation". aa/systems/interact.lua:314
        -- already does exactly this (pointerOf(state.obj)); this call site was
        -- the one that did not. `obj:interact()` is the engine's own method and is
        -- used as a second chance if the pointer is unavailable.
        job.castFence = now  -- every cast signal below must be strictly newer than this
        job.castId = nil
        local ptr = objPtr(job.handle)
        local fired = false
        if ptr ~= nil then fired = pcall(function() AA.Host.Unlock(AA.Host.ObjectInteract, ptr) end) end
        if not fired and type(job.handle) == "table" and type(job.handle.interact) == "function" then
            fired = pcall(function() job.handle:interact() end)
        end
        job.interactAttempts = job.interactAttempts + 1
        job.sub = "confirm_cast"
        job.subAt = now
        return
    end

    if sub == "confirm_cast" then
        -- A cast that started AND completed between two of our ticks is still a
        -- success. BOTH edges must be newer than our interact and carry the
        -- same spell id -- otherwise a rotation instant going off next to us
        -- (Defend can be fighting while we gather) would be read as the gather
        -- finishing. Gather casts are 1.3-2.1s against a ~0.1s tick, so this
        -- branch is a safety net, not the normal path.
        if Gather.cast.startAt > (job.castFence or math.huge)
           and Gather.castCompletedSince(job.castFence, Gather.cast.startId) then
            Gather.finishGathered(job, now, "cast completed")
            return
        end
        if Gather.castStartedSince(job.castFence) then
            job.castId = Gather.cast.startId
            job.sub = "wait_cast"; job.subAt = now
            return
        end
        if (now - job.subAt) >= GATHER_CAST_START_TIMEOUT then
            -- OWNER, 2026-08-04: "after 1 attempt of trying, we should check if
            -- the object flags show its gatherable, if not gatherable fly off,
            -- if gatherable try again, max 3 tries, not 8."
            --
            -- The flag check now MEANS something (see isNodeDepletedInner --
            -- readObjectFlags was reading nothing at all until today), so a
            -- ghost is identified on the FIRST failed interact and abandoned
            -- immediately instead of burning the retry ladder on a dead node.
            local fhx, fhy, fhz = safePos(job.handle)
            local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
            local id = safeId(job.handle)
            if isNodeDepleted(job.handle) then
                AA.Log:Debug(LOG, "Gather: %s id=%s, no cast after attempt %d and the flags say it is taken, leaving now.",
                    nm or "node", tostring(id or "?"), job.interactAttempts)
                if fhx then ghostBlacklist(fhx, fhy, fhz, now) end
                finishGatherCycle(job, job.targetKey)
                return
            end
            -- A vein we have ALREADY mined this visit and that takes no swing is
            -- not worth the retry ladder: a spent vein leaves the manager within
            -- ~1s now (veinPresent reads the native), so one still standing after
            -- a refused swing is held by another player (measured 2026-11-07, 20s
            -- lost). Refuse on the first miss; the branch below leaves it booked.
            if job.interactAttempts < GATHER_INTERACT_MAX_ATTEMPTS and (job.swings or 0) == 0 then
                job.sub = "interact"; job.subAt = now -- flags say it is still there: try again
            elseif (job.swings or 0) > 0 then
                -- A vein we have ALREADY mined this visit will not take another
                -- swing: it is spent and waiting to be freed. Not a failure to
                -- retry (retryOrFail would re-approach it -- the very loop this
                -- replaces); wait briefly for it to go, then leave it booked.
                AA.Log:Debug(LOG, "Gather: %s id=%s took no swing after %d mined, treating it as spent.",
                    nm or "node", tostring(id or "?"), job.swings)
                job.refused, job.refusedAt = true, now
                job.sub = "vein_wait"; job.subAt = now
            else
                -- Flags say the node is STILL GATHERABLE but the interact keeps
                -- being dropped (occupied by another player / LoS / just out of
                -- range). Genuine (non-combat, see nodeFailure) failure, bounded
                -- retry: below budget this is log-only (no blacklist), so the
                -- node is retried again on a later pass rather than abandoned.
                if fhx then
                    retryOrFail(job, fhx, fhy, fhz, nm, id,
                        string.format("no cast started after %d attempts, node still reads gatherable (occupied/LoS/range?)", job.interactAttempts), job.targetKey)
                else
                    finishGatherCycle(job, job.targetKey)
                end
            end
        end
        return
    end

    if sub == "wait_cast" then
        -- THE SUCCESS SIGNAL (owner: "we should be able to confirm its worked
        -- by the cast bar for the interaction of herbing or mining is
        -- completed"). UNIT_SPELLCAST_SUCCEEDED for the spell we watched start
        -- IS the cast bar completing. Positive edge, pinned to job.castId, so
        -- it cannot be confused either with "the cast was cancelled" (which the
        -- old `not isCastingNow()` test could not tell apart) or with a
        -- rotation spell going off next to us.
        if Gather.castCompletedSince(job.castFence, job.castId) then
            Gather.finishGathered(job, now, "cast completed")
            return
        end
        if Gather.castInterruptedSince(job.castFence, job.castId) then
            local ihx, ihy, ihz = safePos(job.handle)
            local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
            local id = safeId(job.handle)
            if ihx then
                retryOrFail(job, ihx, ihy, ihz, nm, id, "gather cast interrupted before it completed", job.targetKey)
            else
                finishGatherCycle(job, job.targetKey)
            end
            return
        end
        if not isCastingNow() and (now - job.subAt) >= Gather.CAST_EVENT_GRACE then
            -- No cast running and no completion/interrupt event reached us --
            -- the event stream missed it. Fall back to the ORIGINAL bag-delta
            -- confirmation rather than guessing either way.
            job.sub = "confirm_loot"; job.subAt = now
            return
        end
        if (now - job.subAt) >= GATHER_CAST_COMPLETE_TIMEOUT then
            -- Genuine failure -- a COMBAT interruption never reaches this
            -- branch: combatYieldTick FREEZES the job on the ENTER edge
            -- (gatherStepTick doesn't tick at all while grounded+threatened)
            -- and resets job.subAt to "now" on thaw, so this 5s timeout only
            -- ever measures real elapsed time with no combat gap folded in.
            -- This is always a real non-combat cast failure. Bounded retry
            -- via nodeFailure.
            local whx, why, whz = safePos(job.handle)
            local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
            local id = safeId(job.handle)
            if whx then
                retryOrFail(job, whx, why, whz, nm, id, "cast never completed (interrupt/knockback?)", job.targetKey)
            else
                finishGatherCycle(job, job.targetKey)
            end
        end
        return
    end

    if sub == "confirm_loot" then
        -- Rich Soil (kind=="soil"): job.itemIds/job.before here are the SEED
        -- ids we just consumed to grow this plant (only ever goes DOWN,
        -- never up), and the grown plant's actual yield is unknown -- the
        -- bag-delta/bagTotalQty checks below would never fire for it.
        -- Confirm on the plant handle itself instead (see
        -- Gather.soilHarvestConfirmed above). Herb/ore (the `else`) is
        -- UNCHANGED.
        local gained
        if job.nodeDef and job.nodeDef.kind == "soil" then
            gained = Gather.soilHarvestConfirmed(job.handle)
        else
            gained = (#job.itemIds == 0) -- nothing to check against -> nothing to wait for
            if not gained then
                for _, id in ipairs(job.itemIds) do
                    local count = safeItemCount(id)
                    if count and count > (job.before[id] or 0) then gained = true; break end
                end
            end
            -- Node-def-INDEPENDENT fallback: ANY rise in total bag quantity since the
            -- pre-gather snapshot means we looted something. Catches variant/bonus
            -- drops the expected-item-id list misses (user: "just check for a bag
            -- update after gathering").
            if not gained and job.beforeTotal then
                local nowTotal = bagTotalQty()
                if nowTotal and nowTotal > job.beforeTotal then gained = true end
            end
        end
        local nm = (job.nodeDef and job.nodeDef.name) or safeName(job.handle)
        local objId = safeId(job.handle)
        local shx, shy, shz = safePos(job.handle)
        if gained then
            Gather.finishGathered(job, now, "loot confirmed")
            return
        end
        if (now - job.subAt) >= GATHER_LOOT_CONFIRM_TIMEOUT then
            -- We DID cast gather on this spot but couldn't confirm loot (bags
            -- full, or a truly different item). Cool it down for
            -- GATHERED_UNCONFIRMED_TTL so we don't fly straight back to it (the
            -- 8s RECENT_TTL used to, causing the same-node re-visit) -- a bags-
            -- full node still returns later once space clears.
            if shx then ghostBlacklist(shx, shy, shz, now, GATHERED_UNCONFIRMED_TTL) end
            AA.Log:Warn(LOG, "Gather: loot not confirmed in time (bags full or a different item?) for %s id=%s, %ds cooldown.",
                nm or "node", tostring(objId or "?"), GATHERED_UNCONFIRMED_TTL)
            finishGatherCycle(job, job.targetKey)
        end
        return
    end

    if sub == "vein_wait" then
        -- Classic vein, mid-way through its uses: see AA._HerbMinerClassic.VEIN.
        Gather.veinWaitTick(job, now)
        return
    end

    -- Unknown sub-state -- fail safe, don't wedge.
    AA.Log:Error(LOG, "Gather: unknown sub-state '%s' for %s, skipping.",
        tostring(sub), (job.nodeDef and job.nodeDef.name) or safeName(job.handle) or "node")
    finishGatherCycle(job, job.targetKey)
end

local function gatherStepTick(now)
    local job = Gather.job
    if not job then Gather.state = "idle"; return end
    local ok, err = pcall(gatherStepTickInner, job, now)
    if not ok then
        AA.Log:Error(LOG, "Gather state machine error in '%s': %s. Skipping the node.", tostring(job.sub), tostring(err))
        finishGatherCycle(job, job.targetKey)
    end
end

-- Shared travel step for a REAL node target (live-scan OR Route Mode's
-- opportunistic divert): fly/walk to (x,y,z) and, on arrival, hand off to
-- beginGatherJob. Applies Travel Form (Druid) when enabled. Also clears the
-- line-follower's "already issued" marker so line-following re-issues a
-- fresh MoveTo the instant we return to it instead of assuming it's still
-- en route to wherever it was heading before the divert.
-- Fix C: short hops WALK instead of flying. A full flight cycle
-- (takeoff/climb/cruise/descend) for a <20yd hop is slower than just
-- walking AND can wedge (observed "CLIMBING stuck" on a 19yd divert log).
-- Horizontal (X/Y) only, consistent with the flythrough arrival metric used
-- by routeLineFollowTick. Scoped to gather-target approaches (this function)
-- only -- the line-follower's flythrough cruise deliberately never lands
-- regardless of leg length, and forcing ground-nav there would reintroduce
-- the "landing on a bare waypoint" bug that flythrough was built to fix.
-- Raised 25 -> 40 (was 20 before that): a post-bounce/near-miss retry
-- (retryOrFail -> nodeFailure -> startGatherApproach re-reads the LIVE
-- grounded position) was still re-launching into a full TAKEOFF/CLIMBING
-- cycle (casting Skyward Ascent) for a node only ~34yd away because that sat
-- just outside the old 25yd cutoff -- real log: bounced off "Tranquility
-- Bloom", ended up GROUNDED ~34yd horizontal from it, failed to interact
-- twice ("arrived but node not found" -- landed on a shelf above the node),
-- then took off and climbed back to Z=312 instead of just walking over.
-- Never re-launch/climb for a node this close horizontally once already on
-- the ground -- walk to it instead.
-- RAISED 2026-08-04 (owner: "when we are diverting to nodes, we dont care about
-- terrain, we should still respect terrain and ensure we climb over or fly
-- around"). 40 was far too low, and the effect was not "walk a bit less" -- it
-- was that almost every divert became a FLIGHT leg, and the flight leg is the
-- one path with NO terrain plan.
--
-- Why that follows: Nav:MoveTo gates flight on `(gatherLike or dist >=
-- flyMinDist)` (navigation.lua:832-833). The `gatherLike or` means a gather
-- move SKIPS the 100yd nav.fly_min_distance threshold every other move obeys,
-- so the only thing keeping a divert on the ground is this constant. Anything
-- above it took off, climbed and dove for what was often a 45yd hop.
--
-- The ground path is the terrain-aware one: _startAANavGround asks AANav for a
-- corridor and hands it to Steering:Follow with a replanner, so it climbs slopes
-- and routes around walls. The flight path is point-to-point with only reactive
-- lidar/wedge recovery -- which is the "spins, looks left and right, casts Surge
-- Forward" wedge loop. Matching this to fly_min_distance puts gather diverts
-- back on the same rule as everything else: walk it unless it is genuinely far.
--
-- LOWERED TO 50 on 2026-08-06 (owner: "we should ALWAYS fly, unless we are
-- already landed and can quickly walk to a node within 50 yards"). This MUST
-- track nav.fly_min_distance, which moved to 50 in the same change: this file
-- decides whether to pass opts.gather, and Navigation then applies its own
-- grounded-and-within-50 test to what it was passed. If the two numbers
-- disagree, a hop this file chose to walk gets flown by Navigation anyway --
-- the decision would be made twice, by two rules, and the second one wins.
local WALK_INSTEAD_OF_FLY = 50   -- yd horizontal: walk (no takeoff) to a node within this range (was 100, 40, 25, 20)

-- The vertical test used to be |dz| <= 20 unconditionally, and that was the
-- second half of the same bug: a node 25yd away but 25yd up a ledge failed it
-- and got a flight leg for a 25yd hop. Height difference is NOT the question --
-- AANav is perfectly able to route up a slope or around to a ramp ("climb
-- over"). The real question the old test was reaching for is "am I already on
-- the ground, or am I cruising above this thing", and airborne is now read
-- directly rather than inferred from dz. The generous grounded cap remains so a
-- node on a cliff face hundreds of yards overhead still dives rather than
-- walking into the rock below it.
local WALK_MAX_VERTICAL = 60     -- yd: max |dz| still worth a ground route when ALREADY GROUNDED (was 20, and applied airborne too)

local function horizDistFromPlayer(x, y)
    local px, py
    local ok = pcall(function() px, py = AA.ObjectManager:GetPlayerPosition() end)
    if not ok or not px then return nil end
    local dx, dy = px - x, py - y
    return (dx * dx + dy * dy) ^ 0.5
end

-- === STAND BESIDE THE NODE, NOT ON IT (issue #81) ==========================
--
-- Owner, 2026-11-20: "bot tries to stand ON TOP of the node, it should stand
-- like 1.5yd away". Every ground leg to a node used to target the node's own
-- centre. A vein is solid: its centre is inside the rock, off the mesh or
-- behind a wall, so AANav snaps the goal to whatever poly is nearest it --
-- often the far side or the top of the outcrop -- and Steering grinds into
-- the vein ("couldn't close to 5yd" from 17 yd, re-planned 25 / 68 / 26 / 18
-- waypoints in six seconds). The goal is now a point STAND_OFF_YD out from
-- the node's edge on the bot's own side, which is open ground by
-- construction (the bot is standing on the far end of that line).
--
-- Node size: ObjectBoundingRadius when the native answers with a believable
-- number (pcall'd, compared inside the pcall); otherwise the node is treated
-- as a point. Capped so the stand point is always well inside
-- GATHER_INTERACT_RANGE (5 yd, horizontal), and the approach sub interacts
-- the moment the bot is inside that range wherever the walk happens to be.
-- Walk lineage only (no flying): a flyer's leg lands from overhead, where
-- the centre is the right aim.
Gather.STAND_OFF_YD = 1.5
Gather.STAND_OFF_MAX_YD = 3.5
function Gather.standOffPoint(x, y, z, handle)
    local px, py, pz = safePlayerPos()
    if not (px and x and y) then return x, y, z end
    local dx, dy = px - x, py - y
    local d = (dx * dx + dy * dy) ^ 0.5
    if d < 0.1 then return px, py, pz or z end
    local r = 0
    if handle ~= nil then
        local f = (AA.Native and AA.Native.ObjectBoundingRadius) or (Host and Host.ObjectBoundingRadius)
        if type(f) == "function" then
            pcall(function()
                local v = f(objPtr(handle))
                if type(v) == "number" and v > 0 and v < 3 then r = v end
            end)
        end
    end
    local want = math.min(Gather.STAND_OFF_MAX_YD, r + Gather.STAND_OFF_YD)
    if d <= want then return px, py, pz or z end
    return x + dx / d * want, y + dy / d * want, z
end

function startGatherApproach(x, y, z, targetKey, nodeName, nodeId)
    -- Bug 2 guard: this is the single funnel every gather approach travels
    -- through (fresh detections AND every retry-driven live-position
    -- re-read), so it's the right chokepoint to reject a garbage destination
    -- BEFORE it ever reaches Navigation:MoveTo/AA.Flight:StartFlight -- never
    -- issue a MoveTo/StartFlight to (0,0,0) or an implausible jump.
    local sameTarget = (Gather.targetKey == targetKey) and Gather.targetPos or nil
    local refX = sameTarget and sameTarget.x
    local refY = sameTarget and sameTarget.y
    local refZ = sameTarget and sameTarget.z
    if not isValidLivePos(x, y, z, refX, refY, refZ) then
        AA.Log:Warn(LOG, "Gather: rejecting an invalid live position for %s id=%s (%s, %s, %s), not travelling there.",
            tostring(nodeName or "node"), tostring(nodeId or "?"), tostring(x), tostring(y), tostring(z))
        if sameTarget then
            -- Reuse the last known-good position for this exact node instead
            -- of the bad read -- same bounded retry/defer path every other
            -- genuine gather failure uses.
            retryOrFail(Gather.job, refX, refY, refZ, nodeName, nodeId,
                "invalid live position read (0,0,0/non-finite/implausible jump)", targetKey)
        else
            -- No prior good position for this target to fall back on (e.g. a
            -- brand-new detection with a garbage first read) -- abandon this
            -- divert cleanly without traveling anywhere; the route/detector
            -- simply reconsiders on a later pass.
            Gather.state = "idle"
            Gather.job = nil
        end
        return
    end

    -- ELITE AVOIDANCE. Same chokepoint and the same shape as the invalid-position
    -- rejection above -- every approach travels through here, so one guard covers
    -- all seven call sites and none of them can be forgotten.
    --
    -- NEW TARGETS ONLY (`not sameTarget`). A retry means we are already committed
    -- and probably already standing there; bailing mid-job would strand
    -- Gather.job, and if an elite has actually engaged us the combat yield owns
    -- that situation, not this. This is about not CHOOSING a bad node.
    --
    -- Blacklisted on the spot rather than merely skipped: without it the very
    -- next scan re-picks the same node, re-scans the same elite and logs the same
    -- line ~10x a second. The TTL is the ordinary ghost TTL, so a patrolling
    -- elite that wanders off frees the node again on its own.
    if not sameTarget and S:Get("avoid_elites") ~= false then
        local elite = Gather.eliteNear(x, y, z)
        if elite then
            AA.Log:Info(LOG, "Gather: skipping %s id=%s, %s (elite) is within %dyd.",
                tostring(nodeName or "node"), tostring(nodeId or "?"),
                tostring(elite), Gather.ELITE_RADIUS)
            ghostBlacklist(x, y, z, GetTime(), GATHERED_UNCONFIRMED_TTL)
            Gather.state = "idle"
            Gather.job = nil
            return
        end
    end

    -- Never-arrived bounded-retry anchor (see GATHER_MOVING_REISSUE_CAP/
    -- GATHER_MOVING_TOTAL_CAP_SECS above): only stamp/reset on a genuinely
    -- NEW node commit (targetKey actually changing) -- a same-node watchdog
    -- re-issue must NOT reset this, or "total time committed" could never
    -- accumulate and the cap would never fire.
    local isNewNode = (Gather.targetKey ~= targetKey)

    Gather.state = "moving"
    Gather.targetKey = targetKey
    Gather.targetPos = { x = x, y = y, z = z }
    Gather.targetName = nodeName
    Gather.targetId = nodeId
    -- Commit record for combatYieldTick (see Gather.heldNode's own comment
    -- at its declaration) -- set the instant we commit to this node, well
    -- before any flight/walk leg even starts, so a combat interruption at
    -- ANY point in the approach (still airborne, just landed, or mid-hop)
    -- always has a precise spot to resume. Not cleared by a combat yield --
    -- only finishGatherCycle (genuinely done: gathered, deferred past
    -- NODE_RETRY_BUDGET, or depleted) clears it.
    Gather.heldNode = { x = x, y = y, z = z, targetKey = targetKey, name = nodeName, id = nodeId }
    -- Watchdog anchor (see the "moving" branch in gatherTick below) -- reset
    -- on every issue/re-issue so the watchdog always measures time since the
    -- LAST attempt to actually get this MoveTo/StartFlight call through, not
    -- since the node was first committed to.
    Gather.movingSince = GetTime()
    if isNewNode then
        Gather.approachStartedAt = GetTime()
        Gather.movingReissues = 0
        Gather.movingLastDist = nil
    end
    -- Overshoot/bounce tracker (see GATHER_OVERSHOOT_NEAR_YD above) -- reset
    -- on every issue/re-issue right alongside the watchdog anchor, so a
    -- retried approach always measures its own fresh closest-approach, never
    -- a stale one from a prior attempt at this same node.
    Gather.approachMinDist = nil
    Gather.approachMinDistAt = nil
    if RouteMode then RouteMode.lastMoveKey = nil end

    -- Short hop -> plain ground MoveTo (no gather/flythrough/flightForm --
    -- no takeoff at all). Long hop -> the normal gather flight profile.
    -- This composes with the 3yd-interact fix: for a <=20yd hop it's one
    -- continuous ground move straight to within GATHER_INTERACT_RANGE of
    -- the live node, then gather -- no flight involved at all.
    --
    -- For the >20yd (airborne) case, flightForm=783 (Travel Form) is set for a
    -- Druid ONLY when "Use Travel Form" is ticked; otherwise flightForm stays
    -- nil and Navigation summons the flying mount the user selected in
    -- Navigation -> Settings. (Historically flightForm was forced on for all
    -- Druids because opts.flightForm=nil + gather=true used to make Navigation
    -- summon a real flying mount that timed out -- "Mount timeout after 3s",
    -- repeated, node never gathered. That summon path now honors the selected
    -- flying mount and is flood-safe, so the choice is the user's again.)
    local hop = horizDistFromPlayer(x, y)
    -- Walk (no takeoff) only when we're ALREADY ON THE GROUND near the node:
    -- close horizontally AND roughly at its level. A big vertical gap means
    -- we're cruising above it -> still dive (never try to ground-walk from the
    -- air). Fixes: grounded + a node ~24yd away took off, climbed and dove
    -- instead of just walking. (User: "within 25yd, just walk if already landed.")
    local _pz
    pcall(function() local _; _, _, _pz = AA.ObjectManager:GetPlayerPosition() end)
    local vgap = _pz and math.abs(_pz - z) or 1e9
    -- Airborne is read directly instead of being inferred from dz (see the
    -- WALK_MAX_VERTICAL comment). Unreadable defaults to AIRBORNE, i.e. dive:
    -- guessing "grounded" while actually cruising is the failure that walks the
    -- character off a cliff edge toward a node far below.
    local airborne = AA.SafeBool(true, function()
        return (IsFlying and IsFlying()) or (IsFalling and IsFalling()) or false
    end)
    -- Set by the ground -> flight escalation in the MoveTo callback below when
    -- AANav reported no corridor to THIS node. Without it, re-entering here
    -- would recompute the same walkIt and walk into the same missing corridor
    -- forever. Keyed to the node, so escalating one never forces flight on the
    -- next one.
    local forceFly = (Gather._escalatedToFlight == targetKey)
    local walkIt = (not forceFly)
                    and (hop ~= nil and hop <= WALK_INSTEAD_OF_FLY
                         and not airborne and vgap <= WALK_MAX_VERTICAL)
    -- CLASSIC: ALWAYS WALK. There is no flying in 1.60, so the flight branch
    -- below hands Navigation `gather = true` with a nil flightForm, which makes
    -- Nav:_ensureMounted summon the configured FLYING mount -- a mount the
    -- character cannot have. That is the "Mount timeout after 3s, node never
    -- gathered" failure this file already records at the top of this function,
    -- and on classic it is not an edge case: WALK_INSTEAD_OF_FLY is 50yd and
    -- the nodes measured live were 149yd (Copper Vein 1731) and 183yd
    -- (Silverleaf 1617) away, so EVERY node takes the flight branch.
    -- Detection alone would not have been enough. [CBGATH-4.11]
    if AA._HerbMinerClassic.ensure() and AA._HerbMinerClassic.noFlight() then
        walkIt = true
    end
    -- Overshoot/bounce recovery (see GATHER_OVERSHOOT_NEAR_YD above) only
    -- ever applies to a real flight leg -- a short ground hop already has
    -- its own reliable arrival logic (gatherStepTickInner's "approach" sub,
    -- GATHER_APPROACH_TIMEOUT) and never bounces in the way a dive can.
    Gather.approachIsFlight = not walkIt
    local opts
    if walkIt then
        -- arriveWithin: a gather node only has to be INSIDE INTERACT RANGE,
        -- not on steering's 1.5 yd arrival tolerance. Measured live
        -- 2026-09-24, over and over, and it is the owner's "it didnt get into
        -- interactable range either for the node, i had to manually move":
        --   waypoints ran out 4 yd short of the goal -- replanning (1/2).
        --   replan did not close the gap (4 yd -> 4 yd) -- giving up.
        --   Gather: flight leg wedged/unreachable ... deferring to next lap
        -- Four yards from a herb this file will happily interact with at five.
        -- The walk-to-interact handoff below still closes any remaining gap;
        -- this only stops nav calling a finished route a failure.
        opts = { owner = "interaction", arriveWithin = GATHER_INTERACT_RANGE }
        -- Say it out loud to Navigation on classic rather than relying on the
        -- absence of `gather`/`flightForm` to mean "do not take off".
        if AA._HerbMinerClassic.noFlight() then opts.groundOnly = true end
    else
        local isDruid = false
        pcall(function() isDruid = select(2, UnitClass("player")) == "DRUID" end)
        -- Travel Form (Druid, 783) only when the player is a Druid AND has
        -- "Use Travel Form" ticked. Otherwise flightForm stays nil and
        -- Navigation summons the flying mount selected in Navigation ->
        -- Settings (a non-Druid, or a Druid who unticked Use Travel Form to
        -- ride their own mount). A nil flightForm no longer means "walk" --
        -- see Nav:_ensureMounted's configured-flying-mount summon.
        local useTravelForm = isDruid and S:Get("use_travel_form")
        local flightForm = useTravelForm and TRAVEL_FORM_SPELL_ID or nil
        opts = { owner = "interaction", gather = true, flightForm = flightForm }
    end

    -- Walk to a standable point beside the node, not into it (see
    -- Gather.standOffPoint). The node's own x/y/z stay the reference for every
    -- range check below; only the walk's goal moves.
    local gx, gy, gz = x, y, z
    if walkIt and AA._HerbMinerClassic.noFlight() then
        gx, gy, gz = Gather.standOffPoint(x, y, z)
    end
    local ok, err = pcall(function()
        AA.Navigation:MoveTo(gx, gy, gz, function(success, why)
            if not AA.running then return end -- bot stopped mid-flight; stay inert
            -- Refused because the bot is PAUSED: not a failure of this node.
            -- Stay committed; the moving watchdog re-issues after resume
            -- (gatherTick restarts its clocks then). Booking it as a wedge
            -- spent all three retries on one node inside a second (#81).
            if not success and why == "paused" then return end
            -- GROUND -> FLIGHT ESCALATION (2026-08-04). "Climb over OR fly
            -- around" needs both halves. Raising WALK_INSTEAD_OF_FLY to 100
            -- puts most diverts on the AANav ground corridor, which climbs and
            -- routes around -- but AANav does not cover everything, and a node
            -- with no corridor to it used to still get reached because the old
            -- 40yd threshold flew there by default. Without this branch that
            -- node would now simply fail and be deferred.
            --
            -- Only "no route" escalates. A walk that was ROUTED and then failed
            -- (stuck, replan exhausted, wedged) is a different problem, and
            -- flying it would just be a second way to fail at the same spot --
            -- that still goes to the bounded retry below.
            -- NEVER on classic: "fly around instead" has nothing to fly with,
            -- so escalating would swap a walk that failed for a mount summon
            -- that cannot succeed. A node with no ground corridor is simply
            -- deferred there, which is the honest outcome.
            if not success and walkIt and why == "no route"
               and not AA._HerbMinerClassic.noFlight()
               and Gather._escalatedToFlight ~= targetKey then
                Gather._escalatedToFlight = targetKey
                AA.Log:Debug(LOG,
                    "Gather: no ground corridor to %s id=%s, flying around instead.",
                    tostring(nodeName or "node"), tostring(nodeId or "?"))
                startGatherApproach(x, y, z, targetKey, nodeName, nodeId)
                return
            end
            if success then
                Gather._escalatedToFlight = nil
                beginGatherJob(targetKey)
            elseif walkIt and (horizDistFromPlayer(x, y) or 1e9) <= GATHER_INTERACT_RANGE then
                -- Steering drives to the node's exact point and stalls there
                -- ("blocked: low/wall" at the node, measured 2026-11-07, 7 stalls
                -- at one vein). Already inside interact range is arrival, not
                -- a wedge: hand off, do not spend a retry or defer the node.
                AA.Log:Debug(LOG, "Gather: nav stalled but within interact range of %s id=%s, gathering.",
                    tostring(nodeName or "node"), tostring(nodeId or "?"))
                beginGatherJob(targetKey)
            else
                -- Flight-leg FAILURE (e.g. the flight engine's anti-wedge
                -- watchdog: "[Flight] WEDGED -- aborting leg after 2 recovery
                -- attempts", or any other can't-reach-by-air abort). This
                -- callback is ONLY ever invoked by Nav's own completion/
                -- failure path -- a combat-triggered stop goes through
                -- AA.Navigation:Stop() instead (see combatYieldTick), which
                -- CLEARS the callback WITHOUT invoking it. So success==false
                -- here can never be a combat interruption; it's always a
                -- genuine non-combat navigation failure. Bounded retry via
                -- nodeFailure -- below NODE_RETRY_BUDGET this is log-only (no
                -- blacklist at all), so the node stays eligible and we try it
                -- again; only once the budget's exhausted do we defer it
                -- (short temp blacklist) to the next lap.
                -- Named for the leg it was: on the walk lineage every leg is a
                -- walk, and "flight leg" sent #81's reader looking for a
                -- flight that never happened.
                retryOrFail(nil, x, y, z, nodeName, nodeId,
                    string.format("%s leg failed or unreachable (%s)", walkIt and "walk" or "flight", tostring(why or "no reason")),
                    targetKey)
            end
        end, nil, opts)
    end)
    if not ok then
        AA.Log:Error(LOG, "Nav:MoveTo raised an error: %s", tostring(err))
        Gather.state = "idle"
        Gather.targetKey = nil
        Gather.targetPos = nil
        Gather.targetName = nil
        Gather.targetId = nil
    end
end

-- Opportunistic detector (Route Mode only): nearest ENABLED, EXISTING,
-- not-on-cooldown real node (matched by matchNodeCandidate - catch-all,
-- id, or NAME, see above) within GATHER_DETECT_RADIUS horizontally (plus
-- the split vertical tolerance - see passesScanGate). THIS is the
-- ghost-node fix -- it only ever returns something that IS a live
-- ObjectManager object right now, so a mined/herbed spawn point that has
-- dropped out of the manager is simply invisible to it: we fly past it,
-- never toward it, because there is nothing here to detect.
-- Fix 2 (nearest + prompt): AA.ObjectManager.gameobjects is table.sort'd by
-- 3D distance (see object_manager.lua), and this loop `return`s on the
-- FIRST entry that clears every gate (existence, scan gate, name/id/
-- catch-all match, not-recent, not ghost/persistently blacklisted, not
-- cave-pending) - so it commits to the NEAREST eligible node, not just the
-- nearest node period, and it does so the instant that node clears the
-- gates (no extra debounce/settle beyond the checks themselves). The one
-- caller (gatherTick, below) calls startGatherApproach on this same tick
-- and returns immediately - no delay is inserted between DETECT and COMMIT.
-- === ROUTE DIRECTION (owner report 2026-09-14) ============================
-- "sometimes it follows the route perfectly, then the first few nodes re-spawn
-- again and it runs backwards to go back to those nodes".
--
-- Two causes, both in the divert below:
--   1. AA.ObjectManager.gameobjects is NOT distance-sorted (measured
--      2026-09-01: a 173yd Bench sat before a 13yd bobber; see
--      aa/systems/object_manager.lua -- the only table.sort there is inside
--      FindFar). The old loop RETURNED THE FIRST eligible node, so a respawn
--      far behind us that happened to sit early in the list beat a node right
--      in front -- the "nearest" claim in the comment above was never true.
--   2. With a route selected, ANY eligible node within GATHER_DETECT_RADIUS
--      (300yd) could divert us, including spawns the route already passed.
-- So: every eligible candidate is collected and the NEAREST wins, and while a
-- route is being flown a node whose nearest route point lies BEHIND our line
-- position is skipped unless it is within ROUTE_BEHIND_ALLOW_YD -- a node we
-- are practically on top of is still worth the stop; one back down the line
-- is picked up on the next lap instead.
-- Fields on Gather, not file locals: this chunk sits at PUC-Lua 5.1's 200-local cap.
Gather.ROUTE_BEHIND_ALLOW_YD = 40
Gather.routeNodeIdxCache = {}     -- "<sig>|<x>,<y>" -> nearest waypoint index

-- -> true when (x, y) is behind the route position by more than the allowance.
function Gather.routeNodeIsBehind(x, y, horizDist)
    local RM = RouteMode
    if not (RM and RM.buildDone and RM.index and RM.index > 0) then return false end
    local wps = RM.waypoints
    local n = wps and #wps or 0
    if n < 3 then return false end
    if (horizDist or 0) <= Gather.ROUTE_BEHIND_ALLOW_YD then return false end
    -- Route Mode is unavailable on the vanilla-lineage builds -- no usable
    -- coordinates exist for them ([CBGATH-4.10]). Checked here as well as
    -- in the settings splice so a persisted selection cannot act.
    if AA._HerbMinerClassic.routeBlocked() then return false end
    if (S:Get("route_select") or "none") == "none" then return false end
    local ck = string.format("%s|%.0f,%.0f", tostring(RM.sig), x, y)
    local j = Gather.routeNodeIdxCache[ck]
    if not j then
        local bestD
        for i = 1, n do
            local w = wps[i]
            local dx, dy = w.wx - x, w.wy - y
            local d2 = dx * dx + dy * dy
            if not bestD or d2 < bestD then j, bestD = i, d2 end
        end
        Gather.routeNodeIdxCache[ck] = j
    end
    -- Steps AHEAD along the loop from where we are; more than half a lap ahead
    -- means it is actually behind us.
    local ahead = (j - RM.index) % n
    return ahead > n / 2
end

-- === NODES NOT TO TAKE: OFF THE ROUTE'S LEVEL, OR SOMEONE ELSE'S (2026-11-08)
--
-- Two owner/user suggestions:
--   "if the z offset (height) differs too much from the last waypoint - ignore"
--   "if it's already being gathered by someone else - ignore"
--
-- HEIGHT. The reference is the WALKED ROUTE, because that is the only height
-- this file keeps that means "where the bot can get to": RouteMode.waypoints
-- carry the recorded world z of a user route. A node is compared against the
-- LAST waypoint passed, the one being walked to, and the route point nearest
-- the node (via the routeNodeIsBehind index cache), and is only skipped when
-- it is more than `max_route_height` yards from ALL of them. The nearest point
-- is there because the opportunistic scan sees 300yd ahead: a node beside a
-- later, higher stretch of the same route is reachable, just not from here.
-- Applied only where the route is WALKED (noFlight lineage) -- a flyer
-- reaches any ledge, so retail never skips on height. No route, a map-%
-- route (its z is a TraceLine guess) or a waypoint z of exactly 0 (what the
-- route parser writes for a missing z) gives no reference: not skipped.
-- 15yd default: the grounded scan gate already allows 35 from the player,
-- and a ledge or cave shelf is typically 8-20 above the floor beneath it; a
-- node right beside a recorded path is within a few yards.
--
-- BUSY. Another player (AA.ObjectManager.players never holds us) standing
-- within BUSY_RADIUS of the node AND either positively casting, or -- on the
-- classic lineage -- the node's own flag reads a loot window open on it
-- (gatherableNow == false; measured to mean ours OR another player's). The
-- cast is read from the combat log by GUID (AA.ClassicCasts, the client
-- answers UnitCastingInfo only for tokens on 1.60), then UnitCastingInfo /
-- UnitChannelInfo on the handle. ANY unreadable read is "not casting": a nil
-- is a question, never "someone is gathering".
--
-- Neither blacklists: both answers change from tick to tick, so the node is
-- only passed over THIS pass. Logged once per node and reason at Debug.
Gather.ROUTE_HEIGHT_DEFAULT = 15
Gather.BUSY_RADIUS = 5      -- yd horizontal: a gatherer stands within this of the node
Gather.BUSY_VERTICAL = 6    -- yd: and roughly at its level
Gather.skipLogged = {}
Gather.skipLoggedN = 0

-- PURE. -> tooFar, closestDz. True only when nz is more than `limit` from
-- EVERY number in refs. limit nil / <= 0 is "off"; a non-number nz or no
-- numeric reference cannot decide, so it is never too far.
function Gather.heightTooFar(nz, refs, limit)
    limit = tonumber(limit)
    if not limit or limit <= 0 or type(nz) ~= "number" or type(refs) ~= "table" then return false end
    local best
    for _, r in pairs(refs) do
        if type(r) == "number" then
            local d = nz - r
            if d < 0 then d = -d end
            if not best or d < best then best = d end
        end
    end
    if not best then return false end
    return best > limit, best
end

-- PURE. players = array of { x, y, z, casting } where casting is true only on
-- a POSITIVE read (false / nil = not known to be casting). lootOpen is true
-- only when the node's flag was READ as "loot window open". -> "casting",
-- "looting" or nil.
function Gather.busyReason(nx, ny, nz, players, lootOpen, radius, vert)
    if type(nx) ~= "number" or type(ny) ~= "number" or type(players) ~= "table" then return nil end
    radius, vert = radius or 5, vert or 6
    for _, p in ipairs(players) do
        if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
            local dx, dy = p.x - nx, p.y - ny
            if dx * dx + dy * dy <= radius * radius then
                local dz = (type(p.z) == "number" and type(nz) == "number") and (p.z - nz) or 0
                if dz < 0 then dz = -dz end
                if dz <= vert then
                    if p.casting == true then return "casting" end
                    if lootOpen == true then return "looting" end
                end
            end
        end
    end
    return nil
end

-- Route heights to judge (nx, ny) by, or nil for "no reference".
function Gather.routeHeightRefs(nx, ny)
    if not AA._HerbMinerClassic.noFlight() then return nil end
    if not AA._HerbMinerClassic.userRouteSelected() then return nil end
    local RM = RouteMode
    if not (RM and RM.buildDone and RM.coord == "world" and RM.index and RM.index > 0) then return nil end
    local wps = RM.waypoints
    local n = wps and #wps or 0
    if n == 0 then return nil end
    local refs = {}
    local function add(w)
        if w and type(w.wz) == "number" and w.wz ~= 0 then refs[#refs + 1] = w.wz end
    end
    add(wps[((RM.index - 2) % n) + 1])   -- the last waypoint passed
    add(wps[RM.index])                   -- the one being walked to
    local ck = string.format("%s|%.0f,%.0f", tostring(RM.sig), nx, ny)
    local j = Gather.routeNodeIdxCache[ck]
    if not j then
        local bestD
        for i = 1, n do
            local w = wps[i]
            local dx, dy = w.wx - nx, w.wy - ny
            local d2 = dx * dx + dy * dy
            if not bestD or d2 < bestD then j, bestD = i, d2 end
        end
        Gather.routeNodeIdxCache[ck] = j
    end
    add(wps[j])                          -- where the route passes the node
    if #refs == 0 then return nil end
    return refs
end

-- true / nil: is this player handle positively casting or channelling?
function Gather.playerCasting(p)
    local guid
    pcall(function() guid = p.guid end)
    if guid == nil then pcall(function() guid = ObjectGUID(objPtr(p)) end) end
    local M = AA.ClassicCasts or (AA.Engine and AA.Engine.ClassicCasts)
    local CL = AA.ClassicCombatLog
    if type(guid) == "string" and type(M) == "table" and type(M.Current) == "function"
       and CL and type(CL.IsRunning) == "function" then
        local okR, running = pcall(CL.IsRunning, CL)
        if okR and running then
            local okC, rec = pcall(M.Current, M, guid)
            if okC and type(rec) == "table" then return true end
        end
    end
    local ok, yes = pcall(function()
        local ptr = objPtr(p)
        if not ptr then return nil end
        local n = UnitCastingInfo and UnitCastingInfo(ptr)
        if n == nil and UnitChannelInfo then n = UnitChannelInfo(ptr) end
        if type(n) == "string" and n ~= "" then return true end
        return nil
    end)
    if ok and yes == true then return true end
    return nil
end

-- "busy" / nil for a candidate node entry.
function Gather.nodeBusy(entry, nx, ny, nz)
    if S:Get("skip_busy_nodes") == false then return nil end
    local list = AA.ObjectManager and AA.ObjectManager.players
    if type(list) ~= "table" then return nil end
    local near, r = nil, Gather.BUSY_RADIUS
    local scanned = 0
    for _, p in ipairs(list) do
        scanned = scanned + 1
        if scanned > SCAN_LOOP_CAP then break end
        local x, y, z = safePos(p)
        if type(x) == "number" and type(y) == "number"
           and math.abs(x - nx) <= r and math.abs(y - ny) <= r then
            near = near or {}
            near[#near + 1] = { x = x, y = y, z = z, casting = Gather.playerCasting(p) }
        end
    end
    if not near then return nil end
    local lootOpen = nil
    if AA._HerbMinerClassic.noFlight() and AA._HerbMinerClassic.gatherableNow(entry) == false then
        lootOpen = true
    end
    return Gather.busyReason(nx, ny, nz, near, lootOpen, r, Gather.BUSY_VERTICAL)
end

-- -> nil, or a reason the node is passed over this pass ("height" / "busy").
-- Logs each node + reason once at Debug.
function Gather.nodeSkipReason(entry, key, label, id, x, y, z)
    local reason, detail
    local ok = pcall(function()
        local limit = S:Get("max_route_height")
        if limit == nil then limit = Gather.ROUTE_HEIGHT_DEFAULT end
        local refs = Gather.routeHeightRefs(x, y)
        if refs then
            local far, dz = Gather.heightTooFar(z, refs, limit)
            if far then
                reason = "height"
                detail = string.format("%.0fyd from the route's height (limit %s)", dz, tostring(limit))
                return
            end
        end
        local busy = Gather.nodeBusy(entry, x, y, z)
        if busy then
            reason = "busy"
            detail = (busy == "casting") and "another player beside it is casting"
                or "another player is beside it with a loot window open on it"
        end
    end)
    if not ok or not reason then return nil end
    local lk = tostring(key) .. "|" .. reason
    if not Gather.skipLogged[lk] then
        if Gather.skipLoggedN >= 300 then wipe(Gather.skipLogged); Gather.skipLoggedN = 0 end
        Gather.skipLogged[lk] = true
        Gather.skipLoggedN = Gather.skipLoggedN + 1
        AA.Log:Debug(LOG, "Gather: skipping %s id=%s (%s): %s.", tostring(label or "node"),
            tostring(id or "?"), reason, detail or "")
    end
    return reason
end

-- accept (optional): function(c) -> bool, a cheap pre-filter on each sorted
-- candidate { x, y, z, key, hd, label } run BEFORE the expensive gates (the
-- on-the-way retarget uses it so the nearest node "on the way" is found even
-- when a nearer one lies behind the bot).
local function findOpportunisticNode(now, accept)
    if not HAVE_OM or not AA.ObjectManager.gameobjects then return nil end
    local bases = enabledBaseNames()
    if #bases == 0 and not catchAllEnabled() then return nil end
    local px, py, pz = safePlayerPos()
    local flying = isAirborne()
    local vertBelow = 350  -- hardcoded vertical scan (slider removed)
    local scanned = 0
    -- PASS 1 (cheap gates only): collect every eligible candidate. The list is
    -- NOT distance-sorted, so returning the first match picked an arbitrary
    -- one -- see ROUTE DIRECTION above.
    local cands = {}
    for _, entry in ipairs(AA.ObjectManager.gameobjects) do
        scanned = scanned + 1
        if scanned > SCAN_LOOP_CAP then
            warnOnce("scan_cap_opportunistic", "Opportunistic-node scan hit the " .. SCAN_LOOP_CAP .. "-entry scan cap this pass, so some far or high nodes may be skipped.")
            break
        end
        if safeExists(entry) then
            local x, y, z = safePos(entry)
            if x and passesScanGate(px, py, pz, x, y, z, GATHER_DETECT_RADIUS, vertBelow, flying) then
                local rawName = safeName(entry)
                local def = matchNodeCandidate(entry, rawName, bases)
                -- Never DIVERT to a Rich Soil we can't plant in -- see Gather.soilBlocked.
                if Gather.soilBlocked(def) then def = nil end
                if def then
                    local key = tostring(entry)
                    local untilT = Gather.recent[key]
                    if not untilT or now >= untilT then
                        local hd = px and ((x - px) ^ 2 + (y - py) ^ 2) ^ 0.5 or 0
                        cands[#cands + 1] = { e = entry, x = x, y = y, z = z, key = key, hd = hd,
                                              label = rawName or def.name }
                    end
                end
            end
        end
    end
    table.sort(cands, function(a, b) return a.hd < b.hd end)
    -- PASS 2, nearest first: the expensive / side-effecting gates.
    for i = 1, #cands do
        local c = cands[i]
        local x, y, z, entry, key, label = c.x, c.y, c.z, c.e, c.key, c.label
        local posKey = ghostPosKey(x, y, z)
        local objId = safeId(entry)
        if accept and not accept(c) then
            -- Caller's pre-filter said no (e.g. not on the way).
        elseif Gather.routeNodeIsBehind(x, y, c.hd) then
            -- Behind us on the route and not close: leave it for the next lap.
        else
            -- DETECT: a live, enabled node became a candidate --
            -- throttled to once per handle (deliverable 1).
            logNodeDetected(key, label, objId, entry.distance, x, y, z)
            -- Skip point 1/3: never divert onto a ghost- or
            -- persistently-blacklisted (short-defer/cave) spot.
            if not isGhostBlacklisted(x, y, z, now) and not isPersistentlyBlacklisted(posKey) then
                -- Ghost-node FLAG filter: the object's own
                -- DynamicFlags/GameObjectFlags already say it's
                -- looted/despawning -- never commit a flight to
                -- it. Short-cooldown the spot (reuses the
                -- gathered-but-unconfirmed TTL) so it isn't
                -- immediately re-picked next tick.
                if isNodeDepleted(entry) then
                    AA.Log:Debug(LOG, "Gather: skipping %s id=%s, the flags show it is already depleted or despawning (ghost node).",
                        label, tostring(objId))
                    ghostBlacklist(x, y, z, now, GATHERED_UNCONFIRMED_TTL)
                elseif Gather.nodeSkipReason(entry, key, label, objId, x, y, z) then
                    -- Off the route's level, or another player is on it: pass
                    -- over it this pass only (logged once inside).
                -- Avoid Caves: skip (async-check) an unresolved
                -- or confirmed-indoor candidate; only an
                -- outdoor/unknown-avoid_caves-off spot passes.
                elseif not avoidCavesBlocks(posKey, x, y, z, label, objId) then
                    return x, y, z, key, entry.distance, label, objId
                end
            end
        end
    end
    return nil
end

-- ============================================================
-- Combat yield -- FLEE FIRST: while airborne we keep flying the route to fly
-- AWAY from / outrun the threat and never hand control to the rotation. Only
-- once we're actually GROUNDED (knocked down into ground travel form / off
-- the mount, i.e. couldn't escape) do we relinquish movement and let the
-- bot's own combat rotation take over. Resumes (line-following or
-- live-scan) after a short settle PLUS a capped downtime window that lets
-- AA.Upkeep's own OOC heal/eat/drink top us off before we fly away again.
-- ============================================================
local COMBAT_ENEMY_RADIUS = 30
local COMBAT_RESUME_SETTLE = 1.5
local DOWNTIME_HP_PCT = 85     -- 0..100 -- below this, hold for Upkeep to heal
local DOWNTIME_POWER_PCT = 85  -- 0..100 -- below this, hold for Upkeep to eat/drink
local DOWNTIME_MAX_WAIT = 6.0  -- never hold the relaunch longer than this, regardless

local CombatYield = {
    active = false,
    clearedAt = nil,
    downtimeStart = nil,
    -- See CombatYield.phantom. A field, not a local: this chunk is at PUC-Lua
    -- 5.1's 200-local ceiling.
    PHANTOM_SECS = 10,
    phantomState = {},
}

-- === "IN COMBAT" WITH NOTHING TO FIGHT (2026-09-30) ======================
--
-- Owner: "after fighting, it just stands there instead of going back to the
-- route". Measured live on a classic_beta warlock: UnitAffectingCombat stayed
-- TRUE while no mob targeted the player and the player held no target -- the
-- pet was fighting alone, nobody helped it (aa/systems/threat.lua now lists
-- pet attackers and Defend assists), the mob never died, and this yield never
-- released. The flag alone is not proof of a fight.
--
-- Rule: flagged in combat counts as combat while there is ANY real signal --
-- a mob on the player, a mob on the pet, or an attackable target held. With
-- none of them for PHANTOM_SECS straight, it is released. Any signal restarts
-- the window. Pure, so tools/test_gatherer_phantom_combat.lua can run it.
-- Returns true while still in combat.
function CombatYield.phantom(st, now, inCombat, engaged, onPet, hasTarget)
    if not inCombat then st.since, st.released = nil, nil return false end
    if (engaged or 0) > 0 or (onPet or 0) > 0 or hasTarget then
        st.since, st.released = nil, nil
        return true
    end
    st.since = st.since or now
    if (now - st.since) < (CombatYield.PHANTOM_SECS or 10) then return true end
    st.released = true
    return false
end

-- CLOSE ON THE ATTACKER: MELEE, FOREVER (tester #101, 2026-11-25). Yielding
-- only STOPS us, and nothing else walks a melee class to a mob fighting from
-- range: Defend targets but never moves (defend.lua), and the rotation has no
-- approach. A Cliff Stormer casting from 7-9 yd got "skip Sinister Strike: out
-- of range" for 20 s while the rogue stood and lost half its HP.
-- QuestMover:Engage is questing's kill approach (AANav past glue range,
-- Steering:Chase inside it) and is in AA.HaltMovement's list. A real fight only
-- (combat flag), a live hostile target, melee mode. On the CombatYield table,
-- not a local: this chunk is at the 200-local ceiling. Returns true when it
-- engaged. tools/test_gatherer_engage_attacker.lua runs it.
function CombatYield.engageAttacker(AA)
    if not (AA.Flavour and AA.Flavour:IsClassic() and AA.QuestMover and AA.ObjectManager) then
        return false
    end
    if not (AA.SafeBool(false, UnitAffectingCombat, "player")
        and AA.SafeBool(false, UnitCanAttack, "player", "target")
        and not AA.SafeBool(true, UnitIsDeadOrGhost, "target")) then
        return false
    end
    local engaged = false
    pcall(function()
        if AA.QuestMover:Mode() ~= "melee" then return end
        local uw = AA.Unwrap or function(v) return v end
        local tg = uw(UnitGUID("target"))
        if not tg then return end
        for _, u in ipairs(AA.ObjectManager:List("enemies")) do
            if uw(u.guid) == tg then
                AA.QuestMover:Engage(u)
                engaged = true
                break
            end
        end
    end)
    if engaged then CombatYield.engaged = true end
    return engaged
end

local function inCombatOrThreatened()
    -- Only yield for enemies ACTUALLY ENGAGED ON US (a mob targeting the player),
    -- not just any hostile nearby. The open world is full of unaggroed hostile
    -- mobs, so the old "any enemy within 30yd" check made it yield to "combat"
    -- constantly while it was just flying past them. AA.Threat tracks who's
    -- engaged on the player (UnitTarget(mob)==player), which is the real signal
    -- -- and, since 2026-09-30, who is on the PET.
    local engaged, onPet = 0, 0
    if AA.Threat then
        pcall(function() engaged = tonumber(AA.Threat:GetEngagedCount()) or 0 end)
        pcall(function() onPet = tonumber(AA.Threat:GetPetAttackerCount()) or 0 end)
    end
    local inCombat = AA.SafeBool(false, UnitAffectingCombat, "player")
    if not inCombat then
        CombatYield.phantom(CombatYield.phantomState, GetTime(), false)
        return engaged > 0 or onPet > 0   -- a fight only the pet is in still holds us (2026-10-01)
    end
    local hasTarget = AA.SafeBool(false, UnitExists, "target")
        and AA.SafeBool(false, UnitCanAttack, "player", "target")
        and not AA.SafeBool(true, UnitIsDeadOrGhost, "target")
    local st = CombatYield.phantomState
    local was = st.released
    local still = CombatYield.phantom(st, GetTime(), true, engaged, onPet, hasTarget)
    if not still and not was then
        AA.Log:Warn(LOG, "Combat: flagged in combat for %ds with nothing on us or the pet and no target, resuming.",
            CombatYield.PHANTOM_SECS)
    end
    return still
end

-- (isAirborne() now lives up near the ForceTaint safety helpers - the
-- node-detection scan gate needs it too - see passesScanGate.)

-- HP or primary power below the downtime thresholds -- used ONLY to decide
-- whether to hold the post-combat relaunch a few extra seconds so
-- AA.Upkeep's own OOC heal/eat/drink can top us off before we fly away
-- (flying would interrupt eating/drinking). Never blocks longer than
-- DOWNTIME_MAX_WAIT regardless of the outcome here.
-- AA.Unit HAS ONLY Form AND Power (aa/core/compat.lua:256,294). This read used
-- AA.Unit.HpPct and AA.Unit.PowerPct, neither of which has ever existed, so both
-- calls were pcall(nil, "player") -- always false, and the whole downtime hold
-- below was unreachable. Exactly what this file's own warning at the foot
-- predicts: treat every unguarded AA.Unit.<Something> as a bug until proven
-- otherwise. AA.HpPct (aa/core/taint.lua:351) and AA.Unit.Power are the real,
-- already-laundered calls.
local function lowOnResources()
    local ok, hp = pcall(AA.HpPct, "player")
    if ok and type(hp) == "number" and hp < DOWNTIME_HP_PCT then return true end
    if AA.Unit and AA.Unit.Power then
        local ok2, cur, max = pcall(AA.Unit.Power, "player")
        cur, max = AA.UnwrapNum and AA.UnwrapNum(cur) or cur,
                   AA.UnwrapNum and AA.UnwrapNum(max) or max
        if ok2 and type(cur) == "number" and type(max) == "number" and max > 0
            and (cur / max) * 100 < DOWNTIME_POWER_PCT then
            return true
        end
    end
    return false
end


-- Returns true if the caller should skip the rest of gatherTick this tick
-- (either actively yielding on the ground, or still settling/recovering
-- before resume).
local function combatYieldTick(now)
    local threatened = inCombatOrThreatened()

    if threatened then
        if isAirborne() then
            -- Try to fly away first: stay in the air, keep flying the
            -- route/gather target -- never stop nav or hand off to the
            -- rotation while we can still outrun the threat on wings. If we
            -- were mid-yield (e.g. remounted and took back off after being
            -- knocked down) clear that immediately so line-following/
            -- detection resumes without waiting for combat to fully clear.
            if CombatYield.active then
                CombatYield.active = false
                CombatYield.clearedAt = nil
                CombatYield.downtimeStart = nil
                AA.Log:Debug(LOG, "Gather: airborne, resuming flight instead of yielding.")
            end
            return false
        end

        -- Grounded and threatened  -- couldn't escape, NOW yield.
        CombatYield.clearedAt = nil

        -- Bug-1 fix (independent re-launch): a gather JOB already committed
        -- (Gather.state=="gathering", Gather.job set) means we already
        -- landed on/near the live node  -- approaching, interacting, casting,
        -- or confirming loot. The OLD behavior unconditionally abandoned
        -- Gather.state/job here (every combat tick, "moving" or
        -- "gathering" alike) and captured a pendingResume {x,y,z} snapshot
        -- to be re-approached later via startGatherApproach, which
        -- recomputes hop-distance from that STORED point once combat
        -- clears. A combat knockback (or simply time passing during the
        -- settle+downtime hold while something nudges the character) can
        -- leave the player farther than WALK_INSTEAD_OF_FLY (20yd) from
        -- that stored point by the time the resume runs  -- so
        -- startGatherApproach took the LONG-hop branch (opts.gather=true,
        -- opts.flightForm=783) and launched an honest-to-goodness NEW
        -- flight leg for what should have been a few-yard hop back to a
        -- node we never actually left. That is exactly the reported "lands,
        -- then takes off again before interacting"  -- and it is INDEPENDENT
        -- of bug 2 (it doesn't require the Travel Form toggle-off at all).
        --
        -- Fix: a job already active never needs re-approaching by flight  --
        -- its own "approach" sub (gatherStepTickInner) already re-issues a
        -- plain groundOnly MoveTo every tick regardless of how far a
        -- knockback pushed us, so simply FREEZING (not clearing)
        -- Gather.state/job here lets it resume the EXACT same step with, at
        -- most, a ground-only hop in between  -- never flight. Only a
        -- still-mid-FLIGHT interruption (Gather.state=="moving", no job
        -- committed yet  -- the aircraft was forced down before ever reaching
        -- the node) keeps the original teardown+pendingResume path below,
        -- which genuinely needs a fresh approach leg (and is untouched).
        local jobActive = (Gather.state == "gathering") and (Gather.job ~= nil)

        if not CombatYield.active then
            CombatYield.active = true
            -- Only stop nav (and only log) on the ENTER edge  -- never spam
            -- Stop() every tick while combat persists.
            -- STOP MOVING, WHATEVER WE WERE DOING. This used to require
            -- Gather.state to be "moving" or "gathering" -- but while following
            -- the ROUTE LINE the state is "idle": routeLineFollowTick drives
            -- navigation directly and the job state machine only wakes for a
            -- divert. So route movement was never stopped, and the character was
            -- towed along the flight line for the whole fight. Owner, live:
            -- "we cant run around whilst being attacked, stand fight, kill,
            -- loot, resume route."
            --
            -- Freezing gatherStepTick was never enough on its own either: it
            -- stops us ISSUING a new leg, it does not halt the one already in
            -- the air. AA.HaltMovement is the single stop path that covers
            -- Steering, ClickToMove, Travel, Flight and Interact together
            -- (aa/core/halt.lua), so nothing keeps driving.
            if HAVE_NAV then pcall(function() AA.Navigation:Stop() end) end
            if AA.HaltMovement then pcall(AA.HaltMovement, "gatherer: combat") end
            if RouteMode then RouteMode.lastMoveKey = nil end

            if jobActive then
                -- A channeled gather cast is reliably CANCELLED by taking
                -- combat damage, but isCastingNow() can't tell "cancelled"
                -- apart from "already finished" -- if we freeze mid-cast
                -- (sub=="wait_cast"), thawing later would otherwise see
                -- isCastingNow()==false on the very first post-combat tick
                -- and jump straight to "confirm_loot" assuming success, find
                -- no loot, and after a short timeout call finishGatherCycle
                -- DIRECTLY -- skipping the normal bounded interact/cast retry
                -- entirely. That is exactly the reported "fights the mob,
                -- then abandons the node with no retry" bug for the case
                -- where the mob's first hit lands mid-cast. Roll back to
                -- "approach" here so the real bounded retry runs instead of
                -- silently treating an interrupted cast as a success.
                if Gather.job.sub == "wait_cast" or Gather.job.sub == "confirm_cast" then
                    AA.Log:Debug(LOG, "Gather: combat interrupted the cast (sub=%s) on %s id=%s. Will re-interact after combat rather than assume it finished.",
                        tostring(Gather.job.sub), Gather.targetName or "node", tostring(Gather.targetId or "?"))
                    Gather.job.sub = "approach"
                end
                AA.Log:Debug(LOG, "Gather: grounded in combat while working %s id=%s (sub=%s), freezing in place, no re-launch.",
                    Gather.targetName or "node", tostring(Gather.targetId or "?"), tostring(Gather.job.sub))
            elseif Gather.heldNode then
                -- Not yet a live job -- covers BOTH: still mid-flight/transit
                -- toward the node, AND already grounded (landed) but the
                -- async MoveTo-success callback hasn't run beginGatherJob
                -- yet. Gather.heldNode (see its declaration) is set the
                -- instant startGatherApproach commits to this node and is
                -- NEVER cleared by the "not jobActive" reset below, so it's
                -- available here regardless of which transient Gather.state
                -- (moving/idle/cooldown) we happened to be in the exact tick
                -- combat was detected -- closing the "aggro the instant it
                -- lands, before the job fully began" gap. Re-verified live
                -- (ghost-safe) before we act on it again via
                -- startGatherApproach/beginGatherJob, so a stale/no-longer-
                -- real target is harmless.
                -- Track how many times THIS position has been re-armed for
                -- resume (survives across the capture/consume cycle via
                -- Gather.pendingResumeKey/Attempts, which the consumer below
                -- never touches) - a bounded safety net so a genuinely
                -- unreachable node can't loop forever, per P1 fix #2: "survive
                -- MULTIPLE consecutive combats... re-approach until gathered,
                -- blacklisted, or genuinely gone". NOTE: this is a combat
                -- interruption, never a genuine gather failure - it never
                -- touches Gather.strikes/nodeFailure and never blacklists.
                local hn = Gather.heldNode
                local posKey = ghostPosKey(hn.x, hn.y, hn.z)
                if Gather.pendingResumeKey ~= posKey then
                    Gather.pendingResumeKey = posKey
                    Gather.pendingResumeAttempts = 0
                end
                Gather.pendingResumeAttempts = (Gather.pendingResumeAttempts or 0) + 1
                Gather.pendingResume = {
                    x = hn.x, y = hn.y, z = hn.z,
                    targetKey = hn.targetKey,
                    name = hn.name, id = hn.id,
                }
                AA.Log:Debug(LOG, "Gather: grounded in combat, will resume %s id=%s afterwards (attempt %d).",
                    hn.name or "node", tostring(hn.id or "?"), Gather.pendingResumeAttempts)
            end
            AA.Log:Debug(LOG, "Gather: grounded in combat, yielding to the rotation.")
        end

        -- KEEP GATHERING IN COMBAT (owner, 2026-08-03).
        --
        -- Gathering does not require combat to be over, so standing at the node
        -- waiting for it to end buys nothing -- and it deadlocks outright when
        -- nothing is going to end it. Observed live: attacked mid-gather at a
        -- Refulgent Copper, the bot froze at the node and stayed there. The
        -- rotation was loaded, selected and active (routine/actor set,
        -- actorActive=true, engine gate open) but UnitAffectingCombat stayed
        -- true with hasTarget=FALSE -- a combat rotation with no target casts
        -- nothing, so combat never ended and the freeze never lifted.
        --
        -- A committed job therefore carries on: gatherStepTick keeps
        -- interacting and re-casting, and its own bounded retry still governs
        -- giving up. The rotation is untouched and free to fight in parallel --
        -- this only stops the gatherer from BLOCKING on it.
        --
        -- Deliberately NOT extended to the no-job case below. Without a
        -- committed job we are still in transit -- approaching or mid-flight --
        -- and starting a fresh approach leg while being hit is the case the
        -- pendingResume path exists for. Landing/aborting there is still right.
        --
        -- ...BUT ONLY WHEN WE ARE ACTUALLY AT THE NODE (2026-08-04).
        --
        -- The first version of this let a committed job carry on REGARDLESS of
        -- its sub-step, and that was wrong for the "approach" sub -- which is
        -- still TRAVELLING, often by air. Measured live:
        --
        --   23:57:47  flight leg wedged/unreachable - Sanguithorn, attempt 3/8
        --   23:57:48  [Defend] targeting Lash'ra Mistcaller at 90% HP
        --   23:57:50  [Combat] no-pull: rotation held (idle)
        --   23:57:52  Gather: resuming after combat
        --
        -- Defend acquired the attacker correctly. Then the gatherer kept flying
        -- its retry loop toward an unreachable node, the mob LEASHED, combat
        -- dropped, and the rotation fell back to out-of-combat upkeep
        -- ("Regrowth || below90HP_nocombat"). It was never refusing to fight --
        -- it was never given a fight that stayed still long enough to have.
        --
        -- So: at the node (interacting, casting, confirming) we push through,
        -- because a gather cast is short and finishing it is the whole point.
        -- Still travelling, we YIELD -- stop, let Defend and the rotation kill
        -- what is on us, and resume the node afterwards via the normal path.
        -- Dragging a mob around on an 8-attempt flight retry is the one
        -- behaviour that guarantees neither the kill nor the node.
        -- A nil sub counts as TRAVELLING, not as being at the node. The safe
        -- default here is to yield and fight: pushing on is only correct when
        -- we positively know we are standing at the node mid-cast.
        local sub = Gather.job and Gather.job.sub
        local atNode = jobActive and sub ~= nil and sub ~= "approach"

        -- EXCEPTION: the Wild overload variant. Casting Overload on a Wild node
        -- deliberately STARTS A DUEL, and the whole mechanic depends on the
        -- gatherer freezing so the loaded rotation can fight it -- this file's
        -- own overload banner says so: "the existing combatYieldTick freezes
        -- gatherStepTick the instant UnitAffectingCombat flips true ... and the
        -- player's already-loaded rotation fights it".
        --
        -- A Wild duel happens AT THE NODE, so the push-through rule above would
        -- have the character trying to gather through a fight it started on
        -- purpose. Owner ruling 2026-08-04: freeze for a duel, push through for
        -- everything else. The two cases are genuinely different -- incidental
        -- combat is something to survive on the way to a short cast, a duel is
        -- the mechanic itself and must be won before the node will yield.
        local dueling = jobActive and Gather.job
            and (Gather.job.overloadVariant == "wild" or Gather.job.duel == true)
        if atNode and not dueling then
            return false
        end
        if dueling then
            AA.Log:Debug(LOG, "Gather: Wild duel in progress, yielding to the rotation to fight it.")
        end

        -- JUST FINISHED A GATHER, STILL IN COMBAT -> LEAVE.
        --
        -- The freeze below exists for being caught mid-TRANSIT, where starting
        -- a fresh approach leg under fire is genuinely wrong. It must not catch
        -- the tick straight after a completed gather: the job has just been
        -- cleared, so this looks identical to "no job" -- and yielding here is
        -- what would leave the character standing in the fight it was told to
        -- fly away from.
        --
        -- Window is deliberately short: this is "the gather that just ended",
        -- not a general licence to fly off mid-combat.
        -- LEAVE ONLY IF WE ACTUALLY GOT IT. This read lastGatherEndedAt, which
        -- finishGatherCycle stamps on EVERY exit including a defer or an
        -- abandon -- so a node we never gathered looked identical to one we had,
        -- and the bot ran off mid-fight leaving the herb behind. Owner, live:
        -- "node taken but in combat, it never completed the herbing and ran
        -- away", against a log with eight "node taken in combat" lines and no
        -- "Gathered" line at all.
        if Gather.lastGatherSucceededAt and (now - Gather.lastGatherSucceededAt) < 5 then
            if (now - (Gather._leaveLogAt or -9)) >= 1 then
                Gather._leaveLogAt = now
                AA.Log:Debug(LOG, "Gather: node taken in combat, leaving rather than lingering.")
            end
            return false
        end

        if not jobActive then
            -- Abandon the in-progress approach/cast state  -- it's stale by
            -- the time combat's over  -- but Gather.pendingResume (if set
            -- above) survives this reset on purpose. Never runs while
            -- jobActive: freezing (above) deliberately leaves
            -- Gather.state/Gather.job intact so gatherStepTick can resume
            -- it directly, with no re-approach/re-launch at all.
            Gather.state = "idle"
            Gather.targetKey = nil
            Gather.targetPos = nil
            Gather.job = nil
            if RouteMode then RouteMode.lastMoveKey = nil end
        end

        -- Melee on Forever: walk to the attacker (#101, see engageAttacker).
        CombatYield.engageAttacker(AA)
        return true
    end

    if CombatYield.active then
        if not CombatYield.clearedAt then
            CombatYield.clearedAt = now
            -- The fight is over: drop the chase/route Engage left running (#101).
            if CombatYield.engaged then
                CombatYield.engaged = nil
                if AA.QuestMover then pcall(function() AA.QuestMover:Stop() end) end
            end
        end
        if (now - CombatYield.clearedAt) < COMBAT_RESUME_SETTLE then
            return true -- still settling before resume
        end

        -- Post-settle downtime: give AA.Upkeep a short, CAPPED window to
        -- heal/eat/drink us back up OOC before we fly off again (flight
        -- would interrupt eating/drinking). We don't trigger Upkeep
        -- ourselves  -- just avoid racing it by holding the relaunch while
        -- resources are genuinely low, up to DOWNTIME_MAX_WAIT.
        if not CombatYield.downtimeStart then CombatYield.downtimeStart = now end
        local elapsed = now - CombatYield.downtimeStart
        -- AA.Upkeep GATES THE HOLD, and repairing lowOnResources without this
        -- would have been a THROUGHPUT REGRESSION rather than a fix. The hold
        -- exists to let AA.Upkeep heal/eat/drink before we fly off, and
        -- AA.Upkeep DOES NOT EXIST in V2 -- there is no OOC eat/drink system
        -- anywhere, recovery.lua being corpse-runs only. With thresholds of 85%
        -- HP and 85% power, a working read would have paused the relaunch for
        -- up to DOWNTIME_MAX_WAIT (6s) after very nearly every fight, waiting
        -- for nobody. Tested inline rather than via a helper because this file
        -- is at Lua 5.1's 200-local ceiling for a main chunk -- one more
        -- top-level local and it will not compile.
        -- AA.Rest (aa/systems/rest.lua, 2026-09-30) is the system this hold was
        -- written to wait for -- it gated on AA.Upkeep, which never existed in
        -- V2. Rest decides whether we are low and owns its own cap
        -- (rest.max_secs), so neither lowOnResources nor DOWNTIME_MAX_WAIT is
        -- consulted here any more.
        if AA.Rest and AA.Rest:IsResting() then
            return true -- hold -- resting; Navigation also holds our moves meanwhile
        end
        if AA.ConsumableUpkeep and AA.ConsumableUpkeep.IsBusy and AA.ConsumableUpkeep:IsBusy() then
            return true -- hold -- a weapon stone is going on (AA.ConsumableUpkeep)
        end

        CombatYield.active = false
        CombatYield.clearedAt = nil
        CombatYield.downtimeStart = nil

        -- A frozen job (see the ENTER edge above  -- Gather.state/job were
        -- never torn down) resumes on the very next
        -- "if Gather.state == 'gathering'" check at the top of gatherTick,
        -- picking its sub-machine back up exactly where it left off. Its
        -- elapsed-time anchors (subAt/lastMoveAt/groundHoldLoggedAt) still
        -- hold their PRE-combat timestamps though  -- left alone, "now -
        -- job.subAt" would already read as however long the whole
        -- yield+settle+downtime hold lasted, which could trip an
        -- approach/cast/loot timeout on the very first tick back (a false
        -- "genuine failure"  -- see the sub-state comments in
        -- gatherStepTickInner). Reset them to "now" so every timeout gets a
        -- full fresh window post-combat, exactly as if this step had just
        -- started; lastMoveAt/groundHoldLoggedAt cleared (not just bumped)
        -- so "approach" reissues its groundOnly MoveTo immediately if still
        -- short of the node instead of waiting out its own reissue throttle.
        if Gather.state == "gathering" and Gather.job then
            Gather.job.subAt = now
            Gather.job.lastMoveAt = nil
            Gather.job.groundHoldLoggedAt = nil
            Gather.job.groundHoldSince = nil
            Gather.job.groundHoldPos = nil
            Gather.job.groundHoldStationarySince = nil
            -- Lightfused circle-phase timers (job.lfCircle.deadline/
            -- currentSince/currentStandSince) are ABSOLUTE timestamps too,
            -- exactly like subAt above -- left alone, the whole freeze+settle+
            -- downtime hold would already blow the phase deadline (and any
            -- in-progress per-circle seek/stand timeout) on the very first
            -- tick back, abandoning circle collection with near-zero
            -- collected. Same fix, same "fresh window" policy as subAt: re-
            -- anchor everything to `now`, sized off the REMAINING target (not
            -- the original one) so a phase already partway done doesn't get a
            -- full fresh budget it no longer needs. lastMoveAt cleared (not
            -- just bumped) so a still-out-of-range circle reissues its
            -- groundOnly MoveTo immediately, same as job.lastMoveAt above.
            local lf = Gather.job.lfCircle
            if lf then
                local remaining = lf.target - lf.collected
                if remaining < 1 then remaining = 1 end
                lf.deadline = now + LIGHTFUSED_CIRCLE.graceSeconds + (remaining * LIGHTFUSED_CIRCLE.perCircleBudget)
                lf.lastMoveAt = nil
                if lf.current then
                    lf.currentSince = now
                    lf.currentStandSince = nil
                end
            end
        end

        AA.Log:Debug(LOG, "Gather: resuming after combat.")
        Consumable.ResetThrottles()  -- re-check tea/firewater buffs after a fight (owner: 100% uptime)
    end
    return false
end

-- ============================================================
-- Route Mode -- FLIES the precomputed line (AA.HerbminerRoutes: a sparse,
-- already-optimized/decimated flight PATH, NOT a gather-stop list). We fly
-- THROUGH it continuously: advance to the next point on proximity, never
-- stop, never gather-at-waypoint, loop at the end. Actual gathering is
-- entirely driven by the opportunistic detector above, which interrupts the
-- line the instant a real node is in range and lets it resume afterward --
-- the line's index is never moved BACK by a divert (it is re-anchored
-- forward on resume -- see RE-ANCHOR FORWARD in routeLineFollowTick).
-- ============================================================
local ROUTE_BUILD_CHUNK = 150         -- raw coords converted per tick (chunked build)
local ROUTE_LINE_ADVANCE_RADIUS = 18  -- "close enough" to the line point -> advance to the next one
Gather.ROUTE_REANCHOR_AHEAD = 25      -- line points looked ahead when re-anchoring after a divert

RouteMode = {
    zone = nil,
    variant = nil,     -- "herb" | "ore" | "all"
    waypoints = {},    -- ordered { {wx,wy,wz,key}, ... } -- order preserved exactly as shipped
    index = 0,         -- current line position; 0 = not started (pick nearest-start)
    lastMoveKey = nil, -- last line-point key we issued a MoveTo for (avoid re-spamming the same leg)
    raw = nil,         -- pending {x,y} entries awaiting conversion for the current zone/variant
    rawIndex = 1,
    buildDone = true,
}

-- only herbs enabled -> "herb"; only ores -> "ore"; both/mixed -> "all";
-- nothing enabled -> nil (nothing to route).
local function routeChooseVariant()
    local herbOn, oreOn = false, false
    for _, n in ipairs(HERB_NODES) do if S:Get(n.key) ~= false then herbOn = true; break end end
    for _, n in ipairs(ORE_NODES) do if S:Get(n.key) ~= false then oreOn = true; break end end
    if herbOn and oreOn then return "all" end
    if herbOn then return "herb" end
    if oreOn then return "ore" end
    return nil
end

-- Resolves the active route source from the "Route" dropdown selection:
--   * "auto"  -> the built-in inline route for the CURRENT zone + variant
--                (unchanged original behavior).
--   * <key>   -> a RouteRegistry route file (builtin:/user:), used verbatim.
-- Returns rawPts, coord ("map"|"world"), convZone (mapId for map% projection),
-- sig (cache signature). Returns nil to idle this tick; returns (nil,"fallback")
-- to hand control back to the live scanner (auto mode with no data for the zone).
local function routeActiveSource()
    local sel = S:Get("route_select") or "none"
    if sel == "none" then return nil end        -- no route chosen -- idle
    if sel ~= "auto" then
        local route = RouteRegistry:Get(sel)
        if route and route.points and #route.points > 0 then
            return route.points, (route.meta.coord == "map") and "map" or "world",
                   route.meta.map, "sel:" .. sel
        end
        warnOnce("route_sel_missing_" .. tostring(sel),
            string.format("Route Mode: the selected route '%s' is unavailable, using Auto.", tostring(sel)))
    end
    local zone
    pcall(function() zone = C_Map.GetBestMapForUnit("player") end)
    if not zone then return nil end            -- zone unreadable this tick; retry
    local variant = routeChooseVariant()
    if not variant then return nil end          -- nothing enabled -- idle
    local zoneData = AA.HerbminerRoutes[zone]
    local raw = zoneData and zoneData[variant]
    if not raw or #raw == 0 then
        warnOnce("route_no_zone_" .. tostring(zone) .. "_" .. variant,
            string.format("Route Mode: zone %s has no '%s' route data, falling back to the live scan.", tostring(zone), variant))
        return nil, "fallback"
    end
    return raw, "map", zone, string.format("auto:%d:%s", zone, variant)
end

-- === THE SELECTED ROUTE, IN WORLD COORDINATES ===========================
--
-- Owner, 2026-08-06: "the actual routes that we fly, in my dropdown list...
-- can we have those routes ALWAYS VISIBLE, the nodes, then a white line to
-- each node."
--
-- Exposed for aa/systems/route_overlay.lua, which must draw the route whether
-- or not the bot is RUNNING -- so it cannot read RouteMode.waypoints, which
-- only exists once a run has built the flight-line cache.
--
-- It lives here rather than in the overlay because the two things it needs are
-- both locals of this file: routeResolveSelection (which knows how the
-- dropdown, "auto" and the per-zone fallback resolve) and mapPercentToWorld
-- (which needs HAVE_MAP and the zone). Re-implementing either in the overlay
-- would be a second copy of the selection rules, free to drift from these.
--
-- Returns an array of {x, y, z} plus the signature, or nil when no route is
-- selected. Points are NOT cached here -- the overlay caches by signature.
function Gather.SelectedRouteWorldPoints()
    -- routeActiveSource, NOT "routeResolveSelection" -- there is no function
    -- by that name. I named it from reading its BODY rather than its
    -- signature, it compiled (Lua resolves globals at call time), and it threw
    -- "attempt to call a nil value" the first time the overlay asked for a
    -- route. Same mistake as the invented _finishLeg in 2.118.0.
    local raw, coord, convZone, sig = routeActiveSource()
    if type(raw) ~= "table" or #raw == 0 then return nil end
    local out = {}
    for i = 1, #raw do
        local e = raw[i]
        local wx, wy, wz
        if coord == "world" then
            wx, wy, wz = e[1], e[2], e[3] or 0
        else
            wx, wy, wz = mapPercentToWorld(convZone, e[1], e[2])
        end
        if wx and wy then out[#out + 1] = { x = wx, y = wy, z = wz or 0 } end
    end
    if #out == 0 then return nil end
    return out, sig
end

-- (Re)start the cache when the active route signature changes. Cheap no-op
-- otherwise, safe to call every idle tick.
local function routeEnsureCache(sig, raw, coord, convZone)
    if RouteMode.sig == sig then return end
    RouteMode.sig = sig
    RouteMode.coord = coord
    RouteMode.convZone = convZone
    RouteMode.raw = raw
    RouteMode.waypoints = {}
    RouteMode.index = 0
    RouteMode.lastMoveKey = nil
    RouteMode.rawIndex = 1
    RouteMode.buildDone = false
    AA.Log:Debug(LOG, "Route Mode: building the flight line cache [%s], %d points.", tostring(sig), #raw)
end

-- Converts up to ROUTE_BUILD_CHUNK raw points per call, preserving the route's
-- already-optimized/decimated order exactly (no re-sort here). map-% points are
-- projected to world via mapPercentToWorld(convZone,...); world points (recorded
-- routes) are used verbatim.
local function routeBuildChunk()
    if RouteMode.buildDone or not RouteMode.raw then return end
    local raw = RouteMode.raw
    local n = #raw
    local processed = 0
    while RouteMode.rawIndex <= n and processed < ROUTE_BUILD_CHUNK do
        local e = raw[RouteMode.rawIndex]
        RouteMode.rawIndex = RouteMode.rawIndex + 1
        processed = processed + 1
        local wx, wy, wz
        if RouteMode.coord == "world" then
            wx, wy, wz = e[1], e[2], e[3] or 0
        else
            wx, wy, wz = mapPercentToWorld(RouteMode.convZone, e[1], e[2])
        end
        if wx and wy then
            RouteMode.waypoints[#RouteMode.waypoints + 1] = {
                wx = wx, wy = wy, wz = wz,
                key = string.format("%s:%.1f,%.1f", tostring(RouteMode.sig), wx, wy),
            }
        end
    end
    if RouteMode.rawIndex > n then
        RouteMode.buildDone = true
        RouteMode.raw = nil
        AA.Log:Debug(LOG, "Route Mode: flight line ready [%s], %d points.", tostring(RouteMode.sig), #RouteMode.waypoints)
    end
end

local function routePickNearestStart(px, py, pz)
    local best, bestDist
    for i, wp in ipairs(RouteMode.waypoints) do
        local dx, dy, dz = px - wp.wx, py - wp.wy, pz - (wp.wz or pz)
        local d2 = dx * dx + dy * dy + dz * dz
        if not bestDist or d2 < bestDist then best, bestDist = i, d2 end
    end
    return best or 1
end

-- One line-following step: fly THROUGH the precomputed path -- advance to the
-- next point once within ROUTE_LINE_ADVANCE_RADIUS (no stopping, no
-- gather-at-waypoint, no per-waypoint cooldown), looping at the end. Only
-- issues a fresh MoveTo when the target line point actually changes; Nav's
-- own internal travel loop (plus its <0.3s/<3yd same-spot coalescing) is
-- what actually keeps the character flying between our ~10Hz ticks.
-- Returns true if it handled this tick (including "still building" -- idle,
-- don't fall back), or false if this zone has no route data at all.
local function routeLineFollowTick(now)
    local raw, coord, convZone, sig = routeActiveSource()
    if coord == "fallback" then return false end   -- auto mode, no data here -> live scan
    if not raw then return true end                -- idle (unreadable / nothing enabled / bad sel)

    routeEnsureCache(sig, raw, coord, convZone)
    routeBuildChunk()

    if not RouteMode.buildDone then return true end -- still building -- idle, don't fall back
    if #RouteMode.waypoints == 0 then return true end

    local px, py, pz
    pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    if not px then return true end

    if RouteMode.index == 0 then
        RouteMode.index = routePickNearestStart(px, py, pz)
        RouteMode.lastMoveKey = nil
    end

    -- RE-ANCHOR FORWARD, NEVER BACK (2026-09-14). A divert onto a node ahead of
    -- the line leaves RouteMode.index pointing at the point we were flying to
    -- BEFORE the divert -- now behind us -- so resuming flew back to it. Look a
    -- short window ahead and jump to the closest point in it when that is
    -- nearer than the current one. Only ever moves the index forward.
    do
        local n = #RouteMode.waypoints
        local cur = RouteMode.waypoints[RouteMode.index]
        if cur and n > 2 then
            local function hd2(w) local ax, ay = px - w.wx, py - w.wy; return ax * ax + ay * ay end
            local bestI, bestD = RouteMode.index, hd2(cur)
            for step = 1, math.min(Gather.ROUTE_REANCHOR_AHEAD, n - 1) do
                local i = ((RouteMode.index - 1 + step) % n) + 1
                local d = hd2(RouteMode.waypoints[i])
                if d < bestD then bestI, bestD = i, d end
            end
            if bestI ~= RouteMode.index then
                RouteMode.index = bestI
                RouteMode.lastMoveKey = nil
            end
        end
    end

    local wp = RouteMode.waypoints[RouteMode.index]
    if not wp then return true end

    -- Close enough to this line point -> fly THROUGH it: advance and target
    -- the next one immediately (no stop, no gather-at-waypoint, loop at end).
    -- HORIZONTAL (X,Y) distance only -- we cruise ~12yd ABOVE the ground waypoint,
    -- so including dz (altitude) in the check meant we were almost never "within"
    -- the radius horizontally. Ignore Z.
    -- On foot (vanilla lineage) the 18yd fly-over radius would cut corners
    -- through whatever the recorded line was walking around; 5yd keeps to it.
    local walking = AA._HerbMinerClassic.noFlight()
    local adv = walking and 5 or ROUTE_LINE_ADVANCE_RADIUS
    local dx, dy = px - wp.wx, py - wp.wy
    if (dx * dx + dy * dy) <= (adv * adv) then
        local n = #RouteMode.waypoints
        RouteMode.index = (RouteMode.index % n) + 1
        wp = RouteMode.waypoints[RouteMode.index]
        RouteMode.failStreak = 0   -- reached a point: the line is walkable again
    end

    -- BACK-OFF after failed legs (issue #81). See the callback below.
    if RouteMode.holdUntil and now < RouteMode.holdUntil then return true end

    if RouteMode.lastMoveKey ~= wp.key then
        RouteMode.lastMoveKey = wp.key
        local isDruid = false
        pcall(function() isDruid = select(2, UnitClass("player")) == "DRUID" end)
        -- Travel Form (Druid, 783) only when the player is a Druid AND has
        -- "Use Travel Form" ticked; otherwise flightForm stays nil and
        -- Navigation summons the flying mount selected in Navigation ->
        -- Settings.
        local useTravelForm = isDruid and S:Get("use_travel_form")
        local flightForm = useTravelForm and TRAVEL_FORM_SPELL_ID or nil
        -- flythrough=true: low terrain-adaptive cruise that NEVER lands/descends
        -- (arrives ~10yd out while still airborne). The line is a pure fly-over
        -- path of historical/ghost spawn spots -- landing on a bare waypoint is
        -- exactly the bug this fixes, so this MoveTo must never be allowed to
        -- land or ground-nav. The ONLY landing happens on a REAL node via
        -- startGatherApproach below (the opportunistic divert), which
        -- deliberately omits flythrough.
        -- Fix (P1): this used to pass NO callback at all, so a flight-leg
        -- failure (e.g. the flight engine's anti-wedge watchdog aborting
        -- after 2 recovery attempts: "[Flight] WEDGED - aborting leg") had
        -- nothing to invoke - success=false was fired into a nil callback
        -- and silently dropped, leaving Gather.state/RouteMode stuck (the
        -- 90s dead-stop until the outer "No activity" watchdog). A live-node
        -- divert (startGatherApproach) already passed a real callback and
        -- recovered fine; this is the same fix for the route line itself:
        -- on failure, advance past the wedged waypoint and briefly
        -- blacklist the spot so the next tick's routeLineFollowTick targets
        -- a fresh point instead of looping back into the same wedge.
        local failedWp = wp
        -- WALK the recorded line on the vanilla lineage: no flying exists, and
        -- `gather`/`flightForm` would make Nav summon a flying mount the
        -- character cannot have (the same trap startGatherApproach records).
        -- arriveWithin matches the advance radius so a leg that stops a few
        -- yards short is not reported as a failure.
        local moveOpts = walking
            and { owner = "interaction", groundOnly = true, arriveWithin = adv }
            or { owner = "interaction", gather = true, flythrough = true, flightForm = flightForm }
        -- NO RUNAWAY SKIPPING (issue #81). A failure used to advance the index
        -- and clear lastMoveKey with nothing else, so a move that fails AT ONCE
        -- (refused while paused, an owner-priority refusal, a "nav loop"
        -- verdict) failed again on the very next tick at the next point, and
        -- the whole route was skipped in seconds: 108 "advancing past it" in
        -- 11 s. Now:
        --   * a "paused" refusal is not a failure of the waypoint at all --
        --     nothing advances, the leg is simply asked again after a second;
        --   * a real failure still advances past ONE point, but the next leg is
        --     held for a back-off that doubles with each failure in a row (1 s,
        --     2 s, 4 s ... capped at 30 s), so no failure can burn through
        --     more than one waypoint per back-off;
        --   * reaching any point resets the streak (above).
        local issuedAt = now
        local legSig = RouteMode.sig
        local ok, err = pcall(function()
            AA.Navigation:MoveTo(wp.wx, wp.wy, wp.wz, function(success, why)
                if not AA.running then return end
                if success then
                    RouteMode.failStreak = 0
                    return
                end
                -- A callback from a route that has since been swapped out
                -- must not move the new route's index.
                if RouteMode.sig ~= legSig then return end
                local t = GetTime()
                if why == "paused" or AA.paused then
                    RouteMode.lastMoveKey = nil
                    RouteMode.holdUntil = t + 1
                    return
                end
                local streak = (RouteMode.failStreak or 0) + 1
                RouteMode.failStreak = streak
                local hold = math.min(30, 2 ^ (streak - 1))
                AA.Log:Debug(LOG,
                    "Route Mode: %s leg failed at a waypoint (%s, after %.1fs, %d in a row), advancing past it, next leg in %.0fs.",
                    walking and "walk" or "flight", tostring(why or "no reason"), t - issuedAt, streak, hold)
                if streak == 5 then
                    AA.Log:Warn(LOG,
                        "Route Mode: %d legs in a row have failed (last: %s); the route may run through somewhere the bot cannot reach.",
                        streak, tostring(why or "no reason"))
                end
                ghostBlacklist(failedWp.wx, failedWp.wy, failedWp.wz, t)
                if RouteMode.waypoints and #RouteMode.waypoints > 0 then
                    local n = #RouteMode.waypoints
                    RouteMode.index = (RouteMode.index % n) + 1
                end
                RouteMode.lastMoveKey = nil
                RouteMode.holdUntil = t + hold
            end, nil, moveOpts)
        end)
        if not ok then
            AA.Log:Error(LOG, "Route Mode: MoveTo raised an error: %s", tostring(err))
        end
    end
    return true
end

-- Fully stop and reset -- shared by "bot not running" and "gathering
-- disabled". Nothing downstream (MoveTo/ObjectInteract/ESP) fires once this
-- runs; the plugin is completely inert until AA.running + enable_gather are
-- both true again. No partial-resume across this reset (unlike a combat
-- yield) -- Gather.pendingResume is dropped too, on purpose.
local function gatherFullReset()
    if HAVE_NAV and (Gather.state == "moving" or Gather.state == "gathering" or RouteMode.lastMoveKey ~= nil) then
        pcall(function() AA.Navigation:Stop() end)
    end
    Gather.state = "idle"
    Gather.targetKey = nil
    Gather.targetPos = nil
    Gather.targetName = nil
    Gather.targetId = nil
    Gather.movingSince = nil
    Gather.approachStartedAt = nil
    -- Re-divert budget is PER CYCLE, not per session: reset wherever the
    -- approach clock is, so a fresh node always gets its full allowance.
    Gather.redivertCount = 0
    if Gather.onTheWayReset then Gather.onTheWayReset() end
    Gather.movingReissues = 0
    Gather.approachMinDist = nil
    Gather.approachMinDistAt = nil
    Gather.job = nil
    Gather.heldNode = nil
    Gather.pendingResume = nil
    Gather.pendingResumeKey = nil
    Gather.pendingResumeAttempts = 0
    -- Drop any pending /aanodeflags t+1/t+3 re-read: its handle belongs to the
    -- run we're resetting, so letting it survive means the NEXT bot start fires
    -- "NODEFLAGS[t+N] handle no longer readable" for a long-dead node (real log:
    -- both stages fired 4 minutes later, on start).
    Gather.flagProbe = nil
    RouteMode.lastMoveKey = nil
    CombatYield.active = false
    CombatYield.clearedAt = nil
    CombatYield.downtimeStart = nil
    setNoPull(false)
end

local function gatherTick(now)
    if not HAVE_NAV or not HAVE_OM then return end

    -- NODEFLAGS diagnostic follow-up dumps (see the confirm_loot "gained"
    -- branch above, which seeds Gather.flagProbe at t+0) -- the depleted flag
    -- may not flip until slightly AFTER the loot event, so poll it off this
    -- tick's own GetTime() elapsed instead of a new C_Timer. Runs regardless
    -- of Gather.state/AA.running so the +1s/+3s follow-ups still fire even if
    -- the gather cycle already moved on (or the bot got paused) right after a
    -- successful gather. pcall-guarded throughout; entirely log-only.
    if Gather.flagProbe then
        local fp = Gather.flagProbe
        local elapsed = now - (fp.at or now)
        if not fp.fired.t1 and elapsed >= 1.0 then
            fp.fired.t1 = true
            local existsOk, exists = pcall(ObjectExists, fp.handle)
            if existsOk and exists then
                local dumpOk, dumpAfter = pcall(function() return AA.Inspector:DumpDescriptors(fp.handle) end)
                if dumpOk and dumpAfter then
                    pcall(function() AA.Inspector:DiffDescriptors(fp.before, dumpAfter, "t+1") end)
                else
                    AA.Log:Debug(LOG, "Node flags probe (t+1): the handle is no longer readable (node despawned?).")
                end
            else
                AA.Log:Debug(LOG, "Node flags probe (t+1): the handle is no longer readable (node despawned?).")
            end
        end
        if not fp.fired.t3 and elapsed >= 3.0 then
            fp.fired.t3 = true
            local existsOk, exists = pcall(ObjectExists, fp.handle)
            if existsOk and exists then
                local dumpOk, dumpAfter = pcall(function() return AA.Inspector:DumpDescriptors(fp.handle) end)
                if dumpOk and dumpAfter then
                    pcall(function() AA.Inspector:DiffDescriptors(fp.before, dumpAfter, "t+3") end)
                else
                    AA.Log:Debug(LOG, "Node flags probe (t+3): the handle is no longer readable (node despawned?).")
                end
            else
                AA.Log:Debug(LOG, "Node flags probe (t+3): the handle is no longer readable (node despawned?).")
            end
            Gather.flagProbe = nil
        end
    end

    -- Bot stopped => plugin fully inert: no gather, no flight, no path, no
    -- interact. This is the clean top-of-tick gate -- nothing below this
    -- point ever runs while AA.running is false.
    if not AA.running then
        gatherFullReset()
        return
    end

    -- PAUSED MEANS NOTHING MOVES, AND NOTHING COUNTS AS A FAILURE (issue #81).
    -- Nav:MoveTo refuses every request while AA.paused and fires the callback
    -- with (false, "paused") on the spot. This tick kept running underneath a
    -- pause, so each tick issued a move, had it refused, and booked the refusal
    -- as a wedge: three "flight leg wedged" retries on one node inside a
    -- second, then Route Mode "advancing past" a waypoint on every tick -- 108
    -- of them in eleven seconds, the whole 184-point route. Hold here instead.
    -- On resume the watchdog clocks restart from now (a pause is not time spent
    -- failing to arrive) and the route leg is re-issued.
    if AA.paused then
        Gather.pausedSince = Gather.pausedSince or now
        return
    end
    if Gather.pausedSince then
        local heldFor = now - Gather.pausedSince
        Gather.pausedSince = nil
        if Gather.movingSince then Gather.movingSince = now end
        if Gather.approachStartedAt then Gather.approachStartedAt = Gather.approachStartedAt + heldFor end
        if Gather.job and Gather.job.subAt then Gather.job.subAt = now end
        RouteMode.lastMoveKey = nil
        RouteMode.holdUntil = nil
    end

    -- Master gate: no route chosen ("none") -> the plugin is fully inert
    -- (replaces the old "Enable Gathering" toggle). Pick a route to run.
    --
    -- EXCEPT ON THE VANILLA-LINEAGE BUILDS, where that gate is a deadlock.
    -- MEASURED 2026-09-22 on classic_beta: with detection fixed the ESP logged
    -- "3 nodes in range" every pass while Gather.state stayed "idle" and the
    -- character never moved, because the ONLY way to arm this plugin is to
    -- pick a route -- and [CBGATH-4.10] measured that there is no route to
    -- pick (0 of 241,051 retail positions land on a uiMap these clients ship).
    -- Route selection cannot be the on-switch where routes cannot exist, so
    -- there the explicit user action is the one already taken: loading the
    -- Gatherer script and pressing START. Live scanning then runs on its own,
    -- which is the only path that works on these builds anyway.
    if not AA._HerbMinerClassic.routeBlocked()
       and (S:Get("route_select") or "none") == "none" then
        gatherFullReset()
        return
    end

    -- A channeled tea/firewater drink is in progress (see consumableTick) --
    -- hold EVERYTHING here, no movement/approach/re-issue at all, until it's
    -- done. Breaking a ~10s tea channel early wastes the item; combat (if any
    -- starts mid-drink) will cancel the channel itself via game mechanics,
    -- which clears Consumable.drinking on its own next tick.
    if Consumable.drinking then return end

    -- Top-up hold: we are grounded somewhere we can drink (a node, or the very
    -- first tick of the script) and something still needs drinking. Freeze here
    -- so consumableTick gets its window -- without this the next move is issued
    -- on the very next tick and an ~11s tea channel is broken and wasted.
    --
    -- Released on three conditions, and it needs all three:
    --   * consumableTick finished a pass with nothing left to use (the normal
    --     exit -- it calls EndTopUp itself),
    --   * the deadline expired (backstop; see RequestTopUp),
    --   * we are AIRBORNE, which means the hold can never be satisfied where we
    --     are. Holding a flying character still would freeze the bot mid-air
    --     until the deadline for no possible benefit.
    if Consumable.topUpHold then
        if isAirborne() then
            AA.Log:Debug(LOG, "Consumable: top-up (%s) abandoned, airborne.", tostring(Consumable.topUpHold))
            Consumable.EndTopUp()
        elseif now > (Consumable.topUpDeadline or 0) then
            AA.Log:Debug(LOG, "Consumable: top-up (%s) deadline reached, moving on.", tostring(Consumable.topUpHold))
            Consumable.EndTopUp()
        else
            return   -- hold still; consumableTick runs on its own ticker
        end
    end

    -- We're actively gathering -- keep the rotation in defensive-only mode so it
    -- never picks a fight of its own. Re-asserted every tick so it self-heals if
    -- anything flips it off mid-session.
    --
    -- BUT NOT WHILE WE ARE BEING ATTACKED. This used to assert unconditionally,
    -- every tick, BEFORE the combat check below -- so the moment something hit
    -- us the gatherer re-suppressed the rotation on the very next tick.
    -- AA.Combat:SetNoPull is a SUPERVISOR that releases itself on the combat
    -- edge (combat.lua:45-57); re-asserting it 10x a second simply undid that
    -- release. The result is the owner's report, verbatim: "we cant just sit
    -- there and heal", "i have to manually select the enemy for it to attack".
    -- Defensive-only was doing exactly what it says -- permanently.
    --
    -- So: suppression is for TRAVELLING AND GATHERING, not for being jumped. The
    -- instant a fight is real we hand the rotation back its full kit, and it is
    -- re-suppressed once the fight is over.
    local underAttack = false
    if AA.Combat and AA.Combat._fightIsReal then
        pcall(function() underAttack = AA.Combat:_fightIsReal() and true or false end)
    else
        underAttack = AA.SafeBool(false, UnitAffectingCombat, "player")
    end

    -- === ESCAPE BEATS FIGHTING ==========================================
    --
    -- OWNER DIRECTIVE 2026-08-04, after being body-pulled mid-flight: "went into
    -- combat again (body pulled whilst in flight form) so we left flight form for
    -- moonkin form, dropped 25 yards, lost loads of health and was attacking
    -- WHILST running away!??!?!?! if we are in flight form and can escape, DO NOT
    -- ATTACK."
    --
    -- Every part of that is this block's fault, and it was a REGRESSION I
    -- introduced in 2.76.1. combatYieldTick (~line 4363) has always had the right
    -- policy -- "try to fly away first: stay in the air, keep flying the
    -- route/gather target, never stop nav or hand off to the rotation while we
    -- can still outrun the threat on wings" -- but this block runs BEFORE it and
    -- did two things unconditionally:
    --
    --   1. setNoPull(false), handing the rotation its full offensive kit, and
    --   2. CancelShapeshiftForm on flight form -- WHILE AIRBORNE.
    --
    -- (2) is what caused the 25yd fall and the health loss: cancelling flight
    -- form in mid-air is just falling. (1) plus a flight still in progress is the
    -- "attacking whilst running away". The two halves of the codebase were
    -- disagreeing about the same fight, and the wrong half went first.
    --
    -- So the whole retaliation branch is now gated on being GROUNDED. Airborne
    -- and attacked means: keep the rotation defensive-only, keep the form, keep
    -- flying -- combatYieldTick below returns false for exactly this case and
    -- lets the flight continue. We only ever turn and fight once something has
    -- actually brought us down.
    local airborne = isAirborne()
    if underAttack and airborne and not Gather._fleeingAir then
        Gather._fleeingAir = true
        AA.Log:Info(LOG, "Gather: attacked while airborne, flying on and not fighting.")
    elseif not underAttack or not airborne then
        Gather._fleeingAir = false
    end

    if underAttack and not airborne then
        if not Gather._retaliating then
            Gather._retaliating = true
            AA.Log:Info(LOG, "Gather: attacked on the ground, releasing the rotation to fight back.")
        end
        setNoPull(false)

        -- AND DROP TRAVEL FORM, or releasing the rotation changes nothing.
        --
        -- Owner: "the rotation only starts when being attacked if i manually
        -- switch to moonkin form". Exactly right, and it is the other half of
        -- the same bug: the gatherer flies in TRAVEL FORM (flightForm=783), and
        -- a druid in travel form cannot cast. The rotation was handed its kit
        -- back and still had nothing it was allowed to do -- which also
        -- explains the earlier "no filler spells, just basic spells" report,
        -- where the log read form=travel.
        --
        -- ONLY travel/flight forms are cancelled. Moonkin, bear and cat are
        -- COMBAT forms the rotation chose deliberately -- cancelling those would
        -- fight the rotation instead of helping it, and would be a far worse bug
        -- than the one being fixed. Anything not positively identified as a
        -- movement form is left alone.
        --
        -- Reaching here already means GROUNDED (see the gate above), so
        -- cancelling a movement form costs nothing. Doing this while airborne is
        -- what dropped the character 25yd -- never move this out from behind that
        -- gate.
        local form
        pcall(function()
            if AA.Unit and AA.Unit.Form then form = AA.Unit.Form("player") end
        end)
        if form == "travel" or form == "flight" then
            if not Gather._formDropped then
                Gather._formDropped = true
                AA.Log:Debug(LOG, "Gather: dropping %s form so the rotation can cast.", tostring(form))
            end
            pcall(function() AA.Host.Unlock(AA.Host.CancelShapeshiftForm) end)
        end
    else
        if Gather._retaliating then
            Gather._retaliating = false
            Gather._formDropped = false
            AA.Log:Debug(LOG, "Gather: out of combat, defensive-only restored.")
        end
        setNoPull(true)
    end

    -- Combat yield takes priority over EVERYTHING else below -- never issue a
    -- gather/route move while in combat or a hostile is within ~30yd. We
    -- never fight from here; we just relinquish movement.
    if combatYieldTick(now) then return end

    -- An in-progress gather job always runs its course (its own timeouts
    -- self-recover from a stuck cast) -- only NEW target selection needs the
    -- idle-state gating below.
    if Gather.state == "gathering" then
        gatherStepTick(now)
        return
    end

    if AA.SafeBool(false, UnitIsDeadOrGhost, "player") then return end

    if Gather.state == "cooldown" then
        if now < Gather.cooldownUntil then return end
        Gather.state = "idle"
    end

    if Gather.state == "moving" then
        -- En route to a diverted real node -- the MoveTo callback drives the
        -- next transition. We only ever issue MoveTo once per divert (on the
        -- idle->moving transition below), so this never re-spams it.
        -- Fix 2 (commit lock): this early return is what keeps the plugin
        -- locked onto the ONE node it committed to via startGatherApproach -
        -- neither the opportunistic detector nor the live scan below ever
        -- runs again (so neither can re-pick a different node) until this
        -- state leaves "moving" (arrival -> "gathering", or a genuine nav
        -- failure -> "cooldown"/"idle" via finishGatherCycle/nodeFailure).
        -- Same lock applies once state == "gathering" (see the check above,
        -- near the top of this function) - the whole detect/divert section
        -- below is simply unreachable while a node is being approached or
        -- actively gathered. NEVER switches to a different node here -- a
        -- committed node stays committed (see startGatherApproach/
        -- Gather.movingSince) until it's genuinely gathered or fails out
        -- through the normal nodeFailure/blacklist path.
        --
        -- Stuck-divert watchdog: MoveTo/StartFlight resolve ASYNCHRONOUSLY
        -- (mount/flight-form gate, possible reentrancy no-ops elsewhere in
        -- the nav stack -- see flight.lua's node-commit-lock notes) -- if that
        -- async chain silently never invokes AA.Flight:StartFlight for THIS
        -- divert (dropped/swallowed callback), Gather.state sits in "moving"
        -- forever with nothing actually redirecting the aircraft, and this
        -- early return means we'd otherwise never notice or retry. Self-heal
        -- by RE-ISSUING the exact same commit (same target, never a
        -- different node -- see startGatherApproach) if "moving" persists
        -- unreasonably long without transitioning out.
        -- Overshoot/bounce recovery (see GATHER_OVERSHOOT_NEAR_YD above,
        -- flight approaches only): track the closest horizontal distance
        -- reached to the live target since this approach was (re-)issued;
        -- once that minimum got genuinely close and then grew back out by a
        -- real margin without ever leaving "moving" (never landed/gathered),
        -- that's a bounce -- go back to it through the SAME bounded retry
        -- machinery every other genuine gather failure uses (retryOrFail),
        -- exactly like the "arrived but node not found"/"couldn't close to
        -- Nyd" cases above already do.
        if Gather.approachIsFlight and Gather.targetPos then
            local d = horizDistFromPlayer(Gather.targetPos.x, Gather.targetPos.y)
            if d then
                if not Gather.approachMinDist or d < Gather.approachMinDist - 0.1 then
                    Gather.approachMinDist = d
                    Gather.approachMinDistAt = now
                elseif Gather.approachMinDist <= GATHER_OVERSHOOT_NEAR_YD
                       and (d - Gather.approachMinDist) >= GATHER_OVERSHOOT_GROWTH_YD
                       and (now - (Gather.approachMinDistAt or now)) >= GATHER_OVERSHOOT_MIN_ELAPSED then
                    AA.Log:Debug(LOG, "Gather: overshot %s id=%s (closest %.0fyd, now %.0fyd), bounced without landing, going back.",
                        Gather.targetName or "node", tostring(Gather.targetId or "?"), Gather.approachMinDist, d)
                    local tp, tk, tn, ti = Gather.targetPos, Gather.targetKey, Gather.targetName, Gather.targetId
                    Gather.approachMinDist = nil
                    Gather.approachMinDistAt = nil
                    retryOrFail(nil, tp.x, tp.y, tp.z, tn, ti, "overshot node while approaching (bounced without landing)", tk)
                    return
                end
            end
        end

        -- Early re-divert to a much closer node. See the T5 block above
        -- Gather.ELITE_RADIUS for why the commit lock is relaxed here and what
        -- keeps the relaxation from oscillating.
        --
        -- Placed AFTER the overshoot check (which owns "we flew past it") and
        -- BEFORE the watchdog (which owns "we are not getting there"), because
        -- this is neither: it is "we can do better, and it is still cheap to
        -- change our mind".
        --
        -- findOpportunisticNode is reused unchanged, so every existing gate
        -- comes for free -- ghost blacklist, persistent/cave blacklist, depleted
        -- flags, soilBlocked, recent-cooldown. Duplicating that logic here is
        -- how one of them would eventually be forgotten. Elite avoidance is
        -- likewise inherited: startGatherApproach sees a different targetKey, so
        -- sameTarget is nil and its commit-time elite gate runs on the new node.
        if Gather.targetPos and Gather.ReDivertAllowed(now) then
            local dx, dy, dz, dkey, _, dname, did = findOpportunisticNode(now)
            if dx and dkey and dkey ~= Gather.targetKey then
                -- Compared HORIZONTALLY and from the PLAYER, matching how the
                -- approach itself decides walk-vs-fly (horizDistFromPlayer /
                -- WALK_INSTEAD_OF_FLY). A 3D gain would let a node directly
                -- below us look like a big win when the travel cost is a dive.
                local curD = horizDistFromPlayer(Gather.targetPos.x, Gather.targetPos.y)
                local newD = horizDistFromPlayer(dx, dy)
                if curD and newD and (curD - newD) >= Gather.REDIVERT_MIN_GAIN_YD then
                    Gather.redivertCount = (Gather.redivertCount or 0) + 1
                    AA.Log:Debug(LOG, "Gather: re-diverting to %s id=%s (%.0fyd), %.0fyd closer than %s (switch %d/%d).",
                        tostring(dname or "node"), tostring(did or "?"), newD,
                        curD - newD, tostring(Gather.targetName or "current"),
                        Gather.redivertCount, Gather.REDIVERT_MAX_PER_CYCLE)
                    startGatherApproach(dx, dy, dz, dkey, dname, did)
                    return
                end
            end
        end

        -- Gather nodes on the way (see Gather.onTheWayDecide). Walked
        -- approaches only, throttled scan, bounded switches.
        if Gather.targetPos and not Gather.approachIsFlight and not Gather.job
           and S:Get("gather_on_the_way") ~= false
           and (not Gather.onTheWayScanAt or now >= Gather.onTheWayScanAt) then
            Gather.onTheWayScanAt = now + Gather.ONTHEWAY_SCAN_SECS
            local width = tonumber(S:Get("on_the_way_width"))
            if width == nil then width = Gather.ONTHEWAY_WIDTH_DEFAULT end
            local st = Gather.onTheWayState
            local px, py = safePlayerPos()
            if width > 0 and px and py then
                local P = { x = px, y = py }
                local T = { x = Gather.targetPos.x, y = Gather.targetPos.y }
                local curKey = Gather.targetKey
                local dx, dy, dz, dkey, _, dname, did = findOpportunisticNode(now, function(c)
                    if c.key == curKey then return false end
                    return (Gather.onTheWayDecide(P, T, c, width, st, now))
                end)
                if dx and dkey and dkey ~= curKey then
                    local yes, i = Gather.onTheWayDecide(P, T, { x = dx, y = dy, key = dkey }, width, st, now)
                    if yes then
                        st.lastAt = now
                        st.count = (st.count or 0) + 1
                        if curKey ~= nil then st.left[curKey] = true end
                        AA.Log:Info(LOG, "Gather: on the way: %s %.0f yd vs %s %.0f yd (%.0f yd off the path), gathering it first (%d/%d).",
                            tostring(dname or "node"), i.dNew, tostring(Gather.targetName or "current"), i.dCur,
                            i.lateral, st.count, Gather.ONTHEWAY_MAX_PER_CYCLE)
                        startGatherApproach(dx, dy, dz, dkey, dname, did)
                        return
                    end
                end
            end
        end

        if Gather.targetPos and (now - (Gather.movingSince or now)) >= GATHER_MOVING_WATCHDOG_SECS then
            -- Actively landing on the node: the flight SM is mid-dive
            -- (GATHER_OVERHEAD) or mid-brake (DESCENDING) and genuinely
            -- closing on the ground with nothing else stalled -- a long-range
            -- dive can easily take longer than GATHER_MOVING_WATCHDOG_SECS on
            -- its own. Re-issuing here forces startGatherApproach's "short
            -- hop -> plain ground MoveTo" branch, which is horizontal-only
            -- and false-reports "arrived" while still yards above the node,
            -- which forces Flight:Stop() (-> GROUNDED) mid-descent while the
            -- character is still airborne (real log: DESCENDING entered at
            -- hDist=7/alt=7, ground MoveTo immediately "reached (7.8yd)" and
            -- stopped the flight). Just push the watchdog anchor out and let
            -- the descent finish -- the bounded retry caps below still apply
            -- once the SM is genuinely NOT descending.
            local descending = false
            if AA.Flight and AA.Flight.IsDescendingToNode then
                local ok, res = pcall(AA.Flight.IsDescendingToNode, AA.Flight)
                descending = ok and res == true
            end
            if descending then
                Gather.movingSince = now
                return
            end

            -- Never-arrived bounded retry (see GATHER_MOVING_REISSUE_CAP/
            -- GATHER_MOVING_TOTAL_CAP_SECS above): a plain re-issue never
            -- calls nodeFailure, so a node ground-nav can genuinely never
            -- reach (real log: an elevated spot AANav couldn't path to) used
            -- to sit here re-issuing every 4s for MINUTES with the
            -- NODE_RETRY_BUDGET counter never moving. Once EITHER cap is
            -- hit, fail this attempt through the SAME bounded retry/defer
            -- machinery every other genuine gather failure uses instead of
            -- blindly re-issuing forever.
            -- DON'T RESTART A WALK THAT IS WORKING. The watchdog fires purely
            -- on a 4s timer, and a ground approach across 3 AANav waypoints
            -- legitimately takes longer than that -- so every 4s it tore down a
            -- perfectly good path and started it again ("re-issuing approach"
            -- immediately followed by "[Steering] following 3 waypoints", over
            -- and over, in the owner's log). It still ARRIVED, so this was never
            -- a failure -- but restarting a path mid-walk throws away the
            -- progress Steering had made toward the current waypoint.
            --
            -- Measured against the target instead: if we are meaningfully closer
            -- than at the last check, the approach is working and gets left
            -- alone. The re-issue counter is NOT advanced either, so a slow-but-
            -- progressing walk can no longer burn through its unreachable budget.
            local tgt = Gather.targetPos
            if tgt then
                local px, py, pz
                pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
                if px then
                    local dx, dy, dz = px - tgt.x, py - tgt.y, pz - tgt.z
                    local d = (dx * dx + dy * dy + dz * dz) ^ 0.5
                    local prev = Gather.movingLastDist
                    Gather.movingLastDist = d
                    if prev and (prev - d) > 3 then
                        Gather.movingSince = now   -- restart the watchdog window
                        AA.Log:Debug(LOG, "Gather: approach progressing (%.0f to %.0f yd), not re-issuing.",
                            prev, d)
                        return
                    end
                end
            end

            -- ALREADY THERE. A node inside interact range is not a movement
            -- problem, and the progress test above cannot recognise that:
            --
            --     if prev and (prev - d) > 3 then   -- "got 3yd closer"
            --
            -- A node 2 yards away can never get 3 yards closer, so the
            -- progress branch never fires, every watchdog tick counts a
            -- re-issue, and after 3 attempts a node practically underfoot is
            -- deferred as unreachable. REAL LOG:
            --
            --   Node located: Lightfused Refulgent Copper dist=2yd
            --   still 'moving' ... re-issuing approach          x8
            --   never arrived after 32s - treating as unreachable
            --   deferring ... after 3 failed attempts
            --
            -- HORIZONTAL-only, matching the arrival gate at the
            -- GATHER_INTERACT_RANGE handoff: a landing hover adds Z that has
            -- nothing to do with whether we are standing on the node, and
            -- gating on 3D makes the tolerance tighter than intended.
            --
            -- Stops steering rather than re-issuing: the approach has nothing
            -- left to do, and continuing to drive movement is what kept the
            -- state stuck in 'moving'. The total-time cap below still bounds
            -- this, so a node we are somehow beside but cannot interact with
            -- still gives up rather than pinning us forever.
            local committedFor = now - (Gather.approachStartedAt or now)
            -- Long walks get longer caps: a 165-175yd walk through an aggro
            -- camp (replans, detours) was called "unreachable" at 24-32s three
            -- times on 2026-11-07 and the node was gathered on the next try.
            -- +1s per 6yd still to cover; the re-issue cap grows with it.
            local remainYd = Gather.movingLastDist or 0
            local totalCap = GATHER_MOVING_TOTAL_CAP_SECS + math.min(45, remainYd / 6)
            local reissueCap = GATHER_MOVING_REISSUE_CAP + math.floor(math.min(45, remainYd / 6) / GATHER_MOVING_WATCHDOG_SECS)
            if tgt and committedFor < totalCap then
                local ipx, ipy
                pcall(function() ipx, ipy = AA.ObjectManager:GetPlayerPosition() end)
                if ipx then
                    local hx, hy = ipx - tgt.x, ipy - tgt.y
                    local hdist = (hx * hx + hy * hy) ^ 0.5
                    if hdist <= GATHER_INTERACT_RANGE then
                        -- HALTING IS NOT ARRIVING, and this branch used to do
                        -- only the first. It stopped the approach and returned,
                        -- every tick, without ever handing off to the gather
                        -- job -- so standing ON a node produced nothing at all
                        -- until the 30s cap called it UNREACHABLE and deferred
                        -- it. Being closer made it worse: at 6-25yd the branch
                        -- below hands off correctly, so the nearer the bot got,
                        -- the more certainly it did nothing.
                        --
                        -- MEASURED, owner watching, 2026-08-06 -- hundreds of
                        -- these, several per second, from 2.2 YARDS AWAY:
                        --   already within interact range (2.2yd) of Rich Soil
                        --     id=524808 -- halting approach instead of re-issuing
                        --   ...30 seconds of it...
                        --   Rich Soil id=524808 never arrived after 30s
                        --   deferring to next lap after 3 failed attempts
                        --
                        -- This is also the "stood 1y from a node and doing
                        -- nothing" the owner reported earlier the same day, and
                        -- it was mine: the in-range early-return was added to
                        -- stop the approach being re-issued and shadowed the
                        -- handoff sitting directly beneath it.
                        AA.Log:Debug(LOG,
                            "Gather: already within interact range (%.1fyd) of %s id=%s, handing off to the gather job.",
                            hdist, Gather.targetName or "node", tostring(Gather.targetId or "?"))
                        if AA.HaltMovement then pcall(AA.HaltMovement, "gather in range") end
                        if Gather.targetKey then beginGatherJob(Gather.targetKey) end
                        return
                    end

                    -- LANDED SHORT: hand off instead of re-approaching.
                    --
                    -- Owner: "why are we landing like 10 yards away, then not
                    -- naving closer to interact? ive seen times where it lands
                    -- a few yards outside interaction range and waits and does
                    -- nothing."
                    --
                    -- beginGatherJob only runs on a movement SUCCESS callback.
                    -- When nav simply stops short -- no success, no failure --
                    -- the outer state never hands off, so the inner "approach"
                    -- sub never runs. That sub is exactly the machinery built
                    -- for this: a groundOnly MoveTo re-issued every 0.5s under
                    -- a 6s budget, deliberately NOT a fresh flight leg.
                    --
                    -- So a landing gap now hands off rather than re-issuing the
                    -- outer approach, which could relaunch a whole
                    -- takeoff/climb/cruise/dive for a hop of a few yards and
                    -- land short again -- the loop the owner watched.
                    --
                    -- Bounded to a genuine landing gap. Beyond this it really is
                    -- a travel problem and the normal re-issue is right.
                    if hdist <= (Gather.LANDED_SHORT_HANDOFF or 25) and Gather.targetKey then
                        AA.Log:Debug(LOG,
                            "Gather: %s %.0fyd short of %s id=%s, handing off to walk-to-interact.",
                            Gather.approachIsFlight and "landed" or "walk stopped",
                            hdist, Gather.targetName or "node", tostring(Gather.targetId or "?"))
                        beginGatherJob(Gather.targetKey)
                        return
                    end
                end
            end

            Gather.movingReissues = (Gather.movingReissues or 0) + 1
            if Gather.movingReissues >= reissueCap
               or committedFor >= totalCap then
                AA.Log:Warn(LOG, "Gather: %s id=%s never arrived after %.0fs (%d re-issues), treating it as unreachable.",
                    Gather.targetName or "node", tostring(Gather.targetId or "?"), committedFor, Gather.movingReissues)
                local tp, tk, tn, ti = Gather.targetPos, Gather.targetKey, Gather.targetName, Gather.targetId
                retryOrFail(Gather.job, tp.x, tp.y, tp.z, tn, ti, "moving-watchdog: never arrived (unreachable)", tk)
                return
            end
            AA.Log:Debug(LOG, "Gather: still 'moving' toward %s id=%s after %.0fs, re-issuing the approach (same node).",
                Gather.targetName or "node", tostring(Gather.targetId or "?"), GATHER_MOVING_WATCHDOG_SECS)
            startGatherApproach(Gather.targetPos.x, Gather.targetPos.y, Gather.targetPos.z,
                Gather.targetKey, Gather.targetName, Gather.targetId)
        end
        return
    end

    -- Resume-after-combat: if we preserved a node from before we got
    -- grounded, re-approach and finish IT first. This reuses the normal
    -- approach -> beginGatherJob pipeline, which re-verifies a live handle
    -- is actually there (ghost-safe) before acting -- so a stale/already
    -- gathered target is harmless, it just falls through cleanly. Consumed
    -- (cleared) the moment we act on it so we don't loop back to it forever.
    if Gather.pendingResume then
        local pr = Gather.pendingResume
        Gather.pendingResume = nil
        local posKey = ghostPosKey(pr.x, pr.y, pr.z)
        local attempts = Gather.pendingResumeAttempts or 1
        -- Only release the node for a GENUINE stop signal: persistently
        -- blacklisted (cave - isPersistentlyBlacklisted) or the bounded
        -- retry budget exhausted. Deliberately does NOT check the transient
        -- ghost-blacklist here - startGatherApproach's own beginGatherJob
        -- does a live ObjectManager rescan before acting, which is the real
        -- authority on "is this node still there"; gating on ghost-blacklist
        -- here as well used to silently drop the resume (no log at all)
        -- whenever our own prior interact attempt had already stamped it,
        -- which is exactly the P1 fix #2 bug.
        if isPersistentlyBlacklisted(posKey) then
            AA.Log:Debug(LOG, "Gather: pending resume node %s id=%s is permanently blacklisted (cave), releasing it.",
                pr.name or "node", tostring(pr.id or "?"))
            Gather.pendingResumeKey = nil
            Gather.pendingResumeAttempts = 0
        elseif attempts > PENDING_RESUME_MAX_ATTEMPTS then
            AA.Log:Debug(LOG, "Gather: pending resume of %s id=%s exceeded the retry budget (%d), releasing the node.",
                pr.name or "node", tostring(pr.id or "?"), PENDING_RESUME_MAX_ATTEMPTS)
            Gather.pendingResumeKey = nil
            Gather.pendingResumeAttempts = 0
        else
            AA.Log:Debug(LOG, "Resuming %s id=%s, we were gathering it before combat (attempt %d/%d).",
                pr.name or "node", tostring(pr.id or "?"), attempts, PENDING_RESUME_MAX_ATTEMPTS)
            startGatherApproach(pr.x, pr.y, pr.z, pr.targetKey, pr.name, pr.id)
            return
        end
        -- else: genuinely done for - fall through to normal selection below.
    end

    -- idle: fly the route chosen in the "Route" dropdown. With "None" selected
    -- the bot stays idle -- nothing happens until a route is picked. The
    -- opportunistic detector always wins over the line the instant a real node
    -- is in range; otherwise keep flying the line.
    --
    -- SKIPPED WHOLESALE, NOT RETURNED FROM, on the vanilla-lineage builds.
    -- This block is the retail on-switch: `route_select == "none"` returns
    -- HERE, before the live scan below, which is why the plugin is inert
    -- until a route is picked. MEASURED 2026-09-22 on classic_beta -- the
    -- second half of the same deadlock as the master gate above: after that
    -- gate was opened the ESP still logged "1 nodes in range" every pass with
    -- Gather.state stuck on "idle", because control never got past line
    -- "route_select == none -> return" to reach the scan. Where routes cannot
    -- exist ([CBGATH-4.10]) the route block has nothing to do, so it is
    -- stepped over and the live scan below runs instead.
    if not AA._HerbMinerClassic.routeBlocked() then
        if (S:Get("route_select") or "none") == "none" then return end
        -- Gate on C_Map only: file-based routes (builtin/user) don't need the legacy
        -- inline AA.HerbminerRoutes table, and routeActiveSource handles the "Auto,
        -- no data for this zone" case itself (returns fallback -> live scan below).
        -- On the vanilla lineage we only get here with a recorded world-coord
        -- route selected (routeBlocked), which needs no C_Map projection.
        if HAVE_MAP or AA._HerbMinerClassic.noFlight() then
            local dx, dy, dz, dkey, ddist, dname, did = findOpportunisticNode(now)
            if dx then
                -- COMMIT: we're diverting off the flight line onto this live node.
                -- findOpportunisticNode does not return the def it matched, so this
                -- caller reports "not threaded" rather than claiming a match failure.
                logNodeApproaching(dname, did, ddist or 0, "route-detour(def not threaded)")
                startGatherApproach(dx, dy, dz, dkey, dname, did)
                return
            end
            local handled = routeLineFollowTick(now)
            if handled then return end
            -- else: "Auto" in a zone with no built-in route -> fall through to the
            -- ordinary live scan below so nearby nodes are still gathered.
        else
            warnOnce("route_mode_unavailable", "A route is selected, but the route data or C_Map API is unavailable, so only nearby nodes are gathered.")
        end
    end

    -- idle: scan for the nearest enabled, non-recently-gathered node -
    -- matched by matchNodeCandidate (catch-all, id, or NAME, see above),
    -- which is what actually catches every variant/species, not just each
    -- base object id or the specific herbs/ores the user ticked.
    --
    -- NEAREST-FIRST, and it did not used to be (fixed 2026-09-24). This loop
    -- `return`ed on the FIRST eligible entry of an UNSORTED list, so the
    -- "nearest" in the comment above was never true -- the identical defect
    -- already recorded and fixed in findOpportunisticNode ("ROUTE DIRECTION",
    -- measured 2026-09-01: a 173yd Bench sat before a 13yd bobber, because
    -- AA.ObjectManager.gameobjects is insertion-ordered and the only
    -- table.sort in object_manager.lua is inside FindFar). That fix landed on
    -- the sibling and never on this twin.
    --
    -- It bites hardest on the vanilla-lineage builds, because there this is
    -- the ONLY commit path: routeBlocked() skips the whole route block above,
    -- including its sorted findOpportunisticNode commit, so retail runs the
    -- corrected selector and classic ran this one. Live log 2026-09-24,
    -- classic_beta, one second apart:
    --     Node located:  Silverleaf id=1617 dist=164yd
    --     Approaching:   Silverleaf id=1617 dist=164yd   <- committed to it
    --     Node located:  Silverleaf id=1617 dist=14yd
    --     re-diverting to Silverleaf id=1617 (15yd) -- 150yd closer
    -- The re-divert calls the SORTED findOpportunisticNode, which is why it
    -- could immediately better a choice this loop had just made -- and on a
    -- build with no flying that wrong choice is a 164yd walk through aggro
    -- instead of a 14yd stroll.
    --
    -- Same two-pass shape as findOpportunisticNode: cheap gates collect, sort
    -- by HORIZONTAL distance from the player (matching how the approach itself
    -- decides walk-vs-fly), then the expensive/side-effecting gates run
    -- nearest-first. The candidate buffer lives on Gather rather than in a new
    -- local: gatherTick is the function this file's 200-local ceiling notes
    -- keep referring to, and it is reused (wiped) per pass rather than
    -- reallocated every tick at 10Hz.
    if not HAVE_OM or not AA.ObjectManager.gameobjects then return end
    local bases = enabledBaseNames()
    if #bases == 0 and not catchAllEnabled() then return end

    local range = 200  -- hardcoded scan range (slider removed)
    local vertBelow = 350  -- hardcoded vertical scan (slider removed)
    local px, py, pz = safePlayerPos()
    local flying = isAirborne()
    local scanned = 0

    local liveCands = Gather.liveScanCands
    if not liveCands then
        liveCands = {}
        Gather.liveScanCands = liveCands
    end
    wipe(liveCands)

    for _, entry in ipairs(AA.ObjectManager.gameobjects) do
        scanned = scanned + 1
        if scanned > SCAN_LOOP_CAP then
            warnOnce("scan_cap_live", "Live scan hit the " .. SCAN_LOOP_CAP .. "-entry scan cap this pass, so some far or high nodes may be skipped.")
            break
        end
        if safeExists(entry) then
            local x, y, z = safePos(entry)
            if x and passesScanGate(px, py, pz, x, y, z, range, vertBelow, flying) then
                local rawName = safeName(entry)
                local nodeDef = matchNodeCandidate(entry, rawName, bases)
                -- Never pick a Rich Soil we can't plant in -- see Gather.soilBlocked.
                if Gather.soilBlocked(nodeDef) then nodeDef = nil end
                if nodeDef then
                    local key = tostring(entry)
                    local untilT = Gather.recent[key]
                    if not untilT or now >= untilT then
                        liveCands[#liveCands + 1] = {
                            e = entry, x = x, y = y, z = z, key = key, def = nodeDef,
                            label = rawName or nodeDef.name,
                            hd = px and ((x - px) ^ 2 + (y - py) ^ 2) ^ 0.5 or 0,
                        }
                    end
                end
            end
        end
    end

    table.sort(liveCands, function(a, b) return a.hd < b.hd end)

    -- PASS 2, nearest first: the expensive / side-effecting gates.
    for i = 1, #liveCands do
        local c = liveCands[i]
        local objId = safeId(c.e)
        -- DETECT: throttled to once per handle (deliverable 1).
        logNodeDetected(c.key, c.label, objId, c.e.distance, c.x, c.y, c.z)
        -- Skip point 3/3: live-scan mode also honors the
        -- ghost-blacklist AND the persistent (cave) blacklist so
        -- it doesn't bounce back to a spot it (or Route Mode)
        -- already gave up on / just gathered.
        if not isGhostBlacklisted(c.x, c.y, c.z, now)
           and not isPersistentlyBlacklisted(ghostPosKey(c.x, c.y, c.z)) then
            -- Ghost-node FLAG filter (same as the
            -- opportunistic detector above): flags already
            -- say it's looted/despawning, don't fly there.
            if isNodeDepleted(c.e) then
                AA.Log:Debug(LOG, "Gather: skipping %s id=%s, the flags show it is already depleted or despawning (ghost node).",
                    c.label, tostring(objId))
                ghostBlacklist(c.x, c.y, c.z, now, GATHERED_UNCONFIRMED_TTL)
            elseif Gather.nodeSkipReason(c.e, c.key, c.label, objId, c.x, c.y, c.z) then
                -- Off the route's level, or another player is on it: pass
                -- over it this pass only (logged once inside).
            else
                -- COMMIT: we're heading to gather it.
                logNodeApproaching(c.label, objId, c.e.distance,
                    c.def and c.def.key, c.def and c.def.kind)
                startGatherApproach(c.x, c.y, c.z, c.key, c.label, objId)
                return -- one node claimed per tick
            end
        end
    end
end

-- ============================================================
-- Consumables (teas + Darkmoon Firewater) -- gated on the BUFF each one
-- grants, never on a fixed cadence: only use/drink one when its buff is NOT
-- currently up, so a consumable is never wasted refreshing an already-active
-- buff (real log: "Used Darkmoon Firewater" while the buff was still up).
--
-- Teas (Azeroot/Sanguithorn/Argentleaf) all grant the SAME confirmed buff,
-- "Relaxed" -- gated on that one buff name for all three rather than
-- resolving each item's own spell. Darkmoon Firewater keeps its own separate
-- gate: its exact buff name isn't confirmed, so it probes both the item's
-- own name and "Haste" (best-effort; the per-item retry floor below keeps
-- this safe even if neither matches).
--
-- Teas are a ~10s CHANNELED drink, not an instant use. Consumable.drinking
-- (forward-declared near Gather, above) tracks "a channel is in progress" so
-- (a) gatherTick holds ALL movement/approach re-issues until it clears --
-- breaking the channel early wastes the item -- and (b) this tick never
-- tries to re-fire the same or another consumable mid-channel. Cleared once
-- the granted buff actually lands, the client stops casting (channel
-- completed OR broken, e.g. by combat damage), or a hard safety timeout
-- elapses (a stuck/misread "still drinking" flag must never wedge the whole
-- gather loop forever).
--
-- Runs every ~10Hz watcher tick regardless of Gather.state -- this is
-- deliberate: it's what lets teas/firewater fire during the post-combat
-- downtime hold (see combatYieldTick) instead of waiting for gathering to
-- resume.
-- ============================================================
-- "Relaxed" (confirmed): the one buff all 3 teas grant -- inlined as a plain
-- string literal in each entry's `buffs` below (not a dedicated top-level
-- local: this module-level chunk is already near PUC-Lua 5.1's 200-local
-- ceiling, see check_lua51.py) rather than resolving each item's own spell.
-- ORDER MATTERS: consumableTick fires at most ONE consumable per attempt (the
-- first in this list whose buff is down), so Darkmoon Firewater is listed FIRST
-- (owner: "use firewater BEFORE the teas"). It's an INSTANT use (channeled=false)
-- so applying it never blocks the gather loop, and prioritizing it means it's
-- refreshed before we ever commit to an ~11s tea channel -- both end up active
-- rather than firewater being starved behind the teas.
local CONSUMABLES = {
    -- Darkmoon Firewater: instant-use gathering haste/speed consumable. Its
    -- exact buff name isn't confirmed, so probe both the item's own name and
    -- "Haste"; the per-item retry floor keeps it safe if neither matches.
    { enabledKey = "use_firewater", item = "Darkmoon Firewater", buffs = { "Darkmoon Firewater", "Haste" }, channeled = false },
    -- Teas (all grant "Relaxed", confirmed): a ~10s CHANNELED drink, held for
    -- the full channel (TEA_CHANNEL_HOLD in consumableTick) or the tea is wasted.
    { enabledKey = "use_teas", item = "Azeroot Tea",     buffs = { "Relaxed" }, channeled = true },
    { enabledKey = "use_teas", item = "Sanguithorn Tea", buffs = { "Relaxed" }, channeled = true },
    { enabledKey = "use_teas", item = "Argentleaf Tea",  buffs = { "Relaxed" }, channeled = true },
    -- KP items: USE-UNTIL-GONE (not buff-gated). If ANY are in bags we consume
    -- them one at a time. ~3s CHANNELED each (channelHold = 3s + 1s margin);
    -- shares the tea dismount/leave-form + hold machinery. Herbalism / Mining
    -- specific (matched by itemId so the "have any?" count read is locale-safe).
    -- The 6 real Midnight gathering KP items (2 profession drops + weekly
    -- Treatise + Echo of Abundance, per profession). Hand-verified: the
    -- db2-extractor kp-items.json 'profession' field is unreliable (it lumps
    -- crafting KP items under Mining), so this list is curated, not generated.
    -- === KP ITEMS: ALL OF THEM, NOT SIX =================================
    --
    -- Owner 2026-08-04: "we should be using all KP items the same way we do teas
    -- and darkmoon firewater", "V1 has a list of all KP items in code".
    --
    -- V1's list and V2's were IDENTICAL (same 6 ids, same default), so this was
    -- never a port gap -- both were simply short. The real source is V1's db2
    -- extract, tools/db2-extractor/generated/kp-items.json: 169 KP items, 66
    -- flagged Herbalism or Mining. 42 of those are real gathering KP items and
    -- are listed below.
    --
    -- THE EXTRACT'S `profession` FIELD IS UNRELIABLE, exactly as the previous
    -- comment here warned -- it lumps crafting KP tokens under Mining. Ids
    -- 238540-238595 are flagged "Mining" and are plainly Blacksmithing,
    -- Inscription and Jewelcrafting ("Silvermoon Smithing Kit", "Spare Ink",
    -- "Ethereal Gem Pliers"). They are EXCLUDED on purpose. Consuming one would
    -- burn a crafting KP token the user meant to keep, which is the only
    -- genuinely destructive failure mode in this whole list -- everything else
    -- is count-gated and a no-op when the item is absent.
    --
    -- So this stays curated rather than generated, and the exclusion range is
    -- the curation. Re-deriving it from the json without that range would
    -- silently re-introduce the crafting items.
    { enabledKey = "use_kp_items", item = "Igneous Rock Specimen",                      itemId = 237496, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Septarian Nodule",                           itemId = 237506, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Cloudy Quartz",                              itemId = 237507, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Thalassian Phoenix Plume",                   itemId = 238465, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Thalassian Phoenix Tail",                    itemId = 238466, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Thalassian Phoenix Ember",                   itemId = 238467, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Bloomed Bud",                                itemId = 238468, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Sweeping Harvester's Scythe",                itemId = 238469, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Simple Leaf Pruners",                        itemId = 238470, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Lightbloom Root",                            itemId = 238471, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "A Spade",                                    itemId = 238472, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Harvester's Sickle",                         itemId = 238473, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Peculiar Lotus",                             itemId = 238474, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Planting Shovel",                            itemId = 238475, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Vial of Eversong Oddities",                  itemId = 238532, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Vial of Voidstorm Oddities",                 itemId = 238533, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Vial of Rootlands Oddities",                 itemId = 238534, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Vial of Zul'Aman Oddities",                  itemId = 238535, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Freshly Plucked Peacebloom",                 itemId = 238536, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Measured Ladle",                             itemId = 238537, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Pristine Potion",                            itemId = 238538, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Failed Experiment",                          itemId = 238539, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Miner's Guide to Voidstorm",                 itemId = 238596, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Spelunker's Lucky Charm",                    itemId = 238597, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Lost Voidstorm Satchel",                     itemId = 238598, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Solid Ore Punchers",                         itemId = 238599, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Glimmering Void Pearl",                      itemId = 238600, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Amani Expert's Chisel",                      itemId = 238601, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Star Metal Deposit",                         itemId = 238602, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Spare Expedition Torch",                     itemId = 238603, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Thalassian Treatise on Herbalism",           itemId = 245761, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Thalassian Treatise on Mining",              itemId = 245762, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Echo of Abundance: Herbalism",               itemId = 250443, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Echo of Abundance: Mining",                  itemId = 250444, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Whisper of the Loa: Mining",                 itemId = 250924, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
    { enabledKey = "use_kp_items", item = "Traditions of the Haranir: Herbalism",       itemId = 258410, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Lightbloomed Spore Sample",                  itemId = 259188, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Aged Cruor",                                 itemId = 259189, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Brilliant Phoenix Ink",                      itemId = 259196, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Loa-Blessed Rune",                           itemId = 259197, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Thalassian Herbalist's Notes",               itemId = 263462, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Herbalism
    { enabledKey = "use_kp_items", item = "Thalassian Miner's Notes",                   itemId = 263463, buffs = {}, useUntilGone = true, channeled = true, channelHold = 4.0 },  -- Mining
}

-- (Consumable table itself is forward-declared near Gather, above, so
-- gatherTick can see Consumable.drinking -- only the throttle bookkeeping
-- fields are (re)confirmed here.)
Consumable.nextGlobalAttempt = Consumable.nextGlobalAttempt or 0
Consumable.nextTry = Consumable.nextTry or {}

-- Force a fresh consumable buff-check on the next tick by clearing the throttle
-- bookkeeping. Called on the edges where the tea ("Relaxed") / Darkmoon
-- Firewater buffs may have been lost while the buff-check was NOT running or
-- was stale: bot stop->start, pause->resume, and death->resurrect (owner:
-- "re-apply after those"). These throttles are module state that survives all
-- of those (only a /reload wiped them before), so without this the bot waited
-- out a stale nextTry/nextGlobalAttempt instead of re-applying a lost buff.
-- A table FIELD (not a `local function`) to avoid adding a module-chunk local
-- (this chunk is at PUC-Lua 5.1's 200-local ceiling).
function Consumable.ResetThrottles()
    Consumable.nextGlobalAttempt = 0
    Consumable.nextTry = {}
    Consumable.drinking = nil  -- any in-progress drink across one of these edges is already broken
end

-- Exposed for diagnosis alongside AA._HerbMinerZoneLeash: this is a file-local
-- and there is otherwise no way to ask it, from tools/agent.ps1, whether the
-- preconditions ever passed (_lastEligibleAt) or what the per-item retry floors
-- are holding. Assignment, not a new local -- 200-local ceiling.
AA._HerbMinerConsumable = Consumable

local CONSUMABLE_GLOBAL_THROTTLE = 5.0   -- min seconds between attempting ANY consumable
local CONSUMABLE_RETRY_THROTTLE = 30.0   -- the UseItem call itself failed (not_found/on_cooldown/etc.) -- retry floor
-- Note: the "buff unresolvable" fail-safe cooldown (60s) and the tea drink
-- length (10s, +2s grace) are declared as FUNCTION-LOCALS inside
-- consumableTick below rather than more module-level locals here -- this
-- chunk is already near PUC-Lua 5.1's 200-local ceiling (see
-- tools/check_lua51.py), and both values are only ever used there.

-- present==true / absent==false / unknown==nil. "Unknown" means every aura
-- probe for this buff threw (ForceTaint_Strong) or no read path answered --
-- callers must NOT treat unknown as "safe to use" (that would let a persistent
-- read failure fire the consumable every throttle tick forever); see
-- UNKNOWN_COOLDOWN in the caller.
--
-- === WHY THIS NO LONGER USES AA.Unit.Aura ===============================
--
-- Because it never worked, and that is why teas and Darkmoon Firewater were
-- never consumed (owner, 2026-08-04: "darkmoon firewater and teas are not being
-- consumed by the bot?" -- both settings were ticked; measured live).
--
-- V2's AA.Unit is the compat shim (aa/core/compat.lua) and it defines exactly
-- TWO methods, Form and Power. Measured live: `AA.Unit.Aura = nil`. The old
-- opening line here was `if not AA.Unit or not AA.Unit.Aura then return nil end`,
-- so this returned "unknown" on EVERY call forever, and the caller turned that
-- into a 60s UNKNOWN_COOLDOWN per item -- for the whole session, every session.
-- KP items were unaffected only because they are count-gated, not buff-gated.
--
-- THIS IS THE SECOND TIME THIS SHIM HAS DONE EXACTLY THIS. 2.57.0 fixed
-- isCastingNow(), which opened `if not AA.Unit or not AA.Unit.Casting`, and had
-- been returning false on every call forever for the same reason. Treat any new
-- `AA.Unit.<Something>` guard in this file as a bug until proven otherwise --
-- only Form and Power are real.
--
-- Probed on VALUE, never on existence, and EVERY source is tried rather than
-- stopping at the first one that does not throw. A function can exist, be
-- callable, and still answer nil on this build -- which is indistinguishable
-- from "buff genuinely absent" -- so "absent" is only concluded once no source
-- found it. Measured on this build: UnitBuff is nil; C_UnitAuras
-- .GetAuraDataBySpellName and AuraUtil.FindAuraByName both answer correctly
-- (verified against live buffs: Mark of the Wild, Travel Form).
local function consumableBuffPresent(buffNames)
    if type(buffNames) ~= "table" or #buffNames == 0 then return nil end
    local sawReadable = false
    for _, nm in ipairs(buffNames) do
        local function try(fn, ...)
            if type(fn) ~= "function" then return false end
            local ok, res = pcall(fn, ...)
            if not ok then return false end
            sawReadable = true          -- it answered; nil here means genuinely absent
            return res ~= nil and res ~= false
        end
        local cua = C_UnitAuras
        if try(cua and cua.GetAuraDataBySpellName, "player", nm, "HELPFUL") then return true end
        local au = AuraUtil
        if try(au and au.FindAuraByName, nm, "player") then return true end
    end
    if not sawReadable then return nil end
    return false
end

local function consumableTick(now)
    if not AA.running then return end
    if not HAVE_ACTIONS then return end

    local UNKNOWN_COOLDOWN = 60.0 -- buff read UNRESOLVABLE this tick (taint/misread) -- fail-safe floor so a persistent read failure can re-use at most once a minute, never every throttle tick
    local TEA_CHANNEL_HOLD = 11.0 -- teas take a ~10s CHANNELED drink and the buff ("Relaxed") only lands AFTER it completes; freeze the gather loop for the full channel + 1s margin or the drink is cancelled and the tea wasted
    local BUFF_RECHECK_THROTTLE = 5.0 -- when a buff is already up, re-check it only this often (not every ~10Hz tick) -- stops the "skipped - buff already active" log flood

    -- A channeled tea drink is in progress: HOLD (freeze all gather movement,
    -- via gatherTick's own Consumable.drinking check) for the full ~10s channel.
    -- We hold by a FIXED TIME, not by AA.Actions:IsCasting(): the tea channel
    -- does NOT reliably register as a cast/channel on this client, so an
    -- IsCasting-based release fires while the tea is genuinely still being drunk
    -- (real log: "Used Azeroot Tea" ... "channel never started within 3s -
    -- releasing", then the bot flew off ~2-3s in and wasted the tea). The buff
    -- is only obtained AFTER the ~10s channel finishes, so there is nothing to
    -- detect mid-drink -- we simply hold for TEA_CHANNEL_HOLD, then release.
    if Consumable.drinking then
        local d = Consumable.drinking
        local elapsed = now - d.startedAt
        local hold = d.channelHold or TEA_CHANNEL_HOLD -- teas = 11s; KP items = ~4s (3s channel + margin)
        if elapsed >= hold then
            -- Channel finished. Buff-based drinks (teas) confirm the buff for the
            -- log (unconfirmed just means the read was unavailable or combat
            -- interrupted it -- the retry floor stamped at drink-start prevents an
            -- instant re-drink either way). Count-based items (KP) have no buff to
            -- confirm, so just release.
            if d.buffs and #d.buffs > 0 then
                if consumableBuffPresent(d.buffs) then
                    AA.Log:Debug(LOG, "Consumable: %s finished, buff is up (%.0fs).", d.item, elapsed)
                else
                    AA.Log:Debug(LOG, "Consumable: %s drink-hold complete (%.0fs, buff unconfirmed), releasing.", d.item, elapsed)
                end
            else
                AA.Log:Debug(LOG, "Consumable: %s channel complete (%.0fs), releasing.", d.item, elapsed)
            end
            Consumable.drinking = nil
        end
        -- else: still inside the channel hold -> keep holding.
        return
    end

    -- === WHY NOTHING WAS DRUNK ==========================================
    --
    -- 2.82.0 fixed the buff READ (AA.Unit.Aura was nil, see below) and that was
    -- necessary but NOT sufficient: a following hour-long run gathered 45 nodes,
    -- threw no errors, and still drank nothing -- measured after it, the Relaxed
    -- buff was DOWN with 9 Azeroot Teas and 15 Darkmoon Firewater in the bags.
    --
    -- Every gate below is individually reasonable and all of them together may
    -- simply never be true at once for a FLYING gatherer: it is airborne or
    -- moving almost continuously, and casting while it gathers. Rather than
    -- guess which one it is, each gate now says so. Throttled to one line per
    -- 10s so a permanently-blocked state reports itself without flooding.
    --
    -- Debug level: this is diagnosis, not something a user needs narrated.
    local function blocked(reason)
        if now >= (Consumable._nextWhyLog or 0) then
            Consumable._nextWhyLog = now + 10
            AA.Log:Debug(LOG, "Consumable: nothing used, blocked by %s.", reason)
        end
    end

    -- Deadline backstop, checked BEFORE any early return below so it can always
    -- fire. Every other release path depends on reaching the end of the item
    -- loop, and the loop has several early returns -- see RequestTopUp.
    if Consumable.topUpHold and now > (Consumable.topUpDeadline or 0) then
        AA.Log:Debug(LOG, "Consumable: top-up (%s) timed out.", tostring(Consumable.topUpHold))
        Consumable.EndTopUp()
    end

    if now < Consumable.nextGlobalAttempt then return end
    if AA.SafeBool(false, UnitAffectingCombat, "player") then blocked("combat") return end
    if AA.SafeBool(false, UnitIsDeadOrGhost, "player") then blocked("dead") return end
    if AA.IsMoving and AA.IsMoving("player") then blocked("moving") return end
    if AA.Actions.IsCasting and AA.Actions:IsCasting() then blocked("casting") return end
    -- Ground only: teas/firewater are food/drink-type consumables that don't
    -- work mid-air anyway and just waste the item (real log: "Used Darkmoon
    -- Firewater" while flying). isAirborne() already exists for exactly this
    -- (flying mount OR flight form); AA.IsMoving above doesn't catch a
    -- hovering/gliding flight leg on its own.
    if isAirborne() then blocked("airborne") return end
    -- Same reason as airborne, and confirmed by the owner: a tea cannot be
    -- drunk while swimming. Without this gate the attempt is made anyway and
    -- either no-ops or eats the item, and the "why nothing was drunk" line
    -- above blames "moving" -- which is true but not the actual obstacle, and
    -- sends the next reader after the wrong gate.
    --
    -- Uses AA.IsSwimming (movement flag 0x100000, falling back to the client
    -- API) rather than IsSwimming() directly, so this reads the same source as
    -- the flight controller's water escape.
    if AA.IsSwimming and AA.IsSwimming() then blocked("swimming") return end

    -- Reaching here means every gate passed, so if nothing is used below it is
    -- the per-item state (buff already up, retry floor, or the setting off)
    -- rather than the preconditions -- which is exactly the distinction the
    -- hour-long run could not make.
    Consumable._lastEligibleAt = now

    for _, c in ipairs(CONSUMABLES) do
        if S:Get(c.enabledKey) then
            local retryAt = Consumable.nextTry[c.item] or 0
            if now >= retryAt then
                local needsUse = false
                if c.useUntilGone then
                    -- COUNT-BASED (KP items): not buff-gated. If we still have ANY
                    -- in bags, use one; the count read is locale-safe (by itemId).
                    -- A failed read returns 0 -> treated as "none left" (safe: it
                    -- just skips this tick, never loops). When empty, re-check
                    -- occasionally in case we loot more.
                    local cnt = safeItemCount(c.itemId) or 0
                    if cnt > 0 then
                        needsUse = true
                    else
                        Consumable.nextTry[c.item] = now + BUFF_RECHECK_THROTTLE
                    end
                else
                    local present = consumableBuffPresent(c.buffs)
                    if present == nil then
                        -- Unresolvable this tick (taint/misread). Throttle this item
                        -- and fall through to the OTHERS (don't return -- a readable
                        -- one may still need applying). nextTry gates the re-check so
                        -- it isn't retried/logged every tick.
                        Consumable.nextTry[c.item] = now + UNKNOWN_COOLDOWN
                    elseif present then
                        -- Buff already up: re-check only every BUFF_RECHECK_THROTTLE
                        -- (NOT every ~10Hz tick -- that was the "skipped - buff
                        -- already active" log flood), and DON'T return -- keep
                        -- checking the other consumables so a missing tea still gets
                        -- drunk while firewater's buff is up (and vice-versa).
                        Consumable.nextTry[c.item] = now + BUFF_RECHECK_THROTTLE
                    else
                        needsUse = true
                    end
                end
                if needsUse then
                    -- Apply it. Channeled DRINKS (teas + KP items) can't be
                    -- consumed while MOUNTED or (for a Druid) in a SHAPESHIFT
                    -- FORM -- UseItem "succeeds" but nothing is actually drunk
                    -- (real log: "Used Azeroot Tea" on a flying mount, buff never
                    -- landed; firewater works because it's an INSTANT item usable
                    -- mounted). So for a channeled item clear those blockers FIRST
                    -- (one action per tick, then retry). Instant items skip this.
                    if c.channeled then
                        if AA.IsMounted and AA.IsMounted("player") then
                            pcall(function() AA.Actions:Dismount() end)
                            Consumable.nextGlobalAttempt = now + 0.5
                            AA.Log:Debug(LOG, "Consumable: dismounting before drinking %s.", c.item)
                            return
                        end
                        local isDruidC = false
                        pcall(function() isDruidC = select(2, UnitClass("player")) == "DRUID" end)
                        if isDruidC then
                            local form = 0
                            pcall(function() if type(GetShapeshiftForm) == "function" then form = GetShapeshiftForm() or 0 end end)
                            if form ~= 0 then
                                pcall(function() AA.Host.Unlock(AA.Host.CancelShapeshiftForm) end)
                                Consumable.nextGlobalAttempt = now + 0.5
                                AA.Log:Debug(LOG, "Consumable: leaving shapeshift form before drinking %s.", c.item)
                                return
                            end
                        end
                    end
                    Consumable.nextGlobalAttempt = now + CONSUMABLE_GLOBAL_THROTTLE
                    local ok, success, reason = pcall(function() return AA.Actions:UseItem(c.item) end)
                    if ok and success then
                        AA.Log:Info(LOG, "Used %s.", c.item)
                        if c.channeled then
                            Consumable.drinking = { item = c.item, buffs = c.buffs, startedAt = now, channelHold = c.channelHold }
                        end
                        -- KP items are USE-UNTIL-GONE: re-check soon so the NEXT
                        -- one is used (the global throttle + channel hold pace
                        -- them). Buff items wait out UNKNOWN_COOLDOWN -- the buff
                        -- is now up, no need to re-check for a while.
                        Consumable.nextTry[c.item] = now + (c.useUntilGone and BUFF_RECHECK_THROTTLE or UNKNOWN_COOLDOWN)
                    else
                        AA.Log:Debug(LOG, "Consumable '%s' not used (%s).", c.item, tostring((ok and reason) or success or "?"))
                        Consumable.nextTry[c.item] = now + CONSUMABLE_RETRY_THROTTLE
                    end
                    return -- one apply per tick
                end
            end
        end
    end

    -- Reached the end of a full pass with nothing applied: every enabled
    -- consumable is either buffed, empty, disabled or behind its retry floor.
    -- Nothing more will happen by standing here, so release the hold.
    --
    -- "Behind its retry floor" counts as done ON PURPOSE. A floor means we just
    -- tried and failed (or just succeeded); waiting it out at the node would
    -- stall the route for 30-60s to no benefit, and the next node re-requests
    -- anyway. The point of the hold is to catch the drink we CAN do now.
    if Consumable.topUpHold then
        AA.Log:Debug(LOG, "Consumable: top-up (%s) satisfied, nothing left to use.",
            tostring(Consumable.topUpHold))
        Consumable.EndTopUp()
    end
end

-- ============================================================
-- Treasure routes -- action-button driven. A second click of the same
-- button (or route completion) stops it.
-- ============================================================
local Route = {
    active = nil,  -- "mining" | "herb" | nil
    list = nil,
    index = 1,
}

local routeGoStep, routeAdvance -- forward decl (mutually recursive)

local function routeStop(reason)
    if Route.active then
        AA.Log:Info(LOG, "Treasure route (%s) stopped%s.", Route.active, reason and (" (" .. reason .. ")") or "")
    end
    if HAVE_NAV then pcall(function() AA.Navigation:Stop() end) end
    Route.active = nil
    Route.list = nil
    Route.index = 1
end

-- Treasures are click objects: interact with the nearest gameobject within
-- a few yards of arrival.
local function routeInteractNearby(maxDist)
    if not HAVE_OM or not AA.ObjectManager.gameobjects then return false end
    for _, entry in ipairs(AA.ObjectManager.gameobjects) do
        if entry.distance > maxDist then break end -- sorted by distance
        if safeExists(entry) then
            -- Pointer, not the engine table -- same fix as the gather interact.
            pcall(function() AA.Host.Unlock(AA.Host.ObjectInteract, objPtr(entry)) end)
            return true
        end
    end
    return false
end

routeAdvance = function()
    if not Route.active then return end
    Route.index = Route.index + 1
    if Route.index > #Route.list then
        AA.Log:Info(LOG, "Treasure route (%s) complete.", Route.active)
        routeStop()
        return
    end
    routeGoStep()
end

routeGoStep = function()
    if not Route.active then return end
    local step = Route.list[Route.index]
    if not step then routeStop(); return end

    local wx, wy, wz = mapPercentToWorld(step.uiMap, step.x, step.y)
    if not wx then
        AA.Log:Warn(LOG, "Could not resolve the world position for '%s', skipping.", step.name)
        routeAdvance()
        return
    end

    AA.Log:Info(LOG, "Treasure route: heading to %s.", step.name)
    -- V2 PORT: capture the run generation for the deferred advance below.
    local myGen = _runGen
    local ok, err = pcall(function()
        AA.Navigation:WorldMoveTo(wx, wy, wz, step.uiMap, function(success)
            if not Route.active then return end -- route was cancelled mid-flight
            if myGen ~= _runGen then return end -- V2 PORT: stopped since we asked
            if success then
                routeInteractNearby(6)
                -- The ONLY C_Timer in this file, and therefore the only thing
                -- here that can outlive a stop. Route.active is cleared by
                -- teardown() and was V1's guard; the generation check is the
                -- second, and is the one that holds if a stop is followed by a
                -- fresh start inside this 1.5s window -- Route.active would be
                -- true again by then and V1's guard alone would let a step from
                -- the PREVIOUS run advance the new one.
                C_Timer.After(1.5, function()
                    if myGen ~= _runGen then return end
                    if Route.active then routeAdvance() end
                end)
            else
                AA.Log:Warn(LOG, "Treasure route: failed to reach '%s', skipping.", step.name)
                routeAdvance()
            end
        end)
    end)
    if not ok then
        AA.Log:Error(LOG, "WorldMoveTo raised an error: %s", tostring(err))
        routeAdvance()
    end
end

treasureMiningToggle = function()
    if not HAVE_NAV or not HAVE_MAP then
        AA.Log:Warn(LOG, "Treasure routes unavailable (missing Navigation or C_Map API).")
        return
    end
    if Route.active == "mining" then
        routeStop("toggled off")
        return
    end
    routeStop()
    Route.active = "mining"
    Route.list = MINING_TREASURES
    Route.index = 1
    AA.Log:Info(LOG, "Treasure route (mining) started with %d waypoints.", #MINING_TREASURES)
    routeGoStep()
end

treasureHerbToggle = function()
    if not HAVE_NAV or not HAVE_MAP then
        AA.Log:Warn(LOG, "Treasure routes unavailable (missing Navigation or C_Map API).")
        return
    end
    if Route.active == "herb" then
        routeStop("toggled off")
        return
    end
    routeStop()
    Route.active = "herb"
    Route.list = HERB_TREASURES
    Route.index = 1
    AA.Log:Info(LOG, "Treasure route (herbalism) started with %d waypoints.", #HERB_TREASURES)
    routeGoStep()
end

-- ============================================================
-- ESP -- draws through AA.Navigation's own world-space draw backend (the
-- SAME LibDraw/aalib-Shapes overlay the nav path renders through, registered
-- as a draw hook -- see Nav:AddDrawHook in systems/navigation.lua) instead of
-- a bespoke WorldToScreen + CreateFrame/CreateTexture/CreateLine renderer.
-- Nav clears and redraws that overlay ~15x/sec regardless of whether ESP is
-- on, so this hook draws nothing itself outside that cycle -- it just adds
-- shapes into the pass nav already runs, right after nav's own path/
-- blacklist/recorder draws. No pool/frames of our own to manage any more.
-- KNOWN TRADE-OFF: aalib Shapes has no texture/icon primitive, so the
-- per-node item icon can no longer be drawn -- a node is a coloured circle +
-- coloured name/distance label + coloured line, exactly like the nav path
-- itself (which is what was actually asked for).
-- ============================================================

-- Herb=green, Ore=red, Soil (Rich Soil, 248114)=purple. Kept as ONE table
-- (rather than three separate module-locals) to stay net-neutral on the
-- PUC-Lua 5.1 200-local-per-chunk cap this file is already pinned against.
-- Shape matches what AA.Navigation.Draw expects ({r=,g=,b=,a=}), not the old
-- array-form {r,g,b,a} the bespoke renderer used.
local ESP_COLORS = {
    herb = { r = 0.25, g = 1.0, b = 0.35, a = 1 },
    ore  = { r = 1.0,  g = 0.25, b = 0.25, a = 1 },
    soil = { r = 0.75, g = 0.35, b = 1.0, a = 1 },
}

-- Throttled diagnostic: "ESP: N nodes in range" every few seconds, so a
-- report of "ESP not showing" can be told apart from "genuinely 0 nodes
-- nearby" vs "matcher/draw pipeline broken".
local _espDebugNext = 0
local ESP_DEBUG_INTERVAL = 5.0

-- Registered with AA.Navigation:AddDrawHook (see load-time registration
-- below) and called once per nav draw pass, AFTER nav's own path/blacklist/
-- recorder draws, so it must gate its own "should I draw anything" the same
-- way the old renderer's hideAllEsp() early-outs used to -- the difference is
-- there's nothing to hide any more: nav's own Draw.clear() already wiped the
-- overlay this pass, so simply returning without drawing IS "hidden".
-- Candidates are matched by NAME (see matchNodeName) so variant nodes
-- (Lush/Seam/Voidbound/...) draw too, not just the base object id.
-- === DRAW SCRATCH: ALLOCATED ONCE, MUTATED IN PLACE =====================
--
-- espTick is registered with AA.Navigation:AddDrawHook, so it runs once per
-- _runDrawHooks pass -- EVERY FRAME -- and it used to build a fresh {x=,y=,z=}
-- for the marker, the icon, the label and the player end of the line, plus a
-- colour table for every busy node. That is up to five tables per drawn node
-- per frame, and esp/core.lua's header states the intended contract outright:
-- the draw half allocates NOTHING.
--
-- Safe to share: every Draw.* primitive reads x/y/z (and the colour fields) on
-- entry and keeps no reference, and the line's two ends have their own slots so
-- nothing aliases within a call.
--
-- HUNG OFF `Gather` RATHER THAN A NEW LOCAL, and that is load-bearing rather
-- than a style choice: this chunk sits EXACTLY on PUC-Lua 5.1's limit of 200
-- locals per function, and adding even one more made the client SILENTLY DROP
-- THE WHOLE FILE -- caught by tools/check_lua51.py ("main function has more
-- than 200 local variables"). Anything new at this scope has to go on an
-- existing table.
Gather.espScratch = {
    node   = { x = 0, y = 0, z = 0 },
    icon   = { x = 0, y = 0, z = 0 },
    label  = { x = 0, y = 0, z = 0 },
    player = { x = 0, y = 0, z = 0 },
    dim    = { r = 1, g = 1, b = 1, a = 1 },
}

local function espTick()
    -- Bot stopped / ESP toggle off => draw nothing this pass (nav's clear
    -- already wiped the overlay -- nothing left to do).
    if not AA.running then return end
    if not S:Get("show_esp") then return end
    if not HAVE_OM or not HAVE_NAV then return end
    if not AA.ObjectManager.gameobjects then return end
    local Draw = AA.Navigation.Draw
    if not Draw or not Draw.backend then return end

    local bases = enabledBaseNames()
    local now = GetTime()
    if #bases == 0 and not catchAllEnabled() then
        if now >= _espDebugNext then
            _espDebugNext = now + ESP_DEBUG_INTERVAL
            AA.Log:Debug(LOG, "ESP: 0 nodes in range (nothing enabled)")
        end
        return
    end

    local range = 200  -- hardcoded scan range (slider removed)
    local vertBelow = 350  -- hardcoded vertical scan (slider removed)

    local px, py, pz
    pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    -- There is no flying on the vanilla-lineage builds, so isAirborne() can
    -- only ever answer false there and passesScanGate's generous downward
    -- vertBelow band is unreachable -- the tight grounded tolerance is always
    -- the one used. Skip the read rather than pay for it every frame.
    local flying = (not AA._HerbMinerClassic.noFlight()) and isAirborne() or false

    local matchCount = 0
    local scanned = 0

    for _, entry in ipairs(AA.ObjectManager.gameobjects) do
        scanned = scanned + 1
        if scanned > SCAN_LOOP_CAP then
            warnOnce("scan_cap_esp", "ESP scan hit the " .. SCAN_LOOP_CAP .. "-entry scan cap this pass, so some far or high nodes may not be drawn.")
            break
        end
        if safeExists(entry) then
            local x, y, z = safePos(entry)
            if x and passesScanGate(px, py, pz, x, y, z, range, vertBelow, flying) then
                local rawName = safeName(entry)
                local nodeDef = matchNodeCandidate(entry, rawName, bases)
                if nodeDef then
                    local key = tostring(entry)
                    -- NOTE: no Gather.soilBlocked() gate here on purpose -- ESP keeps
                    -- drawing Rich Soil (purple) even while we're seedless. Drawing
                    -- costs no time; only the SELECTION sites skip it.
                    -- Just-gathered / on our post-gather cooldown -- drop it from the
                    -- draw list immediately, don't wait for the object to despawn.
                    local recentUntil = Gather.recent[key]
                    -- GATHERABLE ONLY (owner, 2026-08-04: "node ESP should only
                    -- show nodes that have the gatherable flag, if its not
                    -- gatherable get rid off it on my screen"). Fail-OPEN: an
                    -- unreadable flag still draws, because for an overlay,
                    -- showing a node that turns out to be spent is a far
                    -- smaller sin than hiding a live one.
                    --
                    -- ON CLASSIC THE RULE IS NOW "SHOW IT, MARKED", NOT "HIDE
                    -- IT" (owner, 2026-09-22: show gatherable-vs-loot-window
                    -- state). The measured flag there is descriptor 0x094 bit
                    -- 0x8000 CLEARED, which means "a loot window is open on
                    -- me" -- ours or another player's -- and a node mid-loot
                    -- is about to be gatherable again, not spent. Hiding it
                    -- makes the overlay flicker off exactly when you are
                    -- looking at it. It draws dimmed and labelled "busy".
                    --
                    -- The retail path is untouched: bit 0x10 (NOT_SELECTABLE),
                    -- via isNodeDepleted, set when the node has been taken.
                    -- This reads the flag; it does not own it.
                    local busy = false
                    local visible
                    if AA._HerbMinerClassic.noFlight() then
                        busy = (AA._HerbMinerClassic.gatherableNow(entry) == false)
                        visible = true
                    else
                        visible = not isNodeDepleted(entry)
                    end
                    if not (recentUntil and now < recentUntil) and visible then
                        -- Explicit `kind` wins (e.g. Rich Soil is `items`-shaped
                        -- like an ore but is its own category); falling back to
                        -- the old items-vs-item heuristic preserves existing
                        -- herb/ore coloring for every def that doesn't set kind.
                        local kind = nodeDef.kind or (nodeDef.items and "ore" or "herb")
                        local color = ESP_COLORS[kind] or ESP_COLORS.herb
                        -- A busy node is the same colour, dimmed -- it is the
                        -- same node and will be gatherable again shortly, so
                        -- recolouring it would read as a different category.
                        local scratch = Gather.espScratch
                        if busy then
                            local dim = scratch.dim
                            dim.r, dim.g = color.r * 0.45, color.g * 0.45
                            dim.b, dim.a = color.b * 0.45, color.a
                            color = dim
                        end
                        local nodePos = scratch.node
                        nodePos.x, nodePos.y, nodePos.z = x, y, z + 0.3

                        -- Mirrors the nav path's own draw idiom exactly (see
                        -- Nav:_drawAANavV2 in systems/navigation.lua): a
                        -- coloured circle marker at the node, a coloured
                        -- name+distance label above it, a coloured line from
                        -- the player -- same primitives, same world-space
                        -- z-offsets, same backend, so it looks consistent
                        -- with "the drawing to the point we are flying to".
                        Draw.marker(nodePos, 1.0, color, 2)

                        -- Distance was read straight off entry.distance and fed
                        -- to string.format. Under ForceTaint_Strong that field
                        -- can be a Secret Value, and %.0f on one throws -- inside
                        -- a draw hook Nav pcalls, so the whole ESP pass would
                        -- vanish for that frame with no error surfaced. Laundered,
                        -- and computed from positions when the field will not
                        -- read (we already have both points here).
                        local dist = AA.UnwrapNum(entry.distance)
                        if dist == nil and px then
                            local dx, dy, dz = px - x, py - y, pz - z
                            dist = (dx * dx + dy * dy + dz * dz) ^ 0.5
                        end
                        local label = rawName or nodeDef.name or "Node"
                        if dist then label = string.format("%s  %.0fy", label, dist) end
                        -- WHAT THE SUFFIXES MEAN, and why they are worth the
                        -- clutter. Both say "we do not know", and the overlay
                        -- must never look more certain than the data is.
                        --
                        --   ?id     this entry id has NEVER been seen in this
                        --           client. It is inherited vanilla data and
                        --           may not exist here at all. Fifty of the
                        --           fifty-four ids are in this state, so the
                        --           FOUR without the mark are the meaningful
                        --           ones (see CONFIRMED_IDS).
                        --   ?skill  the skill required to gather it is UNKNOWN
                        --           and cannot currently be sourced: the
                        --           client's lock.csv holds the real vanilla
                        --           curves, but gameobjects.csv on this build
                        --           ships no gathering-node rows, so there is
                        --           no lockId to join them with. The shipped
                        --           rows' skillLevel is a sentinel 1 on most
                        --           species and modern-retail rescales on the
                        --           rest, which conflict with the client's own
                        --           numbers. So the gate fails OPEN and says
                        --           so here rather than implying a yes or a
                        --           no. When a real source lands, this suffix
                        --           is what gets replaced with a number.
                        --   busy    a loot window is open on it right now.
                        if AA._HerbMinerClassic.noFlight() then
                            local oid = safeId(entry)
                            if not (oid and AA._HerbMinerClassic.CONFIRMED_IDS[oid]) then
                                label = label .. " ?id"
                            end
                            label = label .. " ?skill"
                            if busy then label = label .. " busy" end
                        end

                        -- Icon above the label. The node's own first item is the
                        -- right picture for it -- a Copper node shows copper ore
                        -- -- and item icons are what a gatherer recognises at a
                        -- glance. Resolved once per def and cached: this runs for
                        -- every drawn node every ESP pass, and GetItemIconByID is
                        -- a real lookup, not a table read.
                        local icon = AA.GathererEspIcon(nodeDef)
                        if icon then
                            local ip = scratch.icon
                            ip.x, ip.y, ip.z = x, y, z + 3.2
                            Draw.icon(ip, icon, 34, 1)
                        end

                        local lp = scratch.label
                        lp.x, lp.y, lp.z = x, y, z + 2
                        Draw.text(lp, label, color, 12)
                        if px then
                            local pp = scratch.player
                            pp.x, pp.y, pp.z = px, py, pz + 0.3
                            Draw.line(pp, nodePos, color, 2)
                        end

                        matchCount = matchCount + 1
                        -- FPS safety valve (mirrors nav's own blacklist
                        -- MAX_DRAWN cap): a dense cluster of matched nodes
                        -- shouldn't turn into an unbounded number of world
                        -- shapes in one pass.
                        if matchCount >= 60 then break end
                    end
                end
            end
        end
    end

    if now >= _espDebugNext then
        _espDebugNext = now + ESP_DEBUG_INTERVAL
        AA.Log:Debug(LOG, "ESP: %d nodes in range", matchCount)
    end
end

-- Register once at load: nav draws this hook itself, right after its own
-- path/blacklist/recorder draws, every draw pass (see
-- Nav:update in systems/navigation.lua) -- no separate ticker/timer needed on
-- this side.
--
-- THIS IS FRAME RATE, NOT 15Hz. These comments said "throttled (~15Hz)" and
-- that has been false since the throttle was removed from navigation.lua
-- (DRAW_HZ is kept only for consumers that still quote the old cadence;
-- Nav:update calls _runDrawHooks unconditionally from a bare OnUpdate, with
-- no accumulator and no gate -- owner: "can we upadte this to 60hz, the
-- bugging lines drives me nuts"). So every draw hook runs 60-144+ times a
-- second and the whole ESP geometry is rebuilt from scratch each time. A
-- comment that understates the cost by an order of magnitude is worse than no
-- comment: it is what let a 47-entry settings rebuild sit in this path
-- unnoticed (see enabledBaseNames' memo).
-- Nav:update in systems/navigation.lua) -- no separate ticker/timer needed on
-- this side, and no double-draw since the old watcher-driven espTick() call
-- is gone (see the watcher OnUpdate below).
if HAVE_NAV and type(AA.Navigation.AddDrawHook) == "function" then
    AA.Navigation:AddDrawHook("herbminer_esp", espTick)
end

-- ============================================================
-- Watcher frame: single ~10Hz tick driving gathering and teas. Mirrors the
-- fishing.lua/world_quests.lua built-in-script pattern (module-owned
-- CreateFrame + OnUpdate, pcall-wrapped per-system ticks so one system's
-- error can't kill the others) -- except this file is a DOWNLOADABLE script,
-- not a permanently-boot-loaded built-in, so the tick additionally self-gates
-- on isActiveScript(). Raised to ~10Hz (from the original plugin's 5Hz) so
-- the gather state machine and route-following react/re-path faster between
-- nodes. ESP no longer shares this tick -- it's a registered AA.Navigation
-- draw hook now (see espTick's own registration above), driven by nav's own
-- frame-rate draw pass instead.
-- ============================================================
local watcher = CreateFrame("Frame")
local _acc = 0
local TICK_INTERVAL = 0.1 -- ~10Hz
local _scriptActive = false
-- (pause->resume and death->resurrect edge tracking lives on the Consumable
-- table -- Consumable._prevPaused / ._prevDead -- not new module locals: this
-- chunk is at PUC-Lua 5.1's 200-local ceiling.)

-- Full teardown -- stop any in-progress gather/flight cleanly and drop every
-- bit of session state. Same body the plugin's old PLUGIN_STOP handler ran;
-- now fired on the active-script edge dropping to false (bot stopped, this
-- script unloaded, or another script/rotation-only took over). Idempotent --
-- safe to call repeatedly (e.g. both the tick edge and SCRIPT_UNLOADED can
-- fire it back-to-back).
local function teardown()
    -- Only stop nav if WE plausibly own it right now (mid-gather approach/
    -- interact, mid-flight along the Route Mode line, or an active treasure
    -- route) -- never seize movement from the main bot.
    if HAVE_NAV and (Gather.state == "moving" or Gather.state == "gathering"
        or RouteMode.lastMoveKey ~= nil or Route.active) then
        pcall(function() AA.Navigation:Stop() end)
    end
    Gather.state = "idle"
    Gather.targetKey = nil
    Gather.targetPos = nil
    Gather.targetName = nil
    Gather.targetId = nil
    Gather.movingSince = nil
    Gather.approachStartedAt = nil
    -- Re-divert budget is PER CYCLE, not per session: reset wherever the
    -- approach clock is, so a fresh node always gets its full allowance.
    Gather.redivertCount = 0
    if Gather.onTheWayReset then Gather.onTheWayReset() end
    Gather.movingReissues = 0
    Gather.approachMinDist = nil
    Gather.approachMinDistAt = nil
    Gather.job = nil
    Gather.heldNode = nil
    Gather.pendingResume = nil
    Gather.pendingResumeKey = nil
    Gather.pendingResumeAttempts = 0

    -- Combat yield: drop the pause/settle/downtime state so a reload starts clean.
    CombatYield.active = false
    CombatYield.clearedAt = nil
    CombatYield.downtimeStart = nil

    -- Route Mode: drop the per-zone flight-line cache + follow position so a
    -- reload rebuilds fresh rather than reusing a stale cache.
    RouteMode.sig = nil
    RouteMode.coord = nil
    RouteMode.convZone = nil
    RouteMode.waypoints = {}
    RouteMode.index = 0
    RouteMode.lastMoveKey = nil
    RouteMode.raw = nil
    RouteMode.buildDone = true

    routeStop()

    -- No hideAllEsp() any more -- ESP now draws through nav's own draw hook,
    -- which is re-gated on AA.running/show_esp every pass (see espTick); once
    -- the bot stops, the hook simply stops adding shapes and nav's own
    -- Draw.clear() keeps the overlay clean.

    setNoPull(false)

    -- Drop any in-progress channeled-drink hold too, so a reload/stop can't
    -- leave gatherTick permanently blocked on a stale Consumable.drinking --
    -- and the same for the top-up hold, which freezes gatherTick identically.
    Consumable.drinking = nil
    Consumable.EndTopUp()

    AA.Log:Debug(LOG, "Stopped and cleaned up.")
end

watcher:SetScript("OnUpdate", function(_, elapsed)
    local shouldRun = AA.running == true and isActiveScript()
    if not shouldRun then
        if _scriptActive then
            _scriptActive = false
            teardown()
        end
        return
    end
    local justActivated = not _scriptActive   -- stop->start / (re)activation edge
    _scriptActive = true

    -- Consumable buff re-check on the edges where "Relaxed"/Firewater may have
    -- dropped: bot stop->start (justActivated), pause->resume, and death->
    -- resurrect. Done here BEFORE the tick-rate throttle so the reset can never
    -- be skipped on the activation tick; the reset just clears throttle
    -- bookkeeping, so consumableTick re-applies any MISSING buff on its next
    -- run (a still-active buff is left alone by its own presence check).
    local paused = AA.paused == true
    local dead = AA.SafeBool(false, UnitIsDeadOrGhost, "player")
    if justActivated or (Consumable._prevPaused and not paused) or (Consumable._prevDead and not dead) then
        Consumable.ResetThrottles()
    end
    Consumable._prevPaused = paused
    Consumable._prevDead = dead

    _acc = _acc + (elapsed or 0)
    if _acc < TICK_INTERVAL then return end
    _acc = 0

    local now = GetTime()

    local ok1, err1 = pcall(gatherTick, now)
    if not ok1 then AA.Log:Error(LOG, "Gather tick error: %s", tostring(err1)) end

    local ok2, err2 = pcall(consumableTick, now)
    if not ok2 then AA.Log:Error(LOG, "Consumable tick error: %s", tostring(err2)) end

    -- ESP no longer ticks here -- it's now a registered AA.Navigation draw
    -- hook (see "Register once at load" above) that nav itself pcall's and
    -- runs on its own frame-rate draw pass, so ticking it again here would double-
    -- draw into the same overlay.
end)

-- Minimal read-only status API (for the panel below).
local HerbMinerStatus = {}
function HerbMinerStatus:GetState() return Gather.state end
function HerbMinerStatus:GetRouteActive() return Route.active end
function HerbMinerStatus:IsActive() return AA.running == true and isActiveScript() end
AA.HerbMiner = HerbMinerStatus

AA.Log:Debug(LOG, "Module loaded.")

-- ============================================================
-- Settings/control panel -- a THIN SHELL (title + status readout) that reuses
-- the SAME spec -> settings-rows renderer the Plugins panel uses
-- (AA.SettingsRenderer, gui/settings_renderer.lua -- extracted from
-- gui/panels/plugins.lua's old inline renderer so both consumers share one
-- UI implementation instead of duplicating it). SETTINGS_SPECS above is the
-- exact same spec table this plugin used to hand AA.Plugins:DefineSettings;
-- only WHERE it renders changed (this script's own panel instead of the
-- Plugins panel's detail view), bound to S (the AA.Config shim) instead of
-- AA.Plugins:GetValue/SetValue. Built INLINE since this is a single
-- self-contained downloadable script file (no companion gui/panels/*.lua the
-- way the built-in Fishing/World Quests scripts ship). Shown only while this
-- script is the active/loaded one, exactly like their nav tabs.
-- ============================================================
local HerbMinerPanel = { frame = nil }

function HerbMinerPanel:Create(parent)
    -- AA.UI ONLY, no AA.Theme. This panel used to open with
    -- `local Theme = AA.Theme` and build its own FontStrings off it, which
    -- docs/script-authoring.md section 11 forbids outright ("AA.Theme and
    -- AA.Widgets are engine internals"). Every reach was for a font or a
    -- colour, and AA.UI now spells both -- Heading/Label for the text,
    -- UI.Color for the tuple.
    local UI = AA.UI

    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()

    local yOff = -8
    local header = UI.Heading(f, { label = "Herb & Miner" })
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    yOff = yOff - 20

    local div = UI.Divider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12

    local statusText = UI.Label(f, { size = 11, color = "text_dim",
        label = "Idle -- press the main START button to gather" })
    statusText:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    statusText:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    yOff = yOff - 24

    local settingsHeader = UI.Heading(f, { label = "Settings" })
    settingsHeader:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    yOff = yOff - 18

    local settingsDiv = UI.Divider(f)
    settingsDiv:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    settingsDiv:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, yOff)
    yOff = yOff - 10

    if not AA.SettingsRenderer then
        local missing = UI.Label(f, { size = 9, color = "text_dim",
            label = "Settings renderer unavailable on this engine build." })
        missing:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
        self.frame = f
        return
    end

    local box = CreateFrame("Frame", nil, f)
    box:SetPoint("TOPLEFT", f, "TOPLEFT", 4, yOff)
    box:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -4, 8)
    local scroll, content, setHeight = UI.ScrollFrame(box)

    local contentW
    local okW, w = pcall(function() return content:GetWidth() end)
    if okW and type(w) == "number" and w > 40 then contentW = w end
    contentW = contentW or 360

    -- Third and last ensure() call site: the panel must render the species
    -- checkboxes this client actually has, not Midnight's five herbs.
    AA._HerbMinerClassic.ensure()
    local height = UI.RenderSettings(content, SETTINGS_SPECS, contentW, S, LOG)
    setHeight(height)

    self.frame = f

    -- Live status readout
    local ticker = CreateFrame("Frame", nil, f)
    ticker:SetScript("OnUpdate", function()
        if not f:IsVisible() then return end
        if HerbMinerStatus:IsActive() then
            local state = HerbMinerStatus:GetState()
            local route = HerbMinerStatus:GetRouteActive()
            if route then
                statusText:SetText(("Gathering -- %s (treasure route: %s)"):format(state, route))
            else
                statusText:SetText(("Gathering -- %s"):format(state))
            end
            statusText:SetTextColor(0.3, 1, 0.3)
        else
            statusText:SetText("Idle -- press the main START button to gather")
            statusText:SetTextColor(UI.Color("text_dim"))
        end
    end)
end

AA._HerbMinerPanel = HerbMinerPanel

-- ============================================================
-- Lifecycle -- V2 PORT. This whole block is rewritten.
--
-- V1 inferred its own start/stop by subscribing to SCRIPT_LOADED /
-- SCRIPT_UNLOADED and comparing slugs, then watching an edge inside its
-- OnUpdate. V2 hands us the four transitions directly, so it reads them
-- instead of deducing them.
--
-- WHY THAT IS NOT JUST TIDIER: the inferred version could only notice a stop
-- on its NEXT TICK, because the edge lived in the tick. A hook fires
-- synchronously on the stop. That difference is the whole reason OnStop can be
-- trusted to have halted movement by the time Stop returns.
--
-- The docs (script-authoring.md section 5) pin down two asymmetries that this
-- relies on and that are easy to get wrong:
--   - Load while the bot is ALREADY RUNNING fires OnStart right after OnLoad.
--     So OnStart is genuinely always called; the tick never has to self-start.
--   - Unload while running fires OnStop BEFORE OnUnload. So teardown lives in
--     OnStop only, and OnUnload does not repeat it.
--
-- WE OWN OUR OWN CLEANUP (section 6). Host:Require re-executes this entire
-- chunk on every Load, so anything registered at file scope registers again on
-- a second load. Everything registered below is undone in OnUnload for exactly
-- that reason -- load/unload/load must not end up with two watchers and two
-- draw hooks running the gatherer twice over.
-- ============================================================
local function showPanel()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel("Gatherer", HerbMinerPanel, true) end)
    end
end

local function hidePanel()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel("Gatherer") end)
    end
end

script:OnLoad(function()
    showPanel()
    -- Install the UNIT_SPELLCAST_* recorder once, at load. It is a pure
    -- recorder (timestamps + ids, no scheduling, no actions), so leaving it
    -- registered across start/stop is harmless -- and it means a gather cast
    -- that begins in the same tick a run starts is already being watched.
    Gather.installCastWatch()
    AA.Log:Info(LOG, "Loaded.")
end)

script:OnStart(function()
    -- Bump FIRST. A stale continuation from a previous run must not be able to
    -- act on this one, and the cheapest way to guarantee that is for the new
    -- run to have a number the old closures cannot match.
    _runGen = _runGen + 1
    _running = true
    _scriptActive = false   -- let the watcher see a fresh activation edge

    -- DRINK BEFORE MOVING ANYWHERE (owner: "we should do it first thing in this
    -- script too and drink before moving anywhere!").
    --
    -- gatherTick holds all movement while this is set, so the very first thing a
    -- run does is top up rather than fly off with the buffs down. Requested here
    -- on the START edge rather than in the tick, so it happens exactly once per
    -- run and cannot re-trigger mid-route.
    --
    -- Costs nothing when there is nothing to drink: consumableTick releases the
    -- hold on its first full pass. Releases immediately if we start AIRBORNE
    -- (see the hold in gatherTick) -- a top-up we cannot perform must never
    -- freeze the start of a run.
    Consumable.EndTopUp()   -- clear any hold left by a previous run
    Consumable.RequestTopUp("script start")

    AA.Log:Info(LOG, "Started.")
    warnIfUndefended()
end)

script:OnStop(function()
    -- Order matters. Flip the flags before teardown so anything teardown()
    -- calls that re-enters isActiveScript() sees "stopped" and does not
    -- re-arm. Then bump the generation, which invalidates the one C_Timer this
    -- file schedules (the treasure-route advance) and every leg callback
    -- Navigation is holding for us.
    _running = false
    _scriptActive = false
    _runGen = _runGen + 1

    local ok, err = pcall(teardown)
    if not ok then AA.Log:Error(LOG, "Teardown error: %s", tostring(err)) end

    -- Belt and braces on the movement itself. teardown() only stops nav when
    -- it believes WE own it (mid-approach, mid-route) -- deliberately, so a
    -- stop here never seizes movement from another consumer. But a stop must
    -- not depend on that belief being right, so ask the systems we could
    -- possibly have started to stop regardless. Each is individually pcall'd:
    -- this is a stop path, and one throwing system must not spare the others.
    if AA.Flight then pcall(function() AA.Flight:Stop() end) end
    if AA.Navigation then pcall(function() AA.Navigation:Stop() end) end
    if AA.Steering then pcall(function() AA.Steering:Stop() end) end
    if AA.ClickToMove then pcall(function() AA.ClickToMove:Stop() end) end

    AA.Log:Info(LOG, "Stopped.")
end)

script:OnUnload(function()
    -- OnStop has already run if the bot was running (see the block comment
    -- above), so this does NOT repeat teardown. It undoes the things that were
    -- registered at LOAD time and would otherwise survive -- and double up on
    -- the next load.
    _running = false
    _runGen = _runGen + 1

    hidePanel()

    -- The ESP draw hook. Registered at file scope against AA.Navigation; a
    -- second load would register a second one under the same name (harmless,
    -- it is a keyed table) but leaving it behind means ESP keeps drawing for a
    -- script that is no longer loaded.
    if AA.Navigation and AA.Navigation.RemoveDrawHook then
        pcall(function() AA.Navigation:RemoveDrawHook("herbminer_esp") end)
    end

    -- The 10Hz watcher frame. There is no DestroyFrame in WoW, so the frame
    -- itself leaks by design -- what must not leak is its SCRIPT, because a
    -- re-load creates a second frame and the old one would keep ticking
    -- alongside it. Clearing the handler is what makes repeated load cycles
    -- idempotent.
    if watcher then
        pcall(function() watcher:SetScript("OnUpdate", nil) end)
        pcall(function() watcher:Hide() end)
    end

    -- Drop the globals this file published, so a stale reference cannot be
    -- mistaken for a live script.
    AA.HerbMiner = nil
    AA._HerbMinerPanel = nil

    AA.Log:Info(LOG, "Unloaded.")
end)

return script
