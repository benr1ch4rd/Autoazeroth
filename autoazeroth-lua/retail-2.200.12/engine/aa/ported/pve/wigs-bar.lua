-- PORTED TO AA -- aa/ported/pve/wigs-bar.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/pve/wigs-bar.lua.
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

local activeBars = {}

local function getPartyDamageSpells()
    return AA.GetList("party_damage") or {}
end

local function getTankBusterSpells()
    return AA.GetList("tank_busters") or {}
end

local function getPveDebuffs()
    return AA.GetList("pve_debuffs") or {}
end

local function getEnemyFromGUID(guid)
    if not guid then
        return nil
    end

    local enemy = AA.GetObjectWithGUID(guid)
    if enemy and enemy.enemy then
        return enemy
    end

    return nil
end

local function getSpellData(spellID)
    if not spellID or type(spellID) ~= "number" then
        return nil
    end

    local partyDamageList = getPartyDamageSpells()
    local spellInfo = partyDamageList[spellID]
    local spellType = "party"

    if not spellInfo then
        local tankBusterList = getTankBusterSpells()
        spellInfo = tankBusterList[spellID]
        spellType = "tank"
    end

    if spellInfo then
        local tickDamageInfo
        local debuffSpellID = spellInfo.associatedDebuff or spellID

        local pveDebuffInfo = getPveDebuffs()[debuffSpellID]
        if pveDebuffInfo then
            tickDamageInfo = {
                damageTick = pveDebuffInfo.damageTick,
                damageTicks = pveDebuffInfo.damageTicks
            }
        else
            tickDamageInfo = {
                damageTick = spellInfo.damageTick,
                damageTicks = spellInfo.damageTicks
            }
        end

        local barSpellInfo = {
            name = AA.dep.GetSpellInfo(spellID),
            spellID = spellID,
            type = spellType,

            delay = spellInfo.delay or 0,
            instant = spellInfo.instant or false,
            duration = spellInfo.duration,

            hasDamage = spellInfo.hasDamage or false,
            damageInitial = spellInfo.damageInitial,
            damage = spellInfo.damage,
            damageTick = tickDamageInfo and tickDamageInfo.damageTick or nil,
            damageTicks = tickDamageInfo and tickDamageInfo.damageTicks or nil,

            move = spellInfo.move or false,

            associatedDebuff = spellInfo.associatedDebuff
        }

        return barSpellInfo
    end

    return nil
end

local gracePeriod = 3

local function processSpellBar(spellID, time, enemy, npcId, barID)
    local spellData = getSpellData(spellID)
    if not spellData then
        return
    end

    spellData.enemy = enemy
    spellData.npcId = npcId
    local stableID = barID

    local baseDelay = spellData.delay or 0
    local castTimeDelay = 0

    if not spellData.instant then
        castTimeDelay = AA.castTime(spellData.spellID, true) or 0
    end

    local totalDelay = baseDelay + castTimeDelay
    local damageTime = AA.time + time + totalDelay - AA.buffer

    local enemyTTD = spellData.enemy and spellData.enemy.ttd or 100

    AA.debug.pve(string.format("[BigWigs] processSpellBar checks | Time: %.1f | TTD: %.1f | TTD > time+3? %s (%.1f > %.1f)",
            time, enemyTTD, tostring(enemyTTD > time + 3), enemyTTD, time + 3))

    if time >= 1 and enemyTTD > time + 3 then
        local prepareTime = math.huge

        if spellData.instant and spellData.hasDamage and spellData.damageInitial then
            prepareTime = damageTime - AA.gcd
        end

        activeBars[stableID] = {
            type = spellData.type,
            enemy = spellData.enemy,
            npcId = spellData.npcId,
            spellID = spellData.spellID,
            spellName = spellData.name,
            prepareTime = prepareTime,
            prepareTimeExpiry = (prepareTime < math.huge) and damageTime or math.huge,
            damageTime = damageTime,
            startTime = prepareTime < math.huge and prepareTime or AA.time,
            endTime = damageTime + gracePeriod,
            graceTime = damageTime + gracePeriod,

            instant = spellData.instant,
            move = spellData.move
        }

        local source = spellData.enemy and "[Enemy: " .. (spellData.enemy.name or "Unknown") .. "]" or "[Boss Bar]"
        AA.debug.pve("[BigWigs] " .. source .. " Detected " .. spellData.type .. " bar: " .. spellData.name ..
                " | Timer: " .. string.format("%.1f", time + totalDelay) .. "s" ..
                (spellData.instant and " (instant)" or (castTimeDelay > 0 and string.format(" (%.1fs cast)", castTimeDelay) or "")) ..
                (prepareTime < math.huge and " | Prepare: " .. string.format("%.1f", prepareTime - AA.time) .. "s" or ""))
    end
end

