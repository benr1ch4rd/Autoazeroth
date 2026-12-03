-- aa/systems/assist.lua
-- Single Button Assistant: read Blizzard's "assisted combat" recommendation
-- and cast it ourselves, through our own cast path.
--
-- Owner's framing: the client ships an assisted-combat feature (the action bar
-- button that lights up with "cast this next"). Its own button casts
-- correctly, but every cast issued through it eats ~25% extra global cooldown.
-- C_AssistedCombat.GetNextCastSpell() is the READ half of that feature -- it
-- tells us the spell id it would have cast, with none of the button's own cast
-- path attached. So this file reads the recommendation and fires it down the
-- same Unlock path every other AA cast uses (see actions.lua:262 UseSpell),
-- which does not carry that penalty.
--
-- === THE API, AS PROBED LIVE ON THIS BUILD (2026-08-06, cannot be re-probed
-- from here) ==============================================================
--
--   C_AssistedCombat.GetNextCastSpell()    function, returned 24858 (a real
--                                           spell id) called with NO arguments
--   C_AssistedCombat.GetRotationSpells()   function, returned a 14-entry table
--   C_AssistedCombat.GetActionSpell        function, not otherwise probed
--   C_AssistedCombat.IsAssistedCombatSpell NIL -- does not exist on this build
--   C_AssistedCombat.SetUseAssistedCombat  NIL -- does not exist on this build
--   AssistedCombatManager                  table, exists
--
-- GetNextCastSpell is called with no arguments first, since that is the
-- form MEASURED to return a spell id here -- and only falls back to a
-- single boolean argument, still inside the same guard, because some
-- documented builds of this API take one. Every call is pcall-wrapped either
-- way, so a build that rejects both shapes just yields "no recommendation"
-- rather than an error.
--
-- === THE CAST PATH, AND WHY =============================================
--
-- Same idiom as Actions:UseSpell (actions.lua:262) and Actions:MountById
-- (actions.lua:423): pcall, then `Host.Unlock(fn, args)`; with no Host.Unlock
-- the cast is refused. A bare CastSpellByID does
-- NOT work under this unlocker -- see the header of actions.lua. CastSpellByID
-- rather than CastSpellByName because GetNextCastSpell hands back a numeric
-- id, and the gatherer's own protected cast (script.lua:3518,
-- `pcall(Unlock, CastSpellByID, spellId)`) and flight.lua:920 both confirm
-- CastSpellByID is a live global reachable through Unlock on this build.
--
-- === GUARDS ===============================================================
--
-- Every cast attempt requires, in order:
--   1. PERMISSION: `combat.assist_enabled` true, OR the currently loaded
--      rotation is a Single Button Rotation Helper bundle (manifest.sbr ==
--      true). Either alone is enough -- see shouldRun() below, just above
--      ASSIST_TICK. Both default to "off" -- the config key defaults false,
--      and nothing loads a rotation by itself -- so this is opt-in either
--      way, not something that starts firing spells the moment the file
--      loads.
--   2. Actions:_validate({dead, casting, gcd}) -- reused rather than
--      reimplemented, per the task brief. Covers "player alive",
--      "not already casting" and "not on GCD" in one call.
--   3. a valid ATTACKABLE target: UnitExists("target"),
--      UnitCanAttack("player","target"), and target not dead/ghost. This is
--      the same three-check shape combat.lua's playerHasHostileTarget and
--      defend.lua use (combat.lua:112-117) -- not reused directly because
--      that function is local to combat.lua and not exported, but the
--      technique and the SafeBool defaults are copied exactly.
--
-- Never faster than the GCD: the tick itself runs on a 0.1s cadence so a
-- newly-opened GCD is caught quickly, but Actions:_validate's `gcd = true`
-- check is what actually stops a second cast inside the same window -- the
-- 0.1s cadence is a poll rate, not the throttle.
--
-- === SECRET VALUES ========================================================
--
-- Every Blizzard read that can hand back a Secret Value goes through
-- AA.UnwrapNum / AA.Unwrap / AA.SafeBool before it is compared, exactly as
-- taint.lua and looting.lua's header document. GetNextCastSpell's return is
-- laundered through AA.UnwrapNum before it is treated as a spell id: an
-- unreadable id means "no recommendation this tick", never a thrown error.
--
-- === ASSUMED, NOT PROBED (could not be re-verified from here) ============
--
-- GetNextCastSpell's optional-argument form: the brief notes it "may take
-- arguments on some builds". This build answers correctly with none, so the
-- no-arg call is tried first and is the one expected to succeed; the
-- single-boolean fallback is defensive plumbing for a build variance that
-- was not observed here, not a confirmed working path.
--
-- C_Spell.GetSpellInfo(id).name is assumed to be the field name for the
-- resolved spell name, by analogy with actions.lua:239-241's confirmed use of
-- the same table's .castTime field on this build. The legacy global
-- GetSpellInfo(id) is tried as a second path if the table lookup comes back
-- empty, since aa/ported code (tracker-simple.lua:212) still calls it.
local Host, AA = ...

