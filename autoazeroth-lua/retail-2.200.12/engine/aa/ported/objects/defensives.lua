-- PORTED TO AA -- aa/ported/objects/defensives.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/defensives.lua.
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
local type = type
local tostring = tostring
local tconcat = table.concat
local tsort = table.sort

local function resolveBlacklistArg(options)
    if not options then
        return nil
    end

    if type(options) == "table" and options.blacklist ~= nil then
        return options.blacklist
    end

    return options
end

local function buildBlacklistKey(blacklist)
    if type(blacklist) ~= "table" then
        return ""
    end

    local parts = {}
    local seen = {}

    local function addPart(value)
        if type(value) ~= "number" then
            return
        end
        local id = tostring(value)
        if not seen[id] then
            parts[#parts + 1] = id
            seen[id] = true
        end
    end

    for key, value in pairs(blacklist) do
        if value == true then
            addPart(key)
        else
            addPart(value)
        end
    end

    if #parts == 0 then
        return ""
    end

    tsort(parts)
    return tconcat(parts, "_")
end

local function defensives(unit, options)
    local blacklist = resolveBlacklistArg(options)
    return AA.getDefensives(unit, blacklist)
end

local defensivesCache = AA.cch:new(3, defensives, function(unit, options)
    local key = unit and unit.guid or tostring(unit)
    local blacklist = resolveBlacklistArg(options)
    local blKey = buildBlacklistKey(blacklist)
    if blKey ~= "" then
        key = key .. "_" .. blKey
    end
    return key
end)
AA.addObjectFunction("defensives", defensivesCache)
