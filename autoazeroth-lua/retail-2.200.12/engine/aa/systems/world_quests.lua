-- aa/systems/world_quests.lua
-- AA.WorldQuests -- the World Quest engine's state machine and queue.
--
-- Owns exactly one thing: deciding WHICH quest to work next and WHEN to give
-- up on one. It never reads client quest state directly (that is
-- aa/systems/quest_read.lua's job alone) and it never decides what a packed
-- objective type MEANS in the world (that is aa/systems/wq_work.lua, a later
-- task). This file is the queue and the four safety-relevant decisions:
-- admission, ordering, stall, and budget.
--
-- === STATES ================================================================
--
--   IDLE -> SCANNING -> TRAVELING -> WORKING -> COMPLETING -> (advance) -> SCANNING
--
-- SCANNING builds the queue from AA.QuestRead:QuestsOnMap and pops the
-- nearest admitted entry into `self._current`. TRAVELING moves toward that
-- entry's objective centre. WORKING delegates per-tick action to
-- AA.WQWork:Tick(entry) (Task 4/5; see the guard below) while polling
-- objectives and running the two safety valves. COMPLETING waits for the
-- quest to leave the log (world quests self-complete) with a grace window.
--
-- === THE ELIGIBILITY RULE ([WQ-6.2]) LIVES HERE ============================
--
-- A quest is admitted to the queue only if AA.WQPack:Quest() returns a
-- record AND every objective in that record is a type wq_work.lua handles
-- (SUPPORTED_OBJECTIVE_TYPES below). One unsupported objective disqualifies
-- the WHOLE quest -- a quest that can never complete would otherwise sit in
-- the queue until a safety valve killed it, burning a budget window on
-- something that was never going to work. Enforcing this ONCE, at admission,
-- is what lets wq_work.lua assume every entry it is handed is fully workable.
--
-- === THE USER'S OWN TICK-LIST WINS ([WQ user selection]) ===================
--
-- _admit's very first test is wq.excluded -- the per-character set the World
-- Quests panel's quest-selection list writes. An un-ticked quest is refused
-- with "excluded by user" before anything else is even looked at, because it
-- is both the cheapest rejection available and the one decision the customer
-- made explicitly. See the EXCLUDED_KEY block below for the storage shape and
-- why every entry carries a timestamp.
--
-- === THE LIVE-SYNTHESIS FALLBACK (UNCONDITIONAL SINCE 2026-09-07) ==========
--
-- Measured 2026-09-07: every world quest in current content is rejected here
-- with "not in pack", because an offline pack goes stale by construction. So
-- _admit asks AA.WQLive to build a pack-SHAPED record from the live client
-- APIs instead of skipping. The rule that a nil pack record means skip is
-- unchanged and still lives in wq_pack.lua; this is a second SOURCE, not a
-- weakening of that rule. See aa/systems/wq_live.lua's header for the whole
-- design, including why progressbar objectives are declared unsupported
-- rather than guessed at.
--
-- THE wq.live_fallback SETTING IS GONE, KEY AND ALL (owner, 2026-09-07: "live
-- fallback on by default, [r]emove this option"). Not defaulted true and left
-- readable -- DELETED -- because a key that is still read would let a profile
-- carrying the old saved `false` keep the feature silently off, and the
-- control that explained why nothing was being queued no longer exists to
-- turn it back on. With no read there is no stale value to honour. The only
-- remaining way this branch answers "not in pack" is AA.WQLive being absent,
-- which is a load failure, not a preference.
--
-- _locateCentre below needs no change for a synthesised record: WQLive
-- deliberately emits no objective `c` and no quest-level `c`, so the chain
-- falls through to its existing AA.QuestRead:Location step.
--
-- A quest whose objectives cannot be located on the map it was FOUND on --
-- no packed objective centre, no packed quest-level centre, and
-- AA.QuestRead:Location also empty -- is skipped with reason "off-map" rather
-- than guessed at.
--
-- === MULTI-ZONE SCANNING ([WQ multi-zone]) =================================
--
-- _buildQueue no longer scans one map. It scans the set AA.WQZones:ScanMaps
-- resolves from the customer's persisted scope (current zone / one zone / one
-- expansion / all expansions) and unions the results BY QUEST ID, because a
-- world quest is returned by every map it overlaps. See _buildQueue's own
-- header for the measured overlaps and why refusals are deduped separately
-- from admissions.
--
-- Scanning wider surfaces quests on other game INSTANCES, which cross-instance
-- travel cannot reach today. _admit refuses those with "needs cross-instance
-- travel" -- a real reason the panel prints, not a silent omission.
--
-- === GENERATION STAMPING ====================================================
--
-- Three separate "kept going after STOP" bugs have already been fixed in
-- this project (aa/systems/interact.lua is the worked example, see its
-- header and :Stop()). self._gen increments on every Start() and Stop().
-- Every C_Timer continuation below captures the generation it belongs to at
-- schedule time and returns immediately if AA.WorldQuests._gen has since
-- changed -- there is nothing to cancel directly (C_Timer.After has no
-- handle), so the closure itself has to refuse to act.
--
-- === TWO SAFETY VALVES ======================================================
--
-- wq.quest_budget_sec (default 300): a per-quest wall-clock ceiling. On
-- expiry the quest is session-blacklisted and the FSM advances -- never
-- loops.
-- wq.stall_sec (default 90): no objective progress for this long re-paths
-- ONCE (back to TRAVELING); a second stall blacklists and advances. Both
-- valves end the same way: blacklist, then advance. A hung quest can only
-- ever cost one budget window, never the session.
--
-- NEITHER VALVE HAS A PANEL CONTROL ANY MORE, AND THAT IS NOT A DEMOTION.
-- The World Quests panel used to draw a slider for each; the owner asked for
-- them off the page (2026-09-07: "timing and safety values can go"). The
-- SLIDERS went. The enforcement below did not, and must not: stall_sec is the
-- only thing that stops a quest the bot cannot finish from holding the queue
-- for the rest of the session, and quest_budget_sec is the only ceiling on one
-- quest's wall clock. Both still read through cfg(), so a value written into
-- the profile by any other means still applies -- what was removed is the
-- control, not the rule.
--
-- === THE REWARD FILTER IS REAL ([WQ reward filter]) =========================
--
-- wq.filter_reward_gold / _gear / _currency / _profession / _reputation, all
-- default TRUE. _admit derives the reward types a quest actually grants (see
-- :RewardTypes) and refuses it with "reward type filtered out" when the user
-- has un-ticked every type it offers. These keys existed before and were read
-- by nothing at all -- the panel labelled its own section "(not yet
-- enforced)". They are enforced here now, at the same single admission gate
-- every other rule uses, so the reason the panel shows and the reason the
-- engine acts on are the same string by construction.
--
-- FAIL-OPEN, deliberately: a quest whose reward types cannot be derived at all
-- (no readable reward data, an item class the client will not name) derives an
-- EMPTY type set and is admitted. A filter that refuses what it could not
-- classify would silently empty the queue on any client read that came back
-- short, which is the failure mode this codebase keeps paying for.
--
-- === WQ_WORK IS A LATER TASK ================================================
--
-- aa/systems/wq_work.lua does not exist yet (Task 4). Every reference to
-- AA.WQWork below is guarded with `if AA.WQWork then ... end` so this module
-- loads and its scan/queue/safety-valve logic is fully exercisable without
-- it. When absent, WORKING logs once (not per tick, see _wqWorkWarned) that
-- a queued quest cannot be worked, and the stall valve -- which never sees
-- objective progress because nothing is acting on the quest -- ages it out
-- exactly the way it would age out a genuinely stuck live quest. That is not
-- a special case; it is the valve doing its documented job.
--
-- === COMBAT HANDOFF ==========================================================
--
-- On the combat edge (AA.Threat:IsInCombat() polled once per tick, edge-
-- triggered) this calls AA.RotationControl:Enable() entering combat and
-- :Disable() leaving it -- see aa/systems/rotation_control.lua for what that
-- actually toggles. Movement is never issued while in combat: TRAVELING
-- returns immediately, and any in-flight AA.Navigation move is stopped the
-- instant combat starts.
local Host, AA = ...

