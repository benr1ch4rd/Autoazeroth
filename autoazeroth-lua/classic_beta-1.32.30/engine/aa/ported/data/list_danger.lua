-- PORTED TO AA -- aa/ported/data/list_danger.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/data/list_danger.lua.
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

local danger = function(list, options)
    options = options or {}
    local returnCount = options.count
    
    if returnCount then
        local count = 0
        local under60Count = 0
        
        list.loop(function(unit)
            if not AA.arena and unit.dist > 50 then
                return
            end
            
            if unit.danger and unit.danger() then
                count = count + 1
            end
            
            if unit.hp <= 60 then
                under60Count = under60Count + 1
            end
        end)
        
        -- Add under60 danger condition
        if under60Count >= 2 then
            count = math.max(count, 1) -- Ensure at least 1 if danger condition met
        end
        
        return count
    else
        local isDanger = false
        local under60Count = 0
        
        list.loop(function(unit)
            if not AA.arena and unit.dist > 50 then
                return
            end
            
            if unit.danger() then
                isDanger = true
            end
            
            if unit.hp <= 60 then
                under60Count = under60Count + 1
            end
        end)
        
        -- Check under60 danger condition
        if under60Count >= 2 then
            isDanger = true
        end
        
        return isDanger
    end
end

local dangerCache = AA.cch:new(5, danger, function(list, options)
    local key
    if list == AA.enemies then
        key = "enemies"
    elseif list == AA.allEnemies then
        key = "allEnemies"
    elseif list == AA.fgroup then
        key = "fgroup"
    elseif list == AA.friends then
        key = "friends"
    elseif list == AA.group then
        key = "group"
    else
        key = "unknown"
    end

    if options then
        if options.count then
            key = key .. "_count"
        end
    end
    return key
end)

AA.addListFunction("danger", dangerCache)