local Assist = { name = "Assist",
    _lastTick     = 0,
    _lastCastAt   = 0,
    _lastSpellId  = nil,
    _lastSpellName = nil,
}

local LOG = "Assist"

-- AA.Config has no RegisterDefaults (see selling.lua:48) -- the default lives
-- here and the one read goes through cfg(). OFF by default: this replaces the
-- player's own rotation input, so it has to be switched on deliberately.
local DEFAULTS = { enabled = false }

local function cfg(key)
    return AA.Config:Get("combat.assist_" .. key, DEFAULTS[key])
end

-- === TWO INDEPENDENT PATHS TO "MAY RUN" ==================================
--
-- combat.assist_enabled (cfg("enabled") above) is the ORIGINAL manual
-- override, unchanged: switch it on and Assist runs under whatever rotation
-- happens to be loaded, or none at all. This is what the owner's first
-- in-game test used and it keeps working exactly as before -- nothing below
-- touches this key or reads it any differently than the file already did.
--
-- THE LOADED ROTATION IS THE OTHER SWITCH (owner, 2026-08-06). A Single
-- Button Rotation Helper bundle (tools/make_sbr.py, one identical copy under
-- every aa/rotations/basic/<class>/<spec>/) is a real, selectable rotation
-- like any other -- and LOADING it is what turns Assist on, no separate
-- toggle involved, no lifecycle call anywhere. This is self-correcting in a
-- way a stored flag is not: loading a DIFFERENT rotation, or unloading with
-- nothing to replace it, stops Assist with no teardown call at all, because
-- the next read of GetRotation() simply stops matching. There is no "assist
-- was left on" state to get stuck in.
--
-- The two paths are ORed together in shouldRun() below -- either one alone is
-- enough. The SBR bundle itself (aa/rotations/basic/*/*/sbr.lua) never
-- touches combat.assist_enabled and does not need to: this file is what
-- decides, by asking the bridge what is loaded, not by anything the bundle
-- does at load time.
local function sbrLoaded()
    local bridge = AA.EngineBridge
    if not bridge then return false end
    local ok, rot = pcall(function() return bridge:GetRotation() end)
    if not ok or type(rot) ~= "table" then return false end
    local manifest = rot.manifest
    if type(manifest) ~= "table" then return false end
    -- The marker is a FIELD, not a name or author match -- see
    -- tools/make_sbr.py, which stamps `"sbr": true` into every generated
    -- rotation.json. A different rotation that happens to be named or
    -- authored similarly does not trip this.
    return manifest.sbr == true
end

local function shouldRun()
    if cfg("enabled") == true then return true end
    return sbrLoaded()
end

-- Poll cadence, not the cast throttle. The real throttle is
-- Actions:_validate's gcd check inside _canAct(); this just governs how soon
-- a freshly-open GCD is noticed.
local ASSIST_TICK = 0.1

-- === READS ================================================================

