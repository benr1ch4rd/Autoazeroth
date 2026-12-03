-- aa/systems/wq_live.lua
-- AA.WQLive -- build a pack-SHAPED World Quest record from the LIVE client
-- APIs, for quests the offline data pack has never heard of.
--
-- === WHY THIS EXISTS ========================================================
--
-- Measured in game 2026-09-07 (docs/superpowers/plans/2026-09-07-wq-live-
-- fallback.md): all ELEVEN world quests live on Silvermoon City, Voidstorm
-- and Harandar were rejected by aa/systems/world_quests.lua's _admit with
-- "not in pack". The pack was generated 2026-08-13; those quest ids
-- (87759-93579) postdate it. The engine was behaving exactly as specified
-- and therefore doing NOTHING in current content. An offline pack goes stale
-- every patch by construction, so regenerating it fixes today and re-breaks
-- at the next content push.
--
-- The same eleven quests are fully described by C_QuestLog.GetQuestObjectives
-- RIGHT NOW -- objective text, objective type, required count and completion
-- state -- read here through aa/systems/quest_read.lua's laundered facade
-- (the project's single-reader rule [QST-10]/[WQ-10]; this file never touches
-- C_QuestLog or C_TaskQuest itself).
--
-- === WHY A SEPARATE MODULE, NOT AN EXTENSION OF wq_pack.lua =================
--
-- wq_pack.lua's ENTIRE documented contract is that :Quest() returning nil
-- means SKIP: "Callers must never ask 'is this quest known?' separately and
-- must never substitute a fallback -- a nil record IS the answer." Teaching
-- that module to synthesise a substitute would contradict the rule at
-- exactly the place the rule lives, and would make a pack miss and a live
-- guess indistinguishable to every future reader of that file.
--
-- So the pack loader keeps saying nil, and the ONE consumer that already
-- interprets nil -- world_quests.lua's _admit, which its own header calls out
-- as the single place admission is decided -- is where the fallback is
-- chosen. UNCONDITIONALLY since 2026-09-07 -- the wq.live_fallback setting
-- that used to gate it was deleted, key and all; see world_quests.lua's header.
--
-- === A SYNTHESISED RECORD IS MARKED THREE TIMES =============================
--
-- Nothing downstream may ever confuse one of these with a pack record:
--
--   record.live = true            -- record-level flag; wq_work.lua branches
--                                    on THIS and nothing else
--   record.source = "live"        -- human-readable, for logs and the panel
--   objective.s   = "live"        -- the pack's own provenance field (packs
--                                    use "wh"/"tdb"), so a per-objective read
--                                    is self-describing too
--
-- And the field a pack record is matched on is deliberately ABSENT:
-- objective.id is nil on every synthesised objective, because the live API
-- gives names in prose and no entry ids at all. wq_work.lua's strict
-- id-matching path is therefore structurally unreachable for these records,
-- and its name-matching path is reachable ONLY for them.
--
-- === WHAT IS SUPPORTED, AND WHAT IS DECLARED UNSUPPORTED ====================
--
-- Live objective `type` string -> packed objective type:
--
--   "monster"     -> 0 (Monster), or 3 (TalkTo) when the text is a talk
--                    phrasing ("Speak with X", "Talk to X"). Blizzard types
--                    a TalkTo objective as "monster"; routing on the text is
--                    the same technique aa/systems/quest_engine.lua already
--                    uses to split the hunter TAME objective out of its
--                    "object" siblings.
--   "object"      -> 2 (GameObject)
--
--   "progressbar" -> UNSUPPORTED, DELIBERATELY, and this is the 4-of-11 case.
--       A progressbar objective carries no count at all -- only a percentage
--       ("Subdue Creatures or Kill Players (0%)"). There is no packed type
--       that means it, and more importantly the whole completion pipeline
--       downstream reads COUNTS: world_quests.lua's _objectivesProgressed
--       compares numFulfilled between polls and _isComplete reads `finished`
--       per objective, and wq_work.lua's objectivesAdvanced does the same.
--       A percentage-driven objective needs a different progress signal --
--       one quest_read.lua does not expose today -- plus a new objective
--       type threaded through SUPPORTED_OBJECTIVE_TYPES and a handler in
--       wq_work.lua. That is a design change, not a mapping, so it is NOT
--       being smuggled in here. Such a quest is rejected by NAME in the skip
--       reason ("live: unsupported objective type 'progressbar'") so the
--       readout says why rather than silently dropping it.
--
--   anything else ("item", "log", "player", ...) -> unsupported, same shape.
--
-- One unsupported objective disqualifies the WHOLE quest -- the identical
-- rule world_quests.lua already applies to packed objective types, for the
-- identical reason (a quest that can never complete would otherwise sit in
-- the queue burning a budget window).
--
-- === NO CENTRE IS SYNTHESISED, ON PURPOSE ===================================
--
-- A synthesised record carries NO objective `c` and NO quest-level `c`. That
-- is not an omission: both consumers already end their centre chain in a LIVE
-- read of the same data, and reusing that is strictly better than inventing a
-- fourth copy of it here.
--
--   world_quests.lua:_locateCentre  objective.c -> record.c -> AA.QuestRead:
--                                   Location(questId, uiMapId)
--   wq_work.lua:_resolveCentre      objective.c -> record.c -> AA.QuestRead:
--                                   Location(questId, uiMapId), then the
--                                   z=0 ground probe
--
-- With both `c` fields absent, each falls through to AA.QuestRead:Location on
-- its own, unmodified. That is the "verify the existing path rather than
-- duplicate it" requirement, discharged by construction.
--
-- (Recorded so it is not rediscovered: C_TaskQuest.GetQuestLocation returns a
-- MAP-NORMALISED position while packed centres are world coordinates. Those
-- two spaces already meet in _locateCentre and _resolveCentre today, for any
-- packed record whose objectives carry no `c` -- so this is a pre-existing
-- question about that fallback, not one this module introduces, and it is
-- deliberately not "fixed" here where it would be invisible.)
local Host, AA = ...

