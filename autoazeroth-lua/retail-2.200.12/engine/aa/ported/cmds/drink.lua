-- PORTED TO AA -- aa/ported/cmds/drink.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/drink.lua.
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
local drinkItems = {
    260261, -- Bloom Nectar
    260260, -- Springrunner Sparkling
    80618,
    74636,
    81923,
    224010,
    113509,
    227317,
    227326,
    227318,
    222744
}

AA.Drink = function(options)
    options = options or {}
    local showAlert = options.showAlert
    local stopMoving = options.stopMoving

    if AA.player.combat then
        if showAlert then
            AA.alert(AA.colors.red .. "Can't drink in combat!", 175785)
        end
        return
    end

    if AA.player.mounted then
        if showAlert then
            AA.alert(AA.colors.red .. "Can't drink while mounted!", 175785)
        end
        return
    end

    if AA.player.manaPct >= 95 then
        if showAlert then
            AA.alert(AA.colors.red .. "Can't drink! Already at full mana!", 175785)
        end
        return
    end

    if AA.player.drinking then
        return
    end

    for _, itemID in ipairs(drinkItems) do
        local itemName = GetItemInfo(itemID)
        if itemName and IsUsableItem(itemID) then
            if stopMoving then
                AA.StopMoving()
            end
            UseItemByName(tostring(itemName))
            if showAlert then
                AA.alert(AA.colors.green .. "Drinking " .. itemName .. "!", 104270)
            end
            return true
        end
    end

    if showAlert then
        AA.alert(AA.colors.red .. "No drink available!", 104270)
    end
end

AA.drink = false

AA.AddSlashCallback(function(arg)
    if arg ~= "drink" then
        return
    end

    if AA.drink then
        AA.alert({
            message = AA.colors.red .. "Drink mode disabled!.",
            texture = 104270,
            spam = true
        })
        AA.drink = false
        return
    end

    if AA.player.combat then
        AA.alert({
            message = AA.colors.green .. "Drink mode enabled!.",
            texture = 104270,
            spam = true
        })
        AA.drink = true
        return
    end
    AA.drink = false

    AA.Drink({ showAlert = true })
end)

AA.onTick(function()
    if not AA.drink then
        return
    end

    if not AA.player.combat then
        AA.drink = false
        AA.Drink({ showAlert = true, stopMoving = true })
        return
    end

    AA.alert(AA.colors.blue .. "Trying to leave combat to drink.", 104270)
    if AA.player.directDamageReceived(AA.spellCastBuffer) > 0 then
        AA.alert({
            message = "Damage received, failed to leave combat. Press again.",
            texture = 104270,
            spam = true
        })
        AA.drink = false
    end
end)
