-- aa/systems/rxp_adapter.lua
-- Read the RestedXP guide the USER has loaded, and normalise it into a route
-- this project owns the shape of.
--
-- === WHY THIS EXISTS =====================================================
--
-- Owner, 2026-09-27: "why are we using hints? restedxpguides literally tells
-- you everything you need to know? what quest to pick up, when, where, who,
-- what to kill, what to collect, it tells you everythign? ... we should be
-- using that."
--
-- Correct, and measured on the live client the same evening. RXP.currentGuide
-- is fully PARSED and sitting in memory:
--
--   name       "06-11 Dun Morogh"                          153 steps
--   next       "11-12 Elwynn (Dwarf/Gnome);11-12 Voidwalker Quest;
--               12-14 Loch Modan (Dwarf/Gnome);11-13 Loch Modan (Hunter)"
--   defaultfor "Dwarf/Gnome"        enabledFor "Alliance"
--   subgroup   "Speedrun Guide 1-20"
--
-- `next` IS the zone progression, with race and class variants. `defaultfor`
-- and `enabledFor` ARE the per-race, per-faction selection. Both were asked for
-- directly ("per race, per starting zone, etc") and neither needs inventing.
--
-- The quest engine's own name-hint parsing exists only because none of this was
-- ever wired up: it reads the CLIENT's objective text and guesses which
-- creature is meant. That guess failed in the field the same evening -- "0/7
-- Mangy Nightsaber slain" reduced to "Nightsaber" and sent the bot to kill
-- YOUNG Nightsabers for no credit. The guide has no such problem: it names the
-- creature outright.
--
-- === THE DIRECTIVE VOCABULARY, COUNTED FROM THE LIVE GUIDE ===============
--
--   goto x328   target x85   waypoint x50   mob x43    accept x39  turnin x35
--   collect x31 complete x24 itemcount x23  skill x17  subzoneskip x12  xp x10
--   zoneskip x9 vendor x8    isQuestAvailable x8  subzone x7  isOnQuest x7
--   usespell x6 trainer x4   deathskip x4   cast x3    train x2   fp x1  hs x1
--   home x2     money x3     line x2        link x2    zone x2    use x1
--   abandon x1  fly x1       timer x1       disablecheckbox x3
--   isQuestComplete x2       isQuestTurnedIn x3
--
-- And the per-directive fields, also measured rather than assumed:
--
--   accept    questId, title, flags
--   turnin    questId, title, reward, flags
--   complete  questId, obj, title
--   collect   id, ids, itemName, qty, numRequired, questId, count
--   goto      wx, wy, x, y, zone, radius, instance, fixedMapID
--   waypoint  wx, wy, x, y, zone, radius, instance
--   mob       unitlist / mobs      (e.g. { "Crag Boar" })
--   target    unitlist / targets   (e.g. { "Senir Whitebeard" })
--   train     id, rank, title      trainer  (text only)
--   fp        fpId, confirm        vendor   id
--   xp        xp, level            skill    skill, level
--
-- `goto` CARRIES WORLD COORDINATES ALREADY (wx, wy), so the two map id spaces
-- that broke navigation earlier today do not enter into it at all.
--
-- === WHAT THIS FILE WILL NOT DO ==========================================
--
-- It READS. It never writes to any RXP table, never calls an RXP function that
-- changes state, and never advances RXP's own step cursor. The user's guide
-- addon must behave exactly the same whether we are running or not -- both
-- because breaking someone's UI is unacceptable, and because a bot that mutates
-- the thing it is reading cannot be reasoned about.
--
-- It also redistributes nothing: this reads the tables the user's own installed
-- addon put in memory on their own machine. No guide content is copied into
-- this project. The one captured file, tools/fixtures/rxp_guide_dunmorogh.lua,
-- is a TEST fixture and is not shipped -- pack_engine.py takes aa/ only.
--
-- === EVERY READ IS DEFENSIVE =============================================
--
-- This is third-party data from an addon that updates on its own schedule. A
-- field that exists today can be renamed tomorrow, and the failure has to be
-- "the route is unavailable, questing falls back to the log" -- never a throw
-- inside a tick. So: pcall around every read of an RXP table, type-check every
-- value, and answer nil rather than a half-built step.
local Host, AA = ...

local RXP = { name = "RXPAdapter" }

local LOG = "RXP"

-- === TEXT ================================================================

-- Guide text is UI text: colour escapes, inline textures and hyperlinks.
-- "|cFFFF5722Crag Boars|r" has to read as "Crag Boars" before it goes on a
-- panel, and the order matters -- strip the texture and link wrappers before
-- the colour codes, or the leftovers of one confuse the pattern of the next.
function RXP.CleanText(s)
    if type(s) ~= "string" then return nil end
    local out = s
    out = out:gsub("|T.-|t", "")          -- inline textures
    out = out:gsub("|H.-|h(.-)|h", "%1")  -- hyperlinks, keep the label
    out = out:gsub("|c%x%x%x%x%x%x%x%x", "")
    out = out:gsub("|r", "")
    out = out:gsub("|n", " ")
    out = out:gsub("%s+", " ")
    out = out:gsub("^%s+", ""):gsub("%s+$", "")
    if out == "" then return nil end
    return out
end

-- The plain names a step's rendered text wraps in one of RXP's colours, in
-- text order and without repeats; nil when there are none. `hexes` are RXP's
-- resolved colours ("FF00BCD4", Themes.lua:115); the unresolved token form
-- (|cRXP_LOOT_..|r) is accepted too, for a build that has not resolved it.
local RXP_COLOUR_TOKEN = { FF00BCD4 = "RXP_LOOT_", FFDB2EEF = "RXP_PICK_", FFFF5722 = "RXP_ENEMY_",
                           FF00FF25 = "RXP_FRIENDLY_" }
