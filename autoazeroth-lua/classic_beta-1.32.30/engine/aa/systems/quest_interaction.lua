-- aa/systems/quest_interaction.lua
-- The NPC-dialog side of questing: ACCEPT a quest, TURN IN a quest, and USE a
-- quest ITEM ON an NPC. Proven live 2026-08-28 running Murloc Mania (55122) and
-- Emergency First Aid (54951) end to end. Three hard-won facts shape every
-- function here -- each cost a long live session to learn, so they are written
-- down rather than left to be rediscovered:
--
--  1. THIS UNLOCKER'S ObjectInteract IS A SOFT INTERACT. At a quest giver it
--     AUTO-ACCEPTS available quests and AUTO-COMPLETES a turnable one; it NEVER
--     opens a readable gossip/quest frame.
--
--     *** RETAIL ONLY. On CLASSIC this is FALSE and the difference is the
--     whole of AdvanceDialog below: the interact opens QuestFrame and stops,
--     and re-interacting re-opens the same page forever. Measured
--     2026-09-24 -- QuestFrameProgressPanel shown, IsQuestCompletable true,
--     and a bot looping ObjectInteract at 2.5 Hz on a giver 1.3 yd away. The
--     rest of this fact still holds on retail; do not delete it, and do not
--     trust it on a classic flavour. On CLASSIC those readers DO answer, and
--     AdvanceDialog now drives them; the sentence below is a RETAIL
--     observation. *** GossipFrame:IsShown(), GetQuestID(),
--     C_GossipInfo.GetActiveQuests() all stay empty/0 even on a successful
--     turn-in. So success is ALWAYS read from the quest LOG -- never a frame:
--       accept  -> C_QuestLog.GetLogIndexForQuestID(qid) becomes non-nil
--       turn-in -> C_QuestLog.IsQuestFlaggedCompleted(qid) becomes true
--
--  2. THE TURN-IN NPC IS UNIDENTIFIABLE BY ITS "?" TEXTURE. That overhead icon
--     is driven by the NPC's flags. The name UnitNpcFlags is ABSENT on NilName
--     (see object_manager.lua's TokenInfo note) and the icon carries no tooltip
--     marker either. CORRECTED 2026-10-31: retail's NPCFlags does read flags,
--     but no quest giver bit is measured or used here, and classic is
--     unmeasured. The quest DOES expose the turn-in LOCATION though
--     (C_QuestLog.GetQuestsOnMap POI), and the POI points AT the giver -- so the
--     giver is identified by PROXIMITY to that POI, not by reading a flag.
--
--  3. INTERACT/USE RANGE IS ~3yd, NOT the 10 interact.lua allows for gameobjects.
--     A soft interact fired past ~3yd is silently dropped (returns true, does
--     nothing). And a target set on the same tick as the action still points at
--     the PREVIOUS target -- UnitName("target") must be re-read and matched
--     before firing, or the item lands on the wrong unit / nobody.
--
-- Spec: docs/superpowers/specs/2026-08-27-data-driven-questing-design.md sec 4A.
local Host, AA = ...

local QuestInteraction = { name = "QuestInteraction" }

-- Interact/use range. The soft interact and item-use both need ~3yd; 2.5 is the
-- arrive target so a small position error still lands inside the ~3yd window.
QuestInteraction.INTERACT_RANGE = 2.5

-- Names that are never a turn-in GIVER, so _isGiverCandidate can pick the giver
-- nearest the POI without interacting a mob or an objective-target NPC. Matched
-- as case-sensitive substrings (creature names on this build are TitleCase).
-- Hostile/ambient fauna first, then the fact that objective-target NPCs (the
-- ones you use an item ON) are not the ones you hand the quest TO.
local NON_GIVER = { "Murloc", "Crab", "Hermit", "Snapclaw", "Hatchling" }

-- === PURE CORE (offline-tested: tools/test_quest_interaction.lua) ==========

-- Is this creature name a plausible turn-in giver? False for known fauna and
-- for any name in an optional exclude set (the quest's own objective-target
-- NPCs, which sit in the same cluster as the giver but are not it). The exclude
-- set is how "use item on Bjorn/Kee-La/Austin, hand in to Jaina" disambiguates:
-- Jaina is the only nearby candidate once the three targets are excluded.
-- SECOND RETURN: WHY it was excluded, so a candidate lost to the name list is
-- visible instead of silent. NON_GIVER is a case-sensitive substring test on a
-- LOCALISED creature name, so it can exclude a legitimate giver forever
-- ("Hermit Ortell" contains "Hermit") -- and until that reason was reported
-- there was no way to tell that from "no giver in range". FindGiver logs it on
-- a miss. Callers that only want the boolean are unaffected.
function QuestInteraction._isGiverCandidate(name, exclude)
    if type(name) ~= "string" or name == "" then return false, "unreadable name" end
    for i = 1, #NON_GIVER do
        if name:find(NON_GIVER[i], 1, true) then
            return false, "NON_GIVER name list: " .. NON_GIVER[i]
        end
    end
    if exclude then
        for i = 1, #exclude do
            local e = exclude[i]
            if type(e) == "string" and e ~= "" and name:find(e, 1, true) then
                return false, "objective-target NPC: " .. e
            end
        end
    end
    return true
end

-- Pick the giver-candidate nearest the turn-in POI. units is a list of
-- { name=, x=, y=, ptr= }; poi is { x=, y= } in the same world frame. Returns
-- the unit and its distance, or nil. Proximity-to-POI, NOT proximity to the
-- player: the player may have stopped a few yards off, and the POI is what the
-- game says is the giver's spot. Ties and unreadable positions are skipped
-- rather than guessed -- a nil position never wins.
--
-- FOURTH ARG `tried`: a set of candidate KEYS (u.key) already offered and stood
-- in front of without the turn-in happening -- FindGiver's rotation. Skipping
-- them here rather than in the caller keeps "the next best candidate" a single
-- pass over the list, and keeps the ordering rule (nearest the pin) in one place.
function QuestInteraction._nearestByPoi(units, poi, exclude, tried)
    if type(units) ~= "table" or type(poi) ~= "table" or not poi.x then return nil end
    local best, bestD
    for i = 1, #units do
        local u = units[i]
        if u and u.x and not (tried and u.key ~= nil and tried[u.key])
            and QuestInteraction._isGiverCandidate(u.name, exclude) then
            local dx, dy = u.x - poi.x, u.y - poi.y
            local d = math.sqrt(dx * dx + dy * dy)
            if not bestD or d < bestD then best, bestD = u, d end
        end
    end
    return best, bestD
end

-- Should the item be fired now? Only when the live target has SETTLED onto the
-- intended NPC -- guards fact 3's same-tick-target race. wantName is a substring
-- (the objective names the NPC; the unit name may carry a title). Empty/absent
-- current target never grants permission.
function QuestInteraction._useReady(currentTargetName, wantName)
    if type(currentTargetName) ~= "string" or currentTargetName == "" then return false end
    if type(wantName) ~= "string" or wantName == "" then return false end
    return currentTargetName:find(wantName, 1, true) ~= nil
end

-- === LIVE LAYER (verified in game 2026-08-28) =============================
-- These are per-call primitives the QuestEngine FSM drives across ticks; none
-- blocks or loops. Movement to range is QuestMover/Navigation's job -- these
-- assume the caller has already arrived and only act when in range.

local function unwrap(v) return AA.Unwrap and AA.Unwrap(v) or v end
-- === NEVER HAND A LUA TABLE TO A NATIVE =================================
--
-- This was `rawget(o, "truePointer") or rawget(o, "pointer") or o`, and it
-- CRASHED THE CLIENT on classic_beta 2026-09-24 -- a memory access violation
-- the instant Questing was started, not a Lua error.
--
-- Two faults, and the second is the dangerous one:
--
--  1. rawget MISSES on these objects. FindGiver returns an entry from
--     OM:List("units"), which is an engine object whose traits arrive through an
--     __index metamethod -- the same finding as [CBGATH-4.9] ("rawget(entry,
--     'skinnable') is nil while entry.skinnable works") and the house rule in
--     [CBAPI-17], "Index, never rawget". So both rawgets returned nil.
--
--  2. The `or o` fallback then passed THE TABLE ITSELF to ObjectInteract and
--     __aa_TargetUnit, which want a pointer. A native handed a Lua table where
--     it expects an address does not throw -- it dereferences whatever it
--     finds. That is the access violation.
--
-- AND THE pcall AROUND EVERY CALL SITE WAS NEVER GOING TO HELP: pcall catches
-- Lua errors, not a fault inside C. The guards looked thorough and protected
-- nothing, which is why this reached the client rather than the error log.
--
-- So: index (traits resolve), and return NIL rather than a table when there is
-- no pointer. Every caller checks. A missed interact is a wasted tick; a bad
-- pointer is the user's game.
--
-- AND IT HAS TO BE A NUMBER, not merely "not a table". The old test let the
-- BOOLEAN FALSE through, and false is exactly the value these objects cache for
-- an absent pointer: aa/ported/utils/objects.lua's "single" cache mode stores
-- `local resultValue = result or false` (:691), so an object whose pointer read
-- answered nil serves a hard `false` on every later index -- not nil, so
-- `p == nil` missed it, and `type(p) == "table"` missed it too. A boolean handed
-- to a native that wants an address is the SAME memory access violation as the
-- table was, and the same pcall catches neither.
--
-- Number is the whole of the valid set, measured: client-api.md:237 --
-- "ObjectRotation, ObjectBoundingRadius, CombatReach, ObjectPointer work, and
-- return PLAIN numbers (probed 2026-09-22)" -- and aa/systems/object_manager.lua
-- already gates its own native calls on `type(ptr) == "number"` (:240, :342).
-- This file is now the same rule, stated once.
local function ptrOf(o)
    if type(o) == "number" then return o end
    if type(o) ~= "table" then return nil end
    local p
    pcall(function() p = o.truePointer or o.pointer end)
    if type(p) ~= "number" then return nil end
    return p
end

-- Distance from player to a world point (native two-point read; the object
-- .distance field can read slightly negative when overlapping).
local function distTo(x, y, z)
    local px, py, pz = Host.ObjectPosition("player")
    if not px then return 999 end
    local dx, dy, dz = px - x, py - y, pz - (z or pz)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- 2D distance from the player to a world point, or NIL when the player's own
-- position cannot be read. Nil is the honest answer and every caller treats it
-- as "I do not know where I am standing", never as zero -- a zero here would
-- read as "arrived" and start FindGiver's give-up clock while still walking.
-- 2D on purpose: it answers the same question quest_engine's dist2 does.
local function playerDist2(x, y)
    local d
    pcall(function()
        local px, py = Host.ObjectPosition("player")
        if px then
            local dx, dy = px - x, py - y
            d = math.sqrt(dx * dx + dy * dy)
        end
    end)
    if type(d) ~= "number" then return nil end
    return d
end

-- Wall clock, laundered, or nil when the client will not say. Nil disables
-- FindGiver's candidate rotation rather than guessing an elapsed time -- the
-- behaviour then degrades to what it was before the rotation existed.
local function nowSecs()
    local t
    pcall(function() t = AA.UnwrapNum(GetTime()) end)
    return t
end

-- Face + stop, so the soft interact/use is not dropped as a "moving" action.
local function faceStop(x, y)
    if AA.Navigation and AA.Navigation.Stop then pcall(function() AA.Navigation:Stop() end) end
    if AA.Steering then
        pcall(function() AA.Steering:StopChase() end)
        pcall(function() AA.Steering:FacePoint(x, y) end)
    end
end

-- Target a unit object through the engine's protected target path.
function QuestInteraction:Target(unit)
    if not unit then return false end
    -- A nil pointer means "we could not resolve one", and the native must not
    -- be called at all -- see ptrOf. Refusing costs a tick; guessing crashed
    -- the client.
    local ptr = ptrOf(unit)
    if ptr == nil then return false end
    local ok = pcall(function() return (AA.Native and AA.Native.TargetUnit)(ptr) end)
    return ok
end

-- Name currently on the "target" token, laundered.
function QuestInteraction:TargetName()
    local ok, n = pcall(function() return unwrap(UnitName("target")) end)
    return ok and n or nil
end

-- === THE SECOND ERRAND AT ONE NPC (2026-10-19) ===========================
--
-- Owner: "every single SECOND interaction with one NPC breaks -- pick up quest
-- and buy item, pick up quest and train spell, pick up quest 1 then pick up
-- quest 2". The accept / turn-in arms call SoftInteract on EVERY tick while
-- they stand at the giver, and nothing asked whether a dialog was already up.
-- Measured in aa.log at Gornek (turn-in 4641 then accept 788), one second:
--
--   gossip active: Select by qid (4641): pressed, waiting for the frame to move
--   ObjectInteract fired (1.4yd)   x4 more, while that press was in flight
--
-- The first errand's dialog is still up when the second starts, and a click
-- on an NPC mid-conversation does not give a fresh menu -- it lands on top of
-- the press the dialog driver is waiting on. So, before any click:
--
--   a press is awaiting the server (_pending)     -> no click: "pending"
--   a dialog of THIS NPC (UnitName "npc"), seen   -> no click: "dialog" --
--     for under DIALOG_DRIVE_SECS                    AdvanceDialog drives it
--   any other dialog, or ours that has sat with   -> close every NPC frame,
--     nothing pressed for DIALOG_DRIVE_SECS          "settling" for SETTLE_SECS,
--     (the wrong panel for this errand)              then click afresh
--   nothing open                                  -> click as before (nil)
QuestInteraction.DIALOG_DRIVE_SECS = 1.5
QuestInteraction.SETTLE_SECS = 0.5

local function frameShown(name)
    local f = AA.Host[name]
    local ok, v = pcall(function() return f and f:IsShown() end)
    return (ok and v) and true or false
end

-- Every NPC window there is, closed. Each through its own call, pcall'd: a
-- build without one of them loses nothing.
function QuestInteraction:CloseNpcFrames()
    pcall(function() if CloseQuest then CloseQuest() end end)
    pcall(function()
        local G = C_GossipInfo
        if G and G.CloseGossip then G.CloseGossip()
        elseif CloseGossip then CloseGossip() end
    end)
    if frameShown("MerchantFrame") then pcall(function() if CloseMerchant then CloseMerchant() end end) end
    if frameShown("ClassTrainerFrame") then pcall(function() if CloseTrainer then CloseTrainer() end end) end
    self._pending = nil
end

function QuestInteraction:_dialogGate(unit)
    local t = nowSecs()
    if self._settleUntil and t and t < self._settleUntil then return "settling" end
    self._settleUntil = nil
    local open = frameShown("GossipFrame") or frameShown("QuestFrame")
        or frameShown("MerchantFrame") or frameShown("ClassTrainerFrame")
    if not open then self._dlgSeen = nil; return nil end
    -- Which page, about which quest: the drive window restarts whenever the
    -- dialog MOVES ON (gossip -> detail -> reward), so a long hand-in chain is
    -- never cut off half way.
    local sig = table.concat({ tostring(frameShown("GossipFrame")), tostring(frameShown("QuestFrame")),
        tostring(frameShown("QuestFrameDetailPanel")), tostring(frameShown("QuestFrameRewardPanel")),
        tostring(frameShown("QuestFrameProgressPanel")), tostring(frameShown("MerchantFrame")),
        tostring(frameShown("ClassTrainerFrame")) }, ":")
    pcall(function() if GetQuestID then sig = sig .. ":" .. tostring(unwrap(GetQuestID())) end end)
    if self._pending or self._rewardWait then
        if t then self._dlgSeen = { who = self._dlgSeen and self._dlgSeen.who, at = t, sig = sig } end
        return "pending"
    end
    local want, who
    pcall(function() want = unwrap(unit.name) end)
    pcall(function()
        local v = unwrap(UnitName and UnitName("npc"))
        if type(v) == "string" and v ~= "" then who = v end
    end)
    local mine = (type(want) == "string" and who ~= nil and who == want)
    if mine and t then
        local seen = self._dlgSeen
        if not (seen and (seen.who == nil or seen.who == who) and seen.sig == sig) then
            seen = { who = who, at = t, sig = sig }
            self._dlgSeen = seen
        end
        if (t - seen.at) < QuestInteraction.DIALOG_DRIVE_SECS then return "dialog" end
    end
    AA.Log:Debug("QuestInteraction", "a dialog is already open (%s). Closing it and "
        .. "speaking to %s afresh.", mine and "nothing on it for this errand"
        or (who and ("with " .. who) or "whose, unread"), tostring(want))
    self:CloseNpcFrames()
    self._dlgSeen = nil
    self._settleUntil = t and (t + QuestInteraction.SETTLE_SECS) or nil
    return "settling"
end

-- The soft interact. Used for BOTH accept and turn-in (fact 1: it auto-accepts
-- and auto-completes). Caller confirms via the quest log, never a frame. Returns
-- true if the interact CALL fired (not that it succeeded -- that is the log's to
-- say). No-op (returns false) when out of range: past ~3yd it is silently
-- dropped, so we refuse rather than pretend.
function QuestInteraction:SoftInteract(unit)
    if not unit then return false end
    local ok, ux, uy, uz = pcall(function() return unit.position() end)
    if not (ok and ux) then return false end
    -- === SAY *WHY* IT WAS REFUSED, IN THE SAME UNITS THE CALLER USES ====
    --
    -- This distance is 3D (it includes dz); quest_engine's dist2 is 2D and it
    -- decides "in range" at interactRange (3). So a giver on an inn's upper
    -- floor, a tower, a ramp or a wagon -- 2 yd horizontally, 4 yd up -- is
    -- SIMULTANEOUSLY too close to walk to and too far to interact with: dist2
    -- reads 2 so _doTurnIn does not navigate, this reads ~4.5 and refuses, and
    -- _doTurnIn used to ignore the return and report success anyway. With no
    -- anti-wedge on TURNIN the bot stood under the giver logging at 2.5 Hz
    -- indefinitely.
    --
    -- The refusal is now ACTIONABLE: second return "toofar", third the measured
    -- 3D distance, so the caller can navigate on it instead of pretending.
    local dd = distTo(ux, uy, uz)
    if dd > QuestInteraction.INTERACT_RANGE + 1.0 then
        AA.Log:Debug("QuestInteraction", "interact held: %.1fyd (3D) > %.1f, a call past ~3yd is silently dropped",
            dd, QuestInteraction.INTERACT_RANGE + 1.0)
        return false, "toofar", dd
    end
    -- === A SECOND CLICK ON AN NPC WE ARE ALREADY TALKING TO (2026-10-19) ===
    -- See _dialogGate: the open dialog is driven, or closed and let settle,
    -- never clicked through.
    local gate = self:_dialogGate(unit)
    if gate then
        self._click = nil    -- a window is up: the last click was answered
        faceStop(ux, uy)
        return true, gate
    end
    local ptr = ptrOf(unit)
    -- === ONE CLICK PER ANSWER (2026-10-19, Shikrik) =======================
    -- The window opens a server round trip after the click, and the accept arm
    -- asks every tick: "ObjectInteract fired" x4 before each gossip. A click on
    -- the same NPC still unanswered is waited on for CLICK_WAIT_SECS.
    local t = nowSecs()
    local c = self._click
    if c and ptr ~= nil and c.ptr == ptr and t and (t - c.at) < QuestInteraction.CLICK_WAIT_SECS then
        faceStop(ux, uy)
        return true, "waiting"
    end
    faceStop(ux, uy)
    if AA.Steering then pcall(function() AA.Steering:ReleaseAll() end) end
    self:Target(unit)
    if ptr == nil then
        AA.Log:Debug("QuestInteraction", "interact refused: no usable pointer")
        return false, "noptr"
    end
    self._click = t and { ptr = ptr, at = t } or nil
    self._clickAt = t   -- kept when _click is cleared: see _ownMenu
    self._emptyOpen = nil
    pcall(function()
        local nm = unwrap(unit.name)
        if type(nm) == "string" and nm ~= "" then self._clickName = nm end
    end)
    AA.Log:Debug("QuestInteraction", "ObjectInteract fired (%.1fyd)", distTo(ux, uy, uz))
    local H = AA.Host
    if not (H and type(H.Unlock) == "function" and type(H.ObjectInteract) == "function") then return false end
    return (pcall(H.Unlock, H.ObjectInteract, ptr))
end

-- How long an unanswered click on one NPC is waited on before clicking again.
QuestInteraction.CLICK_WAIT_SECS = 2

-- How many openings of `who`'s menu showed nothing for quest `qid` (counted in
-- _gossipStep). 0 when never seen.
function QuestInteraction:NothingOffered(qid, who)
    local m = self._nothingOffered
    if not (m and type(qid) == "number" and type(who) == "string") then return 0 end
    return m[qid .. "@" .. who] or 0
