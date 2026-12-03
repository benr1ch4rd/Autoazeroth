-- aa/systems/click_to_move.lua
-- Click-to-move as a first-class, script-facing API.
--
-- === WHY THIS EXISTS =====================================================
--
-- V2 has two movement drivers and, until now, only one of them was reachable
-- from a script:
--
--   * aa/systems/steering.lua  -- WASD key-steering. Ours, and the one the
--                                 navigation stack is being moved onto.
--   * click-to-move            -- the engine's own primitive. The engine's whole
--                                 travel stack bottoms out in MoveTo
--                                 (utils/nav.lua:362), but that happens INSIDE
--                                 their code. Nothing exposed it to us, so a
--                                 script author had no sanctioned way to say
--                                 "walk to this point" without key-steering.
--
-- Owner request 2026-08-01: keep click-to-move available as an API even though
-- navigation moves to key movement -- "it may be useful for script devs at some
-- point". This is that surface. It is deliberately thin: one call to go, one to
-- stop, one to ask whether it is usable at all.
--
-- === WHY NOT JUST LET SCRIPTS CALL MoveTo ================================
--
-- Three reasons, all of which have bitten this project already:
--
--   1. MoveTo is a PROTECTED function. It has to be reached through the
--      unlocker, and the correct route differs by adapter. A script that hard-
--      codes one route breaks on the other.
--   2. Nothing would stop it fighting Steering. Key movement and click-to-move
--      issue contradictory orders to the same character: a held W plus a CTM
--      destination is a character that walks past its target forever. So To()
--      stops Steering first, and that interlock has to live somewhere both
--      drivers agree on.
--   3. The "not our turn to drive" gates -- paused, AA.Engine.movementLocked, dead
--      -- are not optional. The engine sets movementLocked to hold still through a
--      cast (lock/n.lua:48-55 replaces the movement globals with no-ops while
--      it is set), so a script that ignores it is fighting the engine.
--
-- === RESOLUTION ==========================================================
--
-- Nothing is captured at file scope. Probed on this build 2026-08-01:
-- MoveTo and ClickToMove are present as _G functions, in the unlocker chunk
-- env, and MoveTo additionally under AA.Engine.protected. We try the protected
-- route first and fall back, rather than assuming one.
--
-- A nil capture at load is the exact defect class that cost this project
-- Spell.lua:935 -- see steering.lua's identical note.
local Host, AA = ...

local CTM = { name = "ClickToMove" }

-- Call a protected movement native by name. Returns ok.
--
-- Host.Unlock(Host[name], ...) invokes the protected function with the given arguments --
-- the same route steering.lua's press() uses, which passes no arguments. We
-- pass coordinates, so this is that call with a payload, not a new mechanism.
local function callProtected(name, ...)
    -- No Host.Unlock or no such native: refuse (no bare/_G fallback).
    if not (type(Host.Unlock) == "function" and type(Host[name]) == "function") then
        return false
    end
    return (pcall(Host.Unlock, Host[name], ...))
end

local function resolvable(name)
    return type(Host.Unlock) == "function" and type(Host[name]) == "function"
end

-- === GATES ===============================================================
--
-- Same set steering.lua:347 refuses to drive on. Kept in step deliberately: two
-- movement drivers that disagree about when it is safe to move is worse than
-- either policy on its own.
local function blockedBy()
    if AA.paused then return "paused" end
    local LN = AA.Engine
    if LN then
        if LN.movementLocked then return "movementLocked" end
        if LN.facingBlocked then return "facingBlocked" end
    end
    -- A GHOST MUST BE ALLOWED TO MOVE. This tested UnitIsDeadOrGhost, which is
    -- TRUE for a released ghost -- and a ghost running back to its corpse is the
    -- entire point of aa/systems/recovery.lua. The result, measured live: the
    -- character died, Recovery went active, found the corpse at (4465,-3048,56),
    -- and then every single move it issued came back "ClickToMove refused: dead"
    -- once a second, forever. Recovery was working; it had no legs.
    --
    -- UnitIsDead is the corpse state (cannot move, and nothing should try).
    -- UnitIsGhost is released-and-running, which is normal movement.
    local isGhost = AA.SafeBool(false, function() return UnitIsGhost("player") end)
    if not isGhost and AA.SafeBool(false, function() return UnitIsDead("player") end) then
        return "dead"
    end
    -- A CAST IN FLIGHT (Forever): a click-to-move walks and breaks it, and this
    -- driver had no such gate -- Steering's hold did not cover it. AA.CastHold
    -- (aa/classic/framework.lua) is bounded by the cast's own end time; false
    -- on retail.
    local hold = false
    pcall(function() hold = type(AA.CastHold) == "function" and AA.CastHold() == true end)
    if hold then return "casting" end
    return nil