-- C_AssistedCombat.GetNextCastSpell(), defensively. No-arg first (the form
-- MEASURED to work on this build, see header); a single boolean second, for a
-- build variance the brief flagged but that could not be probed from here.
-- Returns a plain Lua number, or nil if nothing is recommended right now
-- (out of combat, no target, or the API genuinely has no answer).
local function readNextCastSpellId()
    if not (C_AssistedCombat and C_AssistedCombat.GetNextCastSpell) then
        return nil
    end
    local fn = C_AssistedCombat.GetNextCastSpell

    local ok, v = pcall(fn)
    if ok then
        local n = AA.UnwrapNum(v)
        if n and n > 0 then return n end
    end

    -- Fallback shape only, unverified on this build -- see header.
    local ok2, v2 = pcall(fn, false)
    if ok2 then
        local n = AA.UnwrapNum(v2)
        if n and n > 0 then return n end
    end

    return nil
end

-- Spell id -> display name, laundered. Tries C_Spell.GetSpellInfo's table
-- form first (the path actions.lua:239-241 already relies on for castTime on
-- this build), then the legacy global as a second path. Returns nil rather
-- than a placeholder -- the caller decides how to show "no name yet".
local function resolveSpellName(id)
    if not id then return nil end
    local name

    pcall(function()
        if not (C_Spell and C_Spell.GetSpellInfo) then return end
        local info = C_Spell.GetSpellInfo(id)
        if type(info) ~= "table" then return end
        local n = AA.Unwrap(info.name)
        if type(n) == "string" and n ~= "" then name = n end
    end)

    if not name then
        pcall(function()
            if not GetSpellInfo then return end
            local n = AA.Unwrap(GetSpellInfo(id))
            if type(n) == "string" and n ~= "" then name = n end
        end)
    end

    return name
end

-- Public. The equivalent of Selling:Preview() -- resolves and returns WITHOUT
-- casting, so the human can inspect what assist would do next from a /run
-- line with nothing at risk.
--
--   /run local id, name = AA.Assist:NextSpell() print(id, name)
--
function Assist:NextSpell()
    local id = readNextCastSpellId()
    if not id then return nil, nil end
    return id, resolveSpellName(id)
end

-- === GUARDS ================================================================

-- True/false, reason. Every precondition the header promises, checked in
-- order so the FIRST failure is the one reported.
function Assist:_canAct()
    if not shouldRun() then return false, "disabled" end
    if not AA.Actions then return false, "no_actions" end

    local ok, reason = AA.Actions:_validate({ dead = true, casting = true, gcd = true })
    if not ok then return false, reason end

    -- COMBAT IS NOT REQUIRED, and requiring it was a deadlock.
    --
    -- MEASURED on a training dummy, 2026-08-06: with a valid attackable target
    -- and the SBR loaded, the assistant recommended Sunfire for ten seconds and
    -- assist never cast once, because Sunfire is the spell that would have
    -- STARTED the combat this gate was waiting for. A rotation helper that can
    -- only join a fight already in progress cannot open one, so it never fires
    -- at all.
    --
    -- The real gate is the TARGET: a live, attackable target the player chose,
    -- checked just below. Opening on it is what a rotation is for, and the
    -- consent is loading the SBR rotation (or setting the manual override) --
    -- not a second condition on top.
    

    -- Valid attackable target. Same three-check shape as combat.lua's
    -- playerHasHostileTarget / defend.lua's isValidCombatTarget (both
    -- local to their own files, so this is the technique copied, not a
    -- shared call) -- SafeBool defaults chosen so an unreadable signal never
    -- CREATES permission to cast, only ever fails to grant it.
    if not AA.SafeBool(false, UnitExists, "target") then
        return false, "no_target"
    end
    if not AA.SafeBool(false, UnitCanAttack, "player", "target") then
        return false, "target_not_attackable"
    end
    if AA.SafeBool(true, UnitIsDeadOrGhost, "target") then
        return false, "target_dead"
    end

    return true
end

-- === CAST ==================================================================

