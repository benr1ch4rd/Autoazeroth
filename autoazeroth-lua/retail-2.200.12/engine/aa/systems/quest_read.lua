-- aa/systems/quest_read.lua
-- AA.QuestRead -- the ONLY place World Quest state is read from the client.
--
-- Under ForceTaint_Strong every value a Blizzard API returns can be a Secret
-- Value. Booleans cannot be laundered at all, so each one below carries a
-- deliberately chosen fail-safe default:
--
--   IsComplete        false -- wrong-true abandons a quest mid-way
--   IsOnQuest         false -- never act on a quest we may not hold
--   ReadyForTurnIn    false -- wrong-true strands us at a turn-in
--   IsFlaggedComplete false -- wrong-true silently skips available quests
--   HasQuestData      false -- assume not loaded yet; wrong-true reads a
--                        not-yet-loaded quest's 0-valued rewards as real
--                        answers, wrong-false only costs one scan pass
--   TagInfo.isElite   false -- assume not elite; wrong-true would make the
--                        bot avoid ordinary quests if avoidance is ever added
--
-- This is not theoretical. MD/02-engine/read-laundering-audit.md B3-B6 records
-- `== true` comparisons against these exact calls resolving permanently nil,
-- with the consequence that the bot NEVER HANDS QUESTS IN -- a silent stall
-- with no error. V1's world_quests.lua also leaked a Secret out of its
-- safeCall wrapper into four unguarded callers (B1-B2). Both are avoided by
-- funnelling every read through here.
--
-- Numbers use AA.UnwrapNum. NEVER tonumber(secret) -- it returns nil and the
-- real value silently becomes a default (the documented F1 bug).
local Host, AA = ...

local QuestRead = { _available = nil, _reason = nil }

local function tq() return AA.Host.C_TaskQuest end
local function ql() return AA.Host.C_QuestLog end

-- ---------------------------------------------------------------------------
-- Availability. Probed once and cached: if the API is not usable we want one
-- clear message, not one per tick.
-- ---------------------------------------------------------------------------
function QuestRead:Available()
    if self._available ~= nil then return self._available, self._reason end
    local t = tq()
    if type(t) ~= "table" then
        self._available, self._reason = false, "C_TaskQuest not visible"
    elseif type(t.GetQuestsOnMap) ~= "function"
       and type(t.GetQuestsForPlayerByMapID) ~= "function" then
        self._available, self._reason = false, "no quests-on-map call"
    elseif type(ql()) ~= "table" then
        self._available, self._reason = false, "C_QuestLog not visible"
    else
        self._available, self._reason = true, nil
    end
    return self._available, self._reason
end

-- ---------------------------------------------------------------------------
-- Which world quests are live on a map. Returns a plain array, never nil.
-- ---------------------------------------------------------------------------
function QuestRead:QuestsOnMap(uiMapId)
    local out = {}
    if not self:Available() or not uiMapId then return out end
    local t = tq()
    local fn = t.GetQuestsOnMap or t.GetQuestsForPlayerByMapID
    local ok, res = pcall(fn, uiMapId)
    if not ok or type(res) ~= "table" then return out end
    for i = 1, #res do
        local e = res[i]
        if type(e) == "table" then
            local id = AA.UnwrapNum(e.questID or e.questId)
            if id and id > 0 then
                out[#out + 1] = {
                    questId      = id,
                    x            = AA.UnwrapNum(e.x),
                    y            = AA.UnwrapNum(e.y),
                    isWorldQuest = self:IsWorldQuest(id),
                }
            end
        end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- Is this task quest actually a WORLD quest?
--
-- MEASURED IN-GAME 2026-08-10 (agent bridge, build 2.151.4): GetQuestsOnMap
-- returns TASK quests, of which world quests are only a subset. uiMap 1978 gave
-- 52 entries -- 29 world quests and 23 bonus objectives; uiMap 2393 gave 10
-- entries and NOT ONE was a world quest. Without this test the engine would
-- queue bonus objectives as world quests and then wonder why they have no
-- time limit and no reward.
--
-- Default FALSE on an unreadable value, which is the direction that costs a
-- skipped quest rather than a wrongly-queued bonus objective -- the failure
-- this exists to prevent.
--
-- QuestUtils_IsQuestWorldQuest is a Blizzard global, confirmed present. The
-- C_QuestLog.IsWorldQuest fallback agreed with it on every quest probed.
function QuestRead:IsWorldQuest(questId)
    local fn = QuestUtils_IsQuestWorldQuest
    if type(fn) ~= "function" then
        fn = ql() and ql().IsWorldQuest
    end
    if type(fn) ~= "function" then return false end
    return AA.SafeBool(false, fn, questId)
