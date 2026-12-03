-- aa/ui/panels/quest_sequence_popout.lua
-- "Quest Sequence" -- a detached window that says, in order, what the bot is
-- doing on the quest it is doing it on.
--
-- === THE COMPACT FACE (owner, 2026-10-15) ================================
--
-- "can we change our quest sequence window to look a little more like this
-- too.. the simplicity of this window, we can add the notes below the step
-- too" -- with a screenshot of a guide addon's window. Top to bottom:
--
--   [book] Dun Morogh (6-11)                         WORK   x    header tab
--   <  18 / 153  >                         [>] Skip  ...         nav row
--   [map] Protect the Frontier                                   step title
--         Elwynn Forest  -  step 105                             zone line
--   Move to the quest area  --  953 yd                           NOW line
--   | [sword] Kill Prowler                           3/8  [ ]    objectives
--     [check] Kill Young Forest Bear                 5/5  [x]
--   > Kill Prowlers and Young Forest Bears in the...             notes
--   Then: Marshal McBride                                        next step
--   ======-----------------------------------------  42%         progress
--
-- EVERYTHING THE OLD WINDOW DID IS STILL HERE. What no longer fits the compact
-- face moved into the "..." menu: minimise, the "Coming up" list (and its
-- click-a-step-to-skip rows), the engine details footer, clearing every 'not
-- now' flag, and going back to the bot's step after browsing with the arrows.
--
-- === IT CANNOT CHANGE WHAT THE BOT DOES ==================================
--
-- The whole point of QuestEngine:Status() is that it COPIES fields Tick already
-- computed and does no live client reads, so a panel polling it cannot perturb
-- the engine. This file keeps that property:
--
--   * Status() for state, the current quest, the chosen objective and action.
--   * QuestState:Objectives(qid) for the objective rows -- one
--     C_QuestLog.GetQuestObjectives per refresh, for ONE quest, at 2 Hz.
--   * QuestInteraction:FindGiver(qid) for the hand-in name -- and that one
--     walks the unit list, so it is called ONLY in the turn-in case and its
--     answer is cached for GIVER_TTL.
--   * AA.RXP (aa/systems/rxp_adapter.lua) for the guide: name, position, the
--     step's lines (notes), the next step (Then:). Read-only, cached.
--
-- The only WRITES are the 'not now' step flags the operator asks for (Skip,
-- the list rows, the clear-all menu entry -- all QuestEngine:SkipStep /
-- ClearSkippedSteps, exactly as before) and this window's own layout choices
-- under gui.quest_sequence.* in the character profile. The arrows BROWSE the
-- guide; they never move the bot.
--
-- === EVERY READ IS LAUNDERED =============================================
--
-- Objective text and counts come off the client, so they can be Secret Values:
-- arithmetic or comparison on one THROWS, and `tonumber(secret)` answers nil so
-- `or 0` silently turns a real count into zero -- the documented failure that
-- blanked the money column on the Quest List page. AA.Unwrap / AA.UnwrapNum,
-- and a pcall around the read AND its comparison, not just the read.
local Host, AA = ...

-- The active Guide Provider's reader; AA.RXP itself by default (and when AA.Guide is absent).
local function guide() return (AA.Guide and AA.Guide()) or AA.RXP end

local Theme = AA.Theme
local c = Theme.c

local W = 330
-- The ceiling, never the size: the window closes up around what it shows.
local H = 780
local PAD = 12
local HEADER_H = 26
local NAV_H = 20
local ROW_H = 20
local MAX_ROWS = 12
-- How many upcoming route steps the "Coming up" list (menu) shows, and how
-- many LINES they may occupy between them. Owner, 2026-09-27: "i also want to
-- be able to see the next 5 quests that are planned and their objectives".
local PREVIEW_ROWS = 5
local PREVIEW_LINES = 14
local LINE_H = 18
-- The left gutter that holds the step number, exactly as RXP's own list does.
local GUTTER = 30
local REFRESH = 0.5
-- How long a resolved hand-in NPC name is trusted. FindGiver walks the unit
-- list; the giver does not move, so a three-second-old name costs nothing.
local GIVER_TTL = 3
-- The guide reads (position, steps) are cached this long. RXP:Position() walks
-- the whole guide; the engine's own tick is 0.4 s.
local PREVIEW_TTL = 3
-- Collapsed notes are one line of about this many characters.
local NOTES_CHARS = 52
-- Minimised, the quest name shares the header with the state word.
local MIN_TITLE_CHARS = 34
-- Never shorter than something to grab and drag.
local MIN_FLOOR = 56
-- The progress track: the window width less the padding and the percentage.
local BAR_W = W - 2 * PAD - 36

local TITLE = "Quest Sequence"
local MIN_KEY     = "gui.quest_sequence.minimized"
local LIST_KEY    = "gui.quest_sequence.list"
local DETAILS_KEY = "gui.quest_sequence.details"
local NOTES_KEY   = "gui.quest_sequence.notes_open"

-- Key names (the mob, the item, the next NPC) in a light blue, as the
-- reference window does. The theme has no blue -- its "cyan" is gold -- so it
-- lives here, as a colour-escape hex and as a tuple.
local NAME_HEX = "8cc8ff"
local NAME_RGB = { 0.55, 0.78, 1.0 }

-- Built, not escaped: see the heredoc note in the project memory.
local NEWLINE = string.char(10)
local WHITE = "Interface\\Buttons\\WHITE8x8"

-- === ICONS ================================================================
--
-- TEXTURES, NOT GLYPHS: this file is gated ASCII-only. Every path is a file the
-- 1.x-era client ships: the Interface\Icons set, the checkbox art, the
-- spellbook page arrows, and the two gossip icons RestedXP itself draws in
-- guide lines on this client (measured in the captured Dun Morogh guide).
-- Icons are cropped (CROP) to lose their baked-in border at 14 px.
local ICON = {
    done    = "Interface\\Buttons\\UI-CheckBox-Check",
    kill    = "Interface\\Icons\\INV_Sword_04",
    collect = "Interface\\Icons\\INV_Misc_Bag_08",
    click   = "Interface\\Icons\\INV_Misc_Gear_01",
    reach   = "Interface\\Icons\\Ability_Tracking",
    turnin  = "Interface\\GossipFrame\\ActiveQuestIcon",
    accept  = "Interface\\GossipFrame\\AvailableQuestIcon",
    talk    = "Interface\\GossipFrame\\GossipGossipIcon",
    wait    = "Interface\\Icons\\INV_Misc_PocketWatch_01",
    skip    = "Interface\\Icons\\INV_Misc_QuestionMark",
    pin     = "Interface\\Icons\\INV_Misc_Map_01",
    guide   = "Interface\\Icons\\INV_Misc_Book_09",
    prev    = "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Up",
    next    = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up",
    box     = "Interface\\Buttons\\UI-CheckBox-Up",
}
local CROP = { kill = true, collect = true, click = true, reach = true, wait = true,
               skip = true, pin = true, guide = true }

local QS = {
    _frame = nil,
    _rows = {},
    _giverName = nil,
    _giverFor = nil,
    _giverAt = 0,
    _minimized = false,
    _showList = false,
    _showDetails = false,
    _notesOpen = false,
    -- The step the arrows are showing, or nil to follow the bot.
    _viewIdx = nil,
}

-- What the engine will actually DO about each objective type. The engine's own
-- map (QuestEngine._TYPE_ACTION) is the source; this only turns it into words,
-- and an unmapped type is shown as SKIPPED, because the engine skips it.
local ACTION_WORDS = {
    kill    = { "Kill",    "Fight the objective's mobs until the counter fills." },
    collect = { "Collect", "Kill mobs and loot them, or pick the item up off the ground." },
    click   = { "Use",     "Walk to the object and interact with it." },
    reach   = { "Go to",   "Walk to the objective area and wait for the client to "
                        .. "credit it. The engine cannot do anything else here." },
}

-- === ONE COLOUR AND ONE SENTENCE FOR EVERY STATE THE ENGINE CAN SET =======
--
-- Owner, 2026-10-09: "look at all states and see if we need any new ones".
-- The engine's list is QuestEngine._STATES (quest_engine.lua); scenario 9h of
-- tools/test_quest_sequence.lua lifts it and fails on a state with no entry in
-- BOTH tables below, and on an entry here for a state the engine cannot set.
--
-- The families:
--   green     working the quest
--   gold      business with an NPC
--   cyan      a brief, healthy stand-down -- it is not taking us anywhere
--   yellow    busy and healthy, but not questing
--   red       danger, or needs a hand
--   text_dim  not running
local STATE_COLOUR = {
    WORK    = "green",
    -- What WORK is, when the engine can say: the same family, a better word.
    FIGHT   = "green",
    SEARCH  = "green",
    TRAVEL  = "green",
    TURNIN  = "gold",
    PICKUP  = "gold",
    TALK    = "gold",
    TRAIN   = "gold",
    LOOT    = "cyan",
    -- Skinning / herbing / mining the corpse: LOOT's twin. Also a herb or
    -- ore node picked on the way (an Exploration errand).
    GATHER  = "cyan",
    -- The other Exploration errands (aa/systems/exploration.lua): bandages or
    -- cooking, and a campfire sat at for its buff. Brief, bounded, deliberate.
    CRAFT   = "cyan",
    CAMP    = "cyan",
    -- Short holds that take us nowhere: a search that found nothing, a
    -- hearthstone cast, a taxi ride, one tick of changing gear.
    WAIT    = "cyan",
    HEARTH  = "cyan",
    FLY     = "cyan",
    EQUIP   = "cyan",
    IDLE    = "text_dim",
    PAUSED  = "yellow",
    -- DEAD is lying on the floor with nothing happening. The run back is
    -- RECOVER -- Recovery has it in hand, so amber, not red -- and so is dying
    -- on purpose for a guide's death skip.
    DEAD    = "red",
    RECOVER   = "yellow",
    DEATHSKIP = "yellow",
    -- Walking an escort NPC out: the quest, but nothing else may cut in.
    ESCORT    = "cyan",
    -- Fighting something that came to us: handled, but it is not the quest.
    DEFEND  = "yellow",
    -- The guide gave up and the log has nothing: somebody has to look.
    STUCK   = "red",
    STOPPED = "text_dim",
    -- The two bag stand-downs. Amber rather than green: the engine is busy and
    -- healthy, but it is not questing.
    BAGS    = "yellow",
    VENDOR  = "yellow",
    -- Resting is healthy, deliberate and brief -- cyan like LOOT.
    REST    = "cyan",
    -- Survival states. A retreat is the one thing an operator must not mistake
    -- for a wander, so it is red; the two pull states stay amber.
    FLEE     = "red",
    CLEAR    = "yellow",
    PULLBACK = "yellow",
    -- Waiting out Resurrection Sickness: deliberate, healthy, not questing.
    SICK     = "yellow",
    HELD     = "red",
}

-- The state in one line, for when the engine has no sentence of its own
-- (Status().reason). Shown as the whole explanation when there is no quest in
-- hand, and on the NOW line for the states that have no objective to name.
local STATE_SENTENCE = {
    WORK      = "Working the quest objective.",
    FIGHT     = "Fighting the mob it chose for the quest.",
    SEARCH    = "Nothing in sight -- searching the quest area.",
    TRAVEL    = "Travelling to the next step.",
    TURNIN    = "Handing a quest in.",
    PICKUP    = "Picking a quest up.",
    TALK      = "Seeing an NPC, as the guide asks.",
    TRAIN     = "Learning at a trainer, as the guide asks.",
    EQUIP     = "Changing gear, as the guide asks.",
    HEARTH    = "Using the hearthstone, as the guide asks.",
    FLY       = "On a flight -- holding everything until it lands.",
    DEATHSKIP = "Getting killed on purpose, as the guide asks.",
    ESCORT    = "Escorting the quest NPC -- following it, defending it, nothing else until it is done.",
    LOOT      = "Standing down while Looting clears a corpse.",
    GATHER    = "Standing down while Looting skins or gathers from a corpse.",
    CRAFT     = "Crafting on the way -- bandages, or cooking at a fire.",
    CAMP      = "At a campfire for its buff, then carrying on.",
    REST      = "Resting before the next fight.",
    WAIT      = "Waiting -- searched the area and found nothing yet.",
    BAGS      = "Clearing bag space.",
    VENDOR    = "On a vendor run.",
    SICK      = "Resurrection Sickness -- not fighting until it wears off.",
    HELD      = "A quest failed -- dropping it to take it again, or (hard stuck) holding until you press Start.",
    CLEAR     = "Clearing the mobs around the objective first.",
    PULLBACK  = "Pulling the mob back to a clear spot.",
    DEFEND    = "Fighting off something that attacked us.",
    FLEE      = "Retreating -- losing the fight.",
    DEAD      = "Dead -- waiting to release; recovery takes over from there.",
    RECOVER   = "Recovering after a death -- questing resumes once alive.",
    STUCK     = "The guide route is stuck and the quest log has nothing to do.",
    IDLE      = "Nothing to do.",
    PAUSED    = "Paused -- holding everything until resumed.",
    STOPPED   = "Questing is not running. Start it from the Scripts page.",
}
QS._STATE_COLOUR, QS._STATE_SENTENCE = STATE_COLOUR, STATE_SENTENCE

