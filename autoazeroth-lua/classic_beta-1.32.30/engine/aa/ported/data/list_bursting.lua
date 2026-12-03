-- PORTED TO AA -- aa/ported/data/list_bursting.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/data/list_bursting.lua.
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

local bursting = function(list, options)
    options = options or {}
    local checkBig = options.big
    local returnCount = options.count

    if list == AA.enemies or list == AA.allEnemies then
        if returnCount then
            local count = 0
            AA.fgroup.loop(function(friend)
                if not AA.arena and friend.dist > 50 then
                    return
                end

                local attackers = friend.attackers()
                local value = checkBig and attackers.cds_big or attackers.cds
                if value > 0 then
                    count = count + 1
                end
            end)
            return count
        else
            return AA.fgroup.find(function(friend)
                if not AA.arena and friend.dist > 50 then
                    return
                end

                local attackers = friend.attackers()
                if checkBig then
                    return attackers.cds_big > 0
                else
                    return attackers.cds > 0
                end
            end) ~= nil
        end
    end

    if list == AA.friends or list == AA.fgroup or list == AA.group then
        if returnCount then
            local count = 0
            list.loop(function(friend)
                if friend.healer then
                    return
                end

                if not AA.arena and friend.dist > 50 then
                    return
                end

                local cooldowns = friend.cooldowns()
                local value = checkBig and cooldowns.big or cooldowns.total
                if value > 0 then
                    count = count + 1
                end
            end)
            return count
        else
            return list.find(function(friend)
                if friend.healer then
                    return
                end

                if not AA.arena and friend.dist > 50 then
                    return
                end

                local cooldowns = friend.cooldowns()
                if checkBig then
                    return cooldowns.big > 0
                else
                    return cooldowns.total > 0
                end
            end) ~= nil
        end
    end

    return returnCount and 0 or false
end

local burstingCache = AA.cch:new(5, bursting, function(list, options)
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
        if options.big then
            key = key .. "_big"
        end
        if options.count then
            key = key .. "_count"
        end
    end
    return key
end)

AA.addListFunction("bursting", burstingCache)