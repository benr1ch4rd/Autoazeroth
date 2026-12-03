-- PORTED TO AA -- aa/ported/helpers/interact.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/interact.lua.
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

local lastInteractTime = 0
local interactCD = 1

local healthstone = AA.Item({
    AA.id.item.HEALTHSTONE,
    AA.id.item.DEMONIC_HEALTHSTONE,
    AA.id.item.BLOODSTONE
})

local mageFood = AA.Item({
    AA.id.item.CONJURED_MANA_BUN,
    AA.id.item.CONJURED_MANA_CAKE,
    AA.id.item.CONJURED_MANA_BUNS
})

local objectsToInteract = {
    [AA.id.object.SOULWELL_MOP] = {
        condition = function()
            return healthstone.count == 0 and AA.GetNumFreeBagSlots() > 0
        end,
        alertMessage = "Grabbing Healthstone!",
        alertIcon = 6262
    },
    [AA.id.object.SOULWELL] = {
        condition = function()
            return healthstone.count == 0 and AA.GetNumFreeBagSlots() > 0
        end,
        alertMessage = "Grabbing Healthstone!",
        alertIcon = 6262
    },
    [AA.id.object.REFRESHMENT_TABLE] = {
        condition = function()
            return mageFood.count == 0
                    and AA.GetNumFreeBagSlots() > 0
        end,
        alertMessage = "Grabbing Mage Food!",
        alertIcon = 43987
    },
    [AA.id.object.REFRESHMENT_TABLE_MOP] = {
        condition = function()
            return mageFood.count == 0
                    and AA.GetNumFreeBagSlots() > 0
        end,
        alertMessage = "Grabbing Mage Food!",
        alertIcon = 43987
    },
    [AA.id.object.REFRESHMENT_TABLE_2] = {
        condition = function()
            return mageFood.count == 0
                    and AA.GetNumFreeBagSlots() > 0
        end,
        alertMessage = "Grabbing Mage Food!",
        alertIcon = 43987
    },
    [251352] = {
        condition = function()
            if not AA.retail then
                return
            end

            return not AA.player.buff(216343)
        end,
        alertMessage = "BG Food!",
        alertIcon = 216343
    },
    [251353] = {
        condition = function()
            if not AA.retail then
                return
            end

            return not AA.player.buff(216343)
        end,
        alertMessage = "BG Food!",
        alertIcon = 216343
    },
}

local interact = function()
    if AA.player.mounted then
        return
    end

    if AA.time - lastInteractTime < interactCD then
        return
    end
    lastInteractTime = AA.time

    AA.objects.loop(function(object)
        local data = objectsToInteract[object.id]
        if not data then
            return
        end

        if data.condition and not data.condition() then
            return
        end

        if object.uptime < 1 then
            return
        end

        if object.distLiteral > 8 then
            return
        end

        object:interact()
        if data.alertMessage and data.alertIcon then
            AA.alert(data.alertMessage, data.alertIcon)
        end
    end)
end

AA.onTick(function()
    if AA.player.dead then
        return
    end

    if not AA.alliedWithClass(AA.id.class.MAGE)
            and not AA.alliedWithClass(AA.id.class.WARLOCK)
            and AA.player.class3 ~= AA.id.class.MAGE
            and AA.player.class3 ~= AA.id.class.WARLOCK then
        return
    end

    interact()
end)

AA.interactableObjects = objectsToInteract
