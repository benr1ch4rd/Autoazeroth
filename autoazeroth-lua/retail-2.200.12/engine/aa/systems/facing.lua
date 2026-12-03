-- aa/systems/facing.lua
-- AA.Facing -- turn to face whatever is attacking us, in PvE.
--
-- OWNER DIRECTIVE 2026-08-04: "in pve, if we are being attacked, we should turn
-- the character using A or S to face the targets... we can snapp a little, so we
-- need to be able to fine tune the turn."
--
-- Confirmed with the owner: A/D (yaw), not S (backpedal), and a snap budget of
-- ~20 degrees -- small corrections are instant, anything larger is a visible
-- held turn.
--
-- SUPERSEDED BY DEFAULT 2026-10-15 (owner: "enemy facing & movement fighting
-- over camera angle"): the turn now goes through Steering:FaceAngle -- the
-- same rate-limited SetPlayerFacing sweep every other facer uses -- and this
-- module only acts when nobody else owns the facing (aa/systems/face_owner.lua).
-- The A/D hold below is kept behind `facing.turn_keys` (default false).
--
-- === WHY BOTH, RATHER THAN EITHER ========================================
--
-- A pure SetFacing snap is instant and reliable and looks exactly like what it
-- is: a character whose head teleports onto a target. A pure key-turn looks
-- human but the last few degrees crawl, and a rotation that needs facing will
-- sit there failing to cast while it inches the final 3 degrees.
--
-- So: hold the key for the bulk of the arc, snap the remainder. The character
-- swings like a player and still lands on target fast enough to cast. The
-- crossover is `facing.snap_degrees`.
--
-- === WHO PICKS THE TARGET ================================================
--
-- Not this module. aa/systems/defend.lua already acquires a target when solo
-- (built because the engine's auto-target is group-only). Defend answers WHO, this
-- answers WHICH WAY -- and it deliberately faces the CURRENT TARGET rather than
-- re-deciding, so the two cannot disagree about who we are fighting.
local Host, AA = ...

local LOG = "Facing"

local Facing = {
    _lastTurnAt = nil,
    _accum = 0,
}

-- V2's AA.Config has NO RegisterDefaults. V1's did, and porting its call
-- across verbatim is what made this module fail to load on first deploy --
-- "attempt to call a nil value". The gatherer records the same gap at
-- script.lua:23 and flight.lua:526 guards for it. V2's convention is that a
-- default is supplied at the READ site, so they live in one table here and
-- every read goes through cfg(). Reading with NO default is the worse half of
-- the same bug: Get returns nil, nil is falsy, and an enabled-by-default
-- system silently never runs.
local DEFAULTS = {
    enabled = true,
    snap_degrees = 20,     -- at or below this, snap instantly instead of key-turning
    deadzone_degrees = 8,  -- already facing closely enough; do nothing
    max_hold = 2.0,        -- s: never hold a turn key longer than this in one go
    turn_keys = false,     -- true: the old A/D hold + snap instead of Steering:FaceAngle
}

local function cfg(key)
    return AA.Config:Get("facing." .. key, DEFAULTS[key])
end

local TICK = 0.1   -- s. Fast enough to stop the key on time, slow enough to be cheap.
local PI, TWO_PI = math.pi, math.pi * 2

-- Normalise to (-pi, pi]. The whole point is that a 359-degree turn is really a
-- 1-degree turn the other way -- without this the character takes the long way
-- round almost half the time.
local function wrap(a)
    while a > PI do a = a - TWO_PI end
    while a <= -PI do a = a + TWO_PI end
    return a
end

local function playerFacing()
    local f
    -- ObjectRotation is the handle-based read and does not need a unit token.
    pcall(function()
        local p = Host.Object and Host.Object("player")
        if p and Host.ObjectRotation then f = Host.ObjectRotation(p) end
    end)
    f = AA.UnwrapNum(f)
    if f then return f end
    pcall(function() f = GetPlayerFacing and GetPlayerFacing() end)
    return AA.UnwrapNum(f)
end

-- The unit we should be looking at: whatever we currently have targeted. If
-- there is no target there is nothing to face, and picking one here would be
-- Defend's job done twice, badly.
local function targetPos()
    local x, y, z
    pcall(function()
        local t = Host.Object and Host.Object("target")
        if not t then return end
        if Host.ObjectExists and not Host.ObjectExists(t) then return end
        if Host.ObjectPosition then x, y, z = Host.ObjectPosition(t) end
    end)
    x, y, z = AA.UnwrapNum(x), AA.UnwrapNum(y), AA.UnwrapNum(z)
    if x and y then return x, y, z end
    return nil
end

function Facing:Release()
    if AA.Steering and AA.Steering.ReleaseTurn then
        pcall(function() AA.Steering:ReleaseTurn() end)
    end
    self._lastTurnAt = nil
end

-- Signed angle we still need to turn through, in radians, or nil when there is
-- nothing to face or the reads will not launder.
function Facing:_delta()
    local tx, ty = targetPos()
    if not tx then return nil end
    local px, py
    pcall(function() px, py = AA.ObjectManager:GetPlayerPosition() end)
    px, py = AA.UnwrapNum(px), AA.UnwrapNum(py)
    if not px then return nil end
    local face = playerFacing()
    if not face then return nil end
    -- WoW's facing is measured the same way atan2 reports it, so the bearing to
    -- the target is a direct subtraction. If a character is observed turning
    -- consistently the WRONG way, that is this line's sign and movement.invert_turn
    -- (already carried by Steering for the same reason) is the switch.
    local bearing = math.atan2(ty - py, tx - px)
    -- Never face a target dead-on; keep a small, non-repeating offset.
    if AA.Humanise and AA.Humanise.SkewFacing then
        local okS, skewed = pcall(AA.Humanise.SkewFacing, AA.Humanise, bearing)
        if okS and type(skewed) == "number" then bearing = skewed end
    end
    local d = wrap(bearing - face)
    if AA.Config:Get("movement.invert_turn") then d = -d end
    local dx, dy = tx - px, ty - py
    return d, math.sqrt(dx * dx + dy * dy)
end

-- === THE AUTO FACE MASTER ================================================
--
-- Reported live 2026-08-28: "some rotations have a toggle in their settings for
-- auto facing, but the bot overwrites this anyway."
--
-- The engine path was NOT the culprit and is worth stating so nobody re-fixes
-- it. aa/ported/utils/Spell.lua:1930 and :3722 read
--
--   AA.bgbot or AA.arenabot or (AA.saved.auto_face_enabled and
--                               (opts.face or opts.alwaysFace or opts.autoFace))
--
-- bgbot/arenabot are pinned false by aa/core/engine_host.lua:392-393, so what
-- actually runs is an AND of the master and the rotation's own option -- the
-- exact linkage the report asks for, already working. And zero of the rotation
-- files call SetPlayerFacing/FaceDirection/FacePoint directly (grepped), so
-- every rotation's facing goes through that AND.
--
-- THIS module was the unlinked one. It answered only to `facing.enabled`, which
-- defaults true and, until now, had no control anywhere in the UI -- so it
-- turned the character regardless of the master and regardless of what any
-- rotation asked for. That is what the customer was seeing.
--
-- AND, not mirror (owner's call): master off kills all facing, master on still
-- lets a rotation opt out. Matches Spell.lua's own semantics exactly, so the
-- two facing owners can no longer disagree.
--
-- DELIBERATELY NOT EXTENDED TO MOVEMENT (owner's call): bot_move's holdAndFace
-- keeps its own facing. Facing there is not cosmetic -- LoS checks, Chase and
-- the healer-home doctrine all assume the mover controls where we point, and
-- MD/07-navigation/nav.md documents how much tuning that took. Auto Face is a
-- COMBAT setting; it does not disarm the mover.
local function masterAutoFace()
    -- The engine loads on demand, so for most of a session AA.Engine.saved does not
    -- exist. ABSENT MEANS ON: this module ran unconditionally before today, and
    -- a missing engine table must not silently switch PvE facing off -- that
    -- would be a bigger regression than the bug being fixed.
    -- Through AA.EngineSettings:Saved() rather than reaching into AA.Engine.saved
    -- here, so there is ONE definition of where that table lives
    -- (engine_settings.lua:144). Load order is free: this resolves at call time
    -- and facing.lua ticks, so it cannot run before either exists.
    local ok, v = pcall(function()
        local ES = AA.EngineSettings
        local saved = ES and ES.Saved and ES:Saved()
        if type(saved) ~= "table" then return nil end
        return saved.auto_face_enabled
    end)
    if not ok or v == nil then return true end
    return v ~= false
end

function Facing:update(elapsed)
    if not cfg("enabled") or not masterAutoFace() then
        if AA.Steering and AA.Steering.IsTurning and AA.Steering:IsTurning() then self:Release() end
        return
    end
    if not AA.running then
        self:Release()
        return
    end
    -- NOT WHILE WE ARE RUNNING AWAY (aa/systems/fleeing.lua, QuestTick). This
    -- module turns the character toward its TARGET while attacked, and during
    -- a retreat the client keeps handing the attacker back as the target
    -- (measured 2026-10-07 10:40:07: target=false, then target=true in the
    -- same second). Turning to look at it is turning away from the way out,
    -- with the turn keys held against Steering's. A throw is "not fleeing".
    do
        local F = AA.Fleeing
        if F and F.IsFleeing then
            local okF, fleeing = pcall(F.IsFleeing, F)
            if okF and fleeing then self:Release() return end
        end
        -- ...nor while a pull is being walked back to a clear fight spot
        -- (aa/systems/pull_control.lua, HoldFire): there the target is KEPT,
        -- so this would turn us to face it and stop the walk.
        local P = AA.PullControl
        if P and P.IsHoldingFire then
            local okP, holding = pcall(P.IsHoldingFire, P)
            if okP and holding then self:Release() return end
        end
    end

    self._accum = (self._accum or 0) + (elapsed or 0)
    if self._accum < TICK then return end
    self._accum = 0

    -- PvE only, as asked. An arena/battleground has its own movement logic and
    -- a facing controller fighting it is worse than none.
    local isPvp = false
    pcall(function()
        local _, t = IsInInstance()
        pcall(function() isPvp = (t == "arena") or (t == "pvp") end)
    end)
    if isPvp then self:Release() return end

    -- Only while something is actually on us. Turning to face a target we are
    -- not fighting would fight the gatherer's own approach heading.
    local attacked = false
    if AA.Combat and AA.Combat._fightIsReal then
        pcall(function() attacked = AA.Combat:_fightIsReal() and true or false end)
    else
        attacked = AA.SafeBool(false, UnitAffectingCombat, "player")
    end
    if not attacked then self:Release() return end

    -- Never turn the character while a flight leg owns it: flight steers by its
    -- own heading and a facing correction mid-leg is a wedge waiting to happen.
    if AA.Flight and AA.Flight.IsActive then
        local flying = false
        pcall(function() flying = AA.Flight:IsActive() and true or false end)
        if flying then self:Release() return end
    end

    -- ONE FACING OWNER (aa/systems/face_owner.lua, owner 2026-10-15: "enemy
    -- facing & movement fighting over camera angle"). This module is the
    -- FALLBACK facer, so it stands down for every other owner:
    --   * the player holding right-mouse -- the camera is theirs;
    --   * a route being walked -- it used to hold A/D against Steering's turn
    --     toward the route, and Steering's key reconcile let go of the key
    --     it held, so it pressed it again next tick;
    --   * a rotation's cast face or a stationary face (quest engine faceStop,
    --     bot_move HoldFacing) in the last moment -- two facers with
    --     different ideas of who to look at swing the view between them.
    local FO = AA.FaceOwner
    if FO then
        local okP, steering = pcall(FO.PlayerSteering)
        if okP and steering then self:Release() return end
        local okO, others = pcall(FO.OthersFacing, FO)
        if okO and others then self:Release() return end
    end
    if AA.Steering and AA.Steering.IsActive then
        local okA, moving = pcall(AA.Steering.IsActive, AA.Steering)
        if okA and moving then self:Release() return end
    end

    local d, dist = self:_delta()
    if not d then self:Release() return end

    local deadzone = math.rad(cfg("deadzone_degrees"))
    local snap     = math.rad(cfg("snap_degrees"))
    local mag = (d < 0) and -d or d

    if mag <= deadzone then
        self:Release()
        return
    end

    -- THE SAME TURN AS EVERYTHING ELSE. Steering:FaceAngle is SetPlayerFacing
    -- through the shared rate limiter (deadzone, eased sweep, jitter) -- the
    -- one primitive every other facer uses. The A/D key-turn below rotates the
    -- camera with the character and, under a held right-mouse, strafes
    -- instead; it is kept behind `facing.turn_keys` (Settings > Combat, default off).
    if not cfg("turn_keys") and AA.Steering and AA.Steering.FaceAngle then
        self:Release()
        local face = playerFacing()
        if face then
            local want = face + (AA.Config:Get("movement.invert_turn") and -d or d)
            pcall(AA.Steering.FaceAngle, AA.Steering, want, dist)
        end
        return
    end

    -- Inside the snap budget: land it instantly. This is also the EXIT from a
    -- held turn -- the key swings the bulk of the arc, and the moment the
    -- remainder fits in the budget we stop keying and snap, which is what keeps
    -- the last few degrees from crawling.
    if mag <= snap then
        self:Release()
        local face = playerFacing()
        if face then
            local want = face + (AA.Config:Get("movement.invert_turn") and -d or d)
            pcall(function()
                if type(Host.Unlock) ~= "function" then return end
                if Host.FaceDirection then Host.Unlock(Host.FaceDirection, want, true)
                elseif Host.SetPlayerFacing then
                    -- a WORLD angle; aboard a transport SetPlayerFacing is
                    -- transport-relative (see steering.lua setWorldFacing)
                    local S = AA.Steering
                    -- _setWorldFacing takes the function object and calls it through Unlock itself
                    if S and S._setWorldFacing then S._setWorldFacing(Host.SetPlayerFacing, want)
                    else Host.Unlock(Host.SetPlayerFacing, want) end
                end
            end)
        end
        return
    end

    -- Bulk of the arc: hold the key. Bounded, because a held key that never gets
    -- released is the worst failure this module can have -- if the angle is not
    -- closing (target strafing around us, or the sign is inverted) we let go and
    -- re-evaluate next tick rather than spinning forever.
    local now = GetTime()
    self._lastTurnAt = self._lastTurnAt or now
    if now - self._lastTurnAt > (cfg("max_hold")) then
        self:Release()
        return
    end

    if AA.Steering and AA.Steering.HoldTurn then
        pcall(function() AA.Steering:HoldTurn(d > 0 and "left" or "right") end)
    end
end

AA.Facing = Facing

if AA.systems then table.insert(AA.systems, Facing) end

-- Own ticker -- V2 has no central loop over AA.systems (see the note above the
-- flight ticker in aa/core/bootstrap.lua).
do
    local last = GetTime()
    local ticker = CreateFrame("Frame")
    ticker:SetScript("OnUpdate", function()
        local now = GetTime()
        local dt = now - last
        if dt < TICK then return end
        last = now
        if not AA.Facing then return end
        local ok, err = pcall(Facing.update, Facing, dt)
        if not ok then AA.Log:Error(LOG, "Tick error: %s", tostring(err)) end
    end)
end

return Facing
