-- adapters/daemonic/payload.lua -- Daemonic adapter for AutoAzeroth V2 (DEV, plaintext).
--
-- FIRST-PASS PORT. Daemonic hands its API over as the `dmc` handle; the engine
-- (and the engine's vendored lock_n.lua) are written against NilName's native names.
-- So this builds a NilName-NAMED native layer (N) implemented over dmc, presents
-- the engine a Host proxy in front of it, and reports itself as engineUnlocker
-- "noname" so the existing aa/ported/lock/n.lua runs UNCHANGED. Nothing under
-- aa/ is touched; NilName never loads this file.
--
-- Facts below were MEASURED on a live Daemonic + WoW Forever client 2026-11-17
-- (memory: daemonic-forever-probe-2026-11-17), not taken from the docs:
--   * handles are GUID strings; ObjectType is the retail wire enum (5 unit,
--     6 player, 7 local player, 8 gameobject) which matches NilName's 0-13
--   * TraceLine -> hit,x,y,z with hit==1 BLOCKED; NilName returns false on clear
--   * SetPitch(n) sets CHARACTER pitch; FileExists/IsGuid return 1/0
--   * InetGetRequest(id) -> body,status (body first), polled; URLs are bare-host
--   * paths are relative to the exe directory
local dmc, ROOT = ...

local REALG = getfenv(0)
local band = bit and bit.band

local N = {}       -- NilName-named natives, implemented over dmc
local LD = { native = {}, flavour = "classic_beta", layout = "per-flavour" }

-- __AA_BUNDLE is a LOCAL that tools/bundle_loader.py declares just ABOVE this
-- payload in the shipped one-file loader: { hash, preload }, where preload is a
-- table of repo-relative key -> compiled function(...) chunk for every pre-auth
-- module AND the two adapter siblings (json.lua, aes.lua). Run unbuilt as the
-- dev on-disk adapter it is a plain nil global, and LD.preload stays nil so
-- every lookup falls through to dmc.ReadFile. A shipped loader has NOTHING
-- readable on disk, so the preload table is the only source before delivery.
do
    local B = __AA_BUNDLE
    if type(B) == "table" then
        LD.hash = B.hash
        LD.preload = B.preload
    end
end

local function log(msg)
    pcall(print, "|cffFFD100[AA daemonic]|r " .. tostring(msg))
end

local function truthy(v) return v == 1 or v == true end

-- === handles ============================================================
-- NilName object handles are NUMBERS (pointers); the engine relies on that
-- (`type(ptr) == "number"` gates in object_manager, threat, lists, danger, taint,
-- framework, tracker-simple...). Daemonic objects are GUID STRINGS. So the shim
-- hands the engine stable numeric handles and translates number <-> GUID at the
-- boundary of every N.* native: one handle per GUID for as long as it is mapped, so
-- handles compare and key tables exactly as NilName pointers do. Handles start at
-- 2^36 so they cannot be mistaken for coordinates, ids or indexes in Unlock args.
-- Tokens ("player", "target") still pass straight through to dmc, which takes them.
local HANDLE_BASE = 0x1000000000
local HANDLE_CAP = 50000       -- mapped GUIDs before enumerate() prunes to the live set
local nextHandle = HANDLE_BASE
local G2H, H2G, nHandles = {}, {}, 0

local function isGuidStr(v)
    return type(v) == "string" and v:find("^%a+%-%d+%-") ~= nil
end

local function intern(g)
    if not isGuidStr(g) then return nil end
    local h = G2H[g]
    if h then return h end
    nextHandle = nextHandle + 1
    G2H[g], H2G[nextHandle], nHandles = nextHandle, g, nHandles + 1
    return nextHandle
end
-- NilName answers false (not nil) for "no such object" on the handle-returning reads.
local function handleOrFalse(g) return intern(g) or false end

-- handle -> GUID, or a GUID string as given; nil for anything else (incl. stale handles)
local function asGuid(v)
    if type(v) == "number" then return H2G[v] end
    if isGuidStr(v) then return v end
    return nil
end
-- handle | GUID | token -> what dmc takes; nil for a number that is not a live handle
local function resolve(v)
    if type(v) == "number" then return H2G[v] end
    if type(v) == "string" then return v end
    return nil
end
local function isStaleHandle(v)
    return type(v) == "number" and v >= HANDLE_BASE and H2G[v] == nil
end

local function prune(keepHandles)
    local g2h, h2g, n = {}, {}, 0
    for i = 1, #keepHandles do
        local h = keepHandles[i]
        local g = H2G[h]
        if g then g2h[g], h2g[h], n = h, g, n + 1 end
    end
    G2H, H2G, nHandles = g2h, h2g, n
end

-- a read: handle in, dmc's answer out, nil for a handle that is not live
local function reader(fn)
    if type(fn) ~= "function" then return nil end
    return function(h, ...)
        local g = resolve(h)
        if g == nil then return nil end
        return fn(g, ...)
    end
end
-- a read whose answer is another object's GUID
local function handleReader(fn)
    if type(fn) ~= "function" then return nil end
    return function(h, ...)
        local g = resolve(h)
        if g == nil then return false end
        return handleOrFalse(fn(g, ...))
    end
end
-- a write that also takes nil (clear)
local function setter(fn)
    if type(fn) ~= "function" then return nil end
    return function(h, ...)
        if h == nil then return fn(nil, ...) end
        local g = resolve(h)
        if g == nil then return nil end
        return fn(g, ...)
    end
end

local function restoreNpc(prev, ...)
    dmc.SetNPC(prev)
    return ...
end

-- === protected calls ====================================================
-- Unlock(fnOrName, ...) -> dmc.SecureCode(fnRef, ...). Callable as Host:Unlock(...) too.
-- Protected casts take a unit argument (CastSpellByName(spell, unit),
-- UseItemByName(name, unit), PetAttack(unit), FocusUnit(unit)) and the engine hands
-- them a handle. The first handle argument is lent to the "npc" token for the call
-- and "npc" is passed in its place.
local function resolveFn(f)
    if type(f) == "string" then return REALG[f] end
    return f
end
-- The shim's OWN natives (ObjectInteract, TargetUnit, SetFocus...) already translate a
-- handle to its GUID. Lending the handle to the npc token as well hands them the token
-- "npc", which dmc.Interact accepts (returns 1) but does not open the dialogue for --
-- MEASURED 2026-11-19: Interact(guid) opens gossip, Unlock(ObjectInteract, handle) via
-- the npc token did not, so questing never talked to anyone. Only Blizzard functions,
-- which take tokens, need the lend. `UNWRAPPED` maps the Host proxy's wrapper closures
-- back to the native they wrap.
local UNWRAPPED = setmetatable({}, { __mode = "k" })
-- Shim functions that already SecureCode the real Blizzard native themselves
-- (N.RunMacroText, N.CastSpellByName, N.CastSpellByID). ~20 engine sites hand them
-- to Unlock (Host.Unlock(Host.CastSpellByID, ...)), which wrapped them in a SECOND
-- SecureCode -- a nested shape never measured (taint audit 2026-11-30). They are
-- called directly instead, so the real native is secured exactly once.
local SELF_SECURING = {}
local NATIVE_FNS
local function isShimNative(fn)
    if not NATIVE_FNS then
        NATIVE_FNS = {}
        for _, v in pairs(N) do
            if type(v) == "function" then NATIVE_FNS[v] = true end
        end
    end
    return NATIVE_FNS[UNWRAPPED[fn] or fn] == true
end
N.Unlock = function(f, ...)
    local fn = resolveFn(f)
    -- UNLOCK THE NATIVE, NEVER THE HOST WRAPPER. ~95 engine sites pass Host.<name>
    -- (Host.Unlock(Host.ClearTarget), ...), and Host.<name> is wrap()'s closure. On
    -- NilName the same shape ran the closure's inner call tainted and the client
    -- refused it (walk key, #82 #83, fixed there in dc0812297; the loader-update
    -- Reload() popup 2026-11-28). Map it back here too, rather than trust that
    -- SecureCode untaints a closure's inner call (never measured).
    fn = UNWRAPPED[fn] or fn
    if type(fn) ~= "function" then return nil end
    if SELF_SECURING[fn] then return fn(...) end
    if isShimNative(fn) then return dmc.SecureCode(fn, ...) end
    local n = select("#", ...)
    for i = 1, n do
        local g = asGuid((select(i, ...)))
        if g then
            local args = { ... }
            args[i] = "npc"
            local prev = dmc.GetNPC()
            dmc.SetNPC(g)
            return restoreNpc(prev, dmc.SecureCode(fn, unpack(args, 1, n)))
        end
    end
    return dmc.SecureCode(fn, ...)
end
N.UnlockObject = N.Unlock

-- lock/n.lua calls RunMacroText(text, 'LeftButton') BARE (protected.RunMacroText). Under
-- NilName's environment that is allowed; on Daemonic it is the real protected Blizzard
-- function called from addon code and ForceTaint_Strong refuses it
-- (ADDON_ACTION_FORBIDDEN 'RunMacroText()', seen 2026-11-19 from exploration _emote
-- /sit). Route it through SecureCode like every other protected call.
N.RunMacroText = function(text, ...)
    local fn = REALG.RunMacroText or (type(REALG.C_Macro) == "table" and REALG.C_Macro.RunMacroText)
    if type(fn) ~= "function" then return nil end
    return N.Unlock(fn, text, ...)
end
SELF_SECURING[N.RunMacroText] = true

-- === objects (numeric handles) ===========================================
N.Object = function(token)
    if token == nil then return nil end
    if type(token) == "number" then return H2G[token] and token or nil end
    if type(token) ~= "string" then return nil end
    if isGuidStr(token) then return intern(token) end
    local ok, g = pcall(UnitGUID, token)
    if ok and g then return intern(g) end
    return nil
end
-- ObjectGUID answers the GUID string (NilName does too); tokens are looked up.
N.ObjectGUID = function(h)
    if type(h) == "number" then return H2G[h] end
    if isGuidStr(h) then return h end
    if type(h) == "string" then
        local ok, g = pcall(UnitGUID, h)
        if ok then return g end
    end
    return nil
end
N.ObjectExists = function(h)
    local g = resolve(h)
    return g ~= nil and truthy(dmc.ObjectExists(g))
end
N.ObjectName = reader(dmc.ObjectName)
N.ObjectID = reader(dmc.ObjectID)
N.ObjectId = N.ObjectID
N.ObjectType = reader(dmc.ObjectType)
N.GetObjectType = N.ObjectType
N.GameObjectType = reader(dmc.GameObjectType)
N.ObjectPosition = reader(dmc.GetUnitPosition)
N.ObjectRawPosition = reader(dmc.GetUnitRawPosition or dmc.GetUnitPosition)
N.ObjectFacing = function(h)
    local g = resolve(h)
    if g == nil then return nil end
    return (dmc.UnitFacing(g))
end
N.ObjectRotation = N.ObjectFacing
-- NilName ObjectMover(unit) -> the transport's handle while carried by one, 0 on the ground.
-- dmc.ObjectMover, measured 2026-12-01 on Undercity's south lift: aboard it answers the
-- transport's GUID ("Transport-15-0000000000000000"; its position is the lift's centre, its
-- ObjectID 20652, its UnitFacing the lift's rotation -- raw facing + that = world facing); on
-- solid ground it answers nil. Unmapped, the transport code's facing bias read 0 aboard, and
-- SetPlayerFacing on a lift is relative to the car: the bot spun at the top and rode back down.
N.ObjectMover = function(h)
    if type(dmc.ObjectMover) ~= "function" then return nil end
    local g = resolve(h or "player")
    if g == nil then return nil end
    local ok, m = pcall(dmc.ObjectMover, g)
    if not ok then return nil end
    if m == nil or m == false or m == 0 or m == "" then return 0 end
    return intern(m)
end
N.UnitFacing = N.ObjectFacing
N.ObjectHeight = reader(dmc.UnitHeight)
N.ObjectBoundingRadius = reader(dmc.UnitBoundingRadius)
N.GetUnitBoundingRadius = N.ObjectBoundingRadius
N.CombatReach = reader(dmc.UnitCombatReach)
N.ObjectFlags = reader(dmc.UnitFlags)
N.UnitFlags1 = N.ObjectFlags
N.UnitFlags2 = reader(dmc.UnitFlags2)
N.UnitFlags3 = reader(dmc.UnitFlags3)
N.DynamicFlags = reader(dmc.UnitDynamicFlags)
N.ObjectCreator = handleReader(dmc.UnitCreatedBy)
N.UnitSummoner = handleReader(dmc.UnitSummonedBy)
N.NPCFlags = reader(dmc.UnitNpcFlags)
-- NilName's ObjectUnitId(handle) answers the unit TOKEN an object currently holds;
-- Daemonic has no such native, so find it by GUID against the tokens in play.
local TOKENS = { "player", "target", "focus", "mouseover", "pet", "softenemy", "softfriend" }
for i = 1, 4 do TOKENS[#TOKENS + 1] = "party" .. i; TOKENS[#TOKENS + 1] = "partypet" .. i end
for i = 1, 40 do TOKENS[#TOKENS + 1] = "raid" .. i; TOKENS[#TOKENS + 1] = "nameplate" .. i end
for i = 1, 5 do TOKENS[#TOKENS + 1] = "boss" .. i; TOKENS[#TOKENS + 1] = "arena" .. i end
N.ObjectUnitId = function(h)
    local want = asGuid(h)
    if not want then return nil end
    for i = 1, #TOKENS do
        local t = TOKENS[i]
        local ok, g = pcall(UnitGUID, t)
        if ok and g == want then return t end
    end
    return nil
end
N.ObjectLootable = function(h)
    local g = resolve(h)
    return g ~= nil and truthy(dmc.UnitIsLootable(g))
end
N.ObjectSkinnable = function(h)
    local g = resolve(h)
    return g ~= nil and truthy(dmc.UnitIsSkinnable(g))
end
N.ObjectAnimationFlag = reader(dmc.UnitAnimationFlags)
N.UnitCreatureTypeId = reader(dmc.UnitCreatureTypeId)
-- ObjectField's cast-type enums CLASH (unlocker-apis.md [UNL-1.3]): NilName
-- 1 BYTE, 2 WORD, 3 DWORD, 4 float, 5 object id; Daemonic Byte=3, UShort=5,
-- UInt=7, Float=10, GUID=15. A raw 4 would read as a Short, a raw 3 as a Byte:
-- silent garbage. An unknown NilName type answers nil rather than guessing.
-- (Translation per the docs; the descriptor reads themselves are unprobed, since
-- a bad offset can crash the client.)
local OBJECTFIELD_CAST = { [1] = 3, [2] = 5, [3] = 7, [4] = 10, [5] = 15 }
N.ObjectField = function(h, offset, castType)
    local t = OBJECTFIELD_CAST[castType]
    local g = resolve(h)
    if not t or g == nil then return nil end
    return dmc.ObjectField(g, offset, t)
end
N.ObjectInteract = setter(dmc.Interact)
N.Interact = N.ObjectInteract
N.InteractUnit = N.ObjectInteract
N.UnitTarget = handleReader(dmc.UnitTarget)
N.CastTarget = handleReader(dmc.UnitCastingTarget)
N.UnitMovementFlag = reader(dmc.GetUnitMovementFlags)
N.TargetUnit = setter(dmc.SetTargetUnit)
N.SetFocus = setter(dmc.SetFocus)
N.GetFocus = function() return handleOrFalse(dmc.GetFocus()) end
N.SetMouseover = setter(dmc.SetMouseover)
N.GetMouseover = function() return handleOrFalse(dmc.GetMouseover()) end
N.SetNPCObject = setter(dmc.SetNPC)
N.ClearNPCObject = function() return dmc.SetNPC(nil) end
-- Anti-AFK resets the client's idle clock through Host.LastHardwareAction (NilName's
-- name). Unmapped, the Host fell through to the client's own global of that name,
-- not an unlocker reset, and a running bot flickered Away / no longer Away every few
-- seconds (owner, 2026-11-27, chat spam). Daemonic's own primitive is dmc.ResetAfk.
if type(dmc.ResetAfk) == "function" then
    N.LastHardwareAction = function() return dmc.ResetAfk() end
end

-- === Blizzard unit APIs over handles =====================================
-- MEASURED 2026-11-17 on Forever: UnitExists/UnitIsVisible/UnitName/UnitCanAttack/
-- UnitIsEnemy/UnitReaction(guid) all answer false/nil -- the client's unit APIs do
-- NOT take a GUID string. NilName's do take its object handle, and the engine
-- (objects.lua handlers.exists/hostile, grind_mode, lists) hands `unit.truePointer`
-- straight to them. So wrap each one: a handle (or GUID) argument is bound to the
-- `npc` token (dmc.SetNPC), the real API is called with "npc", and the previous npc
-- binding is put back. Tokens pass straight through, so the common path costs a type
-- check. A handle that is no longer mapped answers nil instead of reaching the client.
-- the unit token (if any) that currently names this GUID, so a pair API can keep one
-- argument as a token and spend the single npc slot on the other
local PAIR_TOKENS = { "player", "target", "pet", "focus", "mouseover" }
local function tokenFor(g)
    for i = 1, #PAIR_TOKENS do
        local t = PAIR_TOKENS[i]
        local ok, same = pcall(function() return UnitGUID(t) == g end)
        if ok and same == true then return t end
    end
    return nil
end

local function guidAware(real, pair)
    return function(a, b, ...)
        if isStaleHandle(a) then return nil end
        local ga = asGuid(a)
        local gb = pair and asGuid(b)
        if not ga and not gb then return real(a, b, ...) end
        local prev = dmc.GetNPC()
        if ga and gb then
            -- two handles need two tokens and only one npc slot exists. The same
            -- handle twice is one slot. Two different ones: whichever is the
            -- player/target/pet/focus keeps its real token and the other takes npc
            -- (UnitCanAttack(playerHandle, mobHandle) is the common case). Two
            -- unrelated objects are left as the client answers them (false/nil).
            if ga == gb then
                dmc.SetNPC(ga)
                return restoreNpc(prev, real("npc", "npc", ...))
            end
            local ta = tokenFor(ga)
            if ta then
                dmc.SetNPC(gb)
                return restoreNpc(prev, real(ta, "npc", ...))
            end
            local tb = tokenFor(gb)
            if tb then
                dmc.SetNPC(ga)
                return restoreNpc(prev, real("npc", tb, ...))
            end
            return real(a, b, ...)
        end
        if ga then
            dmc.SetNPC(ga)
            return restoreNpc(prev, real("npc", b, ...))
        end
        dmc.SetNPC(gb)
        return restoreNpc(prev, real(a, "npc", ...))
    end
end

local UNIT_API_SINGLE = {
    "UnitName", "UnitLevel", "UnitHealth", "UnitHealthMax", "UnitPower", "UnitPowerMax",
    "UnitClass", "UnitRace", "UnitExists", "UnitIsDead", "UnitIsDeadOrGhost", "UnitIsPlayer",
    "UnitAffectingCombat", "UnitIsVisible", "UnitIsGhost", "UnitCastingInfo", "UnitChannelInfo",
    "UnitInRaid", "UnitInParty", "UnitCreatureType", "UnitCreatureFamily", "GetUnitSpeed",
    "UnitIsOtherPlayersPet", "UnitIsCharmed", "UnitClassification", "UnitFactionGroup",
    "UnitGroupRolesAssigned", "UnitIsTapDenied", "UnitInVehicle", "UnitIsAFK", "UnitIsTrivial",
    "UnitPlayerControlled", "UnitIsPVP", "UnitSex", "UnitPowerType", "UnitSelectionColor",
    "UnitStagger", "UnitPhaseReason", "UnitIsConnected", "UnitIsMercenary",
    "UnitAttackSpeed", "UnitBuff", "UnitDebuff", "UnitAura",
    "UnitXP", "UnitXPMax", "UnitPVPName", "UnitHonor", "UnitIsPVPFreeForAll", "UnitInRange",
    "UnitFullName", "UnitNameUnmodified", "UnitHasLoot", "UnitIsLieutenant",
    "GetRaidTargetIndex", "CheckInteractDistance", "UnitTrialBankedLevels",
}
-- both arguments may be units
local UNIT_API_PAIR = {
    "UnitIsEnemy", "UnitIsFriend", "UnitCanAttack", "UnitIsUnit", "UnitReaction",
    "UnitThreatSituation", "UnitDetailedThreatSituation", "UnitGetIncomingHeals",
    "UnitCanCooperate", "UnitCanAssist",
}
for _, name in ipairs(UNIT_API_SINGLE) do
    local real = REALG[name]
    if type(real) == "function" then N[name] = guidAware(real, false) end
end
for _, name in ipairs(UNIT_API_PAIR) do
    local real = REALG[name]
    if type(real) == "function" then N[name] = guidAware(real, true) end
end

-- UnitGUID(handle): a handle IS a guid, so answer it directly (the client's
-- UnitGUID answers nil for one). Tokens go straight through.
do
    local real = REALG.UnitGUID
    if type(real) == "function" then
        N.UnitGUID = function(u, ...)
            if type(u) == "number" then return H2G[u] end
            if isGuidStr(u) then return u end
            return real(u, ...)
        end
    end
end

-- IsSpellInRange(spell, unit): the unit is the SECOND argument.
do
    local real = REALG.IsSpellInRange
    if type(real) == "function" then
        N.IsSpellInRange = function(spell, unit, ...)
            if isStaleHandle(unit) then return nil end
            local g = asGuid(unit)
            if not g then return real(spell, unit, ...) end
            local prev = dmc.GetNPC()
            dmc.SetNPC(g)
            return restoreNpc(prev, real(spell, "npc", ...))
        end
    end
end

-- Daemonic has no ObjectManager(type)/Objects(): enumerate by index (1-based).
local function enumerate(wantType)
    local out, n = {}, 0
    local count = dmc.GetObjectCount() or 0
    for i = 1, count do
        local g = dmc.GetObjectWithIndex(i)
        if g and (wantType == nil or dmc.ObjectType(g) == wantType) then
            local h = intern(g)
            if h then n = n + 1; out[n] = h end
        end
    end
    -- handles of objects that left the world would otherwise pile up for the whole session
    if nHandles > HANDLE_CAP then prune(out) end
    return out
end
N.ObjectManager = function(t) return enumerate(t) end
N.Objects = function() return enumerate(nil) end

-- === movement / geometry =================================================
-- NilName: false on clear, x,y,z on hit. Daemonic: hit,x,y,z with hit==1 blocked.
-- Flags are clamped to 0x111 here too: classic_beta crashed on any other bit
-- (CBAPI-39) and Host.TraceLine callers (eznav passes 0x100111) skip lock_n's clamp.
N.TraceLine = function(x1, y1, z1, x2, y2, z2, flags)
    if type(flags) == "number" and band then flags = band(flags, 0x111) end
    local hit, x, y, z = dmc.TraceLine(x1, y1, z1, x2, y2, z2, flags)
    if hit == 1 then return x, y, z end
    return false
end
-- NilName GetPitch(unit) -> radians. Daemonic UnitFacing answers facing only; pitch is
-- UnitPitch (UNL-3.3). Not yet probed on Forever: absent -> nil, never a wrong number.
N.GetPitch = function(h)
    if not dmc.UnitPitch then return nil end
    local g = resolve(h or "player")
    if g == nil then return nil end
    return dmc.UnitPitch(g)
end
N.GetPitchRaw = N.GetPitch
N.SetPitch = function(a, b) return dmc.SetPitch(b ~= nil and b or a) end
-- Every facing write in the bot passes through here. N._faceHook (set from the agent bridge, nil
-- normally) is called first with the arguments so a spinning character can be traced to the module
-- that wrote the heading; it never changes what is written. (Added 2026-11-19, "random spinning".)
N.SetPlayerFacing = function(...)
    local hook = N._faceHook
    if hook then pcall(hook, ...) end
    return dmc.FaceDirection(...)
end
N.SendMovementHeartbeat = dmc.SendMovementHeartbeat
N.ClickToMove = dmc.MoveTo
N.MoveTo = dmc.MoveTo
N.ClickPosition = dmc.ClickPosition
N.GetCameraPosition = dmc.GetCameraPosition
N.CameraPosition = dmc.GetCameraPosition
-- The engine's draw code (aa/vec/drawlib.lua, world_draw, mesh_draw) is written
-- against NilName's WorldToScreen: x,y as 0..1 FRACTIONS of the frame, and -1,-1
-- with a nil flag for a point behind the camera. dmc.WorldToScreen answers PIXELS
-- in WorldFrame units (measured 2026-11-17: the player's feet at x=697.5 on a
-- 1395-wide WorldFrame) plus a visible flag. Fed raw, every shape lands hundreds
-- of frame-widths off screen, which is "no draws at all".
N.WorldToScreen = function(x, y, z)
    local sx, sy, vis = dmc.WorldToScreen(x, y, z)
    if type(sx) ~= "number" or type(sy) ~= "number" or vis == false then
        return -1, -1, nil
    end
    local w, h = WorldFrame:GetSize()
    if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0 then
        return -1, -1, nil
    end
    -- third return: NilName says "on screen" with TRUE and "behind/off" with nil + -1,-1;
    -- WorldDraw.Project draws only when it reads exactly true.
    return sx / w, sy / h, true
end
-- Daemonic answers 0,0,0 when there is no corpse (measured alive on Forever);
-- NilName answers nil, which is what the "have I released yet" checks read.
N.GetCorpsePosition = function()
    -- Daemonic answers the body's position the moment the character dies; NilName only
    -- once the spirit is RELEASED (recovery.lua keys "have I released yet" on this).
    -- Answered early, recovery skipped RepopMe and ran at a corpse it was still inside
    -- (stuck on the death screen, 2026-11-19).
    local ok, ghost = pcall(UnitIsGhost, "player")
    if not ok or ghost ~= true then return nil end
    local x, y, z = dmc.GetCorpsePosition()
    if x == nil or (x == 0 and y == 0 and z == 0) then return nil end
    return x, y, z
end
-- NilName: GetKeyState(virtual-key NUMBER) -> flags, tested as band(state, 0x8000).
-- Daemonic: GetKeyState("NAME") -> 1/0. Only the names the Daemonic docs spell out
-- are translated; anything else answers 0 ("not held"), the same fail-safe the
-- engine uses when GetKeyState is absent -- an unproven key name is not worth a
-- native call on a client that has crashed on one before.
local VK_NAME = { [0xA4] = "LALT", [0xA3] = "RCONTROL", [0xA1] = "RSHIFT" }
N.GetKeyState = function(vk)
    local name = VK_NAME[vk]
    if not name then return 0 end
    return (dmc.GetKeyState(name) == 1) and 0x8000 or 0
end
N.GetMapID = dmc.GetMapID
N.GetWowAccount = dmc.GetWowAccountId
-- GenerateLocalPath/GeneratePath intentionally absent: nav goes through AANav.

-- NilName's slash registrar (the vendored dep/slash.lua calls it bare). Daemonic has
-- none, so route through Blizzard's own command hash exactly as aa/core/commands.lua
-- does (measured on classic_beta 2026-11-13: the chat box reads hash_SlashCmdList,
-- keyed by the upper-cased command, with no SLASH_ global or SlashCmdList key
-- needed). cmd = "/name"; handler nil removes it. Nothing is written to _G itself.
N.RegisterSlashCommand = function(cmd, handler)
    local hash = REALG.hash_SlashCmdList
    if type(hash) ~= "table" or type(cmd) ~= "string" then return false end
    hash[cmd:upper()] = handler
    return true
end

-- === secret values =======================================================
N.secretunwrap = dmc.secretunwrap
N.issecretvalue = dmc.issecretvalue

-- === files (exe-relative) ================================================
N.ReadFile = dmc.ReadFile
N.WriteFile = dmc.WriteFile
N.FileExists = function(p) return truthy(dmc.FileExists(p)) end
N.DeleteFile = dmc.DeleteFile
N.CreateDirectory = dmc.CreateDirectory
N.DirectoryExists = function(p) return truthy(dmc.DirectoryExists(p)) end
N.DeleteDirectory = dmc.DeleteDirectory or dmc.RemoveDirectory
-- ListFiles(glob): NilName globs; Daemonic lists a directory ("|"-joined string).
-- Only "<dir>/*" and "<dir>/*.ext" are supported, which is all the engine asks for.
N.ListFiles = function(glob)
    if type(glob) ~= "string" then return {} end
    local dir, pat = glob:match("^(.*)[/\\]([^/\\]*)$")
    if not dir then dir, pat = ".", glob end
    -- NilName's ListFiles returns FOLDERS as well as files. Rotation and script
    -- discovery walk folders through it (aa/<tier>/<class>/<spec>/<bundle>,
    -- aa/scripts/<slug>/), so files alone hides every folder-based entry.
    local out = {}
    local lua = "^" .. pat:gsub("[%^%$%(%)%%%.%[%]%+%-]", "%%%0"):gsub("%*", ".*"):gsub("%?", ".") .. "$"
    for _, lister in ipairs({ dmc.GetDirectoryFiles, dmc.GetDirectoryFolders }) do
        local ok, s = pcall(lister, dir)
        if ok and type(s) == "string" and s ~= "" then
            for name in s:gmatch("[^|]+") do
                if name:match(lua) then out[#out + 1] = name end
            end
        end
    end
    return out
end

-- === HTTP / JSON =========================================================
-- Host contract: cb(status, data). dmc: InetGetRequest(id) -> body,status, polled.
local function stripScheme(url)
    return (tostring(url):gsub("^https?://", ""))
end
local function request(method, url, body, headers, cb)
    local ok, id = pcall(dmc.InetRequest, method, stripScheme(url), body or "", headers or "")
    if not ok or not id then
        if cb then cb(0, tostring(id)) end
        return
    end
    local t0 = GetTime()
    local function poll()
        local res, status = dmc.InetGetRequest(id)
        if res then
            if cb then cb(tonumber(status) or 0, res) end
        elseif GetTime() - t0 > 60 then
            if cb then cb(0, "timeout") end
        else
            C_Timer.After(0.04, poll)
        end
    end
    C_Timer.After(0.04, poll)
end
local HTTP = {}
function HTTP:GET(url, cb) request("GET", url, "", "", cb) end
function HTTP:POST(url, body, cb) request("POST", url, body, "", cb) end
function HTTP:Request(o)
    o = o or {}
    local cb = o.callback or o.cb
    request(o.method or "GET", o.url, o.body or o.data or o.params, o.headers, cb)
end
N.HTTP = HTTP

-- === the Host =============================================================
local NATIVE_ENV = setmetatable(N, { __index = REALG })

local Host
local wrapped = setmetatable({}, { __mode = "k" })
local function wrap(v)
    if type(v) ~= "function" then return v end
    local w = wrapped[v]
    if not w then
        -- Host:Foo(...) passes Host first; Host.Foo(...) does not. Accept both.
        w = function(a, ...)
            if a == Host then return v(...) end
            return v(a, ...)
        end
        wrapped[v] = w
        UNWRAPPED[w] = v
    end
    return w
end

Host = setmetatable({}, {
    __index = function(_, k)
        -- Mapped natives, then the client's real globals -- and NOT raw dmc.*.
        -- NilName's proxy falls through to NilName's own handle, so engine code
        -- probes like `Host.FaceDirection and ... or Host.SetPlayerFacing` have
        -- only ever seen NilName's names. Exposing Daemonic-only names (dmc has
        -- FaceDirection, MoveTo, ...) would send those probes down branches that
        -- never existed on NilName. Anything the engine needs is mapped in N.
        local v = rawget(N, k)
        if v == nil then v = REALG[k] end
        return wrap(v)
    end,
})

Host.name = "daemonic"
Host.unlocker = "daemonic"
Host.adapterRev = "daemonic-2026-12-01a"   -- bump when the payload changes; read it back to know which one is live
Host.engineUnlocker = "noname"      -- reuse aa/ported/lock/n.lua over the shim above
Host.bootedVia = "direct"
Host.loader = LD
Host.native = LD.native
Host.root = ROOT
Host.caps = { httpsOnly = true, drawStrata = "MEDIUM" }
Host.defaults = { ["nav.provider"] = "aanav" }
Host.ChunkEnv = NATIVE_ENV
Host.ChunkEnvType = "table"
Host.NativeEnv = NATIVE_ENV
Host.bootReport = { promoted = {}, checked = 0, missing = {}, aliased = {} }
Host.ownFrameNames = {}
-- REMOVAL ONLY, and ONLY of names that are ours (taint audit 2026-11-30). An
-- unrestricted rawset(REALG, name, nil) let any engine caller delete a Blizzard
-- global. Allowed: the legacy nav config globals our own _config.lua published
-- (aa/systems/nav.lua legacyGlobal), the vendored slash file's SLASH_<id>n
-- strings -- id = string.random(10), so ten alphanumerics with a lower-case
-- letter, a shape no Blizzard slash id has (aa/systems/dev_console.lua) -- and
-- frame names recorded in Host.ownFrameNames. Anything else is refused.
local CLEARABLE = { AANAV_HOST = true, AANAV_PORT = true }
local function clearable(name)
    if CLEARABLE[name] or Host.ownFrameNames[name] then return true end
    local id = name:match("^SLASH_(%w+)[1-9]$")
    return id ~= nil and #id == 10 and id:find("%l") ~= nil
end
Host.ClearGlobal = function(name)
    if type(name) ~= "string" or not clearable(name) then return false end
    if rawget(REALG, name) == nil then return false end
    rawset(REALG, name, nil)
    return true
end

-- Host.Utils.AES is a PURE-LUA AES-256-CBC decrypt (adapters/daemonic/aes.lua),
-- NOT dmc.DecryptString. engine_delivery wants
--   aes.decrypt(key, body, aes.AES256, aes.CBCMODE, ivTable)
-- over the packer's plain AES-256-CBC (tools/pack_engine.py). The obvious mapping
-- dmc.DecryptString(body, key, 3, iv) is FATAL: MEASURED 2026-11-17, handing that
-- native ciphertext not produced by Daemonic's own EncryptString throws an
-- unhandled C++ exception (0xe06d7363) and KILLS THE CLIENT; pcall cannot catch it
-- (memory dmc-decryptstring-crashes-client). So the bundle is decrypted in Lua and
-- never touches a dmc crypto native. Pinned by tools/test_daemonic_aes.lua against
-- pack_engine vectors. If the module fails to load, AES stays nil and the delivery
-- code already treats that as "no transport" rather than crashing.
-- JSON: our own, NOT dmc.JsonEncode/JsonDecode, which are not faithful JSON
-- (raw control chars, unescaped backslash, non-ASCII -> "?", \u escapes dropped,
-- null decoded to a table). See adapters/daemonic/json.lua.
-- Load an adapter sibling (json.lua / aes.lua) the way Host.Require loads a
-- module: from the baked preload table in a shipped one-file loader (nothing
-- readable on disk), else from disk for the dev on-disk adapter. Returns a
-- compiled chunk or nil; the caller pcall()s it, so a bad or missing module
-- degrades (JSON falls back to dmc.Json*, AES disables delivery) rather than
-- crashing boot.
local function loadSibling(rel, chunkname)
    local pre = LD.preload
    if pre and pre[rel] then return pre[rel] end
    local src = dmc.ReadFile(ROOT .. rel)
    if type(src) == "string" and src ~= "" then
        return loadstring(src, chunkname)
    end
    return nil
end

local JSON
do
    local chunk = loadSibling("adapters/daemonic/json.lua", "@daemonic-json")
    local ok, lib = false, nil
    if chunk then ok, lib = pcall(chunk) end
    if ok and type(lib) == "table" and lib.encode and lib.decode then
        JSON = lib
    else
        log("|cffFF4545json.lua failed to load|r, falling back to dmc.Json* (known-lossy)")
        JSON = { encode = dmc.JsonEncode, decode = dmc.JsonDecode }
    end
end

-- Pure-Lua AES for engine-delivery (loaded the same way as json.lua). nil on
-- failure: engine_delivery treats a missing AES as "no transport", never a crash.
local AES
do
    local chunk = loadSibling("adapters/daemonic/aes.lua", "@daemonic-aes")
    local ok, lib = false, nil
    if chunk then ok, lib = pcall(chunk) end
    if ok and type(lib) == "table" and type(lib.decrypt) == "function" then
        AES = lib
    else
        log("|cffFF4545aes.lua failed to load|r, engine delivery disabled on this host")
    end
end

-- LOADER-SIGNATURE TRUST ROOT (loaded the same way as json.lua / aes.lua). The
-- daemonic self-update (aa/systems/loader_update.lua) writes a downloaded loader
-- over this file ONLY if an RSA-2048 PKCS#1 v1.5 SHA-256 signature over
--   aa-loader|v1|daemonic|<version>|<sha256 of the bytes>|<byte count>
-- verifies under one of two pinned public keys. The verifier is the NilName
-- bootstrap stub's own crypto.lua, reused verbatim; the keys are
-- adapters/daemonic/loader_keys.lua (the stub's pair). Both are baked into the
-- one-file loader by tools/bundle_loader.py, so the trust root travels with the
-- loader, never with the downloadable engine. Anything missing or malformed
-- leaves LD.trust nil, and loader_update then REFUSES every update -- there is no
-- unsigned fallback. Pure Lua: no dmc crypto native is ever touched.
do
    local C, K
    local cchunk = loadSibling("adapters/nilname/bootstrap/crypto.lua", "@daemonic-loadersig")
    if cchunk then
        local ok, lib = pcall(cchunk)
        if ok and type(lib) == "table" then C = lib end
    end
    local kchunk = loadSibling("adapters/daemonic/loader_keys.lua", "@daemonic-loaderkeys")
    if kchunk then
        local ok, keys = pcall(kchunk)
        if ok and type(keys) == "table" then K = keys end
    end
    local good = C and K
        and type(C.verify_which) == "function" and type(C.verify) == "function"
        and type(C.sha256) == "function" and type(C.b64decode) == "function"
        and type(C.canonical) == "function"
        and type(K[1]) == "table" and type(K[2]) == "table"
        and type(K[1].n) == "string" and type(K[2].n) == "string" and K[1].n ~= K[2].n
    if good then
        LD.trust = { crypto = C, keys = { K[1], K[2] } }
    else
        log("|cffFF4545loader signature verifier failed to load|r, loader self-update disabled")
    end
end

Host.Utils = { JSON = JSON, AES = AES }
Host.HTTP = HTTP
Host.CombatLogGetCurrentEventInfo = dmc.CombatLogGetCurrentEventInfo or CombatLogGetCurrentEventInfo
Host.GetInstanceInfo = GetInstanceInfo
Host.CreateEventFrame = function(...)
    local f = CreateFrame(...)
    if f then
        local real = f.SetPropagateKeyboardInput
        if real then
            f.SetPropagateKeyboardInput = function(self, ...) return N.Unlock(real, self, ...) end
        end
    end
    return f
end

LD.native.secretunwrap = N.secretunwrap
LD.native.issecretvalue = N.issecretvalue
LD.native.CombatReach = N.CombatReach
LD.native.ObjectBoundingRadius = N.ObjectBoundingRadius
LD.native.TargetUnit = N.TargetUnit
LD.native.CastSpellByName = function(...) return N.Unlock(REALG.CastSpellByName, ...) end
LD.native.CastSpellByID = function(...) return N.Unlock(REALG.CastSpellByID, ...) end
N.CastSpellByName = LD.native.CastSpellByName
N.CastSpellByID = LD.native.CastSpellByID
SELF_SECURING[N.CastSpellByName] = true
SELF_SECURING[N.CastSpellByID] = true

Host.platform = {
    label = "Dmc",
    name = "daemonic",
    secretunwrap = N.secretunwrap,
    Nav = {
        Trace = N.TraceLine, GetPitch = N.GetPitch, SetCharacterPitch = N.SetPitch,
        ClickToMove = N.ClickToMove, ClickPosition = N.ClickPosition, LocalPath = nil,
    },
    File = {
        Read = N.ReadFile, Write = N.WriteFile, Exists = N.FileExists, Delete = N.DeleteFile,
        MakeDir = N.CreateDirectory, DirExists = N.DirectoryExists, List = N.ListFiles,
    },
    Object = { Manager = N.ObjectManager, SetFocus = N.SetFocus, Position = N.ObjectPosition },
    Draw = { WorldToScreen = N.WorldToScreen, CameraPosition = N.GetCameraPosition },
}

Host._cryptoKey = nil

Host.Require = function(self, path, ...)
    if self ~= Host then path = self; end
    -- === RESOLUTION ORDER: PRELOAD -> DELIVERED -> DISK ===
    -- A shipped one-file loader has NOTHING readable on disk, so the baked
    -- preload chunks are the only source until engine delivery is ready. Keys
    -- are repo-relative; strip Host.root the way AA.Delivery:Source strips
    -- AA.ROOT, so moving the root never misses (mirrors adapters/nilname).
    -- A preload hit is set to NATIVE_ENV and called with Host exactly like a
    -- disk/delivered module, so the ONLY thing that changes between the dev
    -- on-disk adapter and a shipped loader is WHERE the chunk came from.
    local chunk
    local pre = LD.preload
    if pre then
        local rel = path
        local root = Host.root
        if type(root) == "string" and root ~= ""
            and string.sub(path, 1, #root) == root then
            rel = string.sub(path, #root + 1)
        end
        local chunk = pre[rel] or pre[path]
        if chunk then
            pcall(setfenv, chunk, NATIVE_ENV)
            return chunk(Host, ...)
        end
    end

    local src
    local eng = rawget(Host, "engine")
    local D = eng and eng.Delivery
    if D and D.state == "ready" then
        local ok, delivered = pcall(D.Source, D, path)
        if ok then src = delivered end
    end
    if not src then
        local ok, disk = pcall(dmc.ReadFile, path)
        if ok and type(disk) == "string" and disk ~= "" then src = disk end
    end
    if type(src) ~= "string" or src == "" then
        error("Require: cannot read " .. tostring(path), 2)
    end
    local err
    chunk, err = loadstring(src, "@" .. tostring(path))
    if not chunk then
        error("Require: compile failed for " .. tostring(path) .. ": " .. tostring(err), 2)
    end
    pcall(setfenv, chunk, NATIVE_ENV)
    return chunk(Host, ...)
end

log("Daemonic host ready, booting " .. ROOT .. "boot.lua")
return Host:Require(ROOT .. "boot.lua")
