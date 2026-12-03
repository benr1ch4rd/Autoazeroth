-- PORTED TO AA -- aa/ported/helpers/block-cast.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/block-cast.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

AA.castBlockAllowedSpells = {}
AA.instantCastBlockAllowedSpells = {}
AA.allCastBlockAllowedSpells = {}

AA.blockedSpellIDs = {}

AA.blockSpell = function(spellID, seconds)
    if type(seconds) ~= "number" then
        AA.debug.spell("blockSpell received a non-number parameter: " .. tostring(seconds))
        return
    end

    if seconds > 5 then
        AA.debug.spell("blockSpell max seconds is 5. Capping seconds to 5: " .. tostring(seconds))
        seconds = 5
    end

    if not spellID then
        AA.debug.spell("blockSpell: spellID is nil!")
        return
    end

    if type(spellID) == "table" then
        for _, id in ipairs(spellID) do
            AA.blockSpell(id, seconds)
        end
        return
    end

    AA.blockedSpellIDs[spellID] = AA.time + seconds

    AA.After(seconds, function()
        if AA.blockedSpellIDs[spellID] and AA.time >= AA.blockedSpellIDs[spellID] then
            AA.blockedSpellIDs[spellID] = nil
        end
    end, "aa.spell.block_spell_" .. spellID)
end
AA.blockSpells = AA.blockSpell
AA.BlockSpells = AA.blockSpell
AA.BlockSpell = AA.blockSpell

AA.isSpellBlocked = function(spellID)
    local expireTime = AA.blockedSpellIDs[spellID]
    if expireTime then
        if AA.time < expireTime then
            return true
        else
            AA.blockedSpellIDs[spellID] = nil
        end
    end
    return false
end

AA.unblockSpell = function(spellID)
    if type(spellID) == "table" then
        for _, id in ipairs(spellID) do
            AA.blockedSpellIDs[id] = nil
        end
    else
        AA.blockedSpellIDs[spellID] = nil
    end
end
AA.unblockSpells = AA.unblockSpell

AA.blockCast = function(seconds, allowedSpells)
    if type(seconds) ~= "number" then
        AA.debug.spell("blockCast received a non number parameter: " .. seconds)
        return
    end

    if seconds > 5 then
        AA.debug.spell("blockCast max seconds is 5 wtf?: " .. seconds)
        seconds = 5
    end

    AA.castBlocked = true
    
    if allowedSpells then
        if type(allowedSpells) == "table" then
            for _, spellId in ipairs(allowedSpells) do
                AA.castBlockAllowedSpells[spellId] = true
            end
        else
            AA.castBlockAllowedSpells[allowedSpells] = true
        end
    end
    
    AA.After(seconds, function()
        AA.unblockCast()
    end, "aa.spell.block_cast")
end
AA.blockCasts = AA.blockCast

AA.blockInstantCast = function(seconds, allowedSpells)
    if type(seconds) ~= "number" then
        AA.debug.spell("blockInstantCast received a non number parameter: " .. seconds)
        return
    end

    if seconds > 5 then
        AA.debug.spell("blockInstantCast max seconds is 5 wtf?: " .. seconds)
        seconds = 5
    end

    AA.instantCastBlocked = true
    
    if allowedSpells then
        if type(allowedSpells) == "table" then
            for _, spellId in ipairs(allowedSpells) do
                AA.instantCastBlockAllowedSpells[spellId] = true
            end
        else
            AA.instantCastBlockAllowedSpells[allowedSpells] = true
        end
    end
    
    AA.After(seconds, function()
        AA.unblockInstantCast()
    end, "aa.spell.block_instant_cast")
end
AA.blockInstantCasts = AA.blockInstantCast

AA.blockAllCast = function(seconds, allowedSpells)
    if type(seconds) ~= "number" then
        AA.debug.spell("blockAllCast received a non number parameter: " .. seconds)
        return
    end

    if seconds > 5 then
        AA.debug.spell("blockAllCast max seconds is 5 wtf?: " .. seconds)
        seconds = 5
    end

    AA.allCastBlocked = true
    
    if allowedSpells then
        if type(allowedSpells) == "table" then
            for _, spellId in ipairs(allowedSpells) do
                AA.allCastBlockAllowedSpells[spellId] = true
            end
        else
            AA.allCastBlockAllowedSpells[allowedSpells] = true
        end
    end
    
    AA.After(seconds, function()
        AA.unblockAllCast()
    end, "aa.spell.block_all_cast")
end
AA.blockAllCasts = AA.blockAllCast

AA.unblockCast = function()
    AA.castBlocked = false
    for k in pairs(AA.castBlockAllowedSpells) do
        AA.castBlockAllowedSpells[k] = nil
    end
end
AA.unblockCasts = AA.unblockCast

AA.unblockInstantCast = function()
    AA.instantCastBlocked = false
    for k in pairs(AA.instantCastBlockAllowedSpells) do
        AA.instantCastBlockAllowedSpells[k] = nil
    end
end
AA.unblockInstantCasts = AA.unblockInstantCast

AA.unblockAllCast = function()
    AA.allCastBlocked = false
    for k in pairs(AA.allCastBlockAllowedSpells) do
        AA.allCastBlockAllowedSpells[k] = nil
    end
end
AA.unblockAllCasts = AA.unblockAllCast

AA.isCastBlockedForSpell = function(spellId, castTime, channel)
    if AA.allCastBlocked then
        if AA.allCastBlockAllowedSpells and AA.allCastBlockAllowedSpells[spellId] then
            return false, nil
        end
        return true, "All casts blocked"
    end
    
    if castTime <= 0 and AA.instantCastBlocked then
        if AA.instantCastBlockAllowedSpells and AA.instantCastBlockAllowedSpells[spellId] then
            return false, nil
        end
        return true, "Instant casts blocked"
    end
    
    if (castTime > 0 or channel) and AA.castBlocked then
        if AA.castBlockAllowedSpells and AA.castBlockAllowedSpells[spellId] then
            return false, nil
        end
        return true, "Casts with cast time blocked"
    end
    
    return false, nil
end
