-- @name Slave
-- @version 0.2.0
-- @author AutoAzeroth
-- @description Follow, assist, buff and hand over to a master
-- @icon Interface\Icons\Spell_Holy_PrayerOfHealing
-- @flavours classic_beta
-- @status WIP
-- @plugin true
--
-- aa/scripts/slave.lua -- the Slave plugin (spec:
-- docs/superpowers/specs/2026-10-15-slave-design.md).
--
-- One plugin, one role per client: Master or Slave. The parts (link, follow,
-- assist, buffs, trade) are separate modules in aa/systems/slave_*.lua; this
-- file is the settings panel, the 0.25 s tick that runs them, and the party
-- invite handling.
--
-- === A PLUGIN, NOT A SCRIPT (2026-10-21) =================================
--
-- It was a script, so it took the one active-script slot and a master could
-- not run Questing (or Grinding) while it led. As a plugin it loads alongside
-- whatever script is active. OnStart / OnStop NEVER fire for a plugin
-- (docs/script-authoring.md s13), so OnLoad arms one 0.25 s ticker (S:Pulse)
-- and the run is decided on every pulse:
--
--   runs  <=>  plugin loaded  AND  slave.enabled (the panel's "Slave on")
--                             AND  AA.running (the bot's START)
--
-- AA.running stays in the gate on purpose: this is a BOT feature that walks
-- the character, the rotation that does its fighting only runs while the bot
-- does, and STOP must still stop a following slave. The pulse that sees the
-- gate open runs S:Start (the old OnStart), the one that sees it close runs
-- S:Stop (the old OnStop). OnUnload stops and cancels the ticker.
--
-- With a script running beside it, the single-caller rule below now matters
-- for real: Slave Gathering stays off while Questing runs. Follow / assist /
-- buffs do NOT check the active script -- they never had to, and that is
-- unchanged: a slave client is meant to run Slave without a moving script.
--
-- === RULES THAT SHAPE THIS FILE =========================================
--
--  * No chat, no whispers: everything between clients goes through
--    AA.SlaveLink (hidden, encoded addon messages).
--  * A nil is a question, never a "no": a master that cannot be read is
--    "waiting" (SlaveFollow gets visible = nil and does nothing), never "gone".
--  * No group key, no link: a MASTER with an empty slave.key logs a warning
--    and starts nothing -- an unkeyed link would accept anyone's messages. A
--    SLAVE with no key runs with the link stopped (2026-11-27, owner: "target
--    a player or name a player to follow as master without the master being
--    a bot"): it follows, assists and buffs the named party member read from
--    the game, and hears and says nothing. Trade, guide, quest gate and the
--    out-of-sight position broadcast need a master bot and a key.
--  * ONE caller ticks AA.Exploration per client. Slave Gathering therefore runs
--    only while the Questing script is not running (AA.QuestEngine:Running()).
--
-- Live calls this file makes that could NOT be checked offline (Task 8 verifies):
--  S._castOn (CastSpellByID with a unit / TargetUnit + CastSpellByName),
--  UnitIsVisible / UnitOnTaxi on party units, Unlock(C_UnitAuras.GetAuraDataByIndex)
--  on party units, AcceptGroup, C_PartyInfo.InviteUnit,
--  C_Container.GetContainerItemInfo().isBound, C_Container.GetContainerItemQuestInfo,
--  TradeFrameRecipientNameText, and the master's accept signal (S._acceptState:
--  TRADE_ACCEPT_UPDATE args, else TradeHighlightPlayer / TradeHighlightRecipient).
local Host, AA = ...

local LOG = "Slave"

local script = AA.API:RegisterScript({
    name        = "Slave",
    version     = "0.1.0",
    author      = "AutoAzeroth",
    slug        = "slave",
    description = "Follow, assist and hand over to a master",
})
if not script then
    AA.Log:Error(LOG, "RegisterScript returned nil, so the plugin is inert.")
    return
end

local S = {}
AA.Slave = S

S.linked = {}            -- master: slave name -> { state, at, reason }
S._tradeActive = false   -- master: a handover is under way
S._tradeStartedAt = 0
S._acceptAt = nil        -- master: time of our last AcceptTrade (rate limit)
S._tradeAcc = nil        -- master: { player, target } from TRADE_ACCEPT_UPDATE, this window
S._turn = nil            -- slave: { at, before = {name = true}, heard = {} } until our turn
S._asked = nil           -- slave: the last throttled MoveTo { x, y, t, owner }
S._openedOn = nil        -- slave: guid we last opened an attack on
S._gctx = nil            -- slave: the one gather ctx (nav / stop kept across ticks)
S._running = false       -- inside a run: S:Start has run, S:Stop not yet
S._ticker = nil          -- the plugin's one pulse ticker, OnLoad to OnUnload
S._down = true           -- set by OnUnload; the pulse checks it first
S._refused = nil         -- why the last S:Start refused (said once per reason)
S._lastHello = 0
S._warned = {}
S._lastFollow = nil      -- slave: what the previous tick's follow returned
S._buffAt = {}           -- slave: person name -> time of the last buff attempt
S._inviteAt = {}         -- master: slave name -> time of the last invite

local TICK_SECS         = 0.25
local HELLO_SECS        = 60
local INVITE_SECS       = 30    -- per listed name
local BUFF_BACKOFF_SECS = 10   -- per person, after a cast attempt
local TRADE_TIMEOUT     = 600   -- the master's handover ends after 10 minutes regardless (slaves go one at a time)
local TURN_SECS         = 90    -- slave: start anyway this long after the last predecessor progress
local ACCEPT_EVERY      = 1     -- master: at most one AcceptTrade a second
local MOVE_YD, MOVE_SECS = 3, 3 -- re-ask a route only when the goal moved this far or this long passed
local HOLD_SLACK_YD     = 1     -- quest engine's slack for a mob already opened on

-- ---------------------------------------------------------------- seams

function S._now() return (GetTime and GetTime()) or 0 end

local function unwrap(v) if AA.Unwrap then return AA.Unwrap(v) end return v end

-- ONE call: through Host.Unlock with the function object. With no Unlock it
-- REFUSES (false); never a bare call. Returns true when it did not throw.
local function call(fn, ...)
    if type(fn) ~= "function" then return false end
    local H = AA.Host
    local U = H and H.Unlock
    if type(U) == "function" then return (pcall(U, fn, ...)) end
    return false
end
S._call = call

-- Casting a buff ON a party member. AA.Actions:UseSpell casts at the current
-- target only, so the target is not disturbed when CastSpellByID takes a unit.
-- VERIFIED LIVE IN TASK 8: whether CastSpellByID accepts a unit on classic_beta;
-- the fallback (TargetUnit then CastSpellByName) changes the player's target.
function S._castOn(spellId, name, unit)
    local H = AA.Host
    local U = H and H.Unlock
    if type(U) ~= "function" then return false end
    if type(H.CastSpellByID) == "function" then
        return pcall(U, H.CastSpellByID, spellId, unit)
    end
    if type(H.TargetUnit) ~= "function" or type(H.CastSpellByName) ~= "function" then return false end
    local ok = pcall(U, H.TargetUnit, unit)
    if not ok then return false end
    return pcall(U, H.CastSpellByName, name)
end

-- Party invite by character name. Seam so the tests never touch the client.
-- VERIFIED LIVE IN TASK 8: C_PartyInfo.InviteUnit(name) on classic_beta.
function S._invite(name)
    if C_PartyInfo and C_PartyInfo.InviteUnit then
        return call(C_PartyInfo.InviteUnit, name)
    end
    return false
end

function S._target(obj)
    local p = rawget(obj, "truePointer") or rawget(obj, "pointer")
    local H = AA.Host
    if p == nil or not (H and type(H.Unlock) == "function" and type(H.TargetUnit) == "function") then return false end
    return pcall(H.Unlock, H.TargetUnit, p)
end

-- The current target's guid (laundered), or nil when there is none / unreadable.
function S._targetGuid()
    local ok, g = pcall(UnitGUID, "target")
    if ok then return unwrap(g) end
end

-- A unit's HELPFUL aura names as a set, or nil when they cannot be read.
-- UnitBuff is ABSENT on classic_beta ([CBAPI-7]); the bare C_UnitAuras call is
-- refused when tainted ([CBAPI-1] correction 2026-09-29), so it goes through
-- Unlock -- the same walk as Exploration._auras / QuestEngine._resSickRead.
-- The fields are secret until unwrapped; one unreadable name makes the whole
-- list a question (nil), never "that buff is missing".
function S._auras(unit)
    local C, U = C_UnitAuras, AA.Host and AA.Host.Unlock
    if type(C) ~= "table" or type(U) ~= "function" or type(C.GetAuraDataByIndex) ~= "function" then return nil end
    local out, unreadable = {}, false
    local ok = pcall(function()
        for i = 1, 40 do
            local d = U(C.GetAuraDataByIndex, unit, i, "HELPFUL")
            if type(d) ~= "table" then break end
            local name = unwrap(d.name)
            if type(name) == "string" and name ~= "" then out[name] = true else unreadable = true break end
        end
    end)
    if not ok or unreadable then return nil end
    return out
end

-- === MOVING: one throttled mover for the gather walk and the combat close ===
-- Navigation's coalescer only absorbs a same-spot re-ask within 0.3 s, so a
-- 0.25 s tick opened a new nav leg every other call. Re-ask only when the goal
-- moved MOVE_YD from the last ask, MOVE_SECS passed, or the owner changed.
function S._moveTo(x, y, z, owner)
    local N = AA.Navigation
    if not (N and N.MoveTo) then return false end
    return (pcall(function() N:MoveTo(x, y, z, function() end, nil, { owner = owner }) end))
end

function S.MoveThrottled(x, y, z, owner)
    local a, now = S._asked, S._now()
    if a and a.owner == owner and math.sqrt((a.x - x) ^ 2 + (a.y - y) ^ 2) <= MOVE_YD
        and now - a.t < MOVE_SECS then
        return false
    end
    if S._moveTo(x, y, z, owner) then S._asked = { x = x, y = y, t = now, owner = owner } end
    return true
end

function S._stopMove()
    S._asked = nil
    if AA.Navigation and AA.Navigation.Stop then pcall(function() AA.Navigation:Stop() end) end
end

-- === THE FIGHT: the quest engine's defend shape (quest_engine.lua _doDefend) ===
-- How close before attacking: the quest engine's own settings and role
-- (QuestMover:Mode), melee when the mode cannot be read. Edge-to-edge yards,
-- the object manager's `distance`.
function S._approach()
    local mode
    pcall(function() if AA.QuestMover and AA.QuestMover.Mode then mode = AA.QuestMover:Mode() end end)
    local key, def = "approachMelee", 1
    if mode == "ranged" then key, def = "approachRanged", 8 end
    local v = AA.Config and AA.Config.Get and AA.Config:Get("quest.engine." .. key, def)
    return tonumber(v) or def
end

function S._faceStop(x, y)
    S._stopMove()
    if AA.Steering and AA.Steering.FacePoint then pcall(function() AA.Steering:FacePoint(x, y) end) end
end

-- Open the attack: the quest engine's _openAttack (Auto Shot + StartAttack,
-- asking before it toggles) when it is loaded, else protected StartAttack.
function S._openAttack()
    local QE = AA.QuestEngine
    if QE and type(QE._openAttack) == "function" then return pcall(QE._openAttack, QE) end
    local prot = AA.Engine and AA.Engine.protected
    if prot and type(prot.StartAttack) == "function" then return pcall(prot.StartAttack) end
    return false
end

-- Target (only when it is not already ours), then in reach face and open once
-- per guid, out of reach close in on a combat-owned route. The rotation fights.
-- An unreadable distance is a question: target only, do not walk on a guess.
function S._engage(mob)
    local obj = mob and mob.obj
    if not obj then return nil end
    local g = mob.guid
    if g == nil or S._targetGuid() ~= g then S._target(obj) end
    local d, x, y, z
    pcall(function()
        d = obj.distance
        if AA.UnwrapNum then d = AA.UnwrapNum(d) end
    end)
    pcall(function() x, y, z = obj.position() end)
    if type(d) ~= "number" or type(x) ~= "number" then return "target" end
    local approach = S._approach()
    local hold = (g ~= nil and S._openedOn == g) and (approach + HOLD_SLACK_YD) or approach
    if d <= hold then
        S._faceStop(x, y)
        if g ~= nil and S._openedOn ~= g then
            S._openedOn = g
            S._openAttack()
        end
        return "fight"
    end
    S.MoveThrottled(x, y, z or 0, "combat")
    return "close"
end

-- The master's accept state this window: playerAccepted, targetAccepted, each
-- true / false / nil (unreadable). TRADE_ACCEPT_UPDATE(player, target) as the
-- event frame saw it when it has fired this window; else Blizzard's own trade
-- frame highlights, which that same event drives.
-- VERIFIED LIVE IN TASK 8: the event's args and the highlight frame names on
-- classic_beta.
local function shown(name)
    local f = AA.Host[name]
    if type(f) ~= "table" or type(f.IsShown) ~= "function" then return nil end
    local ok, v = pcall(f.IsShown, f)
    if not ok then return nil end
    return v and true or false
end
function S._acceptState()
    local st = S._tradeAcc
    local p = st and st.player
    local t = st and st.target
    if p == nil then p = shown("TradeHighlightPlayer") end
    if t == nil then t = shown("TradeHighlightRecipient") end
    return p, t
end

-- TRADE_ACCEPT_UPDATE's 1 / 0 as true / false; anything else nil.
local function accFlag(v)
    v = unwrap(v)
    if v == 1 or v == true then return true end
    if v == 0 or v == false then return false end
    return nil
end
function S.OnTradeEvent(event, a1, a2)
    if event == "TRADE_ACCEPT_UPDATE" then
        S._tradeAcc = { player = accFlag(a1), target = accFlag(a2) }
    else   -- TRADE_SHOW / TRADE_CLOSED: a new window, nothing known yet
        S._tradeAcc = nil
    end
end

-- ---------------------------------------------------------------- settings

-- enabled: the plugin's own On/Off (see the header). Default off -- loading a
-- plugin that walks the character must not be enough to set it walking.
local DEFAULTS = {
    enabled = false,
    role = "slave", master = "", key = "",
    slaves = "", keep_g = 0, keep_s = 0, keep_c = 0,
    whitelist = "", assist = true, buffs = true, gather = false,
}

local function cfgGet(k)
    local d = DEFAULTS[k]
    if AA.Config and AA.Config.Get then
        local v = AA.Config:Get("slave." .. k, d)
        if v == nil then return d end
        return v
    end
    return d
end

local function cfgSet(k, v)
    if AA.Config and AA.Config.Set then AA.Config:Set("slave." .. k, v) end
end

function S.cfg()
    local c = {}
    for k in pairs(DEFAULTS) do c[k] = cfgGet(k) end
    if c.role ~= "master" then c.role = "slave" end
    -- The master as UnitName answers it: no realm, no surrounding spaces. A
    -- typed "Boss-Realm" otherwise declined the master's own invite and never
    -- matched a party unit.
    c.master = tostring(c.master or ""):match("^%s*(.-)%s*$")
    c.master = c.master:match("^([^%-]+)") or c.master
    c.key = tostring(c.key or "")
    return c
end

-- "Linen Cloth, 2589" -> { ["Linen Cloth"] = true, [2589] = true }.
-- Numbers are item ids; anything else is an item name (matched exactly).
function S.ParseWhitelist(text)
    local set = {}
    if type(text) ~= "string" then return set end
    for entry in text:gmatch("[^,]+") do
        local e = entry:match("^%s*(.-)%s*$")
        if e ~= "" then
            local n = tonumber(e)
            if n then set[n] = true else set[e] = true end
        end
    end
    return set
end

local function warnOnce(key, ...)
    if S._warned[key] then return end
    S._warned[key] = true
    AA.Log:Warn(LOG, ...)
end

-- ---------------------------------------------------------------- reads

local function stripRealm(n)
    if type(n) ~= "string" then return nil end
    return n:match("^([^%-]+)") or n
end

-- The same character under two spellings. A unit name reads "Ami" while the
-- addon-message sender (and the roster key) reads "Ami Tank" on a client that
-- splits a name across UnitName's two returns (measured live 2026-11-05: every
-- master-only message was dropped, so no slave ever took the guide). Equal, or
-- one is the other plus a " Surname". Case-blind. A nil is never the same.
function S._same(a, b)
    if type(a) ~= "string" or type(b) ~= "string" or a == "" or b == "" then return false end
    a, b = a:lower(), b:lower()
    if a == b then return true end
    return a:match("^(%S+)%s") == b or b:match("^(%S+)%s") == a
