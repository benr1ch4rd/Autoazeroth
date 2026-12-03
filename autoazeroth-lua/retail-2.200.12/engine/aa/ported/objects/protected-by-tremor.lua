-- PORTED TO AA -- aa/ported/objects/protected-by-tremor.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/protected-by-tremor.lua.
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

local friendlyTremorDetected = false
local enemyTremorDetected = false

local friendlyTremorExpireTime = 0
local enemyTremorExpireTime = 0

local protectedByTremor = function(unit)
    if not friendlyTremorDetected and not enemyTremorDetected then
        return false, 0
    end

    if not unit.alliedWithClass(AA.id.class.SHAMAN) then
        return false, 0
    end

    local expireTime = 0

    if friendlyTremorDetected and unit.friend then
        expireTime = friendlyTremorExpireTime
    elseif enemyTremorDetected and unit.enemy then
        expireTime = enemyTremorExpireTime
    else
        return false, 0
    end

    local remainingTime = expireTime - AA.time
    if remainingTime < 0 then
        remainingTime = 0
    end

    local list = unit.friend and AA.friendlyTotems or AA.totems

    local totemFound = list.find(function(totem)
        return totem.id == 5913 and totem:distanceTo(unit) < 30
    end)

    if totemFound then
        return true, remainingTime
    else
        return false, remainingTime
    end
end

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_CAST_SUCCESS" then
        local spellID = select(12, unpack(info))
        if spellID == 8143 then
            local expire = AA.time + 10
            if source.friend then
                friendlyTremorDetected = true
                friendlyTremorExpireTime = expire
                C_Timer.After(10, function()
                    friendlyTremorDetected = false
                end)
            else
                enemyTremorDetected = true
                enemyTremorExpireTime = expire
                C_Timer.After(10, function()
                    enemyTremorDetected = false
                end)
            end
        end
    end
end)

local protectedByTremorCCH = AA.cch:new(10, protectedByTremor)
AA.addObjectFunction("protectedByTremor", protectedByTremorCCH)