local function num(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end

local function str(v)
    local s = AA.Unwrap and AA.Unwrap(v) or v
    if type(s) ~= "string" then return nil end
    return s
end

-- === PURE HELPERS (published on QS for the offline tests) =================

-- Guide text is UI text: inline textures, links and colour codes. The same
-- stripping RXP.CleanText does, kept here so the window does not depend on the
-- adapter's version for a label.
local function clean(t)
    t = str(t)
    if not t then return nil end
    t = t:gsub("|T.-|t", "")
    t = t:gsub("|H.-|h(.-)|h", "%1")
    t = t:gsub("|c%x%x%x%x%x%x%x%x", "")
    t = t:gsub("|r", "")
    t = t:gsub("|n", " ")
    t = t:gsub("%s+", " ")
    t = t:gsub("^%s+", ""):gsub("%s+$", "")
    if t == "" then return nil end
    return t
end
QS._clean = clean

-- Cut to at most n bytes with "..." on the end, never inside a multi-byte
-- character: a localised client's text is UTF-8, and half a character draws
-- as a box.
local function truncate(t, n)
    if type(t) ~= "string" then return nil end
    if #t <= n then return t end
    local cut = n - 3
    while cut > 0 do
        local b = t:byte(cut + 1)
        if b and b >= 128 and b < 192 then cut = cut - 1 else break end
    end
    return (t:sub(1, cut):gsub("%s+$", "")) .. "..."
end
QS._truncate = truncate

-- "06-11 Dun Morogh" -> "Dun Morogh (6-11)", as the reference header reads.
-- Anything not in RXP's "lo-hi Name" shape is shown as it is.
local function headerText(name)
    name = str(name)
    if not name or name == "" then return TITLE end
    local lo, hi, rest = name:match("^(%d+)%-(%d+)%s+(.+)$")
    if lo then return ("%s (%d-%d)"):format(rest, tonumber(lo), tonumber(hi)) end
    return name
end
QS._headerText = headerText

-- The zone part of a guide's name: the fallback when a step names no map.
local function guideZone(name)
    name = str(name)
    if not name then return nil end
    return name:match("^%d+%-%d+%s+(.+)$") or name
end

-- Which icon a row gets. A finished row is a check whatever it was; a kind
-- with no icon gets none (a plain guide line, which often carries RXP's own).
local function iconFor(state, kind)
    if state == "done" then return "done" end
    if kind and ICON[kind] then return kind end
    return nil
end
QS._iconFor = iconFor

-- "3/8", or nil when there is nothing to count (a single-shot objective) or
-- the count could not be read -- an unreadable count is never shown as 0.
local function countText(f, r)
    if f and r and r > 1 then return ("%d/%d"):format(f, r) end
    return nil
end
QS._countText = countText

-- Green once there is progress (and when done -- the row itself is dimmed),
-- grey while nothing has been done yet.
local function countColour(f, r, finished)
    if finished then return "green" end
    if f and f > 0 then return "green" end
    return "text_secondary"
end
QS._countColour = countColour

-- The mob or item an objective is about, out of the client's own wording:
-- "Boars slain: 8/8" and "0/7 Young Nightsaber slain" both carry the name
-- between a count and the word "slain".
local function objectiveName(t)
    if type(t) ~= "string" then return nil end
    local n = t:gsub("%d+%s*/%s*%d+", "")
    n = n:gsub("^[:%s]+", ""):gsub("[:%s]+$", "")
    n = n:gsub("%s+slain$", ""):gsub("^slain%s+", "")
    n = n:gsub("%s+", " ")
    if n == "" then return t end
    return n
end
QS._objectiveName = objectiveName

local function nameSpan(n) return ("|cff%s%s|r"):format(NAME_HEX, n) end

-- (pos - 1) / total: the share of the guide's steps already behind the bot.
-- A finished guide is 100. nil when there is no position to measure.
local function percent(pos, total, done)
    if done then return 100 end
    pos, total = tonumber(pos), tonumber(total)
    if not (pos and total and total > 0) then return nil end
    local p = math.floor((pos - 1) * 100 / total)
    if p < 0 then p = 0 end
    if p > 100 then p = 100 end
    return p
end
QS._percent = percent

-- The first directive of a kind on an adapter step. Read here rather than
-- through RXP.First so a step from any source works the same.
local function firstOf(st, kind)
    if type(st) ~= "table" or type(st.directives) ~= "table" then return nil end
    for i = 1, #st.directives do
        local d = st.directives[i]
        if type(d) == "table" and d.kind == kind then return d end
    end
    return nil
end

local function firstName(d)
    if type(d) ~= "table" or type(d.names) ~= "table" then return nil end
    local n = str(d.names[1])
    if n and n ~= "" then return n end
    return nil
end

-- A step in one line: its first displayable line, plain.
local function stepHeadline(st)
    if type(st) ~= "table" then return nil end
    if type(st.lines) == "table" then
        for i = 1, #st.lines do
            local t = st.lines[i] and clean(st.lines[i].text)
            if t then return t end
        end
    end
    return clean(st.text)
end
QS._stepHeadline = stepHeadline

-- WHO OR WHAT the next step is about, for "Then:". The NPC it targets first
-- (the reference reads "Then: Gilthares Firebough"), else the quest it hands
-- in or picks up, else the mob, else its first line.
local function thenTarget(st)
    if type(st) ~= "table" then return nil end
    local n = firstName(firstOf(st, "target"))
    if n then return n end
    for _, k in ipairs({ "turnin", "accept" }) do
        local d = firstOf(st, k)
        local t = d and str(d.title)
        if t and t ~= "" then return t end
    end
    n = firstName(firstOf(st, "mob"))
    if n then return n end
    return stepHeadline(st)
end
QS._thenTarget = thenTarget

-- "Then: <name>" with the name in the light blue, or nil.
local function thenText(g)
    if type(g) ~= "table" then return nil end
    if g.done then
        local nxt = g.nextGuides and str(g.nextGuides[1])
        return nxt and ("Then: next guide " .. nameSpan(nxt)) or nil
    end
    local n = thenTarget(g.nextStep)
    if not n then return nil end
    return "Then: " .. nameSpan(n)
end
QS._thenText = thenText

-- A step's guide text, as the notes line shows it: (plain, full). `plain` is
-- one line for the collapsed form; `full` keeps RXP's own markup and one line
-- per element, for the expanded form.
local function stepNotes(st)
    if type(st) ~= "table" then return nil end
    local plain, full = {}, {}
    if type(st.lines) == "table" then
        for i = 1, #st.lines do
            local t = st.lines[i] and str(st.lines[i].text)
            if t and t ~= "" then
                full[#full + 1] = t
                local p = clean(t)
                if p then plain[#plain + 1] = p end
            end
        end
    end
    if #plain == 0 then
        local p = clean(st.text)
        if not p then return nil end
        return p, p
    end
    return table.concat(plain, " "), table.concat(full, NEWLINE)
end
QS._stepNotes = stepNotes

-- The notes line itself, collapsed ("> " and one cut line) or open ("v " and
-- every line).
local function notesLine(plain, full, open)
    if not plain then return nil end
    if open then return "v " .. (full or plain) end
    return "> " .. truncate(plain, NOTES_CHARS)
end
QS._notesLine = notesLine

-- RXP tags -> the icon a guide line gets when it carries none of its own.
local TAG_KIND = {
    turnin = "turnin", accept = "accept", complete = "kill", mob = "kill",
    collect = "collect", ["goto"] = "reach", waypoint = "reach", fly = "reach",
    target = "talk", vendor = "talk", trainer = "talk", train = "talk", fp = "talk",
    hs = "wait", use = "click", cast = "click",
}

-- A guide step as rows: one per line RXP draws, verbatim (its icons and
-- colours are in the text). Used when there is no quest in hand and when the
-- arrows are browsing a step that is not the bot's.
local function stepRows(st, describe)
    local out = {}
    if type(st) ~= "table" then return out end
    local src = st.lines
    if not (type(src) == "table" and #src > 0) then
        local d = describe and describe(st)
        if type(d) ~= "string" or d == "" then return out end
        src = { { text = d } }
    end
    for i = 1, #src do
        if #out >= MAX_ROWS then break end
        local t = src[i] and str(src[i].text)
        if t and t ~= "" then
            out[#out + 1] = {
                kind = TAG_KIND[src[i].tag or ""], state = "todo", text = t,
                ownIcon = t:find("^|T") ~= nil, check = false,
            }
        end
    end
    return out
end
QS._stepRows = stepRows

-- A Polestar step model (polestar_adapter P.BuildModel) as panel rows. A task
-- is "done" (ticked) when the addon said so, or the client's own quest flags
-- settle it (P.BuildModel, 2026-11-10); `liveN` marks the row the bot
-- is on. The "Then:" lines of later groups follow, unticked and without a box.
function QS._modelRows(model, liveN)
    local out = {}
    for n, row in ipairs(model.rows or {}) do
        if #out >= MAX_ROWS then break end
        local txt = row.text .. (row.optional and " (optional)" or "") .. (row.skipped and " (skipped)" or "")
        out[#out + 1] = {
            kind = TAG_KIND[row.t or ""], text = txt, count = row.count, tip = row.note,
            state = row.ticked and "done" or (n == liveN and "live" or "todo"),
        }
    end
    for _, l in ipairs(model.later or {}) do
        if #out >= MAX_ROWS then break end
        out[#out + 1] = { state = "todo", check = false,
            text = "Then: " .. (l.name and (nameSpan(l.name) .. " - ") or "out here - ") .. l.text }
    end
    return out
end

-- === THE OBJECTIVE ROWS, AS DATA ==========================================
--
-- One model per row: { kind, state = done|live|todo, text, count,
-- countColour, tip }. Pure, so every decision is tested without a frame.
--
-- The live row is the one the ENGINE chose (Status().objIndex), not "the first
-- unfinished": the engine ranks kill/collect over click over reach, so the
-- step it is working is frequently not the first incomplete row, and a window
-- that guessed would contradict the bot on screen.
local function objectiveRows(objs, liveIdx, ready, giver, typeAction)
    local out = {}
    local limit = MAX_ROWS
    if ready then limit = limit - 1 end
    local over = #objs > limit
    if over then limit = limit - 1 end
    for i = 1, math.min(#objs, limit) do
        local o = objs[i]
        local fulfilled, required = num(o.fulfilled), num(o.required)
        local finished = o.finished and true or false
        local isLive = (liveIdx ~= nil and liveIdx == o.index) and not ready
        local action = typeAction and typeAction[o.type] or nil
        local words = action and ACTION_WORDS[action]
        local raw = str(o.text)
        local m = {
            state = finished and "done" or (isLive and "live" or "todo"),
            count = countText(fulfilled, required),
            countColour = countColour(fulfilled, required, finished),
        }
        if not words then
            -- An unmapped objective type is SKIPPED by the engine. Say that,
            -- rather than leave a row that reads as planned work.
            m.kind = "skip"
            m.text = raw or ("objective " .. tostring(o.index))
            m.count, m.countColour = "skip", "red"
            m.tip = ("objective type '%s' has no handler -- the engine skips it")
                :format(tostring(o.type))
        else
            m.kind = action
            if raw and (action == "kill" or action == "collect") then
                m.text = ("%s %s"):format(words[1], nameSpan(objectiveName(raw)))
            else
                m.text = raw or ("objective " .. tostring(o.index))
            end
            m.tip = (raw and (raw .. NEWLINE) or "") .. words[2]
        end
        out[#out + 1] = m
    end
    if over then
        out[#out + 1] = { kind = nil, state = "todo", check = false,
            text = ("+%d more objective%s not shown"):format(#objs - limit,
                (#objs - limit) == 1 and "" or "s") }
    end
    -- THE FINAL STEP. Always shown once the quest is turnable, and as the live
    -- row, because that IS what the bot is doing.
    if ready then
        out[#out + 1] = {
            kind = "turnin", state = "live",
            text = giver and ("Hand in to " .. nameSpan(giver)) or "Hand the quest in",
            tip = giver and "nearest NPC to the turn-in point -- the engine's own guess"
                or "travelling to the turn-in point; no giver in range yet",
        }
    elseif #objs == 0 then
        -- No objectives and not turnable: a level-gated auto-quest that is not
        -- yet eligible. Saying nothing here looks like a bug in this window.
        out[#out + 1] = {
            kind = "wait", state = "todo", check = false,
            text = "No objectives -- this quest completes on its own",
            tip = "usually a level-gated quest; it becomes turnable by itself",
        }
    end
    return out
end
QS._objectiveRows = objectiveRows

-- === DATA =================================================================

-- The engine's own account of itself, or nil when there is no engine to ask.
local function status()
    local E = AA.QuestEngine
    if not (E and E.Status) then return nil end
    local ok, s = pcall(function() return E:Status() end)
    if not ok or type(s) ~= "table" then return nil end
    return s
end

-- The objective list for one quest, in the client's order.
local function objectives(qid)
    local S = AA.QuestState
    if not (S and S.Objectives and qid) then return {} end
    local ok, objs = pcall(function() return S:Objectives(qid) end)
    if not ok or type(objs) ~= "table" then return {} end
    return objs
end

-- Is this quest ready to hand in? Read from the log rather than inferred from
-- "every objective finished": a quest can be complete with no objectives.
local function readyForTurnIn(qid)
    local S = AA.QuestState
    if not (S and qid) then return false end
    local ok, v = pcall(function()
        if S.IsReadyForTurnIn then return S:IsReadyForTurnIn(qid) end
        return false
    end)
    return ok and v and true or false
end

-- A uiMapID's name, once per id. pcall'd: C_Map.GetMapInfo is read on this
-- client by the gatherer the same way.
local mapNames = {}
local function mapName(id)
    if not id then return nil end
    if mapNames[id] ~= nil then return mapNames[id] or nil end
    local nm
    pcall(function()
        if C_Map and C_Map.GetMapInfo then
            local info = C_Map.GetMapInfo(id)
            nm = type(info) == "table" and str(info.name) or nil
        end
    end)
    if nm == "" then nm = nil end
    mapNames[id] = nm or false
    return nm
end

-- The zone line: the map the step's first goto is on, else the guide's zone.
local function zoneName(st, guideName)
    local d = firstOf(st, "goto") or firstOf(st, "waypoint")
    local nm = d and mapName(num(d.zone))
    return nm or guideZone(guideName)
end

-- WHO we hand in to, when we can tell. FindGiver answers with the non-hostile
-- unit nearest the quest's POI, the same guess the engine itself walks to. It
-- is a GUESS, and the tooltip says so.
function QS:_giver(qid)
    if not qid then return nil end
    local now = GetTime and GetTime() or 0
    if self._giverFor == qid and (now - (self._giverAt or 0)) < GIVER_TTL then
        return self._giverName
    end
    self._giverFor, self._giverAt, self._giverName = qid, now, nil
    local QI = AA.QuestInteraction
    if not (QI and QI.FindGiver) then return nil end
    pcall(function()
        local g = QI:FindGiver(qid)
        if type(g) == "table" then
            local nm
            pcall(function() nm = g.name end)
            self._giverName = str(nm)
        end
    end)
    return self._giverName
end

local function isSkipped(idx)
    local QE = AA.QuestEngine
    if not (idx and QE and QE.IsStepSkipped) then return false end
    local ok, v = pcall(function() return QE:IsStepSkipped(idx) end)
    return ok and v == true
end

local function skippedCount()
    local QE = AA.QuestEngine
    local n = 0
    if QE and QE.SkippedSteps then
        pcall(function() n = #QE:SkippedSteps() end)
    end
    return n
end

-- === THE NOW LINE =========================================================

-- Is a route in flight? navDist is the distance measured when the route was
-- ISSUED and never falls as the character walks, so the distance alone cannot
-- tell "walking there" from "standing next to it". aimAt is the timestamp of
-- that route; a route older than MOVING_SECS is not a journey in progress.
local MOVING_SECS = 3
local function movingNow(s)
    local at = num(s.aimAt)
    if not at then return false end
    local now = GetTime and GetTime() or 0
    return (now - at) < MOVING_SECS
end

-- The engine's own sentence with a capital letter, or nil.
local function capReason(s)
    local why = str(s.reason)
    if not why or why == "" then return nil end
    return why:sub(1, 1):upper() .. why:sub(2)
end

-- States whose label IS the news even while a route of the engine's is still
-- on the books: either the label is the movement (a search sweep, a death
-- skip, a corpse run) or the engine is not the one moving the character at all
-- (Looting, Recovery, a taxi, a fight that came to us).
local OWN_LINE = {
    RECOVER   = "Recovering after a death",
    DEAD      = "Dead -- waiting to release",
    GATHER    = "Gathering from the corpse",
    DEATHSKIP = "Getting killed, as the guide asks",
    ESCORT    = "Escorting the quest NPC",
    FLY       = "On a flight",
    DEFEND    = "Fighting off an attacker",
    SEARCH    = "Searching the quest area",
    STUCK     = "The guide route is stuck",
    HEARTH    = "Using the hearthstone",
    -- The Exploration errands: the walk to the fire or the node IS the errand.
    CRAFT     = "Crafting",
    CAMP      = "At a campfire for its buff",
}
-- ...and the ones that are only the news once the walking is over.
local STANDING_LINE = {
    TALK   = "Talking to the guide's NPC",
    WAIT   = "Waiting for a respawn",
    PICKUP = "Picking the quest up",
    EQUIP  = "Changing gear",
    TRAVEL = "Travelling to the next step",
}

-- "Kill NAME x/x", "Loot ITEMNAME x/x", "Move to NPCNAME -- N yd". One line, in
-- the operator's words, for whatever the engine is doing this second (owner,
-- 2026-09-27). WALKING WINS over the verb: while a route is in flight the
-- honest answer is "Move to X", because the kill has not started -- and the
-- reason a bot looks broken is almost always the walking half.
local function nowLine(s, state, liveObj, giver)
    local aim = str(s.aimName)
    local dist = num(s.navDist)

    -- These two ARE the walking, so they outrank "Move to X": a retreat shown
    -- as "Move to a position" is exactly the line that makes the bot look lost.
    if state == "FLEE" then
        local why = str(s.reason)
        return why and (why:sub(1, 1):upper() .. why:sub(2)) or "Retreating"
    end
    -- PULLBACK: the engine names the mob and the spell (owner, 2026-10-09).
    if state == "PULLBACK" then
        local why = str(s.reason)
        return why and (why:sub(1, 1):upper() .. why:sub(2)) or "Pulling the mob back to a clear spot"
    end
    -- SICK: a kill held while Resurrection Sickness is up. The engine's
    -- sentence carries the time left; it outranks "Move to X" because the last
    -- route on the books is the one the hold just stopped.
    if state == "SICK" then
        return str(s.reason) or "Resurrection Sickness -- not fighting"
    end
    -- A GATHER that is an Exploration errand (Status().errand) names its node;
    -- without the mark it is Looting on a corpse.
    if state == "GATHER" and s.errand then return capReason(s) or "Gathering a node" end
    if state == "DEAD" or state == "GATHER" then return OWN_LINE[state] end
    if OWN_LINE[state] then return capReason(s) or OWN_LINE[state] end

    if movingNow(s) then
        local where = aim or "a position"
        -- TRAVEL is the walk, in its own verb.
        local verb = (state == "TRAVEL") and "Travel to" or "Move to"
        if dist then return ("%s %s  --  %.0f yd"):format(verb, where, dist) end
        return ("%s %s"):format(verb, where)
    end

    if STANDING_LINE[state] then return capReason(s) or STANDING_LINE[state] end
    if state == "LOOT" then return "Loot the corpse" end
    -- CLEAR: killing what stands around a quest object before touching it.
    if state == "CLEAR" then
        return aim and ("Clearing the objective -- " .. aim) or "Clearing the objective"
    end
    if state == "REST" then
        local why = str(s.reason)
        return why and (why:sub(1, 1):upper() .. why:sub(2)) or "Resting"
    end
    -- The bag stand-downs carry the engine's own sentence, because "VENDOR" on
    -- its own does not say whether it is walking, selling, or finished.
    if state == "BAGS" or state == "VENDOR" then
        local why = str(s.reason)
        return why and (why:sub(1, 1):upper() .. why:sub(2)) or "Clearing bag space"
    end
    if state == "TURNIN" then
        return giver and ("Hand in to " .. giver) or "Hand the quest in"
    end
    if state == "PAUSED" then return "Paused" end

    -- In range, working an objective. The subject is what navTo was last aimed
    -- at when we have it, and the objective's own wording otherwise.
    local action = liveObj and (AA.QuestEngine and AA.QuestEngine._TYPE_ACTION
                   and AA.QuestEngine._TYPE_ACTION[liveObj.type]) or nil
    local words = action and ACTION_WORDS[action]
    if not words then
        -- A fight with no objective to name (a grind step) still says so.
        if state == "FIGHT" then return aim and ("Fighting " .. aim) or "Fighting" end
        return nil
    end

    -- The client's wording with its count and "slain" taken off, as the rows
    -- show it: "Kill Captain Fairmount", not "Kill Captain Fairmount slain: 0/1".
    local subject = aim or objectiveName(str(liveObj and liveObj.text)) or "the objective"
    local fulfilled, required = num(liveObj and liveObj.fulfilled), num(liveObj and liveObj.required)
    if required and required > 1 and fulfilled then
        return ("%s %s  %d/%d"):format(words[1], subject, fulfilled, required)
    end
    return ("%s %s"):format(words[1], subject)
end

-- WHAT IS STOPPING IT, or nil when nothing is. Ordered worst-first: a nav server
-- that cannot answer makes every other line on the window irrelevant.
local function blockerLine(s)
    -- THE ENGINE'S OWN VERDICT WINS. navDown is set ONLY when a stall ladder
    -- actually TRIPPED while navigation was blind, and clears itself on the
    -- first tick after nav answers anything else -- strictly better than
    -- navError (whatever the LAST request said, set even when nothing is
    -- wrong) and navOnline (TRUE throughout the 2026-09-27 outage, because
    -- no_tile is an ANSWER). Paired with the map id, because on 2026-09-27 the
    -- fault WAS the map id.
    local down = str(s.navDown)
    if down then
        local m = num(s.navMapId)
        return m and (down .. (" (map %d)"):format(m)) or down
    end
    local err = str(s.navError)
    -- no_tile means this map has no navmesh on the server at all, and nothing
    -- the engine does next can recover from it.
    if err == "no_tile" then
        local m = num(s.navMapId)
        return ("NAVIGATION IS DEAD: the nav server has no tiles for map %s, so no "
            .. "route can be computed and the character cannot move. Check the "
            .. "AANav server has this flavour's maps loaded.")
            :format(m and tostring(m) or "?")
    end
    if err == "flavour_mismatch" then
        return "NAVIGATION REFUSED: the nav server serves a different game than this "
            .. "client. No route will be computed."
    end
    if s.navOnline == false then
        return "NAVIGATION IS OFFLINE: the nav server is unreachable, so the "
            .. "character cannot be routed anywhere."
    end
    local skipped = str(s.skipped)
    if skipped then
        return ("GAVE UP ON THIS QUEST: %s. Clear skipped on the Quest List page "
            .. "puts it back."):format(skipped)
    end
    if err and err ~= "" then
        return ("navigation answered '%s' on the last route"):format(err)
    end
    -- THE GUIDE ROUTE'S OWN NOTES (RXP fix backlog Wave 3), least urgent last:
    -- off the end of the guide while RestedXP still waits on its cursor step;
    -- the last step passed because nothing here carries it out (a box only a
    -- human ticks, an owner switch that is off); directives of this guide the
    -- bot does not read. Each is one sentence from QuestEngine:Status(), or nil.
    local waiting = str(s.routeWaiting)
    if waiting then return waiting .. "." end
    local note = str(s.routeNote)
    if note then return note .. "." end
    local unknown = str(s.rxpUnknown)
    if unknown then return "RestedXP guide: " .. unknown .. "." end
    return nil
end

-- THE ROUTE ADVISOR'S LINES for the loaded guide, one string (warnings in the
-- same amber the window uses elsewhere), or nil when there is nothing to say
-- or no advisor. Never throws: a panel must not die on advice.
local function adviceLines()
    local out = {}
    -- THE SYNC LINE (guide addon's own cursor vs the bot's step), when the
    -- source can number its steps. Drift in amber, in sync in green.
    local GSY = AA.GuideSync
    if GSY and GSY.Line then
        local okS, text, kind = pcall(GSY.Line)
        if okS and type(text) == "string" then
            out[#out + 1] = (kind == "warn" and "|cffffd200" or "|cff40d060") .. text .. "|r"
        end
    end
    local A = AA.GuideRouteAdvisor
    -- The advisor speaks about RestedXP's guide chain ("RXP should load ...");
    -- it is wrong for the Polestar source, so it is not shown there.
    local R = guide()
    if R and R.id == "alt_a" then A = nil end
    local ok, lines
    if A and A.Current then ok, lines = pcall(function() return (A:Current()) end) end
    if not ok or type(lines) ~= "table" or #lines == 0 then
        return #out > 0 and table.concat(out, NEWLINE) or nil
    end
    for i = 1, math.min(#lines, 4) do
        local L = lines[i]
        local t = type(L) == "table" and str(L.text) or nil
        if t then
            if L.kind == "orphan" or L.kind == "start" or L.kind == "chain" then
                t = "|cffffd200" .. t .. "|r"
            end
            out[#out + 1] = t
        end
    end
    if #out == 0 then return nil end
    return table.concat(out, NEWLINE)
end
QS._adviceLines = adviceLines

-- === THE GUIDE ============================================================
--
-- Everything this window reads from the loaded RestedXP guide, in ONE cached
-- read: its name, where the BOT is in it, the step being shown and the one
-- after it, and -- only when the "Coming up" list is open -- the next five
-- steps flattened to lines. Answers nil when there is no adapter; { why = }
-- when there is no guide; { failed = true } when the adapter threw.
--
-- WHERE THE BOT IS, NOT WHERE THE GUIDE IS (owner, 2026-09-28: "'coming up'
-- section does not progress with the bot itself?"): the engine's routeIndex
-- wins whenever there is one; RXP's own position is the fallback for when
-- questing is stopped.
--
-- THE CACHE MUST NOT OUTLIVE A STEP: the engine's step is one field read, so it
-- is checked first and the cache dropped the moment the bot moves on -- or the
-- arrows move the view, or the list is opened.
-- STEP NUMBERS AS THE GUIDE ADDON COUNTS THEM (owner, 2026-11-08: "these steps
-- dont match"). Our index is the raw one (88); Polestar's window counts only
-- the steps its player sees (62). A source with no such numbering (RXP) shows
-- the raw index, as before; with one, its number leads and ours is bracketed.
local function shownNo(g, i)
    if g and g.noOf and i then
        local ok, n = pcall(g.noOf, i)
        if ok and type(n) == "number" then return n end
    end
    return i
end
local function shownTotal(g) return (g and (g.dispTotal or g.total)) or 0 end
local function stepLabel(g, i)
    local n = shownNo(g, i)
    if n ~= i and i then return ("step %d [AA step %d]"):format(n, i) end
    return ("step %d"):format(i or 0)
end

function QS:_guideData(engineIdx)
    local R = guide()
    if not (R and R.Available) then self._g = nil; return nil end
    local okA, avail, why = pcall(function() return R:Available() end)
    if not okA then self._g = nil; return nil end
    if not avail then self._g = nil; return { why = str(why) } end

    local wantList = self._showList and not self._minimized
    local now = GetTime and GetTime() or 0
    local g = self._g
    if g and self._previewAt and (now - self._previewAt) < PREVIEW_TTL
        and engineIdx == self._previewIdx and self._viewIdx == self._gView
        and (g.listBuilt or not wantList) then
        return g
    end
    self._previewAt, self._previewIdx = now, engineIdx

    g = { avail = true }
    local ok = pcall(function()
        local info = R:GuideInfo()
        if type(info) == "table" then
            g.name, g.total, g.nextGuides = str(info.name), num(info.stepCount), info.nextGuides
        end
        if R.StepNo and R.DisplayTotal then
            g.dispTotal = R:DisplayTotal()
            if g.dispTotal then g.noOf = function(i) return (R:StepNo(i)) end end
        end
        g.pos = engineIdx or R:Position()
    end)
    if not ok then
        g.failed = true
    elseif not g.pos then
        -- The route is FINISHED, which is a real answer: it is the moment to
        -- move to the next guide in `next`.
        g.done = true
    else
        -- THE VIEW. The arrows browse; arriving back at the bot's own step,
        -- or running off either end, means following the bot again.
        local view = self._viewIdx
        if view and (view == g.pos or view < 1 or (g.total and view > g.total)) then
            view = nil
        end
        self._viewIdx = view
        g.view = view or g.pos
        g.browsing = view ~= nil
        if R.Step then
            pcall(function() g.step = R:Step(g.view) end)
            pcall(function() g.nextStep = R:Step(g.view + 1) end)
        end
        -- The Polestar source mirrors the addon's own step: its tasks, ticks and counters.
        if R.StepModel then pcall(function() g.model = R:StepModel(g.view) end) end
        if wantList then
            g.lines = self:_previewLines(R, g.pos)
            g.listBuilt = true
        end
    end
    self._gView = self._viewIdx
    self._g = g
    return g
end

-- The "Coming up" list, FLATTENED TO LINES, because that is the unit RXP lists
-- in: a step contributes one row per thing it wants, and only the first of
-- them carries the step number (owner, 2026-09-28: "i want quest sequencer to
-- look the same with how they list each step").
function QS:_previewLines(R, pos)
    local lines = {}
    pcall(function()
        local steps = R:Steps(pos, PREVIEW_ROWS)
        for i = 1, #steps do
            if #lines >= PREVIEW_LINES then break end
            local rs = steps[i]
            local src = rs.lines
            if not (src and #src > 0) then
                -- No renderable text on the step -- pure movement, usually. A
                -- missing row would misnumber every row under it.
                local d = R.Describe and R.Describe(rs)
                src = d and { { text = d } } or nil
            end
            if src then
                for j = 1, #src do
                    if #lines >= PREVIEW_LINES then break end
                    lines[#lines + 1] = {
                        index  = rs.index,
                        first  = (j == 1),
                        active = (i == 1),
                        text   = src[j].text,
                        tag    = src[j].tag,
                    }
                end
            end
        end
    end)
    return lines
end

-- Drop every cached guide read, so the next paint reads afresh.
function QS:_invalidate()
    self._previewAt = nil
end

-- The Guide Provider changed: the steps on show belong to the other source, so
-- drop the cache and repaint. Registered once per panel instance.
function QS:_hookSource()
    if self._gsHooked then return end
    local GS = AA.GuideSource
    if not (GS and GS.OnChange) then return end
    self._gsHooked = true
    GS:OnChange(function(newId, prevId)
        self._g = nil
        self._gView = nil
        self:_invalidate()
        if self._frame and self._frame:IsVisible() and self._repaint then
            pcall(self._repaint, self)
        end
    end)
end

-- === WINDOW API ===========================================================

function QS:Toggle()
    if self._frame and self._frame:IsVisible() then self:Hide() else self:Show() end
end

function QS:Show()
    if not self._frame then self:_create() end
    self._frame:Show()
    pcall(function() self:_update() end)
end

function QS:Hide()
    if self._menu then self._menu:Hide() end
    if self._frame then self._frame:Hide() end
end

local function saveFlag(key, on)
    pcall(function()
        if AA.Config and AA.Config.Set then AA.Config:Set(key, on and true or false) end
    end)
end

-- Strictly `== true`, so a missing key or a profile that has not loaded gives
-- the default (off) rather than a guess.
local function loadFlag(key)
    local v = false
    pcall(function()
        if AA.Config and AA.Config.Get then v = AA.Config:Get(key) == true end
    end)
    return v
end

-- MINIMISED (owner, 2026-10-02: "make it so we can 'minimise' to only show the
-- current objectives and what the bot is doing"): the header (with the quest's
-- name in it), the NOW line, the objective rows and any blocker. Nothing else.
function QS:ToggleMinimized()
    self:SetMinimized(not self._minimized)
end

function QS:SetMinimized(on)
    self._minimized = on and true or false
    saveFlag(MIN_KEY, self._minimized)
    self:_repaint()
end

-- The "Coming up" list: the next five guide steps, click one to flag it 'not
-- now'. Off by default -- the compact face is the point -- and remembered.
function QS:SetListShown(on)
    self._showList = on and true or false
    saveFlag(LIST_KEY, self._showList)
    self:_invalidate()
    self:_repaint()
end

-- The engine details: what it dispatched, the stall ladder, routes walked,
-- the destination coordinates. Off by default, and remembered.
function QS:SetDetailsShown(on)
    self._showDetails = on and true or false
    saveFlag(DETAILS_KEY, self._showDetails)
    self:_repaint()
end

function QS:ToggleNotes()
    self._notesOpen = not self._notesOpen
    saveFlag(NOTES_KEY, self._notesOpen)
    self:_repaint()
end

-- The arrows. They move what the window SHOWS, never the bot; reaching the
-- bot's own step again goes back to following it.
function QS:Browse(delta)
    local g = self._g
    if not (g and g.pos) then return end
    local view = (self._viewIdx or g.pos) + delta
    if view < 1 then view = 1 end
    if g.total and view > g.total then view = g.total end
    self._viewIdx = (view ~= g.pos) and view or nil
    self:_invalidate()
    self:_repaint()
end

function QS:BackToCurrent()
    self._viewIdx = nil
    self:_invalidate()
    self:_repaint()
end

-- Skip: flag the step being SHOWN 'not now' (owner, 2026-10-01: "can we have a
-- skip task flag ... its not a task that needs doing RIGHT NOW"), or bring it
-- back. The flag lives in the quest engine (SkipStep / IsStepSkipped), saved
-- per guide; the bot passes over a flagged step.
function QS:SkipViewed()
    local g = self._g
    local idx = g and g.view
    local QE = AA.QuestEngine
    if not (idx and QE and QE.SkipStep) then return end
    pcall(function() QE:SkipStep(idx, not isSkipped(idx)) end)
    self:_invalidate()
    self:_repaint()
end

-- Everything the "..." menu offers, by key. Exposed so the menu buttons and
-- the tests go through one place.
function QS:MenuAction(key)
    if self._menu then self._menu:Hide() end
    if key == "minimize" then
        self:ToggleMinimized()
    elseif key == "list" then
        self:SetListShown(not self._showList)
    elseif key == "details" then
        self:SetDetailsShown(not self._showDetails)
    elseif key == "clear" then
        local QE = AA.QuestEngine
        if QE and QE.ClearSkippedSteps then
            pcall(function() QE:ClearSkippedSteps() end)
        end
        self:_invalidate()
        self:_repaint()
    elseif key == "current" then
        self:BackToCurrent()
    elseif key == "close" then
        self:Hide()
    end
end

-- The menu's labels, which say what a click will DO from where things are now.
function QS:_menuLabel(key)
    if key == "minimize" then return self._minimized and "Restore full view" or "Minimise" end
    if key == "list" then return self._showList and "Hide upcoming steps" or "Show upcoming steps" end
    if key == "details" then return self._showDetails and "Hide engine details" or "Show engine details" end
    if key == "clear" then
        local n = skippedCount()
        return ("Clear 'not now' flags (%d)"):format(n), n > 0
    end
    if key == "current" then return "Back to the bot's step", self._viewIdx ~= nil end
    if key == "close" then return "Close window" end
    return key
end
local MENU_KEYS = { "minimize", "list", "details", "clear", "current", "close" }
QS._MENU_KEYS = MENU_KEYS

function QS:_repaint()
    if not self._frame then return end
    self:_pinTop()
    pcall(function() self:_update() end)
end

-- HOLD THE TOP EDGE STILL while the height changes. A frame anchored by its
-- centre grows and shrinks about the middle, and the button just clicked would
-- move out from under the cursor. Re-anchoring by the top-left corner, at the
-- place it already is, makes the bottom edge the one that moves.
function QS:_pinTop()
    local f = self._frame
    pcall(function()
        local left, top = f:GetLeft(), f:GetTop()
        -- nil until the frame has been laid out once.
        if type(left) ~= "number" or type(top) ~= "number" then return end
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    end)
end

-- === FRAME ================================================================

local function noWrap(fs)
    pcall(function() fs:SetWordWrap(false) end)
end

local function setIcon(tex, key)
    if not key then tex:Hide(); return end
    pcall(function()
        tex:SetTexture(ICON[key])
        if CROP[key] then tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        else tex:SetTexCoord(0, 1, 0, 1) end
        if key == "done" then tex:SetVertexColor(c("green"))
        else tex:SetVertexColor(1, 1, 1, 1) end
    end)
    tex:Show()
end

local function fontString(parent, size, colour, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(Theme.FONT, size, "")
    fs:SetJustifyH(justify or "LEFT")
    fs:SetTextColor(c(colour))
    return fs
end

-- A small text button: label, hover colour, tooltip, click.
local function textButton(parent, label, w, h, onClick, tip)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(w, h)
    local fs = fontString(b, 11, "text_secondary", "CENTER")
    fs:SetPoint("CENTER", b, "CENTER", 0, 0)
    fs:SetText(label)
    b.label = fs
    b:SetScript("OnEnter", function(me)
        fs:SetTextColor(c("gold"))
        local t = type(tip) == "function" and tip() or tip
        if t and GameTooltip then
            pcall(function()
                GameTooltip:SetOwner(me, "ANCHOR_CURSOR")
                GameTooltip:SetText(t, 1, 1, 1, 1, true)
                GameTooltip:Show()
            end)
        end
    end)
    b:SetScript("OnLeave", function()
        fs:SetTextColor(c("text_secondary"))
        if GameTooltip then pcall(function() GameTooltip:Hide() end) end
    end)
    b:SetScript("OnClick", onClick)
    return b
end

-- A child that takes the mouse (for its tooltip or a click) would otherwise
-- swallow the drag: hand the drag on to the window.
local function dragThrough(child, f)
    child:RegisterForDrag("LeftButton")
    child:SetScript("OnDragStart", function(me) me._dragged = true; f:StartMoving() end)
    child:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        QS:_pinTop()
    end)
end
QS._dragThrough = dragThrough

-- An arrow button drawn with the spellbook page art.
local function arrowButton(parent, key, onClick)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(18, 18)
    local t = b:CreateTexture(nil, "ARTWORK")
    t:SetAllPoints()
    setIcon(t, key)
    b.tex = t
    b:SetScript("OnClick", onClick)
    return b
end

function QS:_create()
    self:_hookSource()
    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    self._frame = f
    f:SetSize(W, 200)
    -- By the TOP, so a height change moves the bottom edge.
    f:SetPoint("TOP", UIParent, "CENTER", 260, 300)
    -- ROUNDED, like the reference: the tooltip border, tinted grey.
    f:SetBackdrop({
        bgFile = WHITE,
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    -- NEARLY OPAQUE, whatever alpha the theme colour carries (owner,
    -- 2026-10-01: "make it better to read lol?").
    do
        local r, g, b = c("bg_deep")
        f:SetBackdropColor(r, g, b, 0.96)
    end
    f:SetBackdropBorderColor(0.35, 0.36, 0.40, 0.9)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(me)
        me:StopMovingOrSizing()
        QS:_pinTop()
    end)
    f:SetFrameStrata("DIALOG")
    pcall(function() f:SetClipsChildren(true) end)

    -- === 1. HEADER TAB: icon, guide name and level range, state, close =====
    local bar = CreateFrame("Frame", nil, f)
    bar:SetPoint("TOPLEFT", 0, 0)
    bar:SetPoint("TOPRIGHT", 0, 0)
    bar:SetHeight(HEADER_H)

    -- The tab: a lighter patch behind the icon and the name only, sized to
    -- the name by _paintTitle.
    self.tabBg = bar:CreateTexture(nil, "BACKGROUND")
    self.tabBg:SetColorTexture(1, 1, 1, 0.06)
    self.tabBg:SetPoint("TOPLEFT", bar, "TOPLEFT", 4, -4)
    self.tabBg:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 4, 0)
    self.tabBg:SetWidth(160)

    self.tabIcon = bar:CreateTexture(nil, "ARTWORK")
    self.tabIcon:SetSize(14, 14)
    self.tabIcon:SetPoint("LEFT", bar, "LEFT", 10, -2)
    setIcon(self.tabIcon, "guide")

    self.titleText = fontString(bar, 11, "text_primary")
    self.titleText:SetPoint("LEFT", self.tabIcon, "RIGHT", 6, 0)
    noWrap(self.titleText)
    self.titleText:SetText(TITLE)

    -- The engine's state, top right, coloured. Every row below is only
    -- meaningful in light of it. -50: clear of the close button AND the
    -- restore button beside it.
    self.stateText = fontString(bar, 10, "text_secondary", "RIGHT")
    self.stateText:SetPoint("RIGHT", bar, "RIGHT", -50, -2)

    local close = textButton(bar, "x", 20, 20, function() QS:Hide() end)
    close:SetPoint("RIGHT", bar, "RIGHT", -6, -2)
    self.closeBtn = close

    -- RESTORE, in the header, because minimised hides the nav row and the
    -- "..." menu with it -- without this minimise was a one-way trap (and the
    -- choice is saved, so it survived a reload). Shown only when minimised.
    local restore = textButton(bar, "+", 20, 20, function() QS:SetMinimized(false) end,
        "Restore the full window")
    restore:SetPoint("RIGHT", close, "LEFT", -2, 0)
    restore:Hide()
    self.restoreBtn = restore

    -- THE HEADER TAB IS A TOGGLE too: click the guide name (or the quest name,
    -- when minimised) to minimise or restore. It still drags the window: a
    -- drag that ends over it is not a click.
    local tabBtn = CreateFrame("Button", nil, bar)
    tabBtn:SetAllPoints(self.tabBg)
    tabBtn:RegisterForDrag("LeftButton")
    tabBtn:SetScript("OnDragStart", function(me) me._dragged = true; f:StartMoving() end)
    tabBtn:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        QS:_pinTop()
    end)
    tabBtn:SetScript("OnClick", function(me)
        if me._dragged then me._dragged = nil; return end
        QS:ToggleMinimized()
    end)
    tabBtn:SetScript("OnEnter", function(me)
        if not GameTooltip then return end
        pcall(function()
            GameTooltip:SetOwner(me, "ANCHOR_CURSOR")
            GameTooltip:SetText(QS._minimized and "Click to restore the full window"
                or "Click to minimise -- only what the bot is doing and its objectives",
                1, 1, 1, 1, true)
            GameTooltip:Show()
        end)
    end)
    tabBtn:SetScript("OnLeave", function()
        if GameTooltip then pcall(function() GameTooltip:Hide() end) end
    end)
    self.tabBtn = tabBtn

    -- A long guide name stops short of the state word ("..." natively).
    self.titleText:SetPoint("RIGHT", self.stateText, "LEFT", -8, 0)

    local div = f:CreateTexture(nil, "ARTWORK")
    div:SetColorTexture(c("divider"))
    div:SetHeight(1)
    div:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 4, 0)
    div:SetPoint("TOPRIGHT", bar, "BOTTOMRIGHT", -4, 0)

    -- === 2. NAV ROW: < n / total >, Skip, ... ==============================
    local nav = CreateFrame("Frame", nil, f)
    nav:SetHeight(NAV_H)
    self.navRow = nav

    self.prevBtn = arrowButton(nav, "prev", function() QS:Browse(-1) end)
    self.prevBtn:SetPoint("LEFT", nav, "LEFT", PAD - 4, 0)

    -- The position. Click it to go back to the bot's step after browsing.
    local navBtn = textButton(nav, "", 70, 18, function() QS:BackToCurrent() end,
        function()
            if QS._viewIdx then return "Viewing a step ahead of the bot -- click to go back to its step" end
            return "The step the bot is on, of the guide's steps"
        end)
    navBtn:SetPoint("LEFT", self.prevBtn, "RIGHT", 2, 0)
    self.navBtn = navBtn
    self.navText = navBtn.label

    self.nextBtn = arrowButton(nav, "next", function() QS:Browse(1) end)
    self.nextBtn:SetPoint("LEFT", navBtn, "RIGHT", 2, 0)

    local menuBtn = textButton(nav, "...", 24, 18, function() QS:_toggleMenu() end, "More")
    menuBtn:SetPoint("RIGHT", nav, "RIGHT", -PAD + 4, 0)
    self.menuBtn = menuBtn

    local skipBtn = CreateFrame("Button", nil, nav)
    skipBtn:SetSize(56, 18)
    skipBtn:SetPoint("RIGHT", menuBtn, "LEFT", -6, 0)
    skipBtn.icon = skipBtn:CreateTexture(nil, "ARTWORK")
    skipBtn.icon:SetSize(14, 14)
    skipBtn.icon:SetPoint("LEFT", skipBtn, "LEFT", 0, 0)
    setIcon(skipBtn.icon, "next")
    skipBtn.label = fontString(skipBtn, 11, "text_secondary")
    skipBtn.label:SetPoint("LEFT", skipBtn.icon, "RIGHT", 2, 0)
    skipBtn.label:SetText("Skip")
    skipBtn:SetScript("OnClick", function() QS:SkipViewed() end)
    skipBtn:SetScript("OnEnter", function(me)
        me.label:SetTextColor(c("gold"))
        if not GameTooltip then return end
        pcall(function()
            GameTooltip:SetOwner(me, "ANCHOR_CURSOR")
            GameTooltip:SetText(QS._skipTip or "Flag this step 'not now'", 1, 1, 1, 1, true)
            GameTooltip:Show()
        end)
    end)
    skipBtn:SetScript("OnLeave", function(me)
        me.label:SetTextColor(c("text_secondary"))
        if GameTooltip then pcall(function() GameTooltip:Hide() end) end
    end)
    self.skipBtn = skipBtn

    -- === 3. STEP TITLE, with a map pin, and the zone under it ==============
    self.pinIcon = f:CreateTexture(nil, "ARTWORK")
    self.pinIcon:SetSize(14, 14)
    setIcon(self.pinIcon, "pin")

    self.questText = fontString(f, 14, "text_primary")
    self.questText:SetTextColor(1, 1, 1, 1)
    noWrap(self.questText)

    self.questSub = fontString(f, 10, "text_secondary")
    noWrap(self.questSub)

    -- === THE NOW LINE =====================================================
    --
    -- "what is the bots next objective... Kill NAME x/x, Loot ITEMNAME x/x,
    -- Move to NPCNAME XYZ" (owner, 2026-09-27). Built from Status() fields
    -- only, so it cannot disagree with the engine. emptyText takes the same
    -- place when there is no quest in hand: the engine's explanation.
    self.nowText = fontString(f, 11, "cyan")
    self.emptyText = fontString(f, 11, "cyan")

    -- === 4. OBJECTIVE ROWS ================================================
    -- A fixed pool, shown and hidden, never recreated.
    for i = 1, MAX_ROWS do
        local row = CreateFrame("Frame", nil, f)
        row:SetHeight(ROW_H)

        row.bg = row:CreateTexture(nil, "BACKGROUND")
        row.bg:SetAllPoints()
        row.bg:SetColorTexture(c("cyan_bg"))
        row.bg:Hide()

        -- The accent bar on the live row.
        row.accent = row:CreateTexture(nil, "ARTWORK")
        row.accent:SetColorTexture(c("gold"))
        row.accent:SetWidth(2)
        row.accent:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
        row.accent:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
        row.accent:Hide()

        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(14, 14)
        row.icon:SetPoint("LEFT", row, "LEFT", 6, 0)

        -- The checkbox on the right, ticked when done.
        row.box = row:CreateTexture(nil, "ARTWORK")
        row.box:SetSize(16, 16)
        row.box:SetPoint("RIGHT", row, "RIGHT", -2, 0)
        setIcon(row.box, "box")
        row.tick = row:CreateTexture(nil, "OVERLAY")
        row.tick:SetSize(16, 16)
        row.tick:SetPoint("CENTER", row.box, "CENTER", 0, 0)
        pcall(function() row.tick:SetTexture(ICON.done) end)
        row.tick:Hide()

        row.count = fontString(row, 11, "text_secondary", "RIGHT")
        row.count:SetPoint("RIGHT", row, "RIGHT", -22, 0)
        row.count:SetWidth(44)

        row.text = fontString(row, 11, "text_primary")
        row.text:SetPoint("LEFT", row, "LEFT", 24, 0)
        row.text:SetPoint("RIGHT", row, "RIGHT", -68, 0)
        noWrap(row.text)

        -- The detail the old second line carried (distance, the engine's
        -- verb, the client's own wording) is the row's tooltip now.
        row:EnableMouse(true)
        dragThrough(row, f)
        row:SetScript("OnEnter", function(me)
            if not (me._tip and GameTooltip) then return end
            pcall(function()
                GameTooltip:SetOwner(me, "ANCHOR_CURSOR")
                GameTooltip:SetText(clean(me.text:GetText()) or "", 1, 1, 1)
                GameTooltip:AddLine(me._tip, 0.8, 0.8, 0.8, true)
                GameTooltip:Show()
            end)
        end)
        row:SetScript("OnLeave", function()
            if GameTooltip then pcall(function() GameTooltip:Hide() end) end
        end)

        row:Hide()
        self._rows[i] = row
    end

    -- === 5. NOTES: the guide's text for the step, click to expand =========
    self.notesText = fontString(f, 10, "text_secondary")
    self.notesText:SetJustifyV("TOP")
    local notesBtn = CreateFrame("Button", nil, f)
    notesBtn:SetAllPoints(self.notesText)
    notesBtn:SetScript("OnClick", function() QS:ToggleNotes() end)
    self.notesBtn = notesBtn

    -- === 6. THEN: the next step's target ==================================
    self.thenText = fontString(f, 10, "text_secondary")
    noWrap(self.thenText)

    -- === WHAT IS STOPPING IT ==============================================
    --
    -- Written for the 2026-09-27 report: AANav answered `no_tile` to every
    -- request, the character could not move, and every surface in the UI still
    -- said "questing is running". A route that cannot be COMPUTED is not a
    -- quest-logic failure and must never look like one. Always shown when set,
    -- minimised included.
    self.alertText = fontString(f, 9, "red")

    -- === ROUTE ADVICE (RXP-47) ============================================
    -- Under the status block: which guide RestedXP loads next, a class chain
    -- no guide leads into, orphan / parallel guides, an ambiguous start guide.
    -- ADVICE ONLY -- aa/systems/guide_route_advisor.lua never writes to RXP.
    self.adviceText = fontString(f, 9, "text_secondary")

    -- === ENGINE DETAILS (menu) ============================================
    -- What the engine dispatched this tick, the anti-wedge counter, routes
    -- walked, and the destination / in-combat line.
    self.footDiv = f:CreateTexture(nil, "ARTWORK")
    self.footDiv:SetColorTexture(c("divider"))
    self.footDiv:SetHeight(1)
    self.nowSub = fontString(f, 9, "text_secondary")
    self.footText = fontString(f, 9, "text_secondary")

    -- === COMING UP (menu) =================================================
    --
    -- "i also want to be able to see the next 5 quests that are planned and
    -- their objectives" (owner, 2026-09-27), rendered the way RestedXP renders
    -- it: a step number in a gutter, then the guide's own lines VERBATIM --
    -- RXP composes its icons and colour codes into the text and a FontString
    -- draws |T...|t and |c...|r natively. It is the GUIDE's plan, and the
    -- header says so.
    self.previewHeader = fontString(f, 10, "text_dim")

    -- RIGHT-CLICK THE HEADER clears every 'not now' flag in the guide -- a
    -- flagged step the bot has gone past is no longer in the list to click.
    local hdrBtn = CreateFrame("Button", nil, f)
    hdrBtn:SetAllPoints(self.previewHeader)
    hdrBtn:RegisterForClicks("RightButtonUp")
    hdrBtn:SetScript("OnClick", function() QS:MenuAction("clear") end)
    self.previewClear = hdrBtn

    self._preview = {}
    local prev
    for i = 1, PREVIEW_LINES do
        local row = CreateFrame("Frame", nil, f)
        row:SetHeight(LINE_H)
        if prev then
            row:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, 0)
        else
            row:SetPoint("TOPLEFT", self.previewHeader, "BOTTOMLEFT", 4, -6)
        end
        row:SetPoint("RIGHT", f, "RIGHT", -PAD, 0)

        row.bg = row:CreateTexture(nil, "BACKGROUND")
        row.bg:SetAllPoints()
        row.bg:SetColorTexture(c("cyan_bg"))
        row.bg:Hide()

        row.num = fontString(row, 11, "text_dim", "RIGHT")
        row.num:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -1)
        row.num:SetWidth(GUTTER - 4)

        -- A hairline above each step's FIRST line (never the first row).
        row.sep = row:CreateTexture(nil, "ARTWORK")
        row.sep:SetColorTexture(c("divider"))
        row.sep:SetHeight(1)
        row.sep:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
        row.sep:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
        row.sep:Hide()

        row.text = fontString(row, 11, "text_primary")
        row.text:SetPoint("TOPLEFT", row, "TOPLEFT", GUTTER, -1)
        row.text:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        row.text:SetJustifyV("TOP")
        -- White, so RXP's own colour spans are the only colour on the line.
        row.text:SetTextColor(1, 1, 1)

        -- Click to flag the step this line belongs to "not now", click again
        -- to restore it.
        row:EnableMouse(true)
        dragThrough(row, f)
        row:SetScript("OnMouseUp", function(me, button)
            if button ~= "LeftButton" or not me._stepIndex then return end
            -- The end of a drag is not a click on the step.
            if me._dragged then me._dragged = nil; return end
            local QE = AA.QuestEngine
            if not (QE and QE.SkipStep and QE.IsStepSkipped) then return end
            pcall(function()
                QE:SkipStep(me._stepIndex, not QE:IsStepSkipped(me._stepIndex))
            end)
            QS:_invalidate()
            QS:_repaint()
        end)
        row:SetScript("OnEnter", function(me)
            if not (me._stepIndex and GameTooltip) then return end
            pcall(function()
                GameTooltip:SetOwner(me, "ANCHOR_CURSOR")
                GameTooltip:SetText(("Step %d"):format(me._stepIndex))
                GameTooltip:AddLine(me._skipped
                    and "Flagged 'not now' -- the bot passes over it." .. NEWLINE .. "Click to bring it back."
                    or "Click to flag this step 'not now'." .. NEWLINE .. "The bot will pass over it and carry on with the next.",
                    1, 1, 1, true)
                GameTooltip:Show()
            end)
        end)
        row:SetScript("OnLeave", function()
            if GameTooltip then pcall(function() GameTooltip:Hide() end) end
        end)

        self._preview[i] = row
        prev = row
    end

    -- === 7. PROGRESS: a thin gold bar and the percentage ==================
    self.barTrack = f:CreateTexture(nil, "ARTWORK")
    self.barTrack:SetColorTexture(1, 1, 1, 0.08)
    self.barTrack:SetHeight(3)
    self.barTrack:SetWidth(BAR_W)
    self.barFill = f:CreateTexture(nil, "OVERLAY")
    self.barFill:SetColorTexture(c("gold"))
    self.barFill:SetHeight(3)
    self.barFill:SetWidth(1)
    self.pctText = fontString(f, 9, "gold", "RIGHT")

    -- THE SAVED CHOICES, read once, here.
    self._minimized   = loadFlag(MIN_KEY)
    self._showList    = loadFlag(LIST_KEY)
    self._showDetails = loadFlag(DETAILS_KEY)
    self._notesOpen   = loadFlag(NOTES_KEY)

    -- ONE ticker, and it does nothing while the window is hidden. pcall'd: a
    -- throw inside a repeating ticker kills the ticker, so the window would
    -- silently freeze rather than error.
    C_Timer.NewTicker(REFRESH, function()
        if not (QS._frame and QS._frame:IsVisible()) then return end
        local ok, err = pcall(function() QS:_update() end)
        if not ok and not QS._warned then
            QS._warned = true
            AA.Log:Error("Quest Sequence", "Update failed: %s", tostring(err))
        end
    end)
end

-- The "..." menu: a small list under the button. A child of UIParent, not the
-- window, because the window clips its children and the menu can hang below a
-- short window.
function QS:_toggleMenu()
    local m = self._menu
    if m and m:IsShown() then m:Hide(); return end
    if not m then
        m = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
        m:SetSize(180, #MENU_KEYS * 20 + 8)
        m:SetBackdrop({
            bgFile = WHITE,
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        do
            local r, g, b = c("bg_deep")
            m:SetBackdropColor(r, g, b, 0.98)
        end
        m:SetBackdropBorderColor(0.35, 0.36, 0.40, 0.9)
        m:SetFrameStrata("FULLSCREEN_DIALOG")
        m:EnableMouse(true)
        m.items = {}
        for i = 1, #MENU_KEYS do
            local key = MENU_KEYS[i]
            local b = CreateFrame("Button", nil, m)
            b:SetHeight(20)
            b:SetPoint("TOPLEFT", m, "TOPLEFT", 4, -4 - (i - 1) * 20)
            b:SetPoint("RIGHT", m, "RIGHT", -4, 0)
            b.hl = b:CreateTexture(nil, "BACKGROUND")
            b.hl:SetAllPoints()
            b.hl:SetColorTexture(c("cyan_bg"))
            b.hl:Hide()
            b.label = fontString(b, 11, "text_primary")
            b.label:SetPoint("LEFT", b, "LEFT", 8, 0)
            b:SetScript("OnEnter", function(me) if me._on then me.hl:Show() end end)
            b:SetScript("OnLeave", function(me) me.hl:Hide() end)
            b:SetScript("OnClick", function(me)
                if me._on then QS:MenuAction(key) end
            end)
            m.items[i] = b
        end
        self._menu = m
    end
    for i = 1, #MENU_KEYS do
        local b = m.items[i]
        local label, enabled = self:_menuLabel(MENU_KEYS[i])
        if enabled == nil then enabled = true end
        b._on = enabled
        b.label:SetText(label)
        b.label:SetTextColor(c(enabled and "text_primary" or "text_dim"))
    end
    m:ClearAllPoints()
    m:SetPoint("TOPRIGHT", self.menuBtn, "BOTTOMRIGHT", 0, -2)
    m:Show()
end

-- === PAINT ================================================================

-- The header tab's text: the guide as "Name (lo-hi)", or the window's own
-- name. Minimised, it is the quest's name -- the title block that named it is
-- hidden. Cut in Lua so it never runs under the state word.
function QS:_paintTitle(g, qtitle)
    local t
    if self._minimized and qtitle and qtitle ~= "" then
        t = truncate(qtitle, MIN_TITLE_CHARS)
    else
        t = headerText(g and g.name)
    end
    self.titleText:SetText(t)
    pcall(function()
        local w = self.titleText:GetStringWidth()
        if type(w) == "number" then self.tabBg:SetWidth(math.min(w + 36, W - 90)) end
    end)
end

-- The nav row, the Skip button and the progress bar: all three are the guide
-- position.
function QS:_paintNav(g)
    local pct
    if g and g.pos then
        self.navText:SetText(("%d / %d"):format(shownNo(g, g.view or g.pos), shownTotal(g)))
        self.navText:SetTextColor(c(g.browsing and "gold" or "text_primary"))
        pct = percent(g.pos, g.total)
        self.prevBtn:SetAlpha((g.view or g.pos) > 1 and 1 or 0.35)
        self.nextBtn:SetAlpha((not g.total or (g.view or g.pos) < g.total) and 1 or 0.35)
        local sk = isSkipped(g.view)
        self.skipBtn.label:SetText(sk and "Unskip" or "Skip")
        self.skipBtn:SetAlpha(1)
        if sk then
            self._skipTip = ("Step %d is flagged 'not now'. Click to bring it back."):format(g.view)
        elseif g.view == g.pos then
            -- The bot's OWN step: skipping it abandons what it is doing now.
            self._skipTip = ("Step %d is the step the bot is on RIGHT NOW. Skipping it "
                .. "stops this work and moves the bot on to the next step."):format(g.view)
        else
            self._skipTip = ("Flag step %d 'not now' -- the bot passes over it and carries on."):format(g.view)
        end
    else
        self.navText:SetText(g and g.done and "done" or "- / -")
        self.navText:SetTextColor(c("text_secondary"))
        pct = percent(nil, nil, g and g.done)
        self.prevBtn:SetAlpha(0.35)
        self.nextBtn:SetAlpha(0.35)
        self.skipBtn.label:SetText("Skip")
        self.skipBtn:SetAlpha(0.35)
        self._skipTip = "No guide step to flag"
    end
    self._pct = pct
    if pct then
        self.pctText:SetText(("%d%%"):format(pct))
        self.barFill:SetWidth(math.max(1, math.floor(BAR_W * pct / 100)))
    else
        self.pctText:SetText("")
    end
end

function QS:_paintRow(row, m)
    if m.ownIcon then row.icon:Hide() else setIcon(row.icon, iconFor(m.state, m.kind)) end
    row._iconKey = (not m.ownIcon) and iconFor(m.state, m.kind) or nil
    row._state = m.state
    row.text:SetText(m.text or "")
    row.text:SetTextColor(c(m.state == "done" and "text_secondary" or "text_primary"))
    row.count:SetText(m.count or "")
    row.count:SetTextColor(c(m.countColour or "text_secondary"))
    row._countColour = m.countColour
    if m.check == false then
        row.box:Hide(); row.tick:Hide()
    else
        row.box:Show()
        if m.state == "done" then row.tick:Show() else row.tick:Hide() end
    end
    local live = m.state == "live"
    row.bg:SetShown(live)
    row.accent:SetShown(live)
    -- Done rows dimmed with ALPHA, so the light-blue name span fades with the
    -- rest of the line rather than staying bright.
    row:SetAlpha(m.state == "done" and 0.6 or 1)
    row._tip = m.tip
    row:Show()
end

function QS:_update()
    local s = status()
    local engineIdx = s and num(s.routeIndex) or nil
    local g = self:_guideData(engineIdx)
    local state = s and tostring(s.state or "IDLE"):upper() or nil
    local held = s and s.held and true or false

    -- The state word. "in combat", not "held" (owner, 2026-09-28): HELD is
    -- the engine's internal word, and the cause is always combat.
    if not s then
        self.stateText:SetText("no engine")
        self.stateText:SetTextColor(c("text_dim"))
    else
        -- The operator's words (owner, 2026-11-16): WORK reads as QUESTING, and a
        -- fight that came to us is FIGHTING, not "DEFEND (in combat)". The colour
        -- is still keyed on the engine's own state word.
        local word = state
        if state == "WORK" then word = "QUESTING"
        elseif state == "DEFEND" then word = "FIGHTING"
        elseif held then word = state .. " (in combat)" end
        self.stateText:SetText(word)
        self.stateText:SetTextColor(c(STATE_COLOUR[state] or "text_secondary"))
    end

    local qid = s and num(s.questID) or nil
    local qtitle = s and str(s.questTitle) or nil
    self:_paintTitle(g, qid and qtitle or nil)
    self:_paintNav(g)

    -- === WHAT THE WINDOW SHOWS: the bot's quest, or a guide step =========
    local st = g and g.step
    local zone = g and (g.step or g.name) and zoneName(st, g.name) or nil
    local title, rowsM, notesPlain, notesFull
    local sub = {}
    if zone then sub[#sub + 1] = zone end
    -- The bot's quest, read whatever is on display: the NOW line is always
    -- the bot's, browsing or not.
    local liveObj, ready, objs, liveIdx
    if qid then
        objs = objectives(qid)
        ready = readyForTurnIn(qid)
        liveIdx = num(s.objIndex)
        -- The objective the ENGINE chose, matched on o.index rather than array
        -- position: the two differ whenever the client returns them out of
        -- order.
        for i = 1, #objs do
            if objs[i].index == liveIdx then liveObj = objs[i]; break end
        end
    end

    if g and g.browsing then
        -- BROWSING: the step the arrows are on, as the guide lists it.
        title = stepHeadline(st) or ("Step " .. tostring(g.view))
        rowsM = stepRows(st, (guide() or {}).Describe)
        sub[#sub + 1] = stepLabel(g, g.view) .. " -- the guide's, not the bot's"
    elseif qid then
        title = (qtitle and qtitle ~= "") and qtitle or ("Quest " .. tostring(qid))
        local TA = AA.QuestEngine and AA.QuestEngine._TYPE_ACTION
        rowsM = objectiveRows(objs, liveIdx, ready, ready and self:_giver(qid) or nil, TA)
        -- How far the live objective is, on its tooltip (the old second line).
        local d = num(s.navDist)
        for i = 1, #rowsM do
            local m = rowsM[i]
            if d and m.state == "live" and m.kind ~= "turnin" then
                m.tip = (m.tip and (m.tip .. NEWLINE) or "") .. ("%.0f yd away"):format(d)
            end
        end
        -- THE GUIDE'S STEP IS THE NOTES when the guide owns the tick (owner,
        -- 2026-09-29: a guide STEP serves several quests in one place, and
        -- RestedXP's own window leads with it). Only then: with the log
        -- driving, the guide's cursor need not be about this quest.
        if engineIdx and st then
            sub[#sub + 1] = stepLabel(g, engineIdx)
            notesPlain, notesFull = stepNotes(st)
        end
    elseif st then
        -- No quest in hand -- a travel, a vendor, a hearth: most guide steps
        -- carry no quest id. The step itself is the content.
        title = stepHeadline(st)
        rowsM = stepRows(st, (guide() or {}).Describe)
        sub[#sub + 1] = stepLabel(g, g.view)
    end
    -- === THE POLESTAR STEP, AS ITS OWN WINDOW SHOWS IT (owner, 2026-11-08) ===
    -- Title (the step's first person), then each task on its own line with a
    -- tick only where the addon's own status says done, counters, the "Then:"
    -- lines of the groups after, and the step note. The task the bot is on is
    -- the live row (only while the panel follows the bot).
    local model = g and g.model
    if model then
        local liveN, liveRow
        local R = guide()
        if not g.browsing and s and R and R.CurrentTask then
            local okT, n, row = pcall(R.CurrentTask, model, qid, str(s.routeAction))
            if okT then liveN, liveRow = n, row end
        end
        title = model.title or title
        rowsM = QS._modelRows(model, liveN)
        if model.place then sub[#sub + 1] = model.place end
        if liveN then
            sub[#sub + 1] = ("task %d of %d: %s"):format(liveN, #model.rows, clean(liveRow.text) or liveRow.text)
        end
        local np = model.note and clean(model.note)
        if np then notesPlain, notesFull = np, model.note end
    end
    rowsM = rowsM or {}
    if g and g.view and isSkipped(g.view) then
        sub[#sub + 1] = "|cffffd200flagged 'not now'|r"
    end

    self.questText:SetText(title or "")
    self.questSub:SetText(title and table.concat(sub, "  -  ") or "")

    local r = 0
    for i = 1, #rowsM do
        if r >= MAX_ROWS then break end
        r = r + 1
        self:_paintRow(self._rows[r], rowsM[i])
    end
    self._rowsUsed = r
    for i = r + 1, MAX_ROWS do self._rows[i]:Hide() end

    self.notesText:SetText(notesLine(notesPlain, notesFull, self._notesOpen) or "")
    self.thenText:SetText(thenText(g) or "")

    -- === THE LIVE LINE ===================================================
    local now, said
    if not s then
        -- NO ENGINE AT ALL. Distinguished from "running but idle": one means
        -- an old build or a failed load, the other that there is nothing to do.
        said = "QuestEngine:Status() is not available on this build. Update the "
            .. "bot, or start Questing from the Scripts page."
    elseif not qid then
        -- A ROUTE STEP IS NOT "NOTHING TO DO" (owner, 2026-09-28, reading
        -- "Nothing to do: travel to 10773, 926." off his screen while the bot
        -- walked there), and a stand-down is not either. Only IDLE means
        -- nothing to do; every other state says what it is, in the engine's
        -- sentence when it has one. The engine's own explanation wins over the
        -- generic text -- e.g. both halves switched off on purpose.
        local routeWhy = str(s.routeWhy)
        local why = str(s.reason)
        local generic = "No quest selected. Either the log is empty, or every quest has "
            .. "been skipped -- Clear skipped on the Quest List page brings them back."
        if s.errand and why then
            -- An Exploration errand interrupts whatever step is on the books.
            said = capReason(s) .. "."
        elseif engineIdx and routeWhy then
            said = ("Route step %d: %s."):format(engineIdx, routeWhy)
        elseif state == "IDLE" then
            said = why and ("Nothing to do: " .. why .. ".") or generic
        elseif why then
            said = capReason(s) .. "."
        elseif state == "WORK" then
            said = generic
        else
            said = STATE_SENTENCE[state] or generic
        end
    else
        now = nowLine(s, state, liveObj, ready and self:_giver(qid) or nil)
    end
    self.emptyText:SetText(said or "")
    self.nowText:SetText(now or "")
    self.nowText:SetTextColor(c(held and "yellow" or "cyan"))

    -- THE BLOCKER, even with no quest: "No quest selected" over a dead nav
    -- server is exactly the state the 2026-09-27 report was in.
    self.alertText:SetText(s and blockerLine(s) or "")
    self.adviceText:SetText(adviceLines() or "")

    -- === ENGINE DETAILS ==================================================
    local bits, sub2 = {}, nil
    if s and qid then
        -- LOOT CARRIES A QUEST BUT NO OBJECTIVE: the engine's loot gate clears
        -- the objective half of _status while keeping questID/questTitle, so
        -- the rows draw with no live one. Say why.
        if state == "LOOT" then
            bits[#bits + 1] = "standing down to loot -- objective work resumes when the corpse is cleared"
        elseif s.errand and (state == "GATHER" or state == "CRAFT" or state == "CAMP") then
            bits[#bits + 1] = "an Exploration errand -- objective work resumes when it is done"
        elseif state == "GATHER" then
            bits[#bits + 1] = "standing down to gather -- objective work resumes when the corpse is done"
        elseif state == "RECOVER" or state == "DEAD" then
            bits[#bits + 1] = "dead -- questing resumes once the character is alive again"
        elseif state == "BAGS" or state == "VENDOR" then
            bits[#bits + 1] = "bags full -- questing resumes when there is room to loot again"
        elseif state == "SICK" then
            bits[#bits + 1] = "resurrection sickness -- fighting resumes when it wears off"
        elseif s.action then
            bits[#bits + 1] = "doing: " .. tostring(s.action)
        end
        local sc, sl = num(s.stallCount), num(s.stallLimit)
        if sc and sl then bits[#bits + 1] = ("stall %d/%d"):format(sc, sl) end
        -- A COUNT OF LEGS WALKED, NOT A POSITION IN THE GUIDE (owner,
        -- 2026-09-29: "why is our quest seuencer out of sync with restedxp?").
        -- routeStep counts nav legs issued this run; the guide step is the nav
        -- row's number.
        local rs = num(s.routeStep)
        if rs and rs > 0 then
            bits[#bits + 1] = ("%d route%s walked"):format(rs, rs == 1 and "" or "s")
        end
        if held then bits[#bits + 1] = "IN COMBAT -- the rotation owns the fight" end
        if held then
            sub2 = "in combat -- the rotation owns the fight, so nothing moves until it ends"
        elseif movingNow(s) then
            local ax, ay = num(s.aimX), num(s.aimY)
            if ax and ay then sub2 = ("destination %.0f, %.0f"):format(ax, ay) end
        end
    end
    self.footText:SetText(table.concat(bits, "   |   "))
    self.nowSub:SetText(sub2 or "")

    self:_paintPreview(g)
    self:_relayout()
end

-- Paints the "Coming up" list, or hides it. Never asks the guide for it while
-- it is hidden: building it walks five steps.
function QS:_paintPreview(g)
    local rows = self._preview or {}
    if not self._showList or self._minimized then
        for i = 1, #rows do self:_blankRow(rows[i]) end
        return
    end
    if not g or g.failed or not g.avail then
        -- SAY WHY, do not go blank (owner, 2026-09-28, with a screenshot of
        -- the section showing nothing). The adapter names the guide RXP has
        -- SELECTED when it has one.
        self.previewHeader:SetText("Coming up")
        self:_previewMessage((g and g.why) or "no RestedXP guide available")
        return
    end
    if g.done then
        self.previewHeader:SetText(("RestedXP: '%s' is complete"):format(tostring(g.name)))
        local nxt = g.nextGuides and g.nextGuides[1]
        self:_previewMessage(nxt and ("next guide: " .. nxt) or "no follow-on guide named")
        return
    end
    local flagged = skippedCount()
    local header = ("Coming up -- RestedXP '%s', step %d of %d")
        :format(tostring(g.name), g.pos or 0, g.total or 0)
    if flagged > 0 then
        -- Its OWN line, on purpose: appended to the first it wrapped mid-phrase.
        header = header .. NEWLINE
            .. ("|cffffd200%d step%s flagged 'not now' -- right-click here to clear|r")
                :format(flagged, flagged == 1 and "" or "s")
    end
    self.previewHeader:SetText(header)

    local lines = g.lines or {}
    for i = 1, #rows do
        local row = rows[i]
        local L = lines[i]
        if not L then
            self:_blankRow(row)
        else
            row:Show()
            row._shownFlag = true
            row._stepIndex = L.index
            local skipped = L.index and isSkipped(L.index) or false
            row._skipped = skipped
            -- The number only on a step's FIRST line.
            row.num:SetText(L.first and (tostring(L.index) .. ".") or "")
            row.text:SetText(((skipped and L.first) and "|cffffd200[not now]|r " or "")
                .. (L.text or ""))
            -- A STEP STARTS WITH A GAP AND A HAIRLINE (never the first row).
            local newStep = (L.first and i > 1) and true or false
            local pad = newStep and 6 or 2
            row.num:ClearAllPoints()
            row.num:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -pad)
            row.text:ClearAllPoints()
            row.text:SetPoint("TOPLEFT", row, "TOPLEFT", GUTTER, -pad)
            row.text:SetPoint("RIGHT", row, "RIGHT", 0, 0)
            if newStep then row.sep:Show() else row.sep:Hide() end
            row.num:SetTextColor(c(L.active and "gold" or "text_dim"))
            -- Dim with ALPHA, not a text colour: the colour spans are RXP's.
            row:SetAlpha(skipped and 0.4 or (L.active and 1 or 0.85))
            if L.active then row.bg:Show() else row.bg:Hide() end
            -- HEIGHT FROM THE STRING, so a wrapped line pushes the rows below
            -- it down instead of drawing through them.
            local h = LINE_H
            local okH, sh = pcall(function() return row.text:GetStringHeight() end)
            if okH and type(sh) == "number" and sh + 4 > h then h = sh + 4 end
            row:SetHeight(h + (pad - 2))
        end
    end
end

-- A one-line message where the list would be.
function QS:_previewMessage(text)
    local rows = self._preview or {}
    if not rows[1] then return end
    rows[1]:Show()
    rows[1]._shownFlag = true
    rows[1]._stepIndex, rows[1]._skipped = nil, nil
    rows[1]:SetAlpha(1)
    rows[1].bg:Hide()
    rows[1].sep:Hide()
    rows[1].num:SetText("")
    rows[1].text:SetText(text or "")
    rows[1]:SetHeight(LINE_H)
    for i = 2, #rows do self:_blankRow(rows[i]) end
end

-- Emptied AND collapsed. The rows anchor to each other, so a blank row left at
-- full height would leave a gap in the middle of the list.
function QS:_blankRow(row)
    row._stepIndex, row._skipped = nil, nil
    row.num:SetText("")
    row.text:SetText("")
    row.bg:Hide()
    row.sep:Hide()
    row:SetHeight(1)
    row:Hide()
    row._shownFlag = false
end

-- === LAYOUT ===============================================================
--
-- ONE TOP-DOWN STACK. Every block that has something to show is placed under
-- the one before it, and the frame ends under the last -- so the window is
-- always exactly its content (owner, 2026-09-28: "i feel thus window is far
-- too large"). The y of every block is kept in self._layout for the tests.

local function textHeight(fs, floor)
    local h = floor
    pcall(function()
        local sh = fs:GetStringHeight()
        if type(sh) == "number" and sh > h then h = sh end
    end)
    return h
end

local function place(widget, f, x, y, rightInset)
    widget:ClearAllPoints()
    widget:SetPoint("TOPLEFT", f, "TOPLEFT", x, y)
    if rightInset then widget:SetPoint("RIGHT", f, "RIGHT", -rightInset, 0) end
end

function QS:_relayout()
    local f = self._frame
    if not f then return end
    local min = self._minimized
    local L = {}
    local y = -HEADER_H - 4

    -- The way back from minimised, always reachable while minimised.
    self.restoreBtn:SetShown(min)

    -- 2. Nav row.
    self.navRow:SetShown(not min)
    if not min then
        place(self.navRow, f, 0, y, 0)
        L.nav = y
        y = y - NAV_H - 6
    end

    -- 3. Title and zone.
    local hasTitle = not min and (self.questText:GetText() or "") ~= ""
    self.questText:SetShown(hasTitle)
    self.pinIcon:SetShown(hasTitle)
    local hasSub = hasTitle and (self.questSub:GetText() or "") ~= ""
    self.questSub:SetShown(hasSub)
    if hasTitle then
        place(self.pinIcon, f, PAD, y - 2)
        place(self.questText, f, PAD + 20, y, PAD)
        L.title = y
        y = y - 18
        if hasSub then
            place(self.questSub, f, PAD + 20, y, PAD)
            L.sub = y
            y = y - 14
        end
        y = y - 6
    end

    -- The live line: the NOW line, or the engine's explanation.
    local live = ((self.nowText:GetText() or "") ~= "") and self.nowText
        or (((self.emptyText:GetText() or "") ~= "") and self.emptyText) or nil
    self.nowText:SetShown(live == self.nowText)
    self.emptyText:SetShown(live == self.emptyText)
    if live then
        place(live, f, PAD, y, PAD)
        L.now = y
        y = y - textHeight(live, 14) - 6
    end

    -- 4. Objective rows.
    local used = self._rowsUsed or 0
    for i = 1, used do
        local row = self._rows[i]
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 6, y - (i - 1) * ROW_H)
        row:SetPoint("RIGHT", f, "RIGHT", -6, 0)
    end
    if used > 0 then
        L.rows = y
        y = y - used * ROW_H - 4
    end

    -- 5. Notes.
    local hasNotes = not min and (self.notesText:GetText() or "") ~= ""
    self.notesText:SetShown(hasNotes)
    self.notesBtn:SetShown(hasNotes)
    if hasNotes then
        place(self.notesText, f, PAD, y, PAD)
        if self._notesOpen then
            pcall(function() self.notesText:SetWordWrap(true) end)
        else
            noWrap(self.notesText)
        end
        L.notes = y
        y = y - (self._notesOpen and textHeight(self.notesText, 12) or 12) - 6
    end

    -- 6. Then.
    local hasThen = not min and (self.thenText:GetText() or "") ~= ""
    self.thenText:SetShown(hasThen)
    if hasThen then
        place(self.thenText, f, PAD, y, PAD)
        L["then"] = y
        y = y - 12 - 6
    end

    -- The blocker: shown whenever it is set, minimised included -- it is the
    -- one line that makes the NOW line above it untrue.
    local hasAlert = (self.alertText:GetText() or "") ~= ""
    self.alertText:SetShown(hasAlert)
    if hasAlert then
        place(self.alertText, f, PAD, y, PAD)
        L.alert = y
        y = y - textHeight(self.alertText, 11) - 6
    end

    -- Route advice, under the status block. Hidden while minimised: it is
    -- advice, not a blocker.
    local hasAdvice = not min and (self.adviceText:GetText() or "") ~= ""
    self.adviceText:SetShown(hasAdvice)
    if hasAdvice then
        place(self.adviceText, f, PAD, y, PAD)
        L.advice = y
        y = y - textHeight(self.adviceText, 11) - 6
    end

    -- Engine details (menu).
    local det = not min and self._showDetails
    local hasSub2 = det and (self.nowSub:GetText() or "") ~= ""
    local hasFoot = det and (self.footText:GetText() or "") ~= ""
    self.footDiv:SetShown(det and (hasSub2 or hasFoot))
    self.nowSub:SetShown(hasSub2)
    self.footText:SetShown(hasFoot)
    if det and (hasSub2 or hasFoot) then
        place(self.footDiv, f, PAD, y, PAD)
        L.details = y
        y = y - 5
        if hasSub2 then
            place(self.nowSub, f, PAD, y, PAD)
            y = y - textHeight(self.nowSub, 11) - 2
        end
        if hasFoot then
            place(self.footText, f, PAD, y, PAD)
            y = y - textHeight(self.footText, 11) - 2
        end
        y = y - 4
    end

    -- Coming up (menu). The rows chain off the header; only their total
    -- height is needed here. A hidden row was collapsed to 1px.
    local list = not min and self._showList
    self.previewHeader:SetShown(list)
    self.previewClear:SetShown(list)
    if list then
        place(self.previewHeader, f, PAD, y, PAD)
        L.list = y
        local total = 0
        for i = 1, #self._preview do
            local row = self._preview[i]
            local h = row.GetHeight and row:GetHeight() or LINE_H
            if row._shownFlag ~= false and type(h) == "number" then total = total + h end
        end
        y = y - textHeight(self.previewHeader, 12) - 6 - total - 6
    end

    -- 7. Progress.
    local hasBar = not min and self._pct ~= nil
    self.barTrack:SetShown(hasBar)
    self.barFill:SetShown(hasBar)
    self.pctText:SetShown(hasBar)
    if hasBar then
        y = y - 2
        place(self.barTrack, f, PAD, y - 4)
        place(self.barFill, f, PAD, y - 4)
        self.pctText:ClearAllPoints()
        self.pctText:SetPoint("TOPRIGHT", f, "TOPRIGHT", -PAD, y)
        L.progress = y
        y = y - 12
    end

    local h = -y + 6
    if h < MIN_FLOOR then h = MIN_FLOOR end
    if h > H then h = H end
    L.height = h
    self._layout = L
    f:SetHeight(h)
end

AA.QuestSequence = QS
