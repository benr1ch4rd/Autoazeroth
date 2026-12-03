-- PORTED TO AA -- aa/ported/cmds/cast.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/cast.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local SpellStopTargeting = AA.protected.SpellStopTargeting
local IsCurrentSpell = AA.dep.IsCurrentSpell
local ClickFunction = Click or ClickPosition;
local max = math.max

local getManualQueueWait = function()
    return max(AA.player.gcdRemains, AA.player.castRemains, AA.player.channelRemains)
end

local getManualQueueDuration = function()
    return getManualQueueWait() + AA.spellCastBuffer + 0.5
end

local getManualHoldDuration = function()
    return getManualQueueWait() + AA.spellCastBuffer
end

local manualQueueWindowOpen = function(queueData)
    if queueData.isKick or queueData.stopCastToFinish then
        return true
    end

    return AA.player.castRemains <= AA.spellCastBuffer
            and AA.player.channelRemains <= AA.spellCastBuffer
end

local clearOtherManualQueues = function(queuedKey)
    for key, _ in pairs(AA.ManualSpellQueues) do
        if key ~= queuedKey then
            AA.ManualSpellQueues[key] = nil
        end
    end
end

local holdManualGCD = function(queuedKey)
    AA.cancelHoldGCD()
    AA.holdGCD(queuedKey, getManualHoldDuration(), nil, { maxAttempts = 1000 })
end

AA.manualCastHandler = function(cmdStr, ignoreGCD)
    local argSpellOrSlot, target = SecureCmdOptionParse(cmdStr)

    if ignoreGCD and not AA.IsSpellOnGCD(argSpellOrSlot) then
        return
    end

    if tonumber(argSpellOrSlot) and tonumber(argSpellOrSlot) < 23 then
        local slot = tonumber(argSpellOrSlot)
        local itemID = GetInventoryItemID("player", slot)
        if itemID and AA.GetItemCD(itemID) <= AA.spellCastBuffer then
            AA.protected.RunMacroText("/use " .. slot)
            AA.alert({ message = tostring(GetItemInfo(itemID)), textureLiteral = select(10, GetItemInfo(itemID)) })
        end
    else
        local spellID = tonumber(argSpellOrSlot) or select(7, AA.dep.GetSpellInfo(argSpellOrSlot))
        if spellID then
            if spellID == 11366 and not AA.player.buff(48108) and not AA.player.buff(269651) then
                return
            end

            if spellID == 2645 and AA.player.buff(spellID) then
                AA.CancelAura(2645)
                return
            end

            if AA.activeShapeshiftForms[spellID] and AA.player.buff(spellID) then
                AA.CancelForm()
                return
            end

            local spellObject = AA.Spell(spellID, { cache = true })

            if not spellObject.known or not spellObject.usable or spellObject.cd > AA.gcd then
                return
            end

            local queueDuration = getManualQueueDuration()
            AA.CancelQueuedSpellExcept(spellID)
            holdManualGCD(spellID)
            clearOtherManualQueues(spellID)

            AA.ManualSpellQueues[spellID] = {
                time = AA.time,
                expires = AA.time + queueDuration,
                obj = spellObject,
                target = target,
                isKick = spellObject.interrupt or spellObject.kick,
                isAoE = (spellObject.radius or spellObject.diameter) and true or false,
                stopCastToFinish = (spellID == 45438 or spellID == 110696)
            }
        end
    end
end

AA.AddSlashCallback(function(command)
    if not command:match("cast") then
        return
    end
    command = command:gsub("cast ", "")
    AA.manualCastHandler(command)
end)