end

function QuestRead:TimeLeftSeconds(questId)
    if not self:Available() then return nil end
    local fn = tq().GetQuestTimeLeftSeconds
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, questId)
    if not ok then return nil end
    return AA.UnwrapNum(v)
end

-- Coarse, multi-day-horizon counterpart to TimeLeftSeconds. Per the
-- worldquestslist-analysis.md section 5 clean-room finding: seconds is for
-- close-to-expiry countdowns, minutes is for anything that can run for
-- days (the addon's own usage split, not a documented precision guarantee).
-- Same "possibly unavailable, never throw" contract as every other read
-- here.
function QuestRead:TimeLeftMinutes(questId)
    if not self:Available() then return nil end
    local fn = tq().GetQuestTimeLeftMinutes
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, questId)
    if not ok then return nil end
    return AA.UnwrapNum(v)
end

-- RETURNS WORLD COORDINATES, not the map-normalised pair the API hands back.
--
-- C_TaskQuest.GetQuestLocation returns a position NORMALISED to the map, 0..1.
-- Every consumer of this function compares the result against the player's
-- ObjectPosition, which is in WORLD units, so returning the raw pair silently
-- mixes two coordinate spaces. MEASURED 2026-09-07, quest 92195 on uiMap 2393:
--
--     GetQuestLocation  ->  0.8986, 0.7852        (normalised)
--     player            ->  8613.1, -4700.6       (world)
--     naive distance    ->  9811.9                (meaningless)
--
-- That number then drives BOTH the nearest-first queue ordering and the travel
-- target, so a quest sorts wrongly and is walked to a garbage coordinate. The
-- bug is pre-existing and fires for any pack record whose objectives carry no
-- centre; a live-synthesised record has no centre at all, so it fires on EVERY
-- live quest.
--
-- C_Map.GetWorldPosFromMapPos does the conversion, and its output maps EXACTLY
-- onto ObjectPosition with no axis swap -- round-trip verified live by
-- converting the player's own map position back:
--     map 0.4865, 0.6199 -> world 8613.1, -4700.6  vs ObjectPosition 8613.1, -4700.6
--     delta 0.0, 0.0     (swapped would have been -13313.7, 13313.7)
--
-- If the conversion is unavailable or fails, returns NIL rather than the
-- normalised pair: a caller that gets nil falls through to its own "no centre"
-- path, whereas one handed a 0..1 value treats it as a world position and acts
-- on it.
function QuestRead:Location(questId, uiMapId)
    if not self:Available() then return nil end
    local fn = tq().GetQuestLocation
    if type(fn) ~= "function" then return nil end
    local ok, x, y = pcall(fn, questId, uiMapId)
    if not ok then return nil end
    x, y = AA.UnwrapNum(x), AA.UnwrapNum(y)
    if not x or not y then return nil end

    local conv = C_Map and C_Map.GetWorldPosFromMapPos
    if type(conv) ~= "function" then return nil end
    -- Through Unlock only: called directly it throws (Vector2DMixin).
    local unlock = AA.Host and AA.Host.Unlock
    local ok2, _, pos = pcall(unlock, conv, uiMapId, { x = x, y = y })
    if not ok2 or type(pos) ~= "table" then return nil end
    local wx, wy = AA.UnwrapNum(pos.x), AA.UnwrapNum(pos.y)
    if not wx or not wy then return nil end
    return wx, wy
end

-- NO :MapLocation HERE ANY MORE. It existed for one caller -- the World
-- Quests panel's "location" column, which the owner deleted on 2026-09-07
-- ("can we remove loaction") -- and returned the NORMALISED 0..1 pair that
-- :Location deliberately withholds. With no caller left it is removed rather
-- than kept as a display-only escape hatch nothing displays: the whole point
-- of :Location's contract is that a 0..1 pair must not be reachable from a
-- facade the movement code also uses.

-- ---------------------------------------------------------------------------
-- The boolean quartet. Each default is chosen to fail toward doing less.
-- ---------------------------------------------------------------------------
function QuestRead:IsOnQuest(questId)
    local fn = ql() and ql().IsOnQuest
    if type(fn) ~= "function" then return false end
    return AA.SafeBool(false, fn, questId)
