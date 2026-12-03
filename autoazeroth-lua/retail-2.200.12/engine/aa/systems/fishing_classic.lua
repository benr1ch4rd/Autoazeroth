-- aa/systems/fishing_classic.lua -- stand-still fishing for Classic.
--
-- Owner: "fishing for classic, lets re-do it all. this is only stand still
-- fishing" and "we just use the same script, build differnt logic ... show
-- differnt logic depending on the flavour we are on".
--
-- So: one fishing SCRIPT and one settings panel, two implementations behind
-- them. aa/systems/fishing.lua keeps retail -- pools, swarms, patrol routes,
-- flight, fished-up chests. None of that exists here. This file does one thing:
-- stand where you are put, cast, wait for the bite, click the bobber, empty the
-- loot window, repeat.
--
-- ONE ADDITION, STILL STAND-STILL (2026-11-23): if a school of fish is already
-- within casting distance of where we stand, turn to it before each cast and
-- reel in a bobber that lands outside it (see "POOLS IN CAST RANGE" below).
-- Owner decision: cast range only, never walk to a pool. Toggle
-- fishing.prefer_pools, default on.
--
-- === EVERY CONSTANT BELOW WAS MEASURED, NOT PORTED ======================
--
-- Retail's values are a different build's answers and most of them are wrong
-- here. Measured live on Classic Beta 1.60.1.69913 (Elwynn Forest):
--
--   bobber entry id   35591          ("Fishing Bobber"; retail's id differs)
--   fishing spell     7620           IsSpellKnown true  <- CHARACTER-SPECIFIC,
--                                    NOT a build constant. See the note at
--                                    fishingSpell() below: 7620 is APPRENTICE,
--                                    and this line reading like a measured
--                                    build fact is what put a hardcoded rank in
--                                    the code and broke fishing for anyone past
--                                    Apprentice (owner report 2026-09-26).
--   bite signal       byte at 0x114  209 -> 211 at the bite
--   bobber position   NEVER MOVES    z flat at 57.7178 for 8s, player at 58.30
--   ObjectAnimationFlag  nil         (read nil; Nn itself unmeasured, 2026-10-31)
--   ObjectCreator     useless        returns a handle; ObjectGUID(handle)=nil
--                                    and it never equals Object("player")
--
-- THE POSITION FINDING IS THE IMPORTANT ONE. Retail detects the bite from a
-- sharp downward Z jerk and auto-calibrates a threshold from the bobber's
-- resting bob. There is no bob here at all -- the object's position is static
-- for the whole cast -- so that entire approach is dead and the animation byte
-- is the only signal.
local Host, AA = ...

local FishingClassic = {
    _state = "IDLE",
    _stats = { casts = 0, catches = 0, looted = 0, missed = 0 },
}

local BOBBER_ID        = 35591

-- === THE FISHING SPELL IS NOT A CONSTANT ================================
--
-- This was `local FISHING_SPELL = 7620`, and the header above still lists
-- "fishing spell 7620 IsSpellKnown true" among the measured constants. That
-- measurement was REAL and it was CHARACTER-SPECIFIC, which the header does not
-- say -- 7620 is the APPRENTICE rank. Vanilla fishing is four separate spells,
-- all named "Fishing", and you know exactly the one matching your skill.
--
-- Owner, 2026-09-26: the log filled with "Fishing (7620) is not known on this
-- character." His character had ranked up to Journeyman (7731), IsSpellKnown
-- (7620) answered false, Start() refused, and the fishing script retried it
-- every tick -- so an Error line per tick and fishing that never began.
--
-- MEASURED on that character: 7620 false, 7731 TRUE, 7732 false, 18248 false,
-- and C_Spell.GetSpellInfo("Fishing") answers 7731 -- the name resolves the rank
-- by itself.
--
-- RESOLVED THROUGH aa/systems/fishing.lua, not re-listed here. Two copies of
-- "which rank am I" is exactly how the two modules drift apart, and this file's
-- own header already warns that porting the other module's values is how you get
-- wrong ones. load_engine.lua loads this file AFTER fishing.lua and says so, so
-- the dependency is sound.
-- THROUGH AA.FishingSpell, NOT AA.Fishing.
--
-- AA.Fishing is not a stable handle here: the alias block at the bottom of this
-- very file points it AT THIS MODULE on classic, so reaching through it finds
-- FishingClassic -- which has no ResolveSpell. The first cut of this did exactly
-- that and the owner got "cannot resolve the Fishing spell" on a character whose
-- rank resolves perfectly: AA.Fishing was a table, AA.Fishing.ResolveSpell was
-- nil, and this function was asking itself.
--
-- AA.FishingSpell is a dedicated namespace neither module owns, published by
-- fishing.lua, which load_engine.lua loads before this file.
local function fishingSpell()
    local S = AA.FishingSpell
    if S and S.Resolve then
        local name, id = S.Resolve()
        return name, id
    end
    -- fishing.lua absent is a broken install, not a state to work around: both
    -- files ship together and the loader orders them. Say so rather than
    -- inventing a rank.
    return nil, nil
end
local ANIM_OFFSET      = 0x114   -- measured; the byte that moves on a bite
local ANIM_BYTES       = 1
local CALIBRATE_FOR    = 1.0     -- s of resting samples before a bite counts
local BITE_GRACE       = 0.35    -- s after the cast before we look at all
local MAX_CAST_LIFE    = 30      -- s: a cast that never bites is abandoned
local LOOT_SETTLE      = 0.35    -- s to let the loot window populate
-- How long to keep retrying the loot window before deciding it is stuck. Longer
-- than any normal loot takes, so reaching it means something is genuinely wrong
-- (full bags) rather than merely slow.
local LOOT_RETRY_FOR   = 5
local RECAST_MIN       = 0.8
local RECAST_MAX       = 1.6
-- Between casts, hold the recast while AA.BagKeeper has a container (a fishing
-- clam) to open -- see _yieldToBagKeeper. Bounded so a clam that will not open
-- can never stop fishing.
local BAG_YIELD_MAX      = 8    -- s one hold may last
local BAG_YIELD_COOLDOWN = 60   -- s after a hold that ran out before holding again

-- === ACCESSORS ==========================================================
--
-- Natives want the POINTER, not the object table, and return nil for a table
-- without complaining -- the same trap documented in aa/systems/fishing.lua.
local function ptrOf(o)
    if type(o) == "table" then return o.pointer or o.object end
    return o
end

local function guidOf(ptr)
    local g
    pcall(function() g = Host.ObjectGUID(ptr) end)
    return type(g) == "string" and g or nil
end

local function cfg(key, default)
    return AA.Config:Get("fishing." .. key, default)
end

local function log(level, fmt, ...)
    if AA.Log and AA.Log[level] then AA.Log[level](AA.Log, "FishingC", fmt, ...) end
end

-- === BOBBER IDENTITY ====================================================
--
-- OURS IS THE ONE THAT WAS NOT THERE BEFORE WE CAST.
--
-- Ownership cannot be read on this client: ObjectCreator returns a handle that
-- never matches Object("player") and ObjectGUID() of it is nil. Nearest-bobber
-- is a coin toss -- MEASURED two bobbers at 13.4 and 13.7 yards, 0.3 yards
-- apart, so picking the closer one would take a stranger's bobber about half
-- the time and sit there watching it forever.
--
-- Snapshotting the GUIDs present before the cast and claiming the new one is
-- exact, needs no ownership API, and cannot be fooled by someone fishing
-- alongside us.
function FishingClassic:_snapshotBobbers()
    local seen = {}
    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if type(list) == "table" then
        for i = 1, #list do
            local e = list[i]
            pcall(function()
                if e.id ~= BOBBER_ID then return end
                local g = guidOf(ptrOf(e))
                if g then seen[g] = true end
            end)
        end
    end
    self._preCast = seen
end

function FishingClassic:_findOurBobber()
    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if type(list) ~= "table" then return nil, nil end
    local pre = self._preCast or {}
    local fallback, fallbackGuid, fallbackDist
    for i = 1, #list do
        local e = list[i]
        local found, foundGuid
        pcall(function()
            if e.id ~= BOBBER_ID then return end
            local p = ptrOf(e)
            local g = guidOf(p)
            if not g then return end
            local d = tonumber(e.distance) or 999
            if d > 45 then return end
            if not pre[g] then
                found, foundGuid = p, g
                return
            end
            -- Everything else, kept only as a last resort.
            if not fallbackDist or d < fallbackDist then
                fallback, fallbackGuid, fallbackDist = p, g, d
            end
        end)
        if found then return found, foundGuid end
    end
    -- NO NEW BOBBER. Deliberately return nothing rather than the nearest one:
    -- claiming a bobber that existed before our cast means claiming someone
    -- else's, and watching it will never produce a bite we can act on.
    return nil, nil
end

-- === BITE DETECTION =====================================================
--
-- The byte at 0x114 sits at a resting value for the whole cast and steps up on
-- the bite (measured 209 -> 211, the same +2 the retail build shows from
-- 17 -> 19). The RESTING VALUE IS NOT A CONSTANT -- it differed between builds
-- and may differ per bobber -- so it is calibrated from this cast's own first
-- second rather than hard-coded, and any departure from it counts.
function FishingClassic:_anim(ptr)
    local v
    pcall(function() v = Host.ObjectField(ptr, ANIM_OFFSET, ANIM_BYTES) end)
    return type(v) == "number" and v or nil
end

function FishingClassic:_isBite(ptr)
    local v = self._anim(self, ptr)
    if not v then return false end
    local now = GetTime()
    if not self._restAnim then
        self._restAnim = v
        self._restSince = now
        return false
    end
    -- Still settling: a value seen during calibration becomes the resting one.
    if now - (self._restSince or now) < CALIBRATE_FOR then
        self._restAnim = v
        return false
    end
    return v ~= self._restAnim
end

-- === LOOT ===============================================================
--
-- Owner: "before we re-cast we have to loot the items from the loot window".
--
-- This is a STATE, not a side effect: the machine does not return to casting
-- while the window still holds anything. autoLootDefault is 1 on this client so
-- most catches empty themselves, but a full bag or a modifier-held click leaves
-- the window up, and casting again on top of it loses the fish.
function FishingClassic:_lootEverything()
    local n = 0
    pcall(function() n = GetNumLootItems() or 0 end)
    if n <= 0 then return true end
    -- Backwards: LootSlot re-indexes as slots clear, so descending avoids
    -- skipping every other item.
    for slot = n, 1, -1 do
        pcall(function() LootSlot(slot) end)
    end
    local left = 0
    pcall(function() left = GetNumLootItems() or 0 end)
    if left > 0 then return false end
    self._stats.looted = (self._stats.looted or 0) + n
    pcall(function() CloseLoot() end)
    return true
end

-- === CASTING ============================================================
function FishingClassic:_channelling()
    local name
    pcall(function() name = UnitChannelInfo("player") end)
    return name ~= nil
end

function FishingClassic:_cast()
    local P = AA.Engine and AA.Engine.protected
    if not P then return false end
    self:_snapshotBobbers()
    local ok = false
    -- By id first: a localised name is a second way to be wrong, and the id was
    -- confirmed known on this character.
    -- BY THE RESOLVED RANK, not a literal. Casting 7620 on a Journeyman is a
    -- cast of a spell the character does not have.
    local spellName, spellId = fishingSpell()
    pcall(function()
        if spellId and P.CastSpellByID then
            P.CastSpellByID(spellId)
            ok = true
        elseif P.CastSpellByName then
            -- The client's OWN name, so this works on a localised install. Only
            -- falls back to the English literal when nothing resolved at all.
            P.CastSpellByName(spellName or "Fishing")
            ok = true
        end
    end)
    if ok then
        self._stats.casts = (self._stats.casts or 0) + 1
        self._castAt = GetTime()
        self._bobber, self._bobberGuid = nil, nil
        self._restAnim, self._restSince = nil, nil
        self._landChecked = nil
        -- The pool this cast was aimed at (nil = open water), for the landing
        -- check. The aim itself is released so the next cast re-picks.
        self._castPool = self._aim and self._aim.pool or nil
        self._aim = nil
    end
    return ok
end

-- === POOLS IN CAST RANGE ================================================
--
-- Owner 2026-11-23: target schools of fish, CAST RANGE ONLY -- no walking to a
-- pool. So a pool is used only when it is already inside the throw band from
-- where the character stands; otherwise we cast where we face, exactly as
-- before.
--
-- IDENTITY. GameObject sub-type 25 (FishingHole) is the pool and 17 is the
-- bobber -- both measured on RETAIL (aa/systems/fishing.lua, 2026-09-14).
-- GameObjectType READS on this client (a mining node and a quest crate both
-- read 3, [CBAPI-14] / [CBAPI-30.8]) but no pool has been read here yet, so 25
-- is UNVERIFIED on Forever. A nil read is "unknown" and is NOT treated as a
-- pool: there is no id/name fallback, because aa/data/classic_beta/fishing_pools
-- is Wowhead/TrinityCore-derived and classic data must come from the game files.
-- Every pool claimed logs which test answered, so a live run confirms type 25.
--
-- THE BAND. Retail measured that standing 8..18 yd from a pool lands a ~13 yd
-- throw inside it, and refuses beyond 19 (SWARM.CAST_RANGE_GATE). Those are
-- retail's numbers; the classic throw distance is logged on every pool cast
-- ("landing: throw ...") so the band can be re-measured here.
local POOL = {
    TYPE_POOL     = 25,
    TYPE_BOBBER   = 17,
    RANGE_MIN     = 8,      -- yd, 2D, player to pool centre
    RANGE_MAX     = 19,     -- yd -- retail's CAST_RANGE_GATE
    RANGE_IDEAL   = 13,     -- yd -- retail's throw; nearest-to-this wins
    TOLERANCE     = 5.0,    -- yd bobber-to-centre that counts as in (owner, retail 2026-09-14)
    RADIUS_MIN    = 0.5,    -- a bounding radius outside this band is a bad read
    RADIUS_MAX    = 15.0,
    FACE_EPS      = math.rad(10),  -- Steering's own deadzone is 8 deg with no dist
    FACE_TIMEOUT  = 2.0,    -- s: cast on the facing we have rather than hang
    LAND_SETTLE   = 1.0,    -- s after the cast before the bobber position is trusted
    MISS_CAP      = 3,      -- off-pool landings in a row before the pool is ignored
    IGNORE_TTL    = 300,    -- s: we do not move, so a pool we keep missing stays missed
    LOS_FLAGS     = 0x111,  -- the only TraceLine flags safe live on classic
    EYE_YD        = 1.7,
    POOL_AIM_Z    = 2.0,    -- yd above the pool: lenient, the throw is an arc
}
FishingClassic.POOL = POOL

local function native(name)
    local f = AA.Native and AA.Native[name]
    if type(f) ~= "function" then f = Host[name] end
    return type(f) == "function" and f or nil
end

-- nil = unreadable (unknown), a number = what the object says it is.
local function goType(ptr)
    local ot_fn, gt_fn = native("ObjectType") or native("GetObjectType"), native("GameObjectType")
    if not (ot_fn and gt_fn) then return nil end
    local ot, gt
    if not pcall(function() ot = ot_fn(ptr) end) then return nil end
    ot = tonumber(AA.UnwrapNum and AA.UnwrapNum(ot) or ot)
    if ot ~= 8 then return nil end   -- GameObjectType is junk on anything else
    if not pcall(function() gt = gt_fn(ptr) end) then return nil end
    return tonumber(AA.UnwrapNum and AA.UnwrapNum(gt) or gt)
end

local function objPos(ptr)
    local x, y, z
    pcall(function() x, y, z = Host.ObjectPosition(ptr) end)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if x and y then return x, y, z end
    return nil
end

local function playerPos()
    local x, y, z
    pcall(function() x, y, z = AA.ObjectManager:GetPlayerPosition() end)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if x and y then return x, y, z end
    return nil
end

local function playerFacing()
    local f
    pcall(function() f = Host.ObjectFacing(Host.Object("player")) end)
    return tonumber(AA.UnwrapNum and AA.UnwrapNum(f) or f)
end

-- Is this object a pool? -> true / false, plus how we know (for the log).
-- Pure function of its inputs so tools/test_fishing_classic_pools.lua can pin it.
function FishingClassic._classify(id, gt, name)
    if id == BOBBER_ID or gt == POOL.TYPE_BOBBER then return false, "bobber" end
    if gt == POOL.TYPE_POOL then return true, "type25" end
    if gt ~= nil then return false, "type" .. tostring(gt) end
    -- Type UNKNOWN: not a pool. No id/name fallback -- the aa/data fishing_pools tables are
    -- Wowhead/TrinityCore-derived, and classic data must come from the game files (owner rule).
    return false, "unknown"
end

-- Line of sight eye -> just above the pool. true clear | false blocked | nil
-- unknown. Only a DEFINITE block rejects a pool (same reading as grind_mode).
local function sightClear(px, py, pz, x, y, z)
    local tl = native("TraceLine")
    if not (tl and pz and z) then return nil end
    local ok, hit = pcall(tl, px, py, pz + POOL.EYE_YD, x, y, z + POOL.POOL_AIM_Z, POOL.LOS_FLAGS)
    if not ok or hit == nil then return nil end
    if type(hit) == "boolean" then return not hit end
    if type(hit) == "number" then return false end
    return nil
end

function FishingClassic:_poolIgnored(guid, now)
    local t = self._poolIgnore and self._poolIgnore[guid]
    if not t then return false end
    if now >= t then self._poolIgnore[guid] = nil; return false end
    return true
end

-- The best pool in the throw band, or nil. { ptr, guid, x, y, z, dist, name, via }
function FishingClassic:_pickPool(now)
    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if type(list) ~= "table" then return nil end
    local px, py, pz = playerPos()
    if not px then return nil end
    local best, bestScore
    for i = 1, #list do
        local e = list[i]
        pcall(function()
            local d3 = tonumber(e.distance)
            if d3 and d3 > POOL.RANGE_MAX + 10 then return end   -- cheap pre-filter
            local id = tonumber(e.id)
            if id == BOBBER_ID then return end
            local p = ptrOf(e)
            if not p then return end
            local name
            pcall(function() name = Host.ObjectName(p) end)
            local isPool, via = FishingClassic._classify(id, goType(p), name)
            if not isPool then return end
            local g = guidOf(p)
            if not g or self:_poolIgnored(g, now) then return end
            local x, y, z = objPos(p)
            if not x then return end
            local d = ((x - px) ^ 2 + (y - py) ^ 2) ^ 0.5
            if d < POOL.RANGE_MIN or d > POOL.RANGE_MAX then return end
            if sightClear(px, py, pz, x, y, z) == false then return end
            local score = math.abs(d - POOL.RANGE_IDEAL)
            if not bestScore or score < bestScore then
                bestScore = score
                best = { ptr = p, guid = g, x = x, y = y, z = z, dist = d,
                         name = type(name) == "string" and name or "?", via = via, id = id }
            end
        end)
    end
    return best
end

-- Before a cast: are we ready to throw? Returns true to cast now (aimed at a
-- pool, or no pool to aim at), false to hold this tick while the body turns.
-- Never blocks for longer than FACE_TIMEOUT.
function FishingClassic:_aimReady(now)
    self._castPool = nil   -- the previous cast is over; its landing was judged
    if not cfg("prefer_pools", true) then self._aim = nil; return true end
    local a = self._aim
    if not a then
        local pool = self:_pickPool(now)
        if not pool then return true end
        a = { pool = pool, since = now }
        self._aim = a
        if pool.guid ~= self._lastPoolLogged then
            self._lastPoolLogged = pool.guid
            log("Info", "school of fish in range: %s (id %s, via %s) %.1fyd -- aiming at it",
                pool.name, tostring(pool.id), pool.via, pool.dist)
        end
    end
    -- Live position: a despawned pool is dropped and we cast where we face.
    local x, y = objPos(a.pool.ptr)
    if not x then self._aim = nil; return true end
    a.pool.x, a.pool.y = x, y
    -- An aim left idle (a lure application held the tick) restarts its clock,
    -- so the timeout only ever counts ticks spent actually turning.
    if a.last and now - a.last > 0.5 then a.since = now end
    a.last = now
    if now - a.since > POOL.FACE_TIMEOUT then return true end
    local S = AA.Steering
    if not (S and S.FaceAngle) then return true end
    local px, py = playerPos()
    if not px then return true end
    local goal = math.atan2(y - py, x - px) % (2 * math.pi)
    local cur = playerFacing()
    if cur then
        local delta = (goal - cur) % (2 * math.pi)
        if delta > math.pi then delta = delta - 2 * math.pi end
        if math.abs(delta) <= POOL.FACE_EPS then return true end
    end
    -- One rate-limited step (Steering carries the rest on its own tick).
    -- No `dist`: that keeps Steering's tight 8 deg deadzone.
    local okF, turned = pcall(S.FaceAngle, S, goal)
    if not okF or turned == false then return true end   -- no facing path: cast anyway
    return false
end

-- Stop the fishing channel through the protected table or the unlocker
-- wrapper -- never a bare SpellStopCasting (ADDON_ACTION_FORBIDDEN).
local function stopCast()
    local done = false
    pcall(function()
        local P = AA.Engine and AA.Engine.protected
        if P and type(P.SpellStopCasting) == "function" then P.SpellStopCasting(); done = true end
    end)
    if not done then
        pcall(function()
            if type(Host.Unlock) == "function" and type(Host.SpellStopCasting) == "function" then
                Host.Unlock(Host.SpellStopCasting); done = true
            end
        end)
    end
    return done
end

-- Once per pool cast, after the bobber has settled: did it land in the pool?
-- Returns true when the cast was reeled in (caller recasts).
function FishingClassic:_checkLanding(now)
    if self._landChecked or not (self._castPool and self._bobber) then return false end
    if now - (self._castAt or now) < POOL.LAND_SETTLE then return false end
    self._landChecked = true
    local pool = self._castPool
    local bx, by = objPos(self._bobber)
    if not bx then return false end                    -- unknown: fish it out
    local cx, cy = objPos(pool.ptr)
    if not cx then return false end                    -- pool gone: fish it out anyway
    local tol = POOL.TOLERANCE
    pcall(function()
        local r = native("ObjectBoundingRadius")
        r = r and tonumber(r(pool.ptr))
        if r and r >= POOL.RADIUS_MIN and r <= POOL.RADIUS_MAX and r > tol then tol = r end
    end)
    local d = ((bx - cx) ^ 2 + (by - cy) ^ 2) ^ 0.5
    local px, py = playerPos()
    if px then
        log("Debug", "landing: throw %.1fyd, stand %.1fyd from pool, bobber %.1fyd from centre (in <= %.1f)",
            ((bx - px) ^ 2 + (by - py) ^ 2) ^ 0.5, ((cx - px) ^ 2 + (cy - py) ^ 2) ^ 0.5, d, tol)
    end
    self._poolMisses = self._poolMisses or {}
    if d <= tol then self._poolMisses[pool.guid] = nil; return false end
    local n = (self._poolMisses[pool.guid] or 0) + 1
    self._poolMisses[pool.guid] = n
    self._stats.offPool = (self._stats.offPool or 0) + 1
    if n >= POOL.MISS_CAP then
        self._poolMisses[pool.guid] = nil
        self._poolIgnore = self._poolIgnore or {}
        self._poolIgnore[pool.guid] = now + POOL.IGNORE_TTL
        log("Info", "%s: %d casts in a row landed outside it (%.1fyd from centre) -- "
            .. "ignoring it for %ds and fishing where we face", pool.name, n, d, POOL.IGNORE_TTL)
        -- This cast is open water now; let it fish rather than waste it.
        self._castPool = nil
        return false
    end
    stopCast()
    return true
end

-- === CLAMS: YIELD TO BAGKEEPER ==========================================
--
-- Owner 2026-11-25: "when users get big-mouth clams in their bags we need to
-- open them". aa/systems/bag_keeper.lua already opens them, but only when the
-- player is NOT channelling -- and this machine recasts 0.8-1.6 s after every
-- loot while BagKeeper scans every 2 s, so it never got a turn and clams piled
-- up all session. True = hold the recast this tick. A BagKeeper that errors, is
-- absent, or does not finish within BAG_YIELD_MAX never blocks fishing; after a
-- hold runs out it is not repeated for BAG_YIELD_COOLDOWN.
function FishingClassic:_yieldToBagKeeper(now)
    local K = AA.BagKeeper
    if not (K and K.WantsOpen) or now < (self._bagYieldUntil or 0) then
        self._bagYieldSince = nil
        return false
    end
    local ok, wants = pcall(K.WantsOpen, K)
    if not (ok and wants == true) then
        self._bagYieldSince = nil
        return false
    end
    if not self._bagYieldSince then
        self._bagYieldSince = now
        log("Debug", "holding the cast so a container in the bags can be opened")
    end
    if now - self._bagYieldSince < BAG_YIELD_MAX then return true end
    self._bagYieldSince = nil
    self._bagYieldUntil = now + BAG_YIELD_COOLDOWN
    log("Info", "a container in the bags did not open within %ds, fishing on "
        .. "(will wait for it again in %ds)", BAG_YIELD_MAX, BAG_YIELD_COOLDOWN)
    return false
end

-- === PUBLIC API =========================================================
--
-- Deliberately the same shape as AA.Fishing so the script, the task manager and
-- the settings readout can call either without knowing which is loaded.
function FishingClassic:Start()
    if self._state ~= "IDLE" then return true end

    -- THE RESOLVED RANK, and a refusal only when NOTHING resolved.
    --
    -- This used to be `IsSpellKnown(7620)`, which answers false for anyone past
    -- Apprentice -- so a Journeyman fisherman could not start at all.
    --
    -- And it logged at Error EVERY TIME. aa/scripts/fishing/script.lua:87 calls
    -- Start() from its own tick, so the owner's log took 30 identical Error
    -- lines in two seconds. A condition the operator cannot fix by waiting is
    -- worth saying ONCE; repeating it buries everything else in the log, which
    -- is how a real error goes unnoticed. The latch clears on Stop, so a genuine
    -- retry after fixing the problem still reports.
    local spellName, spellId = fishingSpell()
    if not (spellName or spellId) then
        if not self._warnedNoSpell then
            self._warnedNoSpell = true
            log("Error", "cannot resolve the Fishing spell -- none of the four "
                .. "ranks reads as known and the client names none of them. "
                .. "Is Fishing trained on this character?")
        end
        return false
    end
    self._warnedNoSpell = nil
    self._state = "CASTING"
    self._nextCastAt = 0
    log("Info", "stand-still fishing started")
    return true
end

function FishingClassic:Stop(reason)
    -- BEFORE the early return. A refused Start leaves the state IDLE, so a Stop
    -- would otherwise never reach the latch and Start's warning would stay
    -- suppressed for the rest of the session -- including after the operator
    -- trains Fishing and deliberately restarts. See the note in Start.
    self._warnedNoSpell = nil
    if self._state == "IDLE" then return end
    self._state = "IDLE"
    self._bobber, self._bobberGuid = nil, nil
    self._aim, self._castPool, self._lastPoolLogged = nil, nil, nil
    log("Info", "stopped (%s)", tostring(reason or "asked"))
end

function FishingClassic:IsActive() return self._state ~= "IDLE" end
function FishingClassic:GetState() return self._state end
function FishingClassic:GetStats() return self._stats end
-- True while the current (or about-to-be-thrown) cast is aimed at a school of
-- fish that still exists. Open-water casting reads false.
function FishingClassic:IsPoolFishing()
    if self._state == "IDLE" then return false end
    local pool = self._castPool or (self._aim and self._aim.pool)
    if not pool then return false end
    return objPos(pool.ptr) ~= nil
end
function FishingClassic:WantsToBeInWater() return false end

-- === TICK ===============================================================
function FishingClassic:update()
    if self._state == "IDLE" then return end
    local now = GetTime()

    -- Same stand-down as retail fishing (fishing.lua, owner 2026-09-21): a cast
    -- landing between Auto Destroy's pickup and its delete takes the cursor with
    -- it. Held here rather than inside `_cast` so the state machine reports what
    -- it is really doing. Parity kept deliberately even though the report came
    -- from retail -- one behaviour, two clients.
    if AA.Destroying and AA.Destroying.HasWork and AA.Destroying:HasWork() then
        self._state = "CASTING"
        self._nextCastAt = now + RECAST_MIN
        return
    end

    if self._state == "CASTING" then
        -- Never cast over a loot window; that is what loses the catch.
        local pending = 0
        pcall(function() pending = GetNumLootItems() or 0 end)
        if pending > 0 then
            self._state = "LOOTING"
            self._lootAt = now
            return
        end
        if now < (self._nextCastAt or 0) then return end
        if self:_channelling() then
            self._state = "WAITING"
            return
        end
        -- Clams: let BagKeeper open them before the line goes back in.
        if self:_yieldToBagKeeper(now) then return end
        -- Tester suggestion 2026-11-09: re-apply the pole's lure when it has expired.
        -- Out of combat, between casts only; it holds the tick while applying.
        local L = AA.FishingLure
        if L and L.Tick then
            local okL, held = pcall(function() return L:Tick(now) end)
            if okL and held then return end
        end
        -- A school of fish in the throw band: turn to it first (a few ticks at
        -- most, capped by POOL.FACE_TIMEOUT). No pool = cast where we face.
        if not self:_aimReady(now) then return end
        if self:_cast() then self._state = "WAITING" end
        return
    end

    if self._state == "WAITING" then
        -- The channel ending without a catch is a miss -- the cast simply ran
        -- out. Recast rather than sitting on a dead bobber.
        if not self:_channelling() then
            if self._castAt and now - self._castAt > BITE_GRACE then
                local pending = 0
                pcall(function() pending = GetNumLootItems() or 0 end)
                if pending > 0 then
                    self._state = "LOOTING"
                    self._lootAt = now
                    return
                end
                self._stats.missed = (self._stats.missed or 0) + 1
                self._state = "CASTING"
                self._nextCastAt = now + RECAST_MIN
            end
            return
        end

        if now - (self._castAt or now) < BITE_GRACE then return end

        if not self._bobber then
            local p, g = self:_findOurBobber()
            if p then
                self._bobber, self._bobberGuid = p, g
                self._restAnim, self._restSince = nil, nil
            end
        end

        -- Aimed at a pool and the bobber landed outside it: reel in, recast.
        if self:_checkLanding(now) then
            self._bobber, self._bobberGuid = nil, nil
            self._state = "CASTING"
            self._nextCastAt = now + RECAST_MIN
                + math.random() * (RECAST_MAX - RECAST_MIN)
            return
        end

        if self._castAt and now - self._castAt > MAX_CAST_LIFE then
            self._stats.missed = (self._stats.missed or 0) + 1
            self._state = "CASTING"
            self._nextCastAt = now + RECAST_MIN
            return
        end

        if self._bobber and self:_isBite(self._bobber) then
            pcall(function() Host.Unlock(Host.ObjectInteract, self._bobber) end)
            self._stats.catches = (self._stats.catches or 0) + 1
            self._bobber, self._bobberGuid = nil, nil
            self._state = "LOOTING"
            self._lootAt = now
        end
        return
    end

    if self._state == "LOOTING" then
        -- Give the window a moment to populate before reading it: a read at
        -- zero returns 0 items and would look exactly like "nothing to loot".
        if now - (self._lootAt or now) < LOOT_SETTLE then return end
        -- Retried every tick, not once: a slot can refuse briefly while the
        -- server catches up, and one attempt would abandon a real catch.
        if self:_lootEverything() then
            self._state = "CASTING"
            self._nextCastAt = now + RECAST_MIN
                + math.random() * (RECAST_MAX - RECAST_MIN)
        elseif now - (self._lootAt or now) > LOOT_RETRY_FOR then
            -- WE DO NOT RECAST OVER LOOT WE COULD NOT TAKE.
            --
            -- Owner, twice: "before we re-cast we have to loot the items from
            -- the loot window" / "before we re-cast we need to ensure that the
            -- loot is taken". Casting again with the window still full throws
            -- the catch away, and doing that once a minute for an unattended
            -- hour is a lot of lost fish.
            --
            -- Items that will not move after this long means the bags are
            -- full, so fishing STOPS and says why. Stopping is the honest
            -- outcome: continuing would look like it was working while
            -- catching nothing.
            local free = 0
            pcall(function()
                for bag = 0, 4 do
                    free = free + (C_Container.GetContainerNumFreeSlots(bag) or 0)
                end
            end)
            local n = 0
            pcall(function() n = GetNumLootItems() or 0 end)
            log("Error", "could not take %d loot item(s) after %.0fs (%d free bag "
                .. "slot(s)) -- stopping rather than casting over it.",
                n, LOOT_RETRY_FOR, free)
            pcall(function() CloseLoot() end)
            self:Stop("loot could not be taken")
        end
        return
    end
end

-- Only run while the fishing SCRIPT is the active one, exactly as the retail
-- module gates itself -- otherwise enabling the bot for anything else would
-- start casting a fishing rod.
local FISHING_SLUG = "fishing/"
function FishingClassic:_isActiveScript()
    local SM = AA.ScriptManager
    if not (SM and SM.GetActive) then return false end
    local ok, act = pcall(function() return SM:GetActive() end)
    return ok and act ~= nil and act.slug == FISHING_SLUG
end

local watcher = CreateFrame("Frame")
watcher:SetScript("OnUpdate", function()
    -- The mirror of the stand-down in aa/systems/fishing.lua: this one runs
    -- ONLY on classic, that one only on retail, so exactly one state machine
    -- is ever live.
    if not AA.IsClassicFlavour or not AA.IsClassicFlavour() then return end

    local shouldRun = AA.running == true
        and not AA.paused
        and FishingClassic:_isActiveScript()

    if shouldRun and not FishingClassic:IsActive() then
        FishingClassic:Start()
    elseif not shouldRun and FishingClassic:IsActive() then
        FishingClassic:Stop("script no longer active")
    end

    if FishingClassic:IsActive() then
        pcall(function() FishingClassic:update() end)
    end
end)

-- === THE ALIAS ==========================================================
--
-- aa/scripts/fishing/script.lua calls AA.Fishing:Start()/Stop(), and the panel
-- reads AA.Fishing:IsActive(). Pointing AA.Fishing at this module on classic
-- means the script and panel need no flavour knowledge at all -- they keep
-- calling one name and get whichever implementation belongs to this client.
if AA.IsClassicFlavour and AA.IsClassicFlavour() then
    AA.Fishing = FishingClassic
    if AA.Log then
        AA.Log:Debug("FishingC", "classic stand-still fishing is active "
            .. "(retail pool/swarm logic stood down)")
    end
end

AA.FishingClassic = FishingClassic
return FishingClassic
