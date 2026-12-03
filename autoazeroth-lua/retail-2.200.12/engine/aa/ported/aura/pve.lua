-- PORTED TO AA -- aa/ported/aura/pve.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/pve.lua.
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

local pairs = pairs
local auraRemains_2 = AA.auraRemains
local auraUptime = AA.auraUptime

local function getPveDebuffs()
    return AA.GetList("pve_debuffs") or {}
end

local function processPvEDebuffs(auraData, pveCache, unit, isDebuff)
    if not isDebuff or not AA.pve then
        return
    end

    local spellId = auraData[10]
    local debuffData = getPveDebuffs()[spellId]

    if debuffData then
        pveCache[spellId] = {
            auraData = auraData,
            type = debuffData.type
        }
    end
end

AA.processPvEDebuffs = processPvEDebuffs

local function scanForPvEDebuffs()
    if not AA.pve then
        return false
    end

    local threshold = AA.delays.human.now
    local target
    local spellName
    local spellID
    local debuffType
    local startTime
    local endTime
    local auraData  -- Add this to capture auraData

    AA.fgroup.loop(function(friend)
        if friend.dist > AA.player.range() then
            return
        end

        local cache = AA.getAuraCache(friend)
        if not cache or not cache.pve then
            return
        end

        for foundSpellID, debuffInfo in pairs(cache.pve) do
            local foundAuraData = debuffInfo.auraData
            -- Choose the first valid debuff encountered; no ranking/priority needed
            if not target then
                local valid = true

                local duration = foundAuraData[5]
                local expirationTime = foundAuraData[6]
                local uptime = auraUptime(foundAuraData)
                
                if uptime < threshold then
                    valid = false
                end

                if valid then
                    target = friend
                    spellID = foundSpellID
                    spellName = foundAuraData[1]
                    debuffType = debuffInfo.type
                    startTime = expirationTime - duration
                    endTime = expirationTime
                    auraData = foundAuraData

                    -- Cap using remains only; startTime can stay 0 for permanents
                    local auraRemains = auraRemains_2(foundAuraData)
                    if auraRemains > 30 then
                        endTime = AA.time + 10
                    end
                end
            end
        end
    end)

    if not target then
        return false
    end

    -- Get debuff info from list for damage data
    local debuffData = getPveDebuffs()[spellID]
    local damageInfo
    local caster = AA.GetObjectWithRef(auraData[7])

    local totalDuration = endTime - startTime
    if debuffData and debuffData.hasDamage then
        -- For debuffs, duration is the total duration of the debuff effect (already capped)

        -- Derive isTrash from the aura caster when possible; fallback to AA.target, else true
        local casterLevel = caster and caster.level or nil
        local computedIsTrash
        if casterLevel ~= nil then
            computedIsTrash = (casterLevel ~= -1)
        elseif AA.target and AA.target.enemy then
            computedIsTrash = (AA.target.level ~= -1)
        else
            computedIsTrash = true
        end

        -- Get stack count from aura data (3rd element)
        local stacks = auraData[3] or 1
        
        -- Apply stack multiplier if debuff uses stacks
        local stackMultiplier = 1
        if debuffData.stacks and stacks > 0 then
            stackMultiplier = stacks
        end

        damageInfo = {
            damage = (debuffData.damageInitial or 0),
            damageTick = (debuffData.damageTick or 0) * stackMultiplier,
            damageTicks = debuffData.damageTicks,
            damageType = debuffData.damage or "magic",
            isBleed = debuffData.isBleed or false,
            isAoE = false,
            damageTime = startTime,
            duration = totalDuration,
            isTrash = computedIsTrash,
            stacks = stacks,
        }
    end

    -- Calculate prepare time expiry (first 25% of debuff duration)
    local quarterDuration = startTime + (totalDuration * 0.25)
    local prepareTimeExpiry = quarterDuration > AA.time and quarterDuration or math.huge

    AA.debug.pve("[PVE DEBUFF] Detected PvE debuff: " .. spellName .. " on " .. target.name .. ". Type: " .. tostring(debuffType))
    return {
        target = target,
        enemy = caster, -- The enemy unit that applied the debuff
        spellID = spellID,
        spellName = spellName,
        aoe = debuffType == "aoe",
        startTime = startTime,
        endTime = endTime,
        remains = auraRemains_2(auraData),
        prepareTime = startTime, -- When to start preparing defenses (same as debuff application)
        prepareTimeExpiry = prepareTimeExpiry, -- Window for defensive preparation (25% of duration)
        damageInfo = damageInfo
    }