end

function QuestRead:IsComplete(questId)
    local fn = ql() and ql().IsComplete
    if type(fn) ~= "function" then return false end
    return AA.SafeBool(false, fn, questId)
end

function QuestRead:ReadyForTurnIn(questId)
    local fn = ql() and ql().ReadyForTurnIn
    if type(fn) ~= "function" then return false end
    return AA.SafeBool(false, fn, questId)
end

function QuestRead:IsFlaggedComplete(questId)
    local fn = ql() and ql().IsQuestFlaggedCompleted
    if type(fn) ~= "function" then return false end
    return AA.SafeBool(false, fn, questId)
end

-- ---------------------------------------------------------------------------
-- The quest-data-load gate. HaveQuestData is a Blizzard GLOBAL, not a member
-- of C_QuestLog or C_TaskQuest -- it answers exactly one question: has this
-- quest's reward/tag data arrived from the server yet? Every reward and tag
-- API (GetQuestLogRewardXP, GetQuestTagInfo, ...) returns 0/false-shaped
-- values -- not nil, not an error -- for a quest whose data has not loaded,
-- so nothing downstream can tell "genuinely empty" from "not here yet"
-- without this gate. See worldquestslist-analysis.md section 2 for the
-- clean-room evidence (a shipping addon gates every reward read on this
-- exact call).
--
-- Boolean, so under forced taint it cannot be laundered at all: it must go
-- through AA.SafeBool with a deliberately chosen default. Default is FALSE
-- ("assume not loaded yet"). Being wrong that way costs one wasted scan
-- pass -- world_quests.lua's admission check skips and retries on a false
-- reading, it never blacklists. A wrong-TRUE default would do the opposite:
-- it would let a not-yet-loaded quest's zero-valued rewards be read as real
-- answers -- the silent-wrong-data failure this whole file exists to guard
-- against.
-- ---------------------------------------------------------------------------
function QuestRead:HasQuestData(questId)
    local fn = HaveQuestData
    if type(fn) ~= "function" then return false end
    return AA.SafeBool(false, fn, questId)
end

-- ---------------------------------------------------------------------------
-- Quest IDENTITY -- title and home zone. Purely ADDITIVE: no existing caller
-- reads either, and nothing above changes shape. They exist because the World
-- Quests panel's quest-selection list has to show the customer "Ensporcelled",
-- "Harandar" -- not "#92195 on 2413" -- and the project rule is that every
-- C_TaskQuest/C_QuestLog read lands in this file and nowhere else, panels
-- included.
--
-- MEASURED (MD/retail/03-api/wow-api-bible.md note 7, probed from inside an arena
-- against other continents): title via C_TaskQuest.GetQuestInfoByQuestID and
-- zone via C_TaskQuest.GetQuestZoneID both resolve for REMOTE maps, so they
-- are readable for every quest QuestsOnMap returns -- not only the one being
-- worked. Only REWARD reads needed a preload.
--
-- Returns nil rather than a placeholder when nothing is readable, so the
-- caller decides what "unknown" looks like on screen.
-- ---------------------------------------------------------------------------
function QuestRead:Title(questId)
    local t = tq()
    local fn = (type(t) == "table") and t.GetQuestInfoByQuestID or nil
    if type(fn) == "function" then
        -- A string can be a Secret Value too -- a raw one would poison every
        -- SetText and comparison it reaches, so it goes through AA.Unwrap
        -- exactly like the non-boolean reads above.
        local ok, name = pcall(fn, questId)
        if ok then
            name = AA.Unwrap(name)
            if type(name) == "string" and name ~= "" then return name end
        end
    end
    -- C_QuestLog.GetTitleForQuestID resolves even before a quest is in the log
    -- (MD/retail/08-content/questing.md [QST-3.2]) and is the fallback the rest of
    -- the engine already uses -- see aa/systems/quest_state.lua.
    local fn2 = ql() and ql().GetTitleForQuestID
    if type(fn2) ~= "function" then return nil end
    local ok2, title = pcall(fn2, questId)
    if not ok2 then return nil end
    title = AA.Unwrap(title)
    if type(title) == "string" and title ~= "" then return title end
    return nil
end

