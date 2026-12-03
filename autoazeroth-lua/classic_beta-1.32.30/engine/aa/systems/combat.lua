-- aa/systems/combat.lua
-- The two combat behaviours the gatherer asks for, built on V2's real engine.
--
-- V1's engine/systems/combat.lua is 4720 lines: its own targeting, its own
-- pull logic, its own rotation table, its own OOC "pull nearest hostile"
-- branch. NONE of that exists in V2 -- V2 does not decide what to cast at all,
-- the engine does (aa/core/engine_bridge.lua, aa/utils/tick.lua). So this
-- is NOT that file ported. It is the two behaviours its consumers actually
-- depend on, reimplemented against the machinery V2 genuinely has.
--
--   Combat:GetRotation()   V1 combat.lua, read at herb_and_miner.lua:2528
--   Combat:SetNoPull(bool) V1 combat.lua, driven from  script.lua:332
--
-- === GetRotation =========================================================
--
-- V1's returns Combat._rotation, the spell list its own rotation loader filled
-- in, and the ONE thing every caller does with it is `#rot > 0` -- "is a
-- rotation loaded and will it be given the chance to fight". The gatherer's
-- comment at script.lua:2528 says so explicitly and is the only consumer.
--
-- V2's equivalent fact lives on the bridge: EngineBridge:GetRotation().actors is
-- the list of actors THIS bundle registered with the engine, recorded at load
-- (engine_bridge.lua:336-361). An empty list is not a formality -- the bridge
-- warns "rotation registered NO actor" when a bundle loads its files but
-- registers nothing, and in that state nothing will fire. So `#` over that list
-- carries exactly V1's meaning, measured rather than assumed.
--
-- === SetNoPull -- WHAT IT ACTUALLY DOES ==================================
--
-- The requirement (script.lua:325): while the gatherer is driving, the rotation
-- must never pick a fight on its own; it may only fight back once something is
-- genuinely attacking the player, or the player has picked a target themselves.
--
-- V1 implemented that by skipping ONE branch inside its own combat loop. V2 has
-- no such branch to skip, so a flag of that shape would be a flag nothing reads.
-- The honest mechanism is the engine's own master switch:
--
--     aa/utils/tick.lua:711   if AA.enabled then ... currentRoutine() end
--
-- The slash toggle, BG bot and rotation ON/OFF button all drive the engine's
-- enabled flag. When false, currentRoutine is skipped and the rotation cannot pull.
--
-- So no-pull mode is a SUPERVISOR over that switch: hold it false while the
-- player is demonstrably not in a fight, release it the instant they are.
-- "In a fight" is any of three independent signals, so no single unreadable
-- one can strand the rotation off:
--
--   1. UnitAffectingCombat("player")           -- the client says so
--   2. AA.Threat:GetEngagedCount() > 0         -- something is targeting us
--   3. a live hostile target the player holds  -- they picked the fight
--
-- WHY THIS IS NOT A NO-OP, AND HOW TO SEE THAT: with no-pull armed and the
-- player idle out of combat, AA.Engine.enabled reads false; step into combat and it
-- reads true within 100ms. Both are observable from the agent bridge without
-- moving the character. AA.Combat:NoPullDebug() prints the whole decision.
--
-- WHERE THIS IS WEAKER THAN V1, SAID PLAINLY: V1 suppressed only the OOC pull,
-- so its rotation still buffed and healed out of combat. This suppresses the
-- WHOLE engine while out of combat, so out-of-combat upkeep does not run while
-- no-pull is armed. That is a real difference and it is the price of using the
-- engine's own gate instead of inventing one the engine does not consult. It
-- errs in the safe direction for the one caller that exists (a gatherer that
-- wants silence until something hits it).
--
-- === OWNERSHIP ===========================================================
--
-- While no-pull is ARMED this module owns AA.Engine.enabled. The value at the
-- moment of arming is captured and restored on disarm, so a user who had the
-- rotation switched off before gathering still has it off afterwards. Nothing
-- writes the flag while disarmed.
local Host, AA = ...

local Combat = {
    name = "Combat",
    _noPull = false,
    -- Run generation. Every scheduled continuation captures it and drops
    -- itself if it no longer matches -- the pattern aa/systems/interact.lua
    -- established after three separate "kept going after STOP" bugs.
    _gen = 0,
    _restore = nil,
    _lastWrote = nil,
}

-- === ROTATION ============================================================

-- Returns a LIST (never nil), so `#AA.Combat:GetRotation() > 0` is always a
-- legal read -- that is the exact expression the gatherer uses.
function Combat:GetRotation()
    local bridge = AA.EngineBridge
    if not bridge then return {} end
    local rot
    local ok = pcall(function() rot = bridge:GetRotation() end)
    if not ok or type(rot) ~= "table" then return {} end
    local actors = rot.actors
    if type(actors) ~= "table" then return {} end
    return actors
end

