-- aa/systems/face_owner.lua
-- AA.FaceOwner -- who may turn the character this tick.
--
-- Owner, 2026-10-15 (classic_beta): "Enemy facing & movement fighting over
-- camera angle, needs to be fixed".
--
-- === THE FIGHT, AS FOUND IN THE CODE =====================================
--
-- Four things write the character's facing, and nothing decided between them:
--
--   1. Steering's route turn (steering.lua _followTurn / the recovery turn),
--      50 Hz, toward the next stretch of route.
--   2. The Classic rotation's cast face (aa/classic/framework.lua Classic.Face),
--      every rotation tick the target is more than ~34 deg off -- and it did
--      NOT look at whether a route is being walked. Mid-walk in a fight it
--      turned one step toward the enemy, Steering turned one step back toward
--      the route 20 ms later, and so on: the view swung back and forth.
--   3. AA.Facing (aa/systems/facing.lua), whenever we are attacked: it HELD the
--      A/D turn keys, also without looking at a route -- a key-turn against
--      Steering's SetPlayerFacing, and Steering's own key reconcile could
--      release the key it was holding, so it re-pressed it next tick.
--   4. The stationary face (Steering:FacePoint, quest engine faceStop, bot_move
--      HoldFacing), which could look at a different unit than the rotation.
--
-- And none of them looked at the PLAYER. While right-mouse is held (mouselook)
-- the client ties the character's facing to the camera; every SetPlayerFacing
-- then pulls it against the mouse, and A/D turn into strafes.
--
-- === THE RULES ===========================================================
--
--   * The player steering with a HELD right mouse button wins over everything
--     (classic flavours only; retail keeps its old behaviour): no facing
--     writes, and Steering yields its keys (it keeps the route and resumes on
--     release). Both reads must say so -- IsMouselooking() AND the button
--     down -- so a toggled or addon mouselook with no button held never
--     freezes the bot. `facing.yield_to_mouse` (Settings > Combat) turns the
--     yield off.
--   * A rotation's cast face (combat) wins over the route turn AND over the
--     stationary face. Its claim holds them off for COMBAT_HOLD after the last
--     request, so two facers cannot alternate tick by tick.
--   * Bounded: a fight episode (claims less than EPISODE_GAP apart) that has
--     held a WALKING route's turn for COMBAT_MAX gives way, and the route turns
--     unopposed for MOVE_GUARD while it is still walking. A route walked in a
--     fight is usually a dodge, a pull-back or a walk to the mob -- it must
--     never be pinned indefinitely by a rotation that keeps asking to face
--     something off to the side.
--   * A retreat (Fleeing) or a pull-back walk (PullControl HoldFire) never
--     waits on a combat claim at all.
--   * AA.Facing is the fallback: it turns only when no route is being walked
--     and nobody else has faced anything in the last QUIET seconds.
--
-- Decision logic takes the clock as an argument, so tools/test_face_owner.lua
-- runs it offline.
local Host, AA = ...

local FaceOwner = {
    _combatAt = nil,      -- last combat face request
    _combatSince = nil,   -- start of the current fight episode
    _moveAt = nil,        -- last route-turn request
    _pointAt = nil,       -- last stationary face (FacePoint)
    _moveGuardUntil = nil,
    _yieldSince = nil,    -- the player has been steering since
    _yieldLogged = false,
}

local CFG = {
    COMBAT_HOLD = 0.75,  -- s a combat claim keeps the route/stationary turn off after its last request
    EPISODE_GAP = 2.0,   -- s claims closer together than this are ONE fight episode
    COMBAT_MAX  = 2.0,   -- s longest a fight episode may pin a WALKING route's turn
    MOVE_GUARD  = 1.5,   -- s then the route turns, and combat face requests are refused
    QUIET       = 0.5,   -- s AA.Facing waits after any other facer before acting itself
    YIELD_LOG_S = 5.0,   -- s a player-steering yield this long is logged (once)
}
FaceOwner.CFG = CFG

local function clock(t)
    if type(t) == "number" then return t end
    return (GetTime and GetTime()) or 0
end

local function isClassic()
    local f = AA.IsClassicFlavour
    if type(f) ~= "function" then return false end
    local ok, v = pcall(f)
    return ok and v and true or false
end

-- Both reads are in this client's API capture (MD/classic_beta/captures/
-- api-capture.md). IsMouselooking alone is also true for a TOGGLED mouselook
-- (a keybind or an action-camera addon) with no button down, and yielding to
-- that would stop the bot for good; the held button alone is also true over
-- a UI frame, where facing is not tied to the camera. Both together is the
-- player dragging the view.
--
-- UNREADABLE IS "NOT STEERING": a missing or refusing read leaves the bot
-- behaving as it did before this existed. Comparisons stay inside the pcall.
local function readPlayerSteering()
    local okC, on = pcall(function() return AA.Config:Get("facing.yield_to_mouse", true) end)
    if okC and on == false then return false end
    if not isClassic() then return false end
    local look, btn = IsMouselooking, IsMouseButtonDown
    if type(look) ~= "function" or type(btn) ~= "function" then return false end
    local okL, l = pcall(function() return look() == true end)
    if not (okL and l) then return false end
    local okB, b = pcall(function() return btn("RightButton") == true end)
    return (okB and b) and true or false