-- The uiMapId a quest belongs to -- an ID, NOT a map name. Turning an id into
-- a name is C_Map's job, and C_Map is not a quest read, so it deliberately
-- stays with the caller (see aa/scripts/world-quests/panel.lua's
-- currentUiMapId comment on the same boundary).
function QuestRead:ZoneId(questId)
    local t = tq()
    local fn = (type(t) == "table") and t.GetQuestZoneID or nil
    if type(fn) ~= "function" then return nil end
    local ok, id = pcall(fn, questId)
    if not ok then return nil end
    return AA.UnwrapNum(id)
end

-- ---------------------------------------------------------------------------
-- Quest classification -- the real quest-type taxonomy (worldQuestType /
-- rarity / elite), distinct from the objective-MECHANIC axis
-- world_quests.lua's SUPPORTED_OBJECTIVE_TYPES filters on (monster/item/
-- talk-to/...). See worldquestslist-analysis.md section 4. Field names
-- follow C_QuestLog.GetQuestTagInfo's documented positional return.
-- isElite is the one boolean in the tuple and is laundered separately
-- from the numeric fields (see the file header's polarity table);
-- everything else here is numeric, including allowDisplayPastCritical,
-- which despite its name is a display-mode enum, not a flag.
-- ---------------------------------------------------------------------------
-- TWO RETURN SHAPES, BOTH HANDLED. The positional tuple below is what this
-- function was written against; the live client (measured 2026-09-07) hands
-- back a single TABLE { tagID, tagName, worldQuestType, isElite, quality,
-- displayExpiration } instead. Read positionally, that table lands in `tagID`
-- and every other field comes back nil -- so worldQuestType would be nil for
-- every quest and the panel's "PvP / Pet Battle / World Boss" labels would
-- silently never render. Branching on the first return's TYPE covers both
-- without guessing which client we are on.
--
-- `quality` and `rarity` are the same number under two names in the two
-- shapes; both keys are published so neither caller spelling breaks.
function QuestRead:TagInfo(questId)
    local fn = ql() and ql().GetQuestTagInfo
    if type(fn) ~= "function" then return nil end
    local ok, tagID, tagName, worldQuestType, rarity, isElite, tradeskillLineIndex, allowDisplayPastCritical =
        pcall(fn, questId)
    if not ok then return nil end

    -- The discriminator is "a table AND nothing after it". `type(x) == "table"`
    -- alone is NOT enough: a Secret Value is opaque and may itself type as a
    -- table, and the tuple form hands back SEVEN of them -- taking the table
    -- branch on that would read tagName/worldQuestType as nil off a secret and
    -- report "no tag" for every quest under taint, which is precisely the
    -- silent-wrong-answer class this file exists to prevent. The single-return
    -- table form is the only shape where the SECOND return is genuinely absent.
    if type(tagID) == "table" and tagName == nil and worldQuestType == nil then
        local t = tagID
        local quality = AA.UnwrapNum(t.quality)
        return {
            tagID              = AA.UnwrapNum(t.tagID),
            tagName            = AA.Unwrap(t.tagName),
            worldQuestType     = AA.UnwrapNum(t.worldQuestType),
            rarity             = quality,
            quality            = quality,
            isElite            = AA.SafeBool(false, function() return t.isElite end),
            displayExpiration  = AA.SafeBool(false, function() return t.displayExpiration end),
            tradeskillLineIndex = AA.UnwrapNum(t.tradeskillLineIndex),
        }
    end

    local q = AA.UnwrapNum(rarity)
    return {
        tagID                    = AA.UnwrapNum(tagID),
        tagName                  = AA.Unwrap(tagName),
        worldQuestType           = AA.UnwrapNum(worldQuestType),
        rarity                   = q,
        quality                  = q,
        isElite                  = AA.SafeBool(false, function() return isElite end),
        tradeskillLineIndex      = AA.UnwrapNum(tradeskillLineIndex),
        allowDisplayPastCritical = AA.UnwrapNum(allowDisplayPastCritical),
    }
end

-- ---------------------------------------------------------------------------
-- Objective progress. `finished` is a boolean and therefore fail-safe false --
-- an objective wrongly read as unfinished costs extra work, one wrongly read
-- as finished ends the quest early.
--
-- `text` is the objective's display prose ("0/20 Lightbloom Spores slain").
-- Purely ADDITIVE -- every existing consumer reads fulfilled/required/
-- finished/type and is unaffected. It is exposed because it is the only place
-- the live API names an objective's target at all, and aa/systems/wq_live.lua
-- needs it to synthesise a record for a quest the offline pack does not know.
-- It goes through AA.Unwrap like every other non-boolean here: a string can be
-- a Secret Value too, and a raw one would poison every match it is fed to.
-- ---------------------------------------------------------------------------
function QuestRead:Objectives(questId)
    local out = {}
    local fn = ql() and ql().GetQuestObjectives
    if type(fn) ~= "function" then return out end
    local ok, objs = pcall(fn, questId)
    if not ok or type(objs) ~= "table" then return out end
    for i = 1, #objs do
        local o = objs[i]
        if type(o) == "table" then
            out[#out + 1] = {
                index     = i,
                fulfilled = AA.UnwrapNum(o.numFulfilled) or 0,
                required  = AA.UnwrapNum(o.numRequired) or 0,
                finished  = AA.SafeBool(false, function() return o.finished end),
                type      = AA.Unwrap(o.type),
                text      = AA.Unwrap(o.text),
            }
        end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- REWARDS -- money, items and currencies, for the panel's quest list.
--
-- === THE PRELOAD IS NOT OPTIONAL ==========================================
--
-- Every reward API here returns 0/empty rather than nil before the server has
-- sent the quest's reward data, which makes "this quest gives nothing" and
-- "this quest's rewards have not arrived yet" the SAME answer. That is the
-- exact ambiguity HasQuestData exists to resolve (see its own comment above),
-- and C_TaskQuest.RequestPreloadRewardData is what makes the second case turn
-- into the first. So :Rewards() ASKS for the preload whenever the data gate is
-- shut and reports loaded=false, and the caller renders "loading..." rather
-- than "no reward". A UI that renders an empty reward list for a quest that has
-- rewards is worse than one that says it does not know yet.
--
-- The request is asynchronous and has no callback: the answer arrives whenever
-- it arrives, and the caller re-reads. That is why this returns a `loaded` flag
-- rather than blocking or retrying internally -- the retry policy belongs to
-- whoever is drawing, not to a read facade.
-- ---------------------------------------------------------------------------
function QuestRead:PreloadRewards(questId)
    local t = tq()
    local fn = (type(t) == "table") and t.RequestPreloadRewardData or nil
    if type(fn) ~= "function" then return false end
    local ok = pcall(fn, questId)
    return ok and true or false
end

-- Copper, or nil when unreadable. Never 0-as-a-guess: a caller cannot tell a
-- real zero from a failed read, so the failure is spelled nil.
function QuestRead:RewardMoney(questId)
    local fn = GetQuestLogRewardMoney
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, questId)
    if not ok then return nil end
    return AA.UnwrapNum(v)