function RXP.ColouredNames(s, hexes)
    if type(s) ~= "string" or type(hexes) ~= "table" then return nil end
    local out, seen = {}, {}
    local function add(n)
        n = RXP.CleanText(n)
        if n and not seen[n:lower()] then seen[n:lower()] = true; out[#out + 1] = n end
    end
    for body in s:gmatch("|c(.-)|r") do
        for i = 1, #hexes do
            local h = hexes[i]
            local up = body:sub(1, 8):upper()
            if up == h then add(body:sub(9)) end
            local tok = RXP_COLOUR_TOKEN[h]
            if tok and body:sub(1, #tok) == tok then add(body:sub(#tok + 1)) end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- === THE CREATURES A STEP'S TEXT NAMES (2026-10-19, bug 10) ============
--
-- Owner, Canvas Scraps (791): "Kolkar drudges and kolkar outrunners ... it
-- doesn't target those and attack them cause RXP doesn't have activate
-- targets for them". Forever Durotar:1323-1328 has no `.mob` -- only the
-- prose ">>Kill |cRXP_ENEMY_Kolkar Drudges|r and |cRXP_ENEMY_Kolkar
-- Outrunners|r". The guide writes them PLURAL and the unit is singular
-- ("Kolkar Drudge"), so each name is listed singular first, then as written.
local function singular(n)
    if #n > 4 and n:sub(-3) == "ies" then return n:sub(1, -4) .. "y" end
    if #n > 3 and n:sub(-1) == "s" and n:sub(-2) ~= "ss" then return n:sub(1, -2) end
    return n
end
function RXP.EnemyNames(s)
    local names = RXP.ColouredNames(s, { "FFFF5722" })
    if not names then return nil end
    local out, seen = {}, {}
    for i = 1, #names do
        for _, n in ipairs({ singular(names[i]), names[i] }) do
            if not seen[n:lower()] then seen[n:lower()] = true; out[#out + 1] = n end
        end
    end
    return out
end

-- === SAFE READS ==========================================================

local function num(v)
    if type(v) == "number" then return v end
    return tonumber(v)
end

local function str(v)
    if type(v) ~= "string" or v == "" then return nil end
    return v
end

-- A list of numbers out of one of RXP's id arrays. `isOnQuest`, `isNotOnQuest`,
-- `isQuestTurnedIn` and `isQuestAvailable` all take SEVERAL quest ids and store
-- them in `questIds` (functions.lua:4350, :4409) -- there is no singular
-- `questId` on those elements at all, which is why the gate rung below reads
-- both. Keyed rather than arrayed tables are taken by value, same as nameList.
local function idList(v)
    if type(v) ~= "table" then return nil end
    local out = {}
    for i = 1, #v do
        local n = num(v[i])
        if n then out[#out + 1] = n end
    end
    if #out == 0 then
        for _, x in pairs(v) do
            local n = num(x)
            if n then out[#out + 1] = n end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- RXP rounds the stat it READS to one decimal before comparing it against the
-- guide's threshold -- addon.Round, functions.lua:506, called at :7347. The
-- threshold itself is NOT rounded, and the difference is decidable: against
-- `.itemStat 16,ITEM_MOD_DAMAGE_PER_SECOND_SHORT,<10.89` a measured 10.87 dps
-- rounds to 10.9 and FAILS the test, where the raw value would pass it. Copying
-- the rounding is the only way our answer and RXP's agree on that step.
local function round1(n)
    local i = math.floor(n)
    return i + math.floor((n - i) * 10 + 0.5) / 10
end

-- A list of strings out of whichever of RXP's parallel fields is populated.
-- `unitlist` is present on both mob and target, and `mobs`/`targets` are the
-- tag-specific twins -- measured carrying identical contents, so the first
-- non-empty one wins rather than merging them and producing duplicates.
local function nameList(el)
    for _, key in ipairs({ "unitlist", "targets", "mobs" }) do
        local L = el[key]
        if type(L) == "table" then
            local out = {}
            for i = 1, #L do
                local n = str(L[i])
                if n then out[#out + 1] = n end
            end
            if #out == 0 then
                -- Some are keyed rather than arrayed; take the values.
                for _, v in pairs(L) do
                    local n = str(v)
                    if n then out[#out + 1] = n end
                end
            end
            if #out > 0 then return out end
        end
    end
    return nil
end

-- === ONE ELEMENT -> ONE NORMALISED DIRECTIVE =============================
--
-- A TABLE OF HANDLERS, not a chain of ifs, for the same reason selling.lua uses
-- one clause per rule: a new RXP directive is one more entry here, and an
-- UNKNOWN one lands in the `unknown` bucket rather than being silently dropped.
-- Silently dropping is how a route quietly skips the step that mattered.
local H = {}

H.accept = function(el)
    local qid = num(el.questId)
    if not qid then return nil end
    -- `text` is RXP's own line ("Accept Chakuyak"): the title when `title` is
    -- empty, which it is on every Forever element measured (AA.QuestBook).
    return { kind = "accept", questId = qid, title = str(el.title), text = str(el.text) }
end

H.turnin = function(el)
    local qid = num(el.questId)
    if not qid then return nil end
    return { kind = "turnin", questId = qid, title = str(el.title),
             reward = num(el.reward), text = str(el.text) }
end

H.complete = function(el)
    local qid = num(el.questId)
    if not qid then return nil end
    -- `obj` is WHICH objective of that quest this step completes -- the piece
    -- the engine has never had. It picks an objective by its own ranking today;
    -- with this it can be told.
    return { kind = "complete", questId = qid, objective = num(el.obj),
             title = str(el.title) }
end

H.collect = function(el)
    local id = num(el.id)
    local qty = num(el.qty) or num(el.numRequired)
    if not (id or str(el.itemName)) then return nil end
    return { kind = "collect", itemId = id, itemName = str(el.itemName),
             qty = qty, questId = num(el.questId) }
end

-- === RXP'S wx IS OUR Y, AND ITS wy IS OUR X =============================
--
-- Measured live 2026-09-28, standing next to Dirania Silvershine, against the
-- step the guide was actually pointing at:
--
--   ObjectPosition("player")   x = 10405   y =   713
--   step 4 .goto               wx =  713.81   wy = 10407.2
--
-- Their wx tracks OUR y, and their wy tracks OUR x. Three more gotos in the same
-- guide agree (826/10328, 657/10385, 763/10389 against a map whose x runs in the
-- ten thousands), so it is the convention and not one odd row.
--
-- WE WERE SENDING THEM STRAIGHT THROUGH, so navigation was asked to path to
-- x = 713 -- nowhere near this map -- and AANav answered `invalid_pos` on every
-- route. The Quest Sequence window showed it as "travel to 714, 10407" while the
-- character stood at 10405, 713, which is the same two numbers the wrong way
-- round and was the giveaway.
--
-- SWAPPED HERE, at the parse, so nothing downstream has to know: the action, the
-- engine's navTo and the panel all speak this project's x/y from now on.
local function waypoint(el, kind)
    local wx, wy = num(el.wy), num(el.wx)
    if not (wx and wy) then return nil end
    return { kind = kind, wx = wx, wy = wy,
             -- x/y are the MAP fractions RXP also keeps; carried for the panel,
             -- never for navigation, which wants world coordinates.
             mapX = num(el.x), mapY = num(el.y),
             zone = num(el.zone) or num(el.fixedMapID),
             radius = num(el.radius), instance = num(el.instance) }
end

-- BRACKETED, not H.goto: `goto` is a reserved word from Lua 5.2 onward. This
-- client is 5.1 so the dotted form parses, but any 5.2+ linter or a future
-- interpreter would reject the file outright -- and a file the client silently
-- drops is this project's worst failure mode.
H["goto"] = function(el) return waypoint(el, "goto") end
H.waypoint = function(el) return waypoint(el, "waypoint") end

-- `.zone Tirisfal Glades >>Take the Zeppelin to Tirisfal Glades`. RXPGuides
-- functions.lua:4627: element.map is the C_Map ui map id, element.text the
-- line; RXP completes it when C_Map.GetBestMapForUnit("player") == map. Read
-- from 2026-10-14 -- until then the line was dropped, so step 35 of 10-12
-- Durotar was "walk to the tower's foot" and nothing else.
H.zone = function(el)
    local map = num(el.map)
    if not map then return nil end
    return { kind = "zone", map = map, text = str(el.text) }
end

local function units(el, kind)
    local names = nameList(el)
    if not names then return nil end
    return { kind = kind, names = names }
end

-- mob = "kill these", target = "target this" (an NPC to talk to, or the mob a
-- step wants selected). Kept SEPARATE rather than merged: the engine must not
-- open on a quest giver because a step asked it to target one.
H.mob = function(el) return units(el, "mob") end
H.target = function(el) return units(el, "target") end

-- === .train HAS FLAGS, AND THEY CHANGE WHAT IT MEANS ====================
--
-- RXPGuides functions.lua:3927. `.train id,flags`: bit 0x1 sets
-- element.textOnly, bit 0x2 sets element.reverse, and the element's test is
-- `IsPlayerSpell(id) ~= reverse`. On a textOnly element that test marks the
-- whole STEP complete -- it is a gate, "this step is only for characters who do
-- / do not have this spell" -- and only without textOnly is it an instruction
-- to go and learn something.
--
-- Both flags were dropped here, so every one read as "go and train". Measured
-- live 2026-10-01, step 29 of 06-11 Elwynn Forest ("Kill Kobold Tunnelers ...
-- Loot them for their [Rough Stones]"), flags=3 on a character who already has
-- Blacksmithing: the engine asked for a trainer ten times a second and logged
-- "trainer: none found nearby" 109 times. See the gate and service rungs.
-- === A PET ABILITY IS NOT A TRAINER ERRAND (RXP-15, 2026-10-22) ==========
-- `.train 2982 >>Cast [Tame Beast] on a |cRXP_ENEMY_Ashenvale Bear|r. Attack mobs
-- with it to learn [Claw (Rank 3)]` (GuideVault_001.lua:3043). RXP completes it
-- on addon.IsPlayerSpell, which includes the PET book (IsSpellKnown(id, true),
-- RXPGuides.lua:315-318) -- no trainer sells it. Read as `petlearn`, never
-- `train`; `beast` is the ENEMY-coloured name in the line's own text.
-- The names one colour marks, NESTED colours included: "|cRXP_WARN_on a
-- |cRXP_ENEMY_Ashenvale Bear|r. Attack..." -- ColouredNames reads the outer
-- WARN run and never sees the bear. Each `|c<colour>` run here ends at the
-- next `|r` or `|c`. Resolved hex or the token form; plain, in order.
local function nestedNames(s, hex, token)
    if type(s) ~= "string" then return nil end
    local out, pos = {}, 1
    while true do
        local a = s:find("|c", pos, true)
        if not a then break end
        local body = s:sub(a + 2)
        local rest
        if body:sub(1, 8):upper() == hex then rest = body:sub(9)
        elseif body:sub(1, #token) == token then rest = body:sub(#token + 1) end
        if rest then
            local stop = rest:find("|[rc]")
            local nm = RXP.CleanText(stop and rest:sub(1, stop - 1) or rest)
            if nm then out[#out + 1] = nm end
        end
        pos = a + 2
    end
    if #out == 0 then return nil end
    return out
end
RXP.NestedNames = nestedNames

-- Every name the step's raw lines mark in any of `colours` ({ {hex, token}, .. }),
-- nested runs included, in order, without repeats; nil when none.
function RXP.LineNames(step, colours)
    if type(step) ~= "table" or type(step.lines) ~= "table" then return nil end
    local out, seen = {}, {}
    for _, L in ipairs(step.lines) do
        local t = type(L) == "table" and L.text
        if type(t) == "string" then
            for _, c in ipairs(colours) do
                for _, n in ipairs(nestedNames(t, c[1], c[2]) or {}) do
                    if not seen[n:lower()] then seen[n:lower()] = true; out[#out + 1] = n end
                end
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

local function isPetLearn(text)
    if type(text) ~= "string" then return false end
    local t = RXP.CleanText(text) or ""
    return t:find("Attack mobs with it to learn", 1, true) ~= nil
        or t:find("[Tame Beast]", 1, true) ~= nil
end
-- The pet-learn reading is a Classic hunter rule (RXP-15). A flavour that
-- reads DEFINITELY retail keeps the plain `.train`; an unread flavour keeps
-- the reading (the safe side: a petlearn is never a trainer purchase).
function RXP._retailFlavour()
    local f
    pcall(function()
        local F = AA and AA.Flavour
        if F and F.Get then f = F:Get() end
    end)
    return f == "retail"
end
H.train = function(el)
    if not el.textOnly and isPetLearn(el.text) and not RXP._retailFlavour() then
        local beasts = nestedNames(el.text, "FFFF5722", "RXP_ENEMY_")
        local beast = beasts and singular(beasts[1]) or nil
        return { kind = "petlearn", spellId = num(el.id), beast = beast,
                 text = RXP.CleanText(el.text) }
    end
    return { kind = "train", spellId = num(el.id), rank = num(el.rank),
             title = str(el.title),
             -- The guide's own words ("Train your class spells", "Train
             -- [Blacksmithing]"): AA.Trainer reads them to tell a step that
             -- means the whole list from one that means a single row.
             text = RXP.CleanText(el.text),
             textOnly = el.textOnly and true or false,
             reverse = el.reverse and true or false }
end
H.trainer = function(el)
    return { kind = "trainer", text = RXP.CleanText(el.text) }
end

H.fp = function(el)
    return { kind = "flightpoint", fpId = num(el.fpId) }
end
H.fly = function(el)
    return { kind = "fly", location = str(el.location) }
end

H.vendor = function(el)
    return { kind = "vendor", npcId = num(el.id) }
end

-- `.hs >> Hearth to the Valley of Trials`   functions.lua:2548. The ONLY way
-- the Forever guides write "use the hearthstone" (72 steps; no .usespell 8690,
-- no .cast 8690). The element is just { tag, text }; the text is kept for the
-- log. What rides beside it on a step -- `.cooldown item,6948`, `.bindlocation
-- <area>,1`, `.zoneskip` -- are gates, read at rung 1.
H.hs = function(el)
    return { kind = "hearth", text = RXP.CleanText(el.text) }
end
H.home = function() return { kind = "sethome" } end

H.deathskip = function() return { kind = "deathskip" } end

-- === GATES ===============================================================
--
-- These do not tell the bot to DO anything; they say whether the step applies.
-- Normalised into one `gate` kind with the raw fields kept, because the engine
-- will need to evaluate them and the set is still being learned -- flattening
-- them into booleans here would throw away exactly what a later reader needs.
local GATE = {
    xp = true, skill = true, itemcount = true, money = true,
    isOnQuest = true, isQuestAvailable = true, isQuestComplete = true,
    isQuestTurnedIn = true, zoneskip = true, subzoneskip = true,
    -- `.timer` WAS HERE UNTIL 2026-10-22 (RXP-22). It is not a condition: RXP's
    -- timer is textOnly and only copies a countdown onto its parent element
    -- (functions.lua:6654-6672) -- it never holds or skips a step. A NOTE now.
    -- ADDED 2026-09-28, after counting the directives across all 13 Forever
    -- guides rather than just the one captured fixture.
    --
    -- maxlevel, 45 uses, was landing in the `unknown` bucket -- which means the
    -- bot was DOING every step the guide told it to skip once it had out-
    -- levelled them. That is the exact failure this file exists to prevent,
    -- pointing the other way: not a step silently dropped, but a step silently
    -- performed. Revert this entry and the bot grinds low-level quests it has
    -- already outgrown, 45 times a guide.
    maxlevel = true,
    -- The inverses. RXP builds each by calling its twin with reverse set --
    -- isQuestNotComplete is isQuestComplete(..., true) at functions.lua:4331,
    -- isNotOnQuest is isOnQuest(...) with element.reverse = true at :4381 --
    -- so they carry IDENTICAL fields and only the direction differs. That is
    -- precisely why they are easy to wire up backwards, and why StepAction
    -- spells each direction out rather than sharing a branch.
    isNotOnQuest = true, isQuestNotComplete = true,
}
for tag in pairs(GATE) do
    H[tag] = function(el)
        return { kind = "gate", gate = tag,
                 questId = num(el.questId), questIds = idList(el.questIds),
                 level = num(el.level),
                 -- maxlevel parses a fractional tail (`.maxlevel 9.5` -> xp .5)
                 -- but never reads it back: functions.lua:5917 compares levels
                 -- only. Carried so a future reader can see it was measured,
                 -- not so anything acts on it.
                 xp = num(el.xp), skill = str(el.skill), total = num(el.total),
                 operator = str(el.operator), money = num(el.money),
                 map = num(el.map),
                 -- `ref` is the LABEL `.maxlevel 14,endOfTheGuide` jumps to
                 -- (functions.lua:5882, used at :5928 via guide.labels[ref]).
                 -- Kept on the directive because the fixed action contract for
                 -- a gate is { action = "skip", why } and has nowhere to put it
                 -- -- see the report; skipping one step is not the same as
                 -- jumping to the end of the guide.
                 ref = str(el.ref),
                 reverse = el.reverse and true or false }
    end
end

-- === THE CONDITION GATES CARRY RXP'S OWN FIELDS ==========================
--
-- The generic handler above reads the fields the QUEST gates use. Six of the
-- tags it serves keep their rule somewhere else entirely, so they were parsed
-- into a gate nothing could evaluate -- 1,283 uses across the Alliance Forever
-- guides (itemcount 406, xp 233, skill 180, zoneskip 151, money 129,
-- subzoneskip 97, bronzetube 8). The field names below were MEASURED on the
-- live client on 2026-10-07 by walking RXP.guides (33 guides, 2022 steps):
--
--   itemcount    ids={5352} operator=0|-1 total=1          functions.lua:6146-6166
--   money        greaterThan=false money=10 useNetWorth=false         :3794-3811
--   skill        level=10 skill="cooking" skipstep=1 [reverseLogic]   :3432-3440
--   zoneskip     map={1455} [reverse]                                 :4703-4720
--   subzoneskip  flags=0|1 map="Thelsamar" [reverse]                  :4591-4603
--   xp           level=14 skipstep=1 [reverseLogic] xp=0              :3301-3335
--
-- THREE OF THOSE THE GENERIC HANDLER GOT WRONG RATHER THAN MERELY MISSED:
-- itemcount's `operator` is a NUMBER (-1/0/1) and went through str(), zoneskip's
-- `map` is a LIST and subzoneskip's is an area NAME, and both went through
-- num(). All three came out nil.
--
-- Each starts from the generic table so every field an older reader relied on
-- is still there; nothing is renamed, only added.
local genericGate = {}
for _, tag in ipairs({ "itemcount", "money", "skill", "zoneskip", "subzoneskip", "xp" }) do
    genericGate[tag] = H[tag]
end

H.itemcount = function(el)
    local d = genericGate.itemcount(el)
    -- The older capture serialised the ids as strings ({"2886"}); idList
    -- takes both.
    d.ids = idList(el.ids)
    local op = num(el.operator) or 0
    d.op = (op < 0 and -1) or (op > 0 and 1) or 0
    d.eq = el.eq and true or false
    -- `GetItemCount(id, element.enableBank)` -- any truthy flag includes the bank.
    d.bank = el.enableBank and true or false
    return d
end

H.money = function(el)
    local d = genericGate.money(el)
    -- Left nil when RXP did not say: a direction we did not read is not "less
    -- than", and the rung refuses to decide without it.
    if el.greaterThan == true then d.greaterThan = true
    elseif el.greaterThan == false then d.greaterThan = false end
    d.netWorth = el.useNetWorth and true or false
    return d
end

H.skill = function(el)
    local d = genericGate.skill(el)
    d.skipstep = num(el.skipstep)
    d.reverseLogic = el.reverseLogic and true or false
    d.useMax = el.useMaxValue and true or false
    return d
end

H.zoneskip = function(el)
    local d = genericGate.zoneskip(el)
    d.maps = idList(el.map) or (num(el.map) and { num(el.map) }) or nil
    return d
end

H.subzoneskip = function(el)
    local d = genericGate.subzoneskip(el)
    d.area = str(el.map)
    d.flags = num(el.flags) or 0
    -- RXP sets element.reverse from bit 0 at parse (:4598); read the bit too
    -- so a capture that dropped the boolean cannot be read backwards.
    d.reverse = (el.reverse and true or false) or (d.flags % 2 == 1)
    return d
end

-- `.xp 17` is "grind until"; `.xp <22,1` is "skip this step below 22". The
-- second argument is the whole difference, and it was not carried -- so 87 of
-- the 233 uses read as grind targets. See xpGate and the grind rungs.
H.xp = function(el)
    local d = genericGate.xp(el)
    d.skipstep = num(el.skipstep)
    d.reverseLogic = el.reverseLogic and true or false
    return d
end

-- `.bronzetube`   functions.lua:5523. No arguments worth the name: the rule is
-- hard-wired to item 4371 and quest 174. `rev` flips it.
H.bronzetube = function(el)
    return { kind = "gate", gate = "bronzetube", rev = el.rev and true or false }
end

-- === GEAR ================================================================
--
-- 1,182 uses between them across the 13 Forever guides (itemStat 1,128,
-- equip 54) -- the single biggest block of directives the adapter did not read.

-- `.equip 16,5579 >> Equip the [Militia Warhammer]`   functions.lua:7825.
-- Parsed as (text, slot, id); the id is OPTIONAL -- `.equip 18` means "anything
-- in slot 18", and RXP tests exactly that: `currentItem and (not element.id or
-- element.id == currentItem)` at :7849. A NEGATIVE slot sets reverse, meaning
-- the step completes when the slot is EMPTY; no Forever guide uses that today,
-- but it is carried so a future one cannot be read backwards.
H.equip = function(el)
    local slot = num(el.slot)
    if not slot then return nil end
    return { kind = "equip", slot = slot, itemId = num(el.id),
             reverse = el.reverse and true or false }
end

-- `.itemStat 16,ITEM_MOD_DAMAGE_PER_SECOND_SHORT,<2.05`   functions.lua:7304.
-- Parsed as (text, slot, stat, value); RXP splits the value with `([<>]?)(.+)`
-- and keeps the remainder as a STRING, so both halves are recovered here.
--
-- THE STAT TOKEN STAYS OPAQUE. It is a global string name, and two of the three
-- tokens in use are not GetItemStats keys at all -- RXP special-cases QUALITY
-- and LEVEL at :7333-:7339. Resolving it needs the client, which this file does
-- not touch; the engine's AA.Equipping owns that.
--
-- The empty operator is RXP's equality case (:7353), normalised to "==" here.
-- An empty string as an operator is a trap for whoever reads it next.
H.itemStat = function(el)
    local slot, stat = num(el.slot), str(el.stat)
    if not (slot and stat) then return nil end
    local raw = el.operator
    local op = "=="
    if raw == "<" then op = "<" elseif raw == ">" then op = ">" end
    local value = num(el.total)
    local valueText = str(el.total)
    if not (value or valueText) then return nil end
    return { kind = "gate", gate = "itemStat", slot = slot, stat = stat,
             op = op, value = value, valueText = valueText }
end

-- `.bindlocation 1537`   functions.lua:2670.
--
-- THE ARGUMENT IS AN AREA ID, NOT AN NPC ID. RXP resolves it with
-- C_Map.GetAreaInfo and compares the NAME against GetBindLocation() (:2677,
-- :2686) -- and it keeps only the resolved name, throwing the number away. So
-- on a live client `el.location` is a string like "Ironforge" and there is no
-- numeric id on the element at all. Both shapes are read here: the number when
-- something upstream kept one, the name when RXP has already resolved it.
--
-- The second argument is a FLAG FIELD, not a second id. Bit 0 reverses the
-- test (:2686): `.bindlocation 1638,1` completes the step when you are NOT
-- bound there, which makes it a gate rather than an instruction.
H.bindlocation = function(el)
    local areaId, areaName
    local loc = el.location
    if type(loc) == "number" then
        areaId = loc
    elseif type(loc) == "string" and loc ~= "" then
        areaName = loc
        areaId = tonumber(loc)
    end
    if not (areaId or areaName) then return nil end
    local flags = num(el.flags) or 0
    return { kind = "bindlocation", areaId = areaId, areaName = areaName,
             reverse = flags % 2 == 1 }
end

-- === PARSED, BUT NOT YET ACTED ON ========================================
--
-- Each of these has semantics that ARE clear from RXP's own source, and each is
-- recorded so it stops showing up as an unhandled directive. None of them gets
-- a StepAction rung, because answering them needs a client read the injected
-- world does not offer yet -- and inventing the read is how a gate ends up
-- pointing the wrong way. Named here so the next reader sees a deliberate gap
-- rather than an oversight.

-- `.cooldown item,6948,<0,1`   functions.lua:6246.
-- (text, cooldownType, id, remaining, updateOnce). RXP stores the operator as
-- -1 for "<" and 1 otherwise (:6258), clamps the threshold to a 2 second floor
-- (:6264), and skips the step when the remaining cooldown is on the wrong side
-- of it (:6322).
H.cooldown = function(el)
    local id = num(el.id)
    local ct = str(el.cooldownType)
    if not (id and ct) then return nil end
    return { kind = "gate", gate = "cooldown", id = id, cooldownType = ct,
             operator = (num(el.operator) == -1) and "<" or ">",
             seconds = num(el.remaining),
             updateOnce = el.updateOnce and true or false }
end

-- `.aura 16618` / `.aura -9991`   functions.lua:7737.
-- A NEGATIVE spell id means reverse (:7764) -- "do this step while you do NOT
-- have the aura". The duration field carries either seconds or a stack count
-- depending on a "+"/"-" suffix (:7751).
H.aura = function(el)
    local id = num(el.id)
    if not id then return nil end
    return { kind = "aura", spellId = id, unit = str(el.unit) or "player",
             duration = num(el.duration), stacks = num(el.stacks),
             reverse = el.reverse and true or false }
end

-- `.destroy 6948 >> Delete the [Hearthstone]`   functions.lua:3217.
-- Complete when GetItemCount(id) reaches 0 (:3267).
H.destroy = function(el)
    local id = num(el.id)
    if not id then return nil end
    return { kind = "destroy", itemId = id, itemName = str(el.itemName) }
end

-- `.unitscan Lady Vespia`   functions.lua:4934. A rare-spawn WATCH LIST, and
-- textOnly on RXP's side, so it never completes or skips a step -- it only
-- shouts when one of the names appears. Recorded as names for the same reason
-- mob and target are.
H.unitscan = function(el) return units(el, "unitscan") end

-- Presentation only. Recorded so a step made ENTIRELY of these is recognisable
-- as "nothing to do here" rather than looking like a step we failed to parse.
-- NOT `zone`: it was here until 2026-10-14, which REPLACED H.zone above and
-- threw the map away, so a zeppelin step could never be recognised.
-- RXP-22 (2026-10-22): `.timer` (a countdown copied onto its parent, textOnly,
-- functions.lua:6654-6672), `.xpto60` (RXP calls addon.functions.next itself
-- once the XP is there, DB/forever/db.lua:311 -> DB/classic/db.lua; the steps
-- carry `#completewith end`) and `.engrave` (returns nothing unless season 2,
-- functions.lua:7932) are presentation as far as the bot is concerned.
local NOTE = { line = true, link = true, disablecheckbox = true,
               subzone = true, timer = true, xpto60 = true, engrave = true }
for tag in pairs(NOTE) do
    H[tag] = function(el)
        return { kind = "note", note = tag, text = RXP.CleanText(el.text) }
    end
end

-- `.cast` CARRIES THE SPELL IDS AND WE WERE THROWING THEM AWAY. Measured in the
-- captured guide (tools/fixtures/rxp_guide_dunmorogh.lua:1348):
--
--   { tag="cast", ids={"818"}, unit="player",
--     text="Create a [Basic Campfire] (under the General Tab of your Spellbook)" }
--
-- Only `text` was kept, so the one machine-readable thing on the element -- the
-- spell id -- was discarded and any future arm would have had to parse the
-- prose to get it back. Ids are STRINGS on the element; normalised to numbers
-- here so a consumer never has to wonder.
--
-- THE ARM (RXP-13, 2026-10-22). The redesign spec once declined to auto-fire
-- `.cast` on the grounds that RXP "defines no completion predicate" -- it does:
-- the element completes on UNIT_SPELLCAST_SUCCEEDED of a listed id for
-- element.unit (functions.lua:4866-4880). So rung 8b casts an ALLOW-LISTED
-- spell (CAST_ALLOW) while RXP is still waiting on it. `textOnly` is carried:
-- a cast with no text is one RXP does not wait on (:4855-4858).
H.cast = function(el)
    local ids
    if type(el.ids) == "table" then
        for i = 1, #el.ids do
            local n = num(el.ids[i])
            if n then ids = ids or {}; ids[#ids + 1] = n end
        end
    end
    return { kind = "cast", text = RXP.CleanText(el.text),
             ids = ids, unit = str(el.unit), textOnly = el.textOnly and true or false }
end
-- === `.use 5251` NAMES ITS ITEM, AND WE WERE THROWING IT AWAY ============
--
-- The comment that used to sit here said "the directive carries NOTHING". That
-- was true of the captured fixture -- `{tag="use", textOnly=true}` -- because
-- the capture's serialiser dropped the table. On the live client the element
-- is `{ tag="use", activeItems={[5251]=""}, textOnly=true }` (measured
-- 2026-10-07, 95 of 95 `use` elements): the item ids are the KEYS, the value is
-- an optional argument string. functions.lua:5995-6014. `.usespell` is the
-- same function and the keys are SPELL ids.
--
-- Sorted, because pairs() order is not an order and a step that names two
-- items must not answer a different "first" one from tick to tick.
local function keyIds(t)
    if type(t) ~= "table" then return nil end
    local out = {}
    for k in pairs(t) do
        local n = num(k)
        if n then out[#out + 1] = n end
    end
    if #out == 0 then return nil end
    table.sort(out)
    return out
end
H.usespell = function(el)
    local ids = keyIds(el.activeItems)
    return { kind = "usespell", spellIds = ids, spellId = ids and ids[1] or nil }
end
H.use = function(el)
    local ids = keyIds(el.activeItems)
    return { kind = "use", itemIds = ids, itemId = ids and ids[1] or nil }
end

-- `.macro Name,icon >> /use spell:1259686`   functions.lua:6046-6086. A textOnly
-- BUTTON: RXP never waits on it (RXP-22). What matters is the spell inside, for
-- rung 8b (RXP-13): `/use spell:N` / `/cast spell:N` bodies keep their ids.
H.macro = function(el)
    local body = type(el.body) == "string" and el.body or nil
    local ids
    if body then
        for id in body:gmatch("spell:(%d+)") do
            ids = ids or {}
            ids[#ids + 1] = tonumber(id)
        end
    end
    if ids then return { kind = "macro", spellIds = ids, name = str(el.name) } end
    return { kind = "note", note = "macro", text = RXP.CleanText(el.text) }
end

-- === GOSSIP: RXP PRESSES THE OPTION ITSELF ==============================
--
-- Three directives, all of which mean "an NPC conversation is part of this
-- step", and none of which was parsed -- they sat in `unknown`.
--
--   .skipgossip [npc,opt,...]   functions.lua:5659. On GOSSIP_SHOW with the
--                               step active RXP calls GossipSelectOption.
--   .skipgossipid id,...        :5794. RXP calls C_GossipInfo.SelectOption(id).
--   .gossipoption id            :5867. The same press -- and when the line has
--                               text the element is one RXP WAITS on.
--
-- So the bot does not have to choose an option. It has to OPEN THE WINDOW, at
-- the NPC the step names, and RXP (with enableGossipAutomation, its default)
-- does the rest. See the `interact` field StepAction attaches.
local function numList(v)
    if type(v) ~= "table" then return nil end
    local out = {}
    for i = 1, #v do
        local n = num(v[i])
        if n then out[#out + 1] = n end
    end
    if #out == 0 then return nil end
    return out
end
H.skipgossip = function(el)
    return { kind = "gossip", gossip = "skipgossip", args = numList(el.args) }
end
H.skipgossipid = function(el)
    return { kind = "gossip", gossip = "skipgossipid", ids = numList(el.args) }
end
H.gossipoption = function(el)
    local id = num(el.gossipId)
    return { kind = "gossip", gossip = "gossipoption", ids = id and { id } or nil,
             -- textOnly is set when the line has NO text (:5887); otherwise
             -- RXP holds the step until the option has been seen.
             blocking = not el.textOnly }
end
-- `.gossip <npc>,<pages>,<flags>`   functions.lua:5744-5800 (RXP-22). NOT a press:
-- RXP counts the gossip pages seen at that npc and completes the element once
-- `length` of them were shown -- so it is a conversation RXP WAITS on.
H.gossip = function(el)
    return { kind = "gossip", gossip = "gossip", npcId = num(el.npc),
             length = num(el.length) or 0, blocking = true }
end
-- `.emote BOW,<npcId>`   functions.lua:6229-6255 (RXP-22). textOnly; RXP itself
-- calls DoEmote when the step is active and the TARGET's npc id is the
-- element's (or no id was given). The bot's part is to target that npc --
-- interactFor carries it.
H.emote = function(el)
    return { kind = "emote", emote = str(el.emote), npcId = num(el.id),
             text = RXP.CleanText(el.text) }
end

-- === THE BANK: RXP MOVES THE ITEMS ITSELF ===============================
--
-- `.bankdeposit 5996,1468 >> Deposit the following items`   functions.lua:5426.
-- With the step active and the bank frame open RXP calls DepositItems; the
-- element completes when none of the items is left in the bags (:5440).
-- `.bankwithdraw` (:5450) is the mirror. Items are ids, or names where the
-- guide wrote a name (`tonumber(item) or item`, :5431).
local function bankItems(v)
    if type(v) ~= "table" then return nil end
    local out = {}
    for i = 1, #v do
        local x = num(v[i]) or str(v[i])
        if x then out[#out + 1] = x end
    end
    if #out == 0 then return nil end
    return out
end
H.bankdeposit = function(el)
    return { kind = "bank", bank = "deposit", items = bankItems(el.items) }
end
H.bankwithdraw = function(el)
    return { kind = "bank", bank = "withdraw", items = bankItems(el.items) }
end

-- `.group` / `.solo`   functions.lua:7638, :7665. They mark the STEP, and RXP
-- drops a marked step before it ever reaches currentGuide.steps unless the
-- operator turned group quests on (RXPGuides.lua:2503, GuideWindow.lua:1648).
-- So an element only reaches us for someone who opted in, and there it is a
-- line of advice.
for _, tag in ipairs({ "group", "solo" }) do
    H[tag] = function(el)
        return { kind = "note", note = tag, text = RXP.CleanText(el.text) }
    end
end
-- `.abandon 1505,1498`   functions.lua:4065-4133 (RXP-10). RXP keeps EVERY id in
-- element.ids (there is no questId) and completes the element once NONE of them
-- is in the log -- it never abandons anything itself. The ids used to be thrown
-- away here, so nothing could ever ask "is it still held".
H.abandon = function(el)
    local ids = idList(el.ids) or (num(el.questId) and { num(el.questId) }) or nil
    return { kind = "abandon", questIds = ids, title = str(el.title),
             text = RXP.CleanText(el.text) }
end

-- === SEVERAL QUESTS ON ONE LINE (RXP-05, 2026-10-22) =====================
--
-- `.daily 235,742,6382` / `.dailyturnin ...`   functions.lua:1306-1345,
-- :1523-1563; `.acceptmultiple` IS daily and `.turninmultiple` IS dailyturnin
-- (:1569-1570). Parse keeps every id in element.ids; at run time RXP calls its
-- own accept / turnin once per id. These were `unknown`, so the step answered
-- travel/done while RXP waited on the accept -- the bot ran ahead.
--
-- ONE directive per id, each carrying the whole list as `anyOf`: the accept
-- rung treats the group as satisfied when ANY member is in the log or handed
-- in, and otherwise asks for the first member the engine has not given up on
-- (which is how "whichever variant the giver offers" is found without a new
-- engine arm); the turnin rung already hands in whichever member is held.
-- `daily` is only the `.daily` tag: RXPCData.skipDailies completes that one
-- outright (:1338-1341) and not acceptmultiple.
local function multiQuest(kind, el, daily)
    local ids = idList(el.ids)
    if not ids then return nil end
    local list = {}
    for i = 1, #ids do
        list[i] = { kind = kind, questId = ids[i], anyOf = ids, daily = daily or nil,
                    title = str(el.title), text = str(el.text) }
    end
    return { kind = "multi", list = list }
end
H.daily = function(el) return multiQuest("accept", el, el.tag == "daily") end
H.acceptmultiple = function(el) return multiQuest("accept", el, false) end
H.dailyturnin = function(el) return multiQuest("turnin", el, false) end
H.turninmultiple = H.dailyturnin

-- `.reputation 92,Friendly` / `.reputation 576,neutral,<0,1`   functions.lua:
-- 3587-3693 (RXP-06). Parsed (text, faction, standing[+rep], value, skipStep):
-- `operator` is a BOOLEAN on RXP's element (false for a `<` value), `standing`
-- RXP's standing id (1 hated .. 8 exalted), `repValue` the offset. With
-- skipStep it is a textOnly GATE that skips the step; without it, an objective
-- RXP waits on -- "grind until Friendly". Both decide on the same test
-- (repReached below) compared with `operator`.
H.reputation = function(el)
    local faction, standing = num(el.faction), num(el.standing)
    if not (faction and standing) then return nil end
    local d = { faction = faction, standing = standing, repValue = num(el.repValue) or 0,
                operator = el.operator ~= false }
    if el.skipStep ~= nil and el.skipStep ~= false then
        d.kind, d.gate, d.skipStep = "gate", "reputation", true
    else
        d.kind = "repgoal"
        d.text = RXP.CleanText(el.text)
    end
    return d
end

-- `.istrained 10138`   functions.lua:4040-4062 (RXP-07). textOnly; the STEP
-- completes the moment ANY listed spell is known. RXP calls the list `id`.
H.istrained = function(el)
    local ids = idList(el.id) or idList(el.ids) or (num(el.id) and { num(el.id) }) or nil
    return { kind = "gate", gate = "istrained", spellIds = ids }
end

-- `.showwhiledead`   functions.lua:8548-8558 (RXP-08). textOnly; RXP completes
-- the step whenever the player is NOT dead or a ghost -- "this step exists only
-- while dead". A gate on w.isDead.
H.showwhiledead = function() return { kind = "gate", gate = "showwhiledead" } end

-- `.stable >> Stable your pet` / `>> Withdraw your pet`   functions.lua:3748-3772
-- (RXP-12). RXP completes it on PET_STABLE_CLOSED after PET_STABLE_SHOW at the
-- npc; it moves no pet itself. Which way the pet goes is only in the words.
H.stable = function(el)
    local text = RXP.CleanText(el.text)
    return { kind = "stable", npcId = num(el.id), text = text,
             withdraw = (text and text:lower():find("withdraw", 1, true)) and true or false }
end

-- `.blastedLands`   functions.lua:5029-5117 (RXP-21). One checklist element:
-- the five Blasted Lands turn-in items, each wanted for the quests in BLquests
-- that are not yet handed in. Item ids and per-quest counts are RXP's own
-- (:5029-5041, :5067). Read as five collects so a kill step can gather them;
-- the counts are summed at decision time over the quests not turned in.
local BL_ITEMS = { 8396, 8394, 8392, 8393, 8391 }   -- gizzard, brain, lung, pincer, jowl
local BL_NAMES = { "Vulture Gizzard", "Basilisk Brain", "Blasted Boar Lung", "Scorpok Pincer",
                   "Snickerfang Jowl" }
local BL_QUESTS = { [2583] = { 0, 1, 3, 2, 0 }, [2601] = { 2, 10, 0, 0, 0 },
                    [2585] = { 2, 0, 1, 3, 0 }, [2581] = { 0, 0, 2, 1, 3 },
                    [2603] = { 10, 0, 0, 0, 2 } }
H.blastedLands = function()
    local list = { { kind = "note", note = "blastedLands", text = "Collect the Blasted Lands items" } }
    for i = 1, #BL_ITEMS do
        local per, total = {}, 0
        for q, row in pairs(BL_QUESTS) do
            if row[i] > 0 then per[q] = row[i]; total = total + row[i] end
        end
        list[#list + 1] = { kind = "collect", itemId = BL_ITEMS[i], itemName = BL_NAMES[i],
                            qty = total, blQuests = per }
    end
    return { kind = "multi", list = list }
end

-- === ONE STEP ============================================================

-- Split RXP's composed block into the lines it draws, and pair each with the
-- element that produced it.
--
-- The pairing is positional because the composition is: RXP walks its elements
-- in order and appends a line for each one that has text. So the Nth line came
-- from the Nth text-bearing element, and `displayTags` -- gathered in that same
-- walk -- carries their tags alongside.
--
-- If the two counts disagree, the pairing is ABANDONED rather than guessed at.
-- A wrong pairing is worse than none: it would strike through the line above or
-- below the objective that actually finished, and a panel that lies about which
-- step is done is worse than one that simply shows them all plain.
local function fillLines(step, raw, displayTags)
    local blob = raw.text
    if AA.Unwrap then blob = AA.Unwrap(blob) end
    if type(blob) ~= "string" or blob == "" then
        blob = raw.hiddentext
        if AA.Unwrap then blob = AA.Unwrap(blob) end
    end
    if type(blob) ~= "string" or blob == "" then return end

    local lines = {}
    -- Both separators: "\n" is what the guide files carry, and "|n" is WoW's own
    -- escape, which RXP uses in some hand-written strings.
    blob = blob:gsub("|n", "\n")
    for line in (blob .. "\n"):gmatch("(.-)\n") do
        -- Trim ONLY the outer whitespace. RXP indents every line by three
        -- spaces; that indent is a property of their frame's inset, not of the
        -- line, and keeping it would double up against our own row padding.
        local t = line:gsub("^%s+", ""):gsub("%s+$", "")
        if t ~= "" then lines[#lines + 1] = { text = t } end
    end
    if #lines == 0 then return end

    if displayTags and #displayTags == #lines then
        for i = 1, #lines do
            local tag = displayTags[i]
            if tag ~= false then lines[i].tag = tag end
        end
    end
    step.lines = lines
end

-- === THE WORLD OBJECT A STEP NAMES =====================================
--
-- Owner, 2026-10-08: "we need to find a fix where the RXP guide is asking us to
-- click on an object to accept a quest / turn in a quest... it does name them
-- in the RXP guide too".
--
--   step
--       .goto 1432/0,-2870.700,-5674.600
--       >>Click the |cRXP_PICK_Brazier of the Dormant Flame|r
--       .turnin 94467 >>Turn in Call of Fire
--       .accept 94468 >>Accept Call of Fire
--
-- No `.target` -- that directive is for units -- so the name exists ONLY in the
-- line's text, inside the PICK colour. 115 steps of the Forever guides are
-- shaped like this (counted from the addon's files, 2026-10-08).
--
-- THE TEXT HAS TWO SPELLINGS, AND WHICH ONE IS IN MEMORY DEPENDS ON WHETHER RXP
-- HAS DRAWN THE STEP. Read from RXP's source (SettingsPanel.lua:4060,
-- addon.settings.ReplaceColors, called from GuideWindow.lua:870 when a step
-- becomes active):
--
--   * as loaded          "Click the |cRXP_PICK_Twilight Tome|r"
--   * once drawn         "Click the |cFFDB2EEFTwilight Tome|r"   (the theme's
--                        pick colour; FFDB2EEF is the default, Themes.lua:120)
--     and the original is kept on the same table as `textReplaced[1]`.
--
-- So: the original when RXP kept one, else the text, and in either the literal
-- token or the pick colour -- RXP's own (guideTextColors["RXP_PICK_"]) when it
-- can be read, the default when it cannot. The 2026-09-27 capture is the drawn
-- spelling with no original, which is why both are needed.
--
-- ONLY PICK. FRIENDLY is an NPC, ENEMY a mob, LOOT an item, WARN and BUY are
-- prose. And only on a step that hands a quest in or picks one up: the same
-- colour marks a crate to loot or a herb to gather, which the work rungs
-- already find from the quest's own objective.
--
-- "THE GUIDE'S NAME FOR AN OBJECT NEED NOT BE THE OBJECT'S NAME" ([CBAPI-30.9]:
-- the guide's "Fishing Nets" is the gameobject "Fishing Trap"). Nothing here
-- corrects for that. The engine looks for an object of exactly this name near
-- the step's point and, finding none, does what it did before.
local PICK_DEFAULT = "FFDB2EEF"

local function pickColour()
    local c
    pcall(function()
        local G = AA.Host.RXP
        local t = type(G) == "table" and G.guideTextColors
        local v = type(t) == "table" and t["RXP_PICK_"]
        if type(v) == "string" and v:find("^%x%x%x%x%x%x%x%x$") then c = v end
    end)
    return c or PICK_DEFAULT
end

-- A pattern matching "|c<hex>NAME|r" whatever the case of the hex digits.
local function colourPattern(hex)
    local p = hex:gsub("%a", function(ch) return "[" .. ch:upper() .. ch:lower() .. "]" end)
    return "|c" .. p .. "(.-)|r"
end

local function pickInto(text, hexPat, out, seen, ids)
    if AA.Unwrap then text = AA.Unwrap(text) end
    if type(text) ~= "string" or text == "" then return end
    for _, pat in ipairs({ "|cRXP_PICK_(.-)|r", hexPat }) do
        for nm in text:gmatch(pat) do
            nm = nm:gsub("|T.-|t", "")
            -- "Name::12345" -- the id RXP lets a guide pin a name to, as on
            -- NPC names. Taken off for matching, kept for whoever wants it.
            local id
            local base, tail = nm:match("^(.-)::(%d+)%s*$")
            if base then nm, id = base, tonumber(tail) end
            nm = nm:gsub("^%s+", ""):gsub("%s+$", "")
            if nm ~= "" and not nm:find("|", 1, true) then
                if not seen[nm] then
                    seen[nm] = true
                    out[#out + 1] = nm
                end
                if id and not ids[nm] then ids[nm] = id end
            end
        end
    end
end

-- The line as the guide wrote it: RXP's kept original when there is one.
local function writtenText(t)
    local kept = t.textReplaced
    if type(kept) == "table" then
        local o = kept[1]
        if AA.Unwrap then o = AA.Unwrap(o) end
        if type(o) == "string" and o ~= "" then return o end
    end
    return t.text
end

-- names, ids -- or nil when the step names no object.
local function stepObjects(raw)
    local out, seen, ids = {}, {}, {}
    local hexPat = colourPattern(pickColour())
    local el = raw.elements
    if type(el) == "table" then
        for i = 1, #el do
            if type(el[i]) == "table" then pickInto(writtenText(el[i]), hexPat, out, seen, ids) end
        end
    end
    -- The step's own block last: it is the same lines composed, and on a step
    -- whose elements could not be read it is all there is.
    pickInto(writtenText(raw), hexPat, out, seen, ids)
    -- === "GO TO THE <name>" IS AN OBJECT WHEN NOBODY IS TARGETED ===========
    -- 06-11 Teldrassil step 140 hands "The Oracle Tree" in at the Oracle Tree
    -- Bark, a gameobject, and writes it as `Go to the |cFF00FF25Oracle Tree Bark|r`
    -- in the NPC colour with no `.target`: no pick colour, so no object, so the
    -- bot hunted the nearest NPC to the pin and ping-ponged between the two.
    -- Only a CANDIDATE: the engine accepts it only when a gameobject of that
    -- exact name stands near the step, and carries on as before otherwise.
    if #out == 0 and type(el) == "table" then
        local targeted = false
        for i = 1, #el do
            if type(el[i]) == "table" and el[i].tag == "target" then targeted = true end
        end
        if not targeted then
            for i = 1, #el do
                local t = type(el[i]) == "table" and writtenText(el[i])
                if AA.Unwrap then t = AA.Unwrap(t) end
                if type(t) == "string" then
                    -- Both spellings: the file's `|cRXP_FRIENDLY_Name|r` (what the
                    -- loader keeps in textReplaced) and the drawn `|cFF00FF25Name|r`.
                    local nm = t:match("^%s*[Gg]o to the |cRXP_FRIENDLY_(.-)|r")
                        or t:match("^%s*[Gg]o to the |c%x%x%x%x%x%x%x%x(.-)|r")
                    if nm then
                        nm = nm:gsub("|T.-|t", ""):gsub("^%s+", ""):gsub("%s+$", "")
                        if nm ~= "" and not nm:find("|", 1, true) and not seen[nm] then
                            seen[nm] = true
                            out[#out + 1] = nm
                        end
                    end
                end
            end
        end
    end
    if #out == 0 then return nil end
    return out, (next(ids) ~= nil) and ids or nil
end

-- `guideName` (optional): the guide the step belongs to, for RXP-04's warnings.
function RXP.NormaliseStep(raw, index, guideName)
    if type(raw) ~= "table" then return nil end
    local step = {
        index = num(raw.index) or index,
        level = num(raw.level),
        label = str(raw.label),
        -- `#completewith <label|next>`: RXP shows the step BESIDE the ones
        -- after it until that label's step is done -- "do this while doing
        -- those" (Canvas Scraps beside the attack plans). The engine works
        -- such a kill step alongside the next one (QuestEngine._bgKill).
        completewith = (raw.completewith ~= nil and raw.completewith ~= false)
            and tostring(raw.completewith) or nil,
        -- `.dungeon DM` leaves NO ELEMENT: RXP writes the tag onto the STEP
        -- (functions.lua:7514, addon.step.dungeon = tag). `.dungeon !DM` writes
        -- step.dungeonskip instead -- "only when NOT doing that dungeon" -- and
        -- is deliberately not carried: the bot never does one, so that branch
        -- is simply the step. See the gate rung in StepAction.
        dungeon = str(raw.dungeon),
        -- `#ah` (RXP-21): an auction-house step. RXP shows it unless SSF
        -- (RXPGuides.lua:2526-2531 AHCheck); the bot has no auction logic, so
        -- rung 1 leaves it for a human (owner decision O-5).
        ah = (raw.ah ~= nil and raw.ah ~= false) or nil,
        -- STICKY: `#sticky`, or any `#completewith` step -- RXP makes every
        -- completewith step sticky (GuideWindow.lua:1969) and its cursor never
        -- rests on one (MainIndex skips them); it completes them itself when
        -- the label's step is reached (:691-711). So what such a step "waits
        -- on" never pins RXP's cursor, and the waiting rungs below leave it be.
        sticky = ((raw.sticky ~= nil and raw.sticky ~= false)
            or (raw.completewith ~= nil and raw.completewith ~= false)) or nil,
        text = RXP.CleanText(raw.text) or RXP.CleanText(raw.hiddentext),
        -- RXP's BUY colour (FF0E8312, Themes.lua:115) somewhere in the step's
        -- rendered text: the guide is telling the player to buy something
        -- here. See buysHere. Read before CleanText strips the colours.
        buy = (type(raw.text) == "string" and raw.text:upper():find("|CFF0E8312", 1, true) ~= nil)
            or nil,
        -- The names the guide colours LOOT (FF00BCD4) or PICK (FFDB2EEF):
        -- the thing on the ground to open -- ">>Loot |cRXP_LOOT_Thazz'ril's
        -- Pick|r against the wall" (Forever Durotar:752). For the engine's
        -- exact-object scan (QuestEngine:_routeExactObject). nil when none.
        lootNames = RXP.ColouredNames(raw.text, { "FF00BCD4", "FFDB2EEF" }),
        -- The ENEMY-coloured creatures (FFFF5722): see RXP.EnemyNames.
        enemyNames = RXP.EnemyNames(raw.text),
        -- The FRIENDLY-coloured NPCs (FF00FF25): who to talk to when the step
        -- has no `.target` line (06-10 Durotar step 10, "Talk to Trayexir.
        -- Buy a Walking Stick" -- goto/collect/money/itemStat, no target).
        friendlyNames = RXP.ColouredNames(raw.text, { "FF00FF25" }),
        -- === THE RAW LINES, FOR A PANEL THAT SHOULD LOOK LIKE RXP'S ======
        --
        -- Owner, 2026-09-28: "i want quest sequencer to look the same with how
        -- they list each step".
        --
        -- It needs no icon table and no colour mapping, because RXP has ALREADY
        -- RESOLVED BOTH -- into `raw.text`, which is the step's WHOLE rendered
        -- block, one newline-separated line per displayable element. Measured,
        -- step 4 of 06-11 Dun Morogh:
        --
        --   raw.text  "   |Tinterface/worldmap/chatbubble_64grey.blp:20|t
        --              Talk to |cFF00FF25Senir Whitebeard|r
        --              <newline>   |TInterface/GossipFrame/ActiveQuestIcon:0|t
        --              Turn in Senir's Observations"
        --   elements  goto(no text) | text "...chatbubble...Talk to..."
        --             | turnin "Turn in Senir's Observations" | target(no text)
        --
        -- Note what that shows: the turnin ELEMENT's own text has NO icon. The
        -- gossip icon exists only in the composed block, because RXP prefixes it
        -- per tag at render time. So the lines have to be split out of raw.text
        -- rather than gathered from the elements -- building them element-wise
        -- would silently drop every icon RXP adds itself.
        --
        -- A WoW FontString renders |T...|t and |cXXXXXXXX...|r natively, so
        -- handing it these strings reproduces RXP's lines exactly -- the chat
        -- bubble, the quest icon, the green NPC names, all of it. CleanText
        -- strips precisely what makes it look right, which is why `text` above
        -- (plain, for logs and anything that must not carry markup) and `lines`
        -- here are two different things rather than one compromise.
        --
        -- Their palette, for anything we draw ourselves beside these
        -- (Themes.lua:115): FRIENDLY FF00FF25, ENEMY FFFF5722, LOOT FF00BCD4,
        -- WARN FFFCDC00, PICK FFDB2EEF, BUY FF0E8312.
        lines = {},
        directives = {},
        kinds = {},
        unknown = nil,
    }
    local el = raw.elements
    if type(el) ~= "table" then
        fillLines(step, raw, nil)
        return step
    end
    local displayTags = {}
    -- Which directive each RAW element became, so `.disablecheckbox` can find
    -- the one it is about. OUR table, keyed by their element: nothing is
    -- written to the element itself.
    local byRaw = {}
    for i = 1, #el do
        local e = el[i]
        if type(e) == "table" then
            local tag = str(e.tag)
            local eText = e.text
            if AA.Unwrap then eText = AA.Unwrap(eText) end
            if type(eText) == "string" and eText ~= "" then
                displayTags[#displayTags + 1] = tag or false
            end
            local fn = tag and H[tag]
            if fn then
                local okD, d = pcall(fn, e)
                if okD and type(d) == "table" then
                    -- A handler that makes SEVERAL directives of one line
                    -- (`.daily 235,742,6382`, `.blastedLands`): each lands on
                    -- its own; `.disablecheckbox` below frees all of them.
                    local list = (d.kind == "multi" and type(d.list) == "table") and d.list or { d }
                    for k = 1, #list do
                        local dk = list[k]
                        step.directives[#step.directives + 1] = dk
                        step.kinds[dk.kind] = (step.kinds[dk.kind] or 0) + 1
                    end
                    byRaw[e] = list
                end
                -- === `.disablecheckbox` IS NOT COSMETIC ==================
                --
                -- RXP's function (functions.lua:7675) sets `parent.textOnly`
                -- on the element ABOVE it, and UpdateStepCompletion
                -- (GuideWindow.lua:683) does not wait on a textOnly element.
                -- So the line above it stops holding the step open: "loot the
                -- book if one drops", not "stay until it does".
                --
                -- `parent` is a REFERENCE to that element, set by the loader
                -- (GuideLoader.lua:918, addon.lastObjective), so it is matched
                -- by identity. NOTHING IS GUESSED WHEN IT IS MISSING: the older
                -- capture has no `parent`, "the element just above" is not
                -- RXP's rule (it is the last one with text that is not
                -- textOnly), and marking the wrong line optional drops work.
                if tag == "disablecheckbox" then
                    local p = e.parent
                    if type(p) == "table" and byRaw[p] then
                        for k = 1, #byRaw[p] do byRaw[p][k].optional = true end
                    end
                end
            elseif tag then
                -- NAMED, NOT DROPPED. An RXP update that adds a directive must
                -- be visible here, because the alternative is a route that
                -- silently skips whatever it introduced.
                step.unknown = step.unknown or {}
                step.unknown[tag] = (step.unknown[tag] or 0) + 1
            elseif not e.textOnly and type(eText) == "string" and RXP.CleanText(eText) then
                -- === A `+text` LINE IS A CHECKBOX ONLY A HUMAN TICKS ==========
                -- (2026-10-22, the route census's "(text)" bucket.) GuideLoader.lua:
                -- 962-964: a line starting `+` is an element with text, no tag and
                -- no textOnly -- RXP's step waits on it until the player clicks
                -- its box (UpdateStepCompletion, GuideWindow.lua:678-687). Read as
                -- `manual` so the step can say so instead of answering done.
                local d = { kind = "manual", text = RXP.CleanText(eText) }
                step.directives[#step.directives + 1] = d
                step.kinds.manual = (step.kinds.manual or 0) + 1
                byRaw[e] = { d }
            end
        end
    end
    fillLines(step, raw, displayTags)
    -- A pure read, and one that must not cost the step: see stepObjects.
    if step.kinds.accept or step.kinds.turnin then
        local okO, names, ids = pcall(stepObjects, raw)
        if okO and names then step.objects, step.objectIds = names, ids end
    end
    if step.unknown then pcall(RXP._NoteUnknown, guideName, step.index, step.unknown) end
    return step
end

-- === UNKNOWN DIRECTIVES ARE NAMED OUT LOUD (RXP-04, 2026-10-22) ==========
--
-- `step.unknown` had no reader anywhere in aa/: an RXP release that added a
-- directive was invisible in production, and the step it sat on answered done
-- while RXP waited on it. Now: ONE Warn per (guide, tag), the first time a step
-- carrying it is normalised, and a per-guide tally of the distinct steps for
-- the panel (RXP.UnknownSummary / RXP.UnknownSummaryText). Ours; nothing is
-- written to RXP.
local unknownSeen = {}
function RXP._NoteUnknown(guideName, index, unknown)
    local g = (type(guideName) == "string" and guideName ~= "") and guideName or "?"
    local G = unknownSeen[g]
    if not G then G = {}; unknownSeen[g] = G end
    for tag in pairs(unknown) do
        local T = G[tag]
        if not T then
            T = { steps = {}, n = 0 }
            G[tag] = T
            pcall(function()
                AA.Log:Warn(LOG, "guide '%s' step %s uses .%s, which the bot does not read. "
                    .. "That step is answered as if done, and RestedXP may still be waiting on it.",
                    g, tostring(index), tostring(tag))
            end)
        end
        local key = index or "?"
        if not T.steps[key] then T.steps[key] = true; T.n = T.n + 1 end
    end
end

-- { [guide] = { [tag] = distinct steps } } -- a COPY; empty when nothing unknown.
function RXP.UnknownSummary()
    local out = {}
    for g, G in pairs(unknownSeen) do
        out[g] = {}
        for tag, T in pairs(G) do out[g][tag] = T.n end
    end
    return out
end

-- One line for the panel: ".frobnicate x2, .newtag x1", or nil when none.
function RXP.UnknownSummaryText(guideName)
    local G = unknownSeen[(type(guideName) == "string" and guideName ~= "") and guideName or "?"]
    if not G then return nil end
    local tags = {}
    for tag in pairs(G) do tags[#tags + 1] = tag end
    if #tags == 0 then return nil end
    table.sort(tags)
    for i = 1, #tags do tags[i] = ("." .. tags[i] .. " x" .. G[tags[i]].n) end
    return "directives the bot does not read: " .. table.concat(tags, ", ")
end

-- The first directive of a kind, which is what nearly every caller wants.
function RXP.First(step, kind)
    if type(step) ~= "table" or type(step.directives) ~= "table" then return nil end
    for i = 1, #step.directives do
        if step.directives[i].kind == kind then return step.directives[i] end
    end
    return nil
end

-- EVERY name a step carries for one directive kind, in guide order, without
-- repeats -- RXP's own "Active Targets" list when kind is "mob". A step can
-- carry several `.mob` lines; RXP.First alone handed the engine the first
-- line's names and dropped the rest (owner, 2026-10-07).
-- === ONE QUEST'S SHARE OF A MULTI-QUEST STEP (2026-11-08) ================
-- A Polestar step can be one chunk spanning several quests: `complete 789 |
-- collect 789 | mob Scorpid Worker | goto | complete 790 | mob Sarkoth | ...
-- | complete 792 | mob Vile Familiar | goto`. A directive belongs to the quest of
-- the nearest complete / collect / accept / turnin line AT OR BEFORE it (the
-- builders emit complete, mob, goto in that order). Measured live (quest 792):
-- the hunt walked Sarkoth's coordinates and the kill tried "Scorpid Worker"
-- for Vile Familiars, because every name and goto of the step was handed to
-- every quest on it.
-- -> list of directive indices of `qid`, or nil when there is no per-quest
-- structure to use: not a Polestar step (RXP steps order their lines their own
-- way and are left exactly as they were), one quest only, or `qid` unseen.
function RXP.QuestChunk(step, qid)
    if type(step) ~= "table" or step.src ~= "alt_a" or qid == nil
        or type(step.directives) ~= "table" then return nil end
    local QK = { complete = true, collect = true, accept = true, turnin = true }
    local owner, owners, nOwners, mine = nil, {}, 0, {}
    for i = 1, #step.directives do
        local d = step.directives[i]
        if type(d) == "table" then
            if QK[d.kind] and d.questId ~= nil then
                owner = d.questId
                if not owners[owner] then owners[owner] = true; nOwners = nOwners + 1 end
            end
            if owner == qid then mine[#mine + 1] = i end
        end
    end
    if nOwners < 2 or not owners[qid] then return nil end
    return mine
end

function RXP.Names(step, kind, qid)
    if type(step) ~= "table" or type(step.directives) ~= "table" then return nil end
    local out, seen = {}, {}
    local chunk = qid ~= nil and RXP.QuestChunk(step, qid) or nil
    if chunk then
        -- Only this quest's own lines; none of that kind -> the whole step, as before.
        for _, i in ipairs(chunk) do
            local d = step.directives[i]
            if d.kind == kind and type(d.names) == "table" then
                for j = 1, #d.names do
                    local n = d.names[j]
                    if type(n) == "string" and n ~= "" and not seen[n] then
                        seen[n] = true
                        out[#out + 1] = n
                    end
                end
            end
        end
        if #out > 0 then return out end
        seen = {}
    end
    for i = 1, #step.directives do
        local d = step.directives[i]
        if d.kind == kind and type(d.names) == "table" then
            for j = 1, #d.names do
                local n = d.names[j]
                if type(n) == "string" and n ~= "" and not seen[n] then
                    seen[n] = true
                    out[#out + 1] = n
                end
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- === THE GUIDE ===========================================================

-- The live guide table, or nil with a reason. Every caller goes through this so
-- there is ONE place that knows where RXP keeps things.
function RXP.RawGuide()
    local G = AA.Host.RXP
    if type(G) ~= "table" then return nil, "the RestedXP addon is not loaded" end
    local cur, picked
    local ok = pcall(function() cur = G.currentGuide; picked = G.currentGuideName end)
    if not ok or type(cur) ~= "table" then
        -- NAME THE GUIDE RXP HAS SELECTED, when it has one.
        --
        -- Measured 2026-09-28 on the owner's hunter: RXP.currentGuideName read
        -- "16-19 Darkshore" while RXP.currentGuide was NIL and RXP.guideCache
        -- was empty -- the guide is chosen but not parsed. RXP builds it lazily,
        -- and guideList[group][name] at that point is still the raw guide TEXT,
        -- not steps.
        --
        -- The old message, "no RestedXP guide is loaded", was therefore wrong in
        -- the one case it mattered: the owner could see a guide named in the RXP
        -- window and a bot saying there was none. Saying which guide is selected
        -- and that it has not loaded yet is the difference between "this is
        -- broken" and "open the RXP window".
        --
        -- WE DO NOT LOAD IT OURSELVES. Calling RXP's loader would mutate the
        -- addon's state, which is the one thing this file promises not to do.
        if type(picked) == "string" and picked ~= "" then
            -- NAMED AS A HINT, NOT AS A FACT. currentGuideName goes STALE:
            -- measured 2026-09-28 it read "16-19 Darkshore" while
            -- currentGuide.name was "01-06 Shadowglen" and the RXP window showed
            -- Shadowglen too. It is only reached here when currentGuide is
            -- absent, so there is nothing better to say -- but the wording must
            -- not assert it is the guide that will load.
            return nil, ("RestedXP is not showing a loaded guide (it last named "
                .. "'%s') -- open the RXP window to load one"):format(picked)
        end
        return nil, "no RestedXP guide is loaded -- pick one in the RXP window"
    end
    if type(cur.steps) ~= "table" or #cur.steps == 0 then
        return nil, "the loaded RestedXP guide has no steps"
    end
    return cur
end

function RXP:Available()
    local g, why = RXP.RawGuide()
    if not g then return false, why end
    return true
end

-- `next` is a SEMICOLON LIST of guide names, and the variants are how the same
-- starting zone branches by race and class -- measured:
--   "11-12 Elwynn (Dwarf/Gnome);11-12 Voidwalker Quest;
--    12-14 Loch Modan (Dwarf/Gnome);11-13 Loch Modan (Hunter)"
-- Split here rather than at the point of use so every reader sees the same list.
function RXP.SplitNext(s)
    if type(s) ~= "string" or s == "" then return {} end
    local out = {}
    for part in s:gmatch("[^;]+") do
        local p = part:gsub("^%s+", ""):gsub("%s+$", "")
        if p ~= "" then out[#out + 1] = p end
    end
    return out
end

function RXP:GuideInfo()
    local g, why = RXP.RawGuide()
    if not g then return nil, why end
    return {
        name       = str(g.name),
        group      = str(g.group),
        subgroup   = str(g.subgroup),
        defaultFor = str(g.defaultfor),
        enabledFor = str(g.enabledFor),
        nextGuides = RXP.SplitNext(g.next),
        stepCount  = #g.steps,
    }
end

function RXP:StepCount()
    local g = RXP.RawGuide()
    return g and #g.steps or 0
end

function RXP:Step(i)
    local g = RXP.RawGuide()
    if not g then return nil end
    local raw = g.steps[i]
    if type(raw) ~= "table" then return nil end
    local ok, step = pcall(RXP.NormaliseStep, raw, i, str(g.name))
    if not ok then return nil end
    return step
end

-- A window of steps, for "show me the next 5 and what they want" -- the owner
-- asked for exactly that. Bounded by the guide, so a caller asking for more
-- than remains gets what remains rather than a list padded with nils.
function RXP:Steps(from, count)
    local g = RXP.RawGuide()
    if not g then return {} end
    from = num(from) or 1
    count = num(count) or 5
    if from < 1 then from = 1 end
    local out = {}
    for i = from, math.min(from + count - 1, #g.steps) do
        local s = self:Step(i)
        if s then out[#out + 1] = s end
    end
    return out
end

-- === WHICH OBJECT DOES THE GUIDE NAME FOR THIS QUEST? ===================
--
-- For the quest-LOG path, which works a quest with no step in hand: when the
-- loaded guide has a step that hands quest `qid` in (kind "turnin") or picks it
-- up (kind "accept") and that step names a world object, this answers
--
--   { names = { "Twilight Tome" }, ids = { ... } | nil, step = 17,
--     wx, wy, radius,             -- the step's first goto, when it has one
--     giver = "Jarven Thunderbrew" | nil }   -- the NPC the step targets
--
-- and nil otherwise -- no guide, no such step, or the step names no object.
--
-- ONE PASS OVER THE GUIDE, REMEMBERED. Keyed on the guide table itself and its
-- step count, so a different guide (RXP replaces the table) is read afresh.
-- The memo is OURS; nothing is written to RXP's tables. The first step that
-- mentions the quest wins, which is the order the guide does them in.
local objIndex

local function buildObjIndex(g)
    local idx = { guide = g, n = #g.steps, turnin = {}, accept = {} }
    for i = 1, #g.steps do
        local raw = g.steps[i]
        if type(raw) == "table" then
            local ok, step = pcall(RXP.NormaliseStep, raw, i, str(g.name))
            if ok and type(step) == "table" and type(step.objects) == "table" then
                local p = RXP.First(step, "goto") or RXP.First(step, "waypoint")
                local tg = RXP.First(step, "target")
                for j = 1, #step.directives do
                    local d = step.directives[j]
                    if (d.kind == "turnin" or d.kind == "accept") and d.questId
                        and not idx[d.kind][d.questId] then
                        idx[d.kind][d.questId] = {
                            names = step.objects, ids = step.objectIds,
                            step = step.index or i,
                            giver = tg and tg.names and tg.names[1] or nil,
                            wx = p and p.wx, wy = p and p.wy,
                            radius = p and p.radius }
                    end
                end
            end
        end
    end
    return idx
end

function RXP:QuestObjects(qid, kind)
    qid = num(qid)
    if not qid or (kind ~= "turnin" and kind ~= "accept") then return nil end
    local g = RXP.RawGuide()
    if not g then return nil end
    if not (objIndex and objIndex.guide == g and objIndex.n == #g.steps) then
        local ok, built = pcall(buildObjIndex, g)
        if not ok then return nil end
        objIndex = built
    end
    return objIndex[kind][qid]
end

-- WHERE RXP THINKS IT IS. Optional on purpose: RXP.currentStep read back nil on
-- the live client with a guide loaded, so this is not something to depend on --
-- it is a hint for the panel, and the engine will keep its own cursor.
function RXP:CurrentIndex()
    local G = AA.Host.RXP
    if type(G) ~= "table" then return nil end
    local idx
    pcall(function()
        local cs = G.currentStep
        if type(cs) == "table" then idx = num(cs.index) end
    end)
    return idx
end

-- === WHERE ARE WE IN THE ROUTE? ==========================================
--
-- RXP DOES NOT TELL US. Measured on the live client: RXP.currentStep is nil,
-- and RXP.db.profile.guides is an empty table -- so its own cursor is either
-- kept somewhere else or only written once the user clicks through the guide
-- window. Either way it is not something to depend on, and the engine needs a
-- cursor it owns regardless.
--
-- So derive it from the QUEST LOG, which is authoritative and costs nothing:
-- walk the steps in order and stop at the first one with something still to do.
--
-- PURE ON PURPOSE. The two client reads are injected, so the whole rule is
-- testable offline against the captured guide -- and so the engine can ask
-- "where would we be if X were turned in" without touching the client.
--
--   isTurnedIn(questId) -> true if the quest is finished and handed in
--   isInLog(questId)    -> true if it is in the log right now
--
-- CONSERVATIVE IN ONE DIRECTION ONLY. Where a predicate cannot answer (nil),
-- the step counts as NOT done, so the cursor stops early rather than running
-- ahead. Stopping early costs a re-check of something already finished; running
-- ahead skips a quest silently, and a route that quietly drops a step is the
-- failure this whole file exists to avoid.
function RXP.FindPosition(steps, isTurnedIn, isInLog)
    if type(steps) ~= "table" then return nil end
    for i = 1, #steps do
        local s = steps[i]
        local d = s and s.directives
        if type(d) == "table" then
            for j = 1, #d do
                local x = d[j]
                -- `.daily` / `.dailyturnin` groups (RXP-05): ANY member settles
                -- the whole group, the same rule the accept rung uses.
                local function anyMember(pred)
                    if type(x.anyOf) ~= "table" then return false end
                    for k = 1, #x.anyOf do
                        if pred(x.anyOf[k]) == true then return true end
                    end
                    return false
                end
                if x.kind == "turnin" then
                    -- Not handed in yet: this step still has work.
                    if isTurnedIn(x.questId) ~= true and not anyMember(isTurnedIn) then return i end
                elseif x.kind == "accept" then
                    -- Not picked up and not already finished: still to do.
                    if isInLog(x.questId) ~= true and isTurnedIn(x.questId) ~= true
                        and not anyMember(isInLog) and not anyMember(isTurnedIn) then
                        return i
                    end
                elseif x.kind == "complete" then
                    -- Objectives are worked while the quest is IN THE LOG. If it
                    -- is neither in the log nor turned in we have not got there
                    -- yet, which is also "still to do".
                    if isTurnedIn(x.questId) ~= true then return i end
                end
            end
        end
    end
    -- Every quest directive in the guide is satisfied: the route is finished,
    -- which is the signal to move to the next guide in `next`.
    return nil
end

-- The same thing, wired to the client. nil means "the route is complete".
-- === RXP MARKS ITS OWN STEP, AND THAT BEATS ANYTHING WE DERIVE ==========
--
-- Owner, 2026-09-28, with a screenshot of the RXP window sitting on step 4 while
-- the bot worked step 2: "but look? its not following the steps?"
--
-- They were right, and the earlier conclusion that RXP exposes no cursor was
-- WRONG. RXP.currentStep really is nil -- but every entry in currentGuide.steps
-- carries `active`, and measured live exactly one of the 36 steps had
-- active == true: index 4, precisely where the window showed it.
--
-- So ask RXP. Deriving a position from the quest log can only ever advance past
-- steps that accept, turn in or complete something -- a grind step, a hearth, a
-- trainer visit never touches the log -- and every one of those is a place our
-- cursor could sit while the guide had already moved on. That divergence IS the
-- report.
--
-- Returns nil when no step is marked, and the caller falls back to the derived
-- position, which is still right for a guide RXP is not itself tracking.
function RXP:ActiveIndex()
    local g = RXP.RawGuide()
    if not g then return nil end
    local found
    local ok = pcall(function()
        for i = 1, #g.steps do
            local s = g.steps[i]
            -- Only an explicit true. A step table that cannot be read is not a
            -- claim that we are standing on it.
            if type(s) == "table" and s.active == true then
                found = i
                return
            end
        end
    end)
    if not ok then return nil end
    return found
end

-- === SEVERAL STEPS ARE ACTIVE AT ONCE, AND ONE OF THEM IS THE CURSOR ====
--
-- "Exactly one step is active" (above) was true of the 36-step guide it was
-- measured on. Measured 2026-10-01 on 06-11 Elwynn Forest, 248 steps:
--
--   54     active sticky   "Try to save a single [Minor Healing Potion]"
--   55-61  not active      two grind steps, a turn-in, two boar steps
--   62     active sticky   "Die and respawn at the Spirit Healer"
--   63     active          "Talk to Remy"         RXPCData.currentStep = 63
--
-- A STICKY step stays lit beside the real one. ActiveIndex answers the lowest
-- active index -- 54 -- which is the right place to START looking, because a
-- sticky step can hold real work. But the engine then scanned 55 to 61 as well,
-- steps RXP had already left: it went back to a finished grind and would have
-- walked to a turn-in RXP had skipped. Owner: "griding is done, but it keeps
-- going back?"
--
-- MainIndex is RXP's real cursor: the first active step that is NOT sticky.
-- nil when there is none, and then nothing is called behind.
function RXP:MainIndex()
    local g = RXP.RawGuide()
    if not g then return nil end
    local found
    local ok = pcall(function()
        for i = 1, #g.steps do
            local s = g.steps[i]
            if type(s) == "table" and s.active == true and s.sticky ~= true then
                found = i
                return
            end
        end
    end)
    if not ok then return nil end
    return found
end

-- Has RXP already left step `i`? True only for a step BEFORE the cursor that
-- RXP does not mark active. An active step before it -- a sticky one -- is
-- still live and is not behind. Anything unreadable answers false: calling a
-- step behind skips it, and that must never happen on a guess.
function RXP:IsBehind(i)
    local main = self:MainIndex()
    if not (main and type(i) == "number" and i < main) then return false end
    local g = RXP.RawGuide()
    if not g then return false end
    local behind = false
    pcall(function()
        local s = g.steps[i]
        behind = type(s) == "table" and s.active ~= true
    end)
    return behind
end

-- === IS THIS STEP ACTIVE IN RXP? =========================================
--
-- RXP's own automation only acts on a step it has made active -- the flight
-- at functions.lua:2836 `if not element.step.active then return end`. When
-- the engine has walked ahead of RXP's cursor, the step it stands on is not
-- active, and opening the NPC there achieves nothing.
--
-- true / false / nil. GuideWindow.lua writes the flag as `true`, as `false`
-- (:722 `step.active = not c`) or as nil (:642, :730, :805), so on a step
-- table that READS, a missing mark is a definite "not active". nil is kept
-- for what could not be read: no guide, no such step, a step that is not a
-- table, a mark that is not a boolean, a read that threw. NIL IS A QUESTION.
--
-- A READ. Nothing is written.
function RXP:IsActive(i)
    if type(i) ~= "number" then return nil end
    local g = RXP.RawGuide()
    if not g then return nil end
    local out
    local ok = pcall(function()
        local s = g.steps[i]
        if type(s) ~= "table" then return end
        local a = s.active
        if a == true then out = true
        elseif a == nil or a == false then out = false end
    end)
    if not ok then return nil end
    return out
end

-- === WHAT RXP ITSELF IS STILL WAITING ON =================================
--
-- StepAction's `done` means "no rung of ours has anything to do". It does not
-- mean RXP considers the step finished, and when the two differ the bot walks
-- on while RXP's cursor stays pinned. This is RXP's own answer, by RXP's own
-- test (GuideWindow.lua:678-687, addon.UpdateStepCompletion):
--
--   local completed = true
--   if not (step.completed or step.tip) then
--       for j, element in ipairs(step.elements) do
--           if not (element.completed or element.skip or element.textOnly) then
--               completed = false
--
-- Returns the TAGS of the elements still holding the step, in guide order;
-- {} when RXP is done with it; nil when it could not be read. NIL IS A
-- QUESTION, never "nothing": a caller must not treat an unreadable step as one
-- RXP has finished.
--
-- A READ. Nothing is written, and RXP's own completion pass is not called.
function RXP:WaitingOn(i)
    if type(i) ~= "number" then return nil end
    local g = RXP.RawGuide()
    if not g then return nil end
    local out
    local ok = pcall(function()
        local s = g.steps[i]
        if type(s) ~= "table" then return end
        if s.completed or s.tip then out = {} return end
        local els = s.elements
        if type(els) ~= "table" then return end
        local waiting = {}
        for j = 1, #els do
            local e = els[j]
            if type(e) == "table" and not (e.completed or e.skip or e.textOnly) then
                waiting[#waiting + 1] = str(e.tag) or "?"
            end
        end
        out = waiting
    end)
    if not ok then return nil end
    return out
end

-- === WILL RXP PRESS IT ITSELF? ===========================================
--
-- The gossip directives and `.fly` are carried out BY RXP once the window is
-- open -- GossipSelectOption at functions.lua:5699-5716 / :5839-5847 /
-- :5909-5913, TakeTaxiNode at :2847 -- and each is gated on a profile switch:
-- enableGossipAutomation for the three gossip tags, enableFPAutomation for the
-- flight (:2832). With the switch off, opening the window achieves nothing.
--
--   RXP:Automation("gossip") / RXP:Automation("fly") -> true | false | nil
--
-- Only an explicit boolean is an answer. Spelled out rather than chained with
-- `and`, for the reason xpStepSkipping is: a chain answers FALSE when RXP is
-- not loaded, and false here means "the operator switched it off".
local AUTOMATION_KEY = { gossip = "enableGossipAutomation", fly = "enableFPAutomation" }
function RXP:Automation(which)
    local key = AUTOMATION_KEY[which]
    if not key then return nil end
    local v
    local ok = pcall(function()
        local G = AA.Host.RXP
        if type(G) ~= "table" or type(G.settings) ~= "table" then return end
        local p = G.settings.profile
        if type(p) ~= "table" then return end
        v = p[key]
    end)
    if not ok then return nil end
    if v == true or v == false then return v end
    return nil
end

function RXP:Position()
    local g = RXP.RawGuide()
    if not g then return nil end

    -- RXP's OWN pointer first. It knows things the quest log cannot: that a
    -- grind step is satisfied, that a hearth was used, that the operator clicked
    -- past something by hand.
    local active = self:ActiveIndex()
    if active then return active end

    local steps = {}
    for i = 1, #g.steps do steps[i] = self:Step(i) end

    local function turnedIn(qid)
        if not qid then return nil end
        local v
        local ok = pcall(function()
            v = C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted
                and C_QuestLog.IsQuestFlaggedCompleted(qid)
        end)
        if not ok then return nil end
        -- A nil is a question: only an explicit true counts as done.
        return v == true
    end
    local function inLog(qid)
        if not qid then return nil end
        local v
        local ok = pcall(function()
            if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
                v = C_QuestLog.GetLogIndexForQuestID(qid)
            end
        end)
        if not ok then return nil end
        return (tonumber(v) or 0) > 0
    end
    return RXP.FindPosition(steps, turnedIn, inLog)
end

-- === A ONE-LINE SUMMARY OF A STEP, FOR THE PANEL =========================
--
-- The guide's own `text` is written for a human reading a guide window and is
-- often several sentences. This is what the step ASKS FOR, in the shape the
-- Quest Sequence window already uses for objectives.
-- A QUEST ID IS NOT A NAME. Owner, 2026-09-28: "can we also get questid -> quest
-- name in the quest sequencer pls lol" -- the preview was printing "Pick up
-- quest 3117", which tells an operator nothing they can act on.
--
-- The guide carries `title` on most accept/turnin directives but not all, and
-- the client knows the rest: C_QuestLog.GetTitleForQuestID answers for any quest
-- the client has cached, which covers everything in and around the current zone.
--
-- Cached because this runs per preview row at the panel's cadence, and laundered
-- because the title comes off the client. The ID REMAINS THE FALLBACK: a name we
-- cannot read must not become a blank, since the id is what every log line and
-- every bug report needs.
local titleCache = {}
local function questTitle(qid, given)
    if type(given) == "string" and given ~= "" then return given end
    if not qid then return nil end
    local hit = titleCache[qid]
    if hit ~= nil then return hit ~= false and hit or nil end
    local name
    pcall(function()
        local C = C_QuestLog
        if C and C.GetTitleForQuestID then
            name = AA.Unwrap and AA.Unwrap(C.GetTitleForQuestID(qid))
                or C.GetTitleForQuestID(qid)
        end
    end)
    if type(name) ~= "string" or name == "" then
        -- `false` is "asked and got nothing", so we do not ask again every
        -- repaint for a quest the client has never seen.
        titleCache[qid] = false
        return nil
    end
    titleCache[qid] = name
    return name
end

local function questLabel(d)
    local t = questTitle(d.questId, d.title)
    if t then return ("%s (%s)"):format(t, tostring(d.questId)) end
    return "quest " .. tostring(d.questId)
end

-- === WHAT THIS STEP WANTS DONE, RIGHT NOW ================================
--
-- Owner, 2026-09-28: "the bot is not following the exact same step system as
-- restedxp guides, we shoud be following their guide step by fucking step, if
-- it says buy something form someone do it ... talk to who it wants at the
-- right time".
--
-- This is the piece that makes that possible: ONE step plus the world, in,
-- ONE action out. The quest engine maps the action onto its own states.
--
-- PURE, AND THAT IS THE POINT. Every client read is injected through `w`, so the
-- whole rule set is exercised offline against the REAL captured guide -- 153
-- steps, every directive shape RXP actually emits -- instead of being discovered
-- one live pull at a time on the owner's character.
--
--   w.hasQuest(qid)    -> true when the quest is in the log right now
--   w.isTurnedIn(qid)  -> true when it is finished and handed in
--   w.isComplete(qid)  -> true when every objective is done, ready to hand in
--   w.atPoint(wx, wy, radius) -> true when we are already there
--   w.level            -> the character's level, a number
--
-- ORDER IS THE WHOLE ALGORITHM, so it is written once, here, and the reasons
-- are attached to each rung rather than living in someone's head:
--
--   1. GATES FIRST. A step we do not qualify for is not a step to travel to.
--   1b. GEAR THE GUIDE NAMED. `.equip 16,2224` is instant and local -- nothing
--      to walk to, nothing to wait for -- and the guide puts it on the step
--      whose fight needs it. Anything later fights with the old weapon.
--   2. TURN IN before accepting. A giver who takes a finished quest and offers
--      the next one must be given the finished one first, or the follow-up
--      accept fires while the old quest still sits in the log.
--   3. WORK an accepted quest's objectives.
--   4. ACCEPT what we do not have yet.
--   5. THE SERVICE RUNGS -- train, flight point, vendor, hearth, bindlocation.
--   6. TRAVEL is what is LEFT. A goto with nothing else on the step is a pure
--      move; a goto ALONGSIDE work is handled by the rungs above, because the
--      engine already knows how to walk to a mob it has chosen.
--   7. EQUIP BY STAT, after arriving. `.itemStat` names a BAR, not an item, and
--      the guide pairs it with the vendor that sells the thing that clears it --
--      so the walk has to happen first or the bot upgrades from an empty bag.
--
-- The world readers the newer rungs use are all OPTIONAL and all answer nil for
-- "could not read": w.itemStat(slot, statToken), w.equippedItem(slot),
-- w.bindLocation(). Absent readers cost accuracy, never a throw.
--
-- ANYTHING UNRECOGNISED IS "done", NOT "stuck". A route that refuses to advance
-- past a directive nobody taught it is a route that stops forever, and the
-- engine can always fall back to working the quest log.
-- The ids a quest gate is about. RXP keeps a LIST on isOnQuest/isNotOnQuest/
-- isQuestTurnedIn/isQuestAvailable and a single `questId` on isQuestComplete/
-- isQuestNotComplete, so both are read -- the old rung read only `questId`,
-- which no list-shaped gate has, so isQuestTurnedIn never once fired.
local function gateIds(d)
    if d.questIds then return d.questIds end
    if d.questId then return { d.questId } end
    return nil
end

-- WHY A GATE ONLY SKIPS ON A DEFINITE READING.
--
-- Every predicate here can answer nil, and on this build nil is the ordinary
-- answer for "the client would not tell me" -- a secret value, a quest the
-- client has not cached, a read inside a taint. A NIL IS A QUESTION, never a
-- definite negative, and the two directions cost very different things: not
-- skipping a step that should have been skipped costs one wasted walk, while
-- skipping a step that should have been done drops guide work on the floor
-- silently, which is the failure this whole file exists to avoid.
--
-- So each branch below requires the predicate to say `true` or `false` out
-- loud. FindPosition is conservative in the same direction and for the same
-- reason. Returns a reason string to skip on, or nil to let the step proceed.
--
-- A SECOND RETURN SAYS WHEN THE ANSWER WAS "COULD NOT READ". `nil` alone used
-- to mean both "the condition holds, carry on" and "I have no idea", and from
-- the outside those look the same: a step that ran. The second value is a
-- short note ("itemcount: item 5352 unreadable") that StepAction collects onto
-- the action as `gateUnknown`, so a step done on an unread condition can be
-- told from one done on a satisfied condition. It never changes the decision.

-- RXP's xp test, THREE-VALUED: true reached, false not reached, nil could not
-- read. Transcribed from functions.lua:3379-3386 -- see the long note above
-- xpReached, which is this function with nil folded into "reached".
local function xpTest(d, w)
    local lvl, xp = d.level, d.xp or 0
    if type(lvl) ~= "number" then return nil end
    if type(w.level) ~= "number" then return nil end
    local cur, max = w.xpNow, w.xpMax
    if xp < 0 then
        if w.level >= lvl then return true end
        if type(cur) ~= "number" or type(max) ~= "number" then return nil end
        return w.level == (lvl - 1) and cur >= (max + xp)
    end
    if w.level > lvl then return true end
    if w.level ~= lvl then return false end
    -- A bare level ("reach 22") is met by BEING that level; no xp read needed.
    if xp == 0 then return true end
    if type(cur) ~= "number" then return nil end
    if xp >= 1 then return cur >= xp end
    if type(max) ~= "number" then return nil end
    return cur >= (max * xp)
end

-- === `.xp <22,1` IS A CONDITION ON THE STEP, NOT A GRIND TARGET ==========
--
-- The second argument is `skipstep` (functions.lua:3295), and with it the
-- element is textOnly and can only ever SKIP the step (:3387-3407):
--
--   .xp <22,1   skip the step while BELOW level 22     (reverseLogic)
--   .xp 15,1    skip the step once AT level 15
--
-- 87 of the 233 uses in the Alliance Forever guides are this form, and all of
-- them were being read as "grind until": on the 20 steps shaped
-- `use itemcount itemStat xp` -- no goto, no service, nothing else to do --
-- the answer was `grind to level N`.
--
-- The plain form only skips while RXP's "XP step skipping" is on (:3343); the
-- `<` form ignores that switch. `w.xpStepSkipping` carries it. NIL MEANS ON:
-- that is RXP's default (SettingsPanel.lua:139) and the maxlevel gate above has
-- always assumed it, so only an explicit false turns the plain form off.
local function xpGate(d, w)
    local reverse = d.reverseLogic or (d.skipstep < 0)
    if not reverse and w.xpStepSkipping == false then return nil end
    local reached = xpTest(d, w)
    if reached == nil then
        return nil, "xp: the level or xp could not be read"
    end
    if reached == (not reverse) then
        if reverse then
            return ("below the guide's level %s for this step"):format(tostring(d.level))
        end
        return ("already at the guide's level %s cut-off for this step"):format(tostring(d.level))
    end
    return nil
end

-- RXP's reputation test, THREE-VALUED (functions.lua:3655-3685): true reached,
-- false not, nil could not read. w.reputation(faction) answers RXP's own
-- GetFactionInfoByID fields -- standing, bottom, top, earned -- or nil.
local function repReached(d, w)
    if not w.reputation then return nil end
    local standing, bottom, top, earned = w.reputation(d.faction)
    if type(standing) ~= "number" or type(bottom) ~= "number" or type(top) ~= "number"
        or type(earned) ~= "number" then return nil end
    local rv = d.repValue or 0
    local replength = top - bottom
    local relative = (earned < 0) and (replength + earned) or (earned - bottom)
    if rv < 0 then
        return standing >= d.standing or (standing == d.standing - 1 and earned >= top + rv)
    end
    if rv >= 1 then
        return standing > d.standing or (standing == d.standing and earned >= bottom + rv)
    end
    return standing > d.standing or (standing == d.standing and relative >= replength * rv)
end
RXP._RepReached = repReached

local function gateReason(d, w)
    local g = d.gate

    -- === reputation, the skip form (RXP-06)   functions.lua:3686-3692 =====
    -- RXP marks the step completed when (reached == operator). `576,neutral,<0,1`
    -- (operator false) therefore skips while BELOW neutral. Unread -> the step.
    if g == "reputation" then
        local reached = repReached(d, w)
        if reached == nil then
            return nil, ("reputation: faction %s could not be read"):format(tostring(d.faction))
        end
        if reached == d.operator then
            return ("the reputation condition for faction %d is not this step's"):format(d.faction)
        end
        return nil
    end

    -- === istrained (RXP-07)   functions.lua:4055-4061 ======================
    -- The STEP completes once ANY listed spell is known. Only a definite true
    -- skips; false or unread does the step (the trainer visit).
    if g == "istrained" then
        if not (d.spellIds and w.knowsSpell) then return nil, "istrained: no spell or no spell reader" end
        local unread = false
        for i = 1, #d.spellIds do
            local k = w.knowsSpell(d.spellIds[i])
            if k == true then
                return ("spell %d is already known"):format(d.spellIds[i])
            elseif k == nil then unread = true end
        end
        if unread then return nil, "istrained: a spell could not be read" end
        return nil
    end

    -- === showwhiledead (RXP-08)   functions.lua:8552-8557 ==================
    -- RXP completes the step whenever the player is NOT dead or a ghost. Only a
    -- definite "alive" skips; unread does the step.
    if g == "showwhiledead" then
        local dead = w.isDead
        if type(dead) == "function" then dead = dead() end
        if dead == false then return "a step for while dead, and we are alive" end
        if dead == nil then return nil, "showwhiledead: dead or alive could not be read" end
        return nil
    end

    -- THE GRIND FORM IS NOT A GATE. It is "grind until", and it has its own
    -- rung below -- see xpReached. Left here answering nil so a grind target
    -- can never skip a step on its own; the rung decides whether to grind or
    -- move on. The SKIP form is a gate and nothing else: see xpGate.
    if g == "xp" then
        if d.skipstep then return xpGate(d, w) end
        return nil
    end

    -- === itemcount   functions.lua:6181-6208 =============================
    --
    -- RXP sums GetItemCount over every id, and skips the step unless
    --   (eq and count == total) or (count * op > total * op)
    --     or (not eq and op == 0 and count >= total)
    -- holds. So `.itemcount 5352,1` is "only with one in the bags" and
    -- `.itemcount 1179,<1` is "only without one".
    --
    -- Measured live 2026-10-07 on 16-19 Darkshore, step 27 -- "Use the [Book:
    -- The Powers Below] to start the quest", accept 968 / use 5352 /
    -- itemcount 5352,1 -- with none in the bags: RXP skips it, and this file
    -- answered `accept` for a step with no giver, no goto and no item.
    --
    -- EVERY id has to be read. One unreadable count makes the sum a guess, and
    -- the sum decides in both directions.
    if g == "itemcount" then
        if not (d.ids and d.total) then return nil, "itemcount: no item id or threshold on the element" end
        if not w.itemCount then return nil, "itemcount: no item-count reader" end
        local count = 0
        for i = 1, #d.ids do
            local n = w.itemCount(d.ids[i], d.bank)
            if type(n) ~= "number" then
                return nil, ("itemcount: item %s could not be counted"):format(tostring(d.ids[i]))
            end
            count = count + n
        end
        local op, total = d.op or 0, d.total
        local pass = (d.eq and count == total) or (count * op > total * op)
            or (not d.eq and op == 0 and count >= total)
        if not pass then
            if op < 0 then
                return "already have the item this step is for"
            end
            return "do not have the item this step needs"
        end
        return nil
    end

    -- === money   functions.lua:3817-3827 =================================
    --
    --   if money >= element.money then completed = greaterThan
    --   else completed = not greaterThan
    --
    -- so `.money >0.50` skips the step once we HAVE fifty silver and
    -- `.money <0.01` skips it while we do NOT. Net worth (useNetWorth) is
    -- RXP's inventory manager's figure; ours is cash + the vendor value of the
    -- bags (w.vendorValue, see moneyHeld), and with no bag reader it stays
    -- unread.
    if g == "money" then
        if type(d.money) ~= "number" or d.greaterThan == nil then
            return nil, "money: no amount or direction on the element"
        end
        local have = w.money
        if d.netWorth then
            -- EXACT only: a sum that skipped an unreadable price is a lower
            -- bound, and a lower bound can wrongly skip the `<` form.
            local bag, exact
            if w.vendorValue then bag, exact = w.vendorValue() end
            if type(bag) ~= "number" or exact == false or type(have) ~= "number" then
                return nil, "money: the test is on net worth, which could not be read"
            end
            have = have + bag
        end
        if type(have) ~= "number" then return nil, "money: could not be read" end
        local completed
        if have >= d.money then completed = d.greaterThan
        else completed = not d.greaterThan end
        if completed then
            if d.greaterThan then return "already have the money this step is waiting for" end
            return "cannot afford what this step buys"
        end
        return nil
    end

    -- === skill   functions.lua:3438-3482 =================================
    --
    -- Only with skipstep is this a condition (173 of 180); without it the
    -- element is "train until" and RXP waits on it. `level >= element.level`
    -- compared with `not reverseLogic`, and RXP's own value for a skill the
    -- character does not have is -1 (RXPGuides.lua:489) -- a definite reading,
    -- which is why the reader may answer it. nil is "could not read", and RXP
    -- itself returns without an opinion there (:3443).
    --
    -- The riding/mount special case (:3449) is gameVersion >= 30000 only.
    if g == "skill" then
        if not d.skipstep then return nil end
        if not (d.skill and type(d.level) == "number") then
            return nil, "skill: no skill name or threshold on the element"
        end
        if not w.skillLevel then return nil, "skill: no skill reader" end
        local have = w.skillLevel(d.skill, d.useMax)
        if type(have) ~= "number" then
            return nil, ("skill: %s could not be read"):format(d.skill)
        end
        if (have >= d.level) == (not d.reverseLogic) then
            if d.reverseLogic then
                return ("%s is below the %d this step needs"):format(d.skill, d.level)
            end
            return ("%s is already %d or more"):format(d.skill, d.level)
        end
        return nil
    end

    -- === zoneskip   functions.lua:4720-4731 ==============================
    --
    -- Skip when the player's map is one of the listed ones; `reverse` (flag
    -- bit 0) skips when it is NOT. RXP returns without an opinion when the
    -- client has no map for the player (:4722).
    if g == "zoneskip" then
        if not d.maps then return nil, "zoneskip: no map on the element" end
        if type(w.mapId) ~= "number" then return nil, "zoneskip: the map could not be read" end
        local inOne = false
        for i = 1, #d.maps do
            if d.maps[i] == w.mapId then inOne = true end
        end
        if inOne == (not d.reverse) then
            if d.reverse then return "not in the zone this step is for" end
            return "already in the zone this step leads to"
        end
        return nil
    end

    -- === subzoneskip   functions.lua:4608-4624 ===========================
    --
    -- The same against NAMES: the element's area name is compared with BOTH
    -- GetZoneText() and GetSubZoneText(). Flag bit 1 (0x2) adds "and the client
    -- has no map here" -- a dungeon test this layer cannot tell from a failed
    -- read, so it is left undecided.
    --
    -- An EMPTY subzone is a reading (open country has none). One text
    -- unreadable is only undecided when the other did not already match.
    if g == "subzoneskip" then
        if not d.area then return nil, "subzoneskip: no area on the element" end
        if d.flags and d.flags % 4 >= 2 then
            return nil, "subzoneskip: the no-map flag is not decidable here"
        end
        local z, s = w.zoneText, w.subZoneText
        local zOk, sOk = type(z) == "string", type(s) == "string"
        local hit = (zOk and z == d.area) or (sOk and s == d.area) or false
        if not hit and not (zOk and sOk) then
            return nil, "subzoneskip: the zone text could not be read"
        end
        if hit == (not d.reverse) then
            if d.reverse then return "not in the area this step is for" end
            return "already in the area this step leads to"
        end
        return nil
    end

    -- === bronzetube   functions.lua:5533-5547 ============================
    --
    --   total = IsQuestTurnedIn(174) and 0 or 1
    --   if (GetItemCount(4371) >= total) == not rev then skip
    --
    -- i.e. "buy a Bronze Tube" is skipped once one is held, or once the quest
    -- that wants it is handed in.
    if g == "bronzetube" then
        if not w.itemCount then return nil, "bronzetube: no item-count reader" end
        local count = w.itemCount(4371, false)
        if type(count) ~= "number" then return nil, "bronzetube: item 4371 could not be counted" end
        local done = w.isTurnedIn(174)
        if done ~= true and done ~= false then
            return nil, "bronzetube: quest 174 could not be read"
        end
        local total = done and 0 or 1
        if (count >= total) == (not d.rev) then
            return "the Bronze Tube this step is about is already dealt with"
        end
        return nil
    end

    -- functions.lua:5917 -- `level > element.level`, STRICTLY greater. So
    -- `.maxlevel 9` still performs the step AT level 9 and skips it from 10 on.
    -- Reading that as >= would drop the last level's worth of every gated step.
    if g == "maxlevel" then
        -- TYPE-CHECKED, not merely truthy. `w.level and w.level > d.level` threw
        -- "attempt to compare number with string" the moment the level arrived
        -- as anything but a number -- found by a test asserting the nil case,
        -- which passed, sitting next to one asserting a junk case, which did
        -- not. The engine's _routeWorld launders it through AA.UnwrapNum so in
        -- practice it is a number or nil, but this is the PURE layer and a pure
        -- function that throws on bad input takes the whole tick with it.
        --
        -- Unreadable therefore DOES THE STEP. Skipping is destructive -- the
        -- step is gone and its content with it -- while doing one we did not
        -- need costs seconds.
        if type(d.level) == "number" and type(w.level) == "number"
            and w.level > d.level then
            return ("past the guide's level %d cut-off"):format(d.level)
        end
        return nil
    end

    -- The equipped item already clears the bar the guide set, so the step that
    -- would have replaced it is not wanted. functions.lua:7360: RXP marks the
    -- step complete when the comparison does NOT hold, and returns without an
    -- opinion when the stat cannot be read at all (:7344) -- copied exactly.
    if g == "itemStat" then
        if not (w.itemStat and d.slot and d.stat and d.value) then return nil end
        local got = w.itemStat(d.slot, d.stat)
        if type(got) ~= "number" then return nil end
        got = round1(got)
        local holds
        if d.op == "<" then holds = got < d.value
        elseif d.op == ">" then holds = got > d.value
        else holds = got == d.value end
        if not holds then
            return ("the item in slot %d already clears the guide's bar"):format(d.slot)
        end
        return nil
    end

    -- === cooldown   functions.lua:6294-6377 ==============================
    --
    --   target = (start + duration) - remaining
    --   if GetTime() * operator < target * operator then step.completed = true
    --
    -- i.e. with ">" (operator 1) the step is skipped while MORE than
    -- `remaining` seconds are left, and with "<" (-1) while LESS are. The
    -- guides use it on the hearthstone: `.hs` beside `.cooldown item,6948,>0`
    -- is "hearth, unless it is on cooldown" (24 of the 72 `.hs` steps), and
    -- `<0` marks the walk-instead step that follows it. RXP floors the
    -- threshold at two seconds at parse (:6312), so that is what arrives.
    --
    -- w.cooldownLeft(kind, id) answers seconds left, 0 for ready, nil for
    -- "cannot read" -- and nil is no verdict, as RXP's own early return is
    -- (:6353). The shaman rule (:6358, Astral Recall stands in for the stone)
    -- is not applied: it can only make RXP skip LESS often, never more.
    if g == "cooldown" then
        if not (d.id and d.cooldownType and type(d.seconds) == "number") then
            return nil, "cooldown: nothing to test on the element"
        end
        if not w.cooldownLeft then return nil, "cooldown: no cooldown reader" end
        local left = w.cooldownLeft(d.cooldownType, d.id)
        if type(left) ~= "number" then
            return nil, ("cooldown: %s %d could not be read"):format(d.cooldownType, d.id)
        end
        if d.operator == "<" then
            if left < d.seconds then return "its cooldown is over -- this step is for when it is not" end
        elseif left > d.seconds then
            return ("on cooldown for another %d s"):format(left)
        end
        return nil
    end

    local ids = gateIds(d)
    if not ids then return nil end

    -- One RXP function serves both of these: isQuestAvailable is isQuestTurnedIn
    -- with reverse set (functions.lua:4452). Turned in => skip when NONE of the
    -- ids is in; available => skip when EVERY id is already in.
    if g == "isQuestTurnedIn" or g == "isQuestAvailable" then
        local allIn, allOut = true, true
        for i = 1, #ids do
            local v = w.isTurnedIn(ids[i])
            if v ~= true then allIn = false end
            if v ~= false then allOut = false end
        end
        if g == "isQuestTurnedIn" and allOut then
            return "a quest it depends on is not turned in"
        end
        if g == "isQuestAvailable" and allIn then
            return "the quest it offers is already turned in"
        end
        return nil
    end

    -- functions.lua:4338 / :4381. onQuest is an OR across the ids, so the plain
    -- form skips only when every one of them is definitely not in the log, and
    -- the inverse skips as soon as any one of them definitely is.
    if g == "isOnQuest" or g == "isNotOnQuest" then
        local anyOn, allOff = false, true
        for i = 1, #ids do
            local v = w.hasQuest(ids[i])
            if v == true then anyOn = true end
            if v ~= false then allOff = false end
        end
        if g == "isOnQuest" and allOff then
            return "not on the quest this step is for"
        end
        if g == "isNotOnQuest" and anyOn then
            return "already on the quest this step excludes"
        end
        return nil
    end

    -- functions.lua:4321 -- "complete" here means IsOnQuest AND IsQuestComplete,
    -- i.e. in the log with every objective done and ready to hand in. Neither
    -- half alone is the answer, so `ready` stays nil until one of them is read.
    if g == "isQuestComplete" or g == "isQuestNotComplete" then
        local qid = ids[1]
        local have, done = w.hasQuest(qid), w.isComplete(qid)
        local ready
        if have == true and done == true then ready = true
        elseif have == false or done == false then ready = false end
        if g == "isQuestComplete" and ready == false then
            return "the quest it depends on is not ready to hand in"
        end
        if g == "isQuestNotComplete" and ready == true then
            return "the quest it depends on is already finished"
        end
        return nil
    end

    return nil
end

-- === A STEP CAN WANT THE SAME THING TWICE ================================
--
-- Every rung below used to ask RXP.First for its directive, which answers with
-- the FIRST of a kind and hides the rest. A step that accepts two quests, or
-- hands in two, or collects two items therefore did ONE of them and reported
-- itself finished.
--
-- Measured on the captured 06-11 Dun Morogh guide, 153 steps: 18 of them carry
-- more than one directive of a kind -- 6 accept, 6 collect, 4 complete, 2
-- turnin. Twelve percent of the guide was quietly losing work.
--
-- Caught live on 2026-09-28 in 01-06 Shadowglen, step 4:
--
--   accept[4495 A Good Friend]  target[Dirania Silvershine]  goto
--   accept[458 The Woodland Protector]  goto  target[Melithar Staghelm]
--
-- 4495 had been accepted and turned in, so the accept rung looked at it, found
-- nothing to do, and fell through to travel -- then declared the step done on
-- arrival. Quest 458 read inLog=nil flaggedCompleted=false: never picked up.
-- The owner reported it as "accept the woodland protector has not been picked
-- up", and it was invisible to every rung.
local function each(step, kind)
    local out = {}
    if type(step) ~= "table" or type(step.directives) ~= "table" then return out end
    for i = 1, #step.directives do
        local d = step.directives[i]
        if d.kind == kind then out[#out + 1] = { d = d, at = i } end
    end
    return out
end


-- WHICH NPC a directive means, when the step names several.
--
-- RXP lists a step in the order it wants it done, and the `target` it writes
-- AFTER a directive is the NPC for that directive. Step 4 above is the proof:
-- 4495's giver is Dirania, 458's is Melithar, and taking the step's first
-- target for both -- which is what the accept rung did -- sends the bot to
-- Dirania for a quest she does not offer.
--
-- Falling back to the step's first target when nothing follows is not a guess
-- either: on every measured step where the accepts come last (9, 10 and 7 of
-- Shadowglen: "Talk to Tarindrella / turn in / accept / accept") there is one
-- NPC for the whole step, named once, before them.
-- WHERE that NPC is, by the same forward scan and for the same reason. Measured
-- off the live client, step 4 of 01-06 Shadowglen, element by element:
--
--   2 accept 4495   3 target[Dirania Silvershine]   4 goto 10407,714
--   5 accept 458    6 goto 10390,763                7 target[Melithar Staghelm]
--
-- Two destinations fifty yards apart, one per accept -- and note the pair comes
-- in either order, target-then-goto for the first and goto-then-target for the
-- second, which is why each is scanned for independently rather than read as a
-- fixed triple. Taking the step's FIRST goto for both walks to Dirania for a
-- quest only Melithar offers, and then stands there.
-- === "GRIND UNTIL X" IS AN INSTRUCTION, NOT A GATE =======================
--
-- Owner, 2026-09-28: "'Grind till X' means just grind kill mobs, attack all
-- mobs that give xp lol".
--
-- It was being read as a gate that could only ever SKIP, so a step reading
-- "Grind until you are 610xp away from level 4 (790/1400)" did no grinding: it
-- fell through to the step's goto, walked there, called itself finished, and
-- the next step dragged the character away again. That is the flicking.
--
-- THE TEST IS RXP'S OWN, TRANSCRIBED FROM THEIR SOURCE rather than reasoned
-- out -- RXPGuides/functions.lua:3371-3376, the condition that calls
-- SetElementComplete:
--
--   (xp <  0 and (level >= element.level
--                 or (level == element.level - 1 and currentXP >= maxXP + xp)))
--   or (xp >= 1 and (level >  element.level
--                 or (element.level == level and currentXP >= xp)))
--   or (xp >= 0 and xp < 1 and (level > element.level
--                 or (element.level == level and currentXP >= maxXP * xp)))
--
-- The three forms are the three spellings their parser accepts (:3300-3313):
-- a NEGATIVE xp is "this many short of level N", a value of ONE OR MORE is an
-- absolute "this far into level N", and a FRACTION is a percentage of the bar.
-- A bare `.xp 4` parses to xp = 0 and means "grind to level 4", which lands in
-- the third branch with a threshold of zero -- i.e. simply reaching the level.
--
-- UNREADABLE MEANS DONE, DELIBERATELY. Every other unknown in this file leans
-- toward doing the work, because skipping loses it. This one leans the other
-- way: a grind has no completion state of its own to come back to, so treating
-- "I cannot read your xp" as "keep killing" is an instruction to grind
-- FOREVER. Moving on costs a level of pace; the alternative costs the run.
-- How far a grind step may wander from its own point before it is walked back.
--
-- Not a tuning knob so much as the difference between two meanings of a goto:
-- an arrival tolerance (stand here) and an AREA (work around here). 60 yards is
-- the span a pull and a chase actually cover -- the mobs in the measured case
-- sat 8-12 yards out and moved -- while still being far short of the distance
-- between one guide step's point and the next, so the leash cannot quietly
-- carry the character into the following step's ground.
local GRIND_LEASH_YD = 60

local function xpReached(d, w)
    -- xpTest with "could not read" folded into "reached" -- the deliberate
    -- lean described above. Only a definite `false` keeps a grind going.
    return xpTest(d, w) ~= false
end

-- A GRIND TARGET, as opposed to the skip form of the same directive. Every
-- rung that treats an xp element as "grind until" asks this, so `.xp <22,1`
-- can never start a grind, hold a leash or stand a kill rung aside.
local function isGrind(s)
    return s.kind == "gate" and s.gate == "xp" and not s.skipstep
end

-- NOTHING AFTER IT: THE LAST GOTO BEFORE IT (2026-10-20, 06-12 Mulgore step
-- 53, The Longwalkers). `goto 20 / goto 20 / goto / "Talk to Perith
-- Stormhoof" / accept / target`: the first two are the way INTO Palemane
-- Rock's cave, the third is where Perith stands. Taking the step's FIRST goto
-- put the giver at the cave mouth; the escort gate stood there for ever
-- reading "not here". The goto nearest before the directive is where you are
-- when RXP says to do it.
local function gotoFor(step, at)
    local ds = step.directives
    for i = at + 1, #ds do
        local k = ds[i].kind
        if (k == "goto" or k == "waypoint") and ds[i].wx and ds[i].wy then
            return ds[i]
        end
    end
    for i = math.min(at - 1, #ds), 1, -1 do
        local k = ds[i].kind
        if (k == "goto" or k == "waypoint") and ds[i].wx and ds[i].wy then
            return ds[i]
        end
    end
    return RXP.First(step, "goto") or RXP.First(step, "waypoint")
end

-- === TARGETS LISTED TOGETHER AT THE END PAIR WITH THE GOTOS, IN ORDER ======
--
-- Live 2026-10-19, 01-06 Durotar step 29 "Talk to Shikrik and Canaga":
--
--   train 8042 / goto Shikrik / accept 1516 / goto Canaga / target / target
--
-- Here the NPC of a directive is the GOTO that follows it, and the targets
-- come afterwards in the same order (target 1 = goto 1's NPC). "The first
-- target after it" named Shikrik for the accept -- he does not offer Call of
-- Earth, and the bot opened and closed his gossip for ever. So: when the
-- scan forward meets a goto BEFORE any target, and the step carries exactly
-- as many gotos as targets, the n-th goto's NPC is the n-th target. Shadowglen
-- step 4 (target/goto interleaved, 9c) pairs the same either way.
local function targetFor(step, at)
    local ds = step.directives
    local gotoAt
    for i = at + 1, #ds do
        local k = ds[i].kind
        if k == "target" then
            if ds[i].names and ds[i].names[1] then return ds[i] end
        elseif k == "goto" and ds[i].wx and ds[i].wy then
            gotoAt = i
            break
        end
    end
    if gotoAt then
        local gotos, targets, nth = 0, {}, nil
        for i = 1, #ds do
            local d = ds[i]
            if d.kind == "goto" and d.wx and d.wy then
                gotos = gotos + 1
                if i == gotoAt then nth = gotos end
            elseif d.kind == "target" and d.names and d.names[1] then
                targets[#targets + 1] = d
            end
        end
        if nth and gotos == #targets and gotos > 1 then return targets[nth] end
        for i = gotoAt + 1, #ds do
            if ds[i].kind == "target" and ds[i].names and ds[i].names[1] then return ds[i] end
        end
    end
    local t = RXP.First(step, "target")
    return (t and t.names and t.names[1]) and t or nil
end

-- A directive that carries its NPC's id (Polestar: turnin/accept npcId=3188) takes
-- the target whose ids contain it; only an id-less directive (or an id no target
-- carries) falls back to the positional guess. One Polestar chunk lists several
-- NPCs (Vornal + Gadrin), and the guess handed the 805 hand-in to Vornal.
local function giverFor(step, at, npcId)
    local nid = tonumber(npcId)
    if nid then
        for _, t in ipairs(step.directives) do
            if t.kind == "target" and type(t.ids) == "table" and t.names and t.names[1] then
                for _, id in ipairs(t.ids) do
                    if tonumber(id) == nid then return t.names[1] end
                end
            end
        end
    end
    local t = targetFor(step, at)
    return t and t.names[1] or nil
end

-- Every NPC the step names, `first` leading: the other givers to ask when the
-- paired one turns out to offer nothing (QuestEngine's accept arm).
local function giversFor(step, first)
    local out, seen = {}, {}
    if first then out[1], seen[first] = first, true end
    for _, d in ipairs(step.directives) do
        if d.kind == "target" and d.names then
            for _, n in ipairs(d.names) do
                if not seen[n] then seen[n] = true; out[#out + 1] = n end
            end
        end
    end
    return out
end

-- Published for AA.QuestBook, which records WHO gives and takes each quest
-- by the same pairing rules the accept rung uses (not a second copy of them).
RXP.GiverFor, RXP.GiversFor, RXP.GotoFor = giverFor, giversFor, gotoFor

-- === IS THIS A STEP THAT BUYS SOMETHING? (2026-10-19) ======================
--
-- Owner: "we didn't buy mining pick from Norzsh, there is a step to buy a
-- pickaxe, this is never purchased". Forever/Horde-01-12_Durotar.lua:337:
--
--   .goto ... >>Talk to Norzsh  >>|cRXP_BUY_Buy a|r [Mining Pick] from him
--   .train 2575 >> Train [Mining]
--   .collect 2901,1,792,1 --Mining Pick (1)
--   .target Norzsh
--
-- No `.vendor` on it, so the shopping list (below, rung 5) was never built.
-- Worse, the collect carries quest 792 -- which in RXP's grammar is NOT "the
-- quest that wants this item" but "stop asking once 792 is turned in"
-- (functions.lua:2982-3001, `.collect itemId,qty,questId,objFlags`) -- so with
-- 792 in the log rung 3 read it as an OBJECTIVE and sent the bot off to work
-- Vile Familiars "for a Mining Pick".
--
-- A step buys when it has `.vendor`, or when it names an NPC (`.target`) AND
-- the guide's own text says Buy -- RXP colours it with its BUY code (resolved
-- FF0E8312, Themes.lua:115; `step.buy` is read off the raw text by
-- NormaliseStep) and the plain text reads "Buy a [Mining Pick] from him".
local function buysHere(step)
    if RXP.First(step, "vendor") then return true end
    if not RXP.First(step, "target") then
        -- NO `.target`, BUT THE GUIDE COLOURS IT A PURCHASE FROM A NAMED NPC
        -- (2026-10-19, 06-10 Durotar step 10: `.collect 2495,1,786,1` "Buy a
        -- Walking Stick from Trayexir"). Read as a quest objective, the work
        -- rung hunted "Walking Stick" round quest 786's camp. Both signals are
        -- RXP's own colours: BUY on the text, FRIENDLY on the seller.
        if step.buy == true and type(step.friendlyNames) == "table" and step.friendlyNames[1]
            and not (type(step.text) == "string" and step.text:find("[Aa]uction")) then
            return true
        end
        return false
    end
    local t = step.text
    -- An AUCTIONEER is not a merchant: "Talk to an Ironforge Auctioneer / Buy
    -- [Chunks of Boar Meat]" (06-11 Dun Morogh steps 133-134) is the auction
    -- house, which no merchant errand can work. Left to the player, as before.
    if type(t) == "string" and t:find("[Aa]uction") then return false end
    local tg = RXP.First(step, "target")
    for i = 1, #(tg.names or {}) do
        if type(tg.names[i]) == "string" and tg.names[i]:find("[Aa]uction") then return false end
    end
    if step.buy == true then return true end
    return type(t) == "string" and t:find("%f[%a][Bb]uy%f[%A]") ~= nil
end

-- Published: the engine goes back for a purchase RXP passed (_noteSkippedBuys).
RXP.IsBuyStep = function(step)
    if type(step) ~= "table" or type(step.directives) ~= "table" then return false end
    return buysHere(step)
end

-- What a buying step still wants: the collects the bags are short of. Only
-- what is short; an unreadable count is a question and is bought for (the
-- buyer re-counts at the window and buys nothing when it is there). A collect
-- whose quest is already turned in is finished -- RXP's own default for that
-- element ("By default, the element will complete itself if the quest ID
-- provided is turned in", functions.lua:2994).
local function shoppingList(step, w)
    local buy, names = nil, {}
    for i = 1, #step.directives do
        local c = step.directives[i]
        if c.kind == "collect" and type(c.itemId) == "number"
            and not (c.questId and w.isTurnedIn(c.questId) == true) then
            local want = c.qty or 1
            local have = w.itemCount and w.itemCount(c.itemId, false)
            if type(have) ~= "number" or have < want then
                buy = buy or {}
                buy[#buy + 1] = { itemId = c.itemId, name = c.itemName, qty = want }
                names[#names + 1] = c.itemName or ("item " .. c.itemId)
            end
        end
    end
    return buy, names
end

-- === "LOOT THEM UNTIL YOU HAVE 10 COPPER" IS A KILL WITH AN END (2026-10-19)
--
-- Owner: "the second task we get from RXP is to kill boars until we have
-- enough items to sell for 10 copper ... right now we are endlessly fighting
-- boars". Forever/Horde-01-12_Durotar.lua:24-32: `#completewith next` /
-- goto / `.mob Mottled Boar` / `.money >0.01`, text "Loot them until you have
-- 10 copper worth of vendor items". The mob rung answered kill and nothing
-- ever ended it. Measured live: 6 Splintered Tusk @6c + 6 Ruined Pelt @5c =
-- 66c in the bags, 0 cash, still fighting.
--
-- In RXP the `.money` element is NOT the goal -- it is a cash test that
-- COMPLETES the step once that much is in hand (functions.lua:3817-3827), i.e.
-- after the vendor visit. And `.money >0.01` is 100 copper, while the text says
-- 10: the guide's text is the instruction for THIS class (the step carries one
-- line per class, already filtered by RXP) and the element is one shared skip.
-- So the GOAL is the amount the text names when it names one, else the
-- element's. It is met by cash + the vendor value of the bags -- RXP's own
-- "worth of vendor items" (w.vendorValue: a LOWER bound when a price could not
-- be read, which can only keep us killing longer, never stop us early).
--
-- NOT RXP's element.completed: GuideWindow.lua:1316-1319 sets it true on
-- every textOnly element the moment the step is drawn (measured: completed=
-- true with 0 cash against 100). A UI tick, not a verdict.
--
-- Only the ">" form is a goal; "<" is a condition (rung 1). Returns
-- met, have, want -- met is nil when nothing could be read (a question:
-- the kill goes on).
local function lootGoal(step, d, w)
    local want = d.money
    local t = step.text
    if type(t) == "string" then
        local n, unit = t:match("[Uu]ntil you have (%d+) (%a+)")
        local mult = unit and ({ copper = 1, silver = 100, gold = 10000 })[unit:lower()]
        if mult then want = tonumber(n) * mult end
    end
    if type(want) ~= "number" then return nil end
    local cash = type(w.money) == "number" and w.money or nil
    local bag
    if w.vendorValue then bag = w.vendorValue() end
    if type(bag) ~= "number" then bag = nil end
    if cash == nil and bag == nil then return nil, nil, want end
    local have = (cash or 0) + (bag or 0)
    return have >= want, have, want
end

-- === HELPERS FOR THE RUNGS ADDED 2026-10-22 (RXP fix backlog, Wave 2) =====

-- Does the step name an auction house -- in its text, or an NPC called an
-- Auctioneer (`.target` or a FRIENDLY-coloured name)?
function RXP._IsAuctionStep(step)
    if type(step.text) == "string" and step.text:find("[Aa]uction") then return true end
    for _, list in ipairs({ RXP.Names(step, "target") or {}, step.friendlyNames or {} }) do
        for _, n in ipairs(list) do
            if type(n) == "string" and n:find("[Aa]uction") then return true end
        end
    end
    return false
end

-- Never offered for destruction, whatever the guide says (owner decision O-2):
-- `.destroy 6948 >> Delete the [Hearthstone]` x10 in the Forever guides, and
-- the stone is the bot's travel tool (the `.hs` rung).
RXP.DESTROY_DENY = { [6948] = true }

-- Every `.aura` on the step where RXP wants it? true when each one DEFINITELY
-- is (present, or gone for a reverse one), false when one definitely is not,
-- nil when any could not be read or the step has none. w.hasAura(unit, id)
-- answers true / false / nil (in combat an aura read THROWS: [CBAPI-1]).
function RXP._AuraState(step, w)
    local any, all = false, true
    for _, d in ipairs(step.directives or {}) do
        if d.kind == "aura" and d.spellId then
            any = true
            local has = w.hasAura and w.hasAura(d.unit or "player", d.spellId)
            if has == nil then return nil end
            if has == d.reverse then all = false end
        end
    end
    if not any then return nil end
    return all
end

-- The weapon slot a stone / oil / poison goes on (RXP-19): from the guide's
-- own words, never guessed. nil when the use is not on a weapon.
function RXP._WeaponSlot(step, cd)
    local t = ((cd and cd.text) or "") .. " " .. (step.text or "")
    local l = t:lower()
    if l:find("on your weapons", 1, true) or l:find("to your weapons", 1, true) then
        return 16, { 16, 17 }
    end
    if l:find("off%-hand") and (l:find("weapon", 1, true)) then return 17, nil end
    if l:find("on your current weapon", 1, true) or l:find("on your weapon", 1, true)
        or l:find("to your weapon", 1, true) or l:find("to your [fishing pole]", 1, true)
        or l:find("to your fishing pole", 1, true) then
        return 16, nil
    end
    return nil, nil
end

-- === RXP-13: THE SPELLS THE BOT MAY CAST FOR THE GUIDE ===================
--
-- An ALLOW-LIST BY PURPOSE: anything else a guide says to cast stays `done`,
-- as before. Travel: the Mage teleports (3561 Stormwind, 3562 Ironforge, 3563
-- Undercity, 3565 Darnassus, 3566 Thunder Bluff, 3567 Orgrimmar), Teleport:
-- Moonglade 18960, and the Forever Skyborne travel spells 1259416 / 1259705 /
-- 1259686; pets: the Warlock summons 688 / 697 / 712 / 691; self-buffs: 168
-- Frost Armor, 1459 Arcane Intellect, 6117 Mage Armor; utility: 818 Basic
-- Campfire, 2580 Find Minerals, 2383 Find Herbs. The teleports need a Rune of
-- Teleportation (17031); a DEFINITE empty bag stops them (owner O-7: runes
-- are allowed, cheap, only while RXP waits on the cast).
RXP.CAST_ALLOW = {
    [3561] = "travel", [3562] = "travel", [3563] = "travel", [3565] = "travel",
    [3566] = "travel", [3567] = "travel", [18960] = "travel",
    [1259416] = "travel", [1259705] = "travel", [1259686] = "travel",
    [688] = "pet", [697] = "pet", [712] = "pet", [691] = "pet",
    [168] = "buff", [1459] = "buff", [6117] = "buff",
    [818] = "utility", [2580] = "utility", [2383] = "utility",
}
RXP.CAST_REAGENT = { [3561] = 17031, [3562] = 17031, [3563] = 17031, [3565] = 17031,
                     [3566] = 17031, [3567] = 17031,
                     -- Voidwalker / Succubus / Felhunter cost a Soul Shard; the Imp does not.
                     [697] = 6265, [712] = 6265, [691] = 6265 }

-- Is the step's zone target DEFINITELY not reached? For a cast RXP does not
-- wait on (a textOnly `.cast`, a `.usespell` / `.macro` button): the step's
-- `.zone` map, or its `.zoneskip` maps, against the player's map.
local function zoneUnreached(step, w)
    if type(w.mapId) ~= "number" then return false end
    for _, d in ipairs(step.directives) do
        if d.kind == "zone" and d.map then
            if d.map ~= w.mapId then return true end
        elseif d.kind == "gate" and d.gate == "zoneskip" and d.maps and not d.reverse then
            local inOne = false
            for i = 1, #d.maps do if d.maps[i] == w.mapId then inOne = true end end
            if not inOne then return true end
        end
    end
    return false
end

function RXP._CastFor(step, w, notes)
    if RXP.First(step, "use") then return nil end        -- rung 8's shape
    if not w.knowsSpell then return nil end
    local waiting = w.waitingOn and w.waitingOn(step.index)
    local castWaited
    if type(waiting) == "table" then
        castWaited = false
        for i = 1, #waiting do if waiting[i] == "cast" then castWaited = true end end
    end
    local cands = {}
    for _, d in ipairs(step.directives) do
        if d.kind == "cast" and type(d.ids) == "table" and (d.unit == nil or d.unit == "player") then
            for _, id in ipairs(d.ids) do cands[#cands + 1] = { id = id, button = d.textOnly } end
        elseif (d.kind == "usespell" or d.kind == "macro") and type(d.spellIds) == "table" then
            for _, id in ipairs(d.spellIds) do cands[#cands + 1] = { id = id, button = true } end
        end
    end
    for _, c in ipairs(cands) do
        local purpose = RXP.CAST_ALLOW[c.id]
        if purpose and w.knowsSpell(c.id) == true then
            local open
            if c.button then
                open = zoneUnreached(step, w)
            elseif castWaited ~= nil then
                open = castWaited
            else
                -- RXP's state unread: never a teleport on a guess; a summon or
                -- a buff RXP may already have had costs one cast -- but never
                -- one that spends a reagent (a Soul Shard) on a nil.
                open = purpose ~= "travel" and not RXP.CAST_REAGENT[c.id]
                notes[#notes + 1] = "cast: RestedXP's own state could not be read"
            end
            local blocked
            if open and w.inCombat == true then blocked = true end
            if open and w.cooldownLeft then
                local left = w.cooldownLeft("spell", c.id)
                if type(left) == "number" and left > 0 then blocked = true end
            end
            local reagent = RXP.CAST_REAGENT[c.id]
            if open and reagent and w.itemCount and w.itemCount(reagent) == 0 then blocked = true end
            if open and not blocked then
                return { action = "cast", spellId = c.id, spellIds = { c.id }, unit = "player",
                         purpose = purpose, reagent = reagent,
                         why = ("cast spell %d (%s), as the guide says"):format(c.id, purpose) }
            end
        end
    end
    return nil
end

-- How many of a collect the step still wants: `qty`, or for the Blasted Lands
-- checklist the sum over the quests not definitely handed in.
local function collectWant(c, w)
    if type(c.blQuests) == "table" then
        local n = 0
        for q, k in pairs(c.blQuests) do
            if w.isTurnedIn(q) ~= true then n = n + k end
        end
        return n
    end
    return c.qty or 1
end

-- === RXP-20: CRAFT WHAT THE STEP COLLECTS ================================
-- `.usespell 2018` beside `.collect 2862,5` (Alliance-1-13_Human.lua:1189-1205,
-- "Blacksmith the Rough Stones into Rough Sharpening Stones"). The PRODUCT is
-- the collect whose item no `.itemcount` on the step lists (those are the
-- ingredients). `recipeSpellId` is the guide's id -- often the PROFESSION's own
-- spell (2018 Blacksmithing, 2550 Cooking), which the craft arm opens and in
-- which it finds the recipe that makes `itemId`. 818 Basic Campfire is RXP-13's.
function RXP._CraftFor(step, w, notes)
    if not (w.knowsSpell and w.itemCount) then return nil end
    local spells = {}
    for _, d in ipairs(step.directives) do
        if d.kind == "usespell" and type(d.spellIds) == "table" then
            for _, id in ipairs(d.spellIds) do
                if not RXP.CAST_ALLOW[id] then spells[#spells + 1] = id end
            end
        end
    end
    if #spells == 0 then return nil end
    local ingredient = {}
    for _, d in ipairs(step.directives) do
        if d.kind == "gate" and d.gate == "itemcount" and d.ids then
            for _, id in ipairs(d.ids) do ingredient[id] = true end
        end
    end
    for _, sid in ipairs(spells) do
        if w.knowsSpell(sid) == true then
            for _, d in ipairs(step.directives) do
                if d.kind == "collect" and d.itemId and not ingredient[d.itemId] then
                    local want = collectWant(d, w)
                    local have = w.itemCount(d.itemId)
                    if type(have) ~= "number" then
                        notes[#notes + 1] = ("craft: item %d could not be counted"):format(d.itemId)
                    elseif have < want then
                        return { action = "craft", recipeSpellId = sid, itemId = d.itemId,
                                 itemName = d.itemName, qty = want - have,
                                 why = ("craft %d x %s"):format(want - have, tostring(d.itemName or d.itemId)) }
                    end
                    break
                end
            end
        end
    end
    return nil
end

-- === RXP-18.1: A `.use` WITH NO QUEST TO WORK ============================
-- `.use 11912 >> Open the [Package of Empty Ooze Containers]` + `.collect 11914,6`
-- (GuideVault_001.lua:30220), `+Open the [Hoard of the Black Dragonflight] in
-- your bags` (GuideVault_003.lua:8560), `Use [Krakle's Thermometer] at the Fire
-- Plume Ridge Hot Spot` (:9420): a use with no quest to work, so rung 3 (which
-- needs a quest in the log) never pressed it. Also the container a KILL step
-- says to open once its objectives are done ("Open the [Pirate's Footlocker]",
-- GuideVault_001.lua:27165). Pressed only when:
--   * the step's own words make it an item use (UsePlan), not a quest start
--     (the accept rungs) and not on a unit (rung 3's useOn),
--   * every quest directive on the step is settled -- nothing earlier acted --
--     or the use OPENS a container,
--   * the item is DEFINITELY in the bags (by id, or by name: reissued ids),
--   * the collects the step names are still short (none named: once per
--     visit -- the engine's useitem arm bounds the presses).
-- No `.cast` (that is rung 8's shape) and no summon plan (the accept arm's
-- summonItemName: pressing a summon after the accept would call the NPC twice).
function RXP._QuestlessUse(step, w)
    local ud = RXP.First(step, "use")
    if not (ud and ud.itemId) or RXP.First(step, "cast") or not w.itemCount then return nil end
    local plan = RXP.UsePlan(step)
    if not plan or plan.mode == "startQuest" or plan.mode == "unit" or plan.summon then return nil end
    local opens = plan.verb == "open"
    for _, d in ipairs(step.directives) do
        local q = d.questId
        if q and (d.kind == "complete" or (d.kind == "collect" and not d.optional)) then
            if not opens and w.isTurnedIn(q) ~= true and w.isComplete(q) ~= true then return nil end
        elseif q and (d.kind == "accept" or d.kind == "turnin") then
            if not opens and w.isTurnedIn(q) ~= true and w.hasQuest(q) ~= true then return nil end
        end
    end
    local short, any = false, false
    for _, d in ipairs(step.directives) do
        if d.kind == "collect" and d.itemId and not d.questId and d.itemId ~= ud.itemId then
            any = true
            local n = w.itemCount(d.itemId)
            if type(n) ~= "number" or n < collectWant(d, w) then short = true end
        end
    end
    if any and not short then return nil end
    local liveId, n = ud.itemId, w.itemCount(ud.itemId)
    if n == 0 and plan.name and w.itemIdByName then
        local id2 = w.itemIdByName(plan.name)
        if type(id2) == "number" then liveId, n = id2, 1 end
    end
    if not (type(n) == "number" and n > 0) then return nil end
    return { action = "useitem", itemId = liveId, itemIds = ud.itemIds, guideItemId = ud.itemId,
             itemName = plan.name, useMode = plan.mode,
             useAtObject = plan.mode == "object" and plan.objects or nil,
             questless = true,
             why = ("use the %s, as the guide says"):format(tostring(plan.name)) }
end

-- A quest-less `.collect` still short, by a definite count (the route census's
-- "collect" bucket). Not on a buying step (rung 5's shopping list) and not an
-- optional line. `names`: the step's mobs or ENEMY-coloured creatures;
-- `objects`: its PICK / LOOT names; `human` when it names neither.
function RXP._FarmFor(step, w)
    -- A craft step's collects are the craft's (rung 8c), not a farm.
    if not w.itemCount or buysHere(step) or RXP.First(step, "usespell") then return nil end
    for _, d in ipairs(step.directives) do
        if d.kind == "collect" and d.itemId and not d.questId and not d.optional then
            local want = collectWant(d, w)
            local have = w.itemCount(d.itemId)
            if want > 0 and type(have) == "number" and have < want then
                local names = RXP.Names(step, "mob")
                    or (type(step.enemyNames) == "table" and step.enemyNames[1] and step.enemyNames) or nil
                local objects = step.lootNames
                return { action = "farm", itemId = d.itemId, itemName = d.itemName, qty = want, have = have,
                         names = names, objects = objects, human = (not names and not objects) or nil,
                         why = ("collect %d x %s (have %d)"):format(want, tostring(d.itemName or d.itemId), have) }
            end
        end
    end
    return nil
end

-- THE RUNGS. `notes` collects what the gates could not read -- see gateReason's
-- second return and RXP.StepAction below, which is the public door.
local function stepAction(step, w, notes)
    local first = RXP.First

    -- --- 1. gates ----------------------------------------------------------
    -- Only the ones answerable from the injected world. An unanswerable gate is
    -- deliberately NOT treated as a refusal: guessing "skip" would walk past
    -- real work, and the rungs below are all individually safe to re-evaluate.
    -- DUNGEON STEPS ARE FOR A HUMAN. Owner, 2026-10-01: "we dont want any
    -- dungeon ones, these will be skipped by the bot as they should be piloted
    -- by human". 452 uses across the Classic Alliance guides. Unconditional:
    -- RXP shows these only when the player has opted into that dungeon, and
    -- the bot never opts in.
    if step.dungeon then
        return { action = "skip",
                 why = ("a dungeon step (%s) -- left for a human"):format(step.dungeon) }
    end
    -- AUCTION-HOUSE STEPS ARE FOR A HUMAN (RXP-21, owner decision O-5): the bot
    -- has no auction logic, and the BUY colour on these made them a vendor trip
    -- to an auctioneer who opens no merchant window.
    --
    -- `#ah` ALONE IS NOT THAT. RXP's AHCheck (RXPGuides.lua:2526-2531) hides an
    -- `#ah` step only from a self-found character: it marks "needs trading",
    -- and the Forever guides put it on kill steps too ("Kill Mok'rash. Loot him
    -- for the Monogrammed Sash", GuideVault_002.lua:30468). So the skip needs
    -- `#ah` AND an auction in the step's own words or NPC names.
    if step.ah and RXP._IsAuctionStep(step) then
        return { action = "skip", why = "an auction-house step -- left for a human" }
    end

    -- A BUYING STEP IS DONE EVEN WHEN THE WORN ITEM ALREADY CLEARS ITS BAR.
    -- Owner ruling 2026-10-19 (06-10 Durotar step 10, the Walking Stick): "we
    -- should still follow the guide, even if weapon is better". So `.itemStat`
    -- never skips a step that buys; `.money` (can we afford it) and the
    -- shopping list (do we already have it) still decide.
    local buyStep = buysHere(step)
    for i = 1, #step.directives do
        local d = step.directives[i]
        if d.kind == "gate" and not (buyStep and d.gate == "itemStat") then
            local why, unread = gateReason(d, w)
            if why then return { action = "skip", why = why } end
            if unread then notes[#notes + 1] = unread end
        elseif d.kind == "train" and d.textOnly then
            -- `.train id,1` / `.train id,3`: a GATE on a spell, see H.train.
            -- RXP completes the step when IsPlayerSpell(id) ~= reverse. Only a
            -- definite true/false skips; no reader, or an unreadable
            -- spellbook, does the step.
            local known = w.knowsSpell and d.spellId and w.knowsSpell(d.spellId)
            if (known == true or known == false) and known ~= d.reverse then
                return { action = "skip",
                         why = d.reverse and "this step needs a spell we do not have"
                             or "this step is for characters without a spell we have" }
            end
        elseif d.kind == "bindlocation" and d.reverse then
            -- `.bindlocation 1638,1`. Bit 0 inverts the test, so the step only
            -- applies while the hearthstone IS bound there -- a gate, and it
            -- has to be read here rather than at the service rung below, or a
            -- step that also turns a quest in would act before it was checked.
            local at = w.bindLocation and w.bindLocation()
            if at ~= nil and at ~= d.areaId and at ~= d.areaName then
                return { action = "skip",
                         why = "the hearthstone is not bound where this step needs it" }
            end
        end
    end

    -- --- 1b. GEAR, BEFORE ANYTHING THAT USES IT ----------------------------
    --
    -- Equipping is instant, local, and free: there is nothing to walk to and
    -- nothing to wait for. Put it any later and a step carrying `.equip 16,2224`
    -- alongside a kill fights that fight with the old weapon, which is the
    -- whole reason the guide put the two on the same step. 54 uses.
    --
    -- The satisfied test is RXP's, line for line (functions.lua:7847): an id
    -- given means that exact item, no id means anything at all in the slot.
    -- `w.equippedItem` is OPTIONAL and answers nil when it cannot read the
    -- slot; nil is not "already equipped", so we ask for the equip again --
    -- which is also what RXP does, since its step simply never completes. The
    -- cost of that is a step that repeats until the item is on: acceptable for
    -- an instant action, and the `.itemStat` gate above clears most of these
    -- steps outright once the upgrade is worn.
    for i = 1, #step.directives do
        local e = step.directives[i]
        if e.kind == "equip" and not e.reverse then
            local have = w.equippedItem and w.equippedItem(e.slot)
            local satisfied = type(have) == "number"
                and (not e.itemId or have == e.itemId)
            if not satisfied then
                return { action = "equip", itemId = e.itemId, slot = e.slot,
                         why = ("equip %s in slot %d")
                             :format(e.itemId and ("item " .. tostring(e.itemId))
                                 or "the right item", e.slot) }
            end
        end
    end

    -- --- 2. turn in --------------------------------------------------------
    -- EVERY turnin on the step, in RXP's order, until one is actually doable.
    local d
    for _, e in ipairs(each(step, "turnin")) do
        local t = e.d
        if w.isTurnedIn(t.questId) == true then
            -- Done. Keep going: the step may hand in another, or accept the
            -- follow-up further down.
        elseif w.hasQuest(t.questId) == true then
            -- `giver` is the NPC the step TARGETS, as on an accept. The engine
            -- finds a turn-in's NPC by the quest's map pin, not by this; it is
            -- here so a step that names an object as well can tell "the guide
            -- named an NPC and they are standing here" from a guess.
            -- ...and WHERE the guide says they stand (its goto): the quest's
            -- own map pin can be yards off (2026-10-14, Hadric Harlson: 57 yd).
            local tg = gotoFor(step, e.at)
            return { action = "turnin", questId = t.questId, title = t.title,
                     giver = giverFor(step, e.at, t.npcId), npcId = t.npcId,
                     gx = tg and tg.wx, gy = tg and tg.wy, zone = tg and tg.zone,
                     why = "hand in " .. tostring(t.title or t.questId) }
        else
            -- The guide wants it handed in and we do not have it. Not ours to
            -- do, and not a reason to stall -- a later turnin, the accept rung
            -- below, or nothing at all, in which case the step is done.
        end
    end

    -- --- 2b. A QUEST-STARTING ITEM ALREADY IN THE BAGS (RXP-18.3) ------------
    -- "Kill Berserk Owlbeasts. Loot them for a [Blue-feathered Necklace]. Use it
    -- to accept the quest" (GuideVault_003.lua:124): `.complete 4721,1` /
    -- `.collect 12558` / `.accept 4882` / `.use 12558`. The work rung below
    -- outranked the accept, so the necklace sat in the bags while the bot kept
    -- killing owlbeasts. With the item DEFINITELY held and the step's accept
    -- definitely neither in the log nor handed in, the pick-up goes first (the
    -- engine's accept arm uses a quest-starting item it finds in the bags).
    do
        local ud = first(step, "use")
        local sp = (ud and first(step, "accept")) and RXP.UsePlan(step) or nil
        -- "Loot them for a [Necklace]. Use IT to accept the quest": the use verb
        -- has no bracket of its own, so UsePlan finds no item -- the `.use` id is
        -- the item, named by the collect that carries it.
        if ud and ud.itemId and not sp and first(step, "accept") and type(step.text) == "string" then
            local t = step.text:lower()
            if (t:find("use it to accept", 1, true) or t:find("use it to start", 1, true))
                and not t:find("don't start", 1, true) then
                local nm
                for _, e in ipairs(each(step, "collect")) do
                    if e.d.itemId == ud.itemId then nm = e.d.itemName end
                end
                sp = { mode = "startQuest", ids = ud.itemIds or { ud.itemId }, name = nm }
            end
        end
        if sp and sp.mode == "startQuest" and w.itemCount then
            local held
            for _, id in ipairs(sp.ids or {}) do
                local n = w.itemCount(id)
                if type(n) == "number" and n > 0 then held = id end
            end
            if not held and sp.name and w.itemIdByName and type(w.itemIdByName(sp.name)) == "number" then
                held = w.itemIdByName(sp.name)
            end
            if held then
                for _, e in ipairs(each(step, "accept")) do
                    local q = e.d.questId
                    local gaveUp = w.acceptGivenUp ~= nil and w.acceptGivenUp(q) == true
                    if not gaveUp and w.hasQuest(q) == false and w.isTurnedIn(q) == false then
                        return { action = "accept", questId = q, title = e.d.title,
                                 startItemName = sp.name, startItemId = held,
                                 why = ("use the %s to start quest %d"):format(tostring(sp.name or ("item " .. held)), q) }
                    end
                end
            end
        end
    end

    -- --- 3. work what we already hold --------------------------------------
    -- A collect on a BUYING step is a purchase, not an objective (buysHere):
    -- it is rung 5's shopping list and is never worked here.
    local buying = buysHere(step)
    for _, kind in ipairs({ "complete", "collect" }) do
      for _, e in ipairs(each(step, kind)) do
        local c = e.d
        if kind == "collect" and buying then c = nil end
        -- `optional` is set by a `.disablecheckbox` under this line (see
        -- NormaliseStep): RXP does not hold the step open for it, so neither
        -- does this rung. Left in, a sticky "loot the book if one drops" line
        -- kept the bot on a step RXP itself counts as finished, in front of
        -- the step RXP's cursor is actually on.
        -- === ITS OWN OBJECTIVE, NOT THE WHOLE QUEST (2026-10-19, bug 10) ===
        -- The attack plans are three steps of ONE quest (`.complete 786,1`,
        -- `786,2`, `786,3`), and the quest is not complete until the last
        -- burns -- so plan 1's step answered work after plan 1 had burned
        -- and the bot circled that camp ("keeps looping around the first
        -- attack plan base"). RXP completes the ELEMENT on its objective.
        -- Only a definite true passes it: nil is no verdict.
        local objDone = c and c.objective and w.objectiveDone
            and w.objectiveDone(c.questId, c.objective) == true
        local gaveUpTask = c and c.questId and w.workGivenUp ~= nil and w.workGivenUp(c.questId) == true
        if c and not c.optional and not objDone and not gaveUpTask and c.questId and w.hasQuest(c.questId) == true
            and w.isComplete(c.questId) ~= true then
            -- THE CREATURE NAMES RIDE ALONG. Measured live 2026-09-28: step 2 of
            -- the Shadowglen route carries complete=2, mob=2, goto=1, and this
            -- rung returned a work action with NO names -- because `complete`
            -- has none of its own. The engine's _doKill opens with
            -- `if not hint then return false end`, so every complete-driven step
            -- refused instantly, the tick fell through to the quest log, and the
            -- log had already blacklisted that quest. The bot stood still
            -- flipping WORK -> IDLE twice a second with a perfectly good route.
            --
            -- The guide NAMES the creature on the same step; not carrying it was
            -- throwing away the one thing that makes the route better than the
            -- hint parser.
            local m = first(step, "mob")
            -- === `.use` IS THE GUIDE SAYING "USE THE QUEST'S ITEM" ========
            --
            -- Owner, 2026-09-29: "not using items still", on Shadowglen step 30
            -- -- "Use the [Crystal Phial] at the Moonwell", objective "0/1
            -- Filled Crystal Phial". The character stood on the spot.
            --
            -- The directive carries NOTHING (`{tag="use", textOnly=true}`) and
            -- the item is named only in prose -- but it does not need to name
            -- one, because the CLIENT knows which item the quest wants.
            -- Measured on quest 921 at the moment of the report:
            --
            --   GetQuestLogSpecialItemInfo(3) -> "[Crystal Phial]" (item 5185)
            --
            -- So the flag is all that has to travel: its presence says "the
            -- guide wants the quest's own item used here", and the engine asks
            -- the client which one.
            --
            -- CORRECTED 2026-10-07: "carries NOTHING" was the CAPTURE, not the
            -- client. Live, the element is `activeItems={[5185]=""}` and H.use
            -- now keeps the id; RXP.StepAction puts it on every action as
            -- `useItemId`. The client's answer above is still what the engine
            -- uses -- the id is there for a step that has no quest to ask about.
            --
            -- THE SPEC DECLINED TO AUTO-FIRE `.use` BROADLY (section 6, item
            -- 12) because RXP relies on a human and defines no completion
            -- predicate. That objection does not hold for THIS shape: the act
            -- carries a questId and an objective, and the objective's own
            -- counter (0/1 -> 1/1) is the predicate. Narrow, and only where the
            -- guide asked.
            return { action = "work", questId = c.questId,
                     objective = c.objective,
                     names = RXP.Names(step, "mob", c.questId) or (m and m.names)
                         or (type(step.enemyNames) == "table" and step.enemyNames[1] and step.enemyNames)
                         or nil,
                     completeWith = step.completewith,
                     itemId = c.itemId, itemName = c.itemName, qty = c.qty,
                     useItem = first(step, "use") ~= nil or nil,
                     -- "Click the green |cRXP_PICK_Kobold Tracks|r": what the
                     -- used item reveals, clicked before the item is pressed again.
                     pickNames = first(step, "use") ~= nil
                         and RXP.LineNames(step, { { "FFDB2EEF", "RXP_PICK_" } }) or nil,
                     why = ("work %s"):format(tostring(c.questId)) }
        end
      end
    end
    -- --- 3a. A `.collect` AHEAD OF ITS ACCEPT, WORKED ALONGSIDE ----------------
    -- Owner, 2026-11-05: Pie for Billy reached its hand-in at 2/4 Chunk of Boar
    -- Meat. Elwynn 06-11 step 31 is `#completewith Pie` + `.collect 769,4,86` +
    -- `.mob`: RXP has the player pick the meat up on the way, and quest 86 is
    -- not accepted until step 40. Rung 3 above wants the quest IN THE LOG, so
    -- the step answered nothing, the scan fell to its goto (travel), arrived,
    -- and stepped on without killing one boar.
    -- ONLY the ALONGSIDE shape (a `#completewith` step, so the scan goes on and
    -- never holds here) and ONLY a `.collect` of an item the quest wants: the
    -- never-work-a-quest-that-is-not-in-the-log rule is about KILL / `.complete`
    -- objectives and stays. Quest DEFINITELY not held and not handed in, item
    -- count DEFINITELY short; a nil from either is a question, not a "no". The
    -- action has no questId, so nothing downstream reads it as the quest's.
    -- (Forever / classic only: a flavour that reads DEFINITELY retail keeps the old answer.)
    local retailFlavour = false
    pcall(function()
        retailFlavour = AA.Flavour and AA.Flavour.IsRetail and AA.Flavour:IsRetail() == true or false
    end)
    if step.completewith and not buying and w.itemCount and not retailFlavour then
        local names = RXP.Names(step, "mob")
            or (type(step.enemyNames) == "table" and step.enemyNames[1] and step.enemyNames) or nil
        if names then
            for _, e in ipairs(each(step, "collect")) do
                local c = e.d
                if c.itemId and c.questId and not c.optional
                    and w.hasQuest(c.questId) == false and w.isTurnedIn(c.questId) == false then
                    local want = collectWant(c, w)
                    local have = w.itemCount(c.itemId)
                    -- held under a reissued id: the guide's NAME finds it (as _QuestlessUse does)
                    if have == 0 and c.itemName and w.itemIdByName then
                        local id2 = w.itemIdByName(c.itemName)
                        if type(id2) == "number" and id2 ~= c.itemId then
                            local n2 = w.itemCount(id2)
                            have = type(n2) == "number" and n2 or 1
                        end
                    end
                    -- "Open the [Pirate's Footlocker] until you find the [Ship Schedule]":
                    -- the step's own `.use` of a held item comes first -- it is how the
                    -- item is collected (Tanaris 9276 -> 9250).
                    if want > 0 and type(have) == "number" and have < want then
                        local okU, use = pcall(RXP._QuestlessUse, step, w)
                        if okU and type(use) == "table" then return use end
                    end
                    if want > 0 and type(have) == "number" and have < want then
                        return { action = "work", alongsideOnly = true,
                                 itemId = c.itemId, itemName = c.itemName, qty = want, have = have,
                                 names = names, completeWith = step.completewith,
                                 why = ("collect %d x %s ahead of quest %d (have %d)")
                                     :format(want, tostring(c.itemName or c.itemId), c.questId, have) }
                    end
                end
            end
        end
    end

    -- A mob directive with no quest attached is still a kill instruction.
    --
    -- BUT A FINISHED QUEST IS NOT A REASON TO KEEP KILLING. This rung used to ask
    -- only whether the quest was IN THE LOG, never whether it still needed
    -- anything -- so the moment the objectives filled, the work rung above
    -- correctly declined and this one fired instead, forever.
    --
    -- Measured live 2026-09-28 at 11:07, reported as "its completed killing and
    -- getting whats needed, next task is hand in quest, but its still fighting":
    --
    --   routeIdx  2      kinds complete=2, mob=2, goto=1
    --   quest 456 ready to turn in, 7/7 and 4/4, both finished
    --   state     WORK, aim Young Nightsaber
    --
    -- The cursor could never advance past step 2, so the turn-in step after it
    -- was unreachable. The same guard the work rung already applies belongs here:
    -- have the quest AND still need it.
    -- === ON A GRIND STEP THE MOB LINES ARE THE GRIND'S, NOT A KILL ORDER ===
    --
    -- Owner, 2026-10-01: "griding is done, but it keeps going back? the taskk
    -- was never fulfilled according to our code?". Measured live, step 57 of
    -- 06-11 Elwynn Forest, "Grind to 1140+/4500xp", level 7 at 3628/4500:
    --
    --   RXP raw   goto(textOnly) x6  xp  mob(textOnly) x2  isQuestComplete(textOnly)
    --   RXP       step 57 no longer active -- it is on steps 62 and 63
    --   ours      action=kill  why="kill Kobold Tunneler"
    --
    -- The step's two mob lines carry no quest, so the rung below read them as
    -- "grind these" and answered kill -- ABOVE the xp rung, which therefore
    -- never got to say the target was met. The kill has no completion state of
    -- its own, so the cursor sat on step 57 for good.
    --
    -- A step with an xp element is a grind step: rung 6b already carries the
    -- mob names along with the grind action, holds it to the step's area, and
    -- ends it when the xp is there. So the mob rung stands aside for one.
    local hasXp, xpUnmet = false, false
    for i = 1, #step.directives do
        local s = step.directives[i]
        if isGrind(s) then
            hasXp = true
            if not xpReached(s, w) then xpUnmet = true end
            -- The grind's lean ("unread = reached", see xpReached) is kept,
            -- but said out loud: RXP itself is still waiting on this element.
            if xpTest(s, w) == nil then notes[#notes + 1] = "xp: the level or xp could not be read" end
        end
    end

    -- --- 3p. A PET ABILITY TO LEARN BY TAMING (RXP-15) ----------------------
    -- Before the mob rung: on these steps the `.mob` lines are the beasts to
    -- TAME, and killing them is exactly wrong. Unread pet book -> still to do.
    local petD
    for _, e in ipairs(each(step, "petlearn")) do
        local p = e.d
        if p.spellId and not (w.knowsPetSpell and w.knowsPetSpell(p.spellId) == true) then
            petD = p
            break
        end
    end
    if petD then
        local beasts = RXP.Names(step, "mob")
        -- Where to look for them (W4-B hand-off): the step's goto, when it has one.
        local pg = first(step, "goto") or first(step, "waypoint")
        return { action = "petlearn", spellId = petD.spellId,
                 beast = petD.beast or (beasts and beasts[1]) or nil, beasts = beasts,
                 wx = pg and pg.wx, wy = pg and pg.wy,
                 why = ("learn pet ability %d by taming %s"):format(petD.spellId,
                     tostring(petD.beast or (beasts and beasts[1]) or "a beast")) }
    end

    local m = first(step, "mob")
    if m and not hasXp and not first(step, "accept") and not first(step, "petlearn") then
        -- ONLY ONE QUESTION IS LEFT HERE, and it is not "does some quest still
        -- want this". Rung 3 above returns a work action for ANY collect or
        -- complete that is in the log and still short -- the identical test --
        -- so by the time control reaches this rung every quest-gated line on the
        -- step has already been found wanting nothing. Asking again would always
        -- answer no.
        --
        -- What is left is whether the mob line is quest-gated AT ALL. An
        -- ungated one ("grind these") stands on its own and is a kill
        -- instruction; a gated one belongs to a quest that is finished, and
        -- killing on is the 2026-09-28 report "its completed 4/4 young thistle
        -- boar slain, BUT its still killing boar".
        --
        -- Every collect and complete is walked rather than just the first,
        -- because one directive without a questId must not make a gated line
        -- look ungated.
        local gated = false
        for _, kind in ipairs({ "collect", "complete" }) do
            for _, e in ipairs(each(step, kind)) do
                if e.d.questId then gated = true end
            end
        end
        local c = first(step, "collect") or first(step, "complete")
        if not gated then
            -- === A REPUTATION GOAL ON THE STEP ENDS THE KILL (RXP-06) ======
            -- `.reputation 92,Friendly` + `.mob Magram Outrunner` (GuideVault_002
            -- :14755-14772): "grind until Friendly". Met (by RXP's own test) ->
            -- done; not met or unreadable -> keep killing, as for the money goal.
            local rg = first(step, "repgoal")
            if rg then
                local reached = repReached(rg, w)
                if reached == nil then
                    notes[#notes + 1] = ("reputation: faction %s could not be read"):format(tostring(rg.faction))
                elseif reached == rg.operator then
                    return { action = "done",
                             why = ("reputation goal met (faction %d)"):format(rg.faction) }
                end
            end
            -- A money goal on the step ends the kill. See lootGoal.
            for i = 1, #step.directives do
                local g = step.directives[i]
                if g.kind == "gate" and g.gate == "money" and g.greaterThan == true then
                    local met, have, want = lootGoal(step, g, w)
                    if met then
                        return { action = "done",
                                 why = ("loot goal met: %dc in cash and vendor items, %dc wanted")
                                     :format(have, want) }
                    end
                    break
                end
            end
            -- === "OPEN |cRXP_PICK_Battered Chests|r" ON A KILL STEP (2026-11-05) ===
            -- Issue 11, Fargodeep Mine: "Kill Kobold Tunnelers and Kobold
            -- Miners. Open Battered Chests. Loot them for their [Rough
            -- Stones]" over a quest-less `.collect 2835,1` and `.mob`. The
            -- kill action carried only the mob names, so the chests the guide
            -- names (PICK colour) were never clicked -- the bot walked the
            -- tunnels past one. They ride along ONLY on a step that collects
            -- an item, i.e. one whose loot the objects can be the source of.
            local picks = first(step, "collect") and
                RXP.LineNames(step, { { "FFDB2EEF", "RXP_PICK_" } }) or nil
            return { action = "kill", names = m.names,
                     questId = c and c.questId,
                     pickNames = picks,
                     repGoal = rg and { faction = rg.faction, standing = rg.standing } or nil,
                     why = "kill " .. table.concat(m.names, ", ") }
        end
    end

    -- --- 4. accept ---------------------------------------------------------
    -- EVERY accept on the step, in RXP's order, until one is outstanding. This
    -- is the rung that lost "The Woodland Protector" -- see `each` above.
    for _, e in ipairs(each(step, "accept")) do
        local a = e.d
        -- An accept the engine gave up on (no NPC here offered it, see
        -- QuestEngine's accept arm) is passed, so the step's OTHER errands --
        -- Shikrik's train beside Canaga's quest -- still happen.
        local gaveUp = w.acceptGivenUp ~= nil and w.acceptGivenUp(a.questId) == true
        -- `.daily` / `.acceptmultiple` (RXP-05): the GROUP is settled the moment
        -- ANY member is in the log or handed in -- the giver offers one variant.
        -- An unreadable member settles nothing. With RXPCData.skipDailies on,
        -- RXP completes a `.daily` outright (functions.lua:1338-1341).
        local settled = false
        if type(a.anyOf) == "table" then
            for k = 1, #a.anyOf do
                local q = a.anyOf[k]
                if w.hasQuest(q) == true or w.isTurnedIn(q) == true then settled = true end
            end
            if a.daily and w.skipDailies == true then settled = true end
        end
        if not gaveUp and not settled and w.hasQuest(a.questId) ~= true and w.isTurnedIn(a.questId) ~= true then
            -- WHO to talk to, when the step says. This is the owner's "talk to
            -- who it wants at the right time" -- the guide names the giver in a
            -- target directive beside the accept, and `giverFor` takes the one
            -- that belongs to THIS accept rather than the step's first.
            -- ...and WHERE they are, so the engine can walk to the right one
            -- rather than to the step's first coordinate.
            local g = gotoFor(step, e.at)
            -- A quest the guide says an ITEM starts (Polestar `accept item=` with
            -- no npc) has no giver: a target elsewhere on the step (the hand-in
            -- NPC beside it) is not who to talk to for it.
            local giver = nil
            if not (type(a.itemId) == "number" and not a.npcId and not a.objectId) then
                giver = giverFor(step, e.at, a.npcId)
            end
            return { action = "accept", questId = a.questId, title = a.title,
                     giver = giver, givers = giversFor(step, giver),
                     anyOf = a.anyOf,
                     wx = g and g.wx, wy = g and g.wy, radius = g and g.radius,
                     why = "pick up " .. tostring(a.title or a.questId) }
        end
    end

    -- --- 5. services -------------------------------------------------------
    --
    -- WALK THERE FIRST. Every service arm hands off to AA.Interact, which finds
    -- its NPC by scanning the object manager -- so it can only ever find one
    -- already near us. The guide puts a `goto` on the step for exactly that
    -- reason, and because the service rungs sit ABOVE the travel rung, that goto
    -- was never walked: Interact scanned from wherever we happened to be
    -- standing, answered "none found nearby", and the step was stepped over.
    --
    -- Measured live 2026-09-28 in Shadowglen, three times in five minutes:
    --
    --   [Interact]    vendor: none found nearby.
    --   [QuestEngine] vendor run failed: not found
    --
    -- while step 12 of the loaded guide read "Talk to Keina / Buy 2 stacks of
    -- Rough Arrows" and carried her coordinates. The owner reported it as "bags
    -- are full, but its not going to vendor?".
    --
    -- Only the service rungs are moved behind travel. `bindlocation` below
    -- deliberately stays ahead of it -- that one is a conversation with an
    -- innkeeper we are already standing next to, and its own goto sends us
    -- somewhere else afterwards.
    -- THE TRAIN DIRECTIVE THAT IS AN ERRAND, if the step has one. A textOnly
    -- one is a gate and was dealt with at rung 1; a plain one is finished the
    -- moment the spell is known (RXP's own completion test, functions.lua:3970)
    -- -- and without that, a step naming a spell we already have would send us
    -- to a trainer for ever.
    -- === ONE ERRAND AT A TIME, AND EACH ONLY ONCE (2026-10-19) ===========
    --
    -- A step can want two errands of the same NPC -- Norzsh: train Mining AND
    -- buy a Mining Pick. The engine runs one errand per visit and then asks
    -- again; `w.serviceDone(kind, stepIndex)` (optional) is how it says "that
    -- one is finished on this step", so the next rung is the NEXT errand rather
    -- than the same one forever (a spell we could not afford stays unknown).
    -- No reader: every errand is asked for, as before.
    local function svcDone(kind)
        return w.serviceDone ~= nil and w.serviceDone(kind, step.index) == true
    end
    local trainD, trainAt
    if not svcDone("train") then
        for i = 1, #step.directives do
            local t = step.directives[i]
            if t.kind == "train" and not t.textOnly and not t.reverse then
                local known = w.knowsSpell and t.spellId and w.knowsSpell(t.spellId)
                if known ~= true then trainD, trainAt = t, i break end
            end
        end
    end
    local trainerD = not svcDone("train") and first(step, "trainer") or nil
    local fpD = not svcDone("flightpoint") and first(step, "flightpoint") or nil
    -- The vendor errand: the step's `.vendor`, or a buying step's list.
    local vendorD, buyList, buyNames
    if not svcDone("vendor") then
        vendorD = first(step, "vendor")
        if buying then buyList, buyNames = shoppingList(step, w) end
    end

    -- `.stable` (RXP-12): RXP completes it on PET_STABLE_CLOSED; until then it
    -- waits. RXP's own "still waiting" decides: {} without `stable` -> nothing
    -- to do; unreadable -> do the step (a nil is a question), noted.
    local stableD = not svcDone("stable") and first(step, "stable") or nil
    if stableD then
        local waiting = w.waitingOn and w.waitingOn(step.index)
        if type(waiting) == "table" then
            local open = false
            for i = 1, #waiting do if waiting[i] == "stable" then open = true end end
            if not open then stableD = nil end
        else
            notes[#notes + 1] = "stable: RestedXP's own state could not be read"
        end
    end

    local svc = trainD or trainerD or fpD or vendorD or buyList or stableD
    if svc then
        local g = first(step, "goto") or first(step, "waypoint")
        if svc == trainD and trainAt then g = gotoFor(step, trainAt) end
        if g and w.atPoint(g.wx, g.wy, g.radius or 12) ~= true then
            return { action = "travel", wx = g.wx, wy = g.wy, zone = g.zone,
                     mapX = g.mapX, mapY = g.mapY, instance = g.instance,
                     radius = g.radius or 12,
                     why = ("travel to %.0f, %.0f"):format(g.wx, g.wy) }
        end
    end

    -- WHO, when the guide says. Owner, 2026-10-01: "well RXP gives named
    -- trainers so....". Step 23 of 06-11 Elwynn Forest is goto / trainer /
    -- target[Lyria Du Lac]; the name was dropped here, so the engine asked for
    -- the nearest trainer of ANY kind -- which a moment later was Josephine
    -- Carson, 76 yd away, and not the warrior trainer. nil when the step names
    -- nobody, and the engine then finds one by kind as before.
    local svcTarget = first(step, "target")
    local svcNames = svcTarget and svcTarget.names or nil
    -- No `.target`: the NPC the guide colours FRIENDLY on a buying step.
    if not svcNames and buying and type(step.friendlyNames) == "table" and step.friendlyNames[1] then
        svcNames = step.friendlyNames
    end
    -- A `.train` on a two-NPC step goes to ITS NPC (see targetFor).
    if trainD and trainAt then
        -- A `.train` that carries its NPC's id goes to THAT NPC's target. Polestar
        -- writes target / goto / train (the target BEFORE the action), and one
        -- chunk holds several NPCs: Troll Hunter step 3 is Zureetha, Jen'shan
        -- (train), Gornek x3, Jen'shan, Kzan, Galgar. targetFor scans FORWARD and
        -- took the next target, Gornek's, so the bot walked to Jen'shan and then
        -- asked Gornek (an empty gossip menu) to train it, three times, for ever.
        local tt
        local nid = tonumber(trainD.npcId)
        if nid then
            for i = 1, #step.directives do
                local t = step.directives[i]
                if t.kind == "target" and type(t.ids) == "table" and t.names and t.names[1] then
                    for _, id in ipairs(t.ids) do
                        if tonumber(id) == nid then tt = t break end
                    end
                    if tt then break end
                end
            end
        end
        tt = tt or targetFor(step, trainAt)
        if tt then svcNames = tt.names end
    end

    d = trainD or trainerD
    if d then
        -- Every `.train` id the step lists (W4-E hand-off b): one visit buys
        -- them all (AA.Trainer, RXP-40). The gates (textOnly / reverse) are
        -- not errands. nil when the step names fewer than two.
        local trainIds
        for i = 1, #step.directives do
            local t = step.directives[i]
            if t.kind == "train" and not t.textOnly and not t.reverse and tonumber(t.spellId) then
                trainIds = trainIds or {}
                trainIds[#trainIds + 1] = tonumber(t.spellId)
            end
        end
        if trainIds and #trainIds < 2 then trainIds = nil end
        return { action = "train", spellId = d.spellId, title = d.title,
                 rank = d.rank, text = d.text, spellIds = trainIds,
                 -- Does the step say WHERE? false is the only answer that lets
                 -- the engine look a trainer up for itself (AA.ServiceClaims).
                 located = (first(step, "goto") or first(step, "waypoint")) ~= nil,
                 names = svcNames,
                 why = "train " .. tostring(d.title or "at the class trainer") }
    end
    d = fpD
    if d then
        return { action = "flightpoint", fpId = d.fpId, names = svcNames,
                 why = "get the flight point" }
    end
    if vendorD or buyList then
        -- === WHAT THE GUIDE SENT US TO BUY (2026-10-14) =====================
        --
        -- Owner: "RXP told us to speak to Trak'gen and buy a sharp throwing axe
        -- and vendor. it vendored but did not buy the required item." The step
        -- (Forever/Horde-01-12_Durotar.lua:3404) is goto / `.collect 3135,1` /
        -- `.vendor` / target -- and the collect was dropped here, so the visit
        -- sold the junk, bought food by its own wants and left. A collect on a
        -- VENDOR step is a shopping list: hand it over. See shoppingList.
        --
        -- ...AND A STEP WITH NO `.vendor` THAT SAYS BUY IS A VENDOR TRIP TOO
        -- (2026-10-19, Norzsh's Mining Pick -- see buysHere). It comes AFTER
        -- the accept and train rungs, so the order is the guide's: pick the
        -- quest up, train, then buy, then move on.
        return { action = "vendor", npcId = vendorD and vendorD.npcId, names = svcNames,
                 buy = buyList,
                 why = buyList and ("buy " .. table.concat(buyNames, ", ")) or "visit a vendor" }
    end
    if stableD then
        local g = first(step, "goto") or first(step, "waypoint")
        return { action = "stable", names = svcNames, npcId = stableD.npcId,
                 withdraw = stableD.withdraw, text = stableD.text,
                 wx = g and g.wx, wy = g and g.wy,
                 why = stableD.withdraw and "withdraw the pet from the stable" or "stable the pet" }
    end
    d = first(step, "hearth")
    if d then return { action = "hearth", text = d.text, why = "hearth" } end
    -- `.deathskip` -- "Die and respawn at the Spirit Healer". A travel
    -- shortcut, and until 2026-10-01 a directive nothing read: H.deathskip
    -- produced the kind and no rung looked for it, so the step answered "done"
    -- and the bot walked the distance the guide meant it to skip. The engine
    -- owns how (and whether) -- see QuestEngine:_doDeathSkip.
    d = first(step, "deathskip")
    if d then
        return { action = "deathskip", why = "die and respawn at the Spirit Healer" }
    end
    -- === `.home` MEANS SET IT, AND IT WAS PARSED AND THEN DROPPED =========
    --
    -- Owner, 2026-09-29: "it should set hearthstone".
    --
    -- H.home has always produced `{ kind = "sethome" }`, and until now that
    -- string appeared EXACTLY ONCE in the whole codebase -- on the line that
    -- created it. Nothing read it, so `.home` was inert: the bot could USE a
    -- hearthstone (`.hs`, the rung above) but never SET one, which on a
    -- levelling route means every later hearth lands wherever it happened to be
    -- bound last rather than where the guide put it.
    --
    -- THE ARM ALREADY EXISTS AND IS PROVEN. `bindlocation` walks to the
    -- innkeeper by service title and presses the bind option through
    -- bindAtInnkeeper(); this rung simply routes to it. Kept as its own action
    -- name rather than re-emitting `bindlocation` so the log says which
    -- directive drove it -- `.home` carries no area id, and a bindlocation line
    -- reading "guide said nil" would look like a bug in the other directive.
    --
    -- BELOW `.hs` on purpose: a step carrying both means use the stone and bind
    -- afterwards, and binding first would send the stone to the new inn.
    -- A POLESTAR HOME/BIND GOAL IS WALKED TO FIRST: it lists the innkeeper's own
    -- goto right after the bind (RXP's convention is "already standing there"),
    -- and the errand only looks for an innkeeper NEARBY. Live 2026-11-08: 230 yd
    -- away, "none found nearby" in one attempt, again and again. Only an alt_a
    -- step; once at the point (or unreadable arrival) the bind rung runs as before.
    local function bindWalk(kind)
        if step.src ~= "alt_a" then return nil end
        for i = 1, #step.directives do
            local x = step.directives[i]
            if x.kind == kind and not x.reverse then
                local g = step.directives[i + 1]
                if g and g.kind == "goto" and g.wx and g.wy and w.atPoint
                    and w.atPoint(g.wx, g.wy, g.radius or 12) ~= true then
                    return { action = "travel", wx = g.wx, wy = g.wy, zone = g.zone,
                             mapX = g.mapX, mapY = g.mapY, instance = g.instance,
                             radius = g.radius or 12,
                             why = ("travel to the innkeeper at %.0f, %.0f"):format(g.wx, g.wy) }
                end
                return nil
            end
        end
        return nil
    end
    -- THE INNKEEPER ERRAND RUNS ONCE PER VISIT TO THE STEP (2026-11-10, issue 59): it failed "not
    -- found" and, with no memo read here, the Polestar hold re-opened the step and ran it again
    -- every second (x12). The engine records the errand as `innkeeper` when it ends, success or not;
    -- the hold clears that memo every POLESTAR_HOLD_RETRY_SECS, which is the retry.
    d = (not svcDone("innkeeper")) and first(step, "sethome") or nil
    if d then
        local walk = bindWalk("sethome")
        if walk then return walk end
        return { action = "sethome", why = "make this inn the hearthstone home" }
    end
    -- WHERE THE HEARTHSTONE GOES, 58 uses. A service and not travel: it is a
    -- conversation with an innkeeper you are already standing next to, and it
    -- has to happen before the step's goto sends us somewhere else. The reverse
    -- form was handled as a gate up at rung 1.
    d = (not svcDone("innkeeper")) and first(step, "bindlocation") or nil
    if d and not d.reverse then
        local at = w.bindLocation and w.bindLocation()
        if at == nil or (at ~= d.areaId and at ~= d.areaName) then
            -- npcId IS THE CONTRACTED FIELD AND IT IS MISNAMED -- RXP's argument
            -- is an AREA id, and by the time the element reaches us RXP has
            -- already replaced it with the area NAME (functions.lua:2677), so
            -- there is usually no number to put here at all. areaName/areaId
            -- carry what actually exists; see the report.
            local walk = bindWalk("bindlocation")
            if walk then return walk end
            return { action = "bindlocation", npcId = d.areaId,
                     areaId = d.areaId, areaName = d.areaName,
                     why = "bind the hearthstone at "
                         .. tostring(d.areaName or d.areaId) }
        end
    end

    -- --- 6. travel ---------------------------------------------------------
    local arrived = false
    -- The grind rung's leash, when this step has one: the point and the radius
    -- the travel rung just measured against. See rung 6b.
    local leashX, leashY, leashR

    -- A GRIND STEP WHOSE TARGET IS MET IS OVER, WHEREVER WE STAND. Every rung
    -- above found nothing left to do, and on an xp step RXP waits for the xp
    -- element alone -- its gotos are textOnly (measured, see the mob rung). So
    -- there is no point to walk to: walking 100 yards back to a grind spot to
    -- call a finished grind finished is the "keeps going back" in the report.
    if hasXp and not xpUnmet then
        return { action = "done", why = "the grind target is reached" }
    end

    d = first(step, "goto") or first(step, "waypoint")
    -- A `.zone` WALK STILL TO DO AIMS AT THE ZONE WALK'S GOTO (issue #19, Tirisfal 10-12
    -- step 28 "Leave Undercity through the Sewers"). Rung 9's zonewalk walks to the step's
    -- LAST goto; this rung walked to the FIRST. Inside the first goto's 50 yd circle the
    -- step became a zonewalk, the walk to the last goto left the circle, and travel dragged
    -- it back, every 1.5 s for minutes. A ride (rung 6a) keeps the first goto: the tower's foot.
    if not retailFlavour and d and not step.sticky then
        local zw = first(step, "zone")
        local ride = zw and AA.Transport and AA.Transport.IsTransportText
            and AA.Transport.IsTransportText(zw.text)
        if zw and zw.map and w.mapId ~= zw.map and not ride then
            for i = #step.directives, 1, -1 do
                local g = step.directives[i]
                if (g.kind == "goto" or g.kind == "waypoint") and g.wx and g.wy then d = g break end
            end
        end
    end
    if d then
        local radius = d.radius or 12
        -- === A GRIND STEP GETS A LEASH, NOT A DOORSTEP ==================
        --
        -- A goto's radius is an ARRIVAL tolerance: stand here, within twelve
        -- yards. That is exactly wrong for a step whose instruction is to
        -- wander about killing things, and putting the grind rung after this
        -- one made the two fight. Measured live 2026-09-28, alternating every
        -- second or so, all on step 6:
        --
        --   route: step 6 -> grind   kill: approaching -- 11yd > approach 5
        --   route: step 6 -> travel  move -> 10674,770  13yd away
        --   route: step 6 -> grind   kill: approaching -- 11yd > approach 5
        --   route: step 6 -> travel  move -> 10674,770  13yd away
        --
        -- Chasing a boar took the character outside the twelve-yard circle, so
        -- travel won and dragged it back, so the chase never closed to the five
        -- yards it needed -- which is why the owner saw it "not actually
        -- attacking anything as a target lol".
        --
        -- So for a step with an unmet grind target the goto means "grind AROUND
        -- here", and only leaving the area is worth walking back for.
        local grindLeash = false
        for i = 1, #step.directives do
            local s = step.directives[i]
            if isGrind(s) and not xpReached(s, w) then
                grindLeash = true
            end
        end
        if grindLeash then
            radius = math.max(radius, GRIND_LEASH_YD)
            leashX, leashY, leashR = d.wx, d.wy, radius
        end
        -- === A `.cast`+`.use` ON A UNIT: THE GOTO IS WHERE THEY ARE ====
        -- (2026-10-20, "Use the [Symbol of Life] on Narm Faulk on the ground").
        -- Rung 8 walks to the unit; a 12 yd arrival circle here walked us back
        -- off it every other tick. While RXP still waits on the cast the point
        -- is an area, like a grind's.
        if first(step, "cast") and first(step, "use") then
            local up = RXP.UsePlan(step)
            if up and up.mode == "unit" then radius = math.max(radius, RXP.USE_AREA_YD) end
        end
        if w.atPoint(d.wx, d.wy, radius) ~= true then
            return { action = "travel", wx = d.wx, wy = d.wy, zone = d.zone,
                     mapX = d.mapX, mapY = d.mapY, instance = d.instance,
                     radius = radius, why = ("travel to %.0f, %.0f"):format(d.wx, d.wy) }
        end
        -- Arrived. FALL THROUGH rather than calling the step done: the rung
        -- below is the reason some of these walks exist.
        arrived = true
    end

    -- --- 6a. a zeppelin or a boat -------------------------------------------
    --
    -- Owner, 2026-10-14: "go UP the zeppelin tower, then take the zeppelin to
    -- trisfal glades. the bot went outside the tower then ran away". A `.zone`
    -- whose line names a transport, and we are not on that map yet: the ride
    -- is the step (AA.Transport). AFTER the goto, so the walk to the tower
    -- comes first. A `.zone` that is a WALK ("Leave Undercity through the
    -- Sewers") is not this rung's.
    do
        local zd = first(step, "zone")
        local isRide = zd and AA.Transport and AA.Transport.IsTransportText
            and AA.Transport.IsTransportText(zd.text)
        if isRide and w.mapId ~= zd.map then
            return { action = "transport", toMap = zd.map, text = zd.text,
                     why = tostring(zd.text) }
        end
    end

    -- --- 6b. grind ----------------------------------------------------------
    --
    -- AFTER travel on purpose. "Travel to Kharanos. Grind to 2005+/2800xp
    -- killing Crag Boars en-route" -- the step's goto is WHERE the grinding
    -- happens, so walking there first is following the instruction, not
    -- deferring it. A step with no goto grinds where we stand.
    for i = 1, #step.directives do
        local s = step.directives[i]
        if isGrind(s) and not xpReached(s, w) then
            local target
            local xp = s.xp or 0
            if xp < 0 then
                target = ("to %d xp short of level %s"):format(-xp, tostring(s.level))
            elseif xp >= 1 then
                target = ("to %d xp into level %s"):format(xp, tostring(s.level))
            elseif xp > 0 then
                target = ("to %d%% into level %s"):format(xp * 100, tostring(s.level))
            else
                target = ("to level %s"):format(tostring(s.level))
            end
            -- The mob directive rides along when the step names one ("killing
            -- Crag Boars"); with none, anything that gives xp will do.
            local m = first(step, "mob")
            -- === THE LEASH GOES WITH THE ACTION ==========================
            --
            -- The travel rung above walks us back the moment we are outside
            -- the leash, but the engine picking a mob knew nothing about it.
            -- Measured live 2026-10-01 on step 19, alternating every second
            -- with the character standing ON the edge and a mob beyond it:
            --
            --   route: step 19 -> travel  move -> -8780,-112  61yd  arriveWithin=60
            --   route: step 19 -> grind   kill: approaching -- 11yd > approach 5
            --
            -- One step toward the mob left the leash; one step back re-entered
            -- it. wx/wy/leash let the engine choose only what the travel rung
            -- will allow it to reach. All nil on a step with no goto.
            return { action = "grind", level = s.level, xp = s.xp,
                     names = m and m.names or nil,
                     wx = leashX, wy = leashY, leash = leashR,
                     why = "grind " .. target }
        end
    end

    -- --- 6c. A SKILL TO RAISE (RXP-16) ---------------------------------------
    -- `.skill lockpicking,80` with no skipstep is an OBJECTIVE RXP waits on
    -- (functions.lua:3456-3482); gateReason leaves it alone. A DEFINITE level
    -- under the target -> skillup; at or over it -> nothing; unread -> as
    -- before (noted). `objects` are the PICK/LOOT names the step colours
    -- ("Practice Lockboxes").
    for i = 1, #step.directives do
        local s = step.directives[i]
        if s.kind == "gate" and s.gate == "skill" and not s.skipstep and s.skill
            and type(s.level) == "number" and not s.reverseLogic then
            local have = w.skillLevel and w.skillLevel(s.skill, s.useMax)
            if type(have) ~= "number" then
                notes[#notes + 1] = ("skill: %s could not be read"):format(s.skill)
            elseif have < s.level then
                return { action = "skillup", skill = s.skill, target = s.level, have = have,
                         objects = RXP.LineNames(step, { { "FFDB2EEF", "RXP_PICK_" },
                             { "FF00BCD4", "RXP_LOOT_" } }) or step.lootNames,
                         why = ("raise %s from %d to %d"):format(s.skill, have, s.level) }
            end
        end
    end

    -- --- 7. EQUIP BY STAT, last ---------------------------------------------
    --
    -- 1,128 uses, and it is deliberately the LAST thing tried rather than sitting
    -- beside the explicit equip above. `.itemStat` names no item -- it names a
    -- bar the slot has to clear -- and the guide's own pattern is a vendor or a
    -- collect on the same step with the itemStat beside it (Alliance-1-13_Human
    -- .lua:194-198: goto, vendor 78, collect 2139, itemStat 16 ... <1.2). Put
    -- this rung any earlier and the bot stands still trying to upgrade with an
    -- item it has not walked to the vendor to buy yet.
    --
    -- Reaching here means rung 1 did NOT skip: either the equipped item falls
    -- short of the bar, or the stat could not be read. Both are "ask the engine
    -- to look", and AA.Equipping:StatShortfall answers nil when there is in fact
    -- nothing to do.
    for i = 1, #step.directives do
        local s = step.directives[i]
        if s.kind == "gate" and s.gate == "itemStat" and s.value then
            return { action = "itemStat", slot = s.slot, stat = s.stat,
                     op = s.op, value = s.value,
                     why = ("slot %d wants %s %s %s")
                         :format(s.slot, s.stat, s.op, tostring(s.value)) }
        end
    end

    -- --- 8. `.cast <spell>` + `.use <item>`: PRESS THE ITEM ----------------
    --
    -- Owner, 2026-10-19, 01-06 Durotar step 58: `.cast 8202 >>Use the [Earth
    -- Sapta]` / `.use 6635` (Forever Horde-01-12_Durotar.lua:1057-1061). The
    -- Sapta summons the Minor Manifestation of Earth that step 59 hands in to;
    -- nothing pressed it, this rung answered done, and the bot stood on the
    -- turn-in spot ("no giver is here") ping-ponging with the quest log.
    -- 2026-10-07 step 15 (`.cast 5809 .use 5251`) was the same shape.
    --
    -- RXP's predicate is the cast: it completes the element on
    -- UNIT_SPELLCAST_SUCCEEDED of a listed id (functions.lua:4817-4866), so
    -- this asks RXP (w.waitingOn) and acts only on a DEFINITE "still waiting
    -- on cast" with the item definitely in the bags. Unreadable -> done, as
    -- before: a nil is a question, and pressing on a guess repeats forever.
    --
    -- `.aura` BESIDE IT (RXP-09): RXP holds the step until the aura is on the
    -- unit (a negative id: until it is GONE, functions.lua:7803-7870). With
    -- every aura on the step DEFINITELY where RXP wants it, the press is not
    -- repeated; an unreadable aura (in combat it THROWS -- [CBAPI-1]) changes
    -- nothing.
    --
    -- A WEAPON TARGET (RXP-19): a stone, oil or poison is used ON the weapon.
    -- `useOnSlot` 16 (17 for an off-hand line) when the cast's id is the
    -- aura's, or the guide says "on your weapon"; `useOnSlots` {16, 17} for
    -- "on your weapons". The engine picks the slot after the press.
    --
    -- NO `.use` AT ALL: `.cast 8679 >> Use the [Instant Poison] on your weapons`
    -- (GuideVault_002.lua:2679) names the item only in its words. Its id is
    -- the step's `.itemcount` id when there is one, else the live id by name.
    do
        local cd, ud = first(step, "cast"), first(step, "use")
        local lone
        if cd and not ud and type(cd.text) == "string" then
            -- RXP's colour TOKENS survive CleanText ("|cRXP_WARN_Use the"): off.
            local ct = cd.text:gsub("|cRXP_%u+_", "")
            lone = ct:match("^[Uu]se the %[([^%]]+)%]") or ct:match("^[Uu]se your %[([^%]]+)%]")
                or ct:match("^[Uu]se %[([^%]]+)%]")
        end
        if cd and (ud and ud.itemId or lone) and type(cd.ids) == "table" and cd.ids[1]
            and (cd.unit == nil or cd.unit == "player")
            and w.waitingOn and w.itemCount then
            local waiting = w.waitingOn(step.index)
            local castOpen = false
            if type(waiting) == "table" then
                for i = 1, #waiting do if waiting[i] == "cast" then castOpen = true end end
            end
            local auraOk = RXP._AuraState(step, w)
            if auraOk == true then castOpen = false end
            local guideId = ud and ud.itemId or nil
            if lone and not guideId then
                for _, e in ipairs(each(step, "gate")) do
                    if e.d.gate == "itemcount" and e.d.ids and (e.d.op or 0) >= 0 then guideId = e.d.ids[1] break end
                end
            end
            local n = (castOpen and guideId) and w.itemCount(guideId) or nil
            -- BY NAME when the guide's id is not in the bags: Forever reissued
            -- ids (2026-10-20). w.itemIdByName answers the live id, or nil.
            local liveId = guideId
            local plan = (not lone) and RXP.UsePlan(step) or nil
            local byName = lone or (plan and plan.name)
            if castOpen and (n == 0 or (lone and n == nil)) and byName and w.itemIdByName then
                local id2 = w.itemIdByName(byName)
                if type(id2) == "number" then liveId, n = id2, 1 end
            end
            if castOpen and type(n) == "number" and n > 0 and liveId then
                -- ON A UNIT the prose names ("Use the [Symbol of Life] on Narm
                -- Faulk on the ground"): the engine targets it first.
                local onUnit = plan and plan.mode == "unit"
                local slot, slots = RXP._WeaponSlot(step, cd)
                return { action = "useitem", itemId = liveId, itemIds = ud and ud.itemIds or nil,
                         guideItemId = guideId, itemName = byName or nil,
                         spellIds = cd.ids,
                         useOn = onUnit and plan.units or nil,
                         useOnDead = onUnit and plan.dead or nil,
                         useOnSlot = slot, useOnSlots = slots,
                         why = ("use item %d (%s)"):format(liveId, tostring(cd.text or "the guide's .cast")) }
            end
        end
    end

    -- --- 8a. `.aura` + `.use`, NO `.cast`: GET THE BUFF (RXP-09) -------------
    -- `.aura 8899 >>Drink the [Water Sapta] ...` / `.use 6637` (GuideVault_002
    -- :12383-12384): the aura is the objective RXP waits on and the item gives
    -- it. Only a DEFINITE "not on us"; unreadable changes nothing.
    do
        local cd, ud = first(step, "cast"), first(step, "use")
        if not cd and ud and ud.itemId and w.itemCount and RXP._AuraState(step, w) == false then
            local liveId, n = ud.itemId, w.itemCount(ud.itemId)
            local plan = RXP.UsePlan(step)
            if n == 0 and plan and plan.name and w.itemIdByName then
                local id2 = w.itemIdByName(plan.name)
                if type(id2) == "number" then liveId, n = id2, 1 end
            end
            if type(n) == "number" and n > 0 then
                return { action = "useitem", itemId = liveId, itemIds = ud.itemIds, guideItemId = ud.itemId,
                         itemName = plan and plan.name or nil,
                         why = ("use item %d for the aura the step waits on"):format(liveId) }
            end
        end
    end

    -- --- 8b. A SPELL THE GUIDE SAYS TO CAST (RXP-13) -------------------------
    do
        local c = RXP._CastFor(step, w, notes)
        if c then return c end
    end

    -- --- 8c. CRAFT WHAT THE STEP COLLECTS (RXP-20) ---------------------------
    do
        local c = RXP._CraftFor(step, w, notes)
        if c then return c end
    end

    -- --- 8d. A CONTAINER TO OPEN, OR AN ITEM TO USE, WITH NO QUEST (RXP-18) --
    do
        local c = RXP._QuestlessUse(step, w)
        if c then return c end
    end

    -- --- 9. WHAT RXP STILL WAITS ON THAT NO RUNG ABOVE DOES ------------------
    --
    -- Each of these answered `done` while RXP's own step stayed incomplete, so
    -- the bot ran ahead of RXP's cursor and RXP never loaded the next guide
    -- (backlog fact 2). Each is a NEW action the engine must arm, or pass with
    -- a note (Wave 3, backlog fact 4).
    --
    -- `.destroy` (RXP-11): RXP completes it when the bag count is 0. Only a
    -- DEFINITE count above 0; the Hearthstone is never offered (owner O-2).
    for _, e in ipairs(each(step, "destroy")) do
        local x = e.d
        if x.itemId and not RXP.DESTROY_DENY[x.itemId] and w.itemCount then
            local n = w.itemCount(x.itemId)
            if type(n) == "number" and n > 0 then
                return { action = "destroy", itemId = x.itemId, itemName = x.itemName, count = n,
                         why = ("the guide says to destroy %s"):format(tostring(x.itemName or x.itemId)) }
            elseif n == nil then
                notes[#notes + 1] = ("destroy: item %d could not be counted"):format(x.itemId)
            end
        end
    end
    -- `.abandon` (RXP-10): RXP waits until NONE of the ids is in the log. Only a
    -- definite "in the log" names it; the engine acts only with the owner's
    -- switch on (O-1).
    for _, e in ipairs(each(step, "abandon")) do
        local held = {}
        for _, q in ipairs(e.d.questIds or {}) do
            if w.hasQuest(q) == true then held[#held + 1] = q end
        end
        if #held > 0 then
            return { action = "abandon", questIds = held, title = e.d.title,
                     why = ("the guide says to abandon quest %s"):format(table.concat(held, ", ")) }
        end
    end
    if not step.sticky then
        -- `.zone` that is a WALK (the census's "zone" bucket): RXP completes it
        -- when C_Map.GetBestMapForUnit("player") is the element's map
        -- (functions.lua:4661-4668). Not there yet -> get into that map. An
        -- unreadable map is a question, not an arrival: it is asked for, and
        -- noted. The ride form (a zeppelin / boat) was rung 6a.
        local zd = first(step, "zone")
        if zd and zd.map and w.mapId ~= zd.map then
            if w.mapId == nil then notes[#notes + 1] = "zone: the map could not be read" end
            local last
            for i = #step.directives, 1, -1 do
                local g = step.directives[i]
                if (g.kind == "goto" or g.kind == "waypoint") and g.wx and g.wy then last = g break end
            end
            return { action = "zonewalk", toMap = zd.map, text = zd.text,
                     wx = last and last.wx, wy = last and last.wy, zone = last and last.zone,
                     why = tostring(zd.text or ("go to map " .. zd.map)) }
        end
        -- A quest-less `.collect` (the census's "collect" bucket): RXP waits
        -- until the bags hold `qty` (functions.lua:2976-3110). A DEFINITE short
        -- count names it; `human` when the step names nothing to get it from.
        local f = RXP._FarmFor(step, w)
        if f then return f end
        -- `+text` checkboxes (the census's "(text)" bucket): only a human ticks
        -- them, and the bot never writes RXP's state (owner O-10). Said so,
        -- rather than answered done.
        local texts = {}
        for _, e in ipairs(each(step, "manual")) do
            if not e.d.optional then texts[#texts + 1] = e.d.text end
        end
        if #texts > 0 then
            return { action = "manual", texts = texts,
                     why = "RestedXP waits for its checkbox to be ticked by hand: " .. texts[1] }
        end
    end

    if arrived then return { action = "done", why = "arrived" } end
    return { action = "done", why = "nothing on this step applies" }
end

-- === WHAT A STEP WANTS THAT NO RUNG CARRIES OUT YET =====================
--
-- A step whose point is a conversation -- `.gossipoption`, `.skipgossip`,
-- `.skipgossipid` -- or a visit to the bank has no rung: the walk happens, the
-- step answers `done`, and nobody ever spoke to the NPC. RXP is still waiting
-- on that step, so from there the bot is ahead of RXP's cursor.
--
-- THE ACTION IS NOT CHANGED, ON PURPOSE. QuestEngine:_routeDo answers false
-- for an action it has no arm for (quest_engine.lua, the last line of the
-- function), _routeTick hands that tick to the quest log, and the route has no
-- clock of its own -- so a new action name would park the route on that step
-- for ever. Measured 2026-10-07: 677 TURNIN -> IDLE flips in three minutes on
-- a turn-in arm that kept answering false.
--
-- So the step still answers travel / done exactly as before, and what an arm
-- would need rides beside it:
--
--   interact = { reason = "gossip" | "bank" | "fly", names = { "Garryeth" },
--                wx, wy, radius,            -- the step's goto
--                gossipIds, gossipArgs,     -- what RXP will press
--                blocking,                  -- RXP waits on it (gossipoption)
--                bank = "deposit" | "withdraw", items = { 5996, ... },
--                fly = "IRONFORGE" | true } -- a `.fly` is on the step
--
-- The engine's arm for it is QuestEngine:_routeInteract (2026-10-07).
--
-- ONLY ON A STEP WITH BOTH A TARGET AND A GOTO -- an NPC to speak to and a
-- place to find them -- and only when the step's own answer was travel or
-- done, i.e. when no other rung is already going to that NPC.
-- WIDENED 2026-10-22 (the route census's fly / gossipoption / bankdeposit
-- buckets): the NPC may be the guide's FRIENDLY-coloured name when there is no
-- `.target`, the goto may be absent (the engine looks where it stands), and a
-- `.fly` or a bank visit with no name at all names the SERVICE instead
-- (`service = "flightmaster" | "banker"`) for the engine to find by kind.
-- `.emote` (RXP-22) is reason "emote": RXP's own DoEmote fires once the npc is
-- the target (functions.lua:6248-6255). `.gossip <npc>,<pages>` carries npcId
-- and pages.
local function interactFor(step, w)
    local t = RXP.First(step, "target")
    local g = RXP.First(step, "goto") or RXP.First(step, "waypoint")
    local names = (t and t.names and t.names[1]) and t.names
        or (type(step.friendlyNames) == "table" and step.friendlyNames[1] and step.friendlyNames) or nil

    local out
    for i = 1, #step.directives do
        local d = step.directives[i]
        if d.kind == "gossip" then
            out = out or { reason = "gossip" }
            if d.ids then
                out.gossipIds = out.gossipIds or {}
                for j = 1, #d.ids do out.gossipIds[#out.gossipIds + 1] = d.ids[j] end
            end
            if d.args and not out.gossipArgs then out.gossipArgs = d.args end
            if d.blocking then out.blocking = true end
            if d.npcId then out.npcId, out.pages = d.npcId, d.length end
        end
    end
    if not out then
        local e = RXP.First(step, "emote")
        if e and e.emote then out = { reason = "emote", emote = e.emote, npcId = e.npcId } end
    end
    if not out then
        for i = 1, #step.directives do
            local d = step.directives[i]
            if d.kind == "bank" then
                -- A deposit with none of the items in the bags is finished
                -- before it starts (functions.lua:5440). Only a DEFINITE zero
                -- for every item says so; a count we could not read is not
                -- "none", and a withdrawal needs the bank's contents, which
                -- nothing here can see.
                local nothing = d.bank == "deposit" and w.itemCount and d.items and true or false
                if nothing then
                    for j = 1, #d.items do
                        local n = type(d.items[j]) == "number" and w.itemCount(d.items[j], false)
                        if n ~= 0 then nothing = false end
                    end
                end
                if not nothing then
                    out = { reason = "bank", bank = d.bank, items = d.items }
                    break
                end
            end
        end
    end
    -- === `.fly` IS THE SAME SHAPE: OPEN THE NPC, RXP DOES THE REST ========
    --
    -- Read from RXP's source 2026-10-07 (functions.lua:2809-2860). With
    -- enableFPAutomation on and the step active, the element presses the taxi
    -- option on GOSSIP_SHOW (addon.SelectGossipType("taxi"), :2836) and on
    -- TAXIMAP_OPENED finds the node whose name contains `location` and calls
    -- TakeTaxiNode (:2839-2853). It completes when UnitOnTaxi is true (:2855).
    -- So the bot's whole part is to open the flight master the step names.
    --
    -- `fly` rides on a gossip interact too (`.skipgossip` + `.fly`, four steps
    -- in the Alliance guides), where the reason stays "gossip": one NPC, one
    -- interaction, and the engine needs to know a flight may follow it.
    local flyD = RXP.First(step, "fly")
    if flyD then
        out = out or { reason = "fly" }
        out.fly = flyD.location or true
    end
    if not out then return nil end
    if names then
        out.names = names
    elseif out.reason == "fly" or out.fly then
        out.service = "flightmaster"
    elseif out.reason == "bank" then
        out.service = "banker"
    elseif out.reason == "emote" or (out.reason == "gossip" and out.npcId) then
        -- Nobody NAMED, but RXP's own npc id (the one it checks the target
        -- against), or an emote made where the guide's point is. The engine's
        -- guide-interact arm finds the NPC by that id (guide_interact.lua).
        out.names = nil
    else
        return nil   -- a conversation with nobody named: nothing to open
    end
    if g and g.wx and g.wy then
        out.wx, out.wy, out.radius = g.wx, g.wy, g.radius
    end
    return out
end

-- === WHAT THE GUIDE SAYS TO USE, AND ON WHAT (2026-10-20) ================
--
-- Owner: "bot also doesnt know to use the quest item at the location (again),
-- can we not somehow parse all guides which say use item X AT location or ON
-- NPC. this is a joke now. see this a lot."
--
-- Every Forever guide step that uses an item was counted and run through this
-- file and the engine (tools/test_guide_use_items.lua, the report is
-- MD/classic_beta/guide-use-item-audit.md). The shapes, all from the guides' own
-- prose -- RXP has no directive for "where" or "on whom", only `.use <id>`:
--
--   on a unit     "Use your [Taming Rod] on a Swoop at max range"   (+ `.mob Swoop`)
--                 "Use [Executor's Motivator] on any Deathguard"     (no list at all)
--                 "Use the [Symbol of Life] on Narm Faulk on the ground" (a corpse)
--   on an object  "Use [quest item] at the Moonkin Stone" (PICK colour)
--   at a place    "Use the [Winterhoof Cleansing Totem] at the Well" -- NO `.use`
--                 at all: only the prose and the step's goto
--                 "Fill your [Empty Brown Waterskin] in the watering hole"
--   where you are "Use the [Knife Set] to create [Fish Chunks]"
--
-- So the plan is read off the step's own lines (`step.lines`, raw: textures and
-- colours intact), one sentence at a time, never across a bracket ("[E.C.A.C.]").
-- An item is the bracketed name behind an inline texture after a use verb. A
-- step WITHOUT `.use` counts only when the sentence BEGINS with the verb and says
-- "the"/"your" before the bracket, or the guide colours it LOOT: "Use [Ambush] on
-- the Drones" and "Use your [Cooking] profession" are spells, "You may have to use
-- a [Minor Healing Potion]" is advice.
--
-- RXP.UsePlan(step) -> nil, or
--   { name, ids, mode = "unit" | "object" | "place" | "self" | "startQuest",
--     units = { names }, asleep, dead, objects = { names }, summon }
-- PURE: reads the step, nothing else. Cached on the step table (ours).
RXP.USE_AREA_YD = 40
local USE_VERB = { use = true, using = true, uses = true, fill = true, smash = true, throw = true,
    place = true, drink = true, open = true, put = true, apply = true, combine = true, attach = true,
    plant = true, click = true, read = true }
local OTHER_VERB = { cast = true, train = true, learn = true, buy = true, equip = true, eat = true,
    create = true, cook = true, make = true, craft = true, kill = true, loot = true }
local USE_PREP = { "on", "at", "near", "next to", "in front of", "beside", "by", "into", "inside",
    "in", "under", "over", "onto", "upon", "around" }
local NOUN_SKIP = { a = true, an = true, the = true, any = true, sleeping = true, burning = true,
    nearby = true, each = true, one = true, some = true }
local NOUN_STOP = { at = true, ["in"] = true, inside = true, ["and"] = true, to = true, ["while"] = true,
    ["until"] = true, when = true, whenever = true, near = true, on = true, from = true, ["for"] = true,
    with = true, ["if"] = true, ["then"] = true, as = true, by = true, around = true, before = true,
    after = true, it = true, this = true, that = true, max = true, range = true }

local function usePlain(s)
    s = s:gsub("|T.-|t", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cRXP_%u+_", ""):gsub("|r", "")
    s = s:gsub("::%d+", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

-- The names a colour marks in one line (resolved hex or the token form).
local function useColoured(line, hex, token)
    local out = {}
    for body in line:gmatch("|c(.-)|r") do
        local nm
        if body:sub(1, 8):upper() == hex then nm = body:sub(9)
        elseif body:sub(1, #token) == token then nm = body:sub(#token + 1) end
        if nm then
            nm = usePlain(nm)
            if nm ~= "" then out[#out + 1] = nm end
        end
    end
    return out
end

-- A name out of `list` that the phrase names: whole, singular, or (units only)
-- by a first word of 4+ letters. "the Flutterflies" finds "Flutterfly".
local function useFind(list, phrase, firstWord)
    if type(list) ~= "table" or not phrase then return nil end
    local low = phrase:lower()
    low = low .. " | " .. low:gsub("([%a']+)", function(w2) return singular(w2) end)
    for _, n in ipairs(list) do
        local l = n:lower()
        if low:find(l, 1, true) or low:find(singular(l), 1, true) then return n end
    end
    if firstWord then
        for _, n in ipairs(list) do
            local f = n:lower():match("^(%S+)")
            if f and #f > 3 and low:find(f, 1, true) then return n end
        end
    end
    return nil
end

-- The noun phrase at the start of `s`, articles off, up to a stop word:
-- "any Deathguard in and around Brill" -> "Deathguard".
local function useNoun(s)
    local out, started = {}, false
    for w2 in s:gmatch("([%w'%-%.]+)") do
        local bare = w2:gsub("[%.,!]$", "")
        local l = bare:lower()
        if not started and NOUN_SKIP[l] then
            -- an article before the name
        elseif NOUN_STOP[l] then
            break
        else
            started = true
            out[#out + 1] = bare
            if w2:find("[%.,!]$") then break end
        end
    end
    if #out == 0 then return nil end
    return table.concat(out, " ")
end

function RXP.UsePlan(step)
    if type(step) ~= "table" or type(step.directives) ~= "table" then return nil end
    if step._usePlan ~= nil then return step._usePlan or nil end
    local plan
    local ok = pcall(function()
        local useD = RXP.First(step, "use")
        local hasUse = useD ~= nil
        local lines = type(step.lines) == "table" and step.lines or {}
        local targets = RXP.Names(step, "target") or {}
        local mobs = RXP.Names(step, "mob") or {}
        local scans = RXP.Names(step, "unitscan") or {}
        local enemy, friendly, picks = {}, {}, {}
        for _, L in ipairs(lines) do
            local t = type(L) == "table" and L.text
            if type(t) == "string" then
                for _, n in ipairs(useColoured(t, "FFFF5722", "RXP_ENEMY_")) do enemy[#enemy + 1] = singular(n) end
                for _, n in ipairs(useColoured(t, "FF00FF25", "RXP_FRIENDLY_")) do friendly[#friendly + 1] = n end
                for _, n in ipairs(useColoured(t, "FFDB2EEF", "RXP_PICK_")) do picks[#picks + 1] = n end
            end
        end
        -- the use sentence
        local m
        for _, L in ipairs(lines) do
            local t = type(L) == "table" and L.text
            if m or type(t) ~= "string" then break end
            local marked = t:gsub("%b[]", function(b) return (b:gsub("%.", "\1")) end)
            marked = marked:gsub("([%.!])%s", "%1\2"):gsub("\n", "\2")
            for sent in (marked .. "\2"):gmatch("([^\2]*)\2") do
                if m then break end
                sent = sent:gsub("\1", ".")
                local pos, lastEnd, verb, initial = 1, nil, nil, false
                while not m do
                    local s, e, inner = sent:find("|T[^|]*|t%[(.-)%]", pos)
                    if not s then break end
                    local before = usePlain(sent:sub((lastEnd or 0) + 1, s - 1))
                    local words, v, ini = {}, nil, false
                    for w2 in before:gmatch("([%a']+)") do words[#words + 1] = w2:lower() end
                    for i = 1, #words do
                        if USE_VERB[words[i]] or OTHER_VERB[words[i]] then
                            v = words[i]
                            ini = (not lastEnd) and (i == 1 or (i == 2 and words[1] == "spam"))
                        end
                    end
                    if not v and lastEnd then
                        local gap = before:lower()
                        if gap == "" or gap == "and" or gap == "or" or gap == "," or gap == "and the"
                            or gap == "and your" then v, ini = verb, initial end
                    end
                    verb, initial, lastEnd = v, ini, e
                    if v and USE_VERB[v] then
                        local after = usePlain(sent:sub(e + 1))
                        local al = after:lower()
                        local loot = inner:upper():find("|CFF00BCD4", 1, true) ~= nil
                            or inner:find("|cRXP_LOOT_", 1, true) ~= nil
                        local the = before:lower():find("the$") ~= nil or before:lower():find("your$") ~= nil
                        local itemish = hasUse or loot or (ini and the and v ~= "using")
                        if al:find("^profession") or al:find("^in your profession") or al:find("macro", 1, true)
                            or al:find("^if ") or al:find("^when ") or al:find("if needed", 1, true)
                            or al:find("^as needed") then itemish = false end
                        if itemish then m = { name = usePlain(inner), after = after, verb = v } end
                    end
                    pos = e + 1
                end
            end
        end
        if not m then return end
        -- every `.use` id on the step: a step can carry two buttons (the Horn of
        -- Awakening beside the Phial of Scrying); the engine takes the one in
        -- the bags whose name is the prose's, then these in order
        local ids
        for _, d in ipairs(step.directives) do
            if d.kind == "use" and type(d.itemIds) == "table" then
                for _, id in ipairs(d.itemIds) do ids = ids or {}; ids[#ids + 1] = id end
            end
        end
        if not ids then
            -- the collect that names it (Winterhoof totem: no `.use`, no id)
            for _, d in ipairs(step.directives) do
                if d.kind == "collect" and type(d.itemName) == "string" and d.itemName:lower() == m.name:lower()
                    and d.itemId then ids = { d.itemId } break end
            end
        end
        plan = { name = m.name, ids = ids, verb = m.verb }
        local after, al = m.after, m.after:lower()
        local text = type(step.text) == "string" and step.text:lower() or ""
        -- "Don't start the quest for the [Ship Schedule] yet" (GuideVault_001.lua
        -- :27165, RXP-18.2) is the OPPOSITE of a quest start: the use there is
        -- opening the Pirate's Footlocker.
        local negated = text:find("don't start", 1, true) or text:find("do not start", 1, true)
            or text:find("start the quest[^%.!]-%f[%a]yet%f[%A]")
        if not negated and (text:find("start the quest", 1, true) or text:find("to accept the quest", 1, true)
            or text:find("to start it", 1, true) or text:find("to begin the quest", 1, true)) then
            plan.mode = "startQuest"
            return
        end
        plan.summon = (al:find("to summon", 1, true) or al:find("to call forth", 1, true)) and true or nil
        plan.thenKill = al:find("kill", 1, true) and true or nil
        local prep, rest
        for _, p in ipairs(USE_PREP) do
            local r = al:match("^" .. p .. "%s+(.*)")
            if r then prep, rest = p, after:sub(#p + 2) break end
        end
        if not prep then
            local r = al:match("^to %a+.-%s+at%s+(.*)") or al:match("^to %a+.-%s+near%s+(.*)")
            if r then prep, rest = "at", r end
        end
        -- on / at a gameobject the guide colours PICK
        local obj = rest and useFind(picks, rest, false)
        if obj then plan.mode, plan.objects = "object", { obj } return end
        if prep == "on" and not plan.summon and not al:find("^on your") then
            local rl = rest:lower()
            local u = useFind(targets, rest, true) or useFind(mobs, rest, true) or useFind(scans, rest, true)
                or useFind(enemy, rest, true) or useFind(friendly, rest, true)
            if not u and (rl:find("^him") or rl:find("^her[%s%.]") or rl == "her" or rl:find("^it[%s%.]")
                    or rl == "it" or rl:find("^them")) then
                u = mobs[1] or targets[1] or scans[1]
            end
            if not u then
                u = useNoun(rest)
                -- "place it on the ground" is a place, not a unit
                if u and (u:lower() == "ground" or u:lower() == "floor" or u:lower():find("^your")) then u = nil end
                u = u and singular(u) or nil
            end
            if u then
                plan.mode, plan.units = "unit", { u }
                -- every name the step lists for that unit kind rides along
                for _, list in ipairs({ mobs, targets }) do
                    for _, n in ipairs(list) do
                        if n ~= u and (n:lower():find(u:lower(), 1, true) or u:lower():find(n:lower(), 1, true)) then
                            plan.units[#plan.units + 1] = n
                        end
                    end
                end
                plan.asleep = rl:find("sleeping", 1, true) and true or (text:find("sleeping", 1, true) and true) or nil
                plan.dead = (rl:find("on the ground", 1, true) or rl:find("corpse", 1, true)) and true or nil
                return
            end
        end
        -- the unit the prose names without "on": "Find Kyle. Use the meat to feed him",
        -- "Use the Horn whenever Kerlonian falls asleep next to him"
        if not plan.summon and (al:find("^to feed") or al:find("^to wake") or al:find("whenever", 1, true)
                or al:find("next to him", 1, true) or al:find("^to heal")) then
            local u = useFind(scans, text, true) or useFind(targets, text, true) or useFind(friendly, text, true)
            if u then plan.mode, plan.units = "unit", { u } return end
        end
        if al:find("^on your") then plan.mode = "self" return end
        local g = RXP.First(step, "goto") or RXP.First(step, "waypoint")
        if (prep and prep ~= "on") or plan.summon then
            plan.mode = g and "place" or "self"
            plan.place = rest
            return
        end
        if RXP.First(step, "complete") or RXP.First(step, "collect") then
            plan.mode = g and "place" or "self"
            return
        end
        plan.mode = "self"
    end)
    if not ok then plan = nil end
    step._usePlan = plan or false
    return plan
end

-- === CAST A SPELL ON A FRIENDLY NPC (RXP-14, 2026-10-22) =================
--
-- The Priest's first class quest of every race (5624 Guard Roberts,
-- Alliance-1-13_Human.lua:1114-1117) and the Undead Paladin's 90902:
--
--   >>|cRXP_WARN_Cast|r |T..|t[Lesser Heal (Rank 2)] |cRXP_WARN_and|r |T..|t[Power
--     Word: Fortitude] |cRXP_WARN_on|r |cRXP_FRIENDLY_Guard Roberts|r
--   .complete 5624,1
--
-- No `.cast` element: the spells exist only in the prose, and the objective
-- counter is the predicate (as for an item use). A line whose first word is
-- "Cast", with bracketed spells and an "on" followed by FRIENDLY-coloured
-- names -> { spells = { names, rank suffix off }, units = { names, singular } }.
-- nil otherwise ("Cast [Frost Nova] and run" has no "on"). Cached on the step.
function RXP.CastPlan(step)
    if type(step) ~= "table" or type(step.lines) ~= "table" then return nil end
    if step._castPlan ~= nil then return step._castPlan or nil end
    local plan
    pcall(function()
        for _, L in ipairs(step.lines) do
            local t = type(L) == "table" and L.text
            if type(t) == "string" then
                local p = usePlain(t)
                if p:lower():find("^cast%s") then
                    local onAt = p:lower():find("%]%s+on%s")
                    if onAt then
                        local spells = {}
                        for b in p:sub(1, onAt):gmatch("%[([^%]]+)%]") do
                            local nm = b:gsub("%s*%(Rank %d+%)%s*$", "")
                            spells[#spells + 1] = nm
                        end
                        -- The unit as the step's `.target` spells it ("Injured
                        -- Deathguards" -> target "Injured Deathguard"; "Guard
                        -- Roberts" stays), else as written then singular.
                        local units
                        local f = nestedNames(t, "FF00FF25", "RXP_FRIENDLY_")
                        if f then
                            units = {}
                            local targets = RXP.Names(step, "target") or {}
                            local seenU = {}
                            local function addU(n)
                                if not seenU[n:lower()] then seenU[n:lower()] = true; units[#units + 1] = n end
                            end
                            for _, n in ipairs(f) do
                                local s = singular(n)
                                for _, tn in ipairs(targets) do
                                    if tn:lower() == n:lower() or tn:lower() == s:lower() then addU(tn) end
                                end
                                if #targets == 0 then addU(n); addU(s) end
                            end
                            if #units == 0 then
                                for _, n in ipairs(f) do addU(n); addU(singular(n)) end
                            end
                        end
                        if #spells > 0 and units then
                            plan = { spells = spells, units = units }
                            return
                        end
                    end
                end
            end
        end
    end)
    step._castPlan = plan or false
    return plan
end

-- === PICK POCKET, NEVER KILL (RXP-17, 2026-10-22) =========================
-- `>>|T..|t[Pick Pocket] the |cRXP_ENEMY_Malformed Defias Drone|r. Loot it for the
-- Defias Tower Key` (Alliance-11-20.lua:5750) / `>>Use [Pick Pocket] on
-- |cRXP_ENEMY_Gemela|r` (GuideVault_002.lua:2441): the item comes ONLY from the
-- pocket, so killing the mob first loses it. A line that BEGINS with [Pick
-- Pocket] (or "Use [Pick Pocket]") and names ENEMY creatures; with `.mob`
-- lines, only the names they list. "Train [Pick Pocket]" and "You must be in
-- [Stealth] to use [Pick Pocket]" are not this.
function RXP.PickPocketNames(step)
    if type(step) ~= "table" or type(step.lines) ~= "table" then return nil end
    local mobs = RXP.Names(step, "mob")
    local out, seen = {}, {}
    for _, L in ipairs(step.lines) do
        local t = type(L) == "table" and L.text
        if type(t) == "string" then
            local p = usePlain(t):lower()
            if p:find("^%[pick pocket%]") or p:find("^use %[pick pocket%]") then
                for _, n in ipairs(nestedNames(t, "FFFF5722", "RXP_ENEMY_") or {}) do
                    local s = singular(n)
                    local ok = not mobs
                    for _, mname in ipairs(mobs or {}) do
                        if mname:lower() == n:lower() or mname:lower() == s:lower() then ok = true; s = mname end
                    end
                    if ok and not seen[s:lower()] then seen[s:lower()] = true; out[#out + 1] = s end
                end
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- === A POLESTAR QUEST STEP WITH NO `.use` BORROWS ONE (2026-11-08) ========
-- Quest 5441 "Lazy Peons": the Foreman's Blackjack (16114) is used ON SLEEPING
-- Lazy Peons. The Polestar step carries only `complete | mob Lazy Peon | goto`,
-- so the work rung got a plain kill of a neutral sleeper and looped forever.
-- RestedXP's guide for the same quest has `.target Lazy Peon` + `.use 16114`
-- and the prose "on sleeping Lazy Peons". Two sources, in order:
--   (a) the RestedXP guides in `_G.RXP.guides`, the step whose `.complete`
--       names the same questId and that has a `.use` (read-only, in memory);
--   (b) AA.Polestar.USE_FALLBACK[questId] = { itemId, onNames, asleep }.
-- Only `use`, `target` (when the step has none) and the use prose are merged,
-- and only for src == "alt_a"; RestedXP steps are never touched. The result is
-- a COPY (the original step is not mutated), cached on the original. A source
-- that cannot be read is a question: nothing is borrowed, nothing is cached.
local borrowIdx = { guides = nil, n = -1, byQuest = nil }

local function borrowIndex()
    local G = AA.Host.RXP
    if type(G) ~= "table" then return nil end
    local okG, guides = pcall(function() return G.guides end)
    if not okG or type(guides) ~= "table" then return nil end
    local n = 0
    for _ in pairs(guides) do n = n + 1 end
    if n == 0 then return nil end
    if borrowIdx.byQuest and borrowIdx.guides == guides and borrowIdx.n == n then
        return borrowIdx.byQuest
    end
    local keys = {}
    for k, g in pairs(guides) do
        if type(g) == "table" and type(g.steps) == "table" then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local by = {}
    for _, k in ipairs(keys) do
        local g = guides[k]
        for i = 1, #g.steps do
            local raw = g.steps[i]
            local els = type(raw) == "table" and raw.elements or nil
            if type(els) == "table" then
                local hasUse, qids = false, {}
                for j = 1, #els do
                    local e = els[j]
                    if type(e) == "table" then
                        if e.tag == "use" then hasUse = true
                        elseif e.tag == "complete" and num(e.questId) then qids[#qids + 1] = num(e.questId) end
                    end
                end
                if hasUse and #qids > 0 then
                    for _, q in ipairs(qids) do
                        if not by[q] then by[q] = { raw = raw, index = i, guide = str(g.name) } end
                    end
                end
            end
        end
    end
    borrowIdx.guides, borrowIdx.n, borrowIdx.byQuest = guides, n, by
    return by
end

-- -> { use = directive, target = directive|nil, text = string|nil } or nil
local function borrowFor(qid, wantTarget)
    local out
    local okI, by = pcall(borrowIndex)
    local hit = okI and by and by[qid] or nil
    if hit then
        local okN, ns = pcall(RXP.NormaliseStep, hit.raw, hit.index, hit.guide)
        if okN and type(ns) == "table" then
            local u = RXP.First(ns, "use")
            if u and (u.itemId or u.itemIds) then
                out = { use = { kind = "use", itemId = u.itemId, itemIds = u.itemIds },
                        text = ns.text }
                local t0 = RXP.First(ns, "target")
                local t = wantTarget and t0 or nil
                if t and type(t.names) == "table" and t.names[1] then
                    out.target = { kind = "target", names = t.names }
                end
                if t0 and type(t0.names) == "table" and t0.names[1] then
                    out.onNames = t0.names
                    out.asleep = type(ns.text) == "string" and ns.text:lower():find("sleep", 1, true) ~= nil or nil
                    if not out.asleep and type(ns.lines) == "table" then
                        for _, L in ipairs(ns.lines) do
                            if type(L) == "table" and type(L.text) == "string"
                                and L.text:lower():find("sleep", 1, true) then out.asleep = true break end
                        end
                    end
                end
            end
        end
    end
    local P = AA and AA.Polestar
    local fb = type(P) == "table" and type(P.USE_FALLBACK) == "table" and P.USE_FALLBACK[qid] or nil
    if out then
        -- The RestedXP data supplied the item; the explicit table fills what its
        -- prose did not say (live 2026-11-08: RestedXP registered but its text
        -- gave no "sleeping" -> plain mode, awake peons pressed 4 times).
        if type(fb) == "table" then
            if not out.onNames and type(fb.onNames) == "table" and fb.onNames[1] then out.onNames = fb.onNames end
            if not out.asleep and fb.asleep then out.asleep = true end
        end
        return out
    end
    if type(fb) == "table" and num(fb.itemId) then
        out = { use = { kind = "use", itemId = fb.itemId, itemIds = { fb.itemId } } }
        if type(fb.onNames) == "table" and fb.onNames[1] then
            out.onNames, out.asleep = fb.onNames, fb.asleep and true or nil
        end
        if wantTarget and type(fb.onNames) == "table" and fb.onNames[1] then
            out.target = { kind = "target", names = fb.onNames }
            out.text = "Use the item on " .. (fb.asleep and "sleeping " or "") .. fb.onNames[1] .. "s"
        end
    end
    return out
end

function RXP.BorrowUse(step)
    if type(step) ~= "table" or step.src ~= "alt_a" or type(step.directives) ~= "table" then return step end
    if step._useBorrowed then return step._useBorrowed end
    if RXP.First(step, "use") then return step end
    local hasTarget = RXP.First(step, "target") ~= nil
    local ds = step.directives
    for i = 1, #ds do
        local d = ds[i]
        if type(d) == "table" and d.kind == "complete" and num(d.questId) then
            local b = borrowFor(num(d.questId), not hasTarget)
            if b then
                local nd = {}
                for j = 1, i do nd[#nd + 1] = ds[j] end
                nd[#nd + 1] = b.use
                if b.target then nd[#nd + 1] = b.target end
                for j = i + 1, #ds do nd[#nd + 1] = ds[j] end
                local copy = {}
                for k, v in pairs(step) do copy[k] = v end
                copy.directives = nd
                copy._usePlan, copy._useBorrowed = nil, nil
                local kinds = {}
                for k, v in pairs(step.kinds or {}) do kinds[k] = v end
                kinds.use = (kinds.use or 0) + 1
                if b.target then kinds.target = (kinds.target or 0) + 1 end
                copy.kinds = kinds
                if type(b.text) == "string" and b.text ~= "" then
                    copy.text = ((type(step.text) == "string" and step.text or "") .. " " .. b.text):gsub("^ ", "")
                end
                copy._borrowedUse = { onNames = b.onNames, asleep = b.asleep }
                step._useBorrowed = copy
                return copy
            end
        end
    end
    return step
end

-- THE PUBLIC DOOR. Same contract as ever -- one step and the world in, one
-- action out -- with three things added to the action, none of which changes
-- what the action IS:
--
--   useItemId / useItemIds   the item a `.use` on the step names
--   interact                 see interactFor
--   gateUnknown              the conditions that could not be read, as a list
--                            of short notes; absent when every one was read
--
-- A `skip` carries none of them: the step is not going to be done.
function RXP.StepAction(step, w)
    if type(step) ~= "table" or type(w) ~= "table" then return nil end
    if type(step.directives) ~= "table" then return nil end
    if step.src == "alt_a" then
        local okB, bs = pcall(RXP.BorrowUse, step)
        if okB and type(bs) == "table" then step = bs end
    end
    local notes = {}
    local a = stepAction(step, w, notes)
    if type(a) ~= "table" or a.action == "skip" then return a end

    local u = RXP.First(step, "use")
    if u and u.itemId then
        a.useItemId, a.useItemIds = u.itemId, u.itemIds
    end
    -- === `.use` BESIDE `.target`: THE ITEM IS USED *ON* THAT NPC (2026-10-19)
    --
    -- Owner, Lazy Peons (5441): "didn't target lazy peon, tries to use
    -- blackjack to him ... keeps trying to use it again even the npc is already
    -- awake". Forever/Horde-01-12_Durotar.lua:418-425 is `.complete 5441,1` /
    -- `.target Lazy Peon` / `.use 16114` and the prose "Use the [Foreman's
    -- Blackjack] on sleeping Lazy Peons". The work action carried useItem and
    -- nothing about WHO, so the engine pressed the item at the step's spot
    -- with no target. `useOn` is the step's own target names; `useOnAsleep`
    -- is the guide's own word "sleeping" in the step text -- only a unit that
    -- reads asleep is a valid target then (the engine's _useOnUnit).
    if a.action == "work" and type(step.lootNames) == "table" then a.lootNames = step.lootNames end
    -- === THE GUIDE'S OWN WORDS DECIDE THE USE (RXP.UsePlan, 2026-10-20) ====
    -- A plan read off the prose wins over the older guesses below: `.target`
    -- is often the NPC to talk to AFTER the use (Lunaclaw Spirit beside "Use
    -- [quest item] at the Moonkin Stone"), and a step with no `.use`
    -- at all ("Use the [Winterhoof Cleansing Totem] at the Well") was never an
    -- item use. A plan that STARTS a quest is the accept arm's, not the work's:
    -- pressing it mid-kill opens a quest page nobody accepts, every 5 s.
    local plan = (a.action == "work") and RXP.UsePlan(step) or nil
    if plan and plan.mode == "startQuest" then
        a.useItem = nil
    elseif plan then
        a.useItem = true
        a.useItemName = plan.name
        if not a.useItemId and plan.ids then a.useItemId, a.useItemIds = plan.ids[1], plan.ids end
        a.useMode = plan.mode
        if plan.mode == "unit" then
            a.useOn, a.useOnAsleep, a.useOnDead = plan.units, plan.asleep, plan.dead
            -- the use IS the errand (a Taming Rod's beast): never fought --
            -- unless the guide says to kill it after ("and kill him")
            a.useNoKill = not plan.thenKill or nil
        elseif plan.mode == "object" then
            a.useAtObject = plan.objects
        end
    elseif u and a.action == "work" and (RXP.First(step, "mob")
            or (type(step.enemyNames) == "table" and step.enemyNames[1])) then
        -- A `.use` the prose never mentions, on a KILL step (Moonstalkers with
        -- the Horn of Awakening's button beside them): a convenience button, not
        -- the errand. Pressed at the goto it would stand in for the kill.
        a.useItem = nil
    end
    if u and a.action == "work" and not plan then
        a.useOn = RXP.Names(step, "target")
        local txt = type(step.text) == "string"
            and step.text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") or nil
        -- === OR THE `.unitscan` THE PROSE NAMES (Kyle, 2026-10-20) =========
        -- Owner: "its chasing Kyle, but its not using item named 'Tender
        -- Strider Meat' ON kyle". Forever 06-12 Mulgore: `.complete 99411,1` /
        -- `.unitscan Kyle the Frenzied` / `.use 33009`, prose "Find Kyle. Use
        -- the [Tender Strider Meat] to feed him". No `.target`, so the item
        -- was never aimed at anybody. A unitscan is a watch list in RXP, so it
        -- is the use's unit only when the step's prose names it (its first
        -- word: "Kyle" for "Kyle the Frenzied").
        if not a.useOn and txt then
            local scan = RXP.Names(step, "unitscan")
            if scan then
                local low = txt:lower()
                for i = 1, #scan do
                    local w = type(scan[i]) == "string" and scan[i]:match("^(%S+)")
                    if w and low:find(w:lower(), 1, true) then a.useOn = scan; break end
                end
            end
        end
        if a.useOn and txt and txt:lower():find("sleep", 1, true) then
            a.useOnAsleep = true
        end
        -- The item by NAME too: Forever reissued ids, and the guide's `.use
        -- 33009` is item 287505 in the live bags (measured 2026-10-20).
        local inm = txt and (txt:match("[Uu]se the %[([^%]]+)%]") or txt:match("[Uu]se %[([^%]]+)%]"))
        if inm then a.useItemName = inm end
    end
    -- === A TAME IS THE ERRAND (hunter's Taming the Beast, 2026-11-08) ======
    -- The Polestar adapter's `tame` directive (kill goal whose text is the rod's
    -- spell): the Taming Rod is used ON the beast, which is never fought.
    -- act.tame lets the engine hold the rotation's fire through the channel and
    -- look after a pet that is already out.
    if a.action == "work" or a.action == "kill" then
        local tm = RXP.First(step, "tame")
        if tm and not a.questId then a.questId = tm.questId end
        if tm and a.questId and type(tm.names) == "table" and tm.names[1] then
            a.action = "work"
            a.useItem, a.useMode, a.tame = true, "unit", tm.spellId or true
            a.useOn, a.useOnAsleep, a.useOnDead, a.useNoKill = tm.names, nil, nil, true
            a.useItemName = tm.itemName
            if tm.itemId then a.useItemId, a.useItemIds = tm.itemId, { tm.itemId } end
        end
    end
    -- === A BORROWED USE IS THE ERRAND (Lazy Peons, measured live 2026-11-08) ===
    -- The kill-step rule above ("a `.use` the prose never mentions, beside a
    -- mob") cleared useItem on the borrowed step, so the engine's use arm never
    -- ran and the kill arm hunted a sleeping, neutral peon. A use borrowed by
    -- RXP.BorrowUse names its unit and is never fought.
    local bor = step._borrowedUse
    if bor and a.action == "work" and a.useItemId and a.questId then
        a.useItem = true
        a.useOn = a.useOn or bor.onNames
        if a.useOn and a.useOn[1] then
            a.useOnAsleep = a.useOnAsleep or bor.asleep or nil
            a.useNoKill = true
        end
    end
    -- === A SPELL CAST ON A FRIENDLY NPC IS THE OBJECTIVE (RXP-14) ========
    -- Only on a `.complete` work step with no `.use`: the engine targets the
    -- named unit and casts each spell (Wave 3/4 arm); the counter is the
    -- predicate.
    if a.action == "work" and not u and a.questId then
        local isComplete, own = false, nil
        for _, e in ipairs(each(step, "complete")) do
            if e.d.questId == a.questId then
                isComplete = true
                -- A plan the directive carries itself (the Polestar adapter's
                -- "Heal N <unit>" objective, 2026-11-21): used when the prose has none.
                if not own and type(e.d.castOn) == "table" and type(e.d.castOn.units) == "table"
                    and e.d.castOn.units[1] and type(e.d.castOn.spells) == "table" and e.d.castOn.spells[1] then
                    own = e.d.castOn
                end
            end
        end
        local cp = isComplete and (RXP.CastPlan(step) or own) or nil
        if cp then a.castOn = cp end
    end
    -- === PICK POCKET, NEVER KILL (RXP-17) =================================
    if a.action == "work" then
        local pp = RXP.PickPocketNames(step)
        if pp then a.pickpocket, a.pickpocketNames = true, pp end
    end
    -- === AN ESCORT QUEST (2026-10-19, bug 11) ============================
    -- Owner, Lost in the Shadows (99123): "if someone else is escorting it we
    -- try to talk to him at the same time ... when i manually accepted we
    -- started to run away from the zone and the quest failed; we should
    -- escort it". The guide says so in words only: "This starts an escort
    -- quest" on the pick-up, "Escort Pal'juh out of Kolkar Crag" on the work
    -- step (Forever Durotar:1373-1394). Flagged, with WHO (the step's own
    -- `.target`), and the engine's ESCORT mode does the rest.
    if (a.action == "accept" or a.action == "work") and type(step.text) == "string"
        and step.text:lower():find("escort", 1, true) then
        a.escort = true
        a.escortNames = RXP.Names(step, "target")
            or (type(a.giver) == "string" and { a.giver }) or nil
    end
    -- POLESTAR says it in the directive, not in the prose (2026-11-09, Lost in
    -- the Shadows live: the step text is the area name and a note, never the
    -- word "escort", so the engine ran the work step as a hunt and the escort
    -- failed twice). An accept / complete directive with escort = true flags
    -- the step; the NPC is the directive's own, else the step's target.
    if (a.action == "accept" or a.action == "work") and not a.escort and type(step.directives) == "table" then
        for i = 1, #step.directives do
            local d = step.directives[i]
            if type(d) == "table" and d.escort == true and (d.kind == "accept" or d.kind == "complete")
                and (not a.questId or d.questId == a.questId) then
                a.escort = true
                a.escortNames = (type(d.escortNames) == "table" and d.escortNames)
                    or RXP.Names(step, "target")
                    or (type(a.giver) == "string" and { a.giver }) or nil
                break
            end
        end
    end
    -- === TALK TO IT, THEN FIGHT IT (2026-10-20) ==========================
    -- Owner, Sparring Match (99108, Forever Mulgore:651-656): `.complete
    -- 99108,1` / `.target Novice Warrior` / `.skipgossip`, prose "Talk to a
    -- Novice Warrior, then defeat it in combat". The NPC is friendly until its
    -- option is pressed. A work step with a gossip directive and someone to
    -- speak to carries WHO (the `.target`, else the guide's FRIENDLY-coloured
    -- name) and WHICH option; the engine's _doTalkFirst does the rest.
    if a.action == "work" and not a.escort and not a.useOn and not (plan and plan.mode ~= "startQuest") then
        local g
        for i = 1, #step.directives do
            if step.directives[i].kind == "gossip" then g = step.directives[i]; break end
        end
        local who = g and (RXP.Names(step, "target")
            or (type(step.friendlyNames) == "table" and step.friendlyNames[1] and step.friendlyNames))
        if who then
            a.talkFirst = { names = who, gossipArgs = g.args, gossipIds = g.ids }
        end
    end
    if a.action == "travel" or a.action == "done" then
        a.interact = interactFor(step, w)
    end
    -- The world object the step names, beside a hand-in or a pick-up -- see
    -- stepObjects. Absent when the step names none.
    if (a.action == "accept" or a.action == "turnin") and type(step.objects) == "table" then
        a.objects, a.objectIds = step.objects, step.objectIds
    end
    -- === A QUEST STARTED BY AN ITEM LYING ON THE GROUND (2026-10-20) ======
    --
    -- Owner, 01-06 Mulgore step 25: "bot is not interacting with the map on
    -- the floor?". The step is goto / `.collect 4851,1,781` (itemName "Dirt-
    -- stained Map") / `.accept 781` / `.use 4851` and the prose "Loot the
    -- [Dirt-stained Map] on the ground. Use it to start the quest". It names
    -- no NPC and no `.target`, so the accept arm stood on the spot "and they
    -- are not here -- waiting", with the gameobject "Dirt-stained Map" under
    -- the character. The engine's accept arm already USES a quest-starting item
    -- that is in the bags (C_Container.GetContainerItemQuestInfo); what was
    -- missing is getting it there. So an accept with no giver and no object of
    -- its own, on a step that COLLECTS an item for that same quest, names that
    -- item as the world object to open (the accept arm's _routeQuestObject:
    -- exact name, within 40 yd, ObjectInteract -- auto-loot takes it). Once it
    -- is in the bags the existing item-use path starts the quest.
    if a.action == "accept" and a.objects == nil and (a.giver == nil or a.giver == "")
        and type(a.questId) == "number" then
        -- POLESTAR SHAPE (Troll step 28, quest 830): `accept item=4881` with no
        -- npc, after a quest-less `collect item=4881 from="Benedict's Chest"
        -- fromKind="object" fromId=3239`. The collect carries no quest, so it is
        -- matched by the accept's own item id, and the OBJECT it comes from is
        -- the thing to open (its entry as well as its name).
        local acceptItem
        for _, e in ipairs(each(step, "accept")) do
            if e.d.questId == a.questId and type(e.d.itemId) == "number" then acceptItem = e.d.itemId end
        end
        for _, e in ipairs(each(step, "collect")) do
            local c = e.d
            local mine = c.questId == a.questId or (acceptItem ~= nil and c.itemId == acceptItem)
            if mine and ((type(c.itemName) == "string" and c.itemName ~= "")
                    or type(c.fromObject) == "string") then
                local n = w.itemCount and c.itemId and w.itemCount(c.itemId) or nil
                -- In the bags already (or unreadable): the use path's, not ours.
                if n == 0 then
                    a.objects = { type(c.fromObject) == "string" and c.fromObject or c.itemName }
                    if type(c.fromObjectId) == "number" then a.objectIds = { c.fromObjectId } end
                    a.lootItemId = c.itemId
                    a.startItemId, a.startItemName = c.itemId, c.itemName
                    a.why = ("loot the %s to start %s"):format(c.itemName, tostring(a.title or a.questId))
                end
                break
            end
        end
    end
    -- === "USE IT TO START THE QUEST", AND THE STEP DOES NOT ACCEPT IT ======
    -- (2026-10-20, ADV Elwynn "Kill Defias Bandits. Loot them for the [Westfall
    -- Deed]. Use the [Westfall Deed] to start the quest": `.collect 1972,1,184`
    -- and no `.accept 184`.) With the item in the bags and its quest neither in
    -- the log nor handed in, the step's errand is that pick-up: the accept arm
    -- uses a quest-starting item it finds in the bags.
    if (a.action == "travel" or a.action == "done") then
        local sp = RXP.UsePlan(step)
        if sp and sp.mode == "startQuest" then
            for _, e in ipairs(each(step, "collect")) do
                local c = e.d
                if c.questId and type(c.itemName) == "string" and c.itemName:lower() == sp.name:lower()
                    and w.hasQuest(c.questId) == false and w.isTurnedIn(c.questId) == false then
                    local n = w.itemCount and c.itemId and w.itemCount(c.itemId) or nil
                    if n == 0 and w.itemIdByName then
                        if type(w.itemIdByName(c.itemName)) == "number" then n = 1 end
                    end
                    if type(n) == "number" and n > 0 then
                        a = { action = "accept", questId = c.questId, startItemName = c.itemName,
                              why = ("use the %s to start quest %d"):format(c.itemName, c.questId) }
                    end
                    break
                end
            end
        end
    end
    -- The item a hand-in step SUMMONS its giver with ("Place the [Phial of
    -- Scrying] on the ground ... Click the Phial of Scrying"): by the prose's
    -- name, for _routeSummonItem -- the step's first `.use` can be another
    -- button (the Horn of Awakening).
    if a.action == "turnin" or a.action == "accept" then
        local sp = RXP.UsePlan(step)
        if sp and sp.mode ~= "startQuest" and sp.mode ~= "unit" then
            a.summonItemName, a.summonItemIds = sp.name, sp.ids
        end
    end
    if #notes > 0 then a.gateUnknown = notes end
    -- === THE STEP WORKS A QUEST WE DO NOT HAVE (2026-10-19) ===============
    --
    -- Owner: "we went to kill Sarkoth before accepted quest, killed it, then
    -- went to vendor things, went then to accept sarkoth quest and then killed
    -- sarkoth again (quest id 790)". Forever/Horde-01-12_Durotar.lua:173 is
    -- goto / `.complete 790,1` / `.mob Sarkoth`, one step after the accept.
    -- With 790 NOT in the log rung 3 (rightly) did not work it -- and the
    -- goto rung then answered TRAVEL to Sarkoth's spot, so the bot walked into
    -- him with no quest, killed him for nothing, and only later went back.
    --
    -- The rungs stay as they are; the fact rides on the action instead:
    -- `needsQuest` is a quest this step's objectives belong to that is
    -- DEFINITELY not in the log and DEFINITELY not handed in, and that the
    -- step does not itself pick up. The engine (QuestEngine:_routeObtainFirst)
    -- answers it by going to get the quest first. Unreadable is not "not in
    -- the log" -- a nil from either reader leaves the action as it was.
    if a.action == "travel" or a.action == "done" or a.action == "kill" then
        local accepts = {}
        for _, e in ipairs(each(step, "accept")) do
            if e.d.questId then accepts[e.d.questId] = true end
        end
        for _, e in ipairs(each(step, "complete")) do
            local q = e.d.questId
            if q and not e.d.optional and not accepts[q]
                and w.hasQuest(q) == false and w.isTurnedIn(q) == false then
                a.needsQuest = q
                break
            end
        end
    end
    return a
end

-- === THE CLIENT HALF OF THE NEW GATES ====================================
--
-- StepAction stays pure: it reads the world it is handed. This is that world's
-- new members, read off the client in ONE place so the engine's _routeWorld
-- can take them with a single merge and so they can be tested with the globals
-- faked (tools/test_rxp_conditions.lua, section 12).
--
--   itemCount(id, includeBank) -> number | nil
--   skillLevel(name, useMax)   -> number | nil
--   money, mapId               -> number | nil
--   zoneText, subZoneText      -> string | nil      ("" is a reading)
--   xpStepSkipping             -> boolean | nil     (nil = RXP's default, on)
--
-- EVERY ONE ANSWERS nil WHEN IT CANNOT READ, and the gates treat nil as "do the
-- step". Laundered through AA.UnwrapNum / AA.Unwrap like every other client
-- read in this project; measured plain on classic_beta 2026-10-07
-- (GetItemCount(6948) = 1, GetMoney() = 25126, neither secret) but that was out
-- of combat, and a read that is plain out of combat proves nothing about it in
-- combat.
--
-- THE SKILL READER IS RXP'S OWN CACHE, READ AND NOT REFRESHED.
-- `RXP.currrentSkillLevel` (their spelling, RXPGuides.lua:397) is the table
-- GetSkillLevel answers from -- measured `cooking=52, blacksmithing=1,
-- mining=3, firstaid=86`. Calling GetSkillLevel would refresh it, and would
-- also WRITE addon state, which this file does not do. So a skill the cache
-- does not hold is "unknown", never "not learned": RXP's own -1 for that case
-- is only safe to say after a refresh we are not making. On WoW: Forever the
-- reader asks the client's skill list first (see r.skillLevel), which CAN say
-- "not learned"; the cache is the fallback.
function RXP.LiveReaders()
    local function numOf(v)
        if AA.UnwrapNum then return AA.UnwrapNum(v) end
        if type(v) == "number" then return v end
        return nil
    end
    local function strOf(v)
        if AA.Unwrap then v = AA.Unwrap(v) end
        if type(v) == "string" then return v end
        return nil
    end
    local function read(fn)
        local v
        local ok = pcall(function() v = fn() end)
        if not ok then return nil end
        return v
    end

    local r = {}

    r.itemCount = function(id, includeBank)
        if type(id) ~= "number" then return nil end
        local n = read(function()
            local f = GetItemCount or (C_Item and C_Item.GetItemCount)
            if not f then return nil end
            return numOf(f(id, includeBank and true or false))
        end)
        if type(n) ~= "number" then return nil end
        if n == 0 then
            -- functions.lua:6190-6197: an item that is WORN counts as one.
            -- (The toy half of that rule is retail-only.)
            local worn = read(function()
                local f = GetInventoryItemID
                if not f then return false end
                for slot = 1, 19 do
                    if numOf(f("player", slot)) == id then return true end
                end
                return false
            end)
            if worn == true then return 1 end
        end
        return n
    end

    -- The LIVE id of a bag item by its name, or nil: Forever reissued ids, and
    -- the guide's `.use 6635` need not be the id in the bags (2026-10-20). The
    -- name is the slot's itemName, else its hyperlink's [Name]; exact,
    -- case-folded. An unreadable slot is not a match.
    r.itemIdByName = function(name)
        if type(name) ~= "string" or name == "" then return nil end
        local want = name:lower()
        return read(function()
            local C = C_Container
            if not (C and C.GetContainerNumSlots and C.GetContainerItemInfo) then return nil end
            for bag = 0, 4 do
                for slot = 1, (numOf(C.GetContainerNumSlots(bag)) or 0) do
                    local info = C.GetContainerItemInfo(bag, slot)
                    if type(info) == "table" then
                        local nm = strOf(info.itemName)
                        if not nm then
                            local link = strOf(info.hyperlink)
                            nm = link and link:match("%[([^%]]+)%]") or nil
                        end
                        if nm and nm:lower() == want then return numOf(info.itemID) end
                    end
                end
            end
            return nil
        end)
    end

    -- WoW: Forever FIRST ASKS THE CLIENT, by skill line id ([CBAPI-31.1]).
    -- RXP's cache never holds a skill the character has not learned, so on its
    -- own it can only ever say "unknown" for one, and a step gated on "no
    -- Herbalism" was worked for ever (#106, Camping 101: Herbalism). A nil
    -- line is "not learned" ONLY while the skill list reads at all
    -- (GetNumSkillLines() > 0) -- then -1, RXP's own value for that case
    -- (RXPGuides.lua:489). The rule and the ids are aa/systems/exploration.lua's
    -- E._skill and aa/systems/looting.lua's (393 Skinning). Anything else, or a
    -- read that fails, falls through to RXP's cache below.
    local SKILL_LINE = { firstaid = 129, cooking = 185, herbalism = 182,
                         mining = 186, skinning = 393 }
    local function clientSkill(name)
        local forever = false
        pcall(function() forever = AA.Flavour ~= nil and AA.Flavour:Get() == "classic_beta" end)
        local line = forever and SKILL_LINE[name:lower()]
        if not line then return nil end
        return read(function()
            local C = C_SkillInfo
            if type(C) ~= "table" or type(C.GetSkillLineInfoByID) ~= "function" then return nil end
            local info = C.GetSkillLineInfoByID(line)
            if info == nil then
                local n = numOf(C.GetNumSkillLines())
                if type(n) == "number" and n > 0 then return -1 end
                return nil
            end
            if type(info) ~= "table" then return nil end
            return numOf(info.rank)
        end)
    end

    r.skillLevel = function(name, useMax)
        if type(name) ~= "string" or useMax then return nil end
        local live = clientSkill(name)
        if type(live) == "number" then return live end
        return read(function()
            local G = AA.Host.RXP
            local t = type(G) == "table" and G.currrentSkillLevel
            if type(t) ~= "table" then return nil end
            local v = t[name]
            if type(v) ~= "number" then return nil end
            return v
        end)
    end

    r.money = read(function()
        local f = GetMoney
        return f and numOf(f()) or nil
    end)
    if type(r.money) ~= "number" then r.money = nil end

    -- What the bags would sell for, in copper: sellPrice * stackCount over
    -- bags 0-4. Out: quest items (class 12), items flagged hasNoValue, and a
    -- sell price of 0 (soulbound/unsellable). The price is C_Item.GetItemInfo's
    -- 11th return -- plain GetItemInfo is NIL on classic_beta (CBAPI-21),
    -- measured 2026-10-19: Splintered Tusk 7098 = 6c, Ruined Pelt 4865 = 5c.
    -- Returns sum, exact: exact is false when some slot or price could not be
    -- read, so the sum is a lower bound. nil when there is no container API.
    -- Bags only -- the guide's "(including your armor)" is not counted, which
    -- can only make a loot goal take longer.
    r.vendorValue = function()
        local sum, exact
        local ok = pcall(function()
            local C = C_Container
            if not (C and C.GetContainerNumSlots and C.GetContainerItemInfo) then return end
            local CI = C_Item
            local get = (CI and CI.GetItemInfo) or GetItemInfo
            sum, exact = 0, get ~= nil
            for bag = 0, 4 do
                local okN, n = pcall(C.GetContainerNumSlots, bag)
                n = okN and numOf(n) or nil
                if type(n) ~= "number" then exact = false; n = 0 end
                for slot = 1, n do
                    local okI, info = pcall(C.GetContainerItemInfo, bag, slot)
                    if not okI then exact = false
                    elseif type(info) == "table" then
                        local id, cnt = numOf(info.itemID), numOf(info.stackCount)
                        local noValue = info.hasNoValue
                        if AA.Unwrap then noValue = AA.Unwrap(noValue) end
                        if noValue == true then
                            -- worth nothing at a vendor
                        elseif not (id and cnt and get) then
                            exact = false
                        else
                            local okP, _, _, _, _, _, _, _, _, _, _, price, cls = pcall(get, id)
                            price, cls = okP and numOf(price) or nil, okP and numOf(cls) or nil
                            if type(price) ~= "number" then
                                exact = false
                            elseif price > 0 and cls ~= 12 then
                                sum = sum + price * cnt
                            end
                        end
                    end
                end
            end
        end)
        if not ok or type(sum) ~= "number" then return nil end
        return sum, exact
    end

    r.mapId = read(function()
        local C = C_Map
        return C and C.GetBestMapForUnit and numOf(C.GetBestMapForUnit("player")) or nil
    end)
    if type(r.mapId) ~= "number" then r.mapId = nil end

    r.zoneText = read(function() return GetZoneText and strOf(GetZoneText()) or nil end)
    r.subZoneText = read(function() return GetSubZoneText and strOf(GetSubZoneText()) or nil end)

    -- Where the hearthstone is bound, as the client names it ("Valley of
    -- Trials" on 2026-10-13) -- the string RXP compares a `.bindlocation`
    -- area name against (functions.lua:2700). A FUNCTION, like itemCount: the
    -- gate rung calls it. nil when it cannot be read.
    r.bindLocation = function()
        return read(function() return GetBindLocation and strOf(GetBindLocation()) or nil end)
    end

    -- Seconds left on a cooldown: 0 when ready, nil when it cannot be read.
    -- "item" and "spell" only -- RXP's other three kinds (action, pet,
    -- inventory) are not read here and answer nil.
    --
    -- _G.GetItemCooldown, which RXP itself calls, is NIL on classic_beta;
    -- C_Container.GetItemCooldown(6948) and C_Item.GetItemCooldown(6948) both
    -- answered 0, 0 for a ready hearthstone (2026-10-13).
    r.cooldownLeft = function(kind, id)
        if type(id) ~= "number" then return nil end
        return read(function()
            local start, duration
            if kind == "item" then
                local f = (C_Container and C_Container.GetItemCooldown)
                    or (C_Item and C_Item.GetItemCooldown) or GetItemCooldown
                if not f then return nil end
                start, duration = f(id)
            elseif kind == "spell" then
                local C = C_Spell
                if not (C and C.GetSpellCooldown) then return nil end
                local info = C.GetSpellCooldown(id)
                if type(info) ~= "table" then return nil end
                start, duration = info.startTime, info.duration
            else
                return nil
            end
            start, duration = numOf(start), numOf(duration)
            if not (start and duration) then return nil end
            if start <= 0 or duration <= 0 then return 0 end
            local left = (start + duration) - GetTime()
            if left < 0 then left = 0 end
            return left
        end)
    end

    -- RXP's own "still waiting on" for step i, as RXP:WaitingOn answers it
    -- (a list of tags, {} when done, nil when unreadable). The `.cast` +
    -- `.use` rung asks it: only RXP saw the cast it is waiting for.
    r.waitingOn = function(i)
        local okW, v = pcall(function() return RXP:WaitingOn(i) end)
        if okW and type(v) == "table" then return v end
        return nil
    end

    -- === READERS FOR THE 2026-10-22 RUNGS (RXP fix backlog, Wave 2) =======
    -- Same rule as every reader here: nil when it cannot read. None of these
    -- is MEASURED on classic_beta yet -- see the Wave 2 report's live list.

    -- RXP's own reputation fields for a faction: standing, bottom, top, earned
    -- (addon.GetFactionInfoByID's 3rd-6th returns, functions.lua:3655). GUESS:
    -- GetFactionInfoByID exists here; C_Reputation.GetFactionDataByID's table
    -- is read as the same four when it does not.
    r.reputation = function(faction)
        if type(faction) ~= "number" then return nil end
        local okR, s, b, t, e = pcall(function()
            local f = GetFactionInfoByID
            if f then
                local _, _, st, bo, to, ea = f(faction)
                return numOf(st), numOf(bo), numOf(to), numOf(ea)
            end
            local C = C_Reputation
            if C and C.GetFactionDataByID then
                local d = C.GetFactionDataByID(faction)
                if type(d) ~= "table" then return nil end
                return numOf(d.reaction), numOf(d.currentReactionThreshold),
                    numOf(d.nextReactionThreshold), numOf(d.currentStanding)
            end
            return nil
        end)
        if not okR or not (s and b and t and e) then return nil end
        return s, b, t, e
    end

    -- Dead or a ghost (`.showwhiledead`): true / false / nil.
    -- A flag read: the classic API answers 1/true or a PLAIN nil for "no"; a
    -- value that does not unwrap (a secret) is nil -- unread.
    local function flag(f, ...)
        if not f then return nil end
        local raw = f(...)
        if raw == nil or raw == false then return false end
        local v = raw
        if AA.Unwrap then v = AA.Unwrap(v) end
        if v == true or v == 1 then return true end
        if v == false then return false end
        return nil
    end
    r.isDead = read(function() return flag(UnitIsDeadOrGhost, "player") end)

    -- In combat: true / false / nil (the `.cast` rung never casts in one).
    r.inCombat = read(function() return flag(UnitAffectingCombat, "player") end)

    -- An aura on a unit: true / false / nil. THROUGH Unlock and OUT OF COMBAT
    -- only ([CBAPI-1]: a bare aura read THROWS, and in combat even the unlocked
    -- path is unmeasured) -- and AA.CombatAuras's positive evidence first. A
    -- read that answered nothing is "absent"; a read that threw is nil.
    r.hasAura = function(unit, spellId)
        if type(spellId) ~= "number" then return nil end
        unit = unit or "player"
        local CA = AA.CombatAuras or (AA.Engine and AA.Engine.CombatAuras)
        if CA and CA.Remains then
            local okC, left = pcall(CA.Remains, CA, unit, spellId)
            if okC and type(left) == "number" and left > 0 then return true end
        end
        if r.inCombat ~= false then return nil end
        local U, C = (AA.Host and AA.Host.Unlock), C_UnitAuras
        if not (U and C) then return nil end
        local okA, a = pcall(function()
            if unit == "player" and C.GetPlayerAuraBySpellID then return U(C.GetPlayerAuraBySpellID, spellId) end
            if C.GetUnitAuraBySpellID then return U(C.GetUnitAuraBySpellID, unit, spellId) end
            error("no aura reader")
        end)
        if not okA then return nil end
        return type(a) == "table"
    end

    -- A PET spellbook ability (`.train` of a pet family spell, RXP-15): RXP's
    -- addon.IsPlayerSpell includes IsSpellKnown(id, true) (RXPGuides.lua:315-318).
    r.knowsPetSpell = function(id)
        if type(id) ~= "number" then return nil end
        return read(function()
            local f = IsSpellKnown
            if not f then return nil end
            local v = f(id, true)
            if AA.Unwrap then v = AA.Unwrap(v) end
            if v == true then return true end
            if v == false then return false end
            return nil
        end)
    end

    -- RXPCData.skipDailies (RXP-05): RXP completes a `.daily` outright when on.
    r.skipDailies = read(function()
        local D = RXPCData
        if type(D) ~= "table" then return nil end
        local v = D.skipDailies
        if v == true or v == false then return v end
        if v == nil then return false end
        return nil
    end)

    r.xpStepSkipping = read(function()
        -- Spelled out, not chained with `and`: a chain answers FALSE when RXP
        -- is not loaded, and false here means "the operator switched xp
        -- skipping off" -- the opposite of "could not read".
        local G = AA.Host.RXP
        if type(G) ~= "table" or type(G.settings) ~= "table" then return nil end
        local p = G.settings.profile
        if type(p) ~= "table" then return nil end
        local v = p.enableXpStepSkipping
        if v == true or v == false then return v end
        return nil
    end)

    return r
end

function RXP.Describe(step)
    if type(step) ~= "table" then return nil end
    local d = RXP.First(step, "accept")
    if d then return "Pick up " .. questLabel(d) end
    d = RXP.First(step, "turnin")
    if d then return "Hand in " .. questLabel(d) end
    d = RXP.First(step, "collect")
    if d then
        return ("Collect %s%s"):format(d.itemName or ("item " .. tostring(d.itemId)),
            d.qty and (" x" .. tostring(d.qty)) or "")
    end
    d = RXP.First(step, "mob")
    if d then return "Kill " .. table.concat(d.names, ", ") end
    d = RXP.First(step, "train")
    if d then return "Train " .. (d.title or ("spell " .. tostring(d.spellId))) end
    if RXP.First(step, "trainer") then return "Visit the class trainer" end
    if RXP.First(step, "flightpoint") then return "Get the flight point" end
    if RXP.First(step, "vendor") then return "Visit a vendor" end
    d = RXP.First(step, "target")
    if d then return "Talk to " .. table.concat(d.names, ", ") end
    d = RXP.First(step, "goto") or RXP.First(step, "waypoint")
    if d then return ("Travel to %.0f, %.0f"):format(d.wx, d.wy) end
    return step.text
end

function RXP:Init()
    local ok, why = self:Available()
    if ok then
        local info = self:GuideInfo()
        AA.Log:Info(LOG, "guide '%s' loaded: %d steps, for %s (%s).",
            tostring(info.name), info.stepCount,
            tostring(info.defaultFor), tostring(info.enabledFor))
    else
        AA.Log:Debug(LOG, "no guide: %s", tostring(why))
    end
end

AA.RXP = RXP
return RXP