end

-- WHAT THE DIALOG SHOWED instead of quest `qid` (the last few, newest last),
-- for the engine's "never offered -- a code issue" warning. "" when nothing.
QuestInteraction.SAW_KEEP = 4
function QuestInteraction:_noteSaw(qid, what)
    if type(qid) ~= "number" or type(what) ~= "string" then return end
    self._saw = self._saw or {}
    local l = self._saw[qid]
    if not l then l = {}; self._saw[qid] = l end
    if l[#l] == what then return end
    l[#l + 1] = what
    if #l > QuestInteraction.SAW_KEEP then table.remove(l, 1) end
end
function QuestInteraction:SawFor(qid)
    local l = self._saw and self._saw[qid]
    if type(l) ~= "table" or #l == 0 then return "" end
    return table.concat(l, "; ")
end

-- The most openings of ANY one NPC's menu that showed nothing for quest `qid`
-- (the turn-in arm does not always know which NPC the client opened). 0 when none.
function QuestInteraction:NothingOfferedAny(qid)
    local m = self._nothingOffered
    if not (m and type(qid) == "number") then return 0 end
    local prefix, best = qid .. "@", 0
    for k, v in pairs(m) do
        if type(k) == "string" and k:sub(1, #prefix) == prefix and type(v) == "number" and v > best then
            best = v
        end
    end
    return best
end

-- Find the turn-in giver for a completed quest: the giver-candidate nearest the
-- quest's turn-in POI. Returns the OM unit object (for SoftInteract) or nil.
-- exclude is the quest's objective-target NPC names (fact 2 disambiguation).
-- A giver stands ON its pin. Beyond this the pick is not the giver, it is
-- whatever the object manager happened to be tracking -- see the note in
-- FindGiver.
QuestInteraction.GIVER_POI_MAX = 15

-- === A WRONG PICK HAS TO BE RECOVERABLE =================================
--
-- No giver FLAG is read (fact 2: no such bit is measured or wired, retail
-- 2026-10-31; classic unmeasured), so the
-- pick is proximity plus two negative filters, and it CAN be wrong: a guard, a
-- vendor, a critter or a corpse standing closer to the pin than the giver. The
-- cost of being wrong was permanent -- quest_engine's turn-in ladder
-- (turninStallTicks = 40 at the 0.4 s tick, i.e. ~16 s of standing still) gives
-- up and writes the quest into _noTurnIn, where only the operator's ClearSkipped
-- gets it out. And the ladder only re-bases on MOVEMENT, so re-offering the same
-- wrong NPC every tick is the exact shape that trips it.
--
-- So a candidate now gets a BOUNDED audition: GIVER_TRY_SECS of the player
-- actually standing within GIVER_ARRIVED_YD of it with nothing happening, and
-- then the next-nearest candidate is offered instead. 5 s is derived from the
-- ladder, not chosen: it is short enough to audition three candidates inside the
-- ~16 s before the blacklist, and long enough for a slow server round trip on a
-- completion (the dialog driver does not call FindGiver at all while a quest
-- frame is up, so a giver that DID answer is not being clocked here).
--
-- The clock only runs once we have ARRIVED, because walking 300 yd to a giver is
-- progress, not failure -- the same rule quest_engine's ladder states for
-- itself. 5 yd matches the ladder's 5-yd movement bucket.
QuestInteraction.GIVER_TRY_SECS = 5
QuestInteraction.GIVER_ARRIVED_YD = 5
-- How long a quest's audition memory survives with nobody asking. A quest we
-- come back to much later (a repeatable, or one the engine parked) deserves a
-- fresh look rather than a stale "already tried everyone" verdict.
QuestInteraction.GIVER_TRY_FORGET_SECS = 60

-- Per-quest audition state: which candidates have had their turn, which one is
-- on audition now, and since when. Keyed by the LAUNDERED quest id -- a secret
-- used as a table key poisons the whole table permanently (taint.lua:96-98), so
-- an unreadable id gets a throwaway state and simply never rotates.
function QuestInteraction:_giverTryState(qid, now)
    local key = AA.UnwrapNum(qid)
    if key == nil then return { tried = {} } end
    self._giverTries = self._giverTries or {}
    local st = self._giverTries[key]
    if st and now and st.at and (now - st.at) > QuestInteraction.GIVER_TRY_FORGET_SECS then
        st = nil
    end
    if not st then
        st = { tried = {} }
        self._giverTries[key] = st
    end
    st.at = now or st.at
    return st
end

-- === ANOTHER PLAYER IS NEVER A QUEST GIVER ==============================
--
-- LIVE, classic_beta 2026-10-10, walking ~450 yd to hand in quest 4728:
--
--   giver scan for 4728: 3 candidate(s), picked Pooh at 197yd from the POI
--   giver scan for 4728: 2 candidate(s), picked saint at 369yd from the POI
--
-- Pooh and saint are player characters. The `units` bucket is filled from
-- object types 5 AND 6 -- units and players (MD/classic_beta/client-api.md
-- :1342) -- and a same-faction player is neither `hostile` nor `dead`, which
-- were the only two questions FindGiver asked. Those two were far from the pin
-- so it cost log lines; one standing ON the pin (a mailbox, an inn, a busy
-- giver) would have been walked to and soft-interacted in the giver's place.
--
-- TWO INDEPENDENT READS, AND ANY POSITIVE DECIDES:
--
--  * the GUID PREFIX, laundered. "Player-" for a character; a creature reads
--    "Creature-0-4621-0-115-525-..." (client-api.md:2134). Reading entry.guid
--    by index is safe (client-api.md:753); it is also INTERMITTENTLY missing
--    (:720), which is why it is not the only read.
--  * the object manager's own `player` / `isPlayer` trait. Both are on the
--    entry whitelist (client-api.md:353) and resolve to objects.lua's
--    isPlayerHelper: ObjectType 6 or 7 off the pointer, a plain boolean out of
--    the "single" cache.
--
-- UnitIsPlayer(pointer) is deliberately NOT a third: Blizzard Unit* calls given
-- a raw pointer "answer nothing useful" on this client (client-api.md:394), and
-- the trait above already falls back to it inside the vendored engine.
--
-- "Pet-" is excluded on the same prefix read -- a hunter's or warlock's pet,
-- ours or anybody's, is never a giver. Nothing else is asked about pets: the
-- `pet` trait goes through AA.pet.isUnit, and AA.player.pet is the boolean
-- false on this build (client-api.md:811). Guardians and totems carry a
-- Creature- guid and are NOT caught here; the distance rule is what they meet.
--
-- A NIL IS A QUESTION. No guid and no flag is not evidence of a player, so such
-- a unit stays a candidate -- and then has to stand within GIVER_POI_MAX of the
-- pin like any other.
--
-- Returns true plus which read said so, or false.
function QuestInteraction._isPlayerOrPet(u)
    local g
    pcall(function() g = unwrap(u.guid) end)
    if type(g) == "string" then
        if g:sub(1, 7) == "Player-" then return true, "guid Player-" end
        if g:sub(1, 4) == "Pet-" then return true, "guid Pet-" end
    end
    local flag
    pcall(function() flag = (u.player == true) or (u.isPlayer == true) end)
    if flag == true then return true, "object manager player flag" end
    return false
end

-- === ONE VERDICT, SAID ONCE =============================================
--
-- _doTurnIn calls FindGiver on every tick of the walk in, and every line the
-- scan wrote was unconditional: 1,160 of the last 1,413 lines of the log above
-- were this function repeating itself, which is a log nobody can read anything
-- else in. A line is now keyed by (quest id, kind of verdict) and remembered by
-- its SUBJECT -- the candidate's name -- and is written again only when the
-- subject changes or GIVER_LOG_SECS has passed. Distances and counts are NOT in
-- the key on purpose: they change on every step of a walk.
--
-- An unreadable clock means "say it on a change only". An unreadable quest id
-- shares one slot ("?"), never a secret used as a table key (taint.lua:96-98).
QuestInteraction.GIVER_LOG_SECS = 10
-- Minimum seconds between the Warn that names why no giver was found.
QuestInteraction.GIVER_WARN_SECS = 30
-- How many verdict slots one quest may hold. The per-name "excluded" lines are
-- what could grow it, in a capital; past the cap a new one is not said.
QuestInteraction.GIVER_LOG_SLOTS = 64

function QuestInteraction:_scanSay(qid, now, kind, subject, fmt, ...)
    local key = AA.UnwrapNum and AA.UnwrapNum(qid) or nil
    if key == nil then key = "?" end
    self._scanSaid = self._scanSaid or {}
    local q = self._scanSaid[key]
    if not q then
        q = { n = 0, slot = {} }
        self._scanSaid[key] = q
    end
    local s = q.slot[kind]
    if not s then
        -- Full: a NEW per-name exclusion goes unsaid rather than evicting what
        -- is remembered, because evicting is what would bring the per-tick
        -- repeat back. The fixed kinds (pick, notgiver, far) always get a slot.
        if q.n >= QuestInteraction.GIVER_LOG_SLOTS and kind:sub(1, 9) == "excluded:" then
            return false
        end
        s = {}
        q.slot[kind] = s
        q.n = q.n + 1
    elseif s.subject == subject then
        if not (now and s.at and (now - s.at) >= QuestInteraction.GIVER_LOG_SECS) then
            return false
        end
    end
    s.subject, s.at = subject, now
    AA.Log:Debug("QuestInteraction", fmt, ...)
    return true
end

-- === DO NOT SEARCH FOR A GIVER FROM HUNDREDS OF YARDS AWAY ===============
--
-- A giver is a unit within GIVER_POI_MAX of the pin, and the list only holds
-- units the client tracks: they "plateau around 190 yd whatever we ask for"
-- (object_manager.lua's scan-range note, measured with the scan distance at
-- 250 and at 1000). So with the pin further than 190 + 15 from the character
-- nothing in the list can qualify, and the walk over it -- a name, a position,
-- two traits and a guid per unit, every tick of a 450 yd run -- answers nil
-- whatever it finds. 300 leaves ~95 yd over the measured plateau.
--
-- The distance is 2D and a unit's range is 3D; 2D never exceeds 3D, so the
-- comparison errs toward scanning. An unreadable player position scans.
QuestInteraction.GIVER_SCAN_MAX_YD = 300

-- A unit whose dead flag reads true while UnitIsDead on its pointer reads
-- false: alive, drawn lying down. true only on that definite pair -- a nil is
-- a question, and an unreadable UnitIsDead is not "alive".
function QuestInteraction._aliveButDrawnDead(u)
    local v
    pcall(function()
        local p = u.truePointer or u.pointer
        if p and UnitIsDead then v = unwrap(UnitIsDead(p)) end
    end)
    return v == false
end

-- `warn` (third argument, only the quest engine's own scan passes it) lets a miss
-- be reported at Warn. A display caller (the Quest Sequence window asks for the
-- hand-in name even while the bot is stopped) never reports: it filled the chat.
-- The quest's CLAIMED finisher: { name, x, y } from the claims data (first fn id with
-- a spawn on the player's continent map list), or nil. Used when the guide step
-- names an NPC id but no name (Polestar), so the turn-in walks to the right NPC.
function QuestInteraction._finisherClaim(qid)
    local out
    pcall(function()
        local QC, NS = AA.QuestClaims, AA.NpcSpawnClaims
        local rec = QC and QC.Get and QC:Get(qid)
        local fn = rec and rec.fn
        if type(fn) ~= "table" or not (NS and NS.Get) then return end
        for i = 1, #fn do
            local sp = NS:Get(fn[i])
            local r = sp and sp[1]
            if r and type(r.n) == "string" then
                local p = r.pts
                out = { name = r.n, x = type(p) == "table" and p[1] or nil, y = type(p) == "table" and p[2] or nil }
                return
            end
        end
    end)
    return out
end

-- The candidate unit whose NAME is one of the quest's finisher NPCs (claims data
-- fn ids -> spawn names), nearest the player when several. nil when the data does
-- not name one or none is in view: a nil is a question, the POI pick still runs.
function QuestInteraction._finisherUnit(qid, units, exclude)
    local best
    pcall(function()
        local QC, NS = AA.QuestClaims, AA.NpcSpawnClaims
        local rec = QC and QC.Get and QC:Get(qid)
        local fn = rec and rec.fn
        if type(fn) ~= "table" or not (NS and NS.Get) then return end
        local names = {}
        for i = 1, #fn do
            local sp = NS:Get(fn[i])
            if sp and sp[1] and type(sp[1].n) == "string" then names[sp[1].n] = true end
        end
        local bestD
        for _, u in ipairs(units) do
            if names[u.name] and QuestInteraction._isGiverCandidate(u.name, exclude) then
                local d = playerDist2(u.x, u.y) or 0
                if not bestD or d < bestD then best, bestD = u, d end
            end
        end
    end)
    return best
end

function QuestInteraction:FindGiver(qid, exclude, warn)
    -- === ONE POI CONVERTER, AND IT IS THE LAUNDERED ONE =================
    --
    -- This used to do its own GetBestMapForUnit + GetQuestsOnMap + a raw
    -- `if q.questID == qid` compare + GetWorldPosFromMapPos with the PLAYER's
    -- map id, throwing away the entry's own q.mapID -- the exact bug
    -- quest_engine.lua's POI reader was already fixed for. MEASURED on this
    -- client (MD/classic_beta/captures/questing.md): quest 61 "Shipment to
    -- Stormwind" reports mapID 1453 while the player stands on 1429, and each
    -- entry "must be converted on THAT map, not the player's".
    --
    -- The consequence was not a nil, which is what made it expensive: it
    -- produced a plausible-looking point in the CURRENT zone, _nearestByPoi
    -- returned whichever NPC was nearest that fake point, and FindGiver
    -- therefore returned non-nil -- so _doTurnIn's travel-to-POI fallback was
    -- never reached and the bot walked to the wrong NPC and soft-interacted it
    -- forever, with no anti-wedge on TURNIN.
    --
    -- AA.QuestState:ObjectiveArea launders every read and converts on the
    -- entry's own map. It existed and was uncalled, which is how the two copies
    -- drifted apart in the first place.
    local QS = AA.QuestState
    if not (QS and QS.ObjectiveArea) then return nil end
    local okA, area = pcall(function() return QS:ObjectiveArea(qid) end)
    if not (okA and type(area) == "table" and area.wx and area.wy) then return nil end
    local wx, wy = area.wx, area.wy
    local now = nowSecs()
    -- Too far for any tracked unit to be standing on the pin: see
    -- GIVER_SCAN_MAX_YD. The audition state is still touched (so a long walk
    -- does not age it out differently than before) and its clock cleared, which
    -- is what the full scan does for a candidate we are not standing at.
    local far = playerDist2(wx, wy)
    if far and far > QuestInteraction.GIVER_SCAN_MAX_YD then
        local stFar = self:_giverTryState(qid, now)
        stFar.since = nil
        self:_scanSay(qid, now, "far", "",
            "giver scan for %s: the POI is %.0fyd away (> %d), so no tracked unit can be "
            .. "standing on it. Not scanning, travelling to the POI instead",
            tostring(qid), far, QuestInteraction.GIVER_SCAN_MAX_YD)
        return nil
    end
    -- gather candidate units with world positions, then pick nearest the POI
    local OM = AA.ObjectManager
    if not OM then return nil end
    local units = {}
    -- A LIVING NPC THE CLIENT DRAWS AS DEAD (2026-10-20, Heglan Shadeeye, the
    -- wounded scout of A Missing Hand): UnitIsDeadOrGhost answers true, so the
    -- object manager files him under "dead" and never under "units" -- while
    -- UnitIsDead(pointer) answers FALSE. Such a unit is a candidate; a real
    -- corpse (UnitIsDead true, or unreadable) is not. See _aliveButDrawnDead.
    local pool, rejected = {}, {}
    for _, u in ipairs(OM:List("units")) do pool[#pool + 1] = u end
    pcall(function()
        for _, u in ipairs(OM:List("dead") or {}) do
            if QuestInteraction._aliveButDrawnDead(u) then pool[#pool + 1] = u end
        end
    end)
    for _, u in ipairs(pool) do
        pcall(function()
            local nm = unwrap(u.name)
            local px, py = u.position()
            -- === REJECT WHAT THE CLIENT ALREADY CALLS AN ENEMY ==========
            --
            -- _isGiverCandidate below tests NAMES only -- a hardcoded English
            -- list of retail starter-zone fauna ("Murloc", "Crab", ...), none of
            -- which occurs in Durotar, Elwynn or Mulgore where the Forever 1-22
            -- guides run. So every hostile mob and ambient critter in range
            -- stayed a giver candidate and the pick was purely "nearest the
            -- POI". This is the house rule: never match on a NAME where a flag
            -- exists.
            --
            -- `hostile` is an indexed engine trait (objects.lua's
            -- handlers.hostile -> UnitCanAttack + reaction), reached through
            -- __index, never rawget. A NIL IS A QUESTION: only an explicit true
            -- excludes, so a build that does not answer behaves as before.
            local hostile = u.hostile
            -- === AND A CORPSE IS NEVER A QUEST GIVER ====================
            --
            -- `hostile` does NOT cover this: it is UnitCanAttack + reaction
            -- (objects.lua:4361), and UnitCanAttack answers FALSE for a dead
            -- unit -- so the freshly-killed mob lying on the turn-in pin was a
            -- giver candidate, won on proximity, and _doTurnIn then stood over
            -- a corpse until the ~16 s ladder blacklisted the quest.
            --
            -- `dead` is the client's own answer (objects.lua:895 ->
            -- UnitIsDeadOrGhost, laundered in the engine env by
            -- Taint.Install, and objects.lua's "single" cache stores
            -- `result or false` so it is a plain boolean, never a secret).
            -- A NIL IS A QUESTION: only an explicit true excludes.
            --
            -- DO NOT "improve" this to hp == 0. The handle form of UnitHealth
            -- unwraps to a plausible ZERO for a LIVE unit on this build
            -- (taint.lua:144), so an hp test would exclude every candidate
            -- including the real giver, and look like "no giver in range".
            local dead = u.dead
            if dead == true and QuestInteraction._aliveButDrawnDead(u) then dead = false end
            -- And never another player or a pet: see _isPlayerOrPet.
            local isPP = QuestInteraction._isPlayerOrPet(u)
            if type(nm) == "string" and px and (hostile == true or dead == true or isPP)
                and (px - wx) ^ 2 + (py - wy) ^ 2 <= QuestInteraction.GIVER_POI_MAX ^ 2 then
                -- Standing on the pin and thrown out by a flag: remembered so a
                -- miss can NAME it (see the Warn after the pick).
                local gR
                pcall(function() gR = unwrap(u.guid) end)
                rejected[#rejected + 1] = ("%s [%s] hostile=%s dead=%s playerOrPet=%s"):format(
                    nm, tostring(gR), tostring(hostile), tostring(dead), tostring(isPP))
            end
            if type(nm) == "string" and px and hostile ~= true and dead ~= true
                and not isPP then
                -- KEY, for the audition rotation: guid identifies the SPAWN, so
                -- two same-named guards are auditioned separately; the name is
                -- the fallback and is never nil here (it is a string by the test
                -- above), so a candidate always has a key to be remembered by.
                local g
                pcall(function() g = unwrap(u.guid) end)
                local key = (type(g) == "string" and g ~= "" and g) or ("name:" .. nm)
                units[#units + 1] = { name = nm, x = px, y = py, obj = u, key = key }
            end
        end)
    end
    -- THE QUEST'S OWN FINISHER OUTRANKS THE NEAREST NPC (live 2026-11-08, 805
    -- "Report to Sen'jin Village": Master Gadrin finishes it, Master Vornal stands
    -- 12 yd from him and was nearer the pin, so the bot spoke to Vornal for ever).
    -- The claims data names the finisher; a living unit of that name wins.
    local fin = QuestInteraction._finisherUnit(qid, units, exclude)
    if fin then return fin.obj end
    local poi = { x = wx, y = wy }
    local st = self:_giverTryState(qid, now)
    local pick, pd = QuestInteraction._nearestByPoi(units, poi, exclude, st.tried)
    if not pick and next(st.tried) ~= nil then
        -- === ONE PASS OF AUDITIONS, THEN STOP ROTATING ==================
        --
        -- Everybody in range has had their turn and the quest still has not
        -- been handed in, so the fault is not the pick: rotating forever would
        -- swap a recoverable blacklist for an unrecoverable loop, because every
        -- hop re-bases quest_engine's ladder and the quest would then NEVER be
        -- skipped. Forget the auditions, stop rotating, and let the ladder reach
        -- its verdict the way it did before -- with this line in the log naming
        -- every NPC that was tried, which is what was missing.
        AA.Log:Warn("QuestInteraction",
            "giver scan for %s: every candidate in range has been tried without the turn-in "
            .. "completing. No longer rotating; the turn-in ladder decides from here",
            tostring(qid))
        st.tried, st.spent, st.key, st.since = {}, true, nil, nil
        pick, pd = QuestInteraction._nearestByPoi(units, poi, exclude)
    end
    self:_scanSay(qid, now, "pick", pick and tostring(pick.name) or "NONE",
        "giver scan for %s: %d candidate(s), picked %s at %.0fyd from the POI",
        tostring(qid), #units, pick and tostring(pick.name) or "NONE", pd or -1)
    -- === A PICK FAR FROM THE PIN IS NOT THE GIVER =======================
    --
    -- _nearestByPoi compares only RELATIVE distances and returns the best at ANY
    -- range, and nothing thresholded it. So the real giver 300 yd away is
    -- outside the object manager's plateau and absent from the list entirely,
    -- while a wandering NPC 120 yd from the POI is present and wins -- which
    -- made quest_engine's travel-to-POI block (written specifically for "no
    -- giver in range") dead code, and _doTurnIn navigated to the wrong NPC and
    -- soft-interacted it every tick, returning true regardless.
    --
    -- Returning nil here is what lets that travel path run.
    if not pick then
        -- Only on a miss, so this costs nothing in the normal case: say which
        -- candidates the name list threw away. A giver excluded by a hardcoded
        -- English substring is otherwise indistinguishable from no giver at all.
        for i = 1, #units do
            local okC, why = QuestInteraction._isGiverCandidate(units[i].name, exclude)
            if not okC and why then
                self:_scanSay(qid, now, "excluded:" .. tostring(units[i].name), why,
                    "giver scan for %s: excluded %s (%s)",
                    tostring(qid), tostring(units[i].name), why)
            end
        end
    end
    -- === THE AUDITION CLOCK =============================================
    --
    -- Only while STANDING AT the candidate (see GIVER_TRY_SECS above): the clock
    -- is reset by being anywhere else, so the long walk in never spends it.
    -- Returning nil on the tick a candidate is dropped is deliberate -- it sends
    -- the caller to its travel-to-POI branch for one tick, which is movement, and
    -- movement is what re-bases the turn-in ladder; the next tick offers the
    -- next-nearest candidate because its key is now in st.tried.
    if pick and now and not st.spent then
        if st.key ~= pick.key then st.key, st.since = pick.key, nil end
        local d = playerDist2(pick.x, pick.y)
        if d and d <= QuestInteraction.GIVER_ARRIVED_YD then
            if not st.since then
                st.since = now
            else
                local waited = now - st.since
                if waited >= QuestInteraction.GIVER_TRY_SECS then
                    st.tried[pick.key] = true
                    st.key, st.since = nil, nil
                    AA.Log:Debug("QuestInteraction",
                        "giver scan for %s: stood at %s for %.0fs with no turn-in, so it is probably "
                        .. "not the giver. Trying the next candidate instead",
                        tostring(qid), tostring(pick.name), waited)
                    return nil
                end
            end
        else
            -- Not there yet (or we cannot read where we are): walking toward a
            -- giver is progress, so the audition has not started.
            st.since = nil
        end
    end
    -- === A MISS HAS TO SAY WHAT STOOD ON THE PIN ========================
    --
    -- Tester, build 1.24.18, quest 91733 'Downstream': the bot never handed in
    -- to an NPC that was standing still on the pin, and the Debug lines above
    -- are off in a tester's log. When no giver was found (or the pick is not on
    -- the pin) say, at Warn and once per GIVER_WARN_SECS, which units WERE on the
    -- pin and which flag threw them out, and what the nearest candidate was.
    if warn == true and ((not pick) or (pd and pd > QuestInteraction.GIVER_POI_MAX)) then
        local kW = AA.UnwrapNum and AA.UnwrapNum(qid) or nil
        if kW == nil then kW = "?" end
        self._warnAt = self._warnAt or {}
        local lastW = self._warnAt[kW]
        if now == nil or lastW == nil or (now - lastW) >= QuestInteraction.GIVER_WARN_SECS then
            self._warnAt[kW] = now or 0
            AA.Log:Warn("QuestInteraction",
                "giver scan for %s found no giver on the pin: %d candidate(s), nearest %s at %.0fyd; "
                .. "%d unit(s) on the pin thrown out by a flag: %s",
                tostring(qid), #units, pick and tostring(pick.name) or "NONE", pd or -1,
                #rejected, #rejected > 0 and table.concat(rejected, "; ", 1, math.min(#rejected, 4)) or "none")
        end
    end
    if pick and pd and pd > QuestInteraction.GIVER_POI_MAX then
        self:_scanSay(qid, now, "notgiver", tostring(pick.name),
            "giver scan for %s: nearest candidate %s is %.0fyd from the POI (> %d), so it is "
            .. "not the giver. Travelling to the POI instead",
            tostring(qid), tostring(pick.name), pd, QuestInteraction.GIVER_POI_MAX)
        return nil
    end
    return pick and pick.obj or nil
end

-- === THE CLASSIC QUEST DIALOG -- DRIVE IT, DO NOT JUST OPEN IT ==========
--
-- MEASURED LIVE, classic_beta 2026-09-24, on a bot that had been stuck for
-- minutes firing ObjectInteract 2.5x/second at a giver 1.3 yd away:
--
--   QuestFrame              shown = TRUE
--   QuestFrameProgressPanel shown = TRUE
--   GetQuestID()            = 99127      IsQuestCompletable() = true
--   GetNumQuestChoices()    = 3
--
-- THIS FLATLY CONTRADICTS FACT 1 AT THE TOP OF THIS FILE on classic. There it
-- says the soft interact "NEVER opens a readable gossip/quest frame" and
-- auto-completes -- true on RETAIL, where it was measured. On classic the
-- interact OPENS THE DIALOG and stops: the frame sits on the Progress page
-- waiting for Continue, and re-interacting just re-opens the same page
-- forever. That is the whole stuck loop.
--
-- CompleteQuest() was called through the bridge on the stuck quest and it
-- worked -- pcall ok, frame closed, IsQuestFlaggedCompleted(99127) became
-- true. That settles the scouting doc's "single largest open question"
-- (MD/classic_beta/captures/questing.md): these ARE callable under taint,
-- despite not being in the unlocker's `protected` table.
--
-- === FIVE FRAMES, IN ONE FIXED ORDER ====================================
--
-- GossipFrame -> Reward -> Progress -> Detail -> Greeting. The order is the
-- claim, so it is worth stating why each step sits where it does:
--
--  * GOSSIP FIRST, because it is the one frame that is not part of QuestFrame
--    at all and the one that was MISSING ENTIRELY. There was no C_GossipInfo
--    reference anywhere on the quest path, so a giver who is also a vendor, an
--    innkeeper or a flight master opens GossipFrame instead of QuestFrame, this
--    function fell out of the bottom returning a bare `false`, and the caller
--    re-interacted forever -- the same 2.5 Hz loop as above, from a different
--    frame. MEASURED PRESENT on this build (captures/api-capture.md:3706,
--    20 members): GetActiveQuests, GetAvailableQuests, SelectActiveQuest,
--    SelectAvailableQuest, GetOptions, SelectOption, CloseGossip.
--  * REWARD BEFORE PROGRESS, because it is the most advanced state and the only
--    one that can finish the quest; checking it first also means a CompleteQuest
--    that already fired does not get re-fired.
--  * GREETING LAST, because a multi-quest page is a CHOICE, and the other four
--    frames are already about one specific quest.
--
-- === WHAT THE TWO RETURNS MEAN ==========================================
--
-- advanced, panelUp.
--
--   advanced = a button was pressed AND THE DIALOG ACTUALLY MOVED ON. Not "the
--              pcall did not throw", which is all the old version knew: every
--              one of these calls returns nothing, so a successful pcall on
--              AcceptQuest and a successful pcall on a call the server quietly
--              ignored are the same value. See QuestInteraction:_press.
--   panelUp  = a panel IS up that we could not act on, so the CALLER's stall
--              counter governs it (QuestEngine closes the frame after
--              DIALOG_STALL_TICKS). Returning a bare `false` here is what made
--              that escape structurally unreachable for the greeting page --
--              panelUp was nil, the engine reset its stall counter, and
--              CloseQuest never fired.
--
-- === wantQid ============================================================
--
-- OPTIONAL. nil means "whatever is in front of us". A number means "only act on
-- this quest id", and then:
--
--   *** NEVER PRESS AN IRREVERSIBLE BUTTON ON A DIFFERENT QUEST ID. ***
--
-- AcceptQuest and GetQuestReward cannot be undone. Both are gated on the page's
-- OWN id (GetQuestID, or the gossip entry's questID) matching, and an id that
-- cannot be READ is not a match -- this is the one place in this file that fails
-- CLOSED, because the alternative spends something. Selecting an entry is a
-- different matter: it only opens a page, so it is allowed to be a probe.
--
-- Every branch keys on an ID. Not one of them reads a title: the greeting and
-- gossip pages offer localised prose, and the house rule is never to match on a
-- name where an id exists.

-- Ticks to wait for a press we could not see land. AcceptQuest, CompleteQuest,
-- GetQuestReward and both gossip selections are SERVER ROUND TRIPS: the frame
-- does not move on inside the call, so "did it work" can only be answered by
-- looking at the frame again on a LATER tick. At the engine's ~2.5 Hz this is a
-- bit over a second, comfortably inside the caller's DIALOG_STALL_TICKS (10).
QuestInteraction.PRESS_CONFIRM_TICKS = 4

-- Ticks to wait for the item cache before taking a reward anyway. See
-- _rewardStep: the first sight of a choice reward is ALWAYS cold.
QuestInteraction.REWARD_CACHE_TICKS = 8

-- Ticks of an un-actionable GossipFrame before we close it OURSELVES. The
-- caller's stall escape is CloseQuest, which does nothing whatsoever to a gossip
-- frame -- only C_GossipInfo.CloseGossip closes one, and this file is the only
-- place that knows C_GossipInfo exists.
QuestInteraction.GOSSIP_GIVEUP_TICKS = 6

-- The five frames, in resolution order. Also the fingerprint's field order.
local DIALOG_FRAMES = {
    "GossipFrame", "QuestFrameRewardPanel", "QuestFrameProgressPanel",
    "QuestFrameDetailPanel", "QuestFrameGreetingPanel",
}

local function isShown(name)
    local f = AA.Host[name]
    local ok, v = pcall(function() return f and f:IsShown() end)
    return (ok and v) and true or false
end

-- A QuestFrame panel only counts while QuestFrame itself is up. IsShown() is a
-- frame's OWN flag, not effective visibility, so QuestFrameProgressPanel can
-- answer true under a hidden parent -- which is why the original gated on
-- QuestFrame before looking at any panel. QuestFrame absent entirely is NOT a
-- reason to refuse: on such a build the panel lookup answers false anyway, and a
-- nil is a question.
local function questPanel(name)
    if QuestFrame and not isShown("QuestFrame") then return false end
    return isShown(name)
end

-- The quest id THE OPEN PAGE is about, or nil.
--
-- GetQuestID answers 0 for "no quest open", and 0 is an ANSWER OF NO
-- INFORMATION, not quest zero. It must never reach a comparison against a
-- wanted id, so it comes back as nil and the caller's `qid ~= wantQid` refuses.
local function frameQid()
    local id
    pcall(function() if GetQuestID then id = AA.UnwrapNum(GetQuestID()) end end)
    if id == 0 then return nil end
    return id
end

-- The quest the open ACCEPT page (QuestFrameDetailPanel) offers, or nil when
-- no such page is up or its id cannot be read. A read only: the engine uses it
-- to decide whether the guide wants that quest (QuestEngine:_guideWantsAccept)
-- and then hands the id to AdvanceDialog, whose own id check does the press.
function QuestInteraction:OfferedQuestID()
    if not questPanel("QuestFrameDetailPanel") then return nil end
    return frameQid()
end

-- A cheap fingerprint of "which page is up, about which quest". Two reads of
-- this either side of a press are how `advanced` is answered honestly.
local function dialogSig()
    local parts = {}
    for i = 1, #DIALOG_FRAMES do parts[i] = isShown(DIALOG_FRAMES[i]) and "1" or "0" end
    parts[#parts + 1] = tostring(frameQid())
    return table.concat(parts, ":")
end

local function anyPanel()
    if isShown("GossipFrame") then return true end
    for i = 2, #DIALOG_FRAMES do
        if questPanel(DIALOG_FRAMES[i]) then return true end
    end
    return false
end

-- === THE ITEM CACHE IS COLD THE FIRST TIME, EVERY TIME ==================
-- (see _rewardStep for why these three exist)

-- The itemID behind reward choice i. The LINK is the reliable source -- an item
-- link carries the id in its own text -- and GetQuestItemInfo's 6th return is
-- the fallback. nil when neither answers, which _rewardStep treats as uncached.
local function choiceItemId(i)
    local id
    pcall(function()
        local link = unwrap(GetQuestItemLink and GetQuestItemLink("choice", i))
        if type(link) == "string" then id = tonumber(link:match("item:(%d+)")) end
    end)
    if type(id) == "number" then return id end
    pcall(function()
        if GetQuestItemInfo then id = AA.UnwrapNum((select(6, GetQuestItemInfo("choice", i)))) end
    end)
    return id
end

local function requestItemData(ids, n)
    local CI = C_Item
    if not (CI and CI.RequestLoadItemDataByID) then return end
    for i = 1, n do
        if type(ids[i]) == "number" then pcall(CI.RequestLoadItemDataByID, ids[i]) end
    end
end

-- How many of the n choices the client still cannot describe.
--
-- An id we could not read, or a cache question we cannot ASK, counts as
-- UNCACHED -- deliberately the pessimistic answer here, and the one place in
-- this file that does not fail open, because the wait is BOUNDED
-- (REWARD_CACHE_TICKS). Progress is guaranteed either way; pressing early on an
-- irreversible choice is not recoverable.
local function uncachedCount(ids, n)
    local CI = C_Item
    local miss = 0
    for i = 1, n do
        local id = ids[i]
        local ok, v = false, nil
        if type(id) == "number" and CI and CI.IsItemDataCachedByID then
            ok, v = pcall(CI.IsItemDataCachedByID, id)
        end
        if not (ok and unwrap(v) == true) then miss = miss + 1 end
    end
    return miss
end

-- Press ONE button and answer whether THE DIALOG MOVED ON -- never whether the
-- pcall succeeded. `arg` is the argument FORM used (gossip selections only, see
-- _gossipSelect); it is remembered on a confirmed press so the form is learned
-- once rather than guessed at forever.
function QuestInteraction:_press(what, arg, fn, ...)
    if type(fn) ~= "function" then
        AA.Log:Debug("QuestInteraction", "%s: that call is not present on this build", what)
        return false
    end
    -- === A PERSON DOES NOT PRESS ON THE FRAME THE WINDOW OPENS (Forever) ===
    -- classic_beta only (Humanise:InteractDelay is 0 elsewhere). The first call
    -- for a button starts a hold and presses nothing; the same button on a later
    -- tick, once the hold has run out, is pressed. Nothing sleeps -- the 2.5 Hz
    -- tick is the timer. QuestInteraction:HumanHolding() lets the caller keep its
    -- dialog-stall counter from reading the hold as "nothing to press".
    local H = AA.Humanise
    local tnow = nowSecs()
    if H and H.InteractDelay and tnow then
        local h = self._humanHold
        if h and (h.what ~= what or (tnow - h.seen) > 3) then h = nil end
        if not h then
            local reading = what:find("gossip", 1, true) or what:find("greeting", 1, true)
                or what:find("AcceptQuest", 1, true)
            local d = H:InteractDelay(reading and true or false)
            if d > 0 then
                h = { what = what, due = tnow + d, seen = tnow }
                self._humanHold = h
                AA.Log:Debug("QuestInteraction", "%s: human pause %.1fs before pressing", what, d)
            end
        end
        if h then
            h.seen = tnow
            if tnow < h.due then return false end
            self._humanHold = nil
        end
    end
    local before = dialogSig()
    if not pcall(fn, ...) then
        AA.Log:Debug("QuestInteraction", "%s: refused (threw)", what)
        return false
    end
    if dialogSig() ~= before then
        self._pending = nil
        AA.Log:Debug("QuestInteraction", "%s: pressed, the dialog moved on", what)
        return true
    end
    -- Nothing visible YET, which is the normal case: these are server round
    -- trips. Record it so (a) the next tick can confirm it by looking at the
    -- frame, and (b) NOTHING presses the same button again at 2.5 Hz while the
    -- server answers -- a second AcceptQuest is precisely the irreversible
    -- action this file is careful about.
    self._pending = { what = what, sig = before, arg = arg, ticks = 0 }
    AA.Log:Debug("QuestInteraction", "%s: pressed, waiting for the frame to move", what)
    return false
end

-- Laundered view of a C_GossipInfo quest list: { index, qid, complete }.
-- index is the entry's position, qid its questID; both are needed because which
-- of the two SelectActiveQuest wants is not settled on this build (see
-- _gossipSelect).
function QuestInteraction:_gossipQuests(fn)
    local out = {}
    if type(fn) ~= "function" then return out end
    local list
    pcall(function() list = fn() end)
    if type(list) ~= "table" then return out end
    -- The WHOLE walk is guarded: a length or a compare on a secret throws, and
    -- one unreadable entry must not cost us the readable ones before it.
    pcall(function()
        for i = 1, #list do
            local e = list[i]
            if type(e) == "table" then
                local qid, done
                pcall(function() qid = AA.UnwrapNum(e.questID) end)
                pcall(function() done = unwrap(e.isComplete) end)
                out[#out + 1] = { index = i, qid = qid, complete = (done == true) }
            end
        end
    end)
    return out
end

-- Is this active gossip entry worth opening -- i.e. can it be handed in?
-- A NIL IS A QUESTION: isComplete unreadable is not "no". The quest LOG answers
-- the same question and needs no frame at all, so it is the second opinion.
function QuestInteraction:_activeReady(e)
    if e.complete then return true end
    if e.qid and self:ReadyForTurnIn(e.qid) then return true end
    return false
end

-- === WHICH ARGUMENT DOES C_GossipInfo.SelectActiveQuest TAKE? ===========
--
-- Both forms are real: the pre-10.0 GossipFrame passed the BUTTON INDEX, the
-- rewritten one passes info.questID. This build carries SelectOptionByIndex and
-- GetOptionUIWidgetSetsAndTypesByOptionID, which are 10.x-era names and so
-- suggest the questID form -- but "suggests" is not a measurement, and it was
-- not tested live because testing it selects a real quest on the owner's
-- character.
--
-- It does not need to be guessed at. BOTH FORMS ARE PLAIN NUMBERS, so neither
-- can hurt the client -- the house rule is about tables and `false` reaching a
-- native -- and a wrong one selects NOTHING: a questID is never a valid entry
-- index, and index 1 is never a real questID. So: try one form, and when the
-- frame has not moved after PRESS_CONFIRM_TICKS try the other, then REMEMBER
-- which worked (AdvanceDialog's confirm arm sets _selectArg). One wasted round
-- trip per session, and a measurement instead of a belief.
--
-- And a selection is REVERSIBLE in any case: it opens a page, it does not
-- accept anything. The irreversible press is gated on the id of the page that
-- then opens.
-- True while a humanised pause (see _press) is running: the dialog is up and
-- nothing is pressed ON PURPOSE, so the caller must not count it as a stall.
function QuestInteraction:HumanHolding()
    local h = self._humanHold
    local t = nowSecs()
    return (h and t and t < h.due + 3) and true or false
end

function QuestInteraction:_gossipSelect(fn, what, qid, index)
    local arg, form
    if self._selectArg == "index" or qid == nil then
        arg, form = index, "index"
    elseif self._selectArg == "qid" or (self._selectFlip or 0) % 2 == 0 then
        arg, form = qid, "qid"
    else
        arg, form = index, "index"
    end
    return self:_press(string.format("%s: Select by %s (%s)", what, form, tostring(arg)),
        form, fn, arg)
end

-- === WHAT A NIL `wantQid` MEANS ==========================================
--
-- IT MEANS "WE ARE NOT HERE FOR A QUEST". It used to mean the opposite -- every
-- branch read `wantQid == nil or <it matches>`, so nil matched EVERYTHING and
-- the bot pressed AcceptQuest on whatever was in front of it.
--
-- Found by the 2026-09-27 review team and CONFIRMED in two independent lanes,
-- then checked by hand. The engine passes nil on every tick whose state is not
-- TURNIN (quest_engine.lua: `local wantQid = (self._state == "TURNIN") and
-- self._doneFor or nil`), which is nearly every tick. So any gossip or detail
-- frame that happened to be open -- one the operator opened, one left over from
-- a turn-in chain, one a POI-picked giver put there -- got a quest accepted or
-- handed in that nothing had asked for.
--
-- The detail-panel guard was written for exactly this and could not fire: it
-- reads `if wantQid and qid ~= wantQid`, which is FALSE when wantQid is nil, so
-- it fell straight through to AcceptQuest -- four lines under its own comment
-- saying "*** AcceptQuest CANNOT BE UNDONE. *** This is the branch the safety
-- rule is about".
--
-- ACCEPTING IS NOT OURS TO DO YET. The engine has no PICKUP state at all
-- (_decide emits only WORK, TURNIN and IDLE), so there is currently no caller
-- that legitimately wants "accept anything". When one arrives it must say so
-- AT THE CALL SITE by passing QuestInteraction.ANY -- a value nothing produces
-- by accident, unlike nil, which is what any missing argument produces.
QuestInteraction.ANY = "__aa_any_quest__"

-- Which non-quest errand owns an open gossip menu right now, or nil:
--   AA.Interact busy                 -> its errand is mid click / mid confirm
--   the route's errand episode       -> between Interact's report and the window
--   the route standing on such a step -> the errand starts on its next tick
local SERVICE_KINDS = { train = true, vendor = true, innkeeper = true, flightpoint = true }
-- How long a quest-engine gossip talk (QuestEngine._gossipTalk) holds the menu.
QuestInteraction.TALK_HOLD_SECS = 10
function QuestInteraction:_serviceHold()
    local hold
    pcall(function()
        local I = AA.Interact
        if I and I._busy then hold = "interact"; return end
        local QE = AA.QuestEngine
        if type(QE) ~= "table" then return end
        local ep = QE._routeSvc
        if type(ep) == "table" and SERVICE_KINDS[ep.kind] then hold = ep.kind; return end
        -- The engine opened this menu to press a gossip option of a friendly
        -- target (QuestEngine:_talkTarget, "Listen to Halaan Hawk-Eye", 94414):
        -- it is that talk's while the press is pending or just made.
        local gt = QE._gossipTalk
        local tn = nowSecs()
        if type(gt) == "table" and type(gt.at) == "number" and tn and (tn - gt.at) <= QuestInteraction.TALK_HOLD_SECS then
            hold = "gossip talk"; return
        end
        -- ...and so is the ROUTE's conversation (QuestEngine:_routeInteract: a
        -- guide step that says talk to this NPC, Pal 2026-11-22, the Frightened
        -- Paladin's 0-active / 0-available menu closed after six ticks, before
        -- the route's option press 1.5 s after the menu shows): from the moment
        -- it opened the NPC until it has pressed, TALK_HOLD_SECS at most.
        local rt = QE._routeTalk
        if type(rt) == "table" and type(rt.firedAt) == "number" and not rt.pressed
            and tn and (tn - rt.firedAt) <= QuestInteraction.TALK_HOLD_SECS then
            hold = "route talk"; return
        end
        local st = QE._status
        if type(st) == "table" and SERVICE_KINDS[st.routeAction] then hold = st.routeAction end
    end)
    return hold
end

-- Did the bot open the gossip menu up now (a click of ours within
-- OWN_MENU_SECS: QuestInteraction:SoftInteract, or the engine's object click)?
-- Retail: always true -- the empty-menu close is unchanged there. Forever: a
-- menu no click of ours explains is the player's (#120).
QuestInteraction.OWN_MENU_SECS = 10
function QuestInteraction:_ownMenu()
    local retail = true
    pcall(function() retail = not (AA.Flavour ~= nil and AA.Flavour:IsRetail() == false) end)
    if retail then return true end
    local t = nowSecs()
    if not t then return true end   -- no clock: a question, keep the old close
    local win = QuestInteraction.OWN_MENU_SECS
    if type(self._clickAt) == "number" and (t - self._clickAt) <= win then return true end
    local mine = false
    pcall(function()
        local c = AA.QuestEngine and AA.QuestEngine._clicked
        if type(c) == "table" and type(c.at) == "number" and (t - c.at) <= win then mine = true end
    end)
    return mine
end

-- Is `qid` SETTLED, so an empty menu says nothing about it (classic only)?
-- Handed in (flagged completed): settled. In the log: settled for the accept,
-- UNLESS a hand-in is what is owed -- the menu lists it as active, or the log
-- says it is ready -- because the hand-in arm (_turninGivenUp) counts those.
-- Unreadable = not settled (counted as before).
function QuestInteraction:_wantSettled(qid, active)
    local retail = true
    pcall(function() retail = not (AA.Flavour ~= nil and AA.Flavour:IsRetail() == false) end)
    if retail then return false end
    local QS = AA.QuestState
    if type(QS) ~= "table" then return false end
    local done, inLog
    pcall(function() done = QS.FlaggedDone and QS:FlaggedDone(qid) end)
    if done == true then return true end
    pcall(function() inLog = QS.InLog and QS:InLog(qid) end)
    if inLog ~= true then return false end
    for i = 1, #(active or {}) do
        if active[i].qid == qid then return false end
    end
    local ready = false
    pcall(function() ready = self:ReadyForTurnIn(qid) == true end)
    return not ready
end

-- GossipFrame. A turn-in outranks a new accept, so ACTIVE is walked first.
function QuestInteraction:_gossipStep(wantQid)
    local G = C_GossipInfo
    if type(G) ~= "table" then
        -- The frame is up and we have no way to read it. Report the panel so the
        -- caller's stall counter governs rather than re-interacting forever.
        AA.Log:Debug("QuestInteraction", "gossip frame open but C_GossipInfo is absent")
        return false, true
    end

    local active = self:_gossipQuests(G.GetActiveQuests)
    local avail = self:_gossipQuests(G.GetAvailableQuests)

    local anyQuest = (wantQid == QuestInteraction.ANY)
    for i = 1, #active do
        local e = active[i]
        -- THE ACTIVE LOOP KEEPS ITS OLD MEANING, and the asymmetry is
        -- deliberate. This branch only ever selects a quest _activeReady() says
        -- is FINISHED and waiting to be handed in -- work the operator has
        -- already done -- whereas the available loop below starts something new.
        -- The engine's own comment at the AdvanceDialog call site records that
        -- nil is passed "deliberately" so generic pages still advance, and
        -- tools/test_quest_dialog.lua encodes turn-in-with-nil in six scenarios.
        -- Narrowing this too would have broken working turn-ins to fix an
        -- accept bug, which is a trade nobody asked for.
        if (anyQuest or wantQid == nil or e.qid == wantQid) and self:_activeReady(e) then
            self._gossipStall = 0
            return self:_gossipSelect(G.SelectActiveQuest, "gossip active", e.qid, e.index), true
        end
    end

    for i = 1, #avail do
        local e = avail[i]
        -- With a wanted id the entry's OWN id has to be readable and equal.
        -- C_GossipInfo's entries carry questID, so unlike the greeting page
        -- there is nothing to probe here and a blind select would be a guess we
        -- do not have to make.
        if anyQuest or (wantQid ~= nil and e.qid ~= nil and e.qid == wantQid) then
            self._gossipStall = 0
            return self:_gossipSelect(G.SelectAvailableQuest, "gossip available", e.qid, e.index), true
        end
    end

    -- Nothing this quest wants. NOTE WHAT IS DELIBERATELY NOT DONE: the gossip
    -- OPTIONS (GetOptions/SelectOption) are not pressed hunting for a quest.
    -- An option can be a vendor, a taxi flight or a trainer -- one of those
    -- spends the character's money -- and none of them is what the quest engine
    -- asked for. Reading them would be fine; pressing one is not ours to do.
    -- A SERVICE ERRAND'S MENU IS NOT OURS TO CLOSE (2026-10-19, Shikrik):
    -- "gossip frame has nothing for quest nil (0 active, 0 available) after 6
    -- ticks -- closing it" shut the trainer's menu before its training option
    -- was pressed. While a trainer / vendor / innkeeper / flight errand is in
    -- hand the menu belongs to it, and that errand's own clocks bound it.
    local hold = self:_serviceHold()
    if hold then
        self._gossipStall = 0
        AA.Log:Debug("QuestInteraction",
            "gossip frame: %d active, %d available, none for %s. Left to the %s errand",
            #active, #avail, tostring(wantQid), hold)
        return false, true
    end
    -- A MENU THE PLAYER OPENED IS NOT OURS TO CLOSE (Forever, #120, owner
    -- 2026-11-30): the tester opened the Beaten Corpse's menu by hand four
    -- times and each was shut six ticks later ("none actionable for nil"), so
    -- the quest could only be done with the bot paused. No quest wants it and
    -- no click of ours opened it: it is left alone.
    if wantQid == nil and not self:_ownMenu() then
        self._gossipStall = 0
        if not self._humanMenuSaid then
            self._humanMenuSaid = true
            AA.Log:Debug("QuestInteraction", "gossip frame opened by the player (no quest, no click of ours) -- leaving it open")
        end
        return false, true
    end
    self._humanMenuSaid = nil
    -- ONE OPENING OF THIS NPC'S MENU THAT OFFERED NOTHING FOR THIS QUEST
    -- (2026-10-19, Shikrik / quest 1516): counted once per opening, so the
    -- accept arm can stop clicking an NPC that will never offer it.
    -- ...BUT NOT AGAINST A QUEST ALREADY SETTLED (2026-11-10, classic, Sten
    -- Stoutarm): after 233 was accepted his menu re-opened with the NEXT quest
    -- and "offered nothing for quest 233" was counted against a quest in the log.
    if type(wantQid) == "number" and not self._emptyOpen and self:_wantSettled(wantQid, active) then
        self._emptyOpen = true
        AA.Log:Debug("QuestInteraction", "gossip menu has nothing for quest %d, which is already "
            .. "accepted or handed in. Not counted against it", wantQid)
    end
    if type(wantQid) == "number" and not self._emptyOpen then
        self._emptyOpen = true
        local who
        pcall(function()
            local v = unwrap(UnitName and UnitName("npc"))
            if type(v) == "string" and v ~= "" then who = v end
        end)
        who = who or self._clickName
        if who then
            self._nothingOffered = self._nothingOffered or {}
            local key = wantQid .. "@" .. who
            self._nothingOffered[key] = (self._nothingOffered[key] or 0) + 1
            AA.Log:Debug("QuestInteraction", "%s's menu offered nothing for quest %d (%d time(s))",
                who, wantQid, self._nothingOffered[key])
            self:_noteSaw(wantQid, ("%s's menu, with nothing for it"):format(who))
        end
    end
    local n = (self._gossipStall or 0) + 1
    self._gossipStall = n
    if n >= QuestInteraction.GOSSIP_GIVEUP_TICKS then
        self._gossipStall = 0
        AA.Log:Warn("QuestInteraction",
            "gossip frame has nothing for quest %s (%d active, %d available) after %d ticks. "
            .. "Closing it; the caller's CloseQuest cannot close a gossip frame",
            tostring(wantQid), #active, #avail, n)
        pcall(function() if G.CloseGossip then G.CloseGossip() end end)
    else
        AA.Log:Debug("QuestInteraction",
            "gossip frame: %d active, %d available, none actionable for %s (tick %d/%d)",
            #active, #avail, tostring(wantQid), n, QuestInteraction.GOSSIP_GIVEUP_TICKS)
    end
    return false, true
end

-- === THE REWARD, IN TWO PHASES ==========================================
--
-- The decision and the press used to happen on the SAME TICK, and that made the
-- policy below (ChooseReward) dead on arrival for the case it exists for: the
-- first time a character sees a reward, the client has never loaded those items,
-- so ilvl, equipSlot and the vendor price all read nil, every choice scores
-- nothing, and ChooseReward falls through to "take choice 1" -- on an action that
-- cannot be undone. It would then be warm for the SECOND character to see the
-- same quest, which is the worst possible shape for a bug: it works when you
-- test it twice.
--
-- So: on first sight, collect each choice's itemID, ask the client to load them
-- (C_Item.RequestLoadItemDataByID) and press NOTHING. Press only once
-- C_Item.IsItemDataCachedByID answers true for every choice -- or after
-- REWARD_CACHE_TICKS, so a quest can never be wedged by an item that will not
-- load. ChooseReward logs what it scored either way, so a degraded decision is
-- visible in the log rather than inferred.
function QuestInteraction:_rewardStep(wantQid)
    local qid = frameQid()
    -- *** GetQuestReward CANNOT BE UNDONE. *** Unreadable is not a match.
    --
    -- ANY DOES NOT REACH HERE AS A LICENCE. It is the opt-in for ACCEPTING a
    -- quest, and accepting is recoverable -- a quest can be abandoned. Taking a
    -- reward cannot be undone and picks one item over another, so the sentinel
    -- is deliberately NOT extended to it: a reward still needs a real quest id.
    -- Widening one opt-in to cover a second, harsher irreversible action is the
    -- kind of quiet scope creep this file's warnings exist to prevent.
    --
    -- The format is %s, not %d: wantQid is a STRING when it is ANY, and
    -- string.format("%d", "...") throws -- inside the one function whose whole
    -- job is to be careful about an irreversible press.
    if wantQid == QuestInteraction.ANY then
        AA.Log:Warn("QuestInteraction",
            "reward panel for quest %s, but only 'accept anything' was authorised, so "
            .. "no reward was taken. A reward needs the actual quest id.", tostring(qid))
        return false, true
    end
    -- The one other quest whose reward may be taken: the finished quest whose
    -- hand-in this NPC opened by itself, licensed on its progress page below.
    local by = self._bystander
    if by and qid ~= nil and by.qid == qid and GetTime and (GetTime() - by.at) <= QuestInteraction.BYSTANDER_SECS then
        wantQid = qid
    end
    if wantQid and qid ~= wantQid then
        AA.Log:Warn("QuestInteraction",
            "reward panel is quest %s, not the wanted %s. Taking no reward and reporting the panel",
            tostring(qid), tostring(wantQid))
        return false, true
    end

    local n = 0
    pcall(function() if GetNumQuestChoices then n = AA.UnwrapNum(GetNumQuestChoices()) or 0 end end)

    if n > 1 then
        local w = self._rewardWait
        if not (w and w.qid == qid and w.n == n) then
            w = { qid = qid, n = n, ids = {}, ticks = 0 }
            for i = 1, n do w.ids[i] = choiceItemId(i) end
            requestItemData(w.ids, n)
            self._rewardWait = w
            AA.Log:Debug("QuestInteraction",
                "reward panel (quest %s): %d choices, %d not yet cached. Requested item data, "
                .. "pressing nothing this tick", tostring(qid), n, uncachedCount(w.ids, n))
            return false, true
        end
        w.ticks = w.ticks + 1
        local miss = uncachedCount(w.ids, n)
        if miss > 0 and w.ticks < QuestInteraction.REWARD_CACHE_TICKS then
            AA.Log:Debug("QuestInteraction",
                "reward panel: %d of %d choices still uncached (tick %d/%d), still not pressing",
                miss, n, w.ticks, QuestInteraction.REWARD_CACHE_TICKS)
            return false, true
        end
        if miss > 0 then
            AA.Log:Warn("QuestInteraction",
                "reward panel: %d of %d choices never cached after %d ticks. Deciding on what the "
                .. "client will tell us", miss, n, w.ticks)
        end
    end

    -- === A FULL BAG REFUSES THE REWARD (owner, 2026-11-05) ===============
    -- "Team cant hand in a quest because inventory is full": Skirmish at Echo
    -- Ridge sat at the giver, GetQuestReward(2) pressed and "confirmed" over and
    -- over, the item never delivered, the bot re-interacting every 0.4 s. The
    -- hand-in carries an item (a choice or a fixed reward) and there is not one
    -- free slot, so one junk item is destroyed first -- the same helper looting
    -- uses to make room for a quest item. Bounded to MAKE_ROOM_TRIES per quest; a
    -- bag that cannot be read (Looting answers 99) is not "full", and with
    -- nothing destroyable the press is made anyway, as before.
    if self:_makeRewardRoom(qid) then return false, true end

    local idx = self:ChooseReward()
    self._rewardWait = nil
    return self:_press(string.format("reward panel: GetQuestReward(%d)", idx), nil,
        GetQuestReward, idx), true
end

QuestInteraction.MAKE_ROOM_TRIES = 2

-- true when it destroyed an item this tick (the caller presses nothing and the
-- next tick sees the free slot); false when there is nothing to do or nothing to
-- destroy.
function QuestInteraction:_makeRewardRoom(qid)
    local items = 0
    pcall(function()
        local nc = GetNumQuestChoices and AA.UnwrapNum(GetNumQuestChoices()) or 0
        local nr = GetNumQuestRewards and AA.UnwrapNum(GetNumQuestRewards()) or 0
        items = (nc or 0) + (nr or 0)
    end)
    if items <= 0 then return false end
    return self:_makeRoom(qid, "the reward for")
end

-- An ACCEPT can hand an item over too (the letter "Report to Goldshire" gives),
-- and the client refuses the accept with the bags full: the page "moves on", the
-- quest never reaches the log, and the giver is opened again every tick (Team,
-- 2026-11-05). The page does not say which quests carry an item, so a bag with
-- no free slot at all gets one slot made, bounded like the reward.
function QuestInteraction:_makeAcceptRoom(qid)
    return self:_makeRoom(qid, "accepting")
end

function QuestInteraction:_makeRoom(qid, what)
    local free
    pcall(function() free = AA.Looting and AA.Looting.FreeBagSlots and AA.Looting:FreeBagSlots() end)
    if type(free) ~= "number" or free ~= 0 then return false end
    local D = AA.Destroying
    if not (D and D.SacrificeForQuestLoot) then return false end
    self._roomTries = self._roomTries or {}
    local key = tostring(qid) .. ":" .. tostring(what)
    local tries = self._roomTries[key] or 0
    if tries >= QuestInteraction.MAKE_ROOM_TRIES then return false end
    self._roomTries[key] = tries + 1
    local okS, did, why = pcall(function()
        return D:SacrificeForQuestLoot(string.format("%s quest %s", what, tostring(qid)))
    end)
    if okS and did then
        AA.Log:Info("QuestInteraction", "bags full: made room for %s quest %s (%s).",
            what, tostring(qid), tostring(why))
        return true
    end
    AA.Log:Warn("QuestInteraction", "bags full and nothing could be destroyed for %s quest %s (%s); "
        .. "pressing it anyway.", what, tostring(qid), tostring(okS and why or did))
    return false
end

-- === QuestFrameGreetingPanel -- WHAT A MULTI-QUEST GIVER OPENS ==========
--
-- Razor Hill, Goldshire, Kharanos and Sen'jin all open one, so this is the
-- normal shape of the Forever 1-22 route rather than an edge case.
--
-- The two halves of the page are NOT symmetrical, and that asymmetry is the
-- whole design here:
--
--   ACTIVE   -- GetActiveQuestID(i) exists (captures/api-capture.md:497), so
--               this half keys on a real id, and readiness comes from the quest
--               LOG (ReadyForTurnIn), which needs no frame.
--   AVAILABLE -- there is NO id accessor. The capture lists GetAvailableTitle
--               and GetAvailableQuestInfo and no GetAvailableQuestID, and this
--               file does not choose a quest by its localised title. So the
--               available half is a PROBE: SelectAvailableQuest only opens the
--               detail page, the irreversible AcceptQuest on that page is gated
--               on GetQuestID() matching wantQid, and each index is probed at
--               most ONCE per greeting so the probe cannot spin.
function QuestInteraction:_greetingStep(wantQid)
    local nActive, nAvail = 0, 0
    pcall(function() if GetNumActiveQuests then nActive = AA.UnwrapNum(GetNumActiveQuests()) or 0 end end)
    pcall(function() if GetNumAvailableQuests then nAvail = AA.UnwrapNum(GetNumAvailableQuests()) or 0 end end)

    local wantedIsActive = false
    for i = 1, nActive do
        local qid
        pcall(function() if GetActiveQuestID then qid = AA.UnwrapNum(GetActiveQuestID(i)) end end)
        if wantQid == nil or qid == wantQid then
            if qid ~= nil and wantQid ~= nil then wantedIsActive = true end
            -- Only open a turn-in the LOG says is ready: the alternative is a
            -- Progress page the game will refuse, which is a panel nobody can
            -- advance.
            if qid and self:ReadyForTurnIn(qid) then
                AA.Log:Debug("QuestInteraction",
                    "greeting panel: active entry %d is quest %d and ready for turn-in", i, qid)
                return self:_press(string.format("greeting: SelectActiveQuest(%d) [quest %d]", i, qid),
                    nil, SelectActiveQuest, i), true
            end
        end
    end

    if wantedIsActive then
        -- The wanted quest IS on this page but the log does not call it
        -- turnable. Opening it would only produce a Progress page saying the
        -- same thing, so say it here instead.
        AA.Log:Debug("QuestInteraction",
            "greeting panel: quest %d is active here but not ready for turn-in, pressing nothing",
            wantQid)
        return false, true
    end

    -- === NEVER PROBE THE AVAILABLE HALF UNASKED ==========================
    --
    -- The probe below opens an available entry BLIND, because this build exposes
    -- no GetAvailableQuestID (measured 2026-09-26 -- GetActiveQuestID exists,
    -- GetAvailableQuestID is nil). The comment below says the accept is "gated on
    -- the detail page's own id", and that is true ONLY when a wanted id exists:
    -- AdvanceDialog's detail branch tests `if wantQid and qid ~= wantQid`, which
    -- is false when wantQid is nil, so the accept fires.
    --
    -- So with no wanted quest this sequence ACCEPTS A QUEST NOTHING ASKED FOR:
    -- greeting page up -> SelectAvailableQuest(1) -> detail page -> AcceptQuest.
    -- QuestEngine passes nil on every tick that is not a turn-in
    -- (quest_engine.lua, the AdvanceDialog call site), and a giver's greeting page
    -- is still up on the tick after a turn-in completes -- so this is an ordinary
    -- path, not a corner.
    --
    -- The engine has NO PICKUP STATE: it works quests already in the log and never
    -- wants a new one. An accept here is therefore never intentional today. When
    -- pickup is built it will pass a wanted id, the probe will run again, and the
    -- detail page's id check will do the work it was written for.
    --
    -- Found by review, not by a test, because nothing offline had a greeting page
    -- with an available quest and no wanted id.
    if wantQid == nil then
        AA.Log:Debug("QuestInteraction",
            "greeting panel: %d available, but no quest was asked for, pressing nothing "
            .. "(the available half exposes no id, so opening one blind would accept it)",
            nAvail)
        return false, true
    end

    -- === SCAN THE OPTION NAMES, MATCH THEM TO THE WANTED QUEST ============
    -- Owner, 2026-11-10, Mebok Mizzyrix (two quests, bot wants 865 and opened
    -- entry 1 = quest 1069 for ever): "scan the gossip option names and match
    -- them to the quest we are trying to get according to polestar". The pick is
    -- _greetPick: an entry learned to be the wanted quest, then an entry whose
    -- TITLE is the wanted quest's, then the blind probe -- minus every entry a
    -- detail page already proved to be another quest, remembered across the
    -- dialog closing and reopening.
    local tried = self._greetTried
    if not tried then tried = {}; self._greetTried = tried end
    local pick, how = self:_greetPick(wantQid, nAvail, tried)
    if pick then
        tried[pick] = true
        local what = string.format("greeting: SelectAvailableQuest(%d)", pick)
        local pressed = self:_press(what, nil, SelectAvailableQuest, pick)
        -- A humanised hold (see _press) presses NOTHING on its first ticks. The entry
        -- was not opened, so it is not "tried": left marked, the next tick's pick moved
        -- on to the blind probe, then "nothing left", then the dialog was closed and
        -- reopened before the pause could ever run out -- an endless open/close loop.
        local h = self._humanHold
        if not pressed and h and h.what == what then tried[pick] = nil end
        return pressed, true
    end

    AA.Log:Debug("QuestInteraction",
        "greeting panel: %d active, %d available, nothing left to open for %s",
        nActive, nAvail, tostring(wantQid))
    if how == "ruled out" then
        -- Said once per giver and wanted quest, not once per tick.
        local W = QuestInteraction._greetWarned
        if not W then W = {}; QuestInteraction._greetWarned = W end
        local k = tostring(QuestInteraction._greetGiverKey() or "?") .. "|" .. tostring(wantQid)
        local now = QuestInteraction._greetNow()
        if not W[k] or now - W[k] > QuestInteraction.GREET_MEMORY_SECS then
            W[k] = now
            AA.Log:Warn("QuestInteraction",
                "greeting: none of the %d available entries here is quest %s (each was opened "
                .. "and showed another quest). Not offered by this giver; nothing accepted.",
                nAvail, tostring(wantQid))
        end
    end
    return false, true
end

-- === WHICH AVAILABLE ENTRY IS THE WANTED QUEST (2026-11-10) ================
QuestInteraction.GREET_MEMORY_SECS = 600

function QuestInteraction._greetNow()
    local t
    pcall(function() if GetTime then t = AA.UnwrapNum(GetTime()) end end)
    return t or os.time()
end

-- Who is speaking: the GUID when the client gives one, else the name. nil is a
-- question -- with no giver key nothing is remembered across visits.
function QuestInteraction._greetGiverKey()
    local k
    pcall(function() if UnitGUID then k = unwrap(UnitGUID("npc")) end end)
    if type(k) ~= "string" or k == "" then
        k = nil
        pcall(function() if UnitName then k = unwrap(UnitName("npc")) end end)
    end
    if type(k) == "string" and k ~= "" then return k end
    return nil
end

-- A title compared as the client shows it, not as it is stored: colour codes,
-- a leading "[12]" level, a trailing "(Daily)"-style tag, case and spacing are
-- all dropped. Applied to BOTH sides, so it only ever has to be consistent.
function QuestInteraction._normTitle(s)
    if type(s) ~= "string" then return nil end
    s = s:lower():gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    s = s:gsub("^%s*%[%d+%+?%]%s*", "")
    for _, tag in ipairs({ "daily", "repeatable", "elite", "group", "dungeon", "raid", "pvp", "heroic" }) do
        s = s:gsub("%s*%(" .. tag .. "%)%s*$", "")
    end
    s = s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    if s == "" then return nil end
    return s
end

-- The wanted quest's title candidates, best first: the CLIENT's (localised,
-- may be nil for a quest not in the log), then the English claims name.
function QuestInteraction._wantedTitles(qid)
    local raw = {}
    pcall(function()
        local C = C_QuestLog
        if C and C.GetTitleForQuestID then raw[#raw + 1] = unwrap(C.GetTitleForQuestID(qid)) end
    end)
    pcall(function()
        local QC = AA.QuestClaims
        local rec = QC and QC.Get and QC:Get(qid)
        if type(rec) == "table" then raw[#raw + 1] = unwrap(rec.n) end
    end)
    local out = {}
    for _, t in ipairs(raw) do
        local n = QuestInteraction._normTitle(t)
        if n then out[#out + 1] = { raw = t, norm = n } end
    end
    return out
end

-- The memory: per giver, entry key -> the quest id its detail page showed.
-- Module-level so it survives the dialog closing (self._greetTried does not).
function QuestInteraction:ClearGreetMemory()
    QuestInteraction._greetMem = nil
    QuestInteraction._greetWarned = nil
    QuestInteraction._greetLogged = nil
    QuestInteraction._lastProbe = nil
    self._greetTried = nil
end

local function greetRec(giver, want, create)
    if not giver then return nil end
    local M = QuestInteraction._greetMem
    if not M then
        if not create then return nil end
        M = {}; QuestInteraction._greetMem = M
    end
    local rec = M[giver]
    local now = QuestInteraction._greetNow()
    if rec and now - rec.at > QuestInteraction.GREET_MEMORY_SECS then rec = nil; M[giver] = nil end
    if not rec and create then rec = { facts = {}, at = now, idxWant = want }; M[giver] = rec end
    if rec and rec.idxWant ~= want then
        -- Index-keyed facts (no readable title) mean something only for the quest
        -- they were learned under.
        for k in pairs(rec.facts) do
            if k:sub(1, 1) == "#" then rec.facts[k] = nil end
        end
        rec.idxWant = want
    end
    return rec
end

-- Called by the detail branch: the entry just opened turned out to be `qid`.
function QuestInteraction:_greetLearn(wantQid, qid)
    local p = QuestInteraction._lastProbe
    QuestInteraction._lastProbe = nil
    if not p or not p.giver or type(wantQid) ~= "number" or type(qid) ~= "number" then return end
    if p.want ~= wantQid or QuestInteraction._greetNow() - p.at > QuestInteraction.GREET_MEMORY_SECS then return end
    local rec = greetRec(p.giver, wantQid, true)
    rec.facts[p.key] = qid
    rec.at = QuestInteraction._greetNow()
end

-- Choose the available entry to open. Returns idx, how -- or nil, "ruled out"
-- when every entry is proven to be another quest, or nil, "tried" when this
-- greeting has simply opened them all.
function QuestInteraction:_greetPick(wantQid, nAvail, tried)
    local numWant = (type(wantQid) == "number") and wantQid or nil
    local giver = numWant and QuestInteraction._greetGiverKey() or nil
    local rec = greetRec(giver, numWant, false)
    local cands = numWant and QuestInteraction._wantedTitles(numWant) or {}

    local ents, seen, parts = {}, {}, {}
    for i = 1, nAvail do
        local t
        pcall(function() if GetAvailableTitle then t = unwrap(GetAvailableTitle(i)) end end)
        if type(t) ~= "string" then t = nil end
        local nt = QuestInteraction._normTitle(t)
        local key
        if nt then seen[nt] = (seen[nt] or 0) + 1; key = nt .. "#" .. seen[nt] else key = "#" .. i end
        ents[i] = { norm = nt, key = key }
        parts[#parts + 1] = string.format("[%d] %s", i, t and ('"' .. t .. '"') or "?")
    end

    local best, bestRank, skipped = nil, 99, 0
    for i = 1, nAvail do
        if not tried[i] then
            local e = ents[i]
            local fact = rec and rec.facts[e.key] or nil
            local rank
            if fact ~= nil and fact ~= numWant then
                skipped = skipped + 1
            elseif fact ~= nil then
                rank = 1
            else
                rank = 3
                for _, c in ipairs(cands) do
                    if e.norm and e.norm == c.norm then rank = 2 break end
                end
            end
            if rank and rank < bestRank then best, bestRank = i, rank end
        end
    end

    -- Logged per giver when the page changes or every 30 s, not per tick.
    local lg = QuestInteraction._greetLogged
    if not lg then lg = {}; QuestInteraction._greetLogged = lg end
    local lk = tostring(giver or "?")
    local how = (bestRank == 1 and "known id") or (bestRank == 2 and "title match")
        or (skipped > 0 and "ruled-out skip") or "probe"
    local sig = table.concat(parts, ", ") .. "|" .. tostring(best)
    local now = QuestInteraction._greetNow()
    if not lg[lk] or lg[lk].sig ~= sig or now - lg[lk].at > 30 then
        lg[lk] = { sig = sig, at = now }
        AA.Log:Debug("QuestInteraction",
            "greeting: available titles = %s; wanted \"%s\" -> %s (%s)",
            table.concat(parts, ", "), cands[1] and cands[1].raw or "?",
            best and ("opening entry " .. best) or "no entry to open", best and how or "nothing left")
    end

    if not best then
        -- Only a proof from a detail page counts as "ruled out"; having simply
        -- opened everything this visit is not one (a nil is a question).
        local allRuled = nAvail > 0 and rec ~= nil
        for i = 1, nAvail do
            local f = rec and rec.facts[ents[i].key] or nil
            if f == nil or f == numWant then allRuled = false end
        end
        return nil, allRuled and "ruled out" or "tried"
    end
    if giver then
        QuestInteraction._lastProbe = { giver = giver, key = ents[best].key, want = numWant,
            at = QuestInteraction._greetNow() }
    end
    return best, how
end

-- === "INVENTORY IS FULL" CLOSES THE QUEST PAGE BEFORE IT CAN BE PRESSED =====
-- Team, 2026-11-05, "Report to Goldshire": the giver is opened, QUEST_DETAIL
-- fires, the client answers UI_ERROR_MESSAGE "Inventory is full." and the page
-- is gone (QUEST_FINISHED) a tenth of a second later, because the quest hands an
-- item over on accept. The Accept button never exists long enough to press, so
-- the make-room above the press (_makeAcceptRoom) is never reached and the bot
-- re-opens the giver for ever. The error itself is the evidence: it is noted
-- here, and AdvanceDialog makes room when it is fresh and the bags read full.
QuestInteraction.WRONG_PANEL_WARN = 4
-- How long a progress-page licence (issue 73) lets that quest's reward be taken.
QuestInteraction.BYSTANDER_SECS = 10

-- May the finished quest `qid`, opened by the NPC unasked, be handed in?
-- classic_beta only; the quest in our log (InLog true, never a guess) and the
-- game's own IsQuestCompletable true. Anything unreadable answers false.
function QuestInteraction:_bystanderHandIn(qid)
    local retail = true
    pcall(function() retail = not (AA.Flavour ~= nil and AA.Flavour:IsRetail() == false) end)
    if retail then return false end
    local QS = AA.QuestState
    local inLog
    pcall(function() inLog = QS and QS.InLog and QS:InLog(qid) end)
    if inLog ~= true then return false end
    return AA.SafeBool(false, IsQuestCompletable) == true
end
QuestInteraction.INV_FULL_FRESH_SECS = 6
do
    pcall(function()
        if type(CreateFrame) ~= "function" then return end
        local f = CreateFrame("Frame")
        f:RegisterEvent("UI_ERROR_MESSAGE")
        f:SetScript("OnEvent", function(_, _, _, msg)
            local full = false
            pcall(function() full = (msg == ERR_INV_FULL) or (msg == "Inventory is full.") end)
            if full and GetTime then QuestInteraction._invFullAt = GetTime() end
        end)
    end)
end

function QuestInteraction:_freshInvFull()
    local at = QuestInteraction._invFullAt
    return type(at) == "number" and GetTime and (GetTime() - at) <= QuestInteraction.INV_FULL_FRESH_SECS
end

function QuestInteraction:AdvanceDialog(wantQid)
    wantQid = AA.UnwrapNum and AA.UnwrapNum(wantQid) or wantQid
    -- ANY IS NOT A QUEST ID and must survive this. The number check exists to
    -- launder a Secret Value and to refuse junk, and it did its job so well that
    -- the first cut of the explicit opt-in was silently turned back into nil
    -- here -- which is exactly the failure the sentinel was introduced to end.
    -- Caught by its own test asserting the opt-in still accepts.
    if wantQid ~= QuestInteraction.ANY and type(wantQid) ~= "number" then
        wantQid = nil
    end

    -- The client just refused a quest page for a full bag: make a slot, once per
    -- error, before anything else is pressed (see the note above).
    if self:_freshInvFull() then
        local label = (type(wantQid) == "number") and wantQid or "the pick-up"
        if self:_makeRoom(label, "a pick-up") then
            QuestInteraction._invFullAt = nil
            return true, false
        end
    end

    -- === DID THE LAST PRESS LAND? =======================================
    --
    -- Resolved BEFORE anything is pressed, and while a press is outstanding
    -- nothing new is pressed at all. `movedOn` is the honest source of a true
    -- first return: a button was pressed (last tick) and the frame has since
    -- moved on.
    local movedOn = false
    local pend = self._pending
    if pend then
        if dialogSig() ~= pend.sig then
            movedOn = true
            self._pending = nil
            if pend.arg then self._selectArg = pend.arg end
            AA.Log:Debug("QuestInteraction", "%s: confirmed, the dialog moved on", pend.what)
        elseif pend.ticks >= QuestInteraction.PRESS_CONFIRM_TICKS then
            self._pending = nil
            if pend.arg then self._selectFlip = (self._selectFlip or 0) + 1 end
            AA.Log:Debug("QuestInteraction",
                "%s: %d ticks and the dialog has not moved, will try again", pend.what, pend.ticks)
        else
            pend.ticks = pend.ticks + 1
            return false, anyPanel()
        end
    end

    if isShown("GossipFrame") then
        local pressed, up = self:_gossipStep(wantQid)
        return (pressed or movedOn), up
    end
    self._gossipStall = 0
    self._emptyOpen = nil
    self._humanMenuSaid = nil

    if questPanel("QuestFrameRewardPanel") then
        local pressed, up = self:_rewardStep(wantQid)
        return (pressed or movedOn), up
    end
    -- Not on a reward page: any half-finished cache wait belongs to a page that
    -- is gone, so the next one starts cold and honest.
    self._rewardWait = nil

    if questPanel("QuestFrameProgressPanel") then
        local qid = frameQid()
        -- === A FINISHED QUEST THE NPC OPENS BY ITSELF IS HANDED IN (issue 73) ===
        -- Classic: an NPC with only one thing to say jumps straight to that
        -- quest's progress page. Darsok Swiftdagger opened Harpy Raiders (867,
        -- 8/8) every time the bot came for Letter to Jin'Zil (1060), the bot
        -- pressed nothing, closed and re-opened for ever -- while 1060's chain
        -- only moves on once 867 is handed in. Handing in a quest that is in our
        -- log and that the game calls completable skips nothing, so it is done:
        -- the one reward page that follows (that quest's, within
        -- BYSTANDER_SECS) is licensed for _rewardStep. Never for ANY / nil.
        if type(wantQid) == "number" and type(qid) == "number" and qid ~= wantQid
            and self:_bystanderHandIn(qid) then
            self._bystander = { qid = qid, at = GetTime and GetTime() or 0 }
            AA.Log:Info("QuestInteraction",
                "the NPC opened finished quest %d while quest %d is wanted: handing %d in first",
                qid, wantQid, qid)
            local pressed = self:_press("progress panel: CompleteQuest (finished quest)", nil, CompleteQuest)
            return (pressed or movedOn), true
        end
        if wantQid and qid ~= wantQid then
            AA.Log:Debug("QuestInteraction",
                "progress panel is quest %s, not the wanted %d, pressing nothing",
                tostring(qid), wantQid)
            self:_noteSaw(wantQid, ("the progress page of quest %s"):format(tostring(qid)))
            -- Never a silent loop: this NPC keeps opening another quest's page. Say so
            -- at Warn every WRONG_PANEL_WARN ticks; the quest is NOT skipped (the
            -- caller closes and re-opens, and FindGiver prefers the quest's finisher).
            self._wrongPanel = (self._wrongPanel or 0) + 1
            if self._wrongPanel % QuestInteraction.WRONG_PANEL_WARN == 0 then
                local who
                pcall(function() who = unwrap(UnitName and UnitName("npc")) end)
                AA.Log:Warn("QuestInteraction",
                    "%s keeps opening quest %s while quest %d is wanted (%d times). Not the "
                    .. "finisher of %d? Deferring to the engine, quest kept",
                    tostring(who), tostring(qid), wantQid, self._wrongPanel, wantQid)
            end
            return movedOn, true
        end
        -- Only press Continue when the game says the requirements are met.
        -- Pressing it otherwise is how a bot sits in a loop being told "you do
        -- not have the items". AA.SafeBool defaults to false, so an unreadable
        -- answer also declines -- and reports the panel, which is the caller's
        -- cue to close it.
        local canDo = AA.SafeBool(false, IsQuestCompletable)
        AA.Log:Debug("QuestInteraction", "progress panel (quest %s): completable=%s",
            tostring(qid), tostring(canDo))
        if canDo then
            local pressed = self:_press("progress panel: CompleteQuest", nil, CompleteQuest)
            return (pressed or movedOn), true
        end
        return movedOn, true
    end

    if questPanel("QuestFrameDetailPanel") then
        local qid = frameQid()
        -- *** AcceptQuest CANNOT BE UNDONE. *** This is the branch the safety
        -- rule is about: a POI-picked giver, or a greeting-page probe, can very
        -- easily put the wrong quest's detail page in front of us.
        if wantQid == nil then
            -- Nothing asked for a quest. Report the panel so the caller closes
            -- it, and press nothing.
            if not self._warnedBlindAccept then
                self._warnedBlindAccept = true
                AA.Log:Warn("QuestInteraction",
                    "a quest detail panel is open (quest %s) but nothing asked to pick a "
                    .. "quest up, so it is not being accepted. Accepting needs an explicit quest id, "
                    .. "or QuestInteraction.ANY from a caller that means it.",
                    tostring(qid))
            end
            return movedOn, true
        end
        -- A greeting entry was just opened and this is the quest it showed:
        -- remember it, so the next greeting skips (or picks) that entry.
        self:_greetLearn(wantQid, qid)
        if wantQid ~= QuestInteraction.ANY and qid ~= wantQid then
            AA.Log:Warn("QuestInteraction",
                "detail panel is quest %s, not the wanted %s. Not accepting; reporting the panel "
                .. "so the caller closes it", tostring(qid), tostring(wantQid))
            if type(wantQid) == "number" then
                self:_noteSaw(wantQid, ("the accept page of quest %s"):format(tostring(qid)))
            end
            return movedOn, true
        end
        -- A full bag refuses the accept when the quest hands an item over.
        if self:_makeAcceptRoom(qid) then return movedOn, true end
        AA.Log:Debug("QuestInteraction", "detail panel (quest %s): accepting", tostring(qid))
        local pressed = self:_press("detail panel: AcceptQuest", nil, AcceptQuest)
        return (pressed or movedOn), true
    end

    if questPanel("QuestFrameGreetingPanel") then
        local pressed, up = self:_greetingStep(wantQid)
        return (pressed or movedOn), up
    end
    -- The greeting page is gone, so its probe memory goes with it: the same
    -- indices mean different quests at the next giver.
    self._greetTried = nil

    return movedOn, false
end

-- Which reward to take.
--
-- Owner, 2026-09-24: "select best gear possible based on stats, otherwise most
-- expensive to vendor".
--
-- Returns the choice INDEX, or 0 when the quest has no choice to make --
-- GetQuestReward(0) is the correct call for a fixed-reward quest, not a
-- missing one.
--
-- HONEST ABOUT WHAT IT CANNOT DO YET: "best by stats" is approximated by ITEM
-- LEVEL among items this character can equip, because a real stat weighting
-- needs a per-spec model this bundle does not have. Item level is the right
-- first cut at levelling, where the upgrade is usually obvious, and it is
-- stated here rather than dressed up as a stat solve.
function QuestInteraction:ChooseReward()
    -- NEVER tonumber(secret) -- it returns nil and the real value silently
    -- becomes the default (the documented F1 bug; the rule is stated at
    -- aa/systems/quest_read.lua:25-26 for this very subsystem). Here a 0 made
    -- ChooseReward return 0 and press GetQuestReward(0) on a CHOICE quest,
    -- which cannot be undone.
    local n = 0
    pcall(function()
        if GetNumQuestChoices then n = AA.UnwrapNum(GetNumQuestChoices()) or 0 end
    end)
    if n <= 1 then return n end   -- 0 = fixed reward, 1 = only one choice

    -- Stat-weighted choice (aa/systems/auto_gear.lua, Settings > Inventory >
    -- "Choose quest rewards by stats"). nil = no opinion: the item-level
    -- policy below decides, so a failure there never wedges the dialog.
    if AA.AutoGear and AA.AutoGear.ChooseQuestReward then
        local ok, pick = pcall(AA.AutoGear.ChooseQuestReward, AA.AutoGear, n)
        if ok and type(pick) == "number" and pick >= 1 and pick <= n then return pick end
    end

    local bestEquip, bestEquipLvl
    local bestSell, bestSellVal
    for i = 1, n do
        local link
        pcall(function() link = GetQuestItemLink and GetQuestItemLink("choice", i) end)
        -- === GetItemInfo IS NIL ON THIS BUILD ============================
        --
        -- MD/classic_beta/client-api.md [CBAPI-21] lists it outright: nil,
        -- replacement `C_Item.*`. So the original of this block -- a bare
        -- GetItemInfo(link) inside a pcall -- threw on every single choice,
        -- left ilvl/equipSlot/sell nil, and fell through to "take choice 1"
        -- EVERY TIME. The reward policy read as implemented and was dead code
        -- from the hour it was written (2026-09-24), on an action that cannot
        -- be undone.
        --
        -- C_Item first, bare global second: the fallback costs nothing and
        -- keeps this working on retail, where the global is real.
        local ilvl, equipSlot, sell
        if link then
            pcall(function()
                local fn = (C_Item and C_Item.GetItemInfo) or GetItemInfo
                if type(fn) ~= "function" then return end
                local _, _, _, lvl, _, _, _, _, slot, _, price = fn(link)
                -- === LAUNDER. tonumber() HERE WAS THE WHOLE POLICY ==========
                --
                -- This read the item level and the vendor price through
                -- tonumber(), the exact anti-pattern the header of this file and
                -- the comment 20 lines above both forbid: tonumber(secret) is nil
                -- (taint.lua:86-94). On a secret read every choice scored nil,
                -- both bests stayed nil, and the "best gear, else best vendor
                -- value" policy collapsed to "take choice 1" -- on a press that
                -- CANNOT BE UNDONE. That is the same failure mode as the dead
                -- GetItemInfo above, one layer in, and equally invisible: the
                -- Warn at the bottom is the only trace either leaves.
                --
                -- The slot goes through AA.Unwrap and is only accepted as a
                -- STRING, because the `equipSlot ~= ""` test below sits OUTSIDE
                -- this pcall: a secret compared to "" throws there and takes the
                -- whole reward step out, and type(secret) answers the underlying
                -- type so the type test alone cannot be trusted to catch one --
                -- it is the unwrap that makes it a plain string.
                ilvl, sell = AA.UnwrapNum(lvl), AA.UnwrapNum(price)
                local s = AA.Unwrap(slot)
                if type(s) == "string" then equipSlot = s end
            end)
        end
        -- usable is the game's own "can this character equip it" answer, so a
        -- plate reward never wins for a rogue.
        --
        -- A BOOLEAN CANNOT BE LAUNDERED AT ALL (taint.lua:114-117): secretunwrap
        -- does not recover one and bare truthiness on one throws -- and the test
        -- below is outside any pcall. So this is AA.SafeBool, and the polarity is
        -- audited as that comment demands: the question is "can this character
        -- equip it?", so an unreadable answer must be FALSE. Default true (or a
        -- raw read, which is truthy for a secret) would let a plate reward win
        -- for a rogue on an irreversible press.
        local usable = AA.SafeBool(false, function()
            return (select(5, GetQuestItemInfo("choice", i)))
        end)

        -- SHOW THE WORKING. _rewardStep waits for the item cache precisely so
        -- these four values are real; printing them is the only way to tell a
        -- policy that RAN from one that fell through -- the distinction that hid
        -- a dead GetItemInfo call for a whole day.
        AA.Log:Debug("QuestInteraction",
            "reward choice %d: ilvl=%s slot=%s usable=%s vendor=%s",
            i, tostring(ilvl), tostring(equipSlot), tostring(usable), tostring(sell))

        if equipSlot and equipSlot ~= "" and usable and ilvl then
            if not bestEquipLvl or ilvl > bestEquipLvl then bestEquip, bestEquipLvl = i, ilvl end
        end
        if sell and (not bestSellVal or sell > bestSellVal) then bestSell, bestSellVal = i, sell end
    end

    if bestEquip then
        AA.Log:Debug("QuestInteraction", "reward: equippable upgrade, choice %d (ilvl %s)",
            bestEquip, tostring(bestEquipLvl))
        return bestEquip
    end
    if bestSell then
        AA.Log:Debug("QuestInteraction", "reward: no equippable, taking best vendor value, choice %d (%s c)",
            bestSell, tostring(bestSellVal))
        return bestSell
    end
    -- GetItemInfo can answer nil for an item the client has not cached yet.
    -- Taking choice 1 is better than taking nothing and leaving the dialog open
    -- forever, and the next quest will usually have the data warm.
    -- SAY SO. This used to be indistinguishable from a working policy that
    -- happened to prefer choice 1 -- which is exactly how the dead
    -- GetItemInfo above survived unnoticed. If this line appears for every
    -- choice quest, the item API is not answering and the policy is not
    -- running, whatever the code above looks like.
    AA.Log:Warn("QuestInteraction",
        "reward: could not read item data for any of the %d choices, taking choice 1. "
        .. "The best-gear/best-vendor policy is not running.", n)
    return 1
end

-- Use the quest item on the current target -- the "use item on NPC" objective.
-- Guarded by _useReady: only fires when the live target has settled onto the
-- intended NPC (fact 3). protected.UseItemByName is the working call;
-- UseQuestLogSpecialItem was measured to no-op here. Returns true if fired.
function QuestInteraction:UseItemOnTarget(itemName, wantNpcName)
    if not (AA.Engine and AA.Engine.protected and AA.Engine.protected.UseItemByName) then return false end
    if not QuestInteraction._useReady(self:TargetName(), wantNpcName) then return false end
    return (pcall(function() return AA.Engine.protected.UseItemByName(itemName, "target") end))
end

-- The usable name of a quest's special item, from its log index (the string
-- passed to UseItemByName). nil if the quest has no special item.
function QuestInteraction:QuestItemName(qid)
    local ok, li = pcall(function() return C_QuestLog.GetLogIndexForQuestID(qid) end)
    if not (ok and li) then return nil end
    local ok2, link = pcall(function() return GetQuestLogSpecialItemInfo(li) end)
    if not (ok2 and type(link) == "string") then return nil end
    local name = link:match("%[(.-)%]")
    return name
end

-- === CONFIRM HELPERS (the ONLY truth about accept/turn-in; fact 1) =========

function QuestInteraction:InLog(qid)
    local ok, idx = pcall(function() return C_QuestLog.GetLogIndexForQuestID(qid) end)
    return ok and idx ~= nil
end

function QuestInteraction:Completed(qid)
    local ok, done = pcall(function() return C_QuestLog.IsQuestFlaggedCompleted(qid) end)
    return ok and done == true
end

function QuestInteraction:ReadyForTurnIn(qid)
    local ok, r = pcall(function() return C_QuestLog.ReadyForTurnIn(qid) end)
    return ok and r == true
end

function QuestInteraction:Init()
    AA.Log:Debug("QuestInteraction", "ready")
end

AA.QuestInteraction = QuestInteraction
return QuestInteraction
