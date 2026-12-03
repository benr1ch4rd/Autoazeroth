-- aa/systems/defend.lua
-- Fight back. Nothing more.
--
-- === THE HOLE THIS FILLS =================================================
--
-- MEASURED 2026-08-02: a mob attacked mid-gather and the character stood
-- there. The rotation was loaded, selected, active and ENABLED
-- (AA.Engine.enabled = true, measured). It held NO TARGET, and a combat rotation
-- with no target casts nothing.
--
-- The engine's own auto-target has three independent gates, and a solo bot fails
-- every one of them:
--
--   A  aa/utils/score.lua:821       AA.AutoTarget() is only called when
--                                   AA.Engine.saved.misc_auto_target is true (or
--                                   bgbot/arenabot). V2's declared default is
--                                   false -- aa/systems/engine_settings.lua:74.
--   B  aa/helpers/auto-target.lua:70  `if #AA.fgroup == 1 then return end`,
--                                   and aa/utils/objects.lua:6437 appends the
--                                   player to fgroup, so SOLO IS ALWAYS 1.
--   C  aa/utils/score.lua:649-651   getViableEnemyTargets drops any enemy
--                                   failing `playerFacing`, so a mob hitting a
--                                   stationary character FROM BEHIND can never
--                                   become bestEnemyTarget.
--
-- None of that is an engine bug. It is a coherent design for a human-assisted
-- assistant: the human faces what they want dead and the engine refines within
-- that. It has no acquisition semantics because it was never asked for any.
-- The engine's own bgbot/arenabot escape hatches at score.lua:645/649/706 are the
-- engine admitting that a bot needs different rules.
--
-- So we do not fight the engine. We do not flip misc_auto_target (it clears
-- gate A only -- B and C still fire, so nothing changes for a solo character).
-- We do not set AA.Engine.bgbot. We write ONE thing: the client target, and only
-- into a vacuum.
--
-- Setting the client target bypasses all three gates at once, and it cascades:
-- 53 of the 129 files in aa/rotations/advanced/ read AA.target directly, and
-- the engine's auto-face turns the character on the first cast that asks for it
-- (aa/utils/Spell.lua:1853-1871, auto_face_enabled default true at
-- engine_settings.lua:82) -- which makes playerFacing true, which lets the engine's
-- own bestEnemyTarget start resolving with no further help. One target write
-- unblocks the whole pipeline. That is why this file does nothing else.
--
-- === WHAT IT DOES NOT OWN ================================================
--
-- It does NOT touch AA.Engine.enabled. AA.Combat:_supervise is the sole owner of
-- that flag (aa/systems/combat.lua:138-148) and two writers on one 100ms
-- ticker is precisely how this codebase produced its orphaned-actor and
-- stop-path bugs (aa/systems/rotation_control.lua:28-31). The two are
-- orthogonal: _supervise answers "may the rotation run", this answers "what
-- does it run against".
--
-- It does NOT move the character, so it is deliberately NOT in
-- AA.HaltMovement's list -- see the note above Defend:Init.
--
-- It does NOT override a target the player holds. If there is a live hostile
-- target, we are silent. We fill a vacuum; we never overrule a choice. That is
-- also what keeps this from ever fighting the engine's own AutoTarget if a group
-- forms or misc_auto_target gets turned on.
--
-- === HOW THE TARGET IS ACTUALLY SET ======================================
--
-- NOT obj.setTarget(). The engine's wrapper (aa/utils/objects.lua:4701-4710) ends in
-- `TargetUnit(objectInstance.pointer)`, and on this build that name resolves to
-- BLIZZARD's protected, unit-TOKEN-taking TargetUnit. Handing that a raw object
-- pointer is a silent no-op -- MEASURED on a unit 1.0 yd away, ok=true and the
-- target stayed nil, through both AA.Engine.protected.TargetUnit and a direct call
-- (adapters/nilname/_autoazerothV2.lua:114-118). That measurement is the whole
-- reason the adapter publishes a colliding-with-nothing alias:
--
--     adapters/nilname/_autoazerothV2.lua:123-125   _G.__aa_TargetUnit = TargetUnit
--
-- which is NilName's native, pointer-accepting function. aa/ui/panels/objects.lua
-- :297-323 is the working, in-game-proven consumer, and this is the same call.
-- setTarget() is kept only as a fallback for a host where the alias is absent.
-- NOTE 2026-10-31: the no-op measurement is dated 2026-07-30. The LNENV chain came
-- a day later and by code trace setTarget now reaches the same native
-- (docs/api-review/units.md Q3: inferred, not re-measured); pve_targeting.lua
-- records both paths working live 2026-08-28. The alias stays the right call.
--
-- Never pass an engine object where a pointer is expected: an object is a TABLE
-- (.x .y .z .name .id .exists .distance .health plus methods). The pointer is
-- the `truePointer`/`pointer` FIELD on it, read with rawget.
local Host, AA = ...