-- === EVERY SHARED UPVALUE IS DECLARED HERE, ABOVE THE FUNCTIONS THAT CLOSE
-- OVER IT. A local declared BELOW a closure resolves inside that closure to a
-- nil GLOBAL under Lua 5.1 -- silently, so the feature would record nothing
-- and never say why.

-- Trailing verbs an objective phrase ends with. Stripped before the noun
-- phrase is taken, so "Banners Placed" yields "Banners" and not "Placed".
local TRAILING_VERBS = {
    activated = true, assisted = true, awakened = true, banished = true,
    broken = true, burned = true, captured = true, cleansed = true,
    cleared = true, closed = true, collected = true, completed = true,
    culled = true, deactivated = true, defeated = true, defended = true,
    defused = true, delivered = true, destroyed = true, discovered = true,
    disabled = true, dispatched = true, dispelled = true, eliminated = true,
    escorted = true, examined = true, extinguished = true, fed = true,
    felled = true, found = true, freed = true, gathered = true,
    healed = true, helped = true, interrupted = true, killed = true,
    lit = true, looted = true, obtained = true,
    opened = true, placed = true, planted = true, protected = true,
    pulled = true, purged = true, purified = true, quelled = true,
    recovered = true, rekindled = true, released = true, removed = true,
    repaired = true, repelled = true, rescued = true, restored = true,
    retrieved = true, returned = true, routed = true, saved = true,
    slain = true, slaughtered = true, slew = true, smashed = true,
    stopped = true, subdued = true, tamed = true, thawed = true,
    used = true, vanquished = true, watered = true,
}

-- Live objective `type` strings this module can turn into a packed type.
-- "progressbar" is INTENTIONALLY ABSENT -- see the file header.
local LIVE_TYPE = {
    monster = 0,
    object  = 2,
}

local MIN_NAME_LEN = 3

local WQLive = {}

-- === NAME EXTRACTION ========================================================
-- Turns objective prose into the noun phrase naming the thing in the world.
-- Kept as plain local functions (no `self`) so no method accumulates their
-- locals -- the same style aa/systems/wq_work.lua uses for its small helpers.

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- A candidate is only a NAME if it carries real letters. Punctuation-only
-- residue ("...", "--") would otherwise pass a plain length test and then
-- normalise to the empty string at match time, where it would match nothing
-- and look like "the mob is not spawned yet" instead of "this text named
-- nothing". Rejecting it here makes the quest skip loudly at admission.
local function hasLetters(s)
    return #(s:gsub("%A", "")) >= MIN_NAME_LEN