-- Named constant, not a scattered literal: the objective TYPES wq_work.lua
-- (Task 4/5) handles. 0=Monster, 1=Item, 2=GameObject, 3=TalkTo,
-- 19=AreaTriggerEnter. Anything else disqualifies the whole quest at
-- admission -- see the header.
local SUPPORTED_OBJECTIVE_TYPES = { [0] = true, [1] = true, [2] = true, [3] = true, [19] = true }

local STATE = {
    IDLE       = "IDLE",
    SCANNING   = "SCANNING",
    TRAVELING  = "TRAVELING",
    WORKING    = "WORKING",
    COMPLETING = "COMPLETING",
}

-- Config defaults. V2's AA.Config has no RegisterDefaults (see
-- aa/systems/notifications.lua and aa/systems/fishing.lua for the same
-- pattern) -- defaults live in a table and are supplied at the READ site via
-- cfg(), because a bare Get with no default silently disables the feature it
-- backs.
local DEFAULTS = {
    -- BOTH SAFETY VALVES KEEP THEIR DEFAULTS HERE even though the panel no
    -- longer draws a slider for either -- see the header. Deleting these would
    -- turn cfg() into a bare Get with no default, i.e. nil, i.e. an arithmetic
    -- error in the valve comparison or (worse) a valve that never fires.
    quest_budget_sec     = 300,  -- [WQ safety valve 1] session-blacklist on expiry
    stall_sec            = 90,   -- [WQ safety valve 2] re-path once, blacklist on the second stall
    min_time_left_min    = 0,    -- admission filter: skip quests expiring too soon to finish
    objective_poll_sec   = 2,    -- how often WORKING re-reads AA.QuestRead:Objectives
    completion_grace_sec = 20,   -- how long COMPLETING waits for the quest to leave the log
    tick_interval_sec    = 1.0,  -- the FSM's own tick cadence

    -- [WQ multi-zone] Minimum seconds between two MULTI-MAP queue rebuilds.
    -- SCANNING rebuilds whenever the queue is empty, i.e. once a tick, which
    -- was one client call while the scan was one map. A Midnight scan is 20
    -- maps and an all-expansions scan is over sixty, so at 1Hz that is sixty
    -- GetQuestsOnMap calls a second for a queue that stayed empty for a reason.
    -- Deliberately does NOT throttle the single-map case: that is today's
    -- behaviour, it is one call, and the once-a-second retry is what makes the
    -- "data not loaded yet" skip self-heal on the very next pass.
    scan_interval_sec    = 5,

    -- NO live_fallback KEY. Live synthesis is unconditional -- see the header's
    -- "THE LIVE-SYNTHESIS FALLBACK" block for why the key was deleted rather
    -- than flipped to true.

    -- [WQ reward filter] All TRUE, so a profile that has never seen the
    -- control behaves exactly as it did when nothing read these keys.
    filter_reward_gold       = true,
    filter_reward_gear       = true,
    filter_reward_currency   = true,
    filter_reward_profession = true,
    filter_reward_reputation = true,
}

local function cfg(key)
    return AA.Config:Get("wq." .. key, DEFAULTS[key])
end

-- === USER QUEST EXCLUSIONS ([WQ user selection]) ============================
--
-- The World Quests panel's tick-list writes here; _admit reads it, first,
-- before every other gate. Un-ticked means "the user told us not to", which is
-- both the cheapest possible rejection (one table lookup, no client call) and
-- the one instruction that must outrank every rule the engine invented for
-- itself.
--
-- SHAPE: a map of questId-as-STRING -> the epoch second the exclusion was
-- made. The key is stringified deliberately. AA.Config persists as JSON and
-- JSON object keys are strings, so a numeric key written this session comes
-- back as a string key next session; keying on the string form from the start
-- means the in-memory table and the on-disk one are the same shape and a
-- lookup cannot succeed today and silently miss tomorrow.
--
-- WHY A TIMESTAMP RATHER THAN A BARE FLAG: world quest ids ROTATE. A quest
-- ticked off today is gone from the world within days and that id may never
-- come back, so a set that only ever grows accumulates dead ids for the whole
-- life of the character profile. Every entry carries the second it was written
-- and PruneExclusions drops anything older than the window.
--
-- 30 DAYS is the window. World quests run on rotations measured in days to a
-- couple of weeks (dailies, weekly assault cycles), so a month comfortably
-- covers "this quest came round again and I still do not want it", while
-- bounding the table at roughly one month's worth of the handful of quests a
-- customer bothers to untick. Shorter would silently forget a deliberate
-- choice between two appearances of the same quest; longer buys nothing,
-- because an id that has not been seen in a month is not coming back.
local EXCLUDED_KEY      = "wq.excluded"
local EXCLUSION_TTL_SEC = 30 * 24 * 60 * 60

-- WALL-CLOCK seconds, not GetTime(). self:_now() is session uptime and would
-- compare meaninglessly against a stamp written last week -- the one thing
-- this value is for. Laundered like every other client read; 0 means "no
-- readable clock", and PruneExclusions treats that as "do not prune blind".
local function epochNow()
    if type(time) ~= "function" then return 0 end
    local ok, t = pcall(time)
    if not ok then return 0 end
    if AA.UnwrapNum then return AA.UnwrapNum(t) or 0 end
    return (type(t) == "number") and t or 0
end

local WorldQuests = {
    _gen         = 0,
    _running     = false,
    _state       = STATE.IDLE,
    _queue       = {},
    _current     = nil,
    _blacklist   = {},   -- questId -> reason, session-scoped, cleared on Start()
    _stats       = { started = 0, completed = 0, blacklisted = 0, skipped = 0 },
    _uiMapId     = nil,
    _inCombat    = false,
    _wqWorkWarned = false,
    _lastScanAt  = nil,  -- [WQ multi-zone] throttles multi-map rebuilds only
}

-- === MINIMUM TIME REMAINING: SECONDS BECAME MINUTES =========================
--
-- Owner, 2026-09-07: "we will have a min time remaining, we will have it in
-- minutes... not seconds". The stored key is wq.min_time_left_min; the gate in
-- _admit still compares against SECONDS, because C_TaskQuest's second-
-- resolution read is the accurate one and multiplying a whole number of
-- minutes by 60 loses nothing.
--
-- MIGRATION, not a reset. The previous key was wq.min_time_left_sec and a
-- customer who set it to 1800 must not silently find their threshold back at
-- zero after an update -- a filter that quietly stops filtering is worse than
-- one that was never there. On the FIRST read where the minute key is unset
-- and the second key holds a real value, the seconds are converted (rounded to
-- the nearest minute) and WRITTEN, so the migration happens once and every
-- later read is a plain lookup.
--
-- The old key is deliberately left in the profile rather than deleted.
-- AA.Config:Set(key, nil) is not a documented delete, and an orphaned number
-- nothing reads costs nothing; what matters is that the minute key now exists,
-- so this branch is never taken twice.
function WorldQuests:MinTimeLeftMinutes()
    local mins = AA.Config:Get("wq.min_time_left_min")
    if type(mins) ~= "number" then
        local secs = AA.Config:Get("wq.min_time_left_sec")
        if type(secs) == "number" and secs > 0 then
            mins = math.floor(secs / 60 + 0.5)
            AA.Config:Set("wq.min_time_left_min", mins)
            AA.Log:Debug("WorldQuests",
                "migrated min_time_left_sec=%d to min_time_left_min=%d", secs, mins)
        else
            mins = DEFAULTS.min_time_left_min
        end
    end
    return mins
