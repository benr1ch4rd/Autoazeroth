-- aa/systems/rotation_control.lua
-- The ONE thing anything says about whether the combat rotation may act.
--
-- WHY THIS EXISTS
--
-- AA.Combat:SetNoPull(true) does NOT simply "switch the rotation OFF". Instead,
-- it ARMS A SUPERVISOR over AA.Engine.enabled (see aa/systems/combat.lua:45-57):
-- the supervisor holds AA.Engine.enabled false while the player is demonstrably out
-- of combat, and RELEASES it the instant they enter one, on three independent
-- signals (UnitAffectingCombat, AA.Threat:GetEngagedCount() > 0, or a live
-- hostile target they hold), re-checking on a 100ms ticker.
--
-- MEASURED INCIDENT (2026-08-02): a mob attacked mid-gather and nothing fought
-- back. At the moment measured: AA.Engine.enabled=true, rotation loaded/selected/
-- active. The cause was NOT suppression -- it was hasTarget=false. The supervisor
-- worked correctly; this is being investigated separately. Do NOT design around
-- it here.
--
-- "Avoid combat" and "fight back" today use the same supervisor, and every
-- caller was reaching for SetNoPull directly. This is that supervisor behind one
-- door, so the policy (Task 2: enable on the combat edge) lives in one place.
--
-- SECOND REASON: the basic tier. Advanced rotations run on the vendored engine
-- engine; basic rotations will run on V1's engine when it is ported. Both
-- answer the same three questions, so the gatherer talks to this and never to
-- an engine.
--
-- CRITICAL: do not add a second combat-edge mechanism here. Combat:_supervise
-- already owns that supervision, and two things driving one flag on a 100ms
-- ticker is precisely how this codebase produced its orphaned-actor and
-- stop-path bugs.
local Host, AA = ...

local RC = { name = "RotationControl" }

-- Is there an engine loaded that we can actually drive?
--
-- False is not an error: a user may gather with no rotation at all. It means
-- "nothing will defend you", which the caller reports once, by name, rather
-- than silently gathering undefended.
function RC:IsAvailable()
    if not AA.Combat then return false end
    if type(AA.Combat.HasRotation) ~= "function" then return false end
    local ok, has = pcall(function() return AA.Combat:HasRotation() end)
    return (ok and has) and true or false
end

-- Let the rotation act. Safe to call repeatedly; the underlying SetNoPull
-- early-returns when already in the requested state.
function RC:Enable()
    if not AA.Combat or type(AA.Combat.SetNoPull) ~= "function" then return false end
    local ok, result = pcall(function() return AA.Combat:SetNoPull(false) end)
    return ok and result
end

-- Stop the rotation pulling. This DISABLES it -- see the header.
function RC:Disable()
    if not AA.Combat or type(AA.Combat.SetNoPull) ~= "function" then return false end
    local ok, result = pcall(function() return AA.Combat:SetNoPull(true) end)
    return ok and result
end

-- True when the rotation is currently suppressed by us.
function RC:IsSuppressed()
    if not AA.Combat or type(AA.Combat.GetNoPull) ~= "function" then return false end
    local ok, v = pcall(function() return AA.Combat:GetNoPull() end)
    return (ok and v) and true or false
end

AA.RotationControl = RC
return RC
