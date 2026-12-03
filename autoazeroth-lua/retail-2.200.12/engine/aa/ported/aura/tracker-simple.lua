-- PORTED TO AA -- aa/ported/aura/tracker-simple.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/tracker-simple.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local G_UnitAura = AA.dep.G_UnitAura
local GetUnitBuffTooltipData = AA.protected.GetUnitBuff
local GetUnitDebuffTooltipData = AA.protected.GetUnitDebuff
local UnitBuff = AA.protected.UnitBuff
local UnitIsUnit = AA.UnitIsUnit
local GetSpellInfo = AA.dep.GetSpellInfo
local GetTime = GetTime
local UnitGUID = UnitGUID
local wipe = wipe
local type = type
local ipairs = ipairs
local string = string

local SetNPCObject = AA.SetNPCObject or SetNPCObject
local ClearNPCObject = AA.ClearNPCObject or ClearNPCObject
local Object = AA.Object or Object
local GetPrivateAuras = AA.retail and (GetPrivateAuras or (C_UnitAurasPrivate and C_UnitAurasPrivate.GetAllPrivateAuras))

AA.auraCache = AA.auraCache or {}

-- === AURA ENUMERATION IS BLOCKED ON A TAINTED CLIENT ===================
--
-- Said once, not per tick: this fires from the object-manager walk, so an
-- unguarded message here is hundreds of lines a session.
local auraScanBlocked = false
-- Separate from auraScanBlocked: combat refusal is temporary, a getter that
-- cannot return a spell id is not.
local auraGetterBroken = false
-- DELIBERATE DEVIATION (2026-11-28): said ONCE A SESSION and at DEBUG. The
-- PLAYER_REGEN_ENABLED re-arm below clears auraScanBlocked after every fight, so
-- "said once" was really "said after every fight", in the customer's chat (WARN
-- prints there; owner screenshot after a death). It is a developer note, not
-- something a customer can act on: the ring and the log file still carry it.
local auraScanWarned = false
local function noteScanBlocked(err)
    if auraScanBlocked then return end
    auraScanBlocked = true
    -- Observable from the agent bridge: AA.Log is not guaranteed on the ENGINE
    -- table, so the warning below can silently not happen.
    AA.auraEnumBlocked = tostring(err)
    if auraScanWarned then return end
    auraScanWarned = true
    if AA.Log and AA.Log.Debug then
        AA.Log:Debug("Auras", "indexed aura scan unavailable on this client (%s) "
            .. "-- the aura cache will stay empty. Rotations must read auras BY "
            .. "SPELL ID via C_UnitAuras.GetPlayerAuraBySpellID / "
            .. "GetUnitAuraBySpellID, which the client still permits.",
            tostring(err):sub(1, 80))
    end
end

-- Can this client enumerate auras by index AT ALL? Asked once.
--
-- === WHY THIS PROBES C_UnitAuras AND NOT G_UnitAura ====================
--
-- MEASURED, and it is the whole reason the previous guard failed. Wrapping
-- G_UnitAura in pcall suppressed nothing and the error count went UP, 209 to
-- 1361, because the vendored getter does not fail the way a Lua function
-- normally does:
--
--     pcall(dep.G_UnitAura, "player", 1, "HELPFUL")  ->  ok = TRUE
--     ...while the error is still reported to BugGrabber
--
-- It reports its own error internally and returns garbage (a bare string)
-- rather than raising. So `ok` is true, the `not ok` branch never runs, and
-- pcall is worthless as a guard here. The only reliable question is whether
-- the CLIENT allows indexed aura access, so that is what gets asked, of the
-- client API directly.
--
-- On this build the answer is no -- every index-based aura API throws
-- "Auras cannot be accessed when secret while tainted by
-- '*** ForceTaint_Strong ***'" -- so the cache stays empty and AA.AuraInfo
-- answers by spell id instead.
local enumProbed = false