end

-- === REWARD TYPES ([WQ reward filter]) ======================================
--
-- The set of reward categories one quest actually grants, as the keys the
-- wq.filter_reward_* config keys are named after. ONE derivation, called by
-- both _admit (to refuse) and the World Quests panel (to print the word), so
-- the filter and the label can never disagree about what a quest rewards.
--
-- WHAT EACH TYPE IS READ FROM, and nothing is guessed:
--
--   gold        RewardMoney > 0.
--   gear        a reward item whose ItemClass is 2 (Weapon) or 4 (Armor).
--   profession  a reward item whose ItemClass is 7 (Tradegoods), OR a quest
--               tagged worldQuestType 1 (Profession). Either alone is enough:
--               a profession world quest that pays in currency is still a
--               profession quest, and a tradegood handed out by an untagged
--               quest is still a profession material.
--   currency    any entry in RewardCurrencies.
--   reputation  the quest names a faction. Nearly every world quest does, so
--               this is the WIDEST type and the panel prints it last -- it is
--               a useful thing to filter ON, and a useless thing to label a
--               row with when the row also rewards gear.
--
-- Returns a SET. An item whose class the client would not name contributes no
-- type rather than a wrong one; a quest that contributes none is admitted (see
-- the header's fail-open note).
--
-- Every AA.QuestRead method is feature-tested before it is called. This is
-- called from the admission path, which must survive a partially-loaded read
-- facade the same way every other gate here does.
local REWARD_TYPE_ORDER = { "gear", "profession", "currency", "gold", "reputation" }

local ITEM_CLASS_WEAPON, ITEM_CLASS_ARMOR, ITEM_CLASS_TRADEGOODS = 2, 4, 7

function WorldQuests:RewardTypes(questId)
    local types = {}
    local QR = AA.QuestRead
    if not QR then return types end

    if type(QR.Rewards) == "function" then
        local ok, r = pcall(function() return QR:Rewards(questId) end)
        if ok and type(r) == "table" and r.loaded then
            if type(r.money) == "number" and r.money > 0 then types.gold = true end
            local items = r.items or {}
            for i = 1, #items do
                local cls = items[i].classId
                if cls == ITEM_CLASS_WEAPON or cls == ITEM_CLASS_ARMOR then
                    types.gear = true
                elseif cls == ITEM_CLASS_TRADEGOODS then
                    types.profession = true
                end
            end
            if #(r.currencies or {}) > 0 then types.currency = true end
        end
    end

    if type(QR.TagInfo) == "function" then
        local ok, tag = pcall(function() return QR:TagInfo(questId) end)
        if ok and type(tag) == "table" and tag.worldQuestType == 1 then
            types.profession = true
        end
    end

    if type(QR.FactionId) == "function" then
        local ok, fid = pcall(function() return QR:FactionId(questId) end)
        if ok and type(fid) == "number" and fid > 0 then types.reputation = true end
    end

    return types
end

-- The ordered list form, for a UI that wants to print one word. Priority is
-- REWARD_TYPE_ORDER: the narrowest, most informative type first, reputation
-- last because almost every quest has it.
function WorldQuests:RewardTypeList(questId)
    local types = self:RewardTypes(questId)
    local out = {}
    for i = 1, #REWARD_TYPE_ORDER do
        local k = REWARD_TYPE_ORDER[i]
        if types[k] then out[#out + 1] = k end
    end
    return out, types
end

-- TRUE when at least one of the quest's derived reward types is still ticked,
-- or when no type could be derived at all. Split out of _admit so the rule is
-- one testable expression rather than a branch buried in a 90-line function.
function WorldQuests:_rewardTypeAllowed(questId)
    local types = self:RewardTypes(questId)
    local any = false
    for k in pairs(types) do
        any = true
        if cfg("filter_reward_" .. k) then return true end
    end
    return not any
end

-- === HIDE vs SHOW: WHICH REFUSALS ARE THE USER'S OWN ========================
--
-- Owner, 2026-09-07: "ensure the time left and rewards filter actually work
-- with the list.... DUH". A quest the USER filtered out must LEAVE the panel's
-- list, not sit in it greyed -- showing it is the page arguing with the
-- setting the customer just changed. A quest the ENGINE cannot work must STAY,
-- greyed, with its reason: that is information available nowhere else and the
-- entire reason the reason column exists.
--
-- THE SPLIT LIVES HERE, beside the gates that produce the strings, and NOT in
-- the panel. A reason string and its classification drifting apart would be
-- invisible until a filtered quest silently reappeared, and this file is
-- already documented as the single place admission is decided.
--
-- "excluded by user" is DELIBERATELY ABSENT even though it is the most
-- explicit user preference of the three: hiding an un-ticked quest would take
-- away the only control that can ever re-tick it.
local USER_FILTER_REASONS = {
    ["reward type filtered out"]       = true,
    ["time remaining below threshold"] = true,
}

-- TRUE when this refusal came from a preference the user set, so a list may
-- drop the row entirely. Anything else -- a capability limit, a timing skip,
-- the tick box -- is FALSE and must stay visible with its reason.
function WorldQuests:IsUserFilterReason(reason)
    return USER_FILTER_REASONS[reason] == true
end

-- ---------------------------------------------------------------------------
-- Small helpers used throughout. Kept tiny and separate so no single
-- function accumulates the locals/upvalues that hit PUC-Lua 5.1's 200/60
-- ceilings -- aa/scripts/gatherer/script.lua hit the local ceiling twice.
-- ---------------------------------------------------------------------------
function WorldQuests:_now()
    if type(GetTime) == "function" then
        local ok, t = pcall(GetTime)
        if ok and type(t) == "number" then return t end
    end
    return 0
end

-- uiMapId, NOT the instance id aa/systems/travel.lua's PlayerMapID reads --
-- C_TaskQuest/AA.WQPack both key on the UI map, exactly like
-- tools/wq_probe.lua measured. May itself be a Secret Value under
-- ForceTaint_Strong, hence AA.UnwrapNum rather than a bare read.
function WorldQuests:_currentUiMapId()
    if type(C_Map) ~= "table" or type(C_Map.GetBestMapForUnit) ~= "function" then
        return nil
    end
    local ok, id = pcall(C_Map.GetBestMapForUnit, "player")
    if not ok then return nil end
    return AA.UnwrapNum(id)
end

function WorldQuests:_setState(s)
    if self._state == s then return end
    AA.Log:Debug("WorldQuests", "state %s -> %s", tostring(self._state), s)
    self._state = s
    if AA.Events then pcall(function() AA.Events:Fire("WQ_STATE_CHANGED", s) end) end
end

function WorldQuests:_fireQueueChanged()
    if AA.Events then pcall(function() AA.Events:Fire("WQ_QUEUE_CHANGED") end) end
end

-- ---------------------------------------------------------------------------
-- Admission -- the eligibility rule [WQ-6.2]. Returns (entry, nil) on
-- admission or (nil, reason) on skip. Enforced exactly once, here, so
-- nothing downstream needs to re-check "is this quest workable".
-- ---------------------------------------------------------------------------
function WorldQuests:_objectivesSupported(record)
    local objs = record.o
    if type(objs) ~= "table" or #objs == 0 then return false end
    for i = 1, #objs do
        if not SUPPORTED_OBJECTIVE_TYPES[objs[i].t] then return false end
    end
    return true
end

-- Nearest-first ordering needs a centre; single-zone scope needs to know
-- when a quest has none ON THIS MAP. Objective centres first (an objective
-- legitimately carries none, per aa/systems/wq_pack.lua's header), then the
-- quest-level fallback, then a live AA.QuestRead:Location read. Nothing
-- found through any of the three IS the operational meaning of "off-map"
-- for a plan with no cross-zone routing.
-- === z = 0 IS NOT A HEIGHT, IT IS A MISSING HEIGHT =======================
--
-- C_TaskQuest/C_QuestLog give a quest's position as a MAP-NORMALISED x,y and no
-- z at all, so every centre derived from one used to carry a flat z = 0 -- and
-- a packed record without a third element got the same. Sea level and "we have
-- no idea" were the same value, and only one of them is safe to hand a
-- pathfinder.
--
-- MEASURED 2026-09-07 in Harandar, whose ground sits at z ~ 934: asking AANav
-- for a path to a quest at z = 0 returns NO ROUTE, while the identical x,y at
-- the player's own z returns a four-waypoint corridor. That is the whole
-- failure -- the final approach of a cross-instance world quest died on arrival
-- having travelled correctly the entire way.
--
-- So the unknown is now RECORDED rather than papered over with a number, and
-- resolved where it can actually be resolved: see _travelZ, which substitutes
-- the player's own height at the moment we move, by which point we are standing
-- on the destination map.
function WorldQuests:_locateCentre(record, questId, uiMapId)
    local objs = record.o
    if type(objs) == "table" then
        for i = 1, #objs do
            local c = objs[i].c
            if type(c) == "table" and type(c[1]) == "number" and type(c[2]) == "number" then
                return { x = c[1], y = c[2], z = c[3] or 0, zKnown = type(c[3]) == "number" }
            end
        end
    end
    local qc = record.c
    if type(qc) == "table" and type(qc[1]) == "number" and type(qc[2]) == "number" then
        return { x = qc[1], y = qc[2], z = qc[3] or 0, zKnown = type(qc[3]) == "number" }
    end
    local x, y = AA.QuestRead:Location(questId, uiMapId)
    if type(x) == "number" and type(y) == "number" then
        -- The client API simply has no z to give. zKnown = false, explicitly.
        return { x = x, y = y, z = 0, zKnown = false }
    end
    return nil
end

-- The z to actually navigate to. For a centre whose height is known, itself;
-- otherwise the player's CURRENT height, which is the best available estimate
-- for a reason worth stating: travel has already put us on the destination map,
-- so our own feet are on that map's ground, and AANav only needs to be in the
-- right neighbourhood -- it snaps the target to the mesh from there.
--
-- Falls back to the stored z if the position cannot be read, which keeps the
-- old behaviour rather than refusing to move.
-- uiMapId is optional and only matters for the cross-instance case: the
-- player's height is a good estimate for the map they are STANDING ON and a
-- meaningless one for any other. Substituting it into a world route's final
-- approach would aim the last leg at Silvermoon's floor height on Harandar's
-- terrain -- roughly 900 yards out. When the destination is elsewhere we hand
-- over the centre's own z and let the local re-path fix it after arrival; see
-- the cross-instance branch in _tickTraveling.
function WorldQuests:_travelZ(centre, uiMapId)
    if type(centre) ~= "table" then return 0 end
    if centre.zKnown then return centre.z end
    if uiMapId ~= nil and AA.WQZones then
        local here = AA.WQZones:PlayerInstance()
        local there = AA.WQZones:Instance(uiMapId)
        if here ~= nil and there ~= nil and here ~= there then
            return centre.z or 0
        end
    end
    local ok, _, _, pz = pcall(function()
        local x, y, z = Host.ObjectPosition("player")
        return x, y, z
    end)
    local n = AA.UnwrapNum and AA.UnwrapNum(pz)
    if ok and type(n) == "number" then return n end
    return centre.z or 0
end

function WorldQuests:_admit(questId, uiMapId)
    -- [WQ user selection] FIRST, above everything. Two reasons, both load-
    -- bearing: it is the cheapest rejection in the function (a config table
    -- lookup, no client call at all), and it is the USER'S OWN instruction --
    -- an un-ticked quest is not something to reason about, it is something we
    -- have been told not to touch, so no gate below may pre-empt it with a
    -- reason of its own.
    --
    -- The reason string is deliberately distinct from the session blacklist's
    -- reasons. _buildQueue never blacklists a skip (see its header), so an
    -- exclusion is reversible the instant the user re-ticks the box, and a
    -- readout that said "blacklisted" would imply otherwise.
    if self:IsExcluded(questId) then
        return nil, "excluded by user"
    end

    -- GetQuestsOnMap returns TASK quests, and world quests are only a subset of
    -- those. MEASURED 2026-08-10: uiMap 1978 returned 52 entries of which 23
    -- were bonus objectives, and uiMap 2393 returned 10 of which NONE was a
    -- world quest. A bonus objective has no time limit, no reward and no tag
    -- info, so queueing one produces a quest that looks broken rather than one
    -- that fails loudly. Tested FIRST because it is the cheapest rejection and
    -- because everything below it assumes a real world quest.
    if not AA.QuestRead:IsWorldQuest(questId) then
        return nil, "not a world quest"
    end

    -- === REACHABILITY ([WQ multi-zone]) =====================================
    --
    -- Scanning wider than the current map surfaces quests on OTHER game
    -- INSTANCES, and cross-instance travel does not work today: a world-graph
    -- portal node carries z=-3 where the floor is at z=21.7, so the walk leg
    -- fails (docs/superpowers/plans/2026-09-07-wq-live-fallback.md, the first
    -- live route attempt). Measured: Silvermoon is instance 0, Voidstorm 2771,
    -- Harandar 2694 -- so a Midnight-wide scan from Silvermoon surfaces quests
    -- the engine would travel toward and fail on, burning a budget window each.
    --
    -- Refusing them here rather than in the panel is deliberate: the panel's
    -- readout calls :Inspect, which calls THIS function, so the reason the UI
    -- shows and the reason the engine acts on are the same string by
    -- construction. The refusal is not permanent -- it re-evaluates every scan,
    -- so the moment the player is on that instance the quest becomes
    -- admissible with no state to clear.
    --
    -- Cheap (two cached lookups, no client call after the first) and placed
    -- above the pack/live gates because there is no point synthesising a record
    -- for a quest we cannot walk to. Only a POSITIVE mismatch refuses; see
    -- AA.WQZones:IsReachable on why an unreadable instance id means "reachable".
    -- GATE REMOVED 2026-09-07, on the owner's instruction ("remove reachability
    -- limits for WQ pls") and because the fault it was guarding against was
    -- never the one it named. Kept as a comment because the reasoning below it
    -- was wrong in a way worth not repeating.
    --
    -- It refused any quest on another game instance, citing a world-graph
    -- portal node with "z=-3 where the floor is at z=21.7". POSTing that node
    -- to AANav's /snap returns z=-5.63 EXACTLY -- the graph is right, and the
    -- Silvermoon Harandar portal simply stands on a lower level than the floor
    -- it was compared against. Pathing to it at the graph z and at the upper
    -- floor z returns identical corridors, because AANav snaps targets itself.
    --
    -- What actually broke cross-instance travel were two ordinary bugs, both
    -- now fixed and both verified live on Silvermoon -> Harandar: the flight
    -- controller's knocked-off abort never handed the leg back to ground
    -- navigation, and the portal's world-graph label ("Portal to Harandar")
    -- could never substring-match the object in the world ("Rootway to
    -- Harandar"). A route now completes: walk, portal, transit, arrive.
    --
    -- Travel failures from here are handled where every other travel failure
    -- is -- the per-quest budget and the stall valve -- rather than by refusing
    -- the quest in advance on a diagnosis nobody re-measured for a month.

    local record = AA.WQPack:Quest(questId, uiMapId)  -- nil IS the skip-unknown rule; never guess.
    if not record then
        -- === THE LIVE-SYNTHESIS SEAM ([WQ live fallback]) ===================
        --
        -- wq_pack.lua's nil STILL means what its header says it means, and
        -- that rule still lives there and nowhere else. What is added here --
        -- and ONLY here, because this function is already documented as the
        -- single place admission is decided -- is a second source of a record
        -- for the case where the pack has none.
        --
        -- UNCONDITIONAL since 2026-09-07. There is no wq.live_fallback key any
        -- more (owner: "live fallback on by default, [r]emove this option"),
        -- so the only path back to "not in pack" here is AA.WQLive being
        -- absent -- a load failure, never a preference. See the header.
        --
        -- MEASURED 2026-09-07: all 11 world quests live on maps 2393/2405/
        -- 2413 hit this branch, because the pack predates them.
        --
        -- The record that comes back is marked (record.live = true, every
        -- objective s="live" and carrying NO id) precisely so that
        -- aa/systems/wq_work.lua's strict id-matching rule for PACK records
        -- stays untouched: it branches on record.live, not on "does this
        -- objective happen to have an id", so a pack record with a missing id
        -- can never fall into the looser name-matching path. See the seam
        -- comment in wq_work.lua:Tick.
        if not AA.WQLive then return nil, "not in pack" end
        local synth, why = AA.WQLive:Synthesise(questId, uiMapId)
        if not synth then return nil, "live: " .. tostring(why) end
        record = synth
    end
    -- Runs over a synthesised record too, unchanged: WQLive only ever emits
    -- packed types 0/2/3, all of which are in SUPPORTED_OBJECTIVE_TYPES.
    if not self:_objectivesSupported(record) then return nil, "unsupported objective type" end

    -- The quest-data-load gate ([WQ data pipeline] Fix 1). Before a quest's
    -- reward/tag data has arrived, those APIs return 0/false-shaped values
    -- instead of nil or an error -- AA.QuestRead:HasQuestData is the only
    -- signal that distinguishes "not loaded yet" from "genuinely nothing
    -- there". This is a TIMING skip, not a permanent one: the reason string
    -- deliberately does not say "not in pack" or "unsupported" so the
    -- coverage/skip readout never blames the data pack for a timing effect.
    -- _buildQueue below never blacklists on a skip -- see its own header --
    -- so this quest is retried on the very next SCANNING pass once its data
    -- has landed, exactly like the timing gap this gate exists to bridge.
    if not AA.QuestRead:HasQuestData(questId) then
        return nil, "data not loaded yet"
    end

    -- [WQ reward filter] Placed HERE, immediately below the data-load gate,
    -- because deriving a reward type needs the reward block to have arrived --
    -- above that gate it would classify every quest as "no types derivable"
    -- and the filter would never refuse anything. Above the time gate because
    -- it is the USER'S filter and a reason naming their own setting is more
    -- useful than one naming a timer.
    if not self:_rewardTypeAllowed(questId) then
        return nil, "reward type filtered out"
    end

    -- The threshold is stored in MINUTES (wq.min_time_left_min) and compared in
    -- SECONDS -- see :MinTimeLeftMinutes for the key change and its migration.
    local timeLeft = AA.QuestRead:TimeLeftSeconds(questId)
    if type(timeLeft) == "number" and timeLeft < (self:MinTimeLeftMinutes() * 60) then
        return nil, "time remaining below threshold"
    end

    local centre = self:_locateCentre(record, questId, uiMapId)
    if not centre then return nil, "off-map" end

    -- repathed lives on the entry, not per-WORKING-entry state: it must
    -- survive a stall-triggered TRAVELING->WORKING round trip, or the second
    -- safety valve never fires and a stalling quest re-paths forever.
    return { questId = questId, pack = record, uiMapId = uiMapId, centre = centre,
             repathed = false }, nil
end

function WorldQuests:_distance(centre, px, py)
    if not centre then return nil end
    local dx, dy = centre.x - px, centre.y - py
    return math.sqrt(dx * dx + dy * dy)
end

-- The maps this scan covers. ONE source of truth, shared with the panel's
-- quest list (AA.WQZones:ScanMaps), so the engine and the UI can never disagree
-- about what the customer's expansion/zone selection means. Falls back to the
-- current map alone when the module is absent, which is exactly the behaviour
-- every build before multi-zone scanning had.
function WorldQuests:_scanMaps(uiMapId)
    if AA.WQZones and type(AA.WQZones.ScanMaps) == "function" then
        local ok, maps = pcall(function() return AA.WQZones:ScanMaps(uiMapId) end)
        if ok and type(maps) == "table" and #maps > 0 then return maps end
        -- An EMPTY set is a real answer (scope "none"), but so is a failed
        -- call, and the two are indistinguishable here. Falling through to the
        -- current map is the direction that keeps the engine working.
    end
    if type(uiMapId) == "number" then return { uiMapId } end
    return {}
end

-- Builds the queue from scratch. Only called from SCANNING when the queue is
-- empty, so a blacklisted or currently-worked quest is never re-admitted:
-- the blacklist check below and the live QuestsOnMap read (which excludes
-- whatever is not actively on the map right now) are what keep this correct
-- without needing to explicitly exclude self._current.
--
-- === DEDUPE IS MANDATORY, NOT TIDINESS ([WQ multi-zone]) ==================
--
-- A world quest appears on EVERY map it overlaps. MEASURED 2026-09-07: 92195
-- is returned by both Eversong Woods (2395) and Silvermoon City (2393), and
-- 91804/92149/92364/91800 by both Zul'Aman and Eversong. Without a union by
-- quest id a Midnight-wide scan would queue the same quest several times and
-- the FSM would work it, complete it, then travel to it again.
--
-- `seen` is set only on ADMISSION, not on first sight. A quest refused on one
-- map may be admissible on another -- most obviously _locateCentre, which asks
-- AA.QuestRead:Location(questId, uiMapId) and legitimately answers on one of
-- the two maps and not the other. Refusals are collected separately so a quest
-- refused on every map it appears on is counted and logged exactly ONCE,
-- rather than inflating Stats().skipped by the number of maps it overlaps.
function WorldQuests:_buildQueue(uiMapId)
    local maps = self:_scanMaps(uiMapId)
    local px, py
    if AA.ObjectManager and type(AA.ObjectManager.GetPlayerPosition) == "function" then
        local ok, x, y = pcall(function() return AA.ObjectManager:GetPlayerPosition() end)
        if ok and type(x) == "number" then px, py = x, y end
    end

    local queue, seen, refused, refusedOrder = {}, {}, {}, {}
    local order = 0
    for m = 1, #maps do
        local mapId = maps[m]
        local live = AA.QuestRead:QuestsOnMap(mapId)
        for i = 1, #live do
            local qid = live[i].questId
            if not seen[qid] and not self._blacklist[qid] then
                local entry, reason = self:_admit(qid, mapId)
                if entry then
                    seen[qid] = true
                    refused[qid] = nil
                    order = order + 1
                    -- No live player position (e.g. offline harness, or the
                    -- read failed): fall back to scan order rather than nil,
                    -- which would otherwise sort unpredictably.
                    entry.dist = (px and self:_distance(entry.centre, px, py)) or order
                    queue[#queue + 1] = entry
                elseif refused[qid] == nil then
                    refused[qid] = reason or "refused"
                    refusedOrder[#refusedOrder + 1] = qid
                end
            end
        end
    end

    for i = 1, #refusedOrder do
        local qid = refusedOrder[i]
        if not seen[qid] and refused[qid] then
            self._stats.skipped = self._stats.skipped + 1
            AA.Log:Debug("WorldQuests", "skip quest %d: %s", qid, tostring(refused[qid]))
        end
    end

    table.sort(queue, function(a, b) return a.dist < b.dist end)
    self._queue = queue
    self:_fireQueueChanged()
end

function WorldQuests:_popNext()
    local entry = table.remove(self._queue, 1)
    if not entry then return end
    entry.travelState = nil
    self._current = entry
    self:_setState(STATE.TRAVELING)
    self:_fireQueueChanged()
end

-- ---------------------------------------------------------------------------
-- Combat handoff. Polled once per tick, edge-triggered: AA.RotationControl's
-- Enable/Disable are documented idempotent, but firing them only on the edge
-- keeps the log from a line every tick and matches the "on entering / on
-- leaving" wording of the requirement exactly.
-- ---------------------------------------------------------------------------
function WorldQuests:_handleCombatEdge()
    if not AA.Threat or type(AA.Threat.IsInCombat) ~= "function" then return end
    local ok, inCombat = pcall(function() return AA.Threat:IsInCombat() end)
    inCombat = (ok and inCombat) and true or false
    if inCombat == self._inCombat then return end
    self._inCombat = inCombat

    if inCombat then
        -- Never drive movement while in combat: stop whatever is in flight,
        -- not just refuse to start new movement.
        if AA.Navigation and type(AA.Navigation.Stop) == "function" then
            pcall(function() AA.Navigation:Stop() end)
        end
        if AA.RotationControl then pcall(function() AA.RotationControl:Enable() end) end
        AA.Log:Debug("WorldQuests", "combat entered, rotation enabled")
    else
        if AA.RotationControl then pcall(function() AA.RotationControl:Disable() end) end
        AA.Log:Debug("WorldQuests", "combat left, rotation disabled")
    end
end

-- ---------------------------------------------------------------------------
-- SCANNING
-- ---------------------------------------------------------------------------
function WorldQuests:_tickScanning(gen)
    local uiMapId = self:_currentUiMapId()
    if not uiMapId then return end
    self._uiMapId = uiMapId

    if #self._queue == 0 then
        -- [WQ multi-zone] Rate-limit only the EXPENSIVE case. One map is one
        -- client call and keeps its once-a-second retry (test 8 in
        -- tools/test_world_quests.lua depends on that: a "data not loaded yet"
        -- skip is admitted on the very next pass). Twenty maps at 1Hz is not a
        -- retry, it is a poll loop, so a multi-map rebuild waits out
        -- wq.scan_interval_sec between attempts. The FIRST build is never
        -- delayed -- _lastScanAt is nil until one has happened.
        local maps = self:_scanMaps(uiMapId)
        local now = self:_now()
        if #maps > 1 and self._lastScanAt and (now - self._lastScanAt) < cfg("scan_interval_sec") then
            return
        end
        self._lastScanAt = now
        self:_buildQueue(uiMapId)
    end
    if self._gen ~= gen then return end
    if #self._queue > 0 then
        self:_popNext()
    end
end

-- ---------------------------------------------------------------------------
-- TRAVELING
-- ---------------------------------------------------------------------------
function WorldQuests:_tickTraveling(gen)
    local cur = self._current
    if not cur then self:_setState(STATE.SCANNING) return end
    if self._inCombat then return end  -- never drive movement while in combat

    if cur.travelState == "arrived" then
        self:_beginWorking(cur)
        return
    end
    if cur.travelState == "moving" then return end  -- awaiting the callback below

    cur.travelState = "moving"
    local c = cur.centre
    if not (AA.Navigation and type(AA.Navigation.MoveTo) == "function") then
        -- No navigation system available (degraded / offline harness):
        -- proceed straight to WORKING rather than stall forever on a
        -- dependency that will never arrive.
        cur.travelState = "arrived"
        return
    end

    -- === SAME MAP OR ANOTHER ONE ========================================
    --
    -- MoveTo walks THIS map. A quest on another game instance needs
    -- WorldMoveTo, which plans portals/boats/taxis through the AANav world
    -- graph and only then walks the last stretch. Sending a cross-instance
    -- destination to MoveTo asks the navmesh for a point that is not on the
    -- mesh it is holding -- it answers "no route", which is indistinguishable
    -- from genuinely unreachable ground.
    --
    -- Only a POSITIVE mismatch routes cross-instance: an unreadable instance id
    -- on either side falls through to the ordinary MoveTo, matching the
    -- polarity WQZones:IsReachable documents. Guessing "another map" from a nil
    -- would send the bot through a portal to get somewhere it already is.
    local here = AA.WQZones and AA.WQZones:PlayerInstance()
    local there = AA.WQZones and AA.WQZones:Instance(cur.uiMapId)
    local crossInstance = (here ~= nil and there ~= nil and here ~= there)
        and type(AA.Navigation.WorldMoveTo) == "function"

    local function onTravelDone(ok, why)
        -- Generation-stamped: a STOP between issuing this move and the
        -- callback firing must not resume the FSM. See the file header.
        if self._gen ~= gen then return end
        if self._current ~= cur then return end

        -- A CROSS-INSTANCE ROUTE THAT LANDED US ON THE RIGHT MAP AND THEN
        -- FAILED IS NOT A FAILURE YET -- it is a journey that got us there and
        -- fell over on the last stretch, which is exactly what happens when the
        -- final approach is aimed at a z we could not know before arriving.
        -- The quest centre carries no height of its own (see _travelZ), and the
        -- player's height only becomes a usable estimate once we are standing
        -- on the destination map -- which, now, we are. So reset to pending and
        -- let the next tick issue an ordinary same-map MoveTo with a z that is
        -- finally meaningful, instead of marching into WORKING from wherever
        -- the route happened to stop.
        --
        -- One retry only: travelRetried latches, so a genuinely unreachable
        -- objective cannot ping-pong here and burn the whole quest budget.
        if not ok and crossInstance and not cur.travelRetried then
            local nowHere = AA.WQZones and AA.WQZones:PlayerInstance()
            if nowHere ~= nil and nowHere == there then
                cur.travelRetried = true
                cur.travelState = nil
                AA.Log:Debug("WorldQuests",
                    "quest %d: arrived on instance %s, re-pathing locally (%s)",
                    cur.questId, tostring(there), tostring(why))
                return
            end
        end

        cur.travelState = "arrived"
        if not ok then
            AA.Log:Debug("WorldQuests", "quest %d: travel issue (%s), attempting anyway",
                cur.questId, tostring(why))
        end
    end

    if crossInstance then
        AA.Log:Debug("WorldQuests",
            "quest %d is on instance %s (we are on %s), planning a world route",
            cur.questId, tostring(there), tostring(here))
        AA.Navigation:WorldMoveTo(c.x, c.y, self:_travelZ(c, cur.uiMapId), there, onTravelDone)
    else
        AA.Navigation:MoveTo(c.x, c.y, self:_travelZ(c, cur.uiMapId), onTravelDone)
    end
end

-- ---------------------------------------------------------------------------
-- WORKING
-- ---------------------------------------------------------------------------
-- Entered once on first arrival AND again after a stall-triggered re-path
-- (TRAVELING -> WORKING a second time for the SAME entry). Only the fields
-- that must reset on every arrival do; cur.startedAt (the budget clock) and
-- cur.repathed (the stall valve's one-shot latch) are deliberately left
-- alone on a re-entry -- see _admit's comment on why repathed lives on the
-- entry rather than here.
function WorldQuests:_beginWorking(cur)
    local now = self:_now()
    if not cur.startedAt then
        cur.startedAt = now
        self._stats.started = self._stats.started + 1
    end
    cur.lastPollAt = 0
    cur.lastProgressAt = now
    cur.objectivesSnapshot = nil
    self:_setState(STATE.WORKING)
end

function WorldQuests:_objectivesProgressed(prev, current)
    if not prev then return true end  -- first read: count it, so the stall clock starts clean
    if #prev ~= #current then return true end
    for i = 1, #current do
        local before, after = prev[i], current[i]
        if not before or (after.fulfilled or 0) > (before.fulfilled or 0) then return true end
    end
    return false
end

function WorldQuests:_pollObjectives(cur, now)
    local objs = AA.QuestRead:Objectives(cur.questId)
    if self:_objectivesProgressed(cur.objectivesSnapshot, objs) then
        cur.lastProgressAt = now
    end
    cur.objectivesSnapshot = objs
end

function WorldQuests:_isComplete(cur)
    if AA.QuestRead:IsComplete(cur.questId) then return true end
    local objs = cur.objectivesSnapshot
    if type(objs) ~= "table" or #objs == 0 then return false end
    for i = 1, #objs do
        if not objs[i].finished then return false end
    end
    return true
end

-- [WQ safety valve 2] no progress for wq.stall_sec: re-path once, blacklist
-- on the second stall. Always ends in blacklist-then-advance, never a loop.
function WorldQuests:_handleStall(cur, now)
    if not cur.repathed then
        cur.repathed = true
        cur.lastProgressAt = now  -- give the re-path a fresh window before judging it too
        cur.travelState = nil
        AA.Log:Debug("WorldQuests", "quest %d stalled, re-pathing once", cur.questId)
        self:_setState(STATE.TRAVELING)
        return
    end
    self:_blacklistAndAdvance(cur.questId, "stalled twice")
end

function WorldQuests:_tickWorking(gen)
    local cur = self._current
    if not cur then self:_setState(STATE.SCANNING) return end

    local now = self:_now()

    -- [WQ safety valve 1] per-quest time budget.
    if (now - (cur.startedAt or now)) >= cfg("quest_budget_sec") then
        self:_blacklistAndAdvance(cur.questId, "budget exceeded")
        return
    end

    if (now - (cur.lastPollAt or 0)) >= cfg("objective_poll_sec") then
        cur.lastPollAt = now
        self:_pollObjectives(cur, now)
    end
    if self._current ~= cur then return end  -- defensive: a poll must never itself advance the FSM

    if self:_isComplete(cur) then
        cur.completingSince = now
        self:_setState(STATE.COMPLETING)
        return
    end

    if (now - (cur.lastProgressAt or now)) >= cfg("stall_sec") then
        self:_handleStall(cur, now)
        return
    end

    -- wq_work.lua is Task 4/5 and may not exist yet -- see the file header.
    if AA.WQWork and type(AA.WQWork.Tick) == "function" then
        local ok, err = pcall(function() return AA.WQWork:Tick(cur) end)
        if not ok then
            AA.Log:Debug("WorldQuests", "quest %d: WQWork tick error: %s", cur.questId, tostring(err))
        end
    elseif not self._wqWorkWarned then
        self._wqWorkWarned = true
        AA.Log:Warn("WorldQuests", "AA.WQWork not loaded, so queued quests cannot be worked yet")
    end
end

-- ---------------------------------------------------------------------------
-- COMPLETING
-- ---------------------------------------------------------------------------
function WorldQuests:_tickCompleting(gen)
    local cur = self._current
    if not cur then self:_setState(STATE.SCANNING) return end

    if not AA.QuestRead:IsOnQuest(cur.questId) then
        -- World quests self-complete and drop out of the log on turn-in.
        self:_advance("completed")
        return
    end

    local now = self:_now()
    if (now - (cur.completingSince or now)) >= cfg("completion_grace_sec") then
        -- record.i (questInfoId) is the only turn-in-adjacent field the pack
        -- carries (see wq_pack.lua's pack-shape header) -- its absence is the
        -- best available signal that this record has nothing to wait on.
        local hasTurnInHint = cur.pack and cur.pack.i ~= nil
        if not hasTurnInHint then
            self:_blacklistAndAdvance(cur.questId, "never left the log")
        end
    end
end

-- ---------------------------------------------------------------------------
-- Advance / blacklist. Every exit from WORKING or COMPLETING funnels through
-- one of these two -- both clear self._current and return to SCANNING, never
-- leaving the FSM parked mid-quest.
-- ---------------------------------------------------------------------------
function WorldQuests:_advance(reason)
    local cur = self._current
    if cur and reason == "completed" then
        self._stats.completed = self._stats.completed + 1
        AA.Log:Info("WorldQuests", "quest %d complete", cur.questId)
    end
    self._current = nil
    self:_setState(STATE.SCANNING)
    self:_fireQueueChanged()
end

function WorldQuests:_blacklistAndAdvance(questId, reason)
    self._blacklist[questId] = reason
    self._stats.blacklisted = self._stats.blacklisted + 1
    AA.Log:Info("WorldQuests", "quest %d blacklisted: %s", questId, tostring(reason))
    self._current = nil
    self:_setState(STATE.SCANNING)
    self:_fireQueueChanged()
end

-- ---------------------------------------------------------------------------
-- The tick loop. Self-rescheduling rather than C_Timer.NewTicker, matching
-- aa/systems/interact.lua's shape: the generation captured at Start() is
-- what a Stop() invalidates, and there is no ticker handle to Cancel() that
-- would be more direct than the gen check anyway.
-- ---------------------------------------------------------------------------
function WorldQuests:_tick(gen)
    self:_handleCombatEdge()
    local st = self._state
    if st == STATE.SCANNING then self:_tickScanning(gen)
    elseif st == STATE.TRAVELING then self:_tickTraveling(gen)
    elseif st == STATE.WORKING then self:_tickWorking(gen)
    elseif st == STATE.COMPLETING then self:_tickCompleting(gen)
    end
end

function WorldQuests:_scheduleTick(gen)
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return end
    C_Timer.After(cfg("tick_interval_sec"), function()
        if self._gen ~= gen then return end  -- STOP (or a second Start) happened; drop it
        if not self._running then return end
        local ok, err = pcall(function() self:_tick(gen) end)
        if not ok then
            AA.Log:Error("WorldQuests", "tick error: %s", tostring(err))
        end
        if self._gen == gen and self._running then
            self:_scheduleTick(gen)
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

-- Degrades cleanly, never throws: if AA.QuestRead:Available() is false (or
-- either dependency is entirely missing), this logs why and returns false
-- without touching state or scheduling anything.
function WorldQuests:Start()
    self._gen = (self._gen or 0) + 1
    local gen = self._gen

    if not AA.QuestRead then
        AA.Log:Warn("WorldQuests", "cannot start: AA.QuestRead not loaded")
        return false
    end
    local avail, reason = AA.QuestRead:Available()
    if not avail then
        AA.Log:Warn("WorldQuests", "cannot start: quest read unavailable (%s)", tostring(reason))
        return false
    end
    if not AA.WQPack then
        AA.Log:Warn("WorldQuests", "cannot start: AA.WQPack not loaded")
        return false
    end

    self._running = true
    self._queue = {}
    self._current = nil
    self._blacklist = {}
    self._stats = { started = 0, completed = 0, blacklisted = 0, skipped = 0 }
    self._wqWorkWarned = false
    self._inCombat = false
    self._lastScanAt = nil  -- a fresh Start() must scan immediately, never wait out a stale stamp

    AA.Log:Info("WorldQuests", "started (gen %d)", gen)
    self:_setState(STATE.SCANNING)
    self:_scheduleTick(gen)
    return true
end

-- Bumps the generation FIRST, which is what actually stops every pending
-- continuation -- there is nothing else to cancel. Safe to call repeatedly
-- and when already stopped.
function WorldQuests:Stop()
    self._gen = (self._gen or 0) + 1
    self._running = false
    self._current = nil
    self:_setState(STATE.IDLE)
    if AA.RotationControl then pcall(function() AA.RotationControl:Disable() end) end
    AA.Log:Info("WorldQuests", "stopped")
end

function WorldQuests:IsRunning() return self._running end
function WorldQuests:State() return self._state end

-- A copy, not the live array: callers (the Task 6 panel) must not be able
-- to mutate the queue by holding this reference.
function WorldQuests:Queue()
    local out = {}
    for i = 1, #self._queue do out[i] = self._queue[i] end
    return out
end

function WorldQuests:Current() return self._current end

function WorldQuests:Stats()
    local s = self._stats
    return { started = s.started, completed = s.completed, blacklisted = s.blacklisted, skipped = s.skipped }
end

-- A copy, not the live table -- same reasoning as :Queue() above. Read by
-- the Task 6 panel's session-blacklist view.
function WorldQuests:Blacklist()
    local out = {}
    for questId, reason in pairs(self._blacklist) do out[questId] = reason end
    return out
end

-- The panel's "unblacklist" action. Only clears the flag -- the quest is
-- picked up again on the next SCANNING queue rebuild (once its live entry
-- reappears from AA.QuestRead:QuestsOnMap), not immediately re-queued here.
function WorldQuests:Unblacklist(questId)
    if not self._blacklist[questId] then return false end
    self._blacklist[questId] = nil
    AA.Log:Info("WorldQuests", "quest %d un-blacklisted", questId)
    return true
end

-- ---------------------------------------------------------------------------
-- USER QUEST EXCLUSIONS -- the panel's tick-list. See the EXCLUDED_KEY block
-- near the top of the file for the storage shape and the pruning window.
-- ---------------------------------------------------------------------------

-- Always a table, never nil: _admit indexes the result directly and a nil here
-- would turn "nothing excluded yet" into a hard error on the first scan of a
-- fresh profile.
function WorldQuests:_exclusions()
    local t = AA.Config:Get(EXCLUDED_KEY, nil)
    if type(t) ~= "table" then return {} end
    return t
end

function WorldQuests:IsExcluded(questId)
    return self:_exclusions()[tostring(questId)] ~= nil
end

-- excluded=true means the user UN-ticked the box (exclude it); false re-ticks.
-- The inversion lives at the call site in the panel, spelled out there, rather
-- than being hidden behind a "SetEnabled" that reads the other way round here.
function WorldQuests:SetExcluded(questId, excluded)
    if type(questId) ~= "number" then return false end
    local key = EXCLUDED_KEY .. "." .. tostring(questId)
    if excluded then
        AA.Config:Set(key, epochNow())
        AA.Log:Info("WorldQuests", "quest %d excluded by user", questId)
    else
        -- Config:Set writes the value straight into the node, so nil REMOVES
        -- the key. A re-ticked quest must leave no entry behind at all --
        -- a tombstone would keep occupying the pruning window for 30 days and
        -- would read as "still excluded" to any future :Exclusions() consumer.
        AA.Config:Set(key, nil)
        AA.Log:Info("WorldQuests", "quest %d re-included by user", questId)
    end
    -- The queue was built against the OLD answer, so it is now stale. Firing
    -- the existing signal is what makes the panel re-run its admission
    -- readout, and _buildQueue re-runs on the next SCANNING pass anyway.
    self:_fireQueueChanged()
    return true
end

-- A copy, not the live config node -- same reasoning as :Queue() and
-- :Blacklist(): a caller must not be able to edit persisted settings by
-- holding this reference.
function WorldQuests:Exclusions()
    local out = {}
    for k, v in pairs(self:_exclusions()) do out[k] = v end
    return out
end

-- Drops exclusions older than EXCLUSION_TTL_SEC and returns how many went.
-- Called from the panel (once, when it is built) rather than from the FSM:
-- exclusions can only be CREATED through the panel, so that is the only place
-- the table can have grown, and pruning there keeps Start()'s behaviour
-- untouched. A dead id left in the table until then costs nothing -- it simply
-- never matches a live quest.
function WorldQuests:PruneExclusions()
    local now = epochNow()
    if now <= 0 then return 0 end  -- no readable wall clock: never prune blind

    local kept, dropped, changed = {}, 0, false
    for k, v in pairs(self:_exclusions()) do
        if type(v) ~= "number" then
            -- A corrupt or hand-edited entry is RE-STAMPED, not dropped:
            -- silently discarding a customer's explicit "never do this one" is
            -- worse than carrying it another 30 days.
            kept[k] = now
            changed = true
        elseif (now - v) < EXCLUSION_TTL_SEC then
            kept[k] = v
        else
            dropped = dropped + 1
            changed = true
        end
    end
    if changed then
        AA.Config:Set(EXCLUDED_KEY, kept)
        if dropped > 0 then
            AA.Log:Debug("WorldQuests", "pruned %d expired quest exclusion(s)", dropped)
        end
    end
    return dropped
end

-- Read-only admission probe, for the panel's quest-selection list. Returns
-- (true, nil) or (false, reason) -- the SAME reason string _buildQueue logs,
-- because this calls the SAME _admit rather than re-deriving the rule. A
-- second copy of the eligibility logic would agree with the engine on the day
-- it was written and drift from it by the next patch, which is exactly the
-- failure the readout exists to prevent.
--
-- Touches no FSM state: _admit only reads, and its return value is discarded
-- here.
function WorldQuests:Inspect(questId, uiMapId)
    local entry, reason = self:_admit(questId, uiMapId)
    if entry then return true, nil end
    return false, reason
end

-- Manual skip: session-blacklist, drop from the queue, and if it is the
-- quest currently being worked, abandon it and return to SCANNING on the
-- very next tick rather than waiting out its budget.
function WorldQuests:Skip(questId, reason)
    self._blacklist[questId] = reason or "manual skip"
    self._stats.skipped = self._stats.skipped + 1
    for i = #self._queue, 1, -1 do
        if self._queue[i].questId == questId then table.remove(self._queue, i) end
    end
    if self._current and self._current.questId == questId then
        self._current = nil
        self:_setState(STATE.SCANNING)
    end
    AA.Log:Info("WorldQuests", "quest %d skipped: %s", questId, tostring(reason or "manual"))
    self:_fireQueueChanged()
end

AA.WorldQuests = WorldQuests
return WorldQuests
