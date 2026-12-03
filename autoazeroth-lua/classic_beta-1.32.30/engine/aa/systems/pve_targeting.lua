-- aa/systems/pve_targeting.lua
-- The PvE engage-policy layer V2 never had (threat.lua header: "V2 does not have
-- a targeting system of its own"). One `mode` decides the valid target set each
-- tick; this module hard-sets + engages, the loaded engine rotation does damage.
-- Spec: docs/superpowers/specs/2026-08-27-data-driven-questing-design.md sec 5.
local Host, AA = ...

local PvET = { name = "PvETargeting" }

-- Valid modes. Order of preference inside a mode is handled in _selectTargets.
local MODES = { AttackEverything = true, DontEngage = true, Defence = true, Objective = true }
PvET._MODES = MODES

local CFG_MODE = "pve.targeting_mode"
local DEFAULT_MODE = "DontEngage"   -- never pull on its own until a driver sets a mode

function PvET:GetMode()
    local m = AA.Config:Get(CFG_MODE, DEFAULT_MODE)
    if MODES[m] then return m end
    return DEFAULT_MODE
end

function PvET:SetMode(m)
    if not MODES[m] then
        AA.Log:Warn("PvETargeting", "ignored invalid mode %s", tostring(m))
        return nil
    end
    AA.Config:Set(CFG_MODE, m)
    return m
end

-- The predicate is how the quest engine says "these units satisfy the current
-- objective" (Objective mode only). Default: nothing is an objective.
function PvET:SetObjectivePredicate(fn)
    self._predicate = (type(fn) == "function") and fn or nil
end

-- Pure: given already-gathered inputs, return the ORDERED candidate set for a
-- mode. Engaged units always come first (survive before progress). De-dup by
-- unit identity so a unit that is both engaging us and a quest objective appears
-- once. No live reads here -- this is the whole offline-testable surface.
function PvET._selectTargets(mode, inputs)
    local engaged = inputs.engaged or {}
    local attackable = inputs.attackable or {}
    local pred = inputs.predicate
    -- canAttack (live: PvET._canAttack) filters the AttackEverything pool. The
    -- units bucket holds EVERY unit -- guards, vendors, other players -- so
    -- without it the nearest friendly was targeted and StartAttack answered
    -- "You cannot attack that target" (2026-10-30, Boralus). Engaged units are
    -- fighting us and are not filtered by it (but an enemy pet is dropped). Absent = no filter (offline tests).
    local canAttack = inputs.canAttack

    if mode == "DontEngage" then return {} end

    local out, seen = {}, {}
    for i = 1, #engaged do
        local u = engaged[i]
        -- Owner, 2026-11-07: an enemy player's pet is NEVER targeted, engaged or
        -- not (no fallback). Only a definite read excludes; Forever only.
        -- 2026-11-10: and a player / player pet only when it is attacking us (classic).
        local refused = AA.IsEnemyPet and AA.IsEnemyPet(u) == true
        if not refused and AA.Defend and AA.Defend.FoeRefused then
            local okF, r = pcall(AA.Defend.FoeRefused, u, engaged)
            refused = okF and r == true
        end
        if not seen[u] and not refused then
            seen[u] = true; out[#out + 1] = u
        end
    end
    if mode == "Defence" then return out end

    for i = 1, #attackable do
        local u = attackable[i]
        if not seen[u] then
            local take = (mode == "AttackEverything" and (canAttack == nil or canAttack(u) == true))
                or (mode == "Objective" and pred and pred(u) == true)
            if take then seen[u] = true; out[#out + 1] = u end
        end
    end
    return out
end

-- May the AttackEverything pool take this unit? Its own hostile flag (the
-- object's UnitCanAttack, ported/utils/objects.lua) must read TRUE, and it must
-- not be a player: a PvE kill pass never picks a player (a sparring player reads
-- hostile=true, quest_engine.lua). Unreadable or nil is NO -- a nil is a
-- question, and the answer to it is "do not attack".
function PvET._canAttack(u)
    local ok, yes = pcall(function()
        if u.player == true then return false end
        -- An enemy player's pet is never a pick (owner, 2026-11-07: never target
        -- a pet; engaged ones are dropped in _selectTargets too). Only a definite
        -- read excludes it.
        if AA.IsEnemyPet and AA.IsEnemyPet(u) == true then return false end
        return u.hostile == true
    end)
    return ok and yes == true
end

-- Pure: nearest NOT-dead unit. distOf/isDead are injected so this stays testable
-- offline; production passes live readers. Filtering dead here is the corpse race
-- fix -- a fresh corpse is the nearest id-match and would strand combat on it.
function PvET._pickTarget(units, distOf, isDead)
    local best, bestD = nil, nil
    for i = 1, #units do
        local u = units[i]
        -- a taming quest's beast is never picked as an attack target (QuestEngine._tameProtected)
        local QE = AA and AA.QuestEngine
        local tame = false
        if QE and QE._tameProtected then
            local okT, hit = pcall(QE._tameProtected, u, nil, nil)
            tame = okT and hit == true
        end
        if not tame and not isDead(u) then
            local d = distOf(u)
            if d and (bestD == nil or d < bestD) then best, bestD = u, d end
        end
    end
    return best
end

-- === LIVE LAYER (verified in game, not offline) =========================
-- Attackable candidates come from the object manager's catch-all "units" bucket
-- (object_manager.lua:760) -- NOT "enemies": a not-yet-classified quest mob is
-- absent from enemies/friendlies and scanning enemies alone made V1 blind to it
-- (spec failure mode c). Hostility is judged per-unit at engage time.
function PvET:_gatherAttackable()
    local om = AA.ObjectManager
    if not (om and om.List) then return {} end
    local ok, list = pcall(function() return om:List("units") end)
    if ok and type(list) == "table" then return list end
    return {}
end

-- Native two-position distance (charter: compute it, never call a WoW distance
-- API). An engine unit object exposes coords via u.position() (bot_move.lua:766).
-- math.huge on any unreadable position so an unlocatable unit sorts last.
function PvET:_distOf(unit)
    local px, py, pz = Host.ObjectPosition("player")
    if not px then return math.huge end
    local ok, ux, uy, uz = pcall(function() return unit.position() end)
    if not (ok and ux) then return math.huge end
    local dx, dy, dz = px - ux, py - uy, pz - uz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Fail-safe: a unit we cannot read is treated as DEAD (skipped), so a secret or
-- unreadable health can never park us on an unkillable candidate. The exact
-- health accessor is confirmed against a live object in the Task 4 probe.
function PvET:_isDead(unit)
    -- Live objects expose .hp (percent, the canonical field per object_manager.lua)
    -- and .health (absolute); either goes to 0 at death. Read hp first, fall back
    -- to health; each may be a value or a getter. Fail-safe: unreadable -> dead.
    local ok, hp = pcall(function()
        local h = unit.hp
        if h == nil then h = unit.health end
        if type(h) == "function" then h = h(unit) end
        if AA.UnwrapNum then return AA.UnwrapNum(h) end
        return tonumber(h)
    end)
    if not ok or hp == nil then return true end
    return hp <= 0
end

-- Hard-set the player's target through the ENGINE's protected path with the
-- unit's POINTER, not the object (bot_move.lua:4488 -- passing the table silently
-- no-ops). Latched on the pick so a protected call is not re-issued every tick
-- (wasteful + a detectable pattern, bot_move.lua:4480). NOTE: in combat the
-- engine's own score.lua auto-target contends (bot_move.lua:4477); resolving
-- that contention is Task 5.
function PvET:_engage(unit)
    if self._lastEngaged == unit then return end
    -- The pointer is the truePointer/pointer FIELD, read with rawget (the object
    -- carries a metatable). Hard-set via NilName's native pointer-accepting alias
    -- _G.__aa_TargetUnit -- the same call defend.lua/wq_work.lua/objects.lua use,
    -- because prot.TargetUnit can resolve to Blizzard's token-taking TargetUnit and
    -- no-op on a raw pointer on some builds (defend.lua measured that). Both work on
    -- the current build (verified live 2026-08-28), so prot.TargetUnit is the fallback.
    local ptr = unit and (rawget(unit, "truePointer") or rawget(unit, "pointer"))
    if not ptr then return end
    local native = (AA.Native and AA.Native.TargetUnit)
    local prot = AA.Engine and AA.Engine.protected
    if type(native) == "function" then
        pcall(native, ptr)
    elseif prot and type(prot.TargetUnit) == "function" then
        pcall(function() prot.TargetUnit(ptr) end)
    end
    -- A hard-set target alone does NOT make the rotation attack: the engine fights
    -- what is ENGAGED (bestEnemyTarget/enemies stay empty for an idle hostile -- it
    -- engages, it does not pull; measured live 2026-08-28: target set, combat=false,
    -- bestEnemyTarget=nil, mob at full HP). StartAttack INITIATES so the mob enters
    -- combat and the engine picks it up; melee connects once QuestMover has closed
    -- range, and a caster's rotation opens once the target is engaged.
    if prot and type(prot.StartAttack) == "function" then
        pcall(function() prot.StartAttack() end)
    end
    self._lastEngaged = unit
end

-- A RETREAT IS RUNNING (aa/systems/fleeing.lua, QuestTick): it dropped the
-- target on purpose, and this ticker would hand one straight back. A throw is
-- "not fleeing" -- this must never be why targeting stops.
local function retreating()
    -- A Feign Death hold (AA.Feign) counts: a StartAttack would stand us up.
    local Fg = AA.Feign
    if type(Fg) == "table" and Fg.Active then
        local okG, fz = pcall(Fg.Active, Fg)
        if okG and fz then return true end
    end
    local F = AA.Fleeing
    if not (F and F.IsFleeing) then return false end
    local ok, fleeing = pcall(F.IsFleeing, F)
    return (ok and fleeing) and true or false
end

-- A PULL IS BEING DRAGGED TO CLEAR GROUND (aa/systems/pull_control.lua,
-- BeginDrag): the quest engine dropped the target on purpose and takes the
-- mob up again itself when it gets there. Live, 2026-10-10, AA.Defend handed
-- that target straight back twice inside one drag; this ticker would too, and
-- _engage adds a StartAttack. A throw is "not dragging".
local function dragging()
    local P = AA.PullControl
    if not (P and P.IsDragging) then return false end
    local ok, on = pcall(P.IsDragging, P)
    return (ok and on) and true or false
end

function PvET:Tick()
    -- The bot is not running: target nothing. The mode is a stored config value
    -- a quest run sets and leaves behind, so without this the ticker kept
    -- targeting and StartAttack-ing the nearest unit with the bot STOPPED
    -- (2026-10-30, Boralus). Same gate as AA.Defend.
    if AA.running ~= true then self._lastEngaged = nil; return end
    -- PvE only. In arena this hard-targeted and auto-attacked pets and totems.
    if AA.InPvpInstance and AA.InPvpInstance() then self._lastEngaged = nil; return end
    local mode = self:GetMode()
    if mode == "DontEngage" then self._lastEngaged = nil; return end
    -- The latch is dropped too, so the same unit is re-targeted once the
    -- retreat is over (it compares by identity and would otherwise skip it).
    if retreating() then self._lastEngaged = nil; return end
    -- Somebody needs the character NOT to fight (the death skip): the rotation
    -- is held on the same flag (aa/classic/framework.lua).
    if AA.combatHold then self._lastEngaged = nil; return end
    if dragging() then
        self._lastEngaged = nil
        -- Said once a drag, not four times a second.
        local id
        pcall(function() id = AA.PullControl.DragId and AA.PullControl:DragId() or 0 end)
        if self._dragSaid ~= id then
            self._dragSaid = id
            AA.Log:Debug("PvETargeting", "a pull is being dragged to clear ground, standing down until it is over")
        end
        return
    end
    -- We are asked to engage. The OM buckets and the protected target both read
    -- through the engine host, which loads lazily on first engage
    -- (om-needs-engine-host-loaded). Ensure it -- idempotent -- so an idle bot can
    -- still see and pull the first mob rather than staring at an empty OM.
    if AA.EngineHost and AA.EngineHost.IsLoaded and not AA.EngineHost:IsLoaded() then
        pcall(function() AA.EngineHost:Load() end)
    end
    local engaged = (AA.Threat and AA.Threat.GetEngagedUnits and AA.Threat:GetEngagedUnits()) or {}
    local attackable = self:_gatherAttackable()
    local cands = PvET._selectTargets(mode, {
        engaged = engaged, attackable = attackable, predicate = self._predicate,
        canAttack = PvET._canAttack,
    })
    local pick = PvET._pickTarget(cands,
        function(u) return self:_distOf(u) end,
        function(u) return self:_isDead(u) end)
    if pick then self:_engage(pick) end
end

function PvET:Init()
    if self._ticker then return end
    self._ticker = C_Timer.NewTicker(0.25, function()
        local ok, err = pcall(function() PvET:Tick() end)
        if not ok then AA.Log:Error("PvETargeting", "tick error: %s", tostring(err)) end
    end)
    AA.Log:Debug("PvETargeting", "ready (mode=%s)", self:GetMode())
end

AA.PvETargeting = PvET
return PvET
