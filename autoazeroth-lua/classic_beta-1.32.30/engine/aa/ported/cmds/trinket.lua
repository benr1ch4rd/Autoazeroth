-- PORTED TO AA -- aa/ported/cmds/trinket.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/trinket.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local IsUsableItem = AA.dep.IsUsableItem
local UseItemByName = AA.protected.UseItemByName
local willOfTheForsakenDebuffTypes = {
    fear = true,
    sleep = true,
    mc = true,
}
local willOfTheForsakenDebuffIDs

local undeadSpell
local humanSpell

local GetWillOfTheForsakenDebuffIDs = function()
    if willOfTheForsakenDebuffIDs then
        return willOfTheForsakenDebuffIDs
    end

    willOfTheForsakenDebuffIDs = {}
    for spellID, ccType in pairs(AA.ccDebuffs) do
        if willOfTheForsakenDebuffTypes[ccType] then
            willOfTheForsakenDebuffIDs[#willOfTheForsakenDebuffIDs + 1] = spellID
        end
    end

    return willOfTheForsakenDebuffIDs
end

-- Do not use undead racial if got cc'ed by multiple categories
local ShouldUseWillOfTheForsaken = function()
    local player = AA.player
    if not player.debuffFrom(GetWillOfTheForsakenDebuffIDs()) then
        return false
    end

    if player.rooted or player.silenced or player.disarm then
        return false
    end

    local _, __2, ccInfo = AA.IsInCC(player)
    for __3, info in ipairs(ccInfo) do
        local ccType = info[4]
        if ccType and not willOfTheForsakenDebuffTypes[ccType] then
            return false
        end
    end

    return true
end

AA.SafeTrinket = function(showAlert)
    if AA.player.hasControl
            and not AA.player.cc
            and not AA.player.disarm
            and not AA.player.rooted
            and not AA.player.silenced
    then
        if showAlert then
            AA.alert("No CC - Trinket Held!", 208683)
        end
        return
    end

    humanSpell = humanSpell or AA.Spell(59752, { ignoreCC = true })
    undeadSpell = undeadSpell or AA.Spell(7744, { ignoreCC = true })

    if AA.player.raceID == AA.id.race.HUMAN then
        if humanSpell.cd <= 0 and AA.player.stunned and humanSpell:Cast() then
            if showAlert then
                AA.alert("Human Trinket!", 59752)
            end
            return
        end
    elseif AA.player.raceID == AA.id.race.UNDEAD then
        if undeadSpell.cd <= 0 and ShouldUseWillOfTheForsaken() and undeadSpell:Cast() then
            if showAlert then
                AA.alert("Undead Trinket!", 7744)
            end
            return
        end
    end

    local trinketItems = {
        255616, -- Galactic Gladiator's Medallion
        255327, -- Galactic Aspirant's Medallion
        230641, -- Astral Gladiator's Medallion
        230353, -- Astral Aspirant's Medallion
        229492, -- Prized Aspirant's Medallion
        229783, -- Prized Gladiator's Medallion
        218422, -- Forged Aspirant's Medallion
        218716, -- Forged Gladiator's Medallion
        216282, -- Draconic Gladiator's Medallion
        216369, -- Draconic Aspirant's Medallion
        211606, -- Draconic Combatant's Medallion
        209346, -- Verdant Gladiator's Medallion
        209764, -- Verdant Aspirant's Medallion
        208307, -- Verdant Combatant's Medallion
        64792,  -- Bloodthirsty Gladiator's Medallion of Meditation
        64794,  -- Bloodthirsty Gladiator's Medallion of Tenacity
        64793,  -- Bloodthirsty Gladiator's Medallion of Tenacity
        64789,  -- Bloodthirsty Gladiator's Medallion of Cruelty
        60801,  -- Vicious Gladiator's Medallion of Cruelty
        60806,  -- Vicious Gladiator's Medallion of Meditation
        60807,  -- Vicious Gladiator's Medallion of Tenacity
        84454,  -- Dreadful Gladiator's Medallion of Meditation
        84455,  -- Dreadful Gladiator's Medallion of Meditation
        84452,  -- Dreadful Gladiator's Medallion of Cruelty
        84451,  -- Dreadful Gladiator's Medallion of Cruelty
        84450,  -- Dreadful Gladiator's Medallion of Tenacity
        84453,  -- Dreadful Gladiator's Medallion of Tenacity
        84932,  -- Malevolent Gladiator's Medallion of Meditation
        84933,  -- Malevolent Gladiator's Medallion of Meditation
        84943,  -- Malevolent Gladiator's Medallion of Cruelty
        84944,  -- Malevolent Gladiator's Medallion of Cruelty
        84945,  -- Malevolent Gladiator's Medallion of Tenacity
        84931,  -- Malevolent Gladiator's Medallion of Tenacity
    }
    
    for _, itemID in ipairs(trinketItems) do
        if IsEquippedItem(itemID) and IsUsableItem(itemID) then
            local itemName = GetItemInfo(itemID)
            if itemName then
                UseItemByName(tostring(itemName))
                if showAlert then
                    AA.alert("Trinket Used!", AA.retail and 208683 or 42292)
                end
                return true
            end
        end
    end
    
    if showAlert then
        AA.alert("No trinket available!", AA.retail and 208683 or 42292)
    end
    return false
end

AA.AddSlashCallback(function(arg)
    if arg ~= "trinket" then
        return
    end
    AA.SafeTrinket(true)
end)
