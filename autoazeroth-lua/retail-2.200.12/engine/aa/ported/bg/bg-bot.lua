-- PORTED TO AA -- aa/ported/bg/bg-bot.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/bg/bg-bot.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local MoveForwardStop = AA.protected.MoveForwardStop
local MoveBackwardStop = AA.protected.MoveBackwardStop
local StrafeLeftStop = AA.protected.StrafeLeftStop
local StrafeRightStop = AA.protected.StrafeRightStop
local JumpOrAscendStart = AA.protected.JumpOrAscendStart
local StrafeRightStart = AA.protected.StrafeRightStart
local StrafeLeftStart = AA.protected.StrafeLeftStart
-- DELIBERATE DEVIATION (2026-11-28): the queue jiggle below called these six
-- bare, so they resolved to Blizzard's protected functions and every jiggle
-- raised ADDON_ACTION_FORBIDDEN ('*** ForceTaint_Strong ***'). Bound to the
-- Unlock'd entries like the movement locals above.
local MoveForwardStart = AA.protected.MoveForwardStart
local MoveBackwardStart = AA.protected.MoveBackwardStart
local TurnLeftStart = AA.protected.TurnLeftStart
local TurnRightStart = AA.protected.TurnRightStart
local TurnLeftStop = AA.protected.TurnLeftStop
local TurnRightStop = AA.protected.TurnRightStop

local player = AA.player

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "bgbot" then
        return
    end

    if not AA.bgbot and AA.player.debuff(26013) then
        AA.alert(AA.colors.red .. "Cannot enable - Deserter active!", 26013)
        return
    end

    if AA.bgbot and AA.player.debuff(26013) then
        AA.bgbot = false
        return
    end

    AA.bgbot = not AA.bgbot
    if AA.bgbot then
        AA.alert({
            message = AA.colors.green .. "Battleground Bot - Enabled",
            texture = AA.retail and 156621 or 301091,
            spam = true
        })
        AA.AntiAFK:Enable(true)
        return
    end

    AA.alert({
        message = AA.colors.red .. "Battleground Bot - Disabled",
        texture = AA.retail and 156618 or 301089,
        spam = true
    })
    AA.AntiAFK:Disable(true)
end)

local lastJumpTime = 0
local nextJumpInterval = 25 + math.random() * 65
local lastQueueAttempt = 0
local lastJiggleTime = 0
local jiggleDirection = 1
local nextJiggleInterval = math.random() * 0.4 + 0.2
local lastJiggleCallTime = 0
local pauseStoppedMovement = false

local function RandomJump()
    if AA.player.combat then
        return
    end

    if AA.prep then
        return
    end

    if not AA.player.moving then
        return
    end

    local target = AA.target
    if player.melee
            and target.exists
            and target.enemy
            and target.meleeRange then
        return
    end

    local currentTime = AA.time
    if currentTime - lastJumpTime >= nextJumpInterval then
        if not IsFalling() and not IsFlying() then
            JumpOrAscendStart()
            lastJumpTime = currentTime
            nextJumpInterval = 25 + math.random() * 65
            AA.debug.bgbot("Jumping")
        end
    end
end

local function JiggleMovement()
    if AA.prep then
        return
    end

    local currentTime = AA.time
    lastJiggleCallTime = currentTime

    if currentTime - lastJiggleTime > nextJiggleInterval then
        lastJiggleTime = currentTime
        -- Do not alternate on every beat: pick a fresh direction and length each
        -- time. A perfectly alternating strafe is a very readable pattern.
        jiggleDirection = (math.random() < 0.5) and -1 or 1
        nextJiggleInterval = 0.35 + math.random() * 0.75
    end

    -- Strafing in place is a signature: the character never moves, only the
    -- lateral key flips. Walk a short arc forward or back and drift the camera a
    -- little instead, which is what a bored player actually does.
    pcall(function()
        MoveBackwardStop(); MoveForwardStop()
        StrafeRightStop(); StrafeLeftStop()
        TurnLeftStop(); TurnRightStop()
    end)

    if jiggleDirection > 0 then
        pcall(MoveForwardStart)
        if math.random() < 0.4 then pcall(TurnLeftStart) end
        AA.After(nextJiggleInterval, function()
            pcall(function() MoveForwardStop(); TurnLeftStop(); TurnRightStop() end)
        end)
    else
        pcall(MoveBackwardStart)
        if math.random() < 0.4 then pcall(TurnRightStart) end
        AA.After(nextJiggleInterval, function()
            pcall(function() MoveBackwardStop(); TurnLeftStop(); TurnRightStop() end)
        end)
    end

    AA.debug.bgbot("Jiggling")
end

