-- PORTED TO AA -- aa/ported/dep/control.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/control.lua.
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

local StopAutoRun = AA.protected.StopAutoRun
local MoveForwardStop = AA.protected.MoveForwardStop
local MoveBackwardStop = AA.protected.MoveBackwardStop
local StrafeLeftStop = AA.protected.StrafeLeftStop
local TurnRightStop = AA.protected.TurnRightStop
local AscendStop = AA.protected.AscendStop
local StrafeRightStop = AA.protected.StrafeRightStop
local TurnLeftStop = AA.protected.TurnLeftStop
local TurnOrActionStart = AA.protected.TurnOrActionStart
local TurnOrActionStop = AA.protected.TurnOrActionStop
local CameraOrSelectOrMoveStart = AA.protected.CameraOrSelectOrMoveStart
local CameraOrSelectOrMoveStop = AA.protected.CameraOrSelectOrMoveStop
local TargetUnit = AA.protected.TargetUnit

local SetCVar = SetCVar
local GetCVar = GetCVar
local IsMouseButtonDown = IsMouseButtonDown

local Object = AA.Object or Object

local movementKeys = {
    "MoveForwardStart",
    "MoveBackwardStart",
    "StrafeLeftStart",
    "StrafeRightStart",
    "StrafeLeftStop",
    "StrafeRightStop",
    "JumpOrAscendStart"
}

AA.controlFacing = function(duration)
    if AA.facingBlocked then
        return
    end

    duration = duration or AA.tickRate * 6
    AA.debug.control("Controlling facing for " .. duration .. " seconds")

    SetCVar("deselectOnClick", "0")
    local targetObj = Object("target")

    TurnOrActionStop()
    CameraOrSelectOrMoveStop()
    AA._OVERRIDE("TurnOrActionStart", "CameraOrSelectOrMoveStart")
    AA._OVERRIDE("TurnRightStart")
    AA._OVERRIDE("TurnLeftStart")

    AA.facingBlocked = true
    AA.releaseFacingTime = AA.time + duration

    if targetObj then
        TargetUnit(targetObj)
    end
end

AA.releaseFacing = function()
    if not AA.facingBlocked then
        return
    end

    AA.debug.control("Releasing facing control")

    local targetObj = Object("target")

    AA._RESTORE("CameraOrSelectOrMoveStart")
    AA._RESTORE("TurnOrActionStart")
    AA._RESTORE("TurnOrActionStop")
    AA._RESTORE("TurnRightStart")
    AA._RESTORE("TurnLeftStart")
    AA._RESTORE("TurnLeftStop")

    local rightDown = IsMouseButtonDown("RightButton")
    local leftDown = IsMouseButtonDown("LeftButton")

    if leftDown then
        CameraOrSelectOrMoveStart()
    else
        CameraOrSelectOrMoveStop()
    end

    if rightDown then
        TurnOrActionStart()
    end

    SetCVar("deselectOnClick", GetCVar("deselectOnClick"))
    AA.facingBlocked = nil
    AA.movementControlsFacing = nil

    if targetObj then
        TargetUnit(targetObj)
    end
end

AA.StopMoving = function()
    if AA.botForceMove and AA.botForceMove.ignoreCasting then
        AA.debug.bgbot("Forced movement: ignoring stop movement request")
        return
    end

    if AA.player.moving then
        AA.protected.MoveBackwardStart()
    end

    StopAutoRun()
    MoveForwardStop()
    MoveBackwardStop()
    StrafeLeftStop()
    StrafeRightStop()
    TurnLeftStop()
    TurnRightStop()
    AscendStop()
    CameraOrSelectOrMoveStop()

    if AA.player.moving and (AA.bgbot or AA.arenabot) then
        AA.player.moveTo()
    end
end

AA.controlMovement = function(duration, controlFacing)
    if AA.movementLocked then
        return
    end

    duration = duration or AA.tickRate * 6
    AA.debug.control("Controlling movement for " .. (duration) .. " seconds")

    AA.StopMoving()

    local movementControlsFacing = controlFacing and not AA.facingBlocked
    if controlFacing then
        AA.controlFacing(duration)
    end

    for i = 1, #movementKeys do
        AA._OVERRIDE(movementKeys[i])
    end
    AA.movementLocked = true
    AA.movementControlsFacing = movementControlsFacing
    AA.releaseMovementTime = AA.time + duration
end

AA.releaseMovement = function()
    if not AA.movementLocked then
        return
    end

    AA.debug.control("Releasing movement control")

    for i = 1, #movementKeys do
        AA._RESTORE(movementKeys[i])
    end
    AA.movementLocked = nil

    local releaseFacing = AA.movementControlsFacing
    AA.movementControlsFacing = nil
    if releaseFacing then
        AA.releaseFacing()
    end
end

AA.controlJumping = function(duration)
    if AA.jumpBlocked then
        return
    end

    duration = duration or 0
    AA.debug.control("Controlling jumping for " .. duration .. " seconds")

    AA._OVERRIDE("JumpOrAscendStart")
    AA._OVERRIDE("JumpOrAscendStop")

    AA.jumpBlocked = true
    AA.releaseJumpTime = AA.time + duration
end

AA.releaseJumping = function()
    if not AA.jumpBlocked then
        return
    end

    AA.debug.control("Releasing jump control")

    AA._RESTORE("JumpOrAscendStart")
    AA._RESTORE("JumpOrAscendStop")
    AA.jumpBlocked = nil
end

AA.onTick(function()
    if AA.releaseFacingTime and (AA.time > AA.releaseFacingTime) then
        AA.releaseFacing()
        AA.releaseFacingTime = nil
    end

    if AA.releaseMovementTime and (AA.time > AA.releaseMovementTime) then
        AA.releaseMovement()
        AA.releaseMovementTime = nil
    end

    if AA.releaseJumpTime and (AA.time > AA.releaseJumpTime) then
        AA.releaseJumping()
        AA.releaseJumpTime = nil
    end
end)