end

-- "0/20 Lightbloom Spores slain" -> "Lightbloom Spores slain"
-- "Subdue Creatures or Kill Players (0%)" -> "Subdue Creatures or Kill Players"
local function stripCount(text)
    local s = trim(text)
    s = s:gsub("^%d[%d,]*%s*/%s*%d[%d,]*%s*", "")
    s = s:gsub("^%(%d+%%%)%s*", "")
    s = s:gsub("%s*%(%d+%%%)%s*$", "")
    return trim(s)
end

-- Strip trailing verbs, up to three deep ("... Banners Placed" -> "Banners").
local function stripVerbs(s)
    for _ = 1, 3 do
        local head, last = s:match("^(.-)%s+([%a']+)$")
        if not (head and last) then return s end
        if not TRAILING_VERBS[last:lower()] then return s end
        s = trim(head)
    end
    return s
end

-- The last maximal run of Capitalised words. "Shut off Main Control Valve"
-- -> "Main Control Valve"; "Speak with Decimus to begin" -> "Decimus". Same
-- family as aa/systems/quest_engine.lua's _killHintFromText (which takes the
-- last single capitalised word), widened to a multi-word run because a WQ
-- target is usually named with two or three.
local function lastCapRun(s)
    local best, run
    for word, gap in s:gmatch("([%w'%-]+)(%s*)") do
        if word:match("^%u") then
            run = run and (run .. " " .. word) or word
        else
            if run then best = run end
            run = nil
        end
        if gap == "" then break end
    end
    if run then best = run end
    return best
end

-- The public extractor. Returns the noun phrase, or nil when the text names
-- nothing usable -- and nil is a REJECTION, never a licence to widen the
-- search: an objective with no id (live records have none) and no name has
-- nothing to match on, and guessing by proximity is the exact behaviour the
-- owner ruled out.
function WQLive.NameFromText(text)
    if type(text) ~= "string" then return nil end
    local s = stripCount(text)
    if s == "" then return nil end

    -- Talk phrasing: the NPC is the head, everything after is scenery.
    local who = s:match("^[Ss]peak with%s+(.+)$")
             or s:match("^[Ss]peak to%s+(.+)$")
             or s:match("^[Tt]alk to%s+(.+)$")
    if who then s = who end

    s = s:gsub("%s+to%s+%l.*$", "")      -- "... to begin"
    s = s:gsub("%s+at%s+.*$", "")        -- "... at the Gate of ..."
    s = s:gsub("%s+in%s+the%s+.*$", "")
    s = s:gsub("%s+near%s+.*$", "")
    s = s:gsub("%s+inside%s+.*$", "")
    s = s:gsub("%s+outside%s+.*$", "")
    s = stripVerbs(trim(s))
    if s == "" then return nil end

    local run = lastCapRun(s)
    local best = (run and hasLetters(run)) and run or (hasLetters(s) and s or nil)
    return best
end

-- === NAME MATCHING ==========================================================
-- Shared with aa/systems/wq_work.lua, which calls WQLive.Matches for its
-- name-based candidate search. Lives here, beside the extractor that produced
-- the phrase, so the two halves of the technique cannot drift apart.