local function GetMeleeTarget(enemyList)
    local closestBestEnemy = enemyList.score(function(enemy)
        local score = 0

        if AA.bestEnemyMeleeTarget and enemy.isUnit(AA.bestEnemyMeleeTarget) then
            score = score + 5
        end
        if AA.bestEnemyTarget and enemy.isUnit(AA.bestEnemyTarget) then
            score = score + 10
        end

        if enemy.defensives().best > 0 then
            score = score - 15
        end
        score = score - enemy.dist
        return score
    end)

    return closestBestEnemy, "Moving to closest best enemy target"
end

local function GetHealerSafePosition()
    local enemiesAroundPlayer15 = AA.enemies.around(player, 15, function(enemy)
        return not enemy.dead and enemy.los
    end)

    if enemiesAroundPlayer15 == 0 then
        return
    end

    local bestFriendToMoveTo = AA.group
                                    .filter(function(friend)
        if friend.dead then
            return
        end

        if not AA.player.isUnit(AA.bestHealingTarget)
                and friend.distanceTo(AA.bestHealingTarget) > 35 then
            return
        end

        return true
    end)
                                    .score(function(friend)
        local score = 0

        local distToHealTarget = friend.distanceTo(AA.bestHealingTarget)
        score = score - distToHealTarget

        local enemiesAroundFriend = AA.enemies.around(friend, 30, function(enemy)
            return not enemy.dead and enemy.los
        end)
        score = score - (enemiesAroundFriend * 50)
        score = score - (friend.dist * 0.5)

        return score
    end)

    if not bestFriendToMoveTo or not bestFriendToMoveTo.exists then
        return
    end

    return bestFriendToMoveTo, "Healer moving to safe position near " .. bestFriendToMoveTo.name
end

local function GetHealerTarget()
    local friendsAroundPlayerCount = AA.group.around(AA.player, 40, function(friend)
        return not friend.dead and friend.los
    end)

    if friendsAroundPlayerCount == 0 then
        return nil
    end

    local safePosition, safeReason = GetHealerSafePosition()
    if safePosition then
        return safePosition, safeReason
    end

    local distance = AA.bestHealingTarget.dist
    if distance > 35 then
        return AA.bestHealingTarget, "Moving to stay within 35 yards of healing target"
    end

    return nil, "Healer staying put - within range of healing target"
end

local function GetRangedSafePosition()
    local enemiesAroundPlayer15 = AA.enemies.around(player, 15, function(enemy)
        return not enemy.dead and enemy.los
    end)

    if enemiesAroundPlayer15 == 0 then
        return
    end

    local bestFriendToMoveTo = AA.group
                                    .within(40)
                                    .filter(function(friend)
        if friend.dead then
            return
        end

        return true
    end)
                                    .score(function(friend)
        local score = 0

        local distToCurrentTarget = friend.distanceTo(AA.target)
        score = score - distToCurrentTarget

        local enemiesAroundFriend = AA.enemies.around(friend, 30, function(enemy)
            return not enemy.dead and enemy.los
        end)
        score = score - (enemiesAroundFriend * 50)
        score = score - (friend.dist)

        return score
    end)

    if not bestFriendToMoveTo or not bestFriendToMoveTo.exists then
        return
    end

    return bestFriendToMoveTo, "Ranged moving to safe position near " .. bestFriendToMoveTo.name
end

local function GetRangedTarget()
    local safePosition, safeReason = GetRangedSafePosition()
    if safePosition then
        return safePosition, safeReason
    end

    local enemiesAround40 = AA.enemies.around(AA.player, 40, function(enemy)
        return not enemy.dead and enemy.los
    end)

    if enemiesAround40 <= 1
            and AA.target.exists
            and AA.target.enemy
            and AA.target.dist > 35 then
        return AA.target, "Moving to stay within 35 yards of target"
    end

    return nil, "Ranged staying put - within range of target"
end

local function GetBestFriendWithActivity()
    local bestFriend = AA.group
                            .filter(function(friend)
        return not friend.dead
    end)
                            .score(function(friend)
        local score = 0

        local friendsAroundCount = AA.group.around(friend, 40, function(friendOfFriend)
            return not friendOfFriend.dead and friend.losOf(friendOfFriend)
        end)

        if friendsAroundCount == 0 then
            score = score - 2000
        end

        if not friend.moving then
            score = score - 250
        end

        score = score + friendsAroundCount * 500

        local enemiesAroundCount = AA.enemies.around(friend, 40, function(enemy)
            return not enemy.dead and friend.losOf(enemy)
        end)

        if enemiesAroundCount == 0 then
            score = score - 4000
        end

        if friend.combat then
            score = score + 200
        end

        if not AA.prep and not friend.moving then
            score = score - 200
        end

        if AA.prep and friend.moving then
            score = score - 200
        end

        score = score + enemiesAroundCount * 250
        if not AA.player.healer then
            score = score + enemiesAroundCount * 250

            if friend.healer then
                score = score + 1000
            else
                local healerNearby = AA.group.find(function(ally)
                    return ally.healer and not ally.dead and ally.distanceTo(friend) <= 40
                end)
                if healerNearby then
                    score = score + 1000
                end
            end
        end
        score = score - (friend.dist * 10)

        return score
    end)

    return bestFriend, "Moving to best friend with most activity"
