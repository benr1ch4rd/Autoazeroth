-- PORTED TO AA -- aa/ported/pve/dbm-bars.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/pve/dbm-bars.lua.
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

-- Helper functions to get spell lists
local function getPartyDamageSpells()
    return AA.GetList("party_damage") or {}
end

local function getTankBusterSpells()
    return AA.GetList("tank_busters") or {}
end

local function getPveDebuffs()
    return AA.GetList("pve_debuffs") or {}
end

local function extractGUIDFromBarID(barID)
    return barID:match("Creature%-%d%-%d+%-%d+%-%d+%-%d+%-%x+")
end

local function createStableBarID(barID, spellID)
    local enemy = AA.GetObjectWithGUID(extractGUIDFromBarID(barID))
    if not enemy or not enemy.exists or not enemy.guid then
        return spellID
    end
    return spellID .. "-" .. (enemy.guid)
end

local function getSpellByBarID(barID)
    if type(barID) ~= "string" then return nil end
    local spellID = barID:match("^Timer(%d+)")
    if spellID then
        local spellIdNum = tonumber(spellID)

        -- First check party damage list
        local partyDamageList = getPartyDamageSpells()
        local spellInfo = partyDamageList[spellIdNum]
        local spellType = "party"

        -- If not found, check tank busters list
        if not spellInfo then
            local tankBusterList = getTankBusterSpells()
            spellInfo = tankBusterList[spellIdNum]
            spellType = "tank"
        end

        -- If spell found in either list, prepare the data
        if spellInfo then
            local enemyGUID = extractGUIDFromBarID(barID)
            local enemy = AA.GetObjectWithGUID(enemyGUID)

            -- Check if we can get tick damage info from pve_debuffs list
            local tickDamageInfo
            local debuffSpellID = spellInfo.associatedDebuff or spellIdNum

            -- Use debuffSpellID to check pve_debuffs
            local pveDebuffInfo = getPveDebuffs()[debuffSpellID]
            if pveDebuffInfo then
                tickDamageInfo = {
                    damageTick = pveDebuffInfo.damageTick,
                    damageTicks = pveDebuffInfo.damageTicks
                }
            else
                -- Not in pve_debuffs, use tick data from party_damage/tank_buster if available
                tickDamageInfo = {
                    damageTick = spellInfo.damageTick,
                    damageTicks = spellInfo.damageTicks
                }
            end

            -- Create explicit bar spell info with only the fields we need
            local barSpellInfo = {
                name = AA.dep.GetSpellInfo(spellIdNum),
                enemy = enemy,
                spellID = spellIdNum,
                type = spellType,

                -- Timing/delay fields
                delay = spellInfo.delay or 0,
                instant = spellInfo.instant or false,
                duration = spellInfo.duration, -- Only for instant spells

                -- Damage fields
                hasDamage = spellInfo.hasDamage or false,
                damageInitial = spellInfo.damageInitial,
                damage = spellInfo.damage, -- Damage type (physical/magic/mixed)
                damageTick = tickDamageInfo and tickDamageInfo.damageTick or nil,
                damageTicks = tickDamageInfo and tickDamageInfo.damageTicks or nil,

                -- Movement flag
                move = spellInfo.move or false,

                -- Track if this spell creates a debuff
                associatedDebuff = spellInfo.associatedDebuff
            }

            return barSpellInfo
        end
    end
    return nil
end