end

local function unitName(u)
    local ok, n = pcall(UnitName, u)
    if ok then return stripRealm(n) end
end

local function partyUnits()
    local out = {}
    for i = 1, 4 do out[#out + 1] = "party" .. i end
    return out
end

-- The party unit token whose name is `name`; nil when not found (a question).
function S.FindUnit(name)
    for _, u in ipairs(partyUnits()) do
        if unitName(u) == name then return u end
    end
end

-- Is `name` (as typed, maybe "Bob-Realm") already with us? A party unit whose
-- name will not read is a question, not a "no": it counts as possibly them, so
-- nobody already grouped is ever invited again.
function S._inGroup(name)
    if S.linked[name] or S.linked[stripRealm(name)] then return true end
    for _, u in ipairs(partyUnits()) do
        local exists = false
        pcall(function() exists = UnitExists(u) == true end)
        local nm = unitName(u)
        if nm and S._same(nm, stripRealm(name)) then return true end
        if exists and not nm then return true end
    end
    return false
end

-- Index of this slave among the master's slaves. A slave cannot know the
-- master's roster, so the rule is: 1 + the number of OTHER non-master party
-- members whose name sorts before ours. Stable on every client, so two slaves
-- never pick the same index while they see the same party.
function S.PartyIndex(masterName)
    local _, n = S.Predecessors(masterName)
    return 1 + n
end

-- The OTHER non-master party members whose name sorts before ours, as a set,
-- and how many. The same rule as PartyIndex, so it is also the handover order:
-- these go before us (spec section 5).
function S.Predecessors(masterName)
    local set, n = {}, 0
    local me = unitName("player")
    if not me then return set, 0 end
    for _, u in ipairs(partyUnits()) do
        local nm = unitName(u)
        if nm and nm ~= masterName and nm < me and not set[nm] then set[nm] = true; n = n + 1 end
    end
    return set, n
end

local function pos(unit)
    local ok, x, y, z = pcall(AA.Host.ObjectPosition, unit)
    if ok and type(x) == "number" then return x, y, z end
end


-- The map we stand on, for comparing with the master's broadcast. nil = unread.
local function myMapId()
    local C = C_Map
    if not (C and C.GetBestMapForUnit) then return nil end
    local ok, id = pcall(C.GetBestMapForUnit, "player")
    if ok and type(id) == "number" then return id end
end

local function boolOrNil(fn, ...)
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    if v == true or v == 1 then return true end
    if v == false or v == 0 then return false end
    return nil
end

-- Enemy objects as SlaveAssist's mob list. Mob TARGETS are unreadable on
-- classic_beta (client-api.md CBAPI-27) so targetName stays nil and "defend"
-- falls back to nearest-to-the-master in combat. attackable is taken from the
-- unit's `hostile` / `attackable` trait (UnitCanAttack is not available for
-- objects): anything else is not attackable, i.e. never targeted blind.
function S.Mobs()
    local out = {}
    local list = AA.ObjectManager and AA.ObjectManager:List("enemies")
    if type(list) ~= "table" then return out end
    for _, obj in ipairs(list) do
        local x, y, guid, combat, dead, hostile, attackable
        pcall(function()
            x, y = obj.position()
            guid, combat, dead = unwrap(obj.guid), obj.combat, obj.dead
            hostile, attackable = obj.hostile, obj.attackable
        end)
        if type(x) == "number" and guid ~= nil then
            out[#out + 1] = {
                guid = guid, x = x, y = y,
                combat = combat == true, dead = dead == true,
                attackable = (hostile == true or attackable == true),
                obj = obj,
            }
        end
    end
    return out
end

-- The master as SlaveFollow / SlaveAssist want it, or nil when no party unit
-- carries its name.
-- Self-defence pick: the mob already fighting that is nearest us (the one we
-- already target wins, so the choice does not flip). nil when none is visible.
function S._defenceMob(mobs)
    -- Only mobs attacking US: obj.combat is also true for a mob fighting
    -- someone else and outlives a fight. No readable attacker set = no attack.
    local set
    pcall(function() set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet() end)
    if type(set) ~= "table" or next(set) == nil then return nil end
    local px, py = (function() local ok, x, y = pcall(AA.Host.ObjectPosition, "player") if ok and type(x) == "number" then return x, y end end)()
    local tg = S._targetGuid()
    local best, bd
    for _, m in ipairs(mobs or {}) do
        if m.guid ~= nil and set[m.guid] and m.dead ~= true and m.attackable == true and m.obj then
            if tg ~= nil and m.guid == tg then return m end
            local d = (px and type(m.x) == "number") and ((m.x - px) ^ 2 + (m.y - py) ^ 2) or 0
            -- beyond 40 yd it is not attacking us (unknown distance stays eligible)
            if d <= 1600 and (not bd or d < bd) then best, bd = m, d end
        end
    end
    return best
end

function S.ReadMaster(c, mobs)
    local unit = S.FindUnit(c.master)
    if not unit then return nil end
    local x, y, z = pos(unit)
    local facing
    do local ok, f = pcall(AA.Host.ObjectFacing, unit) if ok and type(f) == "number" then facing = f end end
    local m = {
        unit = unit, x = x, y = y, z = z, facing = facing,
        -- true / false / nil: an unreadable state stays a question (each use
        -- compares == true or == false).
        visible = boolOrNil(UnitIsVisible, unit),
        taxi = boolOrNil(UnitOnTaxi, unit),
        combat = boolOrNil(UnitAffectingCombat, unit),
        index = S.PartyIndex(c.master),
    }
    -- Out of sight: walk to where the master SAID he is (link code P).
    if AA.SlaveFollow and AA.SlaveFollow.WithBroadcast then
        m = AA.SlaveFollow.WithBroadcast(m, S._bcast, S._now(), myMapId())
    end
    local ok, tguid = pcall(UnitGUID, unit .. "target")
    if ok then tguid = unwrap(tguid) end
    if ok and tguid ~= nil then
        for _, mob in ipairs(mobs or {}) do
            if mob.guid == tguid then m.target = mob break end
        end
    end
    return m
end

local function partySet(c)
    local set = { [c.master] = true }
    for _, u in ipairs(partyUnits()) do
        local n = unitName(u)
        if n then set[n] = true end
    end
    return set
end

-- Is any party member (the master or another slave) reading in combat? Only a
-- definite true counts: this decides whether to look for a fight at all.
function S.PartyInCombat()
    for _, u in ipairs(partyUnits()) do
        if unitName(u) and boolOrNil(UnitAffectingCombat, u) == true then return true end
    end
    return false
end

-- Bag scan for AA.SlaveTrade._bag. bound / quest are nil when unreadable: the
-- trade module treats nil as "never trade" (a nil is a question).
function S.ScanBags()
    local items = {}
    local CC = C_Container
    if type(CC) ~= "table" then return items end
    for bag = 0, 4 do
        local okn, n = pcall(CC.GetContainerNumSlots, bag)
        if okn and type(n) == "number" then
            for slot = 1, n do
                local oki, info = pcall(CC.GetContainerItemInfo, bag, slot)
                if oki and type(info) == "table" and info.itemID then
                    local bound = info.isBound
                    if type(bound) ~= "boolean" then bound = nil end
                    local quest
                    if type(CC.GetContainerItemQuestInfo) == "function" then
                        local okq, qi = pcall(CC.GetContainerItemQuestInfo, bag, slot)
                        if okq and type(qi) == "table" and type(qi.isQuestItem) == "boolean" then
                            quest = qi.isQuestItem
                        end
                    end
                    local name
                    if type(info.hyperlink) == "string" then name = info.hyperlink:match("%[(.-)%]") end
                    items[#items + 1] = { bag = bag, slot = slot, id = info.itemID,
                                          name = name, bound = bound, quest = quest }
                end
            end
        end
    end
    return items
end

-- ---------------------------------------------------------------- messages

-- Master: Start Slave Trade.
function S:StartTrade()
    local c = S.cfg()
    if c.role ~= "master" then return false end
    local any = false
    for _, rec in pairs(S.linked) do rec.state = "waiting"; rec.at = S._now(); any = true end
    if not any then
        AA.Log:Warn(LOG, "Start Slave Trade: no slave has said hello yet.")
        return false
    end
    if not (AA.SlaveLink and AA.SlaveLink:Send("T")) then
        AA.Log:Warn(LOG, "Start Slave Trade: the link would not send.")
        return false
    end
    S._tradeActive, S._tradeStartedAt, S._acceptAt = true, S._now(), nil
    AA.Log:Info(LOG, "Handover started.")
    return true
end

-- Slave: the handover starts now (our turn has come).
local function beginTrade(c)
    S._turn = nil
    local T = AA.SlaveTrade
    T.whitelist = S.ParseWhitelist(c.whitelist)
    T.keep = T.Copper(c.keep_g, c.keep_s, c.keep_c)
    T:Begin(c.master)
end

-- Slave: is it our turn? Every predecessor has said TD/TF since T, or nothing
-- has moved for TURN_SECS (a predecessor that is not a slave, or went quiet).
function S.TurnDue(turn, now)
    if not turn then return false end
    for name in pairs(turn.before) do
        if not turn.heard[name] then return (now - turn.at) > TURN_SECS end
    end
    return true
end

-- === THE GUIDE (link codes G / GOK / GNO; aa/systems/slave_guide.lua) =====
-- Master: announces its RestedXP guide on a change, on every hello and every
-- GUIDE_SECS. S.guideState[slave] = "ok" | "no" | "legacy" (never answered within
-- GUIDE_REPLY_SECS: an older slave build, no longer expected to). Slave: loads it
-- (never in combat; a busy answer is retried each tick) and says GOK / GNO.
-- Helpers are defined HERE, above S:OnMessage / the ticks that call them.
local GUIDE_SECS, GUIDE_REPLY_SECS = 60, 10

function S._resetGuide()
    S.guideState = {}      -- master: slave name -> "ok" | "no" | "legacy"
    S.guideWhy = {}        -- master: slave name -> the GNO reason
    S._guideAsked = {}     -- master: slave name -> time of the G it has not answered
    S._guideSent = nil     -- master: the packed guide last announced
    S._guideAt = nil       -- master: when
    S._guideOk = false     -- slave: the master's guide is loaded
    S._guideWant = nil     -- slave: { group, name } waiting for a calm moment
end
S._resetGuide()

-- Master: announce the current guide to the linked slaves. true when it went.
function S._sendGuide()
    local SG = AA.SlaveGuide
    if not (SG and AA.SlaveLink and next(S.linked) ~= nil) then return false end
    local okR, group, name = pcall(SG.ReadCurrent)
    if not okR then return false end
    local packed = SG.Pack(group, name)
    if not packed then return false end   -- unreadable: a question, say nothing
    if AA.SlaveLink:Send("G", packed) ~= true then return false end
    local now = S._now()
    S._guideSent, S._guideAt = packed, now
    for n in pairs(S.linked) do
        if S.guideState[n] ~= "legacy" and not S._guideAsked[n] then S._guideAsked[n] = now end
    end
    return true
end

-- Master, every tick: time out silent slaves, then announce on a change / the interval.
function S._tickGuide()
    if next(S.linked) == nil then return end
    local SG = AA.SlaveGuide
    if not SG then return end
    local now = S._now()
    for n, at in pairs(S._guideAsked) do
        if now - at > GUIDE_REPLY_SECS then
            S._guideAsked[n] = nil
            if S.linked[n] then S.guideState[n] = "legacy" end
        end
    end
    local okR, group, name = pcall(SG.ReadCurrent)
    local cur = okR and SG.Pack(group, name) or nil
    if cur and (cur ~= S._guideSent or not S._guideAt or now - S._guideAt >= GUIDE_SECS) then
        S._sendGuide()
    end
end

-- Slave: load the guide the master announced; answer GOK / GNO. Busy: no
-- answer, kept in S._guideWant for TickSlave to retry.
function S._applyGuide(want)
    local SG = AA.SlaveGuide
    if not (SG and want) then return nil end
    local ok, res, why = pcall(SG.Apply, SG, want.group, want.name)
    if not ok then res, why = "fail", res end
    if res == "busy" then S._guideWant = want return res end
    S._guideWant = nil
    if res == "loaded" or res == "same" then
        S._guideOk = true
        AA.SlaveLink:Send("GOK")
    else
        S._guideOk = false
        local reason = tostring(why or "failed"):gsub("[|%c]", " "):sub(1, 60)
        warnOnce("guide:" .. reason, "Could not load the master's guide (%s).", reason)
        AA.SlaveLink:Send("GNO", reason)
    end
    return res
end

-- === QUEST GATES (link codes Q / QD / W; aa/systems/slave_gate.lua) =========
-- Master: S.gate (Gate.new) is opened by S.OpenGate for the linked slaves; QD
-- answers it, W extends one slave's wait, a slave that left S.linked is
-- unlinked from it. Slave: S.gateErrand (Gate.NewErrand) walks to the giver,
-- accepts or hands in, and answers QD once. While it runs it OWNS movement.
-- State lives on S (the file-level locals limit); helpers sit above OnMessage.
local GATE_WORK = 60

function S._gateReset()
    if S.gateErrand and S.gateErrand:Active() then pcall(S.gateErrand.Abort, S.gateErrand) end
    S.gateErrand, S._gateQid = nil, nil
    S.gate = nil
    S._errandOn = false
end

-- The master's gate, made on first use (the module may load after this file).
function S._gateMaster()
    if S.gate then return S.gate end
    local SG = AA.SlaveGate
    if not SG then return nil end
    S.gate = SG.new(function() return S._now() end)
    return S.gate
end

-- The panel's view of the gate: Gate.Status, or nil (no gate / unreadable).
function S.GateState()
    local g = S.gate
    if not g then return nil end
    local ok, st = pcall(g.Status, g)
    if ok then return st end
end

