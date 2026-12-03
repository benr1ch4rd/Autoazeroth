-- PORTED TO AA -- aa/ported/objects/los.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/los.lua.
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

local unlocker, AA, ns = ...

local timeBasedCache = {}
local timeInLoSOfCache = {}
local timeOutOfLoSOfCache = {}

AA.timeInLOSHelper = function(unit)
    if not unit.exists then
        return 0
    end
    if unit.ref == "player" then
        return 9999
    end

    local currentLOS = unit.los
    if not currentLOS then
        return 0
    end

    local unitGUID = unit.guid
    if not timeBasedCache[unitGUID] then
        timeBasedCache[unitGUID] = { { time = AA.time, los = currentLOS } }
    else
        local losHistory = timeBasedCache[unitGUID]
        if #losHistory == 0 or losHistory[#losHistory].los ~= currentLOS then
            losHistory[#losHistory + 1] = { time = AA.time, los = currentLOS }
        end
    end

    local losHistory_2 = timeBasedCache[unitGUID]
    local matchingEntry
    for i = #losHistory_2, 1, -1 do
        if losHistory_2[i].los == currentLOS then
            matchingEntry = losHistory_2[i]
        else
            break
        end
    end
    if matchingEntry then
        return AA.time - matchingEntry.time
    end
    return 0
end

AA.timeInLoSOfHelper = function(u, target)
    if not u.guid or not target or not target.guid then
        return 0
    end

    if u.guid == target.guid then
        return 9999
    end

    local currentLOS = u.losOf(target)
    if not currentLOS then
        return 0
    end

    local cacheKey = u.guid .. "_" .. target.guid

    if not timeInLoSOfCache[cacheKey] then
        timeInLoSOfCache[cacheKey] = { { time = AA.time, los = currentLOS } }
    else
        local losHistory = timeInLoSOfCache[cacheKey]
        if #losHistory == 0 or losHistory[#losHistory].los ~= currentLOS then
            losHistory[#losHistory + 1] = { time = AA.time, los = currentLOS }
        end
    end

    local losHistory_2 = timeInLoSOfCache[cacheKey]
    local matchingEntry
    for i = #losHistory_2, 1, -1 do
        if losHistory_2[i].los == currentLOS then
            matchingEntry = losHistory_2[i]
        else
            break
        end
    end
    if matchingEntry then
        return AA.time - matchingEntry.time
    end
    return 0
end

AA.timeOutOfLoSOfHelper = function(u, target)
    if not u.guid or not target or not target.guid then
        return 0
    end

    if u.guid == target.guid then
        return 0
    end

    local currentLOS = u.losOf(target)
    if currentLOS then
        return 0
    end

    local cacheKey = u.guid .. "_" .. target.guid

    if not timeOutOfLoSOfCache[cacheKey] then
        timeOutOfLoSOfCache[cacheKey] = { { time = AA.time, los = currentLOS } }
    else
        local losHistory = timeOutOfLoSOfCache[cacheKey]
        if #losHistory == 0 or losHistory[#losHistory].los ~= currentLOS then
            losHistory[#losHistory + 1] = { time = AA.time, los = currentLOS }
        end
    end

    local losHistory_2 = timeOutOfLoSOfCache[cacheKey]
    local matchingEntry
    for i = #losHistory_2, 1, -1 do
        if losHistory_2[i].los == currentLOS then
            matchingEntry = losHistory_2[i]
        else
            break
        end
    end
    if matchingEntry then
        return AA.time - matchingEntry.time
    end
    return 0
end

AA.addObjectAttribute("timeinlos", function(unit)
    return AA.timeInLOSHelper(unit)
end)

AA.addObjectAttribute("timeoutoflos", function(unit)
    if not unit.exists then
        return 0
    end

    if unit.ref == "player" then
        return 0
    end

    if unit.los then
        return 0
    end

    local unitGUID = unit.guid
    if not timeBasedCache[unitGUID] then
        timeBasedCache[unitGUID] = { { time = AA.time, los = false } }
    else
        local losHistory = timeBasedCache[unitGUID]
        if #losHistory == 0 or losHistory[#losHistory].los ~= false then
            losHistory[#losHistory + 1] = { time = AA.time, los = false }
        end
    end

    local losHistory_2 = timeBasedCache[unitGUID]
    local matchingEntry
    for i = #losHistory_2, 1, -1 do
        if losHistory_2[i].los == false then
            matchingEntry = losHistory_2[i]
        else
            break
        end
    end
    if matchingEntry then
        return AA.time - matchingEntry.time
    end
    return 0
end)

AA.addObjectFunction("timeinlosof", function(unit, target)
    return AA.timeInLoSOfHelper(unit, target)
end)

AA.addObjectFunction("timeoutoflosof", function(unit, target)
    return AA.timeOutOfLoSOfHelper(unit, target)
end)

AA.onTick(function()
    local currentTime = AA.time
    local cutoffTime = currentTime - 10

    for pointer, entries in pairs(timeBasedCache) do
        local newEntries = {}
        for i = 1, #entries do
            if entries[i].time > cutoffTime then
                newEntries[#newEntries + 1] = entries[i]
            end
        end
        if #newEntries > 0 then
            timeBasedCache[pointer] = newEntries
        else
            timeBasedCache[pointer] = nil
        end
    end

    for cacheKey, entries in pairs(timeInLoSOfCache) do
        local newEntries = {}
        for i = 1, #entries do
            if entries[i].time > cutoffTime then
                newEntries[#newEntries + 1] = entries[i]
            end
        end
        if #newEntries > 0 then
            timeInLoSOfCache[cacheKey] = newEntries
        else
            timeInLoSOfCache[cacheKey] = nil
        end
    end

    for cacheKey, entries in pairs(timeOutOfLoSOfCache) do
        local newEntries = {}
        for i = 1, #entries do
            if entries[i].time > cutoffTime then
                newEntries[#newEntries + 1] = entries[i]
            end
        end
        if #newEntries > 0 then
            timeOutOfLoSOfCache[cacheKey] = newEntries
        else
            timeOutOfLoSOfCache[cacheKey] = nil
        end
    end
end, { interval = 10 })