-- Lowercase, punctuation to space, crude per-word singularisation, collapsed
-- whitespace. Singularisation is what lets "Egg Sacs" reach "Spider Egg Sac"
-- and "Lightbloom Spores" reach "Lightbloom Spore" -- objective prose is
-- plural far more often than a creature name is.
function WQLive.Normalise(s)
    if type(s) ~= "string" then return nil end
    s = s:lower():gsub("[^%a%d]+", " ")
    local out = {}
    for w in s:gmatch("%S+") do
        if #w > 3 then
            w = w:gsub("ies$", "y"):gsub("ses$", "s"):gsub("([^s])s$", "%1")
        end
        out[#out + 1] = w
    end
    return table.concat(out, " ")
end

-- Containment in EITHER direction after normalisation, because both happen:
-- the objective may name the mob more specifically than the client does
-- ("Iron Horde Commander Kull'krosh" vs "General Kull'krosh") or less
-- ("Banners" vs "Sunsworn Banner"). Below four characters only an exact
-- match counts -- a two-letter substring would match half a zone.
function WQLive.Matches(objectName, extracted)
    local a = WQLive.Normalise(objectName)
    local b = WQLive.Normalise(extracted)
    if not a or not b or a == "" or b == "" then return false end
    if #a < 4 or #b < 4 then return a == b end
    return a:find(b, 1, true) ~= nil or b:find(a, 1, true) ~= nil
end

-- === OBJECTIVE MAPPING ======================================================

-- Blizzard types a "Speak with X" objective as `monster`. Route it to packed
-- type 3 (TalkTo) so wq_work.lua hands it to AA.Interact rather than to the
-- combat handler, which would search the hostile bucket for a friendly NPC,
-- find nothing and stall the quest out for no reason.
local function isTalkPhrasing(text)
    local s = stripCount(text):lower()
    return s:find("^speak with ") ~= nil
        or s:find("^speak to ") ~= nil
        or s:find("^talk to ") ~= nil
end

-- One laundered objective -> one packed-shape objective, or (nil, reason).
function WQLive._mapObjective(o)
    local liveType = o.type
    if type(liveType) ~= "string" then
        return nil, "objective has no readable type"
    end
    local packedType = LIVE_TYPE[liveType]
    if packedType == nil then
        return nil, "unsupported objective type '" .. liveType .. "'"
    end

    local text = o.text
    if type(text) ~= "string" or text == "" then
        return nil, "objective has no text to name a target from"
    end

    local name = WQLive.NameFromText(text)
    if not name then
        return nil, "no target name in objective text"
    end

    if packedType == 0 and isTalkPhrasing(text) then packedType = 3 end

    local amount = o.required
    if type(amount) ~= "number" or amount < 1 then amount = 1 end

    -- `id` is deliberately absent, not nil-assigned: there is no entry id in
    -- live data and a synthesised record must never look like it has one.
    -- `c` is deliberately absent too -- see the file header.
    return { t = packedType, n = amount, s = "live", name = name }, nil
end

-- === THE PUBLIC ENTRY POINT =================================================
-- Returns (record, nil) or (nil, reason). The caller is
-- world_quests.lua:_admit and nowhere else, on every quest the pack misses --
-- there is no setting gating it any more.
-- `uiMapId` is accepted for call-site symmetry with AA.WQPack:Quest(questId,
-- uiMapId) and is deliberately unused: nothing synthesised here is per-map.
function WQLive:Synthesise(questId, uiMapId)
    if type(questId) ~= "number" then return nil, "bad quest id" end
    if not (AA.QuestRead and type(AA.QuestRead.Objectives) == "function") then
        return nil, "AA.QuestRead not available"
    end

    local ok, objs = pcall(function() return AA.QuestRead:Objectives(questId) end)
    if not ok or type(objs) ~= "table" or #objs == 0 then
        return nil, "no live objectives"
    end

    local out = {}
    for i = 1, #objs do
        local mapped, why = WQLive._mapObjective(objs[i])
        if not mapped then
            -- Whole-quest rejection on ONE unsupported objective -- the same
            -- rule world_quests.lua applies to packed types. See the header.
            return nil, why
        end
        out[i] = mapped
    end

    AA.Log:Debug("WQLive", "quest %d: synthesised %d objective(s) from live data",
        questId, #out)

    return {
        live   = true,
        source = "live",
        o      = out,
        -- No `i` (questInfoId): live data has none. world_quests.lua's
        -- COMPLETING grace path already reads `pack.i ~= nil` as "is there a
        -- turn-in hint", and for a synthesised record the honest answer is
        -- no -- so its existing "never left the log" blacklist applies, which
        -- is the correct fail-safe for a record built from guesses.
        -- No `c`: see the header on why the centre is resolved live instead.
    }, nil
end

AA.WQLive = WQLive
return WQLive
