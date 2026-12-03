-- PORTED TO AA -- aa/ported/helpers/delay.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/delay.lua.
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

local seed = AA.__seed or math.random(1, 2000)
local normalizedSeed = seed / 2000
AA.__seed__mod = normalizedSeed

local function interpolate(min, max)
    return min + ((max - min) * normalizedSeed)
end

AA.delay = function(minDelay, maxDelay, bucket)
    local function resolve(v)
        if type(v) == "function" then
            return v()
        end
        return v
    end

    local holder = {
        _min = minDelay,
        _max = maxDelay,
        _bucket = bucket or 1.5,
        _lastIndex = -1,
        _val = 0,
    }

    local function compute()
        local minVal = resolve(holder._min) or 0
        local maxVal = resolve(holder._max) or minVal
        if type(minVal) ~= "number" then
            minVal = 0
        end
        if type(maxVal) ~= "number" then
            maxVal = minVal
        end
        if minVal > maxVal then
            minVal, maxVal = maxVal, minVal
        end

        local scale = interpolate(0.9, 1.25)
        local scaledMin = math.max(minVal, minVal * scale)
        local scaledMax = math.min(maxVal, maxVal * scale)
        if scaledMin > scaledMax then
            scaledMin, scaledMax = scaledMax, scaledMin
        end

        holder._val = (math.random() * (scaledMax - scaledMin)) + scaledMin
    end

    return setmetatable(holder, {
        __index = function(t, k)
            if k == "now" then
                local now = GetTime()
                local idx = (t._bucket > 0) and math.floor(now / t._bucket) or 0
                if idx ~= t._lastIndex then
                    t._lastIndex = idx
                    compute()
                end
                return t._val
            end
        end
    })
end

local humanMin = function()
    return AA.saved.human_delay_min or 0.4
end

local humanMax = function()
    return AA.saved.human_delay_max or 0.7
end

AA.delays = {
    micro = AA.delay(0.01, 0.05),
    depression = AA.delay(0.02, 0.055),
    tiny = AA.delay(0.05, 0.1),
    short = AA.delay(0.2, 0.4),
    medium = AA.delay(0.35, 1.2),
    long = AA.delay(1.25, 3),
    xl = AA.delay(3, 5),
    xxl = AA.delay(5, 10),
    xxxl = AA.delay(10, 15),
    human = AA.delay(humanMin, humanMax)
}
