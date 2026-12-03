-- PORTED TO AA -- aa/ported/dep/cache.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/cache.lua.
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
local type = type
local tostring = tostring
local setmetatable = setmetatable
local tinsert = table.insert
local tconcat = table.concat
local wipe = wipe

local unpack = unpack

local function defaultKeyFunction(...)
    local args = { ... }
    local keyParts = {}
    for i = 1, #args do
        local v = args[i]
        local vt = type(v)
        local part
        if vt == "table" then
            if v and v.guid ~= nil then
                part = v.guid
            else
                part = v
            end
        else
            part = v
        end
        keyParts[#keyParts + 1] = tostring(part)
    end
    return tconcat(keyParts, "_")
end

local Cache = {}
Cache.__index = Cache

local tickGroups = {}
local dynamicCaches = {}

local cacheEnabled = true

function Cache:new(tickInterval, fn, keyFunc)
    local o = {
        tickInterval = tickInterval,
        cache = {},
        fn = fn,
        keyFunc = keyFunc or defaultKeyFunction,
        lastClearTick = 0,
    }
    setmetatable(o, self)

    if type(tickInterval) == "function" then
        tinsert(dynamicCaches, o)
    else
        if not tickGroups[o.tickInterval] then
            tickGroups[o.tickInterval] = {}
        end

        tinsert(tickGroups[o.tickInterval], o)
    end

    return o
end

function Cache:get(key)
    local entry = self.cache[key]
    if entry then
        return entry
    end
    return nil
end

function Cache:set(key, result)
    self.cache[key] = result
end

function Cache:clear()
    wipe(self.cache)
end

function Cache:__call(...)
    if not cacheEnabled then
        local results = { self.fn(...) }
        return unpack(results)
    end

    local key = self.keyFunc(...)
    local cachedEntry = self:get(key)
    if cachedEntry then
        return unpack(cachedEntry)
    end
    local results_2 = { self.fn(...) }
    self:set(key, results_2)
    return unpack(results_2)
end

AA._cacheTickCounter = 0

local function setupCacheTick()
    if not AA.onTick then
        C_Timer.After(0.1, setupCacheTick)
        return
    end

    AA.onTick(function()
        AA._cacheTickCounter = AA._cacheTickCounter + 1

        for tickInterval, cacheList in pairs(tickGroups) do
            if AA._cacheTickCounter % tickInterval == 0 then
                for _, cache in ipairs(cacheList) do
                    cache:clear()
                end
            end
        end

        for _, cache in ipairs(dynamicCaches) do
            local currentInterval = cache.tickInterval()
            if (AA._cacheTickCounter - cache.lastClearTick) >= currentInterval then
                cache:clear()
                cache.lastClearTick = AA._cacheTickCounter
            end
        end
    end)
end

setupCacheTick()

function AA.ToggleCache()
    cacheEnabled = not cacheEnabled
    print("Cache " .. (cacheEnabled and "enabled" or "disabled"))

    for _, cacheList in pairs(tickGroups) do
        for __2, cache in ipairs(cacheList) do
            cache:clear()
        end
    end
    for _, cache in ipairs(dynamicCaches) do
        cache:clear()
    end
end

AA.cch = Cache

function AA.clearAllCaches()
    for _, cacheList in pairs(tickGroups) do
        for __2, cache in ipairs(cacheList) do
            cache:clear()
        end
    end
    for _, cache in ipairs(dynamicCaches) do
        cache:clear()
    end
end