end

-- Cached per frame: Steering asks from its 50 Hz loop, and the answer cannot
-- change inside one frame. Also where a long yield is reported: a bot that has
-- stopped because the player is holding a button must say so in the log.
local _psAt, _psVal = nil, false
function FaceOwner.PlayerSteering()
    local t = (GetTime and GetTime()) or nil
    if t ~= nil and t == _psAt then return _psVal end
    _psAt, _psVal = t, readPlayerSteering()
    local self = FaceOwner
    if _psVal then
        local now = t or 0
        self._yieldSince = self._yieldSince or now
        if not self._yieldLogged and (now - self._yieldSince) > CFG.YIELD_LOG_S then
            self._yieldLogged = true
            pcall(function()
                AA.Log:Info("Facing", "waiting for you to release the right mouse button")
            end)
        end
    else
        self._yieldSince, self._yieldLogged = nil, false
    end
    return _psVal
end

local function combatLive(self, t)
    return self._combatAt ~= nil and (t - self._combatAt) <= CFG.COMBAT_HOLD
end

-- The route's guard only counts while a route is actually being walked: once
-- it has stopped there is nothing to protect, and a rotation must be free to
-- turn onto its target.
local function guardLive(self, t)
    if not (self._moveGuardUntil ~= nil and t < self._moveGuardUntil) then return false end
    local S = AA.Steering
    if S and S.IsActive then
        local ok, active = pcall(S.IsActive, S)
        if ok and not active then return false end
    end
    return true
end

-- A retreat or a pull-back walk: the route turn must never wait.
local function mustWalk()
    local F = AA.Fleeing
    if F and F.IsFleeing then
        local ok, v = pcall(F.IsFleeing, F)
        if ok and v then return true end
    end
    local P = AA.PullControl
    if P and P.IsHoldingFire then
        local ok, v = pcall(P.IsHoldingFire, P)
        if ok and v then return true end
    end
    return false
end

-- A rotation wants to turn onto its target to cast. Returns true when it may.
-- Refused while the player steers with the mouse, and during a walking
-- route's MOVE_GUARD window.
function FaceOwner:ClaimCombat(t)
    t = clock(t)
    if FaceOwner.PlayerSteering() then return false, "player" end
    if guardLive(self, t) then return false, "route" end
    -- A new EPISODE only after a real gap: a rotation that faces, casts, lets
    -- the claim lapse and faces again a second later is still the same fight,
    -- and must not restart the COMBAT_MAX clock each time -- or a walked route
    -- could be pinned for ever by claims with short gaps between them.
    if self._combatAt == nil or (t - self._combatAt) > CFG.EPISODE_GAP then
        self._combatSince = t
    end
    self._combatAt = t
    return true
end

-- Steering's route turn asks this every tick it would turn. false = leave the
-- facing alone this tick (a combat claim holds it).
function FaceOwner:MoveMayTurn(t)
    t = clock(t)
    self._moveAt = t
    if guardLive(self, t) then return true end
    if not combatLive(self, t) then return true end
    if mustWalk() then return true end
    if (t - (self._combatSince or t)) >= CFG.COMBAT_MAX then
        -- The route has been pinned long enough: its turn now.
        self._moveGuardUntil = t + CFG.MOVE_GUARD
        self._combatAt, self._combatSince = nil, nil
        return true
    end
    return false, "combat"
end

-- The stationary face (Steering:FacePoint, fed by quest engine faceStop and
-- bot_move HoldFacing) asks this. In a fight the ROTATION's target wins: while
-- a combat claim is live the stationary face leaves the turn alone. When it
-- may turn, it is recorded so the fallback (AA.Facing) stays out of its way.
function FaceOwner:PointMayTurn(t)
    t = clock(t)
    if combatLive(self, t) then return false, "combat" end
    self._pointAt = t
    return true
end

function FaceOwner:NotePoint(t)
    self._pointAt = clock(t)
end

-- Has anyone other than the fallback (AA.Facing) faced recently?
function FaceOwner:OthersFacing(t)
    t = clock(t)
    if self._combatAt and (t - self._combatAt) <= CFG.QUIET then return true end
    if self._pointAt and (t - self._pointAt) <= CFG.QUIET then return true end
    return false
end

function FaceOwner:Reset()
    self._combatAt, self._combatSince, self._moveAt = nil, nil, nil
    self._pointAt, self._moveGuardUntil = nil, nil
    self._yieldSince, self._yieldLogged = nil, false
    _psAt, _psVal = nil, false
end

AA.FaceOwner = FaceOwner
return FaceOwner