-- The protected call, in actions.lua's form (UseSpell, actions.lua:288-291):
-- pcall, then Host.Unlock (refused when absent). CastSpellByID
-- because GetNextCastSpell hands back a numeric id -- confirmed reachable
-- through Unlock by script.lua:3518 and flight.lua:920, both of which cast
-- this same way.
function Assist:_cast(spellId)
    local ok, err = pcall(function()
        if not (type(Host.Unlock) == "function" and type(Host.CastSpellByID) == "function") then
            error("Host.Unlock/CastSpellByID unavailable")
        end
        return Host.Unlock(Host.CastSpellByID, spellId)
    end)
    if not ok then
        AA.Log:Error(LOG, "Cast execution error: %s", tostring(err))
        return false
    end
    return true
end

-- === TICK ==================================================================

function Assist:update()
    -- Island Expeditions nuke mode fights by itself and holds every rotation
    -- off for the run (aa/systems/island_expeditions.lua). Assist:_cast is
    -- NOT guarded: nuke mode casts through it.
    if AA.combatHold == "islands-nuke" then return end
    if not shouldRun() then return end

    local now = GetTime()
    if now - self._lastTick < ASSIST_TICK then return end
    self._lastTick = now

    local ok, reason = self:_canAct()
    if not ok then
        -- LOG THE CHANGE, NOT THE TICK. This fires every 0.1s while enabled,
        -- so logging each skip wrote ~10 lines a SECOND -- which flushed a set
        -- of real rotation load failures out of the log before they could be
        -- read. A diagnostic that destroys other diagnostics is worse than no
        -- diagnostic. Only a CHANGE of reason is worth a line.
        if reason ~= self._lastSkip then
            self._lastSkip = reason
            AA.Log:Debug(LOG, "skip: %s", tostring(reason))
        end
        return
    end
    self._lastSkip = nil

    local id, name = self:NextSpell()
    if not id then return end

    if self:_cast(id) then
        self._lastSpellId = id
        self._lastSpellName = name
        self._lastCastAt = now
        AA.Log:Debug(LOG, "cast %s (%d)", tostring(name or "?"), id)
        AA.Events:Fire("ASSIST_SPELL_CAST", id, name)
    end
end

-- True while EITHER path grants permission to run -- the manual override or
-- an SBR rotation loaded; see shouldRun() above. AA.State reads this;
-- nothing else should need it.
function Assist:IsEnabled()
    return shouldRun()
end

AA.Assist = Assist

if AA.systems then table.insert(AA.systems, Assist) end

-- Priority 82, ABOVE FIGHT (state.lua:125, priority 80). While assist is the
-- thing actually putting spells on the bar, naming the spell it just cast is
-- more specific than the generic "FIGHT" label -- the same reasoning
-- selling.lua:510 gives for SELL(56) outranking SELL(54). Reports nothing
-- outside combat or while the toggle is off, so it falls straight through to
-- FIGHT or IDLE exactly as before this file existed.
if AA.State then
    AA.State:Register("ASSIST", 82, function()
        if not shouldRun() then return nil end
        if not AA.SafeBool(false, UnitAffectingCombat, "player") then return nil end
        if not Assist._lastSpellName then return "" end
        -- Only attribute the label to a RECENT cast -- past a few seconds the
        -- last spell name is stale history, not what is happening now.
        if (GetTime() - (Assist._lastCastAt or 0)) < 3 then
            return Assist._lastSpellName
        end
        return ""
    end)
end

-- Own ticker; V2 has no central loop over AA.systems (see looting.lua:446).
-- The tick just calls update(), which re-applies its own ASSIST_TICK
-- throttle -- same shape as selling.lua's OnUpdate frame.
do
    local ticker = CreateFrame("Frame")
    ticker:SetScript("OnUpdate", function()
        if not (AA and AA.Assist) then return end
        local ok, err = pcall(Assist.update, Assist)
        if not ok then
            local L = AA.Log
            if L then pcall(L.Error, L, LOG, "Tick error: %s", tostring(err)) end
        end
    end)
end

return Assist
