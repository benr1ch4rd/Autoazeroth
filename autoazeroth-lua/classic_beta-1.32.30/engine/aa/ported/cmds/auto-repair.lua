-- PORTED TO AA -- aa/ported/cmds/auto-repair.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/auto-repair.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local GRAND_EXPEDITION_YAK_ID = 460
local MAMMOTH_ALLIANCE_ID = 280
local MAMMOTH_HORDE_ID = 284
local VENDOR_INTERACT_DELAY = 1.5

local repairState = {
    active = false,
    mounted = false,
    vendorFound = false,
    step = "idle",
    mountID = nil
}

local function GetRepairMountID()
    if C_MountJournal then
        local _, __2, __3, __4, __5, __6, __7, __8, __9, __10, isYakCollected = C_MountJournal.GetMountInfoByID(GRAND_EXPEDITION_YAK_ID)
        if isYakCollected then
            return GRAND_EXPEDITION_YAK_ID
        end

        local isAlliance = UnitFactionGroup("player") == "Alliance"
        local mammothID = isAlliance and MAMMOTH_ALLIANCE_ID or MAMMOTH_HORDE_ID

        local __11, __12, __13, __14, __15, __16, __17, __18, __19, __20, isMammothCollected = C_MountJournal.GetMountInfoByID(mammothID)
        if isMammothCollected then
            return mammothID
        end
    end

    return nil
end

local function NeedsRepair(threshold)
    threshold = threshold or 0.9
    local maxDurabilitySlots = 0
    local brokenSlots = 0
    local lowestPercent = 1.0

    for slot = 0, 18 do
        local current, max = GetInventoryItemDurability(slot)
        if current and max then
            maxDurabilitySlots = maxDurabilitySlots + 1
            local percent = current / max

            if percent < lowestPercent then
                lowestPercent = percent
            end

            if percent < threshold then
                brokenSlots = brokenSlots + 1
            end
        end
    end

    -- Settings > Inventory > Vendoring: repair is due on the LOWEST worn slot
    -- (or any broken item), the same rule as the bot's repair trips
    -- (AA.VendorCfg.Durability / RepairDue). Without VendorCfg, the old rule.
    local VC = AA.VendorCfg
    if VC and VC.Durability and VC.RepairDue then
        local reads = {}
        for slot = 0, 18 do
            local okD, current, max = pcall(GetInventoryItemDurability, slot)
            if okD and current and max then reads[#reads + 1] = { tonumber(current), tonumber(max) } end
        end
        local low, broken = VC.Durability(reads)
        local due = VC.RepairDue(low, broken, threshold * 100)
        return due, lowestPercent, due and 1 or 0, maxDurabilitySlots
    end
    return brokenSlots > 0, lowestPercent, brokenSlots, maxDurabilitySlots
end

local repairVendors = {
    [32639] = true,
    [32641] = true,
    [62822] = true
}

local function FindRepairVendor()
    return AA.units.find(function(unit)
        if not repairVendors[unit.id] then
            return
        end

        if not unit.exists then
            return
        end

        if unit.dist > 10 then
            return
        end

        return true
    end)
end

local function DoRepair()
    if not CanMerchantRepair() then
        AA.alert(AA.colors.red .. "Merchant cannot repair!", 133715)
        return false
    end

    local repairCost = GetRepairAllCost()

    if repairCost == 0 then
        return true
    end

    local playerMoney = GetMoney()
    if playerMoney < repairCost then
        local costInGold = math.floor(repairCost / 10000)
        local costInSilver = math.floor((repairCost % 10000) / 100)
        local costInCopper = repairCost % 100

        local costString = ""
        if costInGold > 0 then
            costString = costInGold .. "g"
        end
        if costInSilver > 0 then
            costString = costString .. (costString ~= "" and " " or "") .. costInSilver .. "s"
        end
        if costInCopper > 0 or costString == "" then
            costString = costString .. (costString ~= "" and " " or "") .. costInCopper .. "c"
        end

        AA.alert(AA.colors.red .. "Not enough gold! Need " .. costString, 133715)
        return false
    end

    RepairAllItems()

    local costInGold_2 = math.floor(repairCost / 10000)
    local costInSilver_2 = math.floor((repairCost % 10000) / 100)
    local costInCopper_2 = repairCost % 100

    local costString_2 = ""
    if costInGold_2 > 0 then
        costString_2 = costInGold_2 .. "g"
    end
    if costInSilver_2 > 0 then
        costString_2 = costString_2 .. (costString_2 ~= "" and " " or "") .. costInSilver_2 .. "s"
    end
    if costInCopper_2 > 0 or costString_2 == "" then
        costString_2 = costString_2 .. (costString_2 ~= "" and " " or "") .. costInCopper_2 .. "c"
    end

    AA.alert(AA.colors.green .. "Repaired all items for " .. costString_2 .. "!", 133715)
    return true
end

AA.AutoRepair = function(options)
    options = options or {}
    local showAlert = options.showAlert ~= false
    local durabilityThreshold = options.durabilityThreshold or 0.9

    local needsRepair, lowestPercent = NeedsRepair(durabilityThreshold)

    if not needsRepair then
        return false
    end

    if AA.player.combat then
        if showAlert then
            AA.alert(AA.colors.red .. "Cannot repair in combat!", 133715)
        end
        return false
    end

    if not IsOutdoors() then
        if showAlert then
            AA.alert(AA.colors.red .. "Must be outdoors to mount!", 133715)
        end
        return false
    end

    if repairState.active then
        if showAlert then
            AA.alert(AA.colors.yellow .. "Auto-repair already in progress!", 133715)
        end
        return false
    end

    repairState.active = true
    repairState.step = "mounting"

    if showAlert then
        AA.alert({
            message = AA.colors.green .. "Starting auto-repair...",
            texture = 133715,
            spam = true
        })
    end

    return true
end

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "repair" then
        return
    end

    AA.AutoRepair({ showAlert = true })
end)