end

-- === PUBLIC ==============================================================

-- Is click-to-move usable at all on this build/adapter?
function CTM:Available()
    return resolvable("MoveTo")
end

-- Walk to a world position. Returns ok, err.
--
-- Stops Steering first: the two drivers must never both own the character. That
-- is not a courtesy, it is the difference between arriving and orbiting.
local JIT_MIN_YD, JIT_MAX_YD = 0.25, 0.6

function CTM:To(x, y, z, opts)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y and z) then
        return false, "To(x, y, z) needs three numbers"
    end
    if not self:Available() then
        return false, "click-to-move is not available on this build"
    end

    local why = blockedBy()
    if why then
        AA.Log:Debug("ClickToMove", "refused: %s", why)
        return false, why
    end

    -- Click exactly the same coordinate every time and the destination ring on
    -- the ground is a fingerprint. OPT-IN (opts.jitter = true): most callers aim at
    -- a precise spot (ceiling-egress hop, stuck recovery, boarding points) and a
    -- 0.6 yd miss there is a bug, not camouflage. Only a caller that is closing on
    -- something it will interact with from a distance asks for it.
    local jr = 0
    if type(opts) == "table" and opts.jitter == true then
        jr = JIT_MIN_YD + math.random() * (JIT_MAX_YD - JIT_MIN_YD)
    end
    if jr > 0 then
        local a = math.random() * math.pi * 2
        x = x + math.cos(a) * jr
        y = y + math.sin(a) * jr
    end

    local ST = AA.Steering
    if ST and ST:IsActive() then
        ST:Stop()
        AA.Log:Debug("ClickToMove", "stopped key-steering before handing over.")
    end

    if not callProtected("MoveTo", x, y, z) then
        return false, "MoveTo call failed"
    end
    self._dest = { x = x, y = y, z = z }
    AA.Log:Debug("ClickToMove", "-> %.1f, %.1f, %.1f", x, y, z)
    return true
end

-- Cancel movement.
--
-- There is no single "cancel click-to-move" native visible on this build, so we
-- do what the engine's own StopMoving does (dep/control.lua:96-115): issue the STOP
-- half of every movement primitive. Doing it ourselves rather than calling
-- AA.Engine.StopMoving means this works with the engine gate off and with the
-- vendored tree never loaded -- and it skips their botForceMove early-return,
-- which exists to let THEIR bot override a stop and would silently swallow ours.
local STOPS = {
    "MoveForwardStop", "MoveBackwardStop",
    "StrafeLeftStop", "StrafeRightStop",
    "TurnLeftStop", "TurnRightStop",
    "AscendStop",
}

function CTM:Stop()
    self._dest = nil
    local any = false
    for i = 1, #STOPS do
        if callProtected(STOPS[i]) then any = true end
    end
    -- StopAutoRun is what actually clears a CTM destination rather than a held
    -- key; it is separate from the STOPS list because it has no Start partner.
    callProtected("StopAutoRun")
    return any
end

-- The last destination handed to To(), or nil. Advisory only -- we do not poll
-- the engine, so this says "what we asked for", not "where it is going".
function CTM:Destination()
    local d = self._dest
    if not d then return nil end
    return d.x, d.y, d.z
end

AA.ClickToMove = CTM
return CTM
