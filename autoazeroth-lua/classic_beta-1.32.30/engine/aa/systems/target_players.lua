-- aa/systems/target_players.lua -- AA.TargetPlayers
--
-- "TARGET ENEMY PLAYERS" (Settings > Combat, combat.target_players, default OFF). On an RP-PvP
-- realm the bot must never pick another player as something to kill or auto-target. This is the
-- one policy; every automatic engagement choice asks it:
--   * AA.Classic.MayTarget (framework.lua)   -- every classic rotation's target / cast gate
--   * quest_engine mayAttack                 -- quest kill, grind, route, hunt choices
--   * Defend allHostiles                     -- defend / assist-the-pet / nearest-foe scans
--
-- DEFENDING YOURSELF IS ALLOWED: a player who HIT US in the last HIT_SECS (TP.AttackingMe, the
-- classic combat log) is never refused, so a player who attacks first can be fought back.
-- Owner, 2026-11-10: "it should only be if a player hits me, dont care if they target" -- a
-- target on us is not an attack. A PvP flag is never a reason to attack.
--
-- PLAYER PETS (owner, 2026-11-10: testers saw hunter/warlock pets attacked): a pet is never
-- started on either, whatever the toggle says; one that has hit us may be answered, and
-- Defend / the quest engine's defend arm take it only when nothing else is on us (FoeRefused).
-- A player pet also has NO aggro ring (NoRing): the owner's PvP flag does not read
-- (UnitName(token.."-owner") is nil), so the danger cannot be told -- nil = unknown = no ring.
--
-- POINTER VS TOKEN (live 2026-11-10, client-api.md [CBAPI-27]): a Unit* read handed a raw
-- object pointer answers false/nil for EVERYTHING through the host's _G, and correctly
-- through the engine env (AA.EngineHost.ENV). Pointer reads here go through the engine env
-- only; a _G answer on a pointer is a lie, not a "no".
--
-- A NIL IS A QUESTION: an unreadable player flag never excludes (only a definite player or
-- pet is refused). Classic flavours only (retail's PvP paths are untouched).
local Host, AA = ...
local TP = {}
if AA then AA.TargetPlayers = TP end

-- How long a hit on us from a unit counts as "it is attacking us".
TP.HIT_SECS = 6

-- Pure. GUID prefix -> "player" | "pet" | "npc", or nil for unreadable / unknown.
-- "Pet-" is a hunter pet or warlock demon (measured 2026-11-10); a guardian or totem is a
-- "Creature-" and stays AA.IsEnemyPet's business (aa/core/compat.lua, the totem toggle).
function TP.GuidKind(g)
    if type(g) ~= "string" or g == "" then return nil end
    local p = g:match("^(%a+)%-")
    if p == "Player" then return "player" end
    if p == "Pet" then return "pet" end
    if p == "Creature" or p == "Vehicle" or p == "GameObject" or p == "Vignette" then return "npc" end
    return nil
end

-- Pure. GUID prefix: "Player-..." is a player; other known prefixes are not; else nil.
function TP.IsPlayerGuid(g)
    local k = TP.GuidKind(g)
    if k == nil then return nil end
    return k == "player"
end

-- Pure. f = { guid, isPlayer (bool|nil), otherPet (bool|nil) } -> kind or nil. The GUID
-- decides when it reads; else the Unit* answers (UnitIsOtherPlayersPet true = a pet).
function TP.KindOf(f)
    local k = TP.GuidKind(f.guid)
    if k then return k end
    if f.isPlayer == true then return "player" end
    if f.otherPet == true then return "pet" end
    if f.isPlayer == false and f.otherPet == false then return "npc" end
    return nil
end

-- Pure. f = { hitAt, now, window, logRunning } -> true / false / nil.
-- OWNER, 2026-11-10: "it should only be if a player hits me, dont care if they target".
-- So ONLY a hit on us (damage, a miss, a debuff, an interrupt -- from the combat log) in the
-- last HIT_SECS counts. A target on us is NOT an attack. With no combat log to read: nil
-- (a question -- and a refusal treats it as "not attacking").
function TP.AttackDecide(f)
    local now, at = f.now, f.hitAt
    if type(now) == "number" and type(at) == "number" and now - at >= 0
            and now - at <= (f.window or TP.HIT_SECS) then
        return true
    end
    if f.logRunning == false then return nil end
    return false
end

-- Pure. f = { allowed, kind or isPlayer, attackingMe (bool|nil) } -> refused?
-- A pet is refused unless it is attacking us, whatever `allowed` says; a player only while
-- the toggle is OFF; anything else (or a unit that cannot be told) never.
function TP.Decide(f)
    local kind = f.kind or (f.isPlayer == true and "player" or nil)
    if kind == "pet" then return f.attackingMe ~= true end
    if f.allowed == true then return false end
    if kind ~= "player" then return false end           -- not a player, or cannot tell
    if f.attackingMe == true then return false end     -- self-defence
    return true
end

local function classic()
    local ok, v = pcall(function() return AA and AA.Flavour and AA.Flavour:IsClassic() == true end)
    return ok and v == true
end

-- Is the quest / guide engine running? While it is, the toggle is moot: owner (2026-11-10)
-- "never interact with the other faction while questing". A nil/failed read = not running.
function TP.Questing()
    local r = false
    pcall(function()
        local QE = AA and AA.QuestEngine
        if QE and QE.Running then r = QE:Running() == true end
    end)
    return r
end

function TP.Allowed()
    if TP.Questing() then return false end   -- questing: players are never a target, toggle or not
    local on = false
    pcall(function()
        if AA and AA.Config and AA.Config.Get then on = AA.Config:Get("combat.target_players", false) == true end
    end)
    return on
end

local function unwrap(v)
    if AA and AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
    end
    return v
end

local function clock()
    local ok, t = pcall(function() return GetTime() end)
    return ok and type(t) == "number" and t or nil
end

-- A pointer-taking Unit* function: the ENGINE env's only (see POINTER VS TOKEN above).
local function envFn(name)
    local f
    pcall(function()
        local E = AA and AA.EngineHost and AA.EngineHost.ENV
        if E then f = E[name] end
    end)
    return type(f) == "function" and f or nil
end

-- A definite boolean answer, or nil.
local function boolRead(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    v = unwrap(v)
    if v == true or v == false then return v end
    return nil
end

-- unit (OM entry / token / GUID) -> guid, token, pointer (each may be nil).
local function parts(unit, token)
    local guid, ptr
    if type(unit) == "table" then
        pcall(function()
            local g = unwrap(unit.guid)
            if type(g) == "string" then guid = g end
        end)
        if type(token) ~= "string" then
            local ok2, tk = pcall(rawget, unit, "token")
            if ok2 and type(tk) == "string" then token = tk end
        end
        -- rawget, numbers only: handing a table to a native is an access violation, not an error
        pcall(function()
            local p = rawget(unit, "truePointer") or rawget(unit, "pointer")
            if type(p) == "number" then ptr = p end
        end)
    elseif type(unit) == "string" then
        if unit:find("-", 1, true) then guid = unit elseif type(token) ~= "string" then token = unit end
    end
    if type(token) ~= "string" then token = nil end
    return guid, token, ptr
end
TP._parts = parts   -- test seam

-- "player" | "pet" | "npc" | nil for an OM entry, a token or a GUID.
function TP.Kind(unit, token)
    local guid, tok, ptr = parts(unit, token)
    local k = TP.GuidKind(guid)
    if k then return k end
    local isP, oPet
    if ptr then
        isP = boolRead(envFn("UnitIsPlayer"), ptr)
        oPet = boolRead(envFn("UnitIsOtherPlayersPet"), ptr)
    end
    if tok then
        if isP == nil then isP = boolRead(UnitIsPlayer, tok) end
        if oPet == nil then oPet = boolRead(UnitIsOtherPlayersPet, tok) end
        if guid == nil then
            local ok, g2 = pcall(function() return unwrap(UnitGUID(tok)) end)
            if ok and type(g2) == "string" then guid = g2 end
        end
    end
    return TP.KindOf({ guid = guid, isPlayer = isP, otherPet = oPet })
end

-- === WHO HIT US (the backup for an unreadable target) ======================
-- srcGuid -> GetTime() of its last damage / miss / debuff on us, from the classic combat log.
TP._hits = {}
local myGuid
local function meGuid()
    if myGuid then return myGuid end
    local ok, g = pcall(function() return unwrap(UnitGUID("player")) end)
    if ok and type(g) == "string" and g ~= "" then myGuid = g end
    return myGuid
end

function TP._onLog(info, subevent, src, dst)
    if type(subevent) ~= "string" or type(src) ~= "string" or type(dst) ~= "string" or src == "" then return end
    local me = meGuid()
    if not me or dst ~= me or src == me then return end
    local hostile = subevent:find("_DAMAGE", 1, true) or subevent:find("_MISSED", 1, true)
        or subevent == "SPELL_INTERRUPT"
        or (subevent == "SPELL_AURA_APPLIED" and type(info) == "table" and info[15] == "DEBUFF")
    if not hostile then return end
    local t = clock()
    if not t then return end
    local hits = TP._hits
    hits[src] = t
    -- bounded: drop stale entries once the table grows
    local n = 0
    for _ in pairs(hits) do n = n + 1 end
    if n > 64 then
        for g, at in pairs(hits) do if t - at > TP.HIT_SECS then hits[g] = nil end end
    end
end

local subscribed = false
local function ensureLog()
    if subscribed then return end
    pcall(function()
        local CL = AA and AA.ClassicCombatLog
        if CL and CL.Subscribe and CL:IsRunning() then
            if CL:Subscribe(TP._onLog) then subscribed = true end
        end
    end)
end

-- Our own object pointer (AA.Engine.player, else the engine's ObjectPointer("player")).
local function myPtr()
    local p
    pcall(function()
        local pl = AA.Engine and AA.Engine.player
        if type(pl) == "table" then p = rawget(pl, "truePointer") or rawget(pl, "pointer") end
    end)
    if type(p) == "number" then return p end
    local op = envFn("ObjectPointer")
    if op then
        local ok, v = pcall(op, "player")
        if ok and type(v) == "number" then return v end
    end
    return nil
end
TP._myPtr = myPtr   -- test seam

-- Is this unit's target US? true / false / nil. Measured 2026-11-10: UnitTarget(pointer) is
-- boolean false with no target, else the target's object pointer (a number). A token's
-- "<tok>target" read is trusted only when it says yes (it read false in live samples).
-- NOT part of "attacking us" (owner: only a hit counts); kept for diagnostics and callers
-- that want "who is looking at me".
function TP.TargetIsMe(unit, token)
    local _, tok, ptr = parts(unit, token)
    if ptr then
        local ut = envFn("UnitTarget")
        if ut then
            local ok, t = pcall(ut, ptr)
            if ok then
                t = unwrap(t)
                if t == false then return false end
                if type(t) == "number" then
                    local me = myPtr()
                    if me then return t == me or tostring(t) == tostring(me) end
                end
            end
        end
    end
    if tok then
        if boolRead(UnitIsUnit, tok .. "target", "player") == true then return true end
    end
    return nil
end

-- Is this unit attacking us -- has it HIT us lately? true / false / nil (TP.AttackDecide).
function TP.AttackingMe(unit, token)
    ensureLog()
    local guid, tok = parts(unit, token)
    if guid == nil and tok then
        pcall(function()
            local g = unwrap(UnitGUID(tok))
            if type(g) == "string" then guid = g end
        end)
    end
    return TP.AttackDecide({ hitAt = guid and TP._hits[guid] or nil, now = clock(),
        logRunning = subscribed })
end

-- unit: an object-manager entry, a unit token, or a GUID string. token: optional resolved token.
-- opts.attackingMe: caller already knows the unit is attacking us.
-- A player we are positively NOT able to attack is a friend (party/raid member, same-faction
-- bystander): the setting is about not starting fights with players, and a heal or buff on a
-- friend starts none. ONLY an explicit false from UnitCanAttack counts -- unreadable stays as
-- it was (a nil is a question, not a "friend"). Pets are not exempted.
local function friendly(unit, token)
    local _, tok, ptr = parts(unit, token)
    if ptr then
        local me = myPtr()
        if me and boolRead(envFn("UnitCanAttack"), me, ptr) == false then return true end
    end
    if tok and boolRead(UnitCanAttack, "player", tok) == false then return true end
    return false
end

function TP.Refused(unit, token, opts)
    if not classic() then return false end
    local kind = TP.Kind(unit, token)
    if kind ~= "player" and kind ~= "pet" then return false end
    if kind == "player" and friendly(unit, token) then return false end
    local allowed = kind == "player" and TP.Allowed()
    if allowed then return false end
    local attacking = opts and opts.attackingMe
    if attacking == nil then attacking = TP.AttackingMe(unit, token) end
    return TP.Decide({ allowed = false, kind = kind, attackingMe = attacking })
end

-- A FOE for Defend / the quest engine's defend arm. Refused: a player or pet not attacking us
-- (TP.Refused); an enemy pet / guardian (AA.IsEnemyPet) that is not attacking us; and one that
-- IS, while anything else in `list` that we may fight is on us -- the player first, never its
-- pet (owner, 2026-11-07). The same rule as Classic.EnemyPetRefused's lone-pet clause.
function TP.FoeRefused(u, list)
    if TP.Refused(u) then return true end
    local pet = AA and AA.IsEnemyPet and AA.IsEnemyPet(u) == true
    if not pet then return false end
    if TP.AttackingMe(u) ~= true then return true end
    if type(list) == "table" then
        for i = 1, #list do
            local o = list[i]
            if o ~= u and type(o) == "table" then
                local dead = false
                pcall(function() dead = unwrap(o.dead) == true end)
                if not dead and not (AA.IsEnemyPet and AA.IsEnemyPet(o) == true) and not TP.Refused(o) then
                    return true
                end
            end
        end
    end
    return false
end

-- === PVP-FLAGGED ENEMY PLAYERS (Settings > Combat, safety.flagged.*) =======
-- docs/superpowers/specs/2026-11-10-flagged-player-response-design.md section 3, owner's
-- answer 2 (2026-11-10): a FRIENDLY flagged player does NOT count. A threat is a player that
-- is free-for-all flagged, or PvP flagged AND hostile to us (it can attack us, is an enemy,
-- reacts hostile, or is of the other faction). Pure.
-- f = { ffa, pvp, canAttack, isEnemy, reaction, faction, myFaction } (each may be nil)
-- -> "threat" | "clear" | nil (a question: never starts a clock, never counts as gone).
local SIDES = { Alliance = true, Horde = true }
function TP.PvpThreatDecide(f)
    if type(f) ~= "table" then return nil end
    if f.ffa == true then return "threat" end
    if f.pvp == false then
        if f.ffa == false then return "clear" end
        return nil
    end
    if f.pvp ~= true then return nil end
    local r = tonumber(f.reaction)
    local otherSide = SIDES[f.faction] and SIDES[f.myFaction] and f.faction ~= f.myFaction
    if f.canAttack == true or f.isEnemy == true or (r and r <= 4) or otherSide then return "threat" end
    -- No hostile sign: friendly only on positive evidence (a friendly reaction, or "cannot
    -- attack" backed by "not an enemy" / our own side). Anything less is a question.
    local sameSide = SIDES[f.faction] and f.faction == f.myFaction
    if (r and r >= 5) or (f.canAttack == false and (f.isEnemy == false or sameSide)) then return "clear" end
    return nil
end

local function strRead(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    v = unwrap(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

local function numRead(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    v = unwrap(v)
    if type(v) == "number" then return v end
    return nil
end

-- One object-manager player entry -> "threat" | "clear" | nil. EVERY read is a pointer read
-- through the ENGINE env (POINTER VS TOKEN above): a host-_G UnitIsPVP on a pointer read
-- false for a flagged player in the 2026-11-10 measurement. No pointer: nil.
function TP.PvpThreat(unit)
    local _, _, ptr = parts(unit)
    if not ptr and type(unit) == "table" then
        pcall(function()
            local p = rawget(unit, "object")
            if type(p) == "number" then ptr = p end
        end)
    elseif not ptr and type(unit) == "number" then
        ptr = unit
    end
    if not ptr then return nil end
    local me = myPtr()
    local f = {
        ffa = boolRead(envFn("UnitIsPVPFreeForAll"), ptr),
        pvp = boolRead(envFn("UnitIsPVP"), ptr),
        faction = strRead(envFn("UnitFactionGroup"), ptr),
        myFaction = strRead(UnitFactionGroup, "player"),
    }
    if me then
        f.canAttack = boolRead(envFn("UnitCanAttack"), ptr, me)
        f.isEnemy = boolRead(envFn("UnitIsEnemy"), me, ptr)
        f.reaction = numRead(envFn("UnitReaction"), ptr, me)
    end
    return TP.PvpThreatDecide(f)
end

-- GetTime() of this GUID's last hit on us (the classic combat log), or nil.
function TP.HitAt(guid)
    ensureLog()
    if type(guid) ~= "string" then return nil end
    return TP._hits[guid]
end

-- No aggro ring for a player or a player's pet (classic only). GUID first; a pointer read
-- through the engine env when the GUID does not say.
function TP.NoRing(u)
    if not classic() then return false end
    local guid, _, ptr = parts(u)
    local k = TP.GuidKind(guid)
    if k then return k == "player" or k == "pet" end
    if ptr then
        if boolRead(envFn("UnitIsOtherPlayersPet"), ptr) == true then return true end
        if boolRead(envFn("UnitIsPlayer"), ptr) == true then return true end
    end
    return false
end

ensureLog()

return TP