end

local function GetTargetToMoveTo()
    if AA.prep then
        if AA.mapID == 1803 then
            return
        end

        if AA.mapID == 607 then
            return
        end

        local interactObject = AA.objects.find(function(object)
            if not AA.interactableObjects or not AA.interactableObjects[object.id] then
                return false
            end

            local data = AA.interactableObjects[object.id]
            if data.condition and not data.condition() then
                return false
            end

            return object.distLiteral < 100
        end)

        if interactObject then
            return interactObject, "Moving to Interact Object during prep", true
        end
    end

    local enemyCountAroundUs40, _, enemyListAroundUs40 = AA.enemies.around(AA.player, 40, function(enemy)
        return not enemy.dead and enemy.los
    end)

    if enemyCountAroundUs40 == 0 then
        return GetBestFriendWithActivity()
    end

    if AA.player.healer then
        local friendCountAroundUs40 = AA.group.around(AA.player, 40, function(friend)
            return not friend.dead and friend.los
        end)

        if friendCountAroundUs40 == 0 then
            return GetBestFriendWithActivity()
        end
    end

    if AA.player.melee and enemyCountAroundUs40 > 0 then
        return GetMeleeTarget(enemyListAroundUs40)
    end

    if AA.player.healer then
        return GetHealerTarget()
    end

    if AA.player.ranged then
        return GetRangedTarget()
    end

    return GetBestFriendWithActivity()
end

local function MovingThroughTeleporter(target)
    if AA.mapID ~= 628 then
        return target
    end

    if target.los then
        return target
    end

    local myFaction = GetBattlefieldArenaFaction()
    local teleporterIds = myFaction == 1 and { 195315, 195316 } or { 195312, 195313 }

    local teleporter = AA.objects
                            .filter(function(obj)
        local isTeleporter = false
        for _, id in ipairs(teleporterIds) do
            if obj.id == id then
                isTeleporter = true
                break
            end
        end

        if not isTeleporter then
            return
        end

        local teleporterToTarget = obj.distanceTo(target)
        local ourDistToTarget = target.dist

        return obj.dist < ourDistToTarget and
                (teleporterToTarget < ourDistToTarget or math.abs(teleporterToTarget - ourDistToTarget) <= 10)
    end)
                            .score(function(obj)
        return (100 - obj.dist) + (50 - obj.distanceTo(target))
    end)

    if teleporter then
        AA.debug.bgbot("Teleporter needs to be taken in order to reach target.")
        if teleporter.distLiteral < 8 then
            teleporter:interact()
        end

        return teleporter
    end

    return target
end

local function Move()
    if AA.prep then
        if AA.mapID == 1803 then
            return
        end

        if AA.mapID == 607 then
            return
        end
    end

    if AA.player.drinking
            and AA.player.manaPct < 90
            and AA.bestHealingTarget.hpa > 70
    then
        AA.debug.bgbot("Drinking")
        return
    end

    if AA.movementLocked then
        AA.StopMoving()
        AA.debug.bgbot("Movement locked")
        return
    end

    if AA.CastingSpell and not AA.spells.castableWhileMoving[AA.CastingSpell] then
        AA.StopMoving()
        AA.debug.bgbot("Casting spell, not moving!")
        return
    end

    if lastJiggleCallTime > 0 and AA.time - lastJiggleCallTime > 1 then
        AA.StopMoving()
        lastJiggleCallTime = 0
        AA.debug.bgbot("Reset stuck movement")
    end

    local moveTarget, debug, close = GetTargetToMoveTo()
    AA.debug.bgbot("DEBUG: " .. (moveTarget and tostring(moveTarget.name) or "nil") .. " - " .. tostring(debug))

    RandomJump()
    if not moveTarget or not moveTarget.exists then
        if AA.target.exists and not AA.target.playerFacing60 then
            AA.debug.bgbot("Facing target")
            AA.target.face()
        end

        JiggleMovement()
        return
    end

    if player.stuckFor() >= 2 then
        AA.debug.bgbot("Stuck, jiggling")
        JiggleMovement()
    end

    if not close and moveTarget.distLiteral < (moveTarget.player and moveTarget.friend and 12 or 4) then
        player.moveTo()
        AA.debug.bgbot("Reached moving target, staying put.")
        return
    end

    moveTarget = MovingThroughTeleporter(moveTarget)
    local path = AA.path(player, moveTarget)

    if not AA.MovePath(path) then
        moveTarget.moveTo()
        AA.debug.bgbot("No path, moving to target")
        return
    end

    AA.DrawPath(path)
