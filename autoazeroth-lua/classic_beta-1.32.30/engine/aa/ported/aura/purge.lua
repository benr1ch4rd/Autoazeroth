-- PORTED TO AA -- aa/ported/aura/purge.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/purge.lua.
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

local pairs, ipairs = pairs, ipairs
local tostring = tostring
local auraRemains = AA.auraRemains
local auraUptime = AA.auraUptime

local function getPurgeSchoolIndex()
    local listVar = AA.pvp and "pvp_purge" or "pve_purge"
    return AA.GetList(listVar).bySchool
end

local function processPurge(auraData, purgeCache, unit, isDebuff)
    if isDebuff then
        return
    end

    local spellId = auraData[10]
    local schools = { "magic", "enrage" }
    local bySchool = getPurgeSchoolIndex()

    for _, school in ipairs(schools) do
        local schoolIndex = bySchool and bySchool[school]
        local cfg = schoolIndex and schoolIndex[spellId]
        if cfg then
            if not purgeCache[school] then
                purgeCache[school] = {}
            end

            local rank = (type(cfg) == "table" and cfg.rank) or 101
            local typ = (type(cfg) == "table" and cfg.type) or "other"
            local hp = (type(cfg) == "table" and cfg.hp) or nil

            purgeCache[school][spellId] = {
                auraData = auraData,
                rank = rank,
                type = typ,
                hp = hp,
                unit = unit
            }
        end
    end
end

AA.processPurge = processPurge

local purge = AA.cch:new(5, function(school)
    local target
    local spellID
    local spellName
    local purgeType
    local rank = 101
    local remains = 0

    local baseDelay = AA.Setting("misc_purge_uptime_delay", 0.6)
    local delay = AA.delay(baseDelay - 0.1, baseDelay + 0.1).now
    local remainsThreshold = 2 + AA.buffer
    if AA.player.castID == AA.id.spell.MASS_DISPEL then
        remainsThreshold = AA.player.castRemains + AA.buffer
    end

    AA.enemies.loop(function(enemy)
        if enemy.dead or enemy.dist > AA.player.range() then
            return
        end

        if not AA.arena and not enemy.los then
            return
        end

        local cache = AA.getAuraCache(enemy)
        if not cache or not cache.purge or not cache.purge[school] then
            return
        end

        local buffsToCheck = cache.purge[school]

        local function processBuff(buffId, buffInfo)
            local foundRank = buffInfo.rank

            if foundRank > rank then
                return
            end

            if foundRank == rank and enemy.hpa < target.hpa then
                return
            end

            if buffInfo.hp and enemy.hpa >= buffInfo.hp then
                return
            end

            local auraData = buffInfo.auraData
            -- Use centralized uptime calculator
            local uptime = auraUptime(auraData)

            if uptime < delay then
                return
            end

            local foundSpellName = auraData[1]
            local buffRemains = auraRemains(auraData)
            if buffRemains < remainsThreshold then
                return
            end

            target = enemy
            spellID = buffId
            spellName = foundSpellName
            rank = foundRank
            purgeType = buffInfo.type
            remains = buffRemains
        end

        for buffId, buffInfo in pairs(buffsToCheck) do
            processBuff(buffId, buffInfo)
        end
    end)

    if not target or not target.exists or not target.name then
        return false
    end

    local info = "Buff: " .. spellName .. " | Enemy: " .. target.name .. " | Rank: " .. rank
    AA.debug.dispel("[PURGE " .. tostring(school:upper()) .. "] " .. info, AA.id.spell.DISPEL_MAGIC)
    return {
        target = target,
        spellID = spellID,
        spellName = spellName,
        rank = rank,
        priority = rank,
        type = purgeType or "other",
        category = purgeType or "other",
        remains = remains
    }
end)

AA.PurgeMagic = function()
    return purge("magic")
end

AA.PurgeEnrage = function()
    return purge("enrage")
end

AA.Purge = function(options)
    options = options or {}

    if options.magic then
        return AA.PurgeMagic()
    end

    if options.enrage then
        return AA.PurgeEnrage()
    end

    return nil
end

local purgeAll = AA.cch:new(5, function(school)
    local allPurges = {}

    local baseDelay = AA.Setting("misc_purge_uptime_delay", 0.6)
    local delay = AA.delay(baseDelay - 0.1, baseDelay + 0.1).now
    local remainsThreshold = 2 + AA.buffer
    if AA.player.castID == AA.id.spell.MASS_DISPEL then
        remainsThreshold = AA.player.castRemains + AA.buffer
    end

    AA.enemies.loop(function(enemy)
        if enemy.dead or enemy.dist > AA.player.range() then
            return
        end

        if not AA.arena and not enemy.los then
            return
        end

        local cache = AA.getAuraCache(enemy)
        if not cache or not cache.purge or not cache.purge[school] then
            return
        end

        local buffsToCheck = cache.purge[school]

        for buffId, buffInfo in pairs(buffsToCheck) do
            local auraData = buffInfo.auraData
            -- Use centralized uptime calculator
            local uptime = auraUptime(auraData)

            if uptime >= delay then
                local buffRemains = auraRemains(auraData)

                if buffRemains >= remainsThreshold then
                    if not buffInfo.hp or enemy.hpa < buffInfo.hp then
                        table.insert(allPurges, {
                            target = enemy,
                            spellID = buffId,
                            spellName = auraData[1],
                            rank = buffInfo.rank,
                            priority = buffInfo.rank,
                            type = buffInfo.type or "other",
                            category = buffInfo.type or "other",
                            remains = buffRemains,
                            school = school
                        })
                    end
                end
            end
        end
    end)

    table.sort(allPurges, function(a, b)
        if a.rank == b.rank then
            return a.target.hpa < b.target.hpa
        end
        return a.rank < b.rank
    end)

    return allPurges
end)

AA.PurgeMagicAll = function()
    return purgeAll("magic")
end

AA.PurgeEnrageAll = function()
    return purgeAll("enrage")
end

AA.PurgeAll = function(options)
    options = options or {}
    local allPurges = {}

    if options.magic ~= false then
        local magicPurges = AA.PurgeMagicAll()
        for _, purge_2 in ipairs(magicPurges) do
            table.insert(allPurges, purge_2)
        end
    end

    if options.enrage ~= false then
        local enragePurges = AA.PurgeEnrageAll()
        for _, purge_2 in ipairs(enragePurges) do
            table.insert(allPurges, purge_2)
        end
    end

    -- Sort combined results
    table.sort(allPurges, function(a, b)
        if a.rank == b.rank then
            return a.target.hpa < b.target.hpa
        end
        return a.rank < b.rank
    end)

    return allPurges
end