-- Combat is not permanent, so the refusal it causes must not be either: this
-- re-arms the probe on leaving combat, otherwise one scan during a fight would
-- disable the cache for the rest of the session.
local reArm = CreateFrame("Frame")
reArm:RegisterEvent("PLAYER_REGEN_ENABLED")
reArm:SetScript("OnEvent", function()
    if auraScanBlocked and not auraGetterBroken then
        enumProbed = false
        auraScanBlocked = false
    end
end)

-- === WHY THERE IS NO PLAYER_REGEN_DISABLED RE-ARM ======================
--
-- The re-arm above is deliberately ONE-WAY. The obvious symmetry -- re-probe on
-- ENTERING combat too, since step 1 below is combat-dependent -- looks like a
-- missing half and is not: step 1 calls C_UnitAuras.GetAuraDataByIndex
-- directly, and on a classic build that call IS the error. The client reports it
-- to BugGrabber itself, so pcall does not hide it ([CBAPI-8]). Re-probing every
-- fight would therefore trade a stale cache for one guaranteed error per fight.
--
-- It costs nothing to leave stale, because the real guard now sits one level
-- down: AA.dep.G_UnitAura -> auraFetch refuses to call the API at all on a
-- classic build in combat (aa/ported/dep/dependencies.lua), so the loop in
-- scanAuras gets nil on its first index and breaks. A stale "enumeration works"
-- now means one harmless nil, not 40 throws per unit per tick.
--
-- Added 2026-09-21 after this path produced 3,471 BugSack entries in one session
-- and 102 in the next.
local function enumerationWorks()
    if enumProbed then return not auraScanBlocked end
    enumProbed = true

    -- A broken getter is a property of the BUILD, not of the moment: once that
    -- is established there is nothing to re-check.
    if auraGetterBroken then
        auraScanBlocked = true
        return false
    end

    local C = C_UnitAuras

    -- 1. DOES THE CLIENT ALLOW INDEXED ACCESS? Asked THE WAY THE SCAN ASKS --
    --    through `Unlock` -- and that distinction is the whole point.
    --
    --    ~~"In combat it does not, and this is asked of C_UnitAuras rather than
    --    G_UnitAura because it is the only one of the two that fails honestly."~~
    --    CORRECTED 2026-09-21, MEASURED on retail. A BARE C_UnitAuras call does
    --    not fail honestly, it fails DIFFERENTLY: aura secrecy is conditional
    --    (SecretWhenInCombat) so the bare call is refused for the whole of every
    --    fight while the Unlock'd call returns the aura perfectly well. Probing
    --    the bare one therefore turned the cache off for every fight -- reporting
    --    a restriction that does not apply to the call the scan actually makes.
    --
    --    In combat, same character, same second: bare -> throws, Unlock'd ->
    --    "Skyfury". A probe must exercise the real path or it is measuring
    --    something else.
    local okClient, data = false, nil
    local prot = AA.protected
    local pget = prot and prot.GetAuraDataByIndex
    if pget then
        okClient, data = pcall(pget, "player", 1, "HELPFUL")
    elseif C and C.GetAuraDataByIndex then
        if Unlock then
            okClient, data = pcall(Unlock, C.GetAuraDataByIndex, "player", 1, "HELPFUL")
        else
            okClient, data = pcall(C.GetAuraDataByIndex, "player", 1, "HELPFUL")
        end
    end
    if not okClient then
        noteScanBlocked("client refused indexed aura access (in combat?)")
        return false
    end

    -- 2. DOES THE VENDORED GETTER ACTUALLY WORK? It does not fail the way a Lua
    --    function normally does -- MEASURED:
    --
    --        pcall(G_UnitAura, "player", 1, "HELPFUL")  ->  ok = TRUE,
    --        first return a bare string, no spell id, error reported to
    --        BugGrabber from inside an [NnLua]:1 wrapper
    --
    --    So pcall proves nothing about it and the RESULT has to be inspected.
    --    Only meaningful when the client just told us an aura is really there;
    --    with no aura at index 1 a correct getter also returns nothing.
    -- 2a. IS THE AURA DATA SECRET? Asked BEFORE G_UnitAura is called at all,
    --     because calling it is what spams.
    --
    --     MEASURED 2026-09-27 from a tester, 33 occurrences in one session:
    --
    --       Blizzard_FrameXMLUtil/AuraUtil.lua:60: bad argument #1 to 'unpack'
    --       (table expected, got secret)
    --         AuraUtil.lua:60 in <AuraUtil.lua:40>
    --         aa/ported/aura/tracker-simple.lua:202
    --         ... cache.lua -> cc.lua -> objects.lua -> tick.lua
    --
    --     with every field of auraData a Secret Value, points among them:
    --     `points=<secret table>`. AuraUtil.lua:40-60 is Blizzard's
    --     UnpackAuraData, which G_UnitAura goes through, and line 60 unpacks
    --     auraData.points. unpack REFUSES a secret table. So the throw is inside
    --     BLIZZARD's code, on OUR call, and there is nothing to fix downstream --
    --     the call must not be made.
    --
    --     WHY THE CHECK BELOW DID NOT CATCH IT, and this is the trap this whole
    --     project keeps hitting: it decides the getter works by asking
    --     `type(spellId) ~= "number"`, and TYPE() OF A SECRET NUMBER IS "number".
    --     So a fully-secret aura passed the test, enumeration was declared
    --     working, and scanAuras then called G_UnitAura up to 40 times a scan.
    --     A type guard cannot distinguish a secret from a real value; only using
    --     the value can.
    --
    --     So probe THE EXACT OPERATION THAT THROWS. unpack on the same field
    --     Blizzard unpacks, on data we already hold from step 1 -- no G_UnitAura
    --     call, no spam, and it fails for precisely the reason the real one does.
    --
    --     POSITIVE EVIDENCE ONLY. Enumeration is turned off only when unpack is
    --     actually seen to refuse; an absent `points` proves nothing and falls
    --     through to the getter check below, which is the behaviour that shipped.
    if type(data) == "table" then
        local points
        pcall(function() points = data.points end)
        if points ~= nil then
            local okUnpack = pcall(function() return select("#", unpack(points)) end)
            if not okUnpack then
                -- Not auraGetterBroken: the GETTER is fine, the DATA is secret.
                -- Secrecy is conditional (SecretWhenInCombat), so this is a
                -- property of the moment and must not be latched as a property
                -- of the build.
                noteScanBlocked("aura data is secret -- Blizzard's UnpackAuraData "
                    .. "would refuse it (unpack of a secret points table)")
                return false
            end
        end
    end

    if type(data) == "table" then
        local okG, _a, _b, _c, _d, _e, _f, _g, _h, _i, spellId =
            pcall(G_UnitAura, "player", 1, "HELPFUL")
        -- UnwrapNum, NOT type(): a secret number answers "number" to type and is
        -- still unusable. This is the same defect as 2a one step along.
        local usable
        pcall(function()
            usable = AA and AA.UnwrapNum and AA.UnwrapNum(spellId) or nil
        end)
        if usable == nil and type(spellId) == "number" then
            -- No laundering helper available: fall back to the old test rather
            -- than refusing a client that may be fine.
            usable = spellId
        end
        if not okG or type(usable) ~= "number" then
            auraGetterBroken = true
            noteScanBlocked("G_UnitAura returned no usable spell id for a real aura")
            return false
        end
    end

    return true
