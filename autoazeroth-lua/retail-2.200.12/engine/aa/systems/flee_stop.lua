-- aa/systems/flee_stop.lua -- stop a fleeing enemy before it fetches its friends.
--
-- Owner, 2026-10-15 (classic_beta): "Review CC/Snare/Root when enemies are
-- fleeing". On Classic many humanoid mobs run at ~15-20% health, and a runner
-- that reaches the next camp comes back with it. Before this module:
--
--   * DETECTION was health alone, rotation by rotation: the paladin's Hammer of
--     Justice (pal_hoj_runner, hp <= 25), the shaman's Frost Shock
--     (sha_frost_shock_hp), the warrior's Hamstring (low AND `moving`, which
--     does not say which direction). Nothing read the flee emote, nothing read
--     the direction, and five of the nine classic bundles had nothing at all.
--   * THE CHASE was already guarded: QuestEngine:_runnerHold (2026-10-06) stops
--     following a runner whose line crosses another mob's aggro ring and lets it
--     go after eight seconds. It had no switch; now combat.flee_no_chase is one.
--
-- WHAT THIS MODULE ANSWERS, for any classic rotation, with one call:
--
--   C.FleeStop.Act(target)  -> true when it issued a cast (the actor returns)
--
-- It judges whether the target is RUNNING AWAY (FleeStop.Judge) and, if so,
-- casts the first stop this character KNOWS from the class list below (a stun,
-- a root or a snare), or -- with no stop to hand and the runner out of melee --
-- a ranged finisher (Shoot / Throw / the wand). Nothing here moves the
-- character. Rotation-agnostic: it binds its own spells by NAME through the
-- Classic framework (AA.Classic.Spell), so every rank, range, cooldown, facing,
-- retreat and hold-fire rule of Spell:Cast applies unchanged.
--
-- HOW A BUNDLE REACHES IT. A bundle's `AA` is the ENGINE table and this module
-- lives on the HOST one -- but a classic bundle's `C` (AA.Classic) IS the host's
-- framework table (its actors register there, aa/core/engine_bridge.lua), so
-- the module hangs itself on it: `C.FleeStop`. An engine older than this file
-- simply has no C.FleeStop and the bundle's call is skipped.
--
-- === DETECTION, AND WHY EACH SIGNAL ======================================
--
--   1. THE EMOTE. "%s attempts to run away in fear!" arrives as
--      CHAT_MSG_MONSTER_EMOTE, with the mob's guid as arg 12 and its name as
--      arg 2. The strongest signal there is -- but NOT MEASURED on this client
--      (whether the event fires, and whether its text/guid are secret). Every
--      read is laundered and a value that will not read is simply no evidence.
--   2. DIRECTION. A mob moving (GetUnitSpeed > 0) with its heading more than
--      120 degrees off the player (unit.facing(player, 240) == false) is going
--      AWAY, whatever the player is doing. Mobs face where they walk.
--   3. GROWTH. When the heading will not read: the distance grew by GROW_YD
--      over GROW_SECS. Weaker -- the player backing off also grows it -- so it
--      is only asked when (2) cannot answer.
--   Both (2) and (3) need target health READABLE and at or under FLEE_HP. A nil
--   is a question: unreadable health is not "low", and a mob that may be
--   walking toward us is never called a runner.
--
-- === WHAT IT DELIBERATELY DOES NOT CAST ==================================
--
--   Fear, Intimidating Shout, Psychic Scream, Howl of Terror, Death Coil: they
--   make a mob RUN, the opposite of the point. Scatter Shot: not in this
--   build's class table (aa/data/classic_beta/class_spells.lua has no row), so
--   there is nothing to bind. Curse of Recklessness also stops a runner, but it
--   makes the mob hit harder -- the warlock bundle offers it behind its own
--   opt-in box (wlc_curse_runners) and this module leaves that choice there.
--
-- Spell names verified against aa/data/classic_beta/class_spells.lua (the
-- client's own SkillLineAbility, build 70009):
--   Hamstring 1715@8   Kidney Shot 408@30   Gouge 1776@6   Throw 2764
--   Shoot Bow 2480 / Shoot Gun 7918 / Shoot Crossbow 7919   Shoot (wand) 5019
--   Concussive Shot 5116@8   Wing Clip 2974@12   Frost Nova 122@10
--   Cone of Cold 120@26   Frostbolt 116@4   Curse of Exhaustion 18223 (lvl 0:
--   talent/rune -- Known() decides)   Mind Flay 15407@20   Entangling Roots
--   339@8   Frost Shock 8056@20   Hammer of Justice
--   853@8   Moonfire 8921@4   Earth Shock 8042@4
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or Host.issecretvalue
    if f then return f(...) end
    return false
end

local FleeStop = {
    FLEE_HP      = 30,   -- target health % at or under which movement-away counts
    GROW_SECS    = 0.5,  -- distance-growth window
    GROW_YD      = 1.0,  -- ...and how much it must grow inside it
    AREA_YD      = 10,   -- Frost Nova / Cone of Cold reach
    MELEE_YD     = 5,    -- a finisher only fires at a runner past this
    EMOTE_HP     = 40,   -- the emote is believed up to here (a NAME match is loose)
    BYSTANDER_YD = 12,   -- no idle mob may be this close for an area stop
    EMOTE_SECS   = 12,   -- an emote is evidence for this long
    RETRY_SECS   = 3,    -- one attempt per spell per runner per this long
    UNREAD_YD    = 999,  -- Unit.distance's "cannot tell"
    LOG_GAP      = 10,
    AWAY_CONE    = 240,  -- unit.facing(player, 240) == false -> heading > 120 deg off us
}
AA.FleeStop = FleeStop

-- === THE CLASS LISTS ====================================================
--
-- In priority order. kind: "stun" / "root" stop it dead (only worth casting
-- while it moves); "snare" slows it (skipped when our debuff already reads on
-- it). area: needs the runner within AREA_YD and no idle mob within
-- BYSTANDER_YD -- those spells land on everything in reach. self: cast on the
-- player (the spell is centred on us). minCp: needs at least that many combo
-- points (unreadable points = skip).
--
-- Earthbind Totem was here and is NOT (review 2026-10-15): a totem dropped at
-- our feet for a runner already leaving its 10 yd pulse is a wasted global and
-- a 45 s totem in the wrong place.
FleeStop.STOPS = {
    WARRIOR = { { "Hamstring", kind = "snare" } },
    ROGUE   = { { "Kidney Shot", kind = "stun", minCp = 3 }, { "Gouge", kind = "stun" } },
    HUNTER  = { { "Concussive Shot", kind = "snare" }, { "Wing Clip", kind = "snare" } },
    MAGE    = { { "Frost Nova", kind = "root", area = true, self = true },
                { "Cone of Cold", kind = "snare", area = true },
                { "Frostbolt", kind = "snare" } },
    WARLOCK = { { "Curse of Exhaustion", kind = "snare" } },
    PRIEST  = { { "Mind Flay", kind = "snare" } },
    DRUID   = { { "Entangling Roots", kind = "root" } },
    SHAMAN  = { { "Frost Shock", kind = "snare" } },
    PALADIN = { { "Hammer of Justice", kind = "stun" } },
}

-- Druid shapeshift forms in which nothing on either druid list can be cast:
-- Cat 768, Bear 5487, Dire Bear 9634, Aquatic 1066, Travel 783 (class table,
-- DRUID). Moonkin keeps both. A form that does not read is not "shifted".
FleeStop.DRUID_SHIFTED = { [768] = true, [5487] = true, [9634] = true, [1066] = true, [783] = true }

-- What makes a mob run that is NOT a flee for help. A mob under one of these is
-- feared, and "stopping" it would only break the control. The framework's cc
-- traits (feared / horrified, learned from the combat log by
-- aa/classic/cc.lua) are asked first; these spells, when the character knows
-- them, are then asked as our own debuff on the target.
FleeStop.OUR_FEARS = { "Fear", "Howl of Terror", "Death Coil", "Psychic Scream",
    "Intimidating Shout", "Scare Beast", "Turn Undead" }

-- Ranged finishers: only once no stop is available AND the runner is past
-- melee. `weapon`: needs exactly that kind in the ranged slot
-- (AA.PullControl:RangedWeapon). Hunters keep their own Auto Shot; paladins
-- have nothing ranged that is not already in their list.
local SHOTS = {
    { "Shoot Bow", weapon = "bow" }, { "Shoot Gun", weapon = "gun" },
    { "Shoot Crossbow", weapon = "crossbow" }, { "Throw", weapon = "thrown" },
}
local WAND = { { "Shoot", weapon = "wand" } }
FleeStop.FINISH = {
    WARRIOR = SHOTS, ROGUE = SHOTS,
    MAGE = WAND, PRIEST = WAND, WARLOCK = WAND,
    DRUID  = { { "Moonfire" } },
    SHAMAN = { { "Earth Shock" } },
}

-- === SETTINGS (Settings > Combat) =======================================
-- `~= false`: an unset key is ON, as the panel paints it.
function FleeStop.Enabled()
    local on = true
    pcall(function() on = AA.Config:Get("combat.flee_stop", true) ~= false end)
    return on
end

function FleeStop.NoChase()
    local on = true
    pcall(function() on = AA.Config:Get("combat.flee_no_chase", true) ~= false end)
    return on
end

-- === PURE: THE EMOTE TEXT ===============================================
-- enUS "%s attempts to run away in fear!". Lower-cased, so a capital or the
-- substituted name does not matter. Anything else -- a secret that would not
-- launder, another emote -- is not a flee.
function FleeStop.IsFleeEmote(text)
    if type(text) ~= "string" then return false end
    local t = text:lower()
    return t:find("run away in fear", 1, true) ~= nil
        or t:find("attempts to run away", 1, true) ~= nil
        or t:find("flees", 1, true) ~= nil
end

-- === PURE: IS IT RUNNING? ===============================================
--
-- s = { hp, moving, facingAway, grew, emote, isPlayer, cced, targetsOther },
-- each nil when it would not read. -> true / false / nil (cannot tell; the
-- caller treats nil as no).
--
-- THREE VETOES, ahead of every signal including the emote:
--   cced          it is feared / horrified (by us or anyone): not a runner.
--   targetsOther  its target READS and is not us (it is chasing the pet or
--                 another player). Unreadable is no veto -- mob targets do not
--                 read on this client ([CBAPI-27]).
--   facingAway == false   it is heading at us; the emote does not override.
function FleeStop.Judge(s)
    if type(s) ~= "table" or s.isPlayer == true then return false end
    if s.cced == true or s.targetsOther == true then return false end
    if s.facingAway == false then return false end
    local hp = type(s.hp) == "number" and s.hp or nil
    if s.emote == true and (hp == nil or hp <= FleeStop.EMOTE_HP) then return true end
    if hp == nil then return nil end
    if hp > FleeStop.FLEE_HP then return false end
    if s.moving == false then return false end
    if s.moving == nil then return nil end
    if s.facingAway == true then return true end
    if s.facingAway == false then return false end
    if s.grew == true then return true end
    if s.grew == false then return false end
    return nil
end

-- === PURE: IS IT RUNNING BLIND (FEARED / FLEEING)? =======================
--
-- Tester: the warlock still CHASES a feared enemy. The combat-log `feared` trait
-- (aa/classic/cc.lua) is ONE signal and it misses: no record when the log did not
-- show the aura (range, a dropped line), Death Coil is HORROR not fear, and a mob
-- that runs at low health has no aura at all. Auras cannot be read to check (every
-- C_UnitAuras path is refused in combat), so the answer is assembled from every
-- signal that does read:
--   feared / horrified  the log traits
--   ourCast             WE cast a fear-type spell at it and its duration has not run out
--   emote               "attempts to run away in fear"
--   hp/moving/facingAway/grew/targetsOther  the same behaviour reads Judge uses
-- s = { feared, horrified, ourCast, emote, hp, moving, facingAway, grew, targetsOther,
-- isPlayer }, each nil when it would not read. -> true, why | false | nil.
-- Only a true is acted on; a nil is a question and never switches anything.
function FleeStop.RunningFear(s)
    if type(s) ~= "table" or s.isPlayer == true then return nil end
    if s.feared == true then return true, "fear (log)" end
    if s.horrified == true then return true, "horror (log)" end
    -- standing still is not running, whatever the timer says: attack it where it stands
    if s.ourCast == true and s.moving ~= false then return true, "our fear cast" end
    if s.targetsOther == true then return false end
    local hp = type(s.hp) == "number" and s.hp or nil
    if s.emote == true and (hp == nil or hp <= FleeStop.EMOTE_HP)
        and s.moving ~= false and s.facingAway ~= false then
        return true, "flee emote"
    end
    if s.moving == true and s.facingAway == true and s.grew == true then
        return true, "moving away"
    end
    if hp and hp <= FleeStop.FLEE_HP and s.moving == true and s.facingAway == nil and s.grew == true then
        return true, "running at low health"
    end
    if s.feared == false and s.moving == false then return false end
    return nil
end

-- Seconds a fear-type spell holds a mob (by spell id), for the cast timer. The
-- longest rank is NOT assumed: the shortest is, so the timer under-claims.
-- area = hits everything near us, so the cast names no single guid.
FleeStop.FEAR_CASTS = {
    [5782] = { 10 }, [6213] = { 15 }, [6215] = { 20 },                      -- Fear
    [5484] = { 6, area = true }, [17928] = { 8, area = true },              -- Howl of Terror
    [6789] = { 3 }, [17925] = { 3 }, [17926] = { 3 },                       -- Death Coil
    [8122] = { 8, area = true }, [8124] = { 8, area = true },
    [10888] = { 8, area = true }, [10890] = { 8, area = true },             -- Psychic Scream
    [5246] = { 8, area = true },                                            -- Intimidating Shout
    [1513] = { 10 }, [14326] = { 15 }, [14327] = { 20 },                    -- Scare Beast
    [2878] = { 10 }, [5627] = { 15 }, [10326] = { 20 },                     -- Turn Undead
}
FleeStop.AREA_FEAR_YD = 12   -- an area fear is credited to a mob that was this close when it landed

-- === PURE: WHICH SPELLS, IN ORDER? ======================================
--
-- ctx = { moving, dist, bystanders, weapon, cp, shifted } (nil when unread).
-- read(entry) -> { known, castable, allowed, present, tried, repeating }:
--   known      the spellbook has it (only an explicit true counts)
--   castable   Spell:Castable(unit) -- range, cooldown, resource; only an
--              explicit false skips (the cast itself decides the rest)
--   allowed    the bundle's own switch for that spell; only false skips
--   present    our debuff reads on the runner (true/false; nil = cannot tell)
--   tried      we cast it at this runner inside its retry window
--   repeating  the auto-repeat is already going (Shoot / Throw)
-- -> an ordered list of { entry, "stop" | "finish" }. Act tries them in turn
-- and the first Cast that goes out wins, so an out-of-range Hamstring falls to
-- the Throw and a Kidney Shot on cooldown to Gouge.
local function usable(r)
    return type(r) == "table" and r.known == true and not r.tried
        and r.castable ~= false and r.allowed ~= false
end

function FleeStop.Candidates(class, ctx, read)
    local out = {}
    if type(class) ~= "string" or type(read) ~= "function" then return out end
    ctx = ctx or {}
    if class == "DRUID" and ctx.shifted == true then return out end
    local dist = ctx.dist
    local stops = FleeStop.STOPS[class] or {}
    for i = 1, #stops do
        local e = stops[i]
        local ok, r = pcall(read, e)
        if ok and usable(r) then
            local fit = true
            if e.area then
                fit = type(dist) == "number" and dist <= FleeStop.AREA_YD
                    and ctx.bystanders == 0
            end
            -- Stopped already (rooted, stunned, arrived): nothing to stop.
            if ctx.moving == false then fit = false end
            if e.minCp and not (type(ctx.cp) == "number" and ctx.cp >= e.minCp) then
                fit = false
            end
            -- A snare already on it is a snare not needed. nil (cannot tell)
            -- counts as on, like every aura read in the classic bundles.
            if fit and e.kind == "snare" and r.present ~= false then fit = false end
            if fit then out[#out + 1] = { e, "stop" } end
        end
    end
    if not (type(dist) == "number" and dist > FleeStop.MELEE_YD) then return out end
    local fin = FleeStop.FINISH[class] or {}
    for i = 1, #fin do
        local e = fin[i]
        if e.weapon == nil or e.weapon == ctx.weapon then
            local ok, r = pcall(read, e)
            -- Already shooting: casting it again would CANCEL it, and any other
            -- cast would stop it. Nothing more from this list.
            if ok and type(r) == "table" and r.repeating == true then return out end
            if ok and usable(r) then out[#out + 1] = { e, "finish" } end
        end
    end
    return out
end

-- The first candidate only.
function FleeStop.Pick(class, ctx, read)
    local c = FleeStop.Candidates(class, ctx, read)[1]
    if not c then return nil end
    return c[1], c[2]
end

-- === STATE ==============================================================
FleeStop._emoteGuid = {}   -- guid -> time of the flee emote
FleeStop._emoteName = {}   -- name -> time (when the guid will not read)
FleeStop._track = {}       -- guid -> { d0, t0, grew }
FleeStop._fearCast = {}    -- guid -> { at, secs }: a fear WE cast at it
FleeStop._areaFear = nil   -- { at, secs }: our last Howl / Scream
FleeStop._tried = {}       -- guid .. "|" .. spell -> time
FleeStop._spells = {}      -- name -> AA.Classic spell
FleeStop._logged = {}      -- guid -> time of the last "is fleeing" line

local function now()
    local ok, t = pcall(GetTime)
    return (ok and type(t) == "number") and t or 0
end

local function plain(v)
    if AA.Unwrap then
        local ok, u = pcall(AA.Unwrap, v)
        if not ok then return nil end
        v = u
    end
    local isSecret = issecretvalue
    if type(isSecret) == "function" then
        local ok, s = pcall(isSecret, v)
        if not ok or s then return nil end
    end
    return v
end

-- One CHAT_MSG_MONSTER_EMOTE. Never throws.
function FleeStop:OnEmote(text, name, guid)
    pcall(function()
        text = plain(text)
        if not FleeStop.IsFleeEmote(text) then return end
        local t = now()
        guid, name = plain(guid), plain(name)
        if type(guid) == "string" and guid ~= "" then self._emoteGuid[guid] = t end
        if type(name) == "string" and name ~= "" then self._emoteName[name] = t end
    end)
end

-- Did this mob emote a flee lately? By guid; by NAME only when the guid will
-- not read (a name is shared by the whole camp).
function FleeStop:Emoted(guid, name)
    local t = now()
    local at
    if type(guid) == "string" and guid ~= "" then
        at = self._emoteGuid[guid]
    elseif type(name) == "string" then
        at = self._emoteName[name]
    end
    return at ~= nil and (t - at) <= FleeStop.EMOTE_SECS
end

-- Distance growth for one guid: true / false once a window has passed, nil
-- before the first window ends or with no readable distance.
function FleeStop:_grew(guid, d, t)
    if type(guid) ~= "string" or type(d) ~= "number" or d >= FleeStop.UNREAD_YD then return nil end
    local h = self._track[guid]
    if not h then
        h = { d0 = d, t0 = t }
        self._track[guid] = h
        return nil
    end
    if (t - h.t0) >= FleeStop.GROW_SECS then
        h.grew = (d - h.d0) >= FleeStop.GROW_YD
        h.d0, h.t0 = d, t
    end
    return h.grew
end

local function prune(self, t)
    if (t - (self._prunedAt or 0)) < 30 then return end
    self._prunedAt = t
    for k, at in pairs(self._emoteGuid) do if t - at > 60 then self._emoteGuid[k] = nil end end
    for k, at in pairs(self._emoteName) do if t - at > 60 then self._emoteName[k] = nil end end
    for k, at in pairs(self._tried) do if t - at > 60 then self._tried[k] = nil end end
    for k, r in pairs(self._fearCast) do if t - r.at > 40 then self._fearCast[k] = nil end end
    for k, at in pairs(self._logged) do if t - at > 60 then self._logged[k] = nil end end
    for k, h in pairs(self._track) do if t - h.t0 > 60 then self._track[k] = nil end end
end

-- One read of the runner. Every field nil when it will not read.
function FleeStop:Sample(unit, player)
    local s = {}
    pcall(function() s.guid = plain(unit.guid) end)
    pcall(function() s.name = plain(unit.name) end)
    pcall(function() s.isPlayer = unit.player == true end)
    pcall(function()
        -- Unit.hp launders an unreadable CURRENT to 0 while the max reads, so
        -- 0 is "cannot tell" for a living mob, never "dying".
        local hp, max = unit.hp, unit.hpMax
        if type(hp) == "number" and type(max) == "number" and max > 0 and hp > 0 then s.hp = hp end
    end)
    pcall(function()
        local sp = unit.speed
        if type(sp) == "number" then s.moving = sp > 0 end
    end)
    pcall(function()
        local d = unit.distance
        if type(d) == "number" and d < FleeStop.UNREAD_YD then s.dist = d end
    end)
    pcall(function()
        local f = unit.facing(player, FleeStop.AWAY_CONE)
        if f == true then s.facingAway = false elseif f == false then s.facingAway = true end
    end)
    -- Its own target: only a target that READS and is someone else vetoes.
    pcall(function()
        local tt = unit.target
        if tt and tt.exists == true then
            local tg, pg = plain(tt.guid), plain(player.guid)
            if type(tg) == "string" and type(pg) == "string" then
                s.targetsOther = tg ~= pg
            end
        end
    end)
    pcall(function()
        if unit.feared == true or unit.horrified == true then s.cced = true end
    end)
    return s
end

local function playerClass(C)
    local c
    pcall(function() c = C.player.class end)
    return type(c) == "string" and c:upper() or nil
end

function FleeStop:_spell(C, name)
    local sp = self._spells[name]
    if not sp then
        local ok, made = pcall(C.Spell, name)
        if not (ok and type(made) == "table") then return nil end
        sp = made
        self._spells[name] = sp
    end
    return sp
end

-- Our own fear-type debuff on the unit (OUR_FEARS), for spells we know.
function FleeStop:_ourFear(C, unit)
    for i = 1, #FleeStop.OUR_FEARS do
        local sp = self:_spell(C, FleeStop.OUR_FEARS[i])
        local found = false
        if sp then
            pcall(function()
                if sp:Known() == true and sp:BuffRemains(unit) ~= nil then found = true end
            end)
        end
        if found then return true end
    end
    return false
end

local function bystanders()
    local T = AA.Threat
    if not (T and T.BystanderCount) then return nil end
    local ok, n = pcall(T.BystanderCount, T, FleeStop.BYSTANDER_YD)
    return (ok and type(n) == "number") and n or nil
end

local function rangedWeapon()
    local PC = AA.PullControl
    if not (PC and PC.RangedWeapon) then return nil end
    local ok, w = pcall(PC.RangedWeapon, PC)
    return ok and w or nil
end

-- One successful cast of ours (UNIT_SPELLCAST_SUCCEEDED, unit "player"). A
-- fear-type spell starts a timer on the target's guid (or, for an area one, a
-- global timer). Never throws; an unreadable id or guid is simply no evidence.
function FleeStop:OnOwnCast(spellId, targetGuid)
    pcall(function()
        spellId, targetGuid = plain(spellId), plain(targetGuid)
        local row = type(spellId) == "number" and FleeStop.FEAR_CASTS[spellId] or nil
        if not row then return end
        local t = now()
        if row.area then
            self._areaFear = { at = t, secs = row[1] }
        elseif type(targetGuid) == "string" and targetGuid ~= "" then
            self._fearCast[targetGuid] = { at = t, secs = row[1] }
        end
    end)
end

-- Is the fear WE cast at this guid still inside its duration? `area` credits an
-- area fear (Howl / Scream), which names no guid.
function FleeStop:OurFearActive(guid, area)
    local t = now()
    local r = type(guid) == "string" and self._fearCast[guid] or nil
    if r and (t - r.at) <= r.secs then return true end
    local a = self._areaFear
    if area and a and (t - a.at) <= a.secs then return true end
    return false
end

-- THE READ BOTH FEAR-SWITCH CALLERS MAKE (the warlock actor, the quest engine):
-- is this unit feared or running blind? true / false / nil, plus the reason. See
-- FleeStop.RunningFear. `unit` is an AA.Classic unit. Never throws.
function FleeStop:ReadFeared(unit)
    local C = AA.Classic
    if not (C and unit) then return nil end
    local ok, v, why = pcall(function()
        local s = self:Sample(unit, C.player)
        pcall(function() s.feared = unit.feared end)
        pcall(function() s.horrified = unit.horrified end)
        s.emote = self:Emoted(s.guid, s.name)
        s.grew = self:_grew(s.guid, s.dist, now())
        s.ourCast = self:OurFearActive(s.guid, s.moving == true and s.facingAway == true)
        return FleeStop.RunningFear(s)
    end)
    if not ok then return nil end
    return v, why
end

-- Is THIS unit running away right now? true / false / nil.
function FleeStop:IsFleeing(unit)
    local C = AA.Classic
    if not (C and unit) then return nil end
    local s = self:Sample(unit, C.player)
    if not s.cced and self:_ourFear(C, unit) then s.cced = true end
    s.emote = self:Emoted(s.guid, s.name)
    s.grew = self:_grew(s.guid, s.dist, now())
    return FleeStop.Judge(s), s
end

-- THE ONE CALL A ROTATION MAKES. true when a cast was issued.
--
-- allow(name) (optional): the bundle's own switch for a spell on these lists
-- (war_hamstring, pal_hoj_runner, mage_frost_nova, ...). Only an explicit false
-- skips it; a throw is "no opinion". The bundles' own HEALTH thresholds for
-- their runner branches (war_hamstring_hp, pal_hoj_runner_hp,
-- sha_frost_shock_hp) are NOT applied here: this module's FLEE_HP and the
-- direction test decide what a runner is.
function FleeStop.Act(unit, allow)
    local self = FleeStop
    if not FleeStop.Enabled() then return false end
    local C = AA.Classic
    if not (C and C.Spell and unit) then return false end
    local ok, out = pcall(function()
        if C.player.combat ~= true then return false end
        if unit.exists ~= true or unit.dead == true or unit.enemy ~= true then return false end
        local t = now()
        prune(self, t)
        local fleeing, s = self:IsFleeing(unit)
        if fleeing ~= true then return false end
        local g = s.guid or s.name or "?"
        if not self._logged[g] or (t - self._logged[g]) > FleeStop.LOG_GAP then
            self._logged[g] = t
            AA.Log:Info("FleeStop", "%s is running away (%s, %s health), trying to stop it",
                tostring(s.name or g), s.emote and "flee emote" or "moving away",
                s.hp and string.format("%.0f%%", s.hp) or "unread")
        end
        local class = playerClass(C)
        if not class then return false end
        local ctx = { moving = s.moving, dist = s.dist, weapon = nil, bystanders = nil }
        if class == "ROGUE" then
            pcall(function()
                local cp = C.player.comboPoints
                if type(cp) == "number" then ctx.cp = cp end
            end)
        elseif class == "DRUID" then
            pcall(function()
                local f = C.player.formId
                if type(f) == "number" then ctx.shifted = FleeStop.DRUID_SHIFTED[f] == true end
            end)
        end
        -- Only asked when the class has something that needs them.
        local stops = FleeStop.STOPS[class] or {}
        for i = 1, #stops do if stops[i].area then ctx.bystanders = bystanders(); break end end
        local fin = FleeStop.FINISH[class] or {}
        if fin[1] and fin[1].weapon then ctx.weapon = rangedWeapon() end
        local function read(e)
            local name = e[1]
            local sp = self:_spell(C, name)
            if not sp then return nil end
            local r = {}
            r.known = sp:Known() == true
            if not r.known then return r end
            local at = self._tried[g .. "|" .. name]
            r.tried = at ~= nil and (t - at) < FleeStop.RETRY_SECS
            if type(allow) == "function" then
                local okA, a = pcall(allow, name)
                if okA and a == false then r.allowed = false end
            end
            pcall(function()
                if sp:Castable(e.self and C.player or unit) == false then r.castable = false end
            end)
            if e.kind == "snare" then
                local left = sp:BuffRemains(unit)
                r.present = left ~= nil
            end
            if e.weapon then
                local rep
                pcall(function() rep = sp:AutoRepeating() end)
                r.repeating = rep
            end
            return r
        end
        local list = FleeStop.Candidates(class, ctx, read)
        for i = 1, #list do
            local e, why = list[i][1], list[i][2]
            local sp = self:_spell(C, e[1])
            if sp and sp:Cast(e.self and C.player or unit) then
                self._tried[g .. "|" .. e[1]] = t
                AA.Log:Debug("FleeStop", "%s: %s on %s", why == "stop" and "stop" or "ranged finisher",
                    e[1], tostring(s.name or g))
                return true
            end
        end
        return false
    end)
    return (ok and out) and true or false
end

-- === EVENTS =============================================================
function FleeStop:Init()
    if self._frame or not CreateFrame then return end
    pcall(function()
        local f = CreateFrame("Frame")
        f:RegisterEvent("CHAT_MSG_MONSTER_EMOTE")
        f:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
        f:SetScript("OnEvent", function(_, event, text, name, ...)
            if event == "UNIT_SPELLCAST_SUCCEEDED" then
                -- (unit, castGUID, spellId): only ours; the target is whoever we hold now
                if text == "player" then
                    local g
                    pcall(function() g = UnitGUID("target") end)
                    FleeStop:OnOwnCast(select(1, ...), g)
                end
                return
            end
            local guid = select(10, ...)   -- arg 12: the sender's guid
            FleeStop:OnEmote(text, name, guid)
        end)
        self._frame = f
    end)
end

-- The bundles' handle: C.FleeStop. Re-done on every engine load, after the
-- framework (aa/core/load_engine.lua requires this file well after it).
if AA.Classic then pcall(function() AA.Classic.FleeStop = FleeStop end) end

return FleeStop