end

AA.onTick(function()
    if AA.pause > AA.time then
        if AA.bgbot and AA.player.moving and not pauseStoppedMovement then
            AA.enabled = false
            AA.StopMoving()
            pauseStoppedMovement = true
        end

        return
    end

    if not AA.bgbot then
        return
    end
    pauseStoppedMovement = false

    if AA.instanceType2 ~= "pvp" then
        if not AA.tbc and AA.saved.bgbot_auto_queue then
            if AA.IsInQueue() then
                AA.AcceptQueue()
                return
            end
            if AA.IsInTrainingGroundQueue() then
                AA.AcceptTrainingGroundQueue()
                return
            end

            local currentTime = AA.time
            if currentTime - lastQueueAttempt < 5 then
                return
            end

            local selectedQueues = AA.saved.bgbot_queue_types
            if selectedQueues and type(selectedQueues) == "table" then
                for queueType, enabled in pairs(selectedQueues) do
                    if enabled then
                        AA.Queue(tonumber(queueType) or queueType, true)
                    end
                end
                lastQueueAttempt = currentTime
            end
        end

        return
    end

    if not AA.enabled then
        AA.StopMoving()
    end
    AA.enabled = true

    local winner = GetBattlefieldWinner()
    if winner then
        AA.After(2, function()
            AA.StopMoving()
            LeaveBattlefield()
            LFGTeleport(true) -- For leaving training ground
            AA.debug.bgbot("Auto-leaving finished battlefield")
        end)
    end

    if AA.player.dead then
        if not AA.player.ghost then
            AA.After(1, function()
                RepopMe()
                AA.StopMoving()
                AA.debug.bgbot("Repop")
            end)
        end

        return
    end

    local enemiesAround = AA.enemies.around(AA.player, 50, function(enemy)
        return not enemy.dead and enemy.los
    end)

    if AA.player.healer
            and not AA.player.combat
            and not AA.player.mounted
            and not AA.player.drinking
            and enemiesAround == 0
            and AA.player.manaPct < 50
            and AA.Drink({ stopMoving = true }) then
        AA.debug.bgbot("Start drinking")
        return
    end

    if IsOutdoors()
            and AA.prepRemains < 15
            and not AA.player.combat
            and not AA.player.mounted
            and not AA.player.drinking
            and enemiesAround == 0
            and AA.bestHealingTarget.hpa > 80 then
        AA.debug.bgbot("Mount")
        AA.controlMovement(1.5 + AA.spellCastBuffer)
        -- PROTECTED: bare SummonByID from engine code is ADDON_ACTION_FORBIDDEN.
        -- RAW function through Host.Unlock; no Unlock = no call.
        local H = unlocker
        local journal = H and H.C_MountJournal
        local summon = type(journal) == "table" and journal.SummonByID or nil
        if H and type(H.Unlock) == "function" and type(summon) == "function" then
            pcall(H.Unlock, summon, 0)
        elseif AA.Log then
            AA.Log:Debug("Engine", "bg-bot mount refused: no Host.Unlock / C_MountJournal.SummonByID")
        end
        return
    end

    local spellQueued = AA.SpellQueued
    if spellQueued then
        local spellObj = AA.Spell(spellQueued, { cache = true })
        if spellObj.castTime > 0 then
            AA.debug.bgbot("Spell queued - controlling movement")
            AA.controlMovement(spellObj.castTime + AA.spellCastBuffer * 2)
            return
        end
    end

    if AA.player.ccRemains > 3 then
        AA.After(1, function()
            AA.SafeTrinket()
            AA.debug.bgbot("Trinket")
        end)
    end

    if enemiesAround > 0 and AA.player.mounted then
        local shouldDismount = false

        if not player.melee then
            shouldDismount = true
        elseif AA.target.exists and AA.target.enemy and AA.target.meleeRange then
            shouldDismount = true
        end

        if shouldDismount then
            AA.debug.bgbot("Dismount")
            -- PROTECTED: RAW Dismount through Host.Unlock, never bare.
            local H = unlocker
            if H and type(H.Unlock) == "function" and type(H.Dismount) == "function" then
                pcall(H.Unlock, H.Dismount)
            elseif AA.Log then
                AA.Log:Debug("Engine", "bg-bot dismount refused: no Host.Unlock / Host.Dismount")
            end
        end
    end

    Move()
end)