local Defend = {
    name = "Defend",
    -- Run generation. The ticker captures it and drops itself if it no longer
    -- matches -- the pattern aa/systems/interact.lua:207-213 established after
    -- three separate "kept going after STOP" bugs. A boolean would not survive
    -- Stop() immediately followed by Start().
    _gen = 0,
    _ticker = nil,
    _lastSet = nil,
}

-- 100ms, matching AA.Threat's rescan (aa/systems/threat.lua:182) so we never
-- read a list older than one of its passes.
local TICK = 0.1
-- At most one target write per second. Mirrors the engine's own auto-target cooldown
-- (aa/helpers/auto-target.lua:5-14, 74). It is what stops this spamming, and
-- what leaves a human who is deliberately retargeting a full second of quiet.
local SET_COOLDOWN = 1.0

-- === PREDICATES ==========================================================

-- Same technique as aa/systems/combat.lua:112-117 (playerHasHostileTarget),
-- which is not exported and is not being exported: UnitExists / UnitCanAttack /
-- UnitIsDeadOrGhost all return SECRET booleans under ForceTaint_Strong, so every
-- read is a SafeBool. The defaults are chosen so an unreadable signal never
-- CREATES a reason to act -- an unreadable "do I have a target" answers "yes,
-- leave it alone", so we stay silent rather than stamping on something.
local function playerHasHostileTarget()
    if not AA.SafeBool(false, UnitExists, "target") then return false end
    if not AA.SafeBool(false, UnitCanAttack, "player", "target") then return false end
    if AA.SafeBool(true, UnitIsDeadOrGhost, "target") then return false end
    return true
end

-- Health percent off an engine object. `.hp` is the engine's own percent handler
-- (aa/utils/objects.lua:3731, computed as 100 * effectiveHealth / maxHealth);
-- `.hpa` is hp-plus-absorbs (:3860). Both go through the attribute metatable,
-- so both are pcall'd, and the result is laundered with AA.UnwrapNum before it
-- is ever compared -- an un-laundered Secret throws on `<`.
--
-- An unreadable health does NOT disqualify a candidate. Defending yourself must
-- not depend on a number being readable, so it sorts last (100) and stays
-- eligible.
local function hpPercent(obj)
    local v
    pcall(function() v = AA.UnwrapNum(obj.hp) end)
    if type(v) ~= "number" then
        pcall(function() v = AA.UnwrapNum(obj.hpa) end)
    end
    if type(v) ~= "number" then return 100 end
    if v < 0 then return 0 end
    if v > 100 then return 100 end
    return v
end