-- How many CLASSIC-NATIVE actors are loaded.
--
-- A bundle written against aa/classic/framework.lua registers with AA.Classic
-- and is ticked by that framework's own loop, so the ENGINE's registry is
-- legitimately empty for it -- engine_bridge.lua says exactly that at the point
-- it loads one ("no engine actor -- rotation is driven by AA.Classic"), and
-- says it at Debug because it is the normal path, not a fault.
--
-- GetRotation above knew nothing about that, so HasRotation answered FALSE for
-- every classic rotation ever loaded. The three callers of
-- RotationControl:IsAvailable -- questing, the gatherer and fishing -- each
-- warn "No rotation loaded -- <x> will not fight back if attacked", by name,
-- once. On Classic that warning was unconditional and wrong, which is worse
-- than no warning: the owner hit it with a working Warlock rotation running
-- (2026-09-25) and had to ask whether the bot would defend itself.
--
-- NOT folded into GetRotation. That returns the ENGINE's actor list and
-- callers walk it; a classic actor is a different shape and handing one back
-- in that list would break every consumer that indexes it. The yes/no question
-- is the only one that has a shared answer, so only the yes/no is shared.
function Combat:ClassicActorCount()
    local C = AA.Classic
    if type(C) ~= "table" then return 0 end
    local n = 0
    pcall(function()
        local a = C._actors
        if type(a) == "table" then n = #a end
    end)
    return n
end

-- Convenience for callers that only want the yes/no. Either registry counts --
-- see ClassicActorCount for why they are asked separately.
function Combat:HasRotation()
    if #self:GetRotation() > 0 then return true end
    return self:ClassicActorCount() > 0
end

-- === NO-PULL =============================================================

-- Signal 3: a live hostile target the player selected. Every read is a
-- SafeBool because UnitExists / UnitCanAttack / UnitIsDead all return Secret
-- booleans under ForceTaint_Strong. Defaults are chosen so an unreadable
-- signal never CREATES permission to fight -- it only ever fails to grant it.
local function playerHasHostileTarget()
    if not AA.SafeBool(false, UnitExists, "target") then return false end
    if not AA.SafeBool(false, UnitCanAttack, "player", "target") then return false end
    if AA.SafeBool(true, UnitIsDeadOrGhost, "target") then return false end
    return true
end