end

-- ---------------------------------------------------------------------------
-- ITEM CLASS. classID/subclassID for a reward item, or nil when unreadable.
--
-- BOUNDARY NOTE, stated rather than decided silently -- exactly like
-- FactionName below reading C_Reputation. C_Item is not a quest API, and this
-- file's rule is that quest reads live here. It lives here anyway because it
-- exists solely to answer a question ABOUT A QUEST REWARD (is this reward a
-- piece of gear, a profession material, or something else), it needs the same
-- Secret-Value laundering every read here gets, and the alternative is the
-- World Quests panel and the admission rule EACH making a raw client call --
-- which is the thing this file exists to prevent.
--
-- classID is Blizzard's Enum.ItemClass: 2 = Weapon, 4 = Armor, 7 = Tradegoods
-- (profession materials). Those three are the only values any caller here
-- branches on; everything else is carried through unclassified rather than
-- guessed at.
--
-- GetItemInfoInstant is the INSTANT variant on purpose: it answers from the
-- client's static item data with no server round trip and no
-- GET_ITEM_INFO_RECEIVED wait, so a list of a dozen reward rows costs nothing
-- and can never render half-filled.
function QuestRead:ItemClass(itemId)
    if type(itemId) ~= "number" then return nil end
    local ci = C_Item
    local fn = (type(ci) == "table") and ci.GetItemInfoInstant or GetItemInfoInstant
    if type(fn) ~= "function" then return nil end
    local ok, _, _, _, _, _, classId, subclassId = pcall(fn, itemId)
    if not ok then return nil end
    return AA.UnwrapNum(classId), AA.UnwrapNum(subclassId)
end