end

local function scanAuras(filter)
    local auras = {}
    local byId = {}

    -- Never call G_UnitAura on a client that refuses enumeration: it is the
    -- call itself that produces the error spam, whether or not we pcall it.
    if not enumerationWorks() then
        return auras, byId
    end

    for i = 1, 40 do
        local name, icon, count, debuffType, duration, expirationTime, source, isStealable,
        nameplateShowPersonal, spellId, canApplyAura, isBossDebuff, castByPlayer,
        nameplateShowAll, timeMod = G_UnitAura("npc", i, filter)

        if not spellId then
            break
        end

        local auraData = {
            name,
            icon,
            count or 0,
            debuffType,
            duration,
            expirationTime,
            source,
            isStealable,
            nameplateShowPersonal,
            spellId,
            canApplyAura,
            isBossDebuff,
            castByPlayer,
            nameplateShowAll,
            timeMod
        }

        auras[i] = auraData

        if not byId[spellId] then
            byId[spellId] = {}
        end
        byId[spellId][#byId[spellId] + 1] = auraData
    end

    return auras, byId
end

-- DELIBERATE DEVIATION (owner-reported taint storm, 2026-08-21).
--
-- `for _, aura in ipairs(rawAuras)` below throws, once per call, on the Midnight
-- build:
--
--     attempted to iterate a table that cannot be accessed while tainted
--     (execution tainted by '*** TaintForced ***')
--
-- C_UnitAurasPrivate.GetAllPrivateAuras returns a PROTECTED table. Calling it is
-- fine; ITERATING it under engine taint is not. This is the table-shaped cousin
-- of the secret-value rule already in aa/core/taint.lua -- the read succeeds and
-- the operation on the result is what throws, so a nil check cannot catch it.
--
-- MEASURED: 15,454 errors in one arena session, climbing ~11/second, and it
-- froze the instant AA.running went false. This function is called per tracked
-- unit per refresh, so an arena with several enemies re-throws it continuously.
--
-- FAIL ONCE, THEN STOP ASKING. The pcall stops the throw; the latch stops us
-- re-attempting something already proven to fail on this build every tick
-- forever. Private auras are a nice-to-have -- almost nothing in a rotation
-- keys off them -- so losing them costs far less than a 15,000-line error log
-- that buries every real problem, which is exactly what it did.
local privateAurasUnavailable = false

-- FORWARD-DECLARED as a local. Without this, `function mergePrivateAurasUnsafe`
-- below would create a GLOBAL and the reference above would read it off _G --
-- the exact nil-global shape tools/check_undefined_globals.py exists to catch,
-- and it would pollute the shared namespace from inside a vendored file.
local mergePrivateAurasUnsafe

local function mergePrivateAuras(buffs, buffById, debuffs, debuffById)
    if not GetPrivateAuras or privateAurasUnavailable then
        return
    end
    local rawAuras = GetPrivateAuras("npc")
    if not rawAuras then
        return
    end

    -- The ITERATION is what throws, so the iteration is what goes inside the
    -- pcall -- guarding only the call above would change nothing.
    local ok, err = pcall(mergePrivateAurasUnsafe, rawAuras,
                          buffs, buffById, debuffs, debuffById)
    if not ok then
        privateAurasUnavailable = true
        if AA.Log and AA.Log.Warn then
            AA.Log:Warn("AuraTracker",
                "private auras are not iterable under taint on this build -- "
                .. "disabled for this session (%s)", tostring(err))
        end
    end
end

mergePrivateAurasUnsafe = function(rawAuras, buffs, buffById, debuffs, debuffById)
    for _, aura in ipairs(rawAuras) do
        local spellId = aura.spellId
        if spellId then
            local auraData = {
                aura.name,
                aura.icon,
                aura.applications or 0,
                aura.dispelName,
                aura.duration,
                aura.expirationTime,
                aura.sourceUnit,
                aura.isStealable,
                aura.nameplateShowPersonal,
                spellId,
                aura.canApplyAura,
                aura.isBossAura,
                aura.isFromPlayerOrPlayerPet,
                aura.nameplateShowAll,
                aura.timeMod
            }

            local list, byId
            if aura.isHarmful then
                list, byId = debuffs, debuffById
            else
                list, byId = buffs, buffById
            end

            list[#list + 1] = auraData
            if not byId[spellId] then
                byId[spellId] = {}
            end
            byId[spellId][#byId[spellId] + 1] = auraData
        end
    end
end

local function performTraditionalScan(unit)
    local guid = unit.guid
    if not guid then
        return
    end

    local pointer = unit.pointer
    if not pointer then
        return
    end

    local originalUnit = Object("npc")
    SetNPCObject(pointer)

    -- A bind that did not take would scan nothing, and that would be cached as
    -- "no auras". It reads as not knowing instead, so the next read tries again.
    if AA.retail and Object("npc") ~= pointer then
        if originalUnit then
            SetNPCObject(originalUnit)
        else
            ClearNPCObject()
        end
        return
    end

    local buffs, buffById, debuffs, debuffById
    local function scan()
        buffs, buffById = scanAuras("HELPFUL")
        debuffs, debuffById = scanAuras("HARMFUL")
        mergePrivateAuras(buffs, buffById, debuffs, debuffById)
    end
    -- On retail a throw must not leave "npc" bound to a combat unit, because
    -- vendor and quest code reads that token. A failed scan is not cached.
    local scanned = true
    if AA.retail then
        scanned = pcall(scan)
    else
        scan()
    end

    if originalUnit then
        SetNPCObject(originalUnit)
    else
        ClearNPCObject()
    end
    if not scanned then
        return
    end

    AA.auraCache[guid] = {
        buff = buffs,
        debuff = debuffs,
        buffById = buffById,
        debuffById = debuffById
    }
end

function AA.UnitBuffs(unit)
    if not unit then
        return {}
    end

    local guid = unit.guid
    if not guid then
        return {}
    end

    if not AA.auraCache[guid] then
        performTraditionalScan(unit)
    end

    return AA.auraCache[guid] and AA.auraCache[guid].buff or {}
end

function AA.UnitDebuffs(unit)
    if not unit then
        return {}
    end

    local guid = unit.guid
    if not guid then
        return {}
    end

    if not AA.auraCache[guid] then
        performTraditionalScan(unit)
    end

    return AA.auraCache[guid] and AA.auraCache[guid].debuff or {}
end

-- === ANSWERING AURAS WITHOUT ENUMERATING ===============================
--
-- When scanAuras is blocked (see noteScanBlocked) the cache stays empty
-- forever, so every AA.AuraInfo lookup -- and therefore player.buff(id),
-- target.debuff(id) and debuffRemains, i.e. the whole engine aura layer --
-- answers nil. That is what made a Warlock re-apply Demon Skin and Immolate on
-- every tick: "missing" and "unreadable" were the same answer.
--
-- The by-spell-id APIs are NOT blocked by the taint. They cannot answer "what
-- is on this unit", but they answer "is THIS on this unit" perfectly well, and
-- that is the only question AA.AuraInfo is ever asked.

-- Scalar launder. Local because aa/ported/* holds the ENGINE table while
-- AA.UnwrapNum lives on the host one.
local function unwrapAny(v)
    if issecretvalue and issecretvalue(v) then return secretunwrap(v) end
    return v
end
local function unwrapNumber(v)
    local u = unwrapAny(v)
    return type(u) == "number" and u or nil
end

-- A unit OBJECT carries a guid; C_UnitAuras needs a unit TOKEN. Map one to the
-- other by asking the client about the tokens that can matter to a rotation.
-- The guid comparison goes INSIDE the pcall: a secret guid throws when
-- compared, not when read.
local AURA_TOKENS = {
    "player", "target", "pet", "focus", "mouseover", "targettarget",
    "party1", "party2", "party3", "party4",
}
local function tokenForGuid(guid)
    if not guid then return nil end
    for i = 1, #AURA_TOKENS do
        local t = AURA_TOKENS[i]
        local ok, match = pcall(function() return UnitGUID(t) == guid end)
        if ok and match then return t end
    end
    return nil
end

-- unit.unit is the object handle, and the by-id getters answered nil for a
-- handle through Unlock (measured retail 2026-10-31), so on retail it only
-- counts if it really is a token. ObjectUnitId reads false when there is none.
local function auraToken(unit)
    if not AA.retail then
        return unit.unit or tokenForGuid(unit.guid)
    end
    if type(unit.unit) == "string" then
        return unit.unit
    end
    local pointer = unit.pointer
    if type(pointer) == "number" and ObjectUnitId then
        local ok, token = pcall(ObjectUnitId, pointer)
        if ok and type(token) == "string" and token ~= "" then
            return token
        end
    end
    return tokenForGuid(unit.guid)
end

-- One aura, by id, in the SAME ARRAY SHAPE the traditional scan produces --
-- callers index it positionally ([6] expiration, [7] source), so the order is
-- the documented UnitAura tuple and must stay that way.
local function auraByIdDirect(unit, spellID, filter, source)
    local C = C_UnitAuras
    if not C or type(spellID) ~= "number" then return nil end
    local token = auraToken(unit)
    if not token then return nil end

    -- THROUGH THE UNLOCKER, for the same reason the indexed path is
    -- (dependencies.lua's `fetchRaw`): aura secrecy is conditional, so these
    -- bare namespace calls are refused for the whole of combat. Here the pcall
    -- swallowed the refusal, so instead of an error this fallback simply
    -- answered "no aura" during every fight -- and "cannot tell" read as "not
    -- present", which is the one inversion this project must never make.
    --
    -- AA.protected carries no by-id getters (n.lua wraps the indexed family
    -- only), so this goes straight to `Unlock` with the function reference.
    --
    -- THE RAW NATIVE, NOT n.lua's PROXY (taint audit 2026-11-30). On retail
    -- lock/n.lua replaces env.C_UnitAuras with a proxy table whose by-id members
    -- are Lua closures (makeUnwrapTableProxy); the real namespace is the proxy's
    -- metatable __index. Unlock only untaints the function it is handed when it
    -- is the native itself, so handing it the closure ran the inner call tainted
    -- and every in-combat by-id read was refused. The fields are laundered below
    -- (unwrapAny), so the proxy's unwrap is not needed. No Unlock: refused, never
    -- a bare call.
    local base = C
    local mt = type(getmetatable) == "function" and getmetatable(C) or nil
    if type(mt) == "table" and type(mt.__index) == "table" then base = mt.__index end
    local function byId(name, ...)
        local fn = base[name]
        if type(fn) ~= "function" or not Unlock then return nil end
        return Unlock(fn, ...)
    end

    local d
    pcall(function()
        if token == "player" then
            d = byId("GetPlayerAuraBySpellID", spellID)
        end
        if not d then
            d = byId("GetUnitAuraBySpellID", token, spellID)
        end
    end)
    if type(d) ~= "table" then return nil end

    -- HELPFUL/HARMFUL still has to be honoured: the by-id getters do not filter,
    -- so a buff could otherwise be returned to a debuff query.
    local harmful = unwrapAny(d.isHarmful)
    if harmful ~= nil then
        if filter == "HARMFUL" and harmful == false then return nil end
        if filter ~= "HARMFUL" and harmful == true then return nil end
    end

    local out
    pcall(function()
        out = {
            unwrapAny(d.name), unwrapAny(d.icon), unwrapNumber(d.applications),
            unwrapAny(d.dispelName), unwrapNumber(d.duration),
            unwrapNumber(d.expirationTime), unwrapAny(d.sourceUnit),
            unwrapAny(d.isStealable), unwrapAny(d.nameplateShowPersonal),
            unwrapNumber(d.spellId), unwrapAny(d.canApplyAura),
            unwrapAny(d.isBossAura), unwrapAny(d.isFromPlayerOrPlayerPet),
            unwrapAny(d.nameplateShowAll), unwrapNumber(d.timeMod),
        }
    end)
    if not out then return nil end

    if source then
        local ok, same = pcall(UnitIsUnit, out[7], source)
        if not ok or not same then return nil end
    end
    return out
end

function AA.AuraInfo(unit, spell, filter, source)
    if not unit then
        return nil
    end

    local guid = unit.guid
    if not guid then
        return nil
    end

    -- Resolved BEFORE the cache is consulted: the blocked-enumeration path
    -- below needs the id too, and resolving it twice invites the two paths to
    -- drift apart.
    local spellID = spell
    if type(spell) == "string" then
        local _, __2, __3, __4, __5, __6, id = GetSpellInfo(spell)
        spellID = id
    end

    if not spellID then
        return nil
    end

    if not AA.auraCache[guid] then
        performTraditionalScan(unit)
    end

    -- The scan attempt above is what flips auraScanBlocked, so this is checked
    -- AFTER it rather than before: on the very first call the flag is still
    -- false and we would otherwise return a nil we did not have to.
    if auraScanBlocked then
        return auraByIdDirect(unit, spellID, filter, source)
    end

    local cache = AA.auraCache[guid]
    if not cache then
        return nil
    end

    local auraType = filter == "HARMFUL" and "debuffById" or "buffById"
    local auraDataList = cache[auraType] and cache[auraType][spellID]

    if not auraDataList then
        return nil
    end

    if not source then
        return auraDataList[1]
    end

    for _, auraData in ipairs(auraDataList) do
        if UnitIsUnit(auraData[7], source) then
            return auraData
        end
    end

    return nil
end

AA.onEvent(function(_, event, unitTarget)
    local guid = unitTarget and UnitGUID(unitTarget)
    if guid then
        AA.auraCache[guid] = nil
    end
end, "UNIT_AURA")

local nextFullWipeAt = 0
AA.onTick(function()
    local now = GetTime()
    if now >= nextFullWipeAt then
        wipe(AA.auraCache)
        nextFullWipeAt = now + 1
    end
end)

AA.scrapeDesc = function(unitPointer, auraType, index)
    local descriptions = {}
    if not unitPointer or not index then
        return descriptions
    end

    local originalNPC = Object("npc")
    SetNPCObject(unitPointer)

    local tooltipGetter = (auraType == "buff") and GetUnitBuffTooltipData or (auraType == "debuff") and GetUnitDebuffTooltipData
    if tooltipGetter then
        local tooltipData = tooltipGetter("npc", index)
        local lineData = tooltipData and tooltipData.lines and tooltipData.lines[2]
        local text = lineData and lineData.leftText
        if text then
            descriptions[1] = text
        end
    end

    if originalNPC then
        SetNPCObject(originalNPC)
    else
        ClearNPCObject()
    end

    return descriptions
end

function AA.PrintAuras(unit)
    if not unit then
        print("Usage: PrintAuras(unit)")
        return
    end

    local guid = unit.guid
    if not guid then
        print("Invalid unit")
        return
    end

    local unitName = unit.name or "Unknown"
    print(string.format("\n=== Auras for %s ===", unitName))

    print("\nBUFFS:")
    local buffs = AA.UnitBuffs(unit)
    if #buffs > 0 then
        for i, auraData in ipairs(buffs) do
            local name = auraData[1]
            local count = auraData[3]
            local expirationTime = auraData[6]
            local spellId = auraData[10]
            local source = auraData[7]

            local remaining = "permanent"
            if expirationTime and expirationTime > 0 then
                local timeLeft = expirationTime - AA.time
                if timeLeft > 0 then
                    remaining = string.format("%.1fs", timeLeft)
                else
                    remaining = "expired"
                end
            end

            local stackText = count > 1 and string.format(" x%d", count) or ""
            local sourceText = source and string.format(" [%s]", source) or ""

            print(string.format("  %d. %s (%d)%s - %s%s", i, name, spellId, stackText, remaining, sourceText))
        end
    else
        print("  None")
    end

    print("\nDEBUFFS:")
    local debuffs = AA.UnitDebuffs(unit)
    if #debuffs > 0 then
        for i, auraData in ipairs(debuffs) do
            local name = auraData[1]
            local count = auraData[3]
            local expirationTime = auraData[6]
            local spellId = auraData[10]
            local source = auraData[7]

            local remaining = "permanent"
            if expirationTime and expirationTime > 0 then
                local timeLeft = expirationTime - AA.time
                if timeLeft > 0 then
                    remaining = string.format("%.1fs", timeLeft)
                else
                    remaining = "expired"
                end
            end

            local stackText = count > 1 and string.format(" x%d", count) or ""
            local sourceText = source and string.format(" [%s]", source) or ""

            print(string.format("  %d. %s (%d)%s - %s%s", i, name, spellId, stackText, remaining, sourceText))
        end
    else
        print("  None")
    end

    print(string.format("\nTotal: %d buffs, %d debuffs", #buffs, #debuffs))
end

function AA.PrintAuras(unit)
    if not unit then
        print("Usage: PrintAuras(unit)")
        return
    end

    local guid = unit.guid
    if not guid then
        print("Invalid unit")
        return
    end

    local unitName = unit.name or "Unknown"
    print(string.format("\n=== Auras for %s ===", unitName))

    print("\nBUFFS:")
    local buffs = AA.UnitBuffs(unit)
    if #buffs > 0 then
        for i, auraData in ipairs(buffs) do
            local name = auraData[1]
            local count = auraData[3]
            local expirationTime = auraData[6]
            local spellId = auraData[10]
            local source = auraData[7]

            local remaining = "permanent"
            if expirationTime and expirationTime > 0 then
                local timeLeft = expirationTime - AA.time
                if timeLeft > 0 then
                    remaining = string.format("%.1fs", timeLeft)
                else
                    remaining = "expired"
                end
            end

            local stackText = count > 1 and string.format(" x%d", count) or ""
            local sourceText = source and string.format(" [%s]", source) or ""

            print(string.format("  %d. %s (%d)%s - %s%s", i, name, spellId, stackText, remaining, sourceText))
        end
    else
        print("  None")
    end

    print("\nDEBUFFS:")
    local debuffs = AA.UnitDebuffs(unit)
    if #debuffs > 0 then
        for i, auraData in ipairs(debuffs) do
            local name = auraData[1]
            local count = auraData[3]
            local expirationTime = auraData[6]
            local spellId = auraData[10]
            local source = auraData[7]

            local remaining = "permanent"
            if expirationTime and expirationTime > 0 then
                local timeLeft = expirationTime - AA.time
                if timeLeft > 0 then
                    remaining = string.format("%.1fs", timeLeft)
                else
                    remaining = "expired"
                end
            end

            local stackText = count > 1 and string.format(" x%d", count) or ""
            local sourceText = source and string.format(" [%s]", source) or ""

            print(string.format("  %d. %s (%d)%s - %s%s", i, name, spellId, stackText, remaining, sourceText))
        end
    else
        print("  None")
    end

    print(string.format("\nTotal: %d buffs, %d debuffs", #buffs, #debuffs))
end

function AA.GetActiveBuffDescription(unit, spellId)
    if not unit or not spellId then
        return nil
    end

    local auraInfo = AA.AuraInfo(unit, spellId, "HELPFUL")
    if not auraInfo then
        return nil
    end

    local buffs = AA.UnitBuffs(unit)
    local buffIndex = nil
    for i, buff in ipairs(buffs) do
        if buff[10] == spellId then
            buffIndex = i
            break
        end
    end

    if not buffIndex then
        return nil
    end

    local descriptions = AA.scrapeDesc(unit.pointer, "buff", buffIndex)
    if not descriptions or not descriptions[1] then
        return nil
    end

    return descriptions[1]
end

function AA.GetActiveDebuffDescription(unit, spellId)
    if not unit or not spellId then
        return nil
    end

    local auraInfo = AA.AuraInfo(unit, spellId, "HARMFUL")
    if not auraInfo then
        return nil
    end

    local debuffs = AA.UnitDebuffs(unit)
    local debuffIndex = nil
    for i, debuff in ipairs(debuffs) do
        if debuff[10] == spellId then
            debuffIndex = i
            break
        end
    end

    if not debuffIndex then
        return nil
    end

    local descriptions = AA.scrapeDesc(unit.pointer, "debuff", debuffIndex)
    if not descriptions or not descriptions[1] then
        return nil
    end

    return descriptions[1]
end

function AA.TestNPC()
    print(SetNPCObject(Object("player")))
    print("player npc:", UnitName("npc"))
    print("player:", UnitName("player"))
    print(UnitBuff(Object("npc"), 1))
    ClearNPCObject()
end