-- Master: open a gate for every linked slave and tell them. false (and nothing
-- sent, Open never called) with no linked slave or a refused send.
function S.OpenGate(kind, qid, giver)
    local SG, g = AA.SlaveGate, S._gateMaster()
    if not (SG and g and AA.SlaveLink and next(S.linked) ~= nil) then return false end
    local packed = SG.PackQ(kind, qid, giver)
    if not packed then return false end
    -- a legacy slave (never answered the guide) would never answer Q: not waited on
    local names = {}
    for n in pairs(S.linked) do
        if not (S.guideState and S.guideState[n] == "legacy") then names[#names + 1] = n end
    end
    if #names == 0 then return false end
    table.sort(names)
    local ok = pcall(g.Open, g, kind, tonumber(qid), giver, names)
    if not ok then warnOnce("gate:open", "Quest gate could not open.") return false end
    if AA.SlaveLink:Send("Q", packed) ~= true then g:Close("unsent") return false end
    return g.isOpen == true
end

-- Master, every tick: a slave no longer in S.linked leaves the gate.
local LINK_SILENT_SECS = 90
function S._pruneLinked()
    local now = S._now()
    local gone = {}
    for n, rec in pairs(S.linked) do
        if type(rec) == "table" and type(rec.at) == "number" and now - rec.at > LINK_SILENT_SECS then
            gone[#gone + 1] = n
        end
    end
    for _, n in ipairs(gone) do
        S.linked[n] = nil
        if S.guideState then S.guideState[n] = nil end
        if S.guideWhy then S.guideWhy[n] = nil end
        if S._guideAsked then S._guideAsked[n] = nil end
        local SS = AA.SlaveStatus
        if SS and SS.members then SS.members[n] = nil end
        if S.gate then pcall(S.gate.Unlink, S.gate, n) end
    end
end

function S._tickGate()
    pcall(S._pruneLinked)
    local g = S.gate
    if not (g and g.isOpen) then return end
    local gone = {}
    for _, n in ipairs(g.names or {}) do
        if not S.linked[n] then gone[#gone + 1] = n end
    end
    for _, n in ipairs(gone) do pcall(g.Unlink, g, n) end
    -- The gate's clock also runs here: with the master's engine not polling
    -- GateHold (stopped, off the route) the panel would show it for ever.
    pcall(g.Holding, g, false)
end

-- "Waiting for slaves: 1 of 2 (hand in 1234)" -- the panel line, and (lower
-- case) the quest engine's hold reason. nil unless a gate is open.
function S.GateLine(st, lower)
    if type(st) ~= "table" or st.open ~= true then return nil end
    local what = (st.kind == "turnin") and "hand in" or "accept"
    local txt = ("Waiting for slaves: %d of %d (%s %s)"):format(
        tonumber(st.done) or 0, tonumber(st.total) or 0, what, tostring(st.qid))
    if lower then txt = txt:sub(1, 1):lower() .. txt:sub(2) end
    return txt
end

-- QuestEngine.ExternalHold: a slave with a master, the plugin running and its
-- hello sent (the link is up) follows instead of questing. Anything else: the
-- quest engine runs as before.
local MASTER_SILENT_SECS, GATE_NEAR_YD = 120, 25
function S._hookExternalHold()
    local c = S.cfg()
    if not (c.role == "slave" and c.master ~= "" and S._running == true) then return false end
    -- Held only while the master is heard from (any link message, P every 2 s):
    -- a vanished master must not freeze the quest engine for good. Never heard
    -- = no link yet = quest solo.
    local at = S._masterHeard
    return type(at) == "number" and (S._now() - at) <= MASTER_SILENT_SECS
end

-- QuestEngine.GateOpen: the master reached an accept / turn-in step. Master
-- role only, a named giver only (an item-started quest has none), at least one
-- live slave; once per open gate.
function S._hookGateOpen(act)
    local ok, res = pcall(function()
        -- true = handled (the engine stops asking), false = ask again next tick.
        if S._running ~= true or S.cfg().role ~= "master" then return true end
        if type(act) ~= "table" then return true end
        local kind, qid, giver = act.action, tonumber(act.questId), act.giver
        if kind ~= "accept" and kind ~= "turnin" then return true end
        if not qid or type(giver) ~= "string" or giver == "" then return true end
        local SG = AA.SlaveGate
        if not (SG and SG.PackQ(kind, qid, giver)) then return true end
        local g = S.gate
        if g and g.isOpen and g.qid == qid and g.kind == kind then return true end
        local live = false
        for n in pairs(S.linked) do
            if not (S.guideState and S.guideState[n] == "legacy") then live = true break end
        end
        if not live then return true end
        -- Only when NEAR the giver: a slave that cannot see the giver (~100 yd)
        -- answers na. The step's own position (accept wx/wy, turn-in gx/gy);
        -- none known = open now. Own position unreadable = ask again.
        local ax, ay = act.wx, act.wy
        if kind == "turnin" and act.gx and act.gy then ax, ay = act.gx, act.gy end
        if type(ax) == "number" and type(ay) == "number" then
            local okp, px, py = pcall(AA.Host.ObjectPosition, "player")
            if not (okp and type(px) == "number" and type(py) == "number") then return false end
            if (px - ax) ^ 2 + (py - ay) ^ 2 > GATE_NEAR_YD * GATE_NEAR_YD then return false end
        end
        return S.OpenGate(kind, qid, giver) == true   -- a refused send retries
    end)
    if not ok then warnOnce("gate:hookopen", "Quest gate hook error: %s", tostring(res)) return true end
    return res == true
end

-- QuestEngine.GateHold: true (with a reason) while the gate waits for slaves
-- AFTER the master's own part is seen. An unreadable own part is not done.
function S._hookGateHold()
    local ok, hold, why = pcall(function()
        if S._running ~= true or S.cfg().role ~= "master" then return false end
        local g = S.gate
        if not (g and g.isOpen) then return false end
        local QI = AA.QuestInteraction
        local function yes(name, qid)
            if not (QI and QI[name]) then return false end
            local okc, v = pcall(QI[name], QI, qid)
            return okc and v == true
        end
        local qid, selfDone = g.qid, false
        if g.kind == "accept" then selfDone = yes("InLog", qid) or yes("Completed", qid)
        elseif g.kind == "turnin" then selfDone = yes("Completed", qid) end
        if g:Holding(selfDone) ~= true then return false end
        return true, S.GateLine(g:Status(), true)
    end)
    if not ok then warnOnce("gate:hookhold", "Quest gate hold error: %s", tostring(hold)) return false end
    return hold == true, why
end

-- Install (or, on Stop, clear back to nil) the three quest-engine hooks.
function S._setHooks(on)
    local QE = AA.QuestEngine
    if type(QE) ~= "table" then return end
    QE.ExternalHold = on and S._hookExternalHold or nil
    QE.GateOpen = on and S._hookGateOpen or nil
    QE.GateHold = on and S._hookGateHold or nil
end

-- Slave: say how long we need (the master's gate waits that much longer).
local function sayWait(secs)
    local SG = AA.SlaveGate
    local packed = SG and SG.PackW(secs)
    if packed and AA.SlaveLink then pcall(AA.SlaveLink.Send, AA.SlaveLink, "W", packed) end
end
S._sayWait = sayWait

-- The slave errand's seams. Every game read is in a pcall and an unreadable
-- value is nil (a question), never false: AA.QuestInteraction's InLog /
-- Completed / ReadyForTurnIn turn an error into false, so they are not used.
function S._gateEnv()
    local function bool(fn, ...)
        local ok, v = pcall(fn, ...)
        if ok and type(v) == "boolean" then return v end
    end
    local lastDist
    return {
        now = function() return S._now() end,
        completed = function(qid)
            return bool(function() return C_QuestLog.IsQuestFlaggedCompleted(qid) end)
        end,
        inLog = function(qid)
            local ok, idx = pcall(function() return C_QuestLog.GetLogIndexForQuestID(qid) end)
            if not ok then return nil end
            if idx == nil or idx == 0 then return false end
            if type(idx) == "number" then return true end
        end,
        ready = function(qid)
            return bool(function() return C_QuestLog.ReadyForTurnIn(qid) end)
        end,
        findUnit = function(name)
            local QE = AA.QuestEngine
            if not (QE and QE._nearestUnit) then return nil end
            local unit, d = QE._nearestUnit(name, nil, false, false)
            lastDist = unit and d or nil
            return unit
        end,
        dist = function() return lastDist end,   -- findUnit runs first each tick
        walk = function(unit)
            local x, y, z = unit.position()
            if x then S.MoveThrottled(x, y, z or 0, "slave") end
        end,
        stop = function() S._stopMove() end,
        interact = function(unit)
            local QI = AA.QuestInteraction
            if not (QI and QI.SoftInteract) then return nil end
            return QI:SoftInteract(unit)
        end,
        advance = function(qid)
            local QI = AA.QuestInteraction
            if not (QI and QI.AdvanceDialog) then return nil end
            return QI:AdvanceDialog(qid)
        end,
        dead = function() return boolOrNil(UnitIsDeadOrGhost, "player") end,
        inCombat = function() return boolOrNil(UnitAffectingCombat, "player") end,
    }
end

-- Slave: the master's Q. Only the master's, a garbled one is dropped, a repeat
-- for the running qid changes nothing. Says W first, QD at once if it settles.
function S._gateQ(arg)
    local SG = AA.SlaveGate
    if not SG then return end
    local q = SG.UnpackQ(arg)
    if not q then return end
    local kind, qid, giver = q.kind, q.qid, q.giver
    local e = S.gateErrand
    if e and e:Active() and S._gateQid == qid then return end
    if not e then e = SG.NewErrand(S._gateEnv()); S.gateErrand = e end
    S._gateQid = qid
    S._sayWait(GATE_WORK)
    local res = e:Begin(kind, qid, giver)
    if res then S._gateAnswer(qid, res) end
end

function S._gateAnswer(qid, state)
    local SG = AA.SlaveGate
    local packed = SG and SG.PackQD(qid, state)
    if packed and AA.SlaveLink then AA.SlaveLink:Send("QD", packed) end
end

-- Slave, every tick: run the errand. true while it owns this tick.
function S._tickGateErrand()
    local e = S.gateErrand
    if not (e and e:Active()) then return false end
    local res = e:Tick()
    if res then S._gateAnswer(S._gateQid, res) end
    return true
end

-- ---------------------------------------------------------------- roles
-- STORED and SENT, never acted on yet (a later phase). Exactly these three
-- strings are roles; anything else (unknown, wrong case, over-long, garbled)
-- is rejected, never guessed. The fixed set is also the length cap.
local ROLES = { TANK = true, DPS = true, HEAL = true }
local NAME_MAX = 24

function S.ValidRole(r)
    return type(r) == "string" and #r <= 8 and ROLES[r] == true
end

local function cleanName(n)
    n = stripRealm(n)
    if not n or n == "" or #n > NAME_MAX or n:find("[|%c,]") then return nil end
    return n
end

-- Master: the role set for a slave; DPS when none was set.
function S.RoleOf(name)
    local t = AA.Config and AA.Config.Get and AA.Config:Get("slave.role_of", nil)
    name = cleanName(name)
    if type(t) == "table" and name and S.ValidRole(t[name]) then return t[name] end
    return "DPS"
end

-- Master: set a linked slave's role and tell the party. true when it went.
function S.SetRole(name, role)
    name = cleanName(name)
    if not name or not S.ValidRole(role) then return false end
    if not S.linked[name] then return false end
    if not (AA.SlaveLink and AA.SlaveLink:Send("R", name .. "|" .. role) == true) then return false end
    local t = AA.Config and AA.Config.Get and AA.Config:Get("slave.role_of", nil)
    local nt = {}
    if type(t) == "table" then for k, v in pairs(t) do nt[k] = v end end
    nt[name] = role
    if AA.Config and AA.Config.Set then AA.Config:Set("slave.role_of", nt) end
    return true
end

function S:OnMessage(code, arg, sender)
    local c = S.cfg()
    sender = stripRealm(sender)
    if not sender then return end
    if c.role == "master" then
        -- any message from a linked slave proves it is still there
        local rec0 = S.linked[sender]
        if rec0 then rec0.at = S._now() end
        if code == "H" then
            local rec = S.linked[sender]
            if rec then rec.at = S._now() else S.linked[sender] = { state = "linked", at = S._now() } end
            pcall(S._sendGuide)   -- a hello gets the guide (a slave that just grouped has none)
        elseif code == "GOK" or code == "GNO" then
            if S.linked[sender] then
                S.guideState[sender] = (code == "GOK") and "ok" or "no"
                S.guideWhy[sender] = (code == "GNO") and arg or nil
                S._guideAsked[sender] = nil
            end
        elseif code == "S" then
            -- A slave's status report. Only from a linked slave.
            if S.linked[sender] and AA.SlaveStatus then
                pcall(AA.SlaveStatus.Receive, AA.SlaveStatus, sender, arg)
            end
        elseif code == "I" then
            -- A slave's bag + money report (chunked). Only from a linked slave.
            if S.linked[sender] and AA.SlaveInventory then
                pcall(AA.SlaveInventory.Receive, AA.SlaveInventory, sender, arg)
            end
        elseif code == "QD" or code == "W" then
            -- A slave's gate answer / "I need longer". Only from a linked slave.
            local SG, g = AA.SlaveGate, S.gate
            if S.linked[sender] and SG and g then
                local ok, err = pcall(function()
                    if code == "QD" then
                        local a = SG.UnpackQD(arg)
                        if a then g:Answer(sender, a.qid, a.state) end
                    else
                        local secs = SG.UnpackW(arg)
                        if secs then g:Extend(sender, secs) end
                    end
                end)
                if not ok then warnOnce("gate:" .. code, "Quest gate %s error: %s", code, tostring(err)) end
            end
        elseif code == "TD" or code == "TF" then
            local rec = S.linked[sender]
            if rec then
                rec.state = (code == "TD") and "done" or "failed"
                rec.reason = (code == "TF") and arg or nil
                rec.at = S._now()
            end
        end
    else
        if c.master ~= "" and S._same(sender, c.master) then S._masterHeard = S._now() end
        -- The master's position, for a slave that cannot see him (spec 2026-11-05).
        if code == "P" and c.master ~= "" and S._same(sender, c.master) and AA.SlaveFollow then
            local b = AA.SlaveFollow.UnpackPos(arg)
            if b then b.at = S._now(); S._bcast = b end
        end
        if code == "R" and c.master ~= "" and S._same(sender, c.master) and type(arg) == "string" then
            local who, role = arg:match("^([^|]+)|([^|]+)$")
            if who and S.ValidRole(role) and S._same(who, unitName("player")) then
                if AA.Config and AA.Config.Set then AA.Config:Set("slave.role_of", role) end
            end
        end
        if code == "K" and c.master ~= "" and S._same(sender, c.master) then
            S._dieUntil = S._now() + S.DIE_HOLD_SECS
        end
        if code == "Q" and c.master ~= "" and S._same(sender, c.master) then
            local ok, err = pcall(S._gateQ, arg)
            if not ok then warnOnce("gate:Q", "Quest gate Q error: %s", tostring(err)) end
        end
        if code == "G" and c.master ~= "" and S._same(sender, c.master) and AA.SlaveGuide then
            local want = AA.SlaveGuide.Unpack(arg)
            if want then S._applyGuide(want) end
        end
        -- A slave obeys its master only.
        -- A repeated T during a handover (or while waiting our turn) must not restart it.
        if code == "T" and c.master ~= "" and S._same(sender, c.master)
            and not AA.SlaveTrade:Active() and not S._turn then
            -- ONE TRADE AT A TIME, IN PARTY ORDER (spec section 5): the master
            -- holds one trade window. We go once every party member before us
            -- has said TD/TF (slaves hear each other: the link passes every
            -- keyed party sender), or after TURN_SECS without progress.
            local before, n = S.Predecessors(c.master)
            if n == 0 then
                beginTrade(c)
            else
                S._turn = { at = S._now(), before = before, heard = {} }
            end
        elseif (code == "TD" or code == "TF") and S._turn and S._turn.before[sender] then
            S._turn.heard[sender] = true
            S._turn.at = S._now()
        end
    end
end

-- A slave takes a party invite from its master and declines everyone else.
-- Returns "accept" | "decline" | nil (not running as a slave: not ours to answer).
function S.OnInvite(inviter)
    if not S._running then return nil end
    local c = S.cfg()
    if c.role ~= "slave" then return nil end
    if S._same(stripRealm(inviter), c.master) and c.master ~= "" then
        call(AA.Host.AcceptGroup)
        pcall(StaticPopup_Hide, "PARTY_INVITE")
        -- Grouped now: the hello goes out on the next tick, not a minute later.
        S._lastHello = 0
        return "accept"
    end
    call(AA.Host.DeclineGroup)
    pcall(StaticPopup_Hide, "PARTY_INVITE")
    return "decline"
end

-- ---------------------------------------------------------------- the tick

local function buffPeople(c)
    local people = {}
    local units = { S.FindUnit(c.master) }
    for _, u in ipairs(partyUnits()) do
        if u ~= units[1] and unitName(u) then units[#units + 1] = u end
    end
    units[#units + 1] = "player"   -- last: master, the others, then ourselves
    for _, u in ipairs(units) do
        local nm = unitName(u)
        local last = nm and S._buffAt[nm]
        local backoff = last and (S._now() - last < BUFF_BACKOFF_SECS)
        local lvl
        do local ok, l = pcall(UnitLevel, u) if ok and type(l) == "number" then lvl = l end end
        local auras
        -- Out of sight a party member's auras are not a reliable read: leave
        -- them nil so SlaveBuffs skips the person.
        if boolOrNil(UnitIsVisible, u) == true then auras = S._auras(u) end
        -- A person in back-off stays in the list with unreadable auras, so
        -- SlaveBuffs skips them (nil = "do not know", never "missing").
        if backoff then auras = nil end
        people[#people + 1] = { unit = u, level = lvl, auras = auras }
    end
    return people
end

local function manaPct()
    local ok, cur = pcall(UnitPower, "player", 0)
    local ok2, max = pcall(UnitPowerMax, "player", 0)
    if not (ok and ok2) then return nil end
    -- A Secret power is laundered first (it passes type() and throws on math).
    if AA.UnwrapNum then cur, max = AA.UnwrapNum(cur), AA.UnwrapNum(max) end
    -- type() says "number" for a SECRET number too, and dividing one throws (a
    -- Slave Tick error on Team, 2026-11-05): the arithmetic is inside the pcall,
    -- so an unreadable power is "unknown", never a thrown tick.
    local pct
    pcall(function()
        if type(cur) == "number" and type(max) == "number" and max > 0 then pct = cur / max * 100 end
    end)
    if type(pct) == "number" then return pct end
end


local function knows(id)
    if IsSpellKnown and IsSpellKnown(id) then return true end
    if IsPlayerSpell and IsPlayerSpell(id) then return true end
    return false
end

-- Exploration's context for a nodes-only detour -- every field the nodesOnly
-- path reads (Tick, Blocked, _nodeStart, _nodeRun, _finish): nodesOnly,
-- radius, sick, deathSkip, taxi, dialog, resting, busy, and the two movers nav
-- and stop. Built ONCE, as QuestEngine:_exploreTick builds its own, so nav and
-- stop are the same functions every tick; nav goes through the throttled mover.
-- resting is "HP under half or unreadable": a nil is a question, so an
-- unreadable health holds the detour. sick likewise: only a completed read
-- that says "not sick" lets a detour start (QuestEngine._resSickRead).
local function gatherCtx()
    local ctx = S._gctx
    if not ctx then
        ctx = {
            nodesOnly = true, radius = 100, busy = false, deathSkip = false,
            nav = function(x, y, z) S.MoveThrottled(x, y, z or 0, "slave") end,
            stop = function() S._stopMove() end,
        }
        S._gctx = ctx
    end
    local sick
    local QE = AA.QuestEngine
    if QE and type(QE._resSickRead) == "function" then
        local ok, r = pcall(QE._resSickRead)
        if ok then sick = r end
    end
    ctx.sick = sick ~= false
    if ctx.sick and sick == nil then
        warnOnce("gather:sick", "Slave Gathering held: Resurrection Sickness could not be read.")
    end
    local resting = true
    local ok, hp = pcall(UnitHealth, "player")
    local ok2, hm = pcall(UnitHealthMax, "player")
    if ok and ok2 and type(hp) == "number" and type(hm) == "number" and hm > 0 then
        resting = (hp / hm) < 0.5
    end
    local dialog = false
    for _, fr in ipairs({ "GossipFrame", "QuestFrame", "MerchantFrame", "TradeFrame" }) do
        local f = AA.Host[fr]
        if f and f.IsShown and f:IsShown() then dialog = true end
    end
    ctx.resting = resting
    ctx.taxi = boolOrNil(UnitOnTaxi, "player") == true   -- as QuestEngine:_exploreTick reads it
    ctx.dialog = dialog
    return ctx
end
S._gatherCtx = gatherCtx

function S._busyCasting()
    local A = AA.Actions
    if not A then return false end
    local casting, gcd = false, false
    if A.IsCasting then local ok, v = pcall(A.IsCasting, A) casting = ok and v == true end
    if A.IsOnGCD then local ok, v = pcall(A.IsOnGCD, A) gcd = ok and v == true end
    return casting or gcd
end

local function questingRunning()
    local QE = AA.QuestEngine
    return QE and QE.Running and QE:Running() == true
end

-- === THE STATUS REPORT (link code S; aa/systems/slave_status.lua) ==========
-- Defined here, above TickSlave. Every game read is inside a pcall (the report
-- module wraps each in one): an unreadable value is nil in the report.
local STATUS_CODES = { follow = "F", buff = "F", gather = "F", combat = "C", trade = "T", errand = "E", gate = "G" }
function S.StatusCode(label) return STATUS_CODES[label] or "W" end

local function bagTotals(field)
    local CC = C_Container
    local total = 0
    for bag = 0, 4 do
        if field == "size" then total = total + CC.GetContainerNumSlots(bag)
        else total = total + (CC.GetContainerNumFreeSlots(bag)) end
    end
    return total
end

function S._statusEnv(label)
    local role = AA.Config and AA.Config.Get and AA.Config:Get("slave.role_of", "DPS") or "DPS"
    return {
        state = S.StatusCode(label), role = role, guide = S._guideOk == true,
        unitClass = function() return (select(2, UnitClass("player"))) end,
        level = function() return UnitLevel("player") end,
        healthPct = function()
            local uw = AA.UnwrapNum or function(v) return type(v) == "number" and v or nil end
            local cur, max = uw(UnitHealth("player")), uw(UnitHealthMax("player"))
            if type(cur) == "number" and type(max) == "number" and max > 0 then return cur / max * 100 end
        end,
        manaPct = manaPct,
        dead = function() return UnitIsDeadOrGhost("player") end,
        bagFree = function() return bagTotals("free") end,
        bagSize = function() return bagTotals("size") end,
    }
end

-- Slave, every tick: the module throttles (4 s, or sooner on a change).
function S._report(label)
    local SS = AA.SlaveStatus
    if not SS then return end
    local ok, err = pcall(function() SS:Tick(S._now(), S._statusEnv(label)) end)
    if not ok then warnOnce("status:" .. tostring(err), "Status report error: %s", tostring(err)) end
end

-- === DYING WITH THE MASTER (owner, 2026-11-06) ==========================
-- A guide step "die and respawn at the Spirit Healer" has the master walk into
-- a mob and let it win (quest_engine _doDeathSkip). The slaves' assist killed
-- that mob for it. While the master is on such a step it says K every
-- DIE_SEND_SECS; a slave that has heard K within DIE_HOLD_SECS holds its
-- rotation off (AA.combatHold), walks to the mob the master is dying to, starts
-- ONE swing so the mob has a reason to hit it, stops swinging once something is
-- hitting it, and asks Recovery for the Spirit Healer when it dies. Bounded by
-- the master: its death skip gives up after 120 s and then K stops.
local DIE_HOLD_SECS = 6
S.DIE_HOLD_SECS = DIE_HOLD_SECS
local DIE_SEND_SECS = 2
local DIE_REOPEN_SECS = 8

function S._dying() return S._dieUntil ~= nil and S._now() < S._dieUntil end

-- Master, every tick: say K while the death skip is on and a slave is linked.
function S._tickDieMaster()
    if AA.combatHold ~= "deathskip" or next(S.linked) == nil or not AA.SlaveLink then return end
    local now = S._now()
    if S._dieSent and now - S._dieSent < DIE_SEND_SECS then return end
    if AA.SlaveLink:Send("K", "1") == true then S._dieSent = now end
end

-- Slave, every tick. Returns a label when it owns the tick, else nil.
function S._tickDie(c)
    if not S._dying() then
        if AA.combatHold == "deathslave" then AA.combatHold = nil end
        S._dieDied, S._dieAsked = nil, nil
        return nil
    end
    local dead = boolOrNil(UnitIsDeadOrGhost, "player")
    if dead == true then
        S._dieDied = true
        if not S._dieAsked then
            S._dieAsked = true
            AA.Log:Info(LOG, "The master is dying on purpose: dying with it.")
            pcall(function()
                if AA.Recovery and AA.Recovery.RequestSpiritHealer then AA.Recovery:RequestSpiritHealer() end
            end)
        end
        return "dead"
    end
    -- Back on its feet after the death: the master's skip is over for us.
    if S._dieDied then S._dieUntil, S._dieDied, S._dieAsked = nil, nil, nil return nil end
    if AA.combatHold == nil then AA.combatHold = "deathslave" end

    local mobs = S.Mobs()
    local now = S._now()
    -- Something is hitting us: stand still and let it.
    if S._defenceMob(mobs) then
        S._stopMove()
        if not S._dieStopAt or now - S._dieStopAt >= 2 then
            S._dieStopAt = now
            pcall(function()
                local H = AA.Host
                if H and type(H.Unlock) == "function" and type(H.StopAttack) == "function" then
                    H.Unlock(H.StopAttack)
                end
            end)
        end
        return "dying"
    end
    -- Else walk to the mob the master is dying to: the live mob nearest him,
    -- one already fighting first.
    local mx, my
    do
        local unit = S.FindUnit(c.master)
        if unit then mx, my = pos(unit) end
        if not mx then mx, my = pos("player") end
    end
    local best, bd
    for _, m in ipairs(mobs) do
        if m.dead ~= true and m.attackable == true and m.obj and mx then
            local d = (m.x - mx) ^ 2 + (m.y - my) ^ 2
            if m.combat then d = d - 1e6 end
            if not bd or d < bd then best, bd = m, d end
        end
    end
    if not best then return "dying" end
    local px, py, pz = pos("player")
    local dist = px and math.sqrt((best.x - px) ^ 2 + (best.y - py) ^ 2) or nil
    if dist and dist <= 3.5 then
        S._stopMove()
        if not S._dieOpenAt or now - S._dieOpenAt >= DIE_REOPEN_SECS then
            S._dieOpenAt = now
            S._target(best.obj)
            S._openAttack()
        end
    else
        local bz = select(2, pcall(function() local _, _, z = best.obj.position() return z end))
        S.MoveThrottled(best.x, best.y, type(bz) == "number" and bz or (pz or 0), "combat")
    end
    return "dying"
end

local function tickSlaveCore(self, c)
    local now = S._now()
    -- _lastHello 0 = "never said": S:Start when the first H was refused, and
    -- OnInvite on grouping, so the hello goes the first tick it can.
    if S._lastHello <= 0 or now - S._lastHello >= HELLO_SECS then
        -- Advance only when the message really went: a refused send (not in a
        -- party yet) is retried next tick, not a minute later.
        if AA.SlaveLink:Send("H") == true then S._lastHello = now end
    end
    if S._guideWant then pcall(S._applyGuide, S._guideWant) end
    if AA.SlaveInventory then pcall(AA.SlaveInventory.Tick, AA.SlaveInventory) end
    do
        local okD, lbl = pcall(S._tickDie, c)
        if not okD then
            warnOnce("die:tick", "Death-skip follow error: %s", tostring(lbl))
        elseif lbl then
            S._lastFollow = nil
            return lbl
        end
    end
    local T = AA.SlaveTrade
    if S._turn and not T:Active() and S.TurnDue(S._turn, now) then beginTrade(c) end
    if T:Active() then T:Tick() S._lastFollow = nil return "trade" end

    -- The quest engine is RUNNING and NOT held (the master not heard yet, or silent
    -- for 120 s): it owns movement, so no follow / gate / chore move is issued.
    -- Defence in combat and buffs below still run.
    local engineOwns = false
    do
        local okH, held = pcall(S._hookExternalHold)
        engineOwns = questingRunning() == true and not (okH and held == true)
    end

    -- A QUEST GATE errand (aa/systems/slave_gate.lua): the master asked us to accept or
    -- hand in a quest. It OWNS movement while it runs, so nothing below follows or
    -- assists. In combat it yields to the fight (the errand pauses itself).
    do
        local okG, ownsG = true, false
        if not engineOwns then okG, ownsG = pcall(S._tickGateErrand) end
        if not okG then
            warnOnce("gate:tick", "Quest gate tick error: %s", tostring(ownsG))
            pcall(S._gateReset)
        elseif ownsG and boolOrNil(UnitAffectingCombat, "player") ~= true then
            S._lastFollow = nil
            return "gate"
        end
    end

    -- A CHORE (aa/systems/slave_errand.lua): full bags -> go and sell, then come
    -- back. The errand OWNS movement while it runs, so nothing below follows. Out of
    -- combat only; the module ends it the moment a fight starts.
    if AA.SlaveErrand and not engineOwns then
        local okE, errand = pcall(AA.SlaveErrand.Tick, AA.SlaveErrand, {
            inCombat = boolOrNil(UnitAffectingCombat, "player"),
            partyCombat = S.PartyInCombat() == true,
        })
        if okE and errand then
            -- a vendor / repair trip starts: tell the master's gate we are busy a while
            if not S._errandOn then S._errandOn = true; S._sayWait(GATE_WORK) end
            S._lastFollow = nil
            return "errand"
        end
        S._errandOn = false
    end

    local mobs = S.Mobs()
    local master = S.ReadMaster(c, mobs)
    local inCombat = boolOrNil(UnitAffectingCombat, "player")
    if not master then
        S._lastFollow = nil
        -- Self-defence needs no master: an attacked slave fights back.
        if inCombat == true then
            local dm = S._defenceMob(mobs)
            if dm and dm.obj then S._engage(dm) end
            if AA.SlaveFollow and AA.SlaveFollow.Reset then AA.SlaveFollow:Reset() end
            return "combat"
        end
        return nil
    end

    if inCombat ~= false then S._lastFollow = nil end
    -- THE MASTER'S FIGHT IS OURS (spec section 3, criterion 2): the fight is
    -- decided BEFORE our own combat gate, so a slave the mob has not touched
    -- joins as soon as the master (or another party member) is fighting.
    -- Only then: a calm party never picks a fight with a stranger's mob.
    local mob
    if c.assist and (inCombat == true or master.combat == true or S.PartyInCombat()) then
        mob = AA.SlaveAssist.Choose(master, mobs, partySet(c))
    end
    -- A SLAVE ALWAYS DEFENDS ITSELF: Assist gates helping the master, not
    -- fighting back (the quest engine's own defence is held off while we follow).
    if not mob and inCombat == true then mob = S._defenceMob(mobs) end
    if inCombat == true or mob then
        if mob and mob.obj then S._engage(mob) end
        S._lastFollow = nil
        -- The follow leg asked before the fight is stale: ask afresh after it.
        if AA.SlaveFollow and AA.SlaveFollow.Reset then AA.SlaveFollow:Reset() end
        return "combat"
    end

    -- Buffs only once the slave has arrived at its spot (a cast would stall the
    -- walk otherwise) and is not mid-cast or on the GCD.
    if c.buffs and inCombat == false and S._lastFollow == "here" and not S._busyCasting() then
        local _, class = UnitClass("player")
        local pick = AA.SlaveBuffs.Pick(class, knows, buffPeople(c), false, manaPct())
        if pick then
            local nm = unitName(pick.unit)
            if nm then S._buffAt[nm] = now end
            S._castOn(pick.spellId, pick.name, pick.unit)
            return "buff"
        end
    end

    -- inCombat == false exactly: unreadable combat is a question, not a "no".
    -- The master's too (spec section 7: "neither the master nor the slave").
    if c.gather and inCombat == false and master.combat == false and not questingRunning() and AA.Exploration then
        local ok, label = pcall(function() return AA.Exploration:Tick(gatherCtx()) end)
        if not ok then
            warnOnce("gather:" .. tostring(label), "Gather tick error: %s", tostring(label))
        elseif label then
            S._lastFollow = nil
            return "gather"
        end
    end

    if engineOwns then S._lastFollow = nil return nil end
    S._lastFollow = AA.SlaveFollow:Tick(master)
    return "follow"
end

function S:TickSlave(c)
    local label = tickSlaveCore(self, c)
    S._report(label)
    return label
end

-- Addon messages only travel inside a party, so a slave cannot say H until it is
-- grouped: the master invites the names in its Slaves list (2026-10-15 ruling).
function S:InviteListed(c)
    local now = S._now()
    for name in tostring(c.slaves or ""):gmatch("[^,]+") do
        name = name:match("^%s*(.-)%s*$")
        -- A party unit's name never carries a realm: look up "Bob" for
        -- "Bob-Realm", but invite with the full name as typed.
        if name ~= "" and not S._inGroup(name) then
            local last = S._inviteAt[name]
            if not last or now - last >= INVITE_SECS then
                S._inviteAt[name] = now
                S._invite(name)
            end
        end
    end
end

-- The master says where he is while any slave is linked. One small encoded
-- message every POS_SECS; a refused send (not grouped) is retried next tick.
local POS_SECS = 2
function S:BroadcastPos()
    if not (AA.SlaveLink and AA.SlaveFollow and next(S.linked) ~= nil) then return end
    local now = S._now()
    if S._lastPos and now - S._lastPos < POS_SECS then return end
    local x, y, z = pos("player")
    if not x then return end
    local taxi = boolOrNil(UnitOnTaxi, "player") == true
    local packed = AA.SlaveFollow.PackPos(x, y, z, myMapId(), taxi)
    if packed and AA.SlaveLink:Send("P", packed) == true then S._lastPos = now end
end

function S:TickMaster(c)
    S:InviteListed(c)
    S:BroadcastPos()
    pcall(S._tickDieMaster)
    S._tickGuide()
    local okT, errT = pcall(S._tickGate)
    if not okT then warnOnce("gate:mtick", "Quest gate tick error: %s", tostring(errT)) end
    if not S._tradeActive then return nil end
    local now = S._now()
    local pending = false
    for _, rec in pairs(S.linked) do
        if rec.state == "waiting" then pending = true end
    end
    if not pending or now - S._tradeStartedAt > TRADE_TIMEOUT then
        S._tradeActive, S._acceptAt = false, nil
        AA.Log:Info(LOG, "Handover finished.")
        return nil
    end
    local open = TradeFrame and TradeFrame.IsShown and TradeFrame:IsShown()
    if not open then return nil end
    local ok, txt = pcall(function() return TradeFrameRecipientNameText:GetText() end)
    local partner = ok and stripRealm(unwrap(txt)) or nil
    if not partner then return nil end
    local set = {}
    for n in pairs(S.linked) do set[n] = true end
    if not AA.SlaveTrade:MasterAccept(partner, set, true) then return nil end
    -- ACCEPT ONLY ONCE THE SLAVE HAS. Any change to either side of a trade
    -- clears both accepts (the client's anti-swap rule), so accepting the empty
    -- window was wiped by the slave's first item and never repeated. The slave
    -- accepts last-thing, after its goods are in: its accept means the contents
    -- are final. Ours is re-given whenever it reads cleared while theirs stands.
    local mine, theirs = S._acceptState()
    if theirs ~= true or mine == true then return "wait" end
    if S._acceptAt and now - S._acceptAt < ACCEPT_EVERY then return "wait" end
    S._acceptAt = now
    AA.SlaveTrade._accept()
    return "accept"
end

function S:Tick()
    if not S._running then return end
    local c = S.cfg()
    if c.key == "" and c.role == "master" then return end
    -- A key changed while running takes effect now: the link keeps the key it
    -- was started with. A slave's key cleared stops the link (a player master:
    -- see the header); one typed in starts it.
    if AA.SlaveLink then
        local cur = AA.SlaveLink._key
        if c.key == "" then
            if cur ~= nil then AA.SlaveLink:Stop() end
            S._linkless = true
        elseif (cur ~= nil and cur ~= c.key) or (cur == nil and S._linkless) then
            S._linkless = false
            AA.SlaveLink:Start(c.key, function(...) S:OnMessage(...) end)
        end
    end
    local ok, err = pcall(function()
        if c.role == "master" then S:TickMaster(c) else S:TickSlave(c) end
    end)
    if not ok then warnOnce("tick:" .. tostring(err), "Tick error: %s", tostring(err)) end
end

-- ---------------------------------------------------------------- panel

local Panel = { frame = nil, rows = {} }

-- What the On/Off gate says right now, for the line under the checkbox.
function S.RunState()
    if S._running then return "Running as " .. S.cfg().role end
    if S.cfg().enabled ~= true then return "Off" end
    if AA.running ~= true then return "On -- waiting for START" end
    return "On -- not running: " .. tostring(S._refused or "starting")
end

function Panel:Refresh()
    if self.runState then self.runState:SetText(S.RunState()) end
    if self.onBox and self.onBox.SetChecked then self.onBox:SetChecked(S.cfg().enabled == true) end
    if not self.cardsFrame then return end
    -- One card per slave that has reported; a slave that has only said hello
    -- is counted in the line above the cards. Master only.
    local master = S.cfg().role == "master"
    local models, linkedN = {}, 0
    for _ in pairs(S.linked) do linkedN = linkedN + 1 end
    if master and AA.SlaveStatus and AA.SlaveStatus.Roster then
        local ok, roster = pcall(AA.SlaveStatus.Roster, S.linked, AA.SlaveInventory, S.GateState())
        if ok and type(roster) == "table" then
            for _, m in ipairs(roster) do
                if AA.SlaveInventory then
                    local oki, inv = pcall(AA.SlaveInventory.Get, AA.SlaveInventory, m.name)
                    if oki and type(inv) == "table" then m.inv = inv end
                end
                m.guideWhy = S.guideWhy and S.guideWhy[m.name] or nil
                models[#models + 1] = m
            end
        end
    end
    if self.slaveList then
        local txt
        if not master then txt = "Slave cards show on the master."
        elseif linkedN == 0 then txt = "No slaves linked yet."
        elseif #models < linkedN then txt = ("%d linked, %d reported."):format(linkedN, #models)
        else txt = ("%d linked."):format(linkedN) end
        self.slaveList:SetText(txt)
    end
    local Cards = AA.SlaveCards
    self.cardPool = self.cardPool or {}
    local h = 0
    if Cards then
        local okf, used = pcall(Cards.Fill, self.cardPool, self.cardsFrame, models, 480, {
            onTrade = function() S:StartTrade() end,
            onRole = function(name, role) S.SetRole(name, role) end,
        })
        if okf and type(used) == "number" then h = used end
    end
    self.cardsH = h
    if self.gateLine then
        local okg, line = pcall(function() return master and S.GateLine(S.GateState()) or nil end)
        self.gateLine:SetText(okg and line or "")
    end
    if self.relayout then self.relayout() end
end

-- Hover text for a row: bag grid + gold/silver/copper, master role only.
function S.InventoryTip(who)
    if S.cfg().role ~= "master" or not who or not AA.SlaveInventory then return nil end
    local inv = AA.SlaveInventory:Get(who)
    return inv and AA.SlaveInventory.Render(inv, AA.SlaveInventory._itemName) or nil
end

function Panel:Create(parent)
    local UI = AA.UI
    local scroll, f, setHeight = UI.ScrollFrame(parent)
    local c = S.cfg()
    local y = -8
    local function put(w, dy, x) w:SetPoint("TOPLEFT", f, "TOPLEFT", x or 12, y) y = y - (dy or 24) return w end

    put(UI.Heading(f, { label = "Slave" }), 24)
    -- The plugin's On/Off. A plugin is never started by START, so this is the
    -- switch; START still has to be pressed too (see the file header).
    self.onBox = put(UI.Checkbox(f, { label = "Slave on", value = c.enabled == true,
        tooltip = "Runs the role below while the bot is started. Off: no follow, no assist, no invites, no trade.",
        onChange = function(v) cfgSet("enabled", v and true or false) end }), 24)
    self.runState = put(UI.Label(f, { label = "", size = 10 }), 20)
    put(UI.Button(f, { label = "Start Slave Trade", width = 160, onClick = function() S:StartTrade() end }), 28)
    self.slaveList = put(UI.Label(f, { label = "No slaves linked yet.", size = 10 }), 18)
    self.gateLine = put(UI.Label(f, { label = "", size = 10 }), 18)

    -- The Setup block folds away above the member cards (master);
    -- both are placed by relayout.
    local cardsFrame = CreateFrame("Frame", nil, f)
    cardsFrame:SetSize(480, 1)
    self.cardsFrame = cardsFrame
    local cardsTop = y

    local toggle
    local setup = CreateFrame("Frame", nil, f)
    setup:SetSize(480, 1)
    local sy = 0
    local function sput(w, dy, x) w:SetPoint("TOPLEFT", setup, "TOPLEFT", x or 12, sy) sy = sy - (dy or 24) return w end

    sput(UI.Label(setup, { label = "Role" , size = 10 }), 16)
    sput(UI.Dropdown(setup, { width = 160, value = c.role,
        options = { { key = "slave", label = "Slave" }, { key = "master", label = "Master" } },
        onChange = function(k) cfgSet("role", k) end }), 30)

    sput(UI.Label(setup, { label = "Master's name (slave)", size = 10 }), 16)
    local masterBox = sput(UI.Input(setup, { width = 160, value = c.master,
        onChange = function(v) cfgSet("master", v) end }), 26)
    sput(UI.Button(setup, { label = "Set master from target", width = 160, onClick = function()
        local ok, n = pcall(UnitName, "target")
        n = ok and stripRealm(n) or nil
        if n then
            cfgSet("master", n)
            if masterBox and masterBox.SetText then masterBox:SetText(n) end
        else
            AA.Log:Warn(LOG, "Set master: no player targeted.")
        end
    end }), 30)

    sput(UI.Label(setup, { label = "Group key (the same on every client; slave: leave empty when the master is a player, not a bot)", size = 10 }), 16)
    sput(UI.Input(setup, { width = 200, value = c.key, onChange = function(v) cfgSet("key", v) end }), 30)

    sput(UI.Label(setup, { label = "Slaves (names) -- master only; the master invites these, comma separated", size = 10 }), 16)
    sput(UI.Input(setup, { width = 380, value = c.slaves, onChange = function(v) cfgSet("slaves", v) end }), 30)

    sput(UI.Divider(setup), 12)
    sput(UI.Label(setup, { label = "Keep on a slave (gold / silver / copper)", size = 10 }), 16)
    for _, k in ipairs({ "keep_g", "keep_s", "keep_c" }) do
        local x = (k == "keep_g" and 12) or (k == "keep_s" and 92) or 172
        local box = UI.Input(setup, { width = 70, numeric = true, min = 0, value = c[k],
            onChange = function(v) cfgSet(k, v) end })
        box:SetPoint("TOPLEFT", setup, "TOPLEFT", x, sy)
    end
    sy = sy - 30
    sput(UI.Label(setup, { label = "Item whitelist (names or ids, comma separated; empty = money only)", size = 10 }), 16)
    sput(UI.Input(setup, { width = 380, value = c.whitelist, onChange = function(v) cfgSet("whitelist", v) end }), 30)

    for _, t in ipairs({ { "assist", "Assist the master" }, { "buffs", "Buff the party" },
                         { "gather", "Slave Gathering (nodes within 100 yd)" } }) do
        sput(UI.Checkbox(setup, { label = t[2], value = c[t[1]],
            onChange = function(v) cfgSet(t[1], v and true or false) end }), 24)
    end
    local setupH = math.abs(sy) + 8
    setup:SetHeight(setupH)

    -- Cards, then the Setup toggle, then (when open) the Setup block. Run on
    -- every Refresh, because the cards' height changes with the slave count.
    local open = (c.role ~= "master")   -- a slave has no cards: its setup is the panel
    local function toggleLabel() return (open and "Setup  [-]" or "Setup  [+]") end
    self.relayout = function()
        -- Setup toggle, the Setup block (when open), then the cards.
        local ch = math.max(self.cardsH or 0, 1)
        toggle:ClearAllPoints()
        toggle:SetPoint("TOPLEFT", f, "TOPLEFT", 12, cardsTop)
        local cy = cardsTop - 28
        if open then
            setup:ClearAllPoints()
            setup:SetPoint("TOPLEFT", f, "TOPLEFT", 0, cy)
            setup:Show()
            cy = cy - setupH - 6
        else
            setup:Hide()
        end
        cardsFrame:SetHeight(ch)
        cardsFrame:ClearAllPoints()
        cardsFrame:SetPoint("TOPLEFT", f, "TOPLEFT", 12, cy)
        setHeight(math.abs(cy) + ch + 24)
    end
    toggle = UI.Button(f, { label = toggleLabel(), width = 160, onClick = function()
        open = not open
        if toggle.SetText then pcall(toggle.SetText, toggle, toggleLabel()) end
        self.relayout()
    end })

    self.frame = scroll
    self.relayout()
    return scroll
end

-- ---------------------------------------------------------------- lifecycle

-- A refusal is said once per reason, not every pulse: the gate is re-tried
-- each 0.25 s so a key typed in later starts the run without a toggle.
local function refuse(reason, msg)
    if S._refused ~= reason then AA.Log:Warn(LOG, "%s", msg) end
    S._refused = reason
    return false
end

-- The old OnStart: begin a run. Returns true when the run began.
function S:Start()
    local c = S.cfg()
    if c.key == "" and c.role == "master" then
        return refuse("no group key", "No group key set. The master does nothing until one is entered (the Slave tab).")
    end
    if c.role == "slave" and c.master == "" then
        return refuse("no master", "No master set. Target your master and press Set master from target.")
    end
    S._refused = nil
    S._running = true
    S._warned = {}
    S.linked = {}
    S._bcast, S._lastPos = nil, nil
    S._resetGuide()
    S._gateReset()
    S._masterHeard = nil
    if AA.SlaveStatus and AA.SlaveStatus.Reset then AA.SlaveStatus:Reset() end
    if AA.SlaveErrand and AA.SlaveErrand.Reset then AA.SlaveErrand:Reset() end
    S._tradeActive, S._acceptAt, S._tradeAcc = false, nil, nil
    S._turn, S._asked, S._openedOn = nil, nil, nil
    -- The object list is empty until the engine is loaded (object_manager.lua);
    -- QuestEngine:Start does the same.
    if AA.EngineHost and AA.EngineHost.IsLoaded and not AA.EngineHost:IsLoaded() then
        pcall(function() AA.EngineHost:Load() end)
    end
    S._linkless = (c.key == "")
    if c.key ~= "" then
        AA.SlaveLink:Start(c.key, function(...) S:OnMessage(...) end)
    else
        -- A slave of a player master: no link (see the header).
        AA.SlaveLink:Stop()
        AA.Log:Info(LOG, "No group key: following %s as a player master (follow, assist, buffs; no trade or guide sync). %s must be in the party.", c.master, c.master)
    end
    if AA.SlaveInventory then
        AA.SlaveInventory:Init()
        AA.SlaveInventory:Reset()
        if c.role == "slave" then AA.SlaveInventory:Activate() else AA.SlaveInventory:Deactivate() end
    end
    if c.role == "slave" then
        -- Stamped only when the hello really went: before the master's invite
        -- lands there is no channel, and the first tick must try again.
        S._lastHello = (AA.SlaveLink:Send("H") == true) and S._now() or 0
        if AA.SlaveFollow then AA.SlaveFollow:Reset() end
    end
    -- ONE invite frame ever, kept on AA so a reload does not add a second; the
    -- handler reads the CURRENT plugin state through AA.Slave at call time.
    if not AA._slaveInviteFrame then
        local mk = (Host and Host.CreateEventFrame) or CreateFrame
        if mk then
            local ok, fr = pcall(mk, "Frame")
            if ok and fr then
                AA._slaveInviteFrame = fr
                fr:RegisterEvent("PARTY_INVITE_REQUEST")
                fr:SetScript("OnEvent", function(_, _, inviter)
                    local cur = AA.Slave
                    if cur then pcall(cur.OnInvite, inviter) end
                end)
            end
        end
    end
    -- ONE trade-accept frame ever, the same way (master: S._acceptState).
    if not AA._slaveTradeFrame then
        local mk = (Host and Host.CreateEventFrame) or CreateFrame
        if mk then
            local ok, fr = pcall(mk, "Frame")
            if ok and fr then
                AA._slaveTradeFrame = fr
                for _, ev in ipairs({ "TRADE_ACCEPT_UPDATE", "TRADE_SHOW", "TRADE_CLOSED" }) do
                    pcall(fr.RegisterEvent, fr, ev)
                end
                fr:SetScript("OnEvent", function(_, event, a1, a2)
                    local cur = AA.Slave
                    if cur and cur.OnTradeEvent then pcall(cur.OnTradeEvent, event, a1, a2) end
                end)
            end
        end
    end
    S._setHooks(true)
    AA.Log:Info(LOG, "Started as %s.", c.role)
    return true
end

local function stopAll()
    local wasRunning = S._running
    S._running = false
    S._turn = nil
    pcall(S._setHooks, false)
    pcall(S._gateReset)
    local T = AA.SlaveTrade
    if T and T.Active and T:Active() then
        T:Abort((T.REASON and T.REASON.STOPPED) or 6)
    end
    if AA.SlaveLink then AA.SlaveLink:Stop() end
    if AA.SlaveInventory then AA.SlaveInventory:Deactivate() end
    if AA.BotMove then pcall(function() AA.BotMove:SetActive(false) end) end
    -- Nothing of ours keeps walking after Stop: the leg in hand (follow spot,
    -- master, combat close, node) and a nodesOnly gather errand -- only ours;
    -- a Questing errand is the quest engine's to end. Navigation is one
    -- shared mover, so while Questing runs beside us its leg is not ours to
    -- cut either.
    if wasRunning and not questingRunning() then S._stopMove() end
    local EX = AA.Exploration
    if EX and EX._job and EX._job.nodesOnly and EX.Stop then pcall(EX.Stop, EX, "Slave stopped") end
end

-- The old OnStop: end the run.
function S:Stop()
    local was = S._running
    stopAll()
    if was then AA.Log:Info(LOG, "Stopped.") end
end

-- Every TICK_SECS while loaded: open or close the run on the gate (header),
-- then tick the run. One pcall for the whole pulse -- a throw here would
-- otherwise repeat four times a second.
function S:Pulse()
    if S._down then return end
    local ok, err = pcall(function()
        if S.cfg().enabled == true and AA.running == true then
            if not S._running then S:Start() end
            if S._running then S:Tick() end
        else
            S._refused = nil
            if S._running then S:Stop() end
        end
    end)
    if not ok then warnOnce("pulse:" .. tostring(err), "Pulse error: %s", tostring(err)) end
end

script:OnLoad(function()
    S._down = false
    if AA.SlaveTrade then AA.SlaveTrade._bag = S.ScanBags end
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel("Slave", Panel, true) end)
    end
    if S._ticker then S._ticker:Cancel() end
    S._ticker = C_Timer.NewTicker(TICK_SECS, function() S:Pulse() end)
    AA.Log:Info(LOG, "Plugin loaded (%s).", S.cfg().enabled == true and "on" or "off, tick Slave on in its tab")
end)

script:OnUnload(function()
    S._down = true
    if S._ticker then S._ticker:Cancel() S._ticker = nil end
    S:Stop()
    S._refused = nil
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel("Slave") end)
    end
    Panel.frame = nil
end)

return S