AA.addUpdateCallback(function()
    local specialKeyFound = false

    for key, _ in pairs(AA.ManualSpellQueues) do
        if key == 45438 or key == 110696 then
            specialKeyFound = true
            break
        end
    end

    if specialKeyFound then
        for key, _ in pairs(AA.ManualSpellQueues) do
            if key ~= 45438 and key ~= 110696 then
                AA.ManualSpellQueues[key] = nil
            end
        end
    end

    for spellKey, queueData in pairs(AA.ManualSpellQueues) do
        queueData.options = queueData.options or {}
        queueData.options.manual = true
        local spellObj = queueData.obj

        local queueTime = queueData.time
        local alreadyUsed = spellObj and (
                (spellObj.castTime <= 0 and AA.player.used(spellKey, AA.time - queueTime))
                        or AA.player.started(spellKey, AA.time - queueTime)
                        or IsCurrentSpell(spellKey)
        )
        if alreadyUsed or (queueData.expires < AA.time) then
            AA.ManualSpellQueues[spellKey] = nil
        else
            local isKick = queueData.isKick
            local target

            if spellObj and (spellObj.id == 215769 or spellObj.id == 215982) then
                queueData.options.castByID = true
            end

            if type(queueData.target) == "table" then
                target = queueData.target
            elseif queueData.target == "target" then
                target = AA.target
            elseif queueData.target == "focus" then
                target = AA.focus
            elseif queueData.target == "enemyhealer" then
                target = AA.enemyHealer
            elseif queueData.target == "friendlyhealer" then
                target = AA.healer
            elseif queueData.target == "player" then
                target = AA.player
            elseif queueData.target == "arena1" then
                target = AA.arena1
            elseif queueData.target == "arena2" then
                target = AA.arena2
            elseif queueData.target == "arena3" then
                target = AA.arena3
            elseif queueData.target == "arena4" then
                target = AA.arena4
            elseif queueData.target == "arena5" then
                target = AA.arena5
            elseif queueData.target == "party1" then
                target = AA.party1
            elseif queueData.target == "party2" then
                target = AA.party2
            elseif queueData.target == "party3" then
                target = AA.party3
            elseif queueData.target == "party4" then
                target = AA.party4
            elseif queueData.target == "fdps" then
                AA.group.loop(function(member)
                    if member.visible and not member.healer then
                        target = member
                        return true
                    end
                end)
            elseif queueData.target == "partyclosest" then
                target = AA.group.closestLoS
            elseif queueData.target == "enemyclosest" then
                target = AA.enemies.closestLoS
            elseif queueData.target == "anyenemyclosest" then
                target = AA.allEnemies.closestLoS
            elseif queueData.target == "partylowest" then
                target = AA.arena and AA.fgroup.lowest or AA.fgroup.lowestLoS
            elseif queueData.target == "enemylowest" then
                target = AA.arena and AA.enemies.lowest or AA.enemies.lowestLoS
            elseif queueData.target == "offdps" then
                target = AA.enemies.offdps
            elseif (queueData.target == "bht" or queueData.target == "besthealingtarget" or queueData.target == "healingtarget") then
                target = AA.bestHealingTarget
                        and AA.bestHealingTarget.exists
                        and AA.bestHealingTarget or AA.player
            elseif queueData.target == "cursor" then
                queueData.options = queueData.options or {}
                queueData.options.cursor = true
            elseif queueData.target then
                target = AA[queueData.target]
                local targetNameLower = queueData.target:lower()
                AA.fgroup.loop(function(member)
                    if member.visible and member.name and member.name:lower() == targetNameLower then
                        target = member
                        return true
                    end
                end)

                if not target then
                    return
                end
            end

            if spellObj then
                if (spellObj.id == 118 or spellObj.id == 113724) and
                        (AA.player.castID == 133 or AA.player.castID == 2948) then
                    if AA.player.castRemains > 0.5 then
                        if (spellObj.cd <= AA.gcdRemains) and spellObj:Castable(target, { spam = true }) then
                            AA.StopCasting()
                        end
                    end
                end

                if spellObj.id == 45438 and AA.player.buff(45438) then
                    return
                end

                if spellObj.id == 110696 and AA.player.buff(110696) then
                    return
                end

                if queueData.stopCastToFinish and (AA.player.casting or AA.player.channeling) and
                        (spellObj.cd <= AA.gcdRemains + 0.1) then
                    AA.StopCasting()
                    if spellObj.id == 45438 or spellObj.id == 110696 then
                        if type(AA.actor) == "table" then
                            AA.actor.paused = AA.time + AA.buffer + 0.15
                        end
                        spellObj.cd = 0
                        spellObj.cacheLiteral.cd = true
                    end
                end

                queueData.options.ignoreCasting = true
                queueData.options.ignoreChanneling = true
                queueData.options.ignoreGCD = true

                if spellObj.id == 53271 or spellObj.id == 272682 then
                    queueData.options.forceTarget = true
                end

                if spellObj.cd <= AA.spellCastBuffer and manualQueueWindowOpen(queueData) then
                    if isKick then
                        target = target or AA.target
                        if target.exists and not target.casting and not target.channeling then
                            AA.alert("Holding " .. spellObj.name, spellObj.id)
                            return
                        elseif spellObj:Castable(target, { ignoreCasting = true, ignoreChanneling = true }) then
                            if AA.player.casting or AA.player.channeling then
                                AA.StopCasting()
                            end
                        end
                    end

                    AA.CancelQueuedSpellExcept(spellObj.id)

                    if target then
                        if queueData.isAoE then
                            queueData.options.movePredTime = spellObj.castTime + AA.buffer
                            local posX, posY, posZ = spellObj:SmartAoEPosition(target, queueData.options)
                            if posZ and spellObj:AoECast(posX, posY, posZ) then
                                AA.alert(spellObj.name .. " " .. target.classString .. " [Manual]", spellObj.id)
                            end
                        elseif spellObj:Cast(target, queueData.options) then
                            if SpellIsTargeting() then
                                local posX, posY, posZ = target.position()
                                ClickFunction(posX, posY, posZ)
                                AA.alert(spellObj.name .. " [Manual AoE]", spellObj.id)
                            else
                                AA.alert(spellObj.name .. " [Manual]", spellObj.id)
                            end
                        end
                    else
                        if SpellIsTargeting() then
                            SpellStopTargeting()
                            queueData.options.cursor = true
                        end

                        if spellObj:Cast(nil, queueData.options) then
                            if queueData.options.cursor then
                                AA.alert(spellObj.name .. " [@Cursor]", spellObj.id)
                            else
                                if SpellIsTargeting() then
                                    SpellStopTargeting()
                                    queueData.options.cursor = true
                                    spellObj:Cast(nil, queueData.options)
                                    AA.alert(spellObj.name .. " [@Cursor]", spellObj.id)
                                else
                                    AA.alert(spellObj.name .. " [Manual]", spellObj.id)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end)