local function isDead(obj)
    local dead = false
    pcall(function() dead = obj.dead and true or false end)
    if dead then return true end
    -- A DEFINITE 0% is a corpse or a mob dying this frame (live 2026-11-09: "targeting
    -- Kolkar Outrunner at 0% HP", then nothing to shoot). hpPercent() answers 100 for an
    -- unreadable bar, so only a number that read as <= 0 counts -- a nil is a question.
    local v
    pcall(function() v = AA.UnwrapNum(obj.hp) end)
    if type(v) == "number" and v <= 0 then return true end
    return false
end

-- === ASSISTING THE PET ===================================================
--
-- Live 2026-11-09 (L11 troll hunter, Boar pet): the pet fought, the bot stood. Holes:
--   * the pick took a 0% mob (dead this frame) and never looked again;
--   * the target was a friendly NPC left over from a quest talk, or a hostile 76 yd away
--     behind a wall, so "I hold a hostile target" kept Defend silent for ever;
--   * with the pet's attacker unreadable (every mob reads target=nil on classic_beta) only
--     "pettarget" says who the pet is on, and nothing used it when the Threat list was empty.
local PET_STALE_YD = 45     -- a hostile target farther than this, not fighting, is not our fight
local PET_STALE_S = 3       -- ...for this long, with the pet on something else

local function petInCombat()
    return AA.SafeBool(false, UnitAffectingCombat, "pet")
end

-- Everything hostile the object manager lists, both buckets.
local function allHostiles()
    local OM = AA.ObjectManager
    local out = {}
    if not OM then return out end
    for _, b in ipairs({ "enemies", "allEnemies" }) do
        local ok, l = pcall(OM.List, OM, b)
        if ok and type(l) == "table" then
            for i = 1, #l do
                -- Settings > Combat "Target enemy players" (OFF): a player is no foe to pick
                -- unless it is attacking us (AA.TargetPlayers; unreadable = kept).
                local TPl = AA.TargetPlayers
                local skip = false
                if TPl and TPl.Refused then
                    local okR, r = pcall(TPl.Refused, l[i])
                    skip = okR and r == true
                end
                if not skip then out[#out + 1] = l[i] end
            end
        end
    end
    return out
end

-- Never a foe: a player or a player's pet that is not attacking us, and an enemy pet that is
-- while something else in `list` is on us (AA.TargetPlayers.FoeRefused, classic only). Without
-- the module: the old rule, an enemy pet is never picked.
local function foeRefused(obj, list)
    local TPl = AA.TargetPlayers
    if TPl and TPl.FoeRefused then
        local ok, r = pcall(TPl.FoeRefused, obj, list)
        if ok then return r == true end
    end
    return (AA.IsEnemyPet and AA.IsEnemyPet(obj) == true) and true or false
end
Defend.FoeRefused = foeRefused   -- the quest engine's defend arm asks the same question

-- A mob someone else tagged (grey), or one TagWatch just dropped for that, is no pick for the
-- PET branches (issue #85: right after a grey drop, "pet fight, nearest foe" took another mob a
-- player was fighting). Same rule as the quest engine's picker (QuestEngine._mayAttack, which
-- borrows a token for an OM entry). Only an explicit false refuses; retail is unchanged.
-- The engaged list (mobs attacking us) never asks: a grey mob hitting us is still ours to fight.
local function mayFight(obj)
    if AA.Flavour and AA.Flavour.IsRetail and AA.Flavour:IsRetail() == true then return true end
    local QE = AA.QuestEngine
    local f = QE and QE._mayAttack
    if type(f) ~= "function" then return true end
    local ok, v = pcall(f, obj)
    return not (ok and v == false)
end
Defend._mayFight = mayFight

local function guidOfObj(obj)
    local g
    pcall(function() g = AA.Unwrap(obj.guid) end)
    return type(g) == "string" and g or nil
end

local function distOfObj(obj)
    local d
    pcall(function() d = AA.UnwrapNum(obj.distance) end)
    return type(d) == "number" and d or nil
end

-- The enemy object the PET is fighting right now (UnitGUID("pettarget") -> OM unit), or nil.
-- Only a DEFINITE alive + attackable pettarget counts. Second return: its guid.
function Defend:PetTargetObj()
    if not petInCombat() then return nil end
    if not AA.SafeBool(false, UnitExists, "pettarget") then return nil end
    if not AA.SafeBool(false, UnitCanAttack, "player", "pettarget") then return nil end
    if AA.SafeBool(true, UnitIsDeadOrGhost, "pettarget") then return nil end
    local pg
    pcall(function() pg = AA.Unwrap(UnitGUID("pettarget")) end)
    if type(pg) ~= "string" then return nil end
    local all = allHostiles()
    for i = 1, #all do
        if guidOfObj(all[i]) == pg and not isDead(all[i]) and mayFight(all[i]) then return all[i], pg end
    end
    return nil, pg
end

-- Nearest live hostile that is in combat within FOE_YD (pet in combat, nothing named it).
local FOE_YD = 35
function Defend:NearestFoe()
    local best, bd
    local all = allHostiles()
    for i = 1, #all do
        local o = all[i]
        local inCombat = false
        pcall(function() inCombat = o.combat == true end)
        local d = distOfObj(o)
        if inCombat and d and d <= FOE_YD and not isDead(o)
                and not foeRefused(o, all)
                and (bd == nil or d < bd)
                and mayFight(o) then        -- last: the token borrow runs only for a better pick
            best, bd = o, d
        end
    end
    return best
end

-- Why the target we hold is no use in a fight the pet is in -- or nil when it is fine or we
-- cannot tell. Friendly and dead are immediate; "hostile but far / not in combat while the
-- pet is on something else" has to last PET_STALE_S.
function Defend:_targetUseless(now)
    if not AA.SafeBool(false, UnitExists, "target") then self._staleSince = nil; return "no target" end
    if AA.SafeBool(true, UnitIsDeadOrGhost, "target") then self._staleSince = nil; return "target dead" end
    if AA.SafeBool(true, UnitCanAttack, "player", "target") == false then
        self._staleSince = nil; return "target not attackable"
    end
    local pobj, pg = self:PetTargetObj()
    if not pobj then self._staleSince = nil; return nil end
    local tg
    pcall(function() tg = AA.Unwrap(UnitGUID("target")) end)
    if type(tg) ~= "string" or tg == pg then self._staleSince = nil; return nil end
    if AA.SafeBool(true, UnitAffectingCombat, "target") then self._staleSince = nil; return nil end
    local far = false
    local all = allHostiles()
    for i = 1, #all do
        if guidOfObj(all[i]) == tg then
            local d = distOfObj(all[i])
            far = d ~= nil and d > PET_STALE_YD
            break
        end
    end
    if not far then self._staleSince = nil; return nil end
    self._staleSince = self._staleSince or now
    if (now - self._staleSince) >= PET_STALE_S then return "target far and idle while the pet fights" end
    return nil
end

local function nameOfObj(obj)
    local n
    pcall(function() n = AA.Unwrap(obj.name) end)
    return type(n) == "string" and n or nil
end

-- casting / channelling right now: a definite true only (an unreadable cast state is "no").
local function castingOf(obj)
    local c
    pcall(function() c = (obj.casting or obj.channeling) and true or false end)
    return c == true
end

-- === SELECTION ===========================================================

-- Lowest HP first. Exposed (not local) so the choice can be proven against the
-- live engaged list from the agent bridge without provoking a fight.
--
-- No execute-window hysteresis, deliberately: once we set a target the
-- "already holds a hostile target" early-out keeps us off it until it dies or
-- the player drops it, so focus-fire is a consequence of the vacuum rule rather
-- than a second mechanism that could disagree with it.
function Defend:Choose(list)
    if type(list) ~= "table" then return nil end
    -- A PLAYER, or AN ENEMY PLAYER'S PET, only when it is ATTACKING US (owner, 2026-11-10;
    -- the engaged list also holds units INFERRED to be on us, e.g. a flagged player fighting
    -- beside us), and a pet only when nothing else is on us (foeRefused). A unit that cannot
    -- be told is never skipped.
    local best, bestHp
    local el = {}
    for i = 1, #list do
        local obj = list[i]
        local tameG = AA.QuestEngine and AA.QuestEngine.TameHoldGuid and AA.QuestEngine.TameHoldGuid()
        if type(obj) == "table" and not isDead(obj)
                and not (tameG and (AA.Unwrap and AA.Unwrap(obj.guid) or obj.guid) == tameG)   -- the beast being tamed is never defended against
                and not foeRefused(obj, list) then
            local hp = hpPercent(obj)
            el[#el + 1] = { obj = obj, hp = hp, key = hp, name = nameOfObj(obj),
                casting = castingOf(obj), dist = distOfObj(obj) }
            if bestHp == nil or hp < bestHp then
                best, bestHp = obj, hp
            end
        end
    end
    -- THE DAMAGE DEALER FIRST (live 2026-11-09, four deaths to an Apprentice + its Voidwalker
    -- Minion: lowest-HP always found the minion): a caster before a melee mob before a summoned
    -- minion, lowest HP within a tier. An unreadable name is a melee mob = the old order.
    local TP = AA.TargetPriority
    if TP and #el >= 2 then
        local ok, pick, note = pcall(TP.Pick, el)
        if ok and pick then return pick.obj, pick.hp, note end
    end
    return best, bestHp
