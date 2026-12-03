-- aa/systems/actions.lua
-- Reactive action API: items, spells, mounts. No tick loop -- every method is
-- called on demand by whatever needs it.
--
-- PORTED FROM V1 engine/systems/actions.lua (425 lines). Not all of it: V1's
-- Equip/Interact/RetrieveCorpse/Hearth have no consumer in V2 (Interact is a
-- whole system of its own here, aa/systems/interact.lua), so porting them would
-- ship four code paths nobody exercises. What IS here is the set the gatherer
-- and the navigation mount path actually call, ported line-for-line from their
-- V1 originals with the file:line each came from:
--
--   Actions:IsCasting()        actions.lua:24
--   Actions:IsOnGCD()          actions.lua:16   (see the note below -- rebuilt)
--   Actions:GetPlayerState()   actions.lua:58
--   Actions:_validate(checks)  actions.lua:81
--   Actions:_FindItemInBags(n) actions.lua:106
--   Actions:UseItem(name)      actions.lua:138
--   Actions:UseSpell(name)     actions.lua:196
--   Actions:Mount(name)        actions.lua:255
--   Actions:Dismount()         actions.lua:318
--
-- === WHY IsOnGCD IS NOT A STRAIGHT PORT ==================================
--
-- V1's IsOnGCD delegates to AA.Spells:IsOnGCD, which reads a GCD end timestamp
-- V1's spell system maintains on every cast it issues (AA.Spells._gcdEnd -- a
-- plain GetTime() compare, so taint-proof by construction). V2 has no such
-- system: aa/core/compat.lua's AA.Spells is a two-method cooldown shim, and
-- nothing in V2 observes our own casts.
--
-- So this reads the GCD the way the client itself exposes it: spell 61304 is
-- the "Global Cooldown" spell, and its cooldown IS the GCD. That is a real
-- measurement, not a guess -- verified live 2026-08-01, C_Spell.GetSpellCooldown
-- (61304) returns { startTime = 0, duration = 0 } at rest.
--
-- FAIL-SAFE: unreadable -> NOT on GCD. The worst case is one wasted UseItem
-- attempt; the opposite default would block every item use forever on a taint
-- hiccup, which is the failure mode that is invisible.
--
-- === SECRET VALUES =======================================================
--
-- ForceTaint_Strong: a Blizzard return may be a Secret Value, and arithmetic,
-- comparison, `#`, boolean-testing or table-keying one throws. Numbers go
-- through AA.UnwrapNum, booleans through AA.SafeBool (they cannot be
-- laundered), and every comparison against a string that came out of the
-- client (an item name) is done inside a pcall. V1's original carries the same
-- discipline for the same reason; where V1 left a bare read this port does not,
-- and those spots are marked.
local Host, AA = ...

local Actions = { name = "Actions" }

-- Spell 61304, "Global Cooldown". See the header.
local GCD_SPELL_ID = 61304

-- === STATE READS =========================================================

function Actions:IsOnGCD()
    local remaining = 0
    pcall(function()
        if not (C_Spell and C_Spell.GetSpellCooldown) then return end
        local info = C_Spell.GetSpellCooldown(GCD_SPELL_ID)
        if type(info) ~= "table" then return end
        local start = AA.UnwrapNum(info.startTime)
        local duration = AA.UnwrapNum(info.duration)
        if not (start and duration) then return end
        if start <= 0 or duration <= 0 then return end
        local left = (start + duration) - GetTime()
        if left > 0 then remaining = left end
    end)
    return remaining > 0
end

-- V1 actions.lua:24. V1 prefers AA.Unit.Casting (a token+unwrap read its core
-- unit module owns); V2's AA.Unit is the three-function compat shim and has no
-- Casting, so this is V1's documented FALLBACK path -- the same two natives,
-- through AA.SafeBool because either can hand back a Secret.
--
-- Default FALSE ("not casting"): that lets an action attempt happen, which at
-- worst wastes one attempt. Defaulting TRUE would silently block every gated
-- action for as long as the read stayed unreadable.
function Actions:IsCasting()
    if AA.SafeBool(false, UnitCastingInfo, "player") then return true end
    if AA.SafeBool(false, UnitChannelInfo, "player") then return true end
    return false