end

AA.PveDebuffs = AA.cch:new(5, scanForPvEDebuffs)
AA.pveDebuffs = AA.PveDebuffs
AA.PvEDebuffs = AA.PveDebuffs
AA.PVEDebuffs = AA.PveDebuffs

-- Get all PvE debuffs (for tracer and other systems that need all debuffs)
local function scanAllPvEDebuffs()
    if not AA.pve then
        return {}
    end

    local threshold = AA.delays.human.now
    local allDebuffs = {}

    AA.fgroup.loop(function(friend)
        if friend.dist > AA.player.range() then
            return
        end

        local cache = AA.getAuraCache(friend)
        if not cache or not cache.pve then
            return
        end

        for foundSpellID, debuffInfo in pairs(cache.pve) do
            local auraData = debuffInfo.auraData
            local debuffType = debuffInfo.type

            local valid = true

            -- Use centralized helpers for time math
            local duration = auraData[5]
            local expirationTime = auraData[6]
            local debuffRemains = auraRemains_2(auraData)
            local uptime = auraUptime(auraData)
            
            if uptime < threshold then
                valid = false
            end

            if valid then
                -- Calculate start/end times and cap using remains; startTime can be 0 for permanents
                local debuffStartTime = expirationTime - duration
                local debuffEndTime = expirationTime
                if debuffRemains > 30 then
                    debuffEndTime = AA.time + 10
                end

                -- Get debuff info from list for damage data
                local debuffData = getPveDebuffs()[foundSpellID]
                -- Calculate total duration first (needed for prepareTime calculation)
                local totalDuration = debuffEndTime - debuffStartTime

                local damageInfo
                local caster = AA.GetObjectWithRef(auraData[7])
                if debuffData and debuffData.hasDamage then
                    -- Derive isTrash from the aura caster when possible; fallback to AA.target, else true
                    local casterLevel = caster and caster.level or nil
                    local computedIsTrash
                    if casterLevel ~= nil then
                        computedIsTrash = (casterLevel ~= -1)
                    elseif AA.target and AA.target.enemy then
                        computedIsTrash = (AA.target.level ~= -1)
                    else
                        computedIsTrash = true
                    end

                    -- Get stack count from aura data (3rd element)
                    local stacks = auraData[3] or 1
                    
                    -- Apply stack multiplier if debuff uses stacks
                    local stackMultiplier = 1
                    if debuffData.stacks and stacks > 0 then
                        stackMultiplier = stacks
                    end

                    damageInfo = {
                        damage = (debuffData.damageInitial or 0),
                        damageTick = (debuffData.damageTick or 0) * stackMultiplier,
                        damageTicks = debuffData.damageTicks,
                        damageType = debuffData.damage or "magic",
                        isBleed = debuffData.isBleed or false,
                        isAoE = false,
                        damageTime = debuffStartTime,
                        duration = totalDuration,
                        isTrash = computedIsTrash,
                        stacks = stacks,
                    }
                end

                -- Calculate prepare time expiry (first 25% of debuff duration)
                local quarterDuration = debuffStartTime + (totalDuration * 0.25)
                local prepareTimeExpiry = quarterDuration > AA.time and quarterDuration or math.huge

                table.insert(allDebuffs, {
                    target = friend,
                    enemy = caster, -- The enemy unit that applied the debuff
                    spellID = foundSpellID,
                    spellName = auraData[1],
                    aoe = debuffType == "aoe",
                    remains = debuffRemains,
                    startTime = debuffStartTime,
                    endTime = debuffEndTime,
                    prepareTime = debuffStartTime, -- When to start preparing defenses (same as debuff application)
                    prepareTimeExpiry = prepareTimeExpiry, -- Window for defensive preparation (25% of duration)
                    damageInfo = damageInfo
                })
            end
        end
    end)

    return allDebuffs
end

local pveDebuffsAllCached = AA.cch:new(3, scanAllPvEDebuffs)
AA.PveDebuffsAll = pveDebuffsAllCached
AA.pveDebuffsAll = AA.PveDebuffsAll
AA.PvEDebuffsAll = AA.PveDebuffsAll
AA.PVEDebuffsAll = AA.PveDebuffsAll