-- Should the engine be allowed to run right now? Three independent signals,
-- any one of which grants permission.
function Combat:_fightIsReal()
    if AA.SafeBool(false, UnitAffectingCombat, "player") then return true, "in_combat" end
    -- A Feign Death hold (AA.Feign): combat dropped but the fight is not over, and
    -- the rotation must keep ticking to stand up and re-engage. Unset = no effect.
    do
        local Fg = AA.Feign
        if type(Fg) == "table" and Fg.Active then
            local okG, fz = pcall(Fg.Active, Fg)
            if okG and fz then return true, "feigning" end
        end
    end

    local engaged = 0
    if AA.Threat and AA.Threat.GetEngagedCount then
        pcall(function() engaged = AA.Threat:GetEngagedCount() or 0 end)
    end
    if engaged > 0 then return true, "engaged=" .. tostring(engaged) end

    -- A fight ONLY the pet is in is still ours (2026-10-01, owner: "pet is being
    -- attacked but im not helping it?"). Without this the rotation stayed held
    -- by no-pull and Defend (which gates on this) never assisted -- the player
    -- is not flagged in combat until they hit something themselves.
    local onPet = 0
    if AA.Threat and AA.Threat.GetPetAttackerCount then
        pcall(function() onPet = AA.Threat:GetPetAttackerCount() or 0 end)
    end
    if onPet > 0 then return true, "pet_attacked" end

    if playerHasHostileTarget() then return true, "manual_target" end

    return false, "idle"
end

-- Apply one allow/deny to BOTH rotation drivers.
--
-- `AA.Engine.enabled` steers the engine's tick (aa/utils/tick.lua). It does not
-- steer a classic-native actor, which aa/classic/framework.lua ticks from its
-- own frame -- so no-pull was a silent no-op on Classic until 2026-09-25: the
-- rotation pulled whatever walked past and the toggle did nothing.
--
-- This is ONE decision written to two places, not two mechanisms. The header's
-- rule -- never add a second combat-edge mechanism -- is about who DECIDES, and
-- _fightIsReal is still the only thing that does.
local function applyAllow(allow)
    local LN = AA.Engine
    if LN then LN.enabled = allow and true or false end
    local C = AA.Classic
    if type(C) == "table" then C._suppressed = (not allow) and true or false end
end

-- One supervision pass. Writes only when the desired value differs from what we
-- last wrote, so this is cheap and does not stamp on a value nobody asked it to
-- change.
function Combat:_supervise()
    if not self._noPull then return end
    -- NO `if not LN then return end` HERE ANY MORE. It used to bail before the
    -- write when the engine was absent, which on a classic-only install meant
    -- the supervisor ran to completion and suppressed nothing at all.
    if not (AA.Engine or AA.Classic) then return end

    local allow = self:_fightIsReal()
    if self._lastWrote == allow then return end
    applyAllow(allow)
    self._lastWrote = allow
    AA.Log:Debug("Combat", "no-pull: rotation %s", allow and "released (real fight)" or "held (idle)")
end

-- V1 combat.lua's defensive-only switch, reimplemented. Idempotent: arming an
-- already-armed no-pull, or disarming a disarmed one, does nothing.
function Combat:SetNoPull(on)
    on = on and true or false
    if on == self._noPull then return true end

    -- A new session either way. Bumping FIRST means the ticker from the
    -- previous session cannot act on this one even if it is mid-flight.
    self._gen = self._gen + 1
    local gen = self._gen

    if not on then
        self._noPull = false
        local LN = AA.Engine
        if LN and self._restore ~= nil then
            LN.enabled = self._restore and true or false
        end
        -- UNCONDITIONAL, and not part of the _restore dance. There is nothing
        -- to restore: the classic gate is ours alone, nobody else writes it,
        -- and leaving it set would strand every classic rotation off for the
        -- rest of the session -- the exact failure that makes a suppression
        -- flag worse than none.
        if type(AA.Classic) == "table" then AA.Classic._suppressed = false end
        self._restore = nil
        self._lastWrote = nil
        if self._ticker then
            pcall(function() self._ticker:Cancel() end)
            self._ticker = nil
        end
        AA.Log:Info("Combat", "No-pull off, rotation restored to %s",
            tostring(LN and LN.enabled))
        return true
    end

    local LN = AA.Engine
    if not LN and self:ClassicActorCount() == 0 then
        -- Armed anyway: a driver can load later (an advanced rotation brings
        -- the engine up; a classic bundle registers its actor), and the ticker
        -- below starts supervising the moment one does. Said out loud rather
        -- than silently succeeding.
        --
        -- The classic count is checked because the engine being absent no
        -- longer means there is nothing to suppress.
        AA.Log:Warn("Combat", "No-pull on, but no rotation driver is loaded yet, so there is "
            .. "nothing to suppress until one is.")
    elseif LN then
        self._restore = LN.enabled and true or false
    end

    self._noPull = true
    self._lastWrote = nil

    self._ticker = C_Timer.NewTicker(0.1, function()
        -- GENERATION CHECK. A ticker outlives a Cancel() that raced with its
        -- own fire, and a second arm/disarm cycle must never be steered by the
        -- first one's ticker.
        if Combat._gen ~= gen or not Combat._noPull then return end
        local ok, err = pcall(function() Combat:_supervise() end)
        if not ok then AA.Log:Error("Combat", "No-pull tick error: %s", tostring(err)) end
    end)

    -- Apply immediately rather than waiting up to 100ms: the caller arms this
    -- at the moment it starts driving, and one tick of un-suppressed rotation
    -- is one pull.
    self:_supervise()
    AA.Log:Info("Combat", "No-pull on: the rotation runs only in a real fight.")
    return true
end

function Combat:GetNoPull()
    return self._noPull
end

-- Diagnostic: the whole decision in one line, for proving this works without
-- moving the character.
function Combat:NoPullDebug()
    local allow, why = self:_fightIsReal()
    local LN = AA.Engine
    return ("noPull=%s allow=%s why=%s engine.enabled=%s restore=%s rotationActors=%d"):format(
        tostring(self._noPull), tostring(allow), tostring(why),
        tostring(LN and LN.enabled), tostring(self._restore), #self:GetRotation())
end

-- Safety net: whatever stops the bot must not leave the engine pinned off.
-- AA.HaltMovement is the shared stop path (aa/core/halt.lua) and every stop
-- route in the project goes through it, but no-pull is not movement, so this
-- hooks the events instead.
function Combat:Init()
    if self._inited then return end
    self._inited = true
    AA.Events:On("SESSION_EXPIRED", function()
        pcall(function() Combat:SetNoPull(false) end)
    end)
    -- PLUGINS MUST NOT RELEASE IT. SCRIPT_UNLOADED is fired from BOTH unload
    -- paths in script_manager.lua -- the plugin one (:827) and the active-script
    -- one (:849) -- and plugins unload independently of whatever script is
    -- running. Ignoring the argument therefore meant that unloading M+ Route or
    -- M+ Danger mid-run cleared the suppression the ACTIVE script had set, and
    -- the rotation could auto-pull out of combat while the Gatherer was
    -- gathering -- precisely what aa/scripts/gatherer/script.lua:587 turned it
    -- on to prevent.
    --
    -- Both paths pass `entry`, so the active-script case still releases.
    AA.Events:On("SCRIPT_UNLOADED", function(entry)
        if AA.ScriptManager and AA.ScriptManager:IsPlugin(entry) then return end
        pcall(function() Combat:SetNoPull(false) end)
    end)
end

AA.Combat = Combat
return Combat