local gracePeriod = 3
local scan = function()
    if not DBM or not DBT then
        return
    end

    if AA.saved.pve_integration ~= "dbm" then
        if DBM then
            DBM.Options.DebugMode = false
        end
        return
    end

    if AA.instanceType2 == AA.id.instance.PARTY or AA.instanceType2 == AA.id.instance.RAID then
        DBM.Options.DebugMode = true
        DBM.Options.DebugLevel = 2
    else
        DBM.Options.DebugMode = false
        return
    end

    if not AA.player.combat then
        for barID, _ in pairs(activeBars) do
            activeBars[barID] = nil
        end
        return
    end

    local foundBarIDs = {}

    for bar in pairs(DBT.bars) do
        local spellData = getSpellByBarID(bar.id)

        if spellData then
            local stableID = createStableBarID(bar.id, spellData.spellID)

            foundBarIDs[stableID] = true
            
            -- Calculate delay including cast time for non-instant spells
            local baseDelay = (spellData.delay or 0) + 1
            local castTimeDelay = 0
            
            if not spellData.instant then
                -- Add cast time to delay for casted spells
                castTimeDelay = AA.castTime(spellData.spellID, true) or 0
            end
            
            local totalDelay = baseDelay + castTimeDelay
            local damageTime = AA.time + bar.timer + totalDelay - AA.buffer
            local existing = activeBars[stableID]

            if not existing then
                local enemyTTD = spellData.enemy and spellData.enemy.ttd or 100
                if bar.timer >= 1 and enemyTTD > bar.timer + 3 then
                    -- Calculate prepareTime based on spell properties
                    local prepareTime = math.huge  -- Default: no prepare time

                    if spellData.instant and spellData.hasDamage and spellData.damageInitial then
                        -- For instant spells with initial damage, prepare 1 GCD before damage
                        prepareTime = damageTime - AA.gcd
                    end
                    -- For non-instant spells, we don't set prepareTime from DBM bars
                    -- The combat log events will handle these more accurately

                    activeBars[stableID] = {
                        type = spellData.type,
                        enemy = spellData.enemy,
                        spellID = spellData.spellID,
                        spellName = spellData.name,
                        originalBarID = bar.id,
                        prepareTime = prepareTime,
                        -- Expire the prepare window at the predicted damage time when present
                        prepareTimeExpiry = (prepareTime < math.huge) and damageTime or math.huge,
                        damageTime = damageTime,
                        startTime = prepareTime < math.huge and prepareTime or AA.time, -- Use prepareTime if available
                        endTime = damageTime + gracePeriod, -- Damage time + grace period
                        graceTime = damageTime + gracePeriod,
                        expired = false,

                        -- Include spell properties for other systems
                        instant = spellData.instant,
                        move = spellData.move
                    }
                    AA.debug.pve("[DBM] Detected " .. spellData.type .. " bar: " .. spellData.name ..
                            " | Timer: " .. string.format("%.1f", bar.timer + totalDelay) .. "s" ..
                            (spellData.instant and " (instant)" or (castTimeDelay > 0 and string.format(" (%.1fs cast)", castTimeDelay) or "")) ..
                            (prepareTime < math.huge and " | Prepare: " .. string.format("%.1f", prepareTime - AA.time) .. "s" or ""))
                end
            else
                local currentTime = AA.time
                local inPreDamageGrace = currentTime > existing.damageTime - gracePeriod and currentTime < existing.damageTime
                local inPostDamageGrace = currentTime >= existing.damageTime and currentTime < existing.graceTime

                local timeDiff = math.abs(damageTime - existing.damageTime)

                if (inPreDamageGrace or inPostDamageGrace) and timeDiff > 5 then
                    AA.debug.pve("[DBM] In grace period for " .. spellData.name)
                else
                    existing.damageTime = damageTime
                    existing.endTime = damageTime + gracePeriod
                    existing.graceTime = damageTime + gracePeriod
                    existing.expired = false
                    -- Keep prepareTime as initially set; update expiry to track the new damageTime when relevant
                    if existing.prepareTime and existing.prepareTime < math.huge then
                        existing.prepareTimeExpiry = damageTime
                    else
                        existing.prepareTimeExpiry = existing.prepareTimeExpiry or math.huge
                    end
                    -- Don't update startTime, keep the original
                end
            end
        end
    end

    for stableID, barData in pairs(activeBars) do
        local enemy = barData.enemy
        if enemy and enemy.exists and enemy.dead then
            activeBars[stableID] = nil
            AA.debug.pve("[DBM] Cleared dead enemy bar " .. (barData.spellName or stableID))
        else
            if not foundBarIDs[stableID] then
                if not barData.expired then
                    barData.expired = true
                else
                    if AA.time > barData.graceTime then
                        activeBars[stableID] = nil
                        AA.debug.pve("[DBM] Grace period ended, removing " .. (barData.spellName or stableID))
                    end
                end
            end
        end
    end
end

AA.onTick(function()
    scan()
end, true)

AA.checkDBM = function(type)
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

AA.checkDBMAll = function(type)
    local bars = {}
    for _, barData in pairs(activeBars) do
        if not type or barData.type == type then
            table.insert(bars, barData)
        end
    end
    return bars
end