end

-- Everything that is fighting us or the pet and in reach of a shot: the engaged list, the pet's
-- attackers and any live hostile in combat within 40 yd, de-duplicated. Used so a summoned
-- minion's MASTER is visible even when the Threat list (built from "who targets me") misses it.
function Defend:_fightList()
    local out, seen = {}, {}
    local function add(o)
        if type(o) ~= "table" then return end
        local g = guidOfObj(o) or o
        if seen[g] then return end
        seen[g] = true
        out[#out + 1] = o
    end
    local T = AA.Threat
    local okE, eng = pcall(function() return T and T.GetEngagedUnits and T:GetEngagedUnits() end)
    if okE and type(eng) == "table" then for i = 1, #eng do add(eng[i]) end end
    local okP, pat = pcall(function() return T and T.GetPetAttackers and T:GetPetAttackers() end)
    if okP and type(pat) == "table" then for i = 1, #pat do add(pat[i]) end end
    local all = allHostiles()
    for i = 1, #all do
        local o = all[i]
        local inCombat = false
        pcall(function() inCombat = o.combat == true end)
        local d = distOfObj(o)
        if inCombat and d and d <= 40 and not isDead(o) then add(o) end
    end
    return out
end

-- Holding a hostile target that is a summoned minion (or a melee mob with a caster on us)
-- while a better one is alive: -> that unit, note. Nil = keep what we hold / cannot tell.
function Defend:_betterThanHeld()
    local TP = AA.TargetPriority
    if not TP then return nil end
    local tg
    pcall(function() tg = AA.Unwrap(UnitGUID("target")) end)
    if type(tg) ~= "string" then return nil end
    -- ONE OWNER: while the quest engine is defending (it picks and targets every tick through the
    -- same TargetPriority.Decide state) Defend stays out of the choice.
    local nowT = GetTime()
    if TP.ownerAt and (nowT - TP.ownerAt) < 2 then return nil end
    local tameG = AA.QuestEngine and AA.QuestEngine.TameHoldGuid and AA.QuestEngine.TameHoldGuid()
    local el, held = {}, false
    local fl = self:_fightList()
    for _, o in ipairs(fl) do
        local g = guidOfObj(o)
        if not isDead(o) and not (tameG and g == tameG) and not foeRefused(o, fl) then
            held = held or g == tg
            local hp = AA.UnwrapNum(o.hp)
            if type(hp) ~= "number" or hp <= 0 then hp = nil end
            el[#el + 1] = { obj = o, guid = g, hp = hp, name = nameOfObj(o), casting = castingOf(o),
                dist = distOfObj(o) }
        end
    end
    if not held then return nil end
    local ok, pick, note = pcall(TP.Decide, el, nowT, tg)
    if ok and pick and pick.guid ~= tg and not pick.grace then
        return pick.obj, note, pick.hp or hpPercent(pick.obj)
    end
    return nil
end

-- The one write. Returns true only when the primitive was actually reached.
function Defend:_target(obj)
    if type(obj) ~= "table" then return false end
    local ptr = rawget(obj, "truePointer") or rawget(obj, "pointer")
    if ptr == nil then return false end

    local native = (AA.Native and AA.Native.TargetUnit or __aa_TargetUnit)
    if type(native) == "function" then
        local ok, err = pcall(native, ptr)
        if not ok then AA.Log:Debug("Defend", "target failed: %s", tostring(err)) end
        return ok
    end

    -- Fallback only. Measured a no-op 2026-07-30, likely not now (see the header); on
    -- a host that promotes a pointer-taking TargetUnit it is correct.
    local ok, done = pcall(function()
        if type(obj.setTarget) ~= "function" then return false end
        return obj.setTarget() and true or false
    end)
    return (ok and done) and true or false
end

-- === THE PASS ============================================================

function Defend:_pass()
    if AA.running ~= true then return end
    if AA.paused == true then return end
    if AA.SafeBool(false, UnitIsDeadOrGhost, "player") then return end

    -- NOT IN PVP. Defend is for a solo character with nothing to answer an attack.
    -- In arena it took the target off the team every time a heal left us with no
    -- hostile target (live, Resto Shaman, 2026-10-31).
    if AA.InPvpInstance and AA.InPvpInstance() then return end

    -- NOT WHILE WE ARE RUNNING AWAY. A retreat drops the target deliberately
    -- (aa/systems/fleeing.lua, QuestTick): the Classic framework turns the
    -- character to face its target before a cast, so handing one back here
    -- would turn us round to look at what we are leaving. A throw is "not
    -- fleeing" -- this must never be the reason Defend stops defending.
    do
        local F = AA.Fleeing
        if F and F.IsFleeing then
            local okF, fleeing = pcall(F.IsFleeing, F)
            if okF and fleeing then return end
        end
    end

    -- NOT WHILE SOMEBODY NEEDS THE CHARACTER NOT TO FIGHT (AA.combatHold: the
    -- quest engine's death skip). The rotation is held on the same flag
    -- (aa/classic/framework.lua); a target handed over here would only turn
    -- the character round.
    if AA.combatHold then return end

    -- NOT WHILE THE HUNTER IS FEIGNING DEATH (AA.Feign, aa/classic/framework.lua):
    -- a target handed over plus a StartAttack would stand it up. Unset = no effect.
    do
        local Fg = AA.Feign
        if type(Fg) == "table" and Fg.Active then
            local okG, fz = pcall(Fg.Active, Fg)
            if okG and fz then return end
        end
    end

    -- NOT WHILE A PULL IS BEING DRAGGED TO CLEAR GROUND. Owner, 2026-10-09:
    -- "turn away from the mob, dont select them to attack, move away (kite)
    -- then re-target and attack when in a safe place". The quest engine drops
    -- the target for that run (QuestEngine:_dragStart) and takes the mob up
    -- again itself at the end -- and this pass, ten times a second, filled the
    -- vacuum it had just made. Live, 2026-10-10, inside one drag:
    --
    --   00:37:43 pull: walking Greymist Seer back 22yd to clear ground ...
    --   00:37:43 [Defend] attacked (in_combat) and holding no target -- targeting Greymist Seer at 100% HP
    --   00:37:44 [Defend] attacked (in_combat) and holding no target -- targeting Greymist Seer at 100% HP
    --
    -- AA.PullControl:IsDragging() is the question -- not IsHoldingFire: a
    -- ranged pull being opened holds fire WITH a target, and something else
    -- attacking us then is still ours to answer. It expires by itself, so an
    -- engine that stopped ticking cannot switch this off for good. A throw, or
    -- an older PullControl without it, is "not dragging" -- this must never be
    -- the reason Defend stops defending. Said ONCE a drag, at Debug.
    do
        local P = AA.PullControl
        if P and P.IsDragging then
            local okD, dragging = pcall(P.IsDragging, P)
            if okD and dragging then
                local id
                pcall(function() id = P.DragId and P:DragId() or 0 end)
                if self._dragSaid ~= id then
                    self._dragSaid = id
                    AA.Log:Debug("Defend", "a pull is being dragged to clear ground, standing down until it is over")
                end
                return
            end
        end
    end

    -- Never overrule a choice -- unless the pet is fighting and the choice is no use
    -- (dead, or a far idle hostile): see Defend:_targetUseless.
    local replacing
    local now = GetTime()
    local forced, forcedNote, forcedHp
    if playerHasHostileTarget() then
        -- A minion in hand with its master alive is no choice to respect.
        forced, forcedNote, forcedHp = self:_betterThanHeld()
        if forced then
            replacing = "holding a minion, caster alive"
        else
            if not petInCombat() then self._staleSince = nil; return end
            replacing = self:_targetUseless(now)
            if not replacing then return end
        end
    elseif petInCombat() then
        -- no hostile target held: name why (friendly NPC, corpse, nothing) for the log / clear
        replacing = self:_targetUseless(now)
        if replacing == "no target" or replacing == "target dead" then replacing = nil end
    end

    -- Is this a real fight? Reused, not re-derived -- aa/systems/combat.lua:121.
    local real, why = false, "no_combat_system"
    if AA.Combat and AA.Combat._fightIsReal then
        pcall(function() real, why = AA.Combat:_fightIsReal() end)
    end
    if not real and not petInCombat() then return end

    if self._lastSet and (now - self._lastSet) < SET_COOLDOWN then return end

    local list = AA.Threat and AA.Threat:GetEngagedUnits() or nil
    local obj, hp, tpNote = self:Choose(list)
    if forced then obj, hp, tpNote = forced, forcedHp or hpPercent(forced), forcedNote end
    -- The Threat list only saw the minion: look wider for its master.
    if obj and not forced then
        local TP = AA.TargetPriority
        if TP and TP.Classify(nameOfObj(obj), castingOf(obj)) == "minion" then
            local o2, h2, n2 = self:Choose(self:_fightList())
            if o2 then obj, hp, tpNote = o2, h2, n2 end
        end
    end
    -- ASSIST THE PET when nothing is on the player (2026-09-30, owner: "if our
    -- pet is being attacked then we must assist the pet"). A mob on the player
    -- always wins -- it is the one hurting us.
    if not obj and AA.Threat and AA.Threat.GetPetAttackers then
        obj, hp = self:Choose(AA.Threat:GetPetAttackers())
        if obj then why = "pet attacked" end
    end
    -- The pet's own target, then the nearest live hostile in combat beside us.
    if not obj and petInCombat() then
        local po = self:PetTargetObj()
        if po and self:Choose({ po }) then obj, hp, why = po, hpPercent(po), "pet target" end
        if not obj then
            local nf = self:NearestFoe()
            if nf and self:Choose({ nf }) then obj, hp, why = nf, hpPercent(nf), "pet fight, nearest foe" end
        end
    end
    if not obj then
        -- A friendly / dead target we cannot replace: say so once, never loop on it.
        if replacing and self._noPickSaid ~= replacing then
            self._noPickSaid = replacing
            AA.Log:Debug("Defend", "pet is fighting, %s, and no attackable foe is known yet -- retrying", replacing)
        end
        -- A friendly NPC left selected from a quest talk is dropped (the rotation reads
        -- "has a target" as done); the next pass picks the pet's foe once it reads.
        if replacing == "target not attackable" and type(Host.ClearTarget) == "function"
                and type(Host.Unlock) == "function"
                and not (self._clearedAt and (now - self._clearedAt) < 2) then
            self._clearedAt = now
            pcall(Host.Unlock, Host.ClearTarget)
        end
        return
    end
    self._noPickSaid = nil
    if replacing then
        AA.Log:Debug("Defend", "replacing the held target (%s) with the pet's fight", replacing)
    end

    if self:_target(obj) then
        self._lastSet = now
        local nm
        pcall(function() nm = tostring(AA.Unwrap(obj.name)) end)
        -- once per change: why the caster, not the body next to it
        if tpNote and self._tpSaid ~= nm then
            self._tpSaid = nm
            AA.Log:Info("Defend", "%s", tpNote)
        end
        -- the shared hold state follows what we actually targeted
        if AA.TargetPriority and AA.TargetPriority.Adopt then
            pcall(AA.TargetPriority.Adopt, guidOfObj(obj), obj, nm, now)
        end
        AA.Log:Info("Defend", "attacked (%s) and holding no target, targeting %s at %d%% HP",
            tostring(why), tostring(nm or "?"), math.floor(hp or 100))
    end
end

-- === LIFECYCLE ===========================================================

function Defend:Start()
    self._gen = self._gen + 1
    local gen = self._gen
    if self._ticker then
        pcall(function() self._ticker:Cancel() end)
        self._ticker = nil
    end
    self._lastSet = nil
    self._ticker = C_Timer.NewTicker(TICK, function()
        -- GENERATION CHECK. A ticker outlives a Cancel() that raced its own
        -- fire, and a second Start must never be steered by the first's ticker.
        if Defend._gen ~= gen then return end
        local ok, err = pcall(function() Defend:_pass() end)
        if not ok then AA.Log:Error("Defend", "tick error: %s", tostring(err)) end
    end)
    return true
end

function Defend:Stop(reason)
    self._gen = self._gen + 1
    if self._ticker then
        pcall(function() self._ticker:Cancel() end)
        self._ticker = nil
    end
    self._lastSet = nil
    AA.Log:Debug("Defend", "stopped (%s)", tostring(reason or "manual"))
    return true
end

-- NOT registered in AA.HaltMovement (aa/core/halt.lua). That list's real
-- question is "can it still DO something after we said stop", and the answer
-- here is no: every pass early-outs on `AA.running ~= true`, which every stop
-- path already clears (bootstrap.lua:377, main_window.lua:269/311,
-- anti_afk.lua:132) before it calls HaltMovement. Adding it would put a second
-- name in a list whose whole purpose is that nobody has to remember five of
-- them, for a system that stops itself. It moves nothing and, once stopped, it
-- does nothing.
--
-- The ticker itself runs unconditionally, like AA.Threat's
-- (aa/systems/threat.lua:171-179): it is one table read plus at most one
-- attribute read per attacker, and "am I being attacked with nothing selected"
-- must be answerable the moment a script starts, not 100ms afterwards.
function Defend:Init()
    if self._inited then return end
    self._inited = true
    self:Start()
    AA.Log:Debug("Defend", "ready (10Hz vacuum-only target acquisition)")
end

-- Diagnostic: the whole decision in one line, so this can be proven without
-- provoking a fight.
function Defend:Debug()
    local real, why = false, "n/a"
    if AA.Combat and AA.Combat._fightIsReal then
        pcall(function() real, why = AA.Combat:_fightIsReal() end)
    end
    local list = AA.Threat and AA.Threat:GetEngagedUnits() or {}
    local obj, hp = self:Choose(list)
    local nm
    if obj then pcall(function() nm = tostring(AA.Unwrap(obj.name)) end) end
    return ("running=%s paused=%s hasTarget=%s fightIsReal=%s(%s) engaged=%d pick=%s hp=%s ticker=%s gen=%d native=%s"):format(
        tostring(AA.running), tostring(AA.paused), tostring(playerHasHostileTarget()),
        tostring(real), tostring(why), #list, tostring(nm or "none"),
        tostring(hp and math.floor(hp) or "n/a"),
        tostring(self._ticker ~= nil), self._gen,
        type((AA.Native and AA.Native.TargetUnit or __aa_TargetUnit)) == "function" and "__aa_TargetUnit" or "MISSING")
end

AA.Defend = Defend
return Defend