end

-- V1 actions.lua:58. Trimmed to the flags V2 can actually answer: V1's
-- `stealthed` routes through AA.Unit.IsStealthed (a layered Rogue-form +
-- aura resolver, core/unit.lua) which V2 does not have, and inventing a
-- shallower one would look tested and never be. It is OMITTED rather than
-- faked -- a caller reading nil knows it has no answer; a caller reading a
-- always-false flag does not.
function Actions:GetPlayerState()
    return {
        falling      = AA.SafeBool(false, IsFalling),
        flying       = AA.SafeBool(false, IsFlying),
        flyable_area = AA.SafeBool(false, IsFlyableArea),
        indoors      = not AA.IsOutdoors(),
        outdoors     = AA.IsOutdoors(),
        mounted      = AA.IsMounted(),
        resting      = AA.SafeBool(false, IsResting),
        swimming     = AA.SafeBool(false, IsSwimming),
        dead         = AA.SafeBool(false, UnitIsDeadOrGhost, "player"),
        in_combat    = AA.SafeBool(false, UnitAffectingCombat, "player"),
        casting      = self:IsCasting(),
        on_gcd       = self:IsOnGCD(),
        moving       = AA.IsMoving("player"),
    }
end

-- V1 actions.lua:81. Shared precondition validator. Returns true, or
-- false plus a reason code naming the FIRST failure.
function Actions:_validate(checks)
    if checks.dead and AA.SafeBool(false, UnitIsDeadOrGhost, "player") then return false, "dead" end
    if checks.casting and self:IsCasting() then return false, "casting" end
    if checks.gcd and self:IsOnGCD() then return false, "on_gcd" end
    if checks.no_combat and AA.SafeBool(false, UnitAffectingCombat, "player") then return false, "in_combat" end
    if checks.stationary and AA.IsMoving("player") then return false, "moving" end
    if checks.outdoors and not AA.IsOutdoors() then return false, "indoors" end
    if checks.not_falling and AA.SafeBool(false, IsFalling) then return false, "falling" end
    if checks.not_swimming and AA.SafeBool(false, IsSwimming) then return false, "swimming" end
    return true
end

-- V1 actions.lua:97. Logs, fires, and returns the (false, reason) pair every
-- action method hands back.
function Actions:_fail(actionType, name, reason)
    AA.Log:Debug("Actions", "%s failed: %s (%s)", actionType, tostring(name or "?"), tostring(reason))
    AA.Events:Fire("ACTIONS_FAILED", actionType, name, reason)
    return false, reason
end

-- === BAGS ================================================================

-- V1 actions.lua:106. Find an item by NAME across bags 0-4.
-- Returns bag, slot, { itemName, itemID, stackCount } -- or nil.
--
-- CHANGED FROM V1, DELIBERATELY: V1 compares `info.itemName == itemName`
-- BARE. Under ForceTaint_Strong itemName can be a Secret string and that
-- comparison throws -- straight out of _FindItemInBags, past UseItem, into
-- the caller's pcall, where it is indistinguishable from "no such item".
-- Measured on this build 2026-08-01: C_Container.GetContainerItemInfo(0,1)
-- returns a table whose itemName reads "Hearthstone" only AFTER AA.Unwrap.
-- So every field is laundered before it is compared.
--
-- === OR BY ID (2026-10-19, bug 9) =======================================
--
-- Owner: "we couldn't find HS from inv and walked to valley of trials". The
-- hearth step counted the stone BY ID (GetItemCount(6948) -> 1) and then asked
-- for it BY NAME, and a slot whose itemName does not read -- an item the client
-- has not cached, a name that will not launder -- is "not_found": the use was
-- refused, and after its retry window the step was passed and walked. A number
-- is matched against info.itemID, which is the item's identity. And for a
-- NAME, a slot with no readable itemName is named from its hyperlink
-- ("|h[Hearthstone]|h"), which the client fills in for every slot.
local function nameFromLink(link)
    if type(link) ~= "string" then return nil end
    local n = link:match("|h%[(.-)%]|h") or link:match("%[(.-)%]")
    if type(n) == "string" and n ~= "" then return n end
    return nil