-- `index` is carried on every entry deliberately: GameTooltip:SetQuestLogItem
-- and :SetQuestLogCurrency address a reward by its POSITION in the quest, not
-- by its item/currency id, so a consumer that wants the quest-context tooltip
-- needs the index this row was read from and must not re-derive it.
--
-- `classId`/`subclassId` come from :ItemClass above -- carried on the entry so
-- a consumer classifying a reward ("gear" vs "profession material") never has
-- to make a client call of its own.
function QuestRead:RewardItems(questId)
    local out = {}
    local countFn, infoFn = GetNumQuestLogRewards, GetQuestLogRewardInfo
    if type(countFn) ~= "function" or type(infoFn) ~= "function" then return out end
    local ok, n = pcall(countFn, questId)
    if not ok then return out end
    n = AA.UnwrapNum(n) or 0
    for i = 1, n do
        local ok2, name, texture, count, quality, usable, itemID = pcall(infoFn, i, questId)
        if ok2 then
            local id = AA.UnwrapNum(itemID)
            local classId, subclassId = self:ItemClass(id)
            out[#out + 1] = {
                index      = i,
                name       = AA.Unwrap(name),
                texture    = AA.UnwrapNum(texture),
                count      = AA.UnwrapNum(count) or 1,
                quality    = AA.UnwrapNum(quality),
                itemId     = id,
                classId    = classId,
                subclassId = subclassId,
                usable     = AA.SafeBool(false, function() return usable end),
            }
        end
    end
    return out
end

-- The currency table ALREADY carries its own icon (verified live on quest
-- 92364: texture 133016, identical to C_CurrencyInfo.GetCurrencyInfo(3310)
-- .iconFileID), so nothing here re-queries for an icon -- one client call per
-- reward is enough.
function QuestRead:RewardCurrencies(questId)
    local out = {}
    local fn = ql() and ql().GetQuestRewardCurrencies
    if type(fn) ~= "function" then return out end
    local ok, list = pcall(fn, questId)
    if not ok or type(list) ~= "table" then return out end
    for i = 1, #list do
        local c = list[i]
        if type(c) == "table" then
            out[#out + 1] = {
                index      = i,
                name       = AA.Unwrap(c.name),
                amount     = AA.UnwrapNum(c.totalRewardAmount) or AA.UnwrapNum(c.baseRewardAmount),
                currencyId = AA.UnwrapNum(c.currencyID),
                texture    = AA.UnwrapNum(c.texture),
                quality    = AA.UnwrapNum(c.quality),
            }
        end
    end
    return out
end

-- One call for the whole reward block. `loaded` is the honest half: false means
-- "ask again shortly", NOT "there is nothing here".
function QuestRead:Rewards(questId)
    if not self:HasQuestData(questId) then
        self:PreloadRewards(questId)
        return { loaded = false, money = nil, items = {}, currencies = {} }
    end
    return {
        loaded     = true,
        money      = self:RewardMoney(questId),
        items      = self:RewardItems(questId),
        currencies = self:RewardCurrencies(questId),
    }
end

-- ---------------------------------------------------------------------------
-- FACTION. The id is the SECOND return of the same C_TaskQuest call :Title
-- already uses for the first -- one API, two questions, so they stay together
-- rather than the panel learning that GetQuestInfoByQuestID has a second
-- return.
--
-- FactionName reads C_Reputation, which is not a quest API. It lives here
-- anyway, and the boundary note is worth stating rather than deciding
-- silently: it exists solely to turn THIS function's factionID into something a
-- quest row can display, it needs exactly the same Secret-Value laundering as
-- every read above, and the alternative is the panel making a raw client call
-- -- which is the thing this whole file exists to prevent.
-- ---------------------------------------------------------------------------
function QuestRead:FactionId(questId)
    local t = tq()
    local fn = (type(t) == "table") and t.GetQuestInfoByQuestID or nil
    if type(fn) ~= "function" then return nil end
    local ok, _, factionId = pcall(fn, questId)
    if not ok then return nil end
    return AA.UnwrapNum(factionId)
end

function QuestRead:FactionName(factionId)
    if type(factionId) ~= "number" then return nil end
    local rep = C_Reputation
    local fn = (type(rep) == "table") and rep.GetFactionDataByID or nil
    if type(fn) ~= "function" then return nil end
    local ok, data = pcall(fn, factionId)
    if not ok or type(data) ~= "table" then return nil end
    local name = AA.Unwrap(data.name)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

AA.QuestRead = QuestRead
return QuestRead