AA.onTick(function()
    if not repairState.active then
        return
    end

    if AA.player.combat then
        repairState.active = false
        AA.alert(AA.colors.red .. "Auto-repair cancelled: in combat!", 133715)
        return
    end

    if repairState.step == "mounting" then
        if AA.player.mounted then
            if AA.player.castID == repairState.mountID then
                repairState.step = "waiting_for_mount"
                return
            else
                AA.Dismount()
                return
            end
        end

        repairState.mountID = GetRepairMountID()
        if not repairState.mountID then
            AA.alert(AA.colors.red .. "You don't have a repair mount (Grand Expedition Yak or Traveler's Tundra Mammoth)!", 133715)
            repairState.active = false
            return
        end

        AA.Mount(repairState.mountID)
        repairState.step = "waiting_for_mount"
        return
    end

    if repairState.step == "waiting_for_mount" then
        if AA.player.mounted then
            repairState.mounted = true
            repairState.step = "finding_vendor"
            AA.After(VENDOR_INTERACT_DELAY, function()
                repairState.step = "interact_vendor"
            end)
        end
        return
    end

    if repairState.step == "finding_vendor" then
        return
    end

    if repairState.step == "interact_vendor" then
        local vendor = FindRepairVendor()

        if not vendor then
            AA.alert(AA.colors.red .. "Could not find repair vendor!", 133715)
            repairState.active = false
            return
        end

        vendor:interact()
        repairState.step = "repairing"

        AA.After(0.5, function()
            if MerchantFrame and MerchantFrame:IsShown() then
                DoRepair()
                CloseMerchant()

                AA.After(0.5, function()
                    if repairState.mounted and AA.player.mounted then
                        AA.Dismount()
                    end
                    repairState.active = false
                    repairState.mounted = false
                    repairState.mountID = nil
                    repairState.step = "idle"
                end)
            else
                AA.alert(AA.colors.red .. "Failed to open merchant window!", 133715)
                repairState.active = false
            end
        end)
        return
    end
end)

local lastRepairCheck = 0
AA.onTick(function()
    if not AA.arenabot then
        return
    end

    if AA.arena and AA.prepRemains <= 15 then
        return
    end

    if AA.player.combat then
        return
    end

    if repairState.active then
        return
    end

    local currentTime = AA.time
    if currentTime - lastRepairCheck < 30 then
        return
    end

    lastRepairCheck = currentTime

    AA.AutoRepair({ showAlert = false, durabilityThreshold = 0.8 })
end)

AA.onTick(function()
    if not AA.bgbot then
        return
    end

    if AA.player.combat then
        return
    end

    if repairState.active then
        return
    end

    local currentTime = AA.time
    if currentTime - lastRepairCheck < 30 then
        return
    end

    lastRepairCheck = currentTime

    local threshold = AA.bg and 0.5 or 0.8
    AA.AutoRepair({ showAlert = false, durabilityThreshold = threshold })
end)

AA.onTick(function()
    if not AA.saved.auto_repair_enabled then
        return
    end

    -- An island run owns the mount (island_expeditions.lua sets this): worn gear
    -- mid-run dismounted the picked mount for a Yak or Mammoth with no vendor
    -- trip to make, the "big fat mount" a tester saw stuck.
    if AA.islandRun then
        return
    end

    if AA.arena and AA.prepRemains < 15 then
        return
    end

    if AA.player.combat then
        return
    end

    if AA.dungeon then
        local groupInCombat = AA.fgroup.find(function(friend)
            return friend.combat
        end)

        if groupInCombat then
            return
        end
    end

    if repairState.active then
        return
    end

    local currentTime = AA.time
    if currentTime - lastRepairCheck < 30 then
        return
    end

    lastRepairCheck = currentTime

    local threshold = (AA.saved.auto_repair_threshold or 50) / 100
    AA.AutoRepair({ durabilityThreshold = threshold })
end)