end
function Actions:_FindItemInBags(itemName)
    local wantId = type(itemName) == "number" and itemName or nil
    if not wantId and (type(itemName) ~= "string" or itemName == "") then return nil end
    local want = (not wantId) and itemName:lower() or nil

    for bag = 0, 4 do
        local numSlots = 0
        pcall(function()
            if C_Container and C_Container.GetContainerNumSlots then
                numSlots = AA.UnwrapNum(C_Container.GetContainerNumSlots(bag)) or 0
            elseif GetContainerNumSlots then
                numSlots = AA.UnwrapNum(GetContainerNumSlots(bag)) or 0
            end
        end)

        for slot = 1, numSlots do
            local name, id, count
            pcall(function()
                if C_Container and C_Container.GetContainerItemInfo then
                    local info = C_Container.GetContainerItemInfo(bag, slot)
                    if type(info) ~= "table" then return end
                    local n = AA.Unwrap(info.itemName)
                    if type(n) == "string" and n ~= "" then name = n end
                    if not name then name = nameFromLink(AA.Unwrap(info.hyperlink)) end
                    id = AA.UnwrapNum(info.itemID)
                    count = AA.UnwrapNum(info.stackCount)
                elseif GetContainerItemInfo then
                    local _, cnt, _, _, _, _, _, _, _, iid = GetContainerItemInfo(bag, slot)
                    id = AA.UnwrapNum(iid)
                    count = AA.UnwrapNum(cnt)
                    if id and GetItemInfo then
                        local n = AA.Unwrap(GetItemInfo(id))
                        if type(n) == "string" then name = n end
                    end
                end
            end)
            if (wantId and id == wantId) or (want and name and name:lower() == want) then
                return bag, slot, { itemName = name, itemID = id, stackCount = count }
            end
        end
    end
    return nil
end

-- === ACTIONS =============================================================