local function onBarCreated(event, plugin, bar, module, key, text, time, icon, isApprox)
    if not key or type(key) ~= "number" then
        AA.debug.pve(string.format("[BigWigs] Ignoring bar - invalid key type: %s (value: %s)", type(key), tostring(key)))
        return
    end

    local npcId = nil
    if module and module.enableMobs then
        for id, _ in pairs(module.enableMobs) do
            npcId = id
            break
        end
    end

    if not npcId then
        AA.debug.pve(string.format("[BigWigs] Skipping bar for spell %d - no NPC ID found in module", key))
        return
    end

    local barID = tostring(bar)
    processSpellBar(key, time, nil, npcId, barID)
end

local function onBarStopped(event, bar)
    local barID = tostring(bar)
    local wasTracked = activeBars[barID] ~= nil
    AA.debug.pve(string.format("[BigWigs] Bar stopped | Was tracked: %s", tostring(wasTracked)))
    activeBars[barID] = nil
end

local function onNameplateStart(event, module, guid, key, length, customIconOrText)
    if not key or type(key) ~= "number" then
        return
    end

    if not guid then
        return
    end

    local duration, fullDuration
    if type(length) == "table" then
        duration = length[1]
        fullDuration = length[2]
    else
        duration = length
        fullDuration = length
    end

    local nameplateBarID = "nameplate-" .. guid .. "-" .. key
    local enemy = getEnemyFromGUID(guid)
    if enemy then
        processSpellBar(key, duration, enemy, nil, nameplateBarID)
    end
end

local function onNameplateStop(event, module, guid, key, text)
    local nameplateBarID = "nameplate-" .. guid .. "-" .. key
    local wasTracked = activeBars[nameplateBarID] ~= nil
    AA.debug.pve(string.format("[BigWigs] Nameplate stopped | GUID: %s | SpellID: %s | Was tracked: %s",
            tostring(guid), tostring(key), tostring(wasTracked)))
    activeBars[nameplateBarID] = nil
end

local function onNameplateClear(event, module, guid)
    local removedCount = 0
    for stableID, barData in pairs(activeBars) do
        if barData.enemy and barData.enemy.guid == guid then
            activeBars[stableID] = nil
            removedCount = removedCount + 1
        end
    end

    if removedCount > 0 then
        AA.debug.pve(string.format("[BigWigs] Nameplate cleared | GUID: %s | Removed %d bars",
                tostring(guid), removedCount))
    end
end

local initialized = false
local candy
local handler = {}

local scan = function()
    if not BigWigsLoader then
        return
    end

    if AA.saved.pve_integration ~= "bigwigs" then
        return
    end

    if not initialized then
        candy = LibStub and LibStub("LibCandyBar-3.0", true)
        if candy then
            BigWigsLoader.RegisterMessage(handler, "BigWigs_BarCreated", onBarCreated)
            candy.RegisterCallback(handler, "LibCandyBar_Stop", onBarStopped)
            BigWigsLoader.RegisterMessage(handler, "BigWigs_StartNameplate", onNameplateStart)
            BigWigsLoader.RegisterMessage(handler, "BigWigs_StopNameplate", onNameplateStop)
            BigWigsLoader.RegisterMessage(handler, "BigWigs_ClearNameplate", onNameplateClear)
            AA.debug.pve("[BigWigs] Bar & Nameplate tracking initialized")
            initialized = true
        end
    end

    for stableID, barData in pairs(activeBars) do
        if not barData.enemy and barData.npcId then
            barData.enemy = AA.enemies.find(function(e)
                return e.id == barData.npcId
            end)
        end

        if not barData.enemy and barData.npcId and (AA.time - barData.startTime) > 3 then
            activeBars[stableID] = nil
            AA.debug.pve(string.format("[BigWigs] Removed bar - no enemy found after 3s for NPC ID %d (spell: %s)",
                barData.npcId, barData.spellName or "unknown"))
        end

        local enemy = barData.enemy
        if enemy and enemy.exists and enemy.dead then
            activeBars[stableID] = nil
            AA.debug.pve("[BigWigs] Cleared dead enemy bar " .. (barData.spellName or stableID))
        elseif AA.time > barData.graceTime then
            activeBars[stableID] = nil
            AA.debug.pve("[BigWigs] Grace period ended, removing " .. (barData.spellName or stableID))
        end
    end
end

AA.onTick(function()
    scan()
end, true)

AA.checkBigWigs = function(type)
    local closestBar
    local smallestDiff = math.huge
    for _, barData in pairs(activeBars) do
        if barData.type == type then
            local diff = barData.damageTime - AA.time
            if diff < smallestDiff then
                smallestDiff = diff
                closestBar = barData
            end
        end
    end
    return closestBar
end

AA.checkBigWigsAll = function(type)
    local bars = {}
    for _, barData in pairs(activeBars) do
        if not type or barData.type == type then
            table.insert(bars, barData)
        end
    end
    return bars
end