-- V1 actions.lua:138. The gatherer's teas / Darkmoon Firewater / KP items all
-- come through here (script.lua:2983, :4663), and the header note at
-- script.lua:2373 is the contract: UseItem is NAME-based, UseItemByName under
-- the hood.
--
-- `name` may be an ITEM ID (a number): the bags are searched by id, and the
-- name UseItemByName wants is the slot's own (or C_Item.GetItemInfo's). With
-- no readable name at all, the slot itself is used -- see the end.
function Actions:UseItem(name)
    local ok, reason = self:_validate({ dead = true, casting = true, gcd = true })
    if not ok then return self:_fail("UseItem", name, reason) end

    local bag, slot, info = self:_FindItemInBags(name)
    if not bag then return self:_fail("UseItem", name, "not_found") end
    local byId = type(name) == "number"
    if byId then
        local n = info and info.itemName
        if type(n) ~= "string" then
            pcall(function()
                local f = GetItemInfo or (C_Item and C_Item.GetItemInfo)
                if not f then return end
                local v = AA.Unwrap(f(name))
                if type(v) == "string" and v ~= "" then n = v end
            end)
        end
        name = (type(n) == "string") and n or name
    end

    -- IsUsableItem returns a Secret boolean under restrictions; SafeBool's
    -- default is TRUE ("assume usable") because the use attempt is itself the
    -- real probe -- refusing on an unreadable flag would block a perfectly
    -- good item forever.
    if not AA.SafeBool(true, IsUsableItem, name) then
        return self:_fail("UseItem", name, "not_usable")
    end

    -- Item cooldown. V1 reads Unlock(GetItemCooldown, id) and compares OUTSIDE
    -- the pcall; both start and duration can be Secret numbers, so the compare
    -- is done here INSIDE the guard on laundered values.
    if info and info.itemID then
        local onCD = false
        pcall(function()
            -- GetItemCooldown is a plain global on this build (probed live
            -- 2026-08-01: type == "function"); C_Item is the newer home and is
            -- tried second so this survives either.
            -- classic_beta has NEITHER of those two as a bare global
            -- (measured 2026-10-13: _G.GetItemCooldown nil, C_Item's and
            -- C_Container's both functions answering 0, 0 for a ready
            -- hearthstone), so C_Container is the third home.
            local start, duration
            if GetItemCooldown then
                start, duration = GetItemCooldown(info.itemID)
            elseif C_Item and C_Item.GetItemCooldown then
                start, duration = C_Item.GetItemCooldown(info.itemID)
            elseif C_Container and C_Container.GetItemCooldown then
                start, duration = C_Container.GetItemCooldown(info.itemID)
            end
            start = AA.UnwrapNum(start)
            duration = AA.UnwrapNum(duration)
            onCD = (start ~= nil and duration ~= nil and start > 0 and duration > 0)
        end)
        if onCD then return self:_fail("UseItem", name, "on_cooldown") end
    end

    -- Movement gate: an item whose spell has a cast time cannot be used while
    -- moving. castTime is laundered INSIDE the pcall -- V1 shipped a bug here
    -- where a Secret escaping the guard threw out of UseItem entirely (see its
    -- comment at actions.lua:163). Unreadable -> 0 ("instant"), so the worst
    -- case is one missed movement gate, never a throw.
    local castTime = 0
    pcall(function()
        -- _G.GetItemSpell is nil on classic_beta; C_Item.GetItemSpell
        -- answered "Hearthstone", 8690 there (2026-10-13). With the bare
        -- call this pcall threw every time and the gate below never ran.
        local getSpell = GetItemSpell or (C_Item and C_Item.GetItemSpell)
        if not getSpell then return end
        local spellName, spellID = getSpell(name)
        if not (spellName or spellID) then return end
        if not (C_Spell and C_Spell.GetSpellInfo) then return end
        local spInfo = C_Spell.GetSpellInfo(spellID or spellName)
        castTime = (spInfo and AA.UnwrapNum(spInfo.castTime)) or 0
    end)
    if castTime > 0 and AA.IsMoving("player") then
        return self:_fail("UseItem", name, "moving")
    end

    -- === THE CALL HAS TO EXIST ==========================================
    --
    -- This was `Unlock(_G.UseItemByName, name)`. On classic_beta
    -- _G.UseItemByName is NIL (measured 2026-10-13; aa/core/engine_host.lua
    -- has the same reading and rebinds AA.Engine.protected.UseItemByName to
    -- Unlock(C_Item.UseItemByName) for it), and Unlock(nil, ...) does nothing
    -- and raises nothing. So every UseItem on that client logged "Used item",
    -- answered true, and used nothing -- the quest engine's hearthstone step
    -- "cast" three times in two minutes and walked each time (owner: "RXP is
    -- asking us to hearthstone, but instead it's doing the next task").
    --
    -- In order: the bare global through Unlock where there is one (the path
    -- every other client has always taken -- unchanged); else the engine's
    -- protected call (the one quest items and trinkets already go through on
    -- classic_beta); else C_Item's function through Unlock. None of them -> a
    -- failure that says so.
    local use, how
    local prot = AA.Engine and AA.Engine.protected
    if type(name) == "number" then
        -- AN ID WITH NO NAME TO CALL IT BY (bug 9): the slot found above is
        -- used, through Unlock -- C_Container.UseContainerItem is the call the
        -- quest engine's own quest-item use already makes on classic_beta.
        local C = Host.C_Container
        local fn = (C and type(C.UseContainerItem) == "function" and C.UseContainerItem)
            or (type(Host.UseContainerItem) == "function" and Host.UseContainerItem) or nil
        if fn then
            local okC, errC = pcall(function()
                if not (type(Host.Unlock) == "function") then
                    error("Host.Unlock unavailable")
                end
                return Host.Unlock(fn, bag, slot)
            end)
            if not okC then
                AA.Log:Error("Actions", "UseItem execution error: %s", tostring(errC))
                return self:_fail("UseItem", name, "execution_error")
            end
            AA.Log:Debug("Actions", "Used item: %s (bag %d slot %d)", tostring(name), bag, slot)
            AA.Events:Fire("ACTIONS_ITEM_USED", name)
            return true
        end
    end
    -- THE GLOBAL PATH ONLY WHERE THE CLIENT HAS THE GLOBAL (2026-11-20, classic_beta /
    -- NilName): Host.UseItemByName answers a function there anyway -- the unlocker's
    -- own UseItemByName, which calls the flat global this client lacks: "attempt to
    -- call a nil value" inside NnLua, six hearthstone tries from _vendorHearth, nothing
    -- used. Without the plain global the protected entry (rebound to
    -- Unlock(C_Item.UseItemByName) in engine_host.lua) is the call.
    if type(UseItemByName) == "function" and type(Host.UseItemByName) == "function" then
        use, how = Host.UseItemByName, "global"
    elseif type(prot) == "table" and type(prot.UseItemByName) == "function" then
        use, how = prot.UseItemByName, "protected"
    elseif Host.C_Item and type(Host.C_Item.UseItemByName) == "function" then
        use, how = Host.C_Item.UseItemByName, "C_Item"
    end
    if not use then
        AA.Log:Warn("Actions", "UseItem(%s): this client has no UseItemByName to call "
            .. "(not on AA.Engine.protected, C_Item or the client's globals), so the item was not used.",
            tostring(name))
        return self:_fail("UseItem", name, "no_api")
    end
    local ok2, err = pcall(function()
        -- The protected entry carries its own Unlock.
        if how ~= "protected" then
            if type(Host.Unlock) ~= "function" then error("Host.Unlock unavailable") end
            return Host.Unlock(use, name)
        end
        return use(name)
    end)
    if not ok2 then
        AA.Log:Error("Actions", "UseItem execution error: %s", tostring(err))
        return self:_fail("UseItem", name, "execution_error")
    end

    AA.Log:Debug("Actions", "Used item: %s", tostring(name))
    AA.Events:Fire("ACTIONS_ITEM_USED", name)
    return true
end

-- V1 actions.lua:196.
function Actions:UseSpell(name)
    local ok, reason = self:_validate({ dead = true, casting = true, gcd = true })
    if not ok then return self:_fail("UseSpell", name, reason) end

    if not AA.SafeBool(true, IsUsableSpell, name) then
        return self:_fail("UseSpell", name, "not_usable")
    end

    -- > 1.5s means a real cooldown rather than the GCD. AA.Spells is the
    -- compat shim (aa/core/compat.lua), which already launders start/duration.
    local onCD = false
    if AA.Spells and AA.Spells.GetCooldownRemaining then
        pcall(function() onCD = AA.Spells:GetCooldownRemaining(name) > 1.5 end)
    end
    if onCD then return self:_fail("UseSpell", name, "on_cooldown") end

    local castTime = 0
    pcall(function()
        if not (C_Spell and C_Spell.GetSpellInfo) then return end
        local spInfo = C_Spell.GetSpellInfo(name)
        castTime = (spInfo and AA.UnwrapNum(spInfo.castTime)) or 0
    end)
    if castTime > 0 and AA.IsMoving("player") then
        return self:_fail("UseSpell", name, "moving")
    end

    local ok2, err = pcall(function()
        if not (type(Host.Unlock) == "function" and type(Host.CastSpellByName) == "function") then
            error("Host.Unlock/CastSpellByName unavailable")
        end
        return Host.Unlock(Host.CastSpellByName, name)
    end)
    if not ok2 then
        AA.Log:Error("Actions", "UseSpell execution error: %s", tostring(err))
        return self:_fail("UseSpell", name, "execution_error")
    end

    AA.Log:Debug("Actions", "Used spell: %s", tostring(name))
    AA.Events:Fire("ACTIONS_SPELL_USED", name)
    return true
end

-- Collected mounts, split ground / flying. Shared by Mount() below and by the
-- flying-mount picker in the Settings panel, so there is ONE definition of
-- "which mounts does this character have".
--
-- PORTED FROM V1 engine/gui/panels/navigation.lua:1289 (_scanMounts) rather
-- than from actions.lua, because actions.lua's own by-name search re-walks the
-- journal on every call and V1 keeps the cached scan in the panel.
--
-- === THE ONE THING THAT IS NOT V1's, AND WHY =============================
--
-- V1 classifies a mount as flying by GetMountInfoByID's 13th return,
-- isForDragonriding. ON THIS BUILD THAT FLAG DOES NOT MEAN "CAN FLY".
-- Measured live 2026-08-01: of 1626 mounts in the journal only ELEVEN carry it,
-- and this 286-mount character owns none of them -- so V1's classifier produced
-- an EMPTY flying list and fell through to "use the ground list for both",
-- which would offer the Chauffeured Mechano-Hog as a flying mount.
--
-- mountTypeID (GetMountInfoExtraByID's 5th return) is the real classifier.
-- Measured distribution over this character's 286 collected mounts, with a
-- named sample for each so the mapping is evidence rather than folklore:
--
--     230 x162  ground        (the bulk)
--     231 x2    water surface (Riding Turtle, Sea Turtle)
--     241 x4    AQ battle tanks, ground and instance-only
--     254 x2    underwater    (Subdued Seahorse, Great Sea Ray)
--     284 x2    chauffeur     (Chauffeured Mechano-Hog)
--     402 x9    dragonriding  (Highland Drake, Winding Slitherdrake)
--     424 x104  flying        (Golden Gryphon, Ebon Gryphon)
--     436 x1    Depthstalker  -- NOT treated as flying; one sample is not a
--                                classification, and guessing wrong here
--                                summons a mount that cannot get off the floor
--
-- So flying = { 402, 424 }. isForDragonriding is kept as a SECONDARY signal
-- (an unrecognised future type that carries it is still flying), and V1's
-- "empty flying list -> use ground" fallback is kept behind both, because
-- offering nothing at all is the one outcome with no way out for the user.
local FLYING_MOUNT_TYPES = { [402] = true, [424] = true }

-- Cached, because C_MountJournal.GetMountIDs is 1626 entries and the picker
-- refreshes on every keystroke. Mounts(true) drops it.
local mountCache

function Actions:Mounts(refresh)
    if refresh then mountCache = nil end
    if mountCache then return mountCache end

    local ground, flying = {}, {}
    local ids
    pcall(function()
        if C_MountJournal and C_MountJournal.GetMountIDs then
            ids = C_MountJournal.GetMountIDs()
        end
    end)
    if type(ids) ~= "table" then return { ground = ground, flying = flying } end

    for i = 1, #ids do
        local mountID = AA.UnwrapNum(ids[i])
        if mountID then
            local name, icon, collected, dragonriding
            pcall(function()
                local n, _, ic, _, _, _, _, _, _, _, isCollected, _, isForDragonriding =
                    C_MountJournal.GetMountInfoByID(mountID)
                n = AA.Unwrap(n)
                if type(n) == "string" then name = n end
                icon = AA.UnwrapNum(ic)
                collected = (isCollected ~= nil) and (AA.Unwrap(isCollected) and true or false) or false
                dragonriding = (isForDragonriding ~= nil) and (AA.Unwrap(isForDragonriding) and true or false) or false
            end)
            if collected and name then
                local mountType
                pcall(function()
                    if not C_MountJournal.GetMountInfoExtraByID then return end
                    local _, _, _, _, mt = C_MountJournal.GetMountInfoExtraByID(mountID)
                    mountType = AA.UnwrapNum(mt)
                end)
                local entry = { name = name, mountID = mountID, icon = icon,
                                mountType = mountType }
                ground[#ground + 1] = entry
                if (mountType and FLYING_MOUNT_TYPES[mountType]) or dragonriding then
                    flying[#flying + 1] = entry
                end
            end
        end
    end

    table.sort(ground, function(a, b) return a.name < b.name end)
    table.sort(flying, function(a, b) return a.name < b.name end)
    if #flying == 0 then flying = ground end

    mountCache = { ground = ground, flying = flying }
    return mountCache
end

-- V1 actions.lua:255. `name` nil summons a random favourite (mount id 0).
function Actions:Mount(name)
    local ok, reason = self:_validate({ dead = true, casting = true, gcd = true,
                                        no_combat = true, outdoors = true })
    if not ok then return self:_fail("Mount", name, reason) end
    if AA.IsMounted() then return self:_fail("Mount", name, "already_mounted") end

    local mountID = 0
    if name then
        local found
        local all = self:Mounts()
        for _, list in ipairs({ all.flying, all.ground }) do
            for i = 1, #list do
                if list[i].name == name then found = list[i].mountID break end
            end
            if found then break end
        end
        if not found then return self:_fail("Mount", name, "not_found") end
        mountID = found
    end

    return self:MountById(mountID, name)
end

-- Summon a KNOWN mount id. Split out of Mount(name) because navigation
-- summons by the id stored in nav.flying_mount_id and has no name to search
-- for -- V1's navigation.lua:3160 calls C_MountJournal.SummonByID directly for
-- exactly that reason. Same validation either way.
function Actions:MountById(mountID, label)
    mountID = tonumber(mountID)
    if not mountID or mountID < 0 then
        return self:_fail("Mount", label, "bad_mount_id")
    end

    local ok, reason = self:_validate({ dead = true, no_combat = true, outdoors = true })
    if not ok then return self:_fail("Mount", label, reason) end
    if AA.IsMounted() then return self:_fail("Mount", label, "already_mounted") end

    local ok2, err = pcall(function()
        if not (Host.C_MountJournal and Host.C_MountJournal.SummonByID) then
            error("C_MountJournal.SummonByID unavailable")
        end
        if type(Host.Unlock) ~= "function" then error("Host.Unlock unavailable") end
        return Host.Unlock(Host.C_MountJournal.SummonByID, mountID)
    end)
    if not ok2 then
        AA.Log:Error("Actions", "Mount execution error: %s", tostring(err))
        return self:_fail("Mount", label, "execution_error")
    end

    AA.Log:Debug("Actions", "Summoned mount %s (id=%d)", tostring(label or "random"), mountID)
    AA.Events:Fire("ACTIONS_MOUNTED", label or "random")
    return true
end

-- V1 actions.lua:318. The gatherer calls this before interacting with a node
-- it has to be dismounted for (script.lua:4644).
function Actions:Dismount()
    if not AA.IsMounted() then return self:_fail("Dismount", nil, "not_mounted") end

    local ok, err = pcall(function()
        if not (type(Host.Unlock) == "function" and type(Host.Dismount) == "function") then
            error("Host.Unlock/Dismount unavailable")
        end
        return Host.Unlock(Host.Dismount)
    end)
    if not ok then
        AA.Log:Error("Actions", "Dismount execution error: %s", tostring(err))
        return self:_fail("Dismount", nil, "execution_error")
    end

    AA.Log:Debug("Actions", "Dismounted")
    AA.Events:Fire("ACTIONS_DISMOUNTED")
    return true
end

-- Resurrect at the corpse. Ported from V1 (engine/systems/actions.lua:380) for
-- aa/systems/recovery.lua, which is the only caller.
--
-- Both preconditions are real, not defensive noise. Firing this while ALIVE is
-- a no-op that the recovery loop would then read as "issued, waiting" and sit
-- on; firing it while a resurrection timer is already counting down fights the
-- timer rather than the corpse. Neither has a useful failure signal of its own,
-- which is why the caller carries a re-issue latch instead of trusting a return.
function Actions:RetrieveCorpse()
    if not AA.SafeBool(true, UnitIsDeadOrGhost, "player") then
        return self:_fail("RetrieveCorpse", nil, "not_dead")
    end

    -- A TIMER THAT READS 0 S IS NO TIMER (2026-11-20, Forever, live): ResurrectHasTimer()
    -- stayed true on a ghost 1 yd from its body with GetCorpseRecoveryDelay() at 0, and
    -- every retrieve failed "has_timer" for minutes -- a direct RetrieveCorpse worked at
    -- once. Only a readable delay above 0 (or an unreadable one) refuses now.
    if ResurrectHasTimer and ResurrectHasTimer() then
        local delay
        pcall(function() delay = AA.UnwrapNum(GetCorpseRecoveryDelay()) end)
        if not (type(delay) == "number" and delay <= 0) then
            return self:_fail("RetrieveCorpse", nil, "has_timer")
        end
    end

    local ok, err = pcall(function()
        if not (type(Host.Unlock) == "function" and type(Host.RetrieveCorpse) == "function") then
            error("Host.Unlock/RetrieveCorpse unavailable")
        end
        return Host.Unlock(Host.RetrieveCorpse)
    end)
    if not ok then
        AA.Log:Error("Actions", "RetrieveCorpse execution error: %s", tostring(err))
        return self:_fail("RetrieveCorpse", nil, "execution_error")
    end

    AA.Log:Info("Actions", "Corpse retrieved, resurrecting.")
    AA.Events:Fire("ACTIONS_CORPSE_RETRIEVED")
    return true
end

AA.Actions = Actions
return Actions
