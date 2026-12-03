-- aa/systems/trainer.lua -- AA.Trainer: learning at an open trainer window.
--
-- Owner, 2026-10-13: "RestedXP guides ask us to train professions -- probe my
-- live game window so you know how to train professions correctly."
--
-- A guide step that says "train" used to end at the quest engine's _routeLearn,
-- which read GetTrainerServiceInfo as (name, rank, category). On this client the
-- order is (name, category, icon, ...), so every row read as "not available" and
-- every visit learned nothing; and what it would have bought was "the named
-- spell, then everything else affordable" -- which at a profession trainer is
-- every recipe on the list.
--
-- THIS MODULE WALKS NOWHERE AND OPENS NOTHING. It is handed a goal while a
-- trainer window is up, and it:
--
--   reads     the list, as rows (Trainer.Read)
--   decides   the one row the goal asks for (Trainer.Decide) -- pure
--   acts      ONE purchase per call, then waits for proof (Trainer:Visit)
--   closes    the window when it is finished
--
-- === MEASURED (classic_beta 1.60.1.70338, 2026-10-13, the blacksmithing
-- trainer Dwukk, npc 3174, read-only through the agent bridge) ===============
--
--   GetTrainerServiceInfo(i)      name, category, icon, n, subText, subCategory
--                                 category: "available" | "unavailable" | "used"
--   GetTrainerServiceCost(i)      copper [, true] -- the second return was true
--                                 on "Apprentice Blacksmith" and absent on all
--                                 22 recipes. The frame's own selection code
--                                 raises the CONFIRM_PROFESSION box off it
--                                 (ClassTrainerFrame.showDialog read true with
--                                 that row selected).
--   GetTrainerServiceSkillLine(i) "Blacksmithing" on every row
--   GetTrainerServiceItemLink(i)  nil on the profession row, a link on a recipe
--   IsTradeskillTrainer()         true        C_Trainer.GetTrainerType()  2
--   GetProfessions()              4           GetProfessionInfo(4) = "Mining",
--                                 icon, 4, 75, 2, 11, 186 (the skill line id)
--   Constants.ProfessionConsts.NUM_PRIMARY_PROFESSIONS   2
--   TRAINER_SHOW reaches a host frame (AA.ServiceLearn counted 3 that session).
--   RestedXP's own trainer automation was OFF on that profile
--   (RXP.settings.profile.enableTrainerAutomation read nil), so nothing else
--   was going to buy the row.
--
-- === NOT MEASURED, AND HOW EACH IS SETTLED ================================
--
-- Nothing below has been done on the live client; no purchase was made while
-- probing. Each is judged by its OUTCOME and logged the first time it happens:
--
--   * BuyTrainerService(i) from bot code. Tried first (through Unlock, as
--     [CBAPI-1] has it). "accepted" means the row stopped reading available,
--     or the spell reads known, or the profession appeared, or the purse fell
--     by the price -- never that the call returned.
--   * The frame's own Train button (ClassTrainer_SetSelection, then
--     ClassTrainerTrainButton:Click(), then the CONFIRM_PROFESSION box when it
--     comes up). The fallback, tried ONCE, only when the call above threw or
--     changed nothing in CONFIRM_SECS.
--   * Whether a secondary profession's first row carries the cost flag. A row
--     without it is taken as the profession row only when it is the single
--     available row of that skill line with no item link (see professionRows).
--   * What GetTrainerServiceSkillLine answers at a CLASS trainer, and whether
--     IsTradeskillTrainer() is false there. "Everything" is bought only when
--     it reads a definite false.
--
-- === RXP WAVE 4, PACKAGE P4-E (2026-10-22), classic_beta ONLY ============
--
--   RXP-33  "Train your pet spells" / "Upgrade your pet's abilities" ->
--           KindFor "pet_trainer"; the list is bought by the generic rule.
--   RXP-38  "your level N spells" is the list; "2h"/"1h" are spelled out
--           ("Train 2h Swords" -> the row "Two-Handed Swords"); "X and Y" is
--           both rows; mount / riding training is bought when the guide
--           calls for it (owner, 2026-10-22: no switch -- O-4's
--           quest.buy_mount is gone), within buy.reserve, and refused while
--           the flavour cannot be read.
--   RXP-15  a pet ability (learned by fighting, or already in the PET's book,
--           IsSpellKnown(id, true)) is not a trainer errand: Allowed says no.
--   RXP-40  every `.train` id on the step is ONE visit (goal.wants); only those
--           rows are bought, each proved by IsSpellKnown before the next; a
--           spell that reads known is never bought again; buy.reserve holds.
--           Trainer.Describe logs what the window was, once per visit -- the
--           first class / pet trainer read live is in that line.
--   RXP-41  Trainer.Locate: where a step that names no place should go (the
--           guide's own harvested trainers, then the claims), wider than the
--           engine's 500 yd.
-- Every other flavour keeps the behaviour above this note (see forever()).
--
-- NEVER: a row the goal did not ask for; a purchase in combat; a purchase that
-- leaves the purse under buy.reserve; a NEW primary profession when the slots
-- are full (nothing is ever unlearned); a second purchase before the first is
-- proved.
local Host, AA = ...

-- The active Guide Provider's reader; AA.RXP itself by default (and when AA.Guide is absent).
local function guide() return (AA.Guide and AA.Guide()) or AA.RXP end

local LOG = "Trainer"

local Trainer = {
    name = "Trainer",
    _v = nil,       -- the visit in hand
    _last = nil,    -- what the last finished visit reported
    _path = nil,    -- "api" | "button": the purchase path that last WORKED
    _env = nil,     -- tests: a table of the client's global names
    _now = nil,     -- tests: the clock
}

Trainer.cfg = {
    -- How long one purchase is given to show its effect.
    CONFIRM_SECS = 3,
    -- The call, then the button. Two unproved purchases end the visit.
    TRIES = 2,
    -- A long list at a class trainer must not hold the route; the same bound
    -- the quest engine used (LEARN_MAX_PER_VISIT).
    MAX_PER_VISIT = 25,
    -- How long the window is given to go after CloseTrainer.
    CLOSE_SECS = 2,
    -- A visit not ticked for longer than this was interrupted, not waiting.
    TICK_GAP = 1,
    -- RXPGuides functions.lua:2597, addon.SelectGossipType("trainer").
    GOSSIP_ICON = 132058,
    -- Gossip first, window second (Cook Torka, 2026-11-08): how long a visit
    -- waits for the trainer window after the gossip option was pressed (or
    -- for a window that has not arrived), and how often the option is pressed.
    OPEN_SECS = 8,
    GOSSIP_PRESS_SECS = 2,
}

-- Skill line ids of the professions that take a primary slot, and of the ones
-- that do not. 186 (Mining) and 129 / 185 (First Aid / Cooking) are measured
-- ([CBAPI-31.1]); the rest are the same ids every client build has used, and
-- the NAMES below are the fallback when a line id cannot be read.
Trainer.PRIMARY_LINES = { [164] = true, [165] = true, [171] = true, [182] = true,
                          [186] = true, [197] = true, [202] = true, [333] = true,
                          [393] = true, [755] = true, [773] = true }
Trainer.PRIMARY_NAMES = { ["alchemy"] = true, ["blacksmithing"] = true,
                          ["enchanting"] = true, ["engineering"] = true,
                          ["herbalism"] = true, ["leatherworking"] = true,
                          ["mining"] = true, ["skinning"] = true,
                          ["tailoring"] = true, ["jewelcrafting"] = true,
                          ["inscription"] = true }
Trainer.SECONDARY_NAMES = { ["cooking"] = true, ["first aid"] = true, ["fishing"] = true }

-- "Train your class spells" and its relatives: the guide means the list, not a
-- row. Counted in the installed Forever guides: 216 `.trainer` lines, 170 of
-- them exactly "Train your class spells".
local GENERIC = { "class spells", "class skills", "class abilities", "your spells",
                  "your skills", "pet spells", "pet skills", "train skills" }
-- RXP-33 / RXP-38 (Forever v4.11.23 tallies), classic_beta only: "Upgrade
-- your pet's abilities", "train class/pet skills", and "Train your level 32
-- spells" / "Train your level 46-48 spells" (5 lines).
local GENERIC_FOREVER = { "pet's abilities", "pet abilities", "class/pet" }
local GENERIC_PAT = { "your level %d+[%-%d]* spells" }

-- The words the guide says that mean the PET trainer's list (RXP-33). "class"
-- beside them ("class/pet skills") still means the class trainer.
local PET_WORDS = { "pet spells", "pet skills", "pet's abilities", "pet abilities" }

-- RXP-15: a `.train` whose words say the PET learns it by fighting. No trainer
-- sells it (the same test as rxp_adapter.lua's isPetLearn).
local PET_LEARN = { "attack mobs with it to learn", "[tame beast]" }

-- RXP-38: the guide's shorthand for weapon skills, against the row names this
-- client uses (aa/data/classic_beta/class_spells.lua: "One-Handed Swords",
-- "Two-Handed Swords", "Staves", "Thrown", ...). Applied to the step's words,
-- lower case, whole words only.
Trainer.WEAPON_ALIASES = {
    { "%f[%w]2h%f[%W]", "two-handed" }, { "%f[%w]1h%f[%W]", "one-handed" },
    { "%f[%w]2%-h%f[%W]", "two-handed" }, { "%f[%w]1%-h%f[%W]", "one-handed" },
    { "%f[%w]two handed%f[%W]", "two-handed" }, { "%f[%w]one handed%f[%W]", "one-handed" },
    { "%f[%w]2%-handed%f[%W]", "two-handed" }, { "%f[%w]1%-handed%f[%W]", "one-handed" },
}

-- O-4 (owner, revised 2026-10-22): mount and riding training is the biggest
-- gold spend of 1-60. It has no switch any more (quest.buy_mount is not
-- read): it is bought when the guide calls for it, within buy.reserve, and
-- refused while the flavour cannot be read.
local RIDING_WORDS = { "mount training", "riding" }

local CATEGORY = { available = true, unavailable = true, used = true }

-- === SMALL READS =========================================================

local function E() return Trainer._env or getfenv(1) end

-- THE WAVE 4 RULES (RXP-33/38/40/41, 2026-10-22) ARE classic_beta's. Every
-- other flavour keeps the trainer behaviour it had: the switch below is the
-- one place that says which.
local function forever()
    local F = AA.Flavour
    local f
    pcall(function() f = F and F.Get and F:Get() or nil end)
    return f == "classic_beta"
end
Trainer.Forever = forever

-- The flavour as read, or nil when it cannot be. For the SAFETY rules (riding
-- refusal, the known-spell guard) a nil is the safe side: they apply.
local function flavourOrNil()
    local F = AA.Flavour
    local f
    pcall(function() f = F and F.Get and F:Get() or nil end)
    if type(f) == "string" and f ~= "" then return f end
    return nil
end
Trainer.FlavourOrNil = flavourOrNil

-- O-4 (riding only when the window context clears it, ctx.allowRiding a
-- literal true) is WoW: Forever's rule. It FAILS CLOSED on classic_beta and
-- on an unread flavour; a flavour that reads definitely something else keeps
-- its old behaviour exactly (refused only on an explicit allowRiding == false,
-- which it never sets). Visit clears it on classic_beta (no owner switch
-- since 2026-10-22) and never on an unread flavour.
local function ridingO4()
    local f = flavourOrNil()
    return f == nil or f == "classic_beta"
end
Trainer.RidingO4 = ridingO4

-- Is riding refused under this window context?
local function ridingRefused(ctx)
    local a = type(ctx) == "table" and ctx.allowRiding or nil
    if ridingO4() then return a ~= true end
    return a == false
end

local function now()
    if Trainer._now then return Trainer._now() end
    local t
    pcall(function() t = E().GetTime() end)
    return tonumber(t) or 0
end

local function num(v)
    if AA.UnwrapNum then
        local n
        pcall(function() n = AA.UnwrapNum(v) end)
        if type(n) == "number" then return n end
        return nil
    end
    if type(v) == "number" then return v end
    return nil
end

local function str(v)
    if AA.Unwrap then pcall(function() v = AA.Unwrap(v) end) end
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

-- true / false / nil. A comparison on a secret boolean throws, so it is made
-- inside a pcall and a throw is "cannot tell".
local function tri(v)
    local out
    pcall(function()
        if v == true then out = true elseif v == false then out = false end
    end)
    return out
end

local function pack(...) return { n = select("#", ...), ... } end

local function lower(s) return type(s) == "string" and s:lower() or nil end

-- Where `needle` sits in `hay` as whole words: start, end -- or nil. Both lower
-- case. Plain find, then the characters either side must not be letters or
-- digits -- "rend" is not in "trend", and a pattern-special name ("Power Word:
-- Shield") needs no escaping.
local function wordAt(hay, needle)
    if not (hay and needle) or #needle < 3 then return nil end
    local from = 1
    while true do
        local a, b = hay:find(needle, from, true)
        if not a then return nil end
        local before = a > 1 and hay:sub(a - 1, a - 1) or " "
        local after = b < #hay and hay:sub(b + 1, b + 1) or " "
        if not before:match("[%w]") and not after:match("[%w]") then return a, b end
        from = a + 1
    end
end
local function wordIn(hay, needle) return wordAt(hay, needle) ~= nil end

local function anyIn(t, list)
    if not t then return false end
    for i = 1, #list do
        if t:find(list[i], 1, true) then return true end
    end
    return false
end

-- The step's words, lower case, with the weapon shorthand spelled out.
function Trainer.ExpandText(text)
    local t = type(text) == "string" and text:lower() or nil
    if not t then return nil end
    for i = 1, #Trainer.WEAPON_ALIASES do
        local a = Trainer.WEAPON_ALIASES[i]
        t = t:gsub(a[1], a[2])
    end
    return t
end

local function logf(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then L[level](L, LOG, fmt, ...) end
end

-- A call in the form this client takes for anything that might be protected:
-- the FUNCTION through Unlock, refused where there is no Unlock. Returns
-- ok, error, and whether Unlock carried it.
local function invoke(fn, ...)
    local H = Trainer._env or AA.Host
    local unlock = H and H.Unlock
    if type(unlock) == "function" then
        local ok, err = pcall(unlock, fn, ...)
        return ok, err, true
    end
    logf("Debug", "invoke refused: no Unlock")
    local ok, err = false, "no Unlock"
    return ok, err, false
end

function Trainer.Settings()
    local s = { professions = true, class = true, reserve = 0 }
    pcall(function()
        local C = AA.Config
        if not (C and C.Get) then return end
        s.professions = C:Get("quest.train_professions", true) ~= false
        s.class = C:Get("quest.train_class_skills", true) ~= false
        -- The vendor reserve ("never spend below this", aa/systems/buying.lua).
        -- One purse, one floor: a trainer must not take what Buying kept back.
        s.reserve = tonumber(C:Get("buy.reserve", 0)) or 0
    end)
    if s.reserve < 0 then s.reserve = 0 end
    return s
end

-- === READ ================================================================

-- Is a trainer window up? The frame's own word when there is a frame; the
-- service count otherwise.
function Trainer.WindowUp()
    local e = E()
    local f = e.ClassTrainerFrame
    if type(f) == "table" and f.IsVisible then
        local ok, v = pcall(f.IsVisible, f)
        local t
        if ok then t = tri(v) end
        if t ~= nil then return t end
    end
    local n
    pcall(function() n = num(e.GetNumTrainerServices()) end)
    return (n or 0) > 0
end

-- Is a frame of this name on screen? true / false, or nil when there is no such
-- frame (or it cannot be read).
local function frameShown(name)
    local f = E()[name]
    if type(f) ~= "table" then return nil end
    for _, m in ipairs({ "IsShown", "IsVisible" }) do
        if type(f[m]) == "function" then
            local ok, v = pcall(f[m], f)
            local t
            if ok then t = tri(v) end
            if t ~= nil then return t end
        end
    end
    return nil
end

-- Is an NPC's gossip menu on screen? true / false / nil (cannot tell).
function Trainer.GossipUp()
    return frameShown("GossipFrame")
end

-- The open list. rows, info -- or nil, why.
--
--   row  = { index, name, category, cost, costFlag, skillLine, skillReqName,
--            skillReqRank, levelReq, isRankRow, itemLink, linkless, subText,
--            subCategory, icon }
--   info = { n, isTradeskill, money }
--
-- A NIL FIELD IS "COULD NOT READ". Nothing here turns a failed read into 0
-- copper, "unavailable" or "not a profession row".
function Trainer.Read()
    local e = E()
    local getN, getInfo = e.GetNumTrainerServices, e.GetTrainerServiceInfo
    if type(getN) ~= "function" or type(getInfo) ~= "function" then
        return nil, "this client has no trainer service API"
    end
    local okN, rawN = pcall(getN)
    local n = okN and num(rawN) or nil
    if not n then return nil, "the number of trainer services could not be read" end

    local info = { n = n }
    pcall(function() info.isTradeskill = tri(e.IsTradeskillTrainer()) end)
    pcall(function() info.money = num(e.GetMoney()) end)
    -- Read for the log only (measured 2 at a profession trainer; what a class
    -- or pet trainer answers is RXP-40's to measure). Never decides anything.
    pcall(function() info.trainerType = num(e.C_Trainer.GetTrainerType()) end)

    local rows = {}
    for i = 1, n do
        local row = { index = i }
        local r = pack(pcall(getInfo, i))
        if r[1] then
            row.name = str(r[2])
            -- (name, category, icon, ...) here; (name, rank, category) on the
            -- older clients. Told apart by where the category word sits, the
            -- way RestedXP does it (RXPGuides.lua:615).
            local second, third = str(r[3]), str(r[4])
            if second and CATEGORY[second] then
                row.category = second
                row.icon = num(r[4])
                row.subText = str(r[6])
                row.subCategory = str(r[7])
            elseif third and CATEGORY[third] then
                row.category = third
                row.subText = second
            end
        end
        if type(e.GetTrainerServiceCost) == "function" then
            local c = pack(pcall(e.GetTrainerServiceCost, i))
            if c[1] then
                row.cost = num(c[2])
                row.costRead = row.cost ~= nil
                row.costFlag = tri(c[3])
            end
        end
        if type(e.GetTrainerServiceSkillLine) == "function" then
            pcall(function() row.skillLine = str(e.GetTrainerServiceSkillLine(i)) end)
        end
        if type(e.GetTrainerServiceSkillReq) == "function" then
            local s = pack(pcall(e.GetTrainerServiceSkillReq, i))
            if s[1] then row.skillReqName, row.skillReqRank = str(s[2]), num(s[3]) end
        end
        if type(e.GetTrainerServiceLevelReq) == "function" then
            pcall(function() row.levelReq = num(e.GetTrainerServiceLevelReq(i)) end)
        end
        if type(e.GetTrainerServiceItemLink) == "function" then
            local l = pack(pcall(e.GetTrainerServiceItemLink, i))
            if l[1] then
                row.itemLink = str(l[2])
                row.linkless = row.itemLink == nil
                -- A SPELL link (a class trainer's row, NOT MEASURED -- RXP-40)
                -- names the spell. Whether it is the learned spell or the
                -- teaching one is not known, so it is only ever an extra way
                -- to match a row the step lists, never the only one.
                if row.itemLink and forever() then
                    row.spellId = tonumber(row.itemLink:match("|Hspell:(%d+)"))
                end
            end
        end
        -- THE PROFESSION ROW ("Apprentice Blacksmith"): the cost's second
        -- return. false when the cost read and said nothing of the kind on a
        -- row that carries an item link; nil whenever that cannot be told.
        if row.costFlag == true then
            row.isRankRow = true
        elseif row.costRead and row.itemLink then
            row.isRankRow = false
        end
        rows[i] = row
    end
    return rows, info
end

-- ONE Info line per visit saying what the window was (RXP-40: a class or pet
-- trainer's list has never been read live). The kind reads, then the first
-- three rows as Read made them. Returns the line.
function Trainer.Describe(rows, info)
    info = type(info) == "table" and info or {}
    local parts = {}
    for i = 1, math.min(3, type(rows) == "table" and #rows or 0) do
        local r = rows[i]
        parts[#parts + 1] = ("[%d] %s | %s | %s | %sc%s | line=%s | link=%s"):format(i,
            tostring(r.name), tostring(r.category), tostring(r.subText), tostring(r.cost),
            r.costFlag and " (flag)" or "", tostring(r.skillLine),
            r.spellId and ("spell " .. r.spellId) or (r.itemLink and "item" or "none"))
    end
    local line = ("trainer window: %s rows, IsTradeskillTrainer=%s, GetTrainerType=%s, "
        .. "money=%s. %s"):format(tostring(info.n), tostring(info.isTradeskill),
        tostring(info.trainerType), tostring(info.money), table.concat(parts, "  "))
    logf("Info", "%s", line)
    return line
end

-- The character's professions, or nil when they cannot be read.
--   { list = { {name, rank, max, line, primary} }, byName = { [lower] = row },
--     primaries = n, primaryNames = { ... } }
--
-- GetProfessions() answers spellbook indices in slots whose meaning is not
-- settled on this client ([CBAPI-31.1] read `6,8,5,nil,7,nil,nil`), so no slot
-- is trusted: every index it returns is asked for its skill line, and the line
-- id says whether it is a primary profession.
function Trainer.Professions()
    local e = E()
    local get, info = e.GetProfessions, e.GetProfessionInfo
    if type(get) ~= "function" or type(info) ~= "function" then return nil end
    local slots = pack(pcall(get))
    if not slots[1] then return nil end
    local p = { list = {}, byName = {}, primaries = 0, primaryNames = {} }
    for i = 2, slots.n do
        local idx = num(slots[i])
        if idx then
            local r = pack(pcall(info, idx))
            local name = r[1] and str(r[2]) or nil
            if name then
                local line = num(r[8])
                local row = { name = name, rank = num(r[4]), max = num(r[5]), line = line }
                if line ~= nil then
                    row.primary = Trainer.PRIMARY_LINES[line] and true or false
                else
                    row.primary = Trainer.PRIMARY_NAMES[name:lower()] and true or false
                end
                if not p.byName[name:lower()] then
                    p.list[#p.list + 1] = row
                    p.byName[name:lower()] = row
                    if row.primary then
                        p.primaries = p.primaries + 1
                        p.primaryNames[#p.primaryNames + 1] = name
                    end
                end
            end
        end
    end
    return p
end

-- How many primary professions a character may hold: the client's constant
-- (read 2 on 1.60.1.70338), else the classic two.
function Trainer.PrimaryLimit()
    local n
    pcall(function()
        n = num(E().Constants.ProfessionConsts.NUM_PRIMARY_PROFESSIONS)
    end)
    if n and n > 0 then return n, "client" end
    return 2, "default"
end

local function spellName(id)
    local name
    pcall(function()
        local C = E().C_Spell
        if C and C.GetSpellName then name = str(C.GetSpellName(id)) end
    end)
    return name
end

-- The rank number the client gives a spell ("Rank 3" -> 3), or nil. RestedXP
-- reads the same (functions.lua:3990, GetSpellSubtext).
local function spellRank(id)
    local r
    pcall(function()
        local e = E()
        local C = e.C_Spell
        local s
        if C and C.GetSpellSubtext then s = str(C.GetSpellSubtext(id))
        elseif type(e.GetSpellSubtext) == "function" then s = str(e.GetSpellSubtext(id)) end
        -- Inside the pcall: a secret subtext throws on :match.
        if s then r = tonumber(s:match("(%d+)")) end
    end)
    return r
end

-- Is spell `id` known? true / false, or nil when it cannot be read. RestedXP's
-- own test (RXPGuides.lua:315-318): IsPlayerSpell, the PET book
-- (IsSpellKnown(id, true)), then IsSpellKnown. Any definite true wins; false
-- only when something read false and nothing read true.
function Trainer.KnowsSpell(id)
    id = num(id)
    if not id then return nil end
    local e = E()
    local seen
    local reads = { { "IsPlayerSpell" }, { "IsSpellKnown" } }
    if forever() then
        reads = { { "IsPlayerSpell" }, { "IsSpellKnown", true }, { "IsSpellKnown" } }
    end
    for i = 1, #reads do
        local fn = e[reads[i][1]]
        if type(fn) == "function" then
            local ok, v = pcall(fn, id, reads[i][2])
            local t
            if ok then t = tri(v) end
            if t == true then return true end
            if t == false then seen = false end
        end
    end
    return seen
end

-- Is spell `id` in the PET's book? true / false / nil (RXP-15).
function Trainer.PetKnows(id)
    id = num(id)
    local fn = E().IsSpellKnown
    if not id or type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, id, true)
    if not ok then return nil end
    return tri(v)
end

-- Does the goal read satisfied? true / false, or nil when it cannot be read or
-- names no spell. The goal's OWN spell (the step's `.train`), as before.
function Trainer.Satisfied(goal)
    local id = type(goal) == "table" and goal.spellId or nil
    if not id then return nil end
    return Trainer.KnowsSpell(id)
end

-- Does EVERY spell the goal lists read known? true only when each one does;
-- a goal that lists none is true (nothing more to ask for).
function Trainer.AllKnown(goal)
    local wants = type(goal) == "table" and goal.wants or nil
    if type(wants) ~= "table" then return true end
    for i = 1, #wants do
        local id = wants[i].spellId
        if id and Trainer.KnowsSpell(id) ~= true then return false end
    end
    return true
end

-- === THE GOAL ============================================================

local function isGeneric(text)
    local t = lower(text)
    if not t then return false end
    for i = 1, #GENERIC do
        if t:find(GENERIC[i], 1, true) then return true end
    end
    if not forever() then return false end
    for i = 1, #GENERIC_FOREVER do
        if t:find(GENERIC_FOREVER[i], 1, true) then return true end
    end
    for i = 1, #GENERIC_PAT do
        if t:find(GENERIC_PAT[i]) then return true end
    end
    return false
end

local function namesProfession(text)
    local t = lower(text)
    if not t then return false end
    for name in pairs(Trainer.PRIMARY_NAMES) do if wordIn(t, name) then return true end end
    for name in pairs(Trainer.SECONDARY_NAMES) do if wordIn(t, name) then return true end end
    return false
end

-- The words mean the PET trainer's list (and not "class/pet").
local function petWords(text)
    local t = lower(text)
    if not t or not anyIn(t, PET_WORDS) then return false end
    return not t:find("class", 1, true)
end

-- Weapon skills, by the names this client gives them
-- (aa/data/classic_beta/class_spells.lua). A weapon master sells them, not the
-- class trainer, so a step naming one is never sent to a class trainer claim.
Trainer.WEAPON_SKILLS = {
    ["one-handed swords"] = true, ["two-handed swords"] = true, ["one-handed axes"] = true,
    ["two-handed axes"] = true, ["one-handed maces"] = true, ["two-handed maces"] = true,
    ["staves"] = true, ["polearms"] = true, ["daggers"] = true, ["fist weapons"] = true,
    ["bows"] = true, ["guns"] = true, ["crossbows"] = true, ["thrown"] = true,
    ["swords"] = true, ["axes"] = true, ["maces"] = true, ["wands"] = true,
}
function Trainer.IsWeaponSkill(name)
    local n = lower(name)
    return (n and Trainer.WEAPON_SKILLS[n]) and true or false
end

-- The weapon skills the step's words name, shorthand spelled out ("Train 1h
-- Swords and Staves" -> one-handed swords, staves), sorted; nil for none. A
-- name inside a longer one ("swords" in "one-handed swords") is not counted.
function Trainer.WeaponsIn(text)
    local t = Trainer.ExpandText(text)
    if not t then return nil end
    local spans = {}
    for name in pairs(Trainer.WEAPON_SKILLS) do
        local a, b = wordAt(t, name)
        if a then spans[#spans + 1] = { n = name, a = a, b = b } end
    end
    local out = {}
    for i = 1, #spans do
        local s, inside = spans[i], false
        for j = 1, #spans do
            local o = spans[j]
            if j ~= i and o.a <= s.a and o.b >= s.b and (o.b - o.a) > (s.b - s.a) then inside = true end
        end
        if not inside then out[#out + 1] = s.n end
    end
    if #out == 0 then return nil end
    table.sort(out)
    return out
end

-- One spell the step lists, as the window is searched for it.
local function want(id, name, rank, primary)
    id = num(id)
    local w = { spellId = id, name = name, rank = rank, primary = primary and true or false }
    if id then
        if not w.name then w.name = spellName(id) end
        if w.rank == nil and forever() then w.rank = spellRank(id) end
    end
    return w
end

-- Add the spell ids a step lists to a goal: `.train A` and `.train B` on one
-- step are ONE visit (RXP-40: "buy the listed spell ids only"). The goal's own
-- spell stays first and is the one the visit is judged by; the others are
-- bought when this trainer offers them and are otherwise only noted.
function Trainer.AddWants(g, ids)
    if type(g) ~= "table" then return g end
    g.wants = g.wants or {}
    local seen = {}
    for i = 1, #g.wants do
        if g.wants[i].spellId then seen[g.wants[i].spellId] = true end
    end
    if type(ids) == "table" then
        for i = 1, #ids do
            local id = num(ids[i])
            if id and not seen[id] then
                seen[id] = true
                g.wants[#g.wants + 1] = want(id, nil, nil, false)
            end
        end
    end
    return g
end

-- The spell ids of every `.train` errand on route step `idx` (not the gates:
-- textOnly / reverse), read from the adapter's normalised step. nil when it
-- cannot be read. READ ONLY -- the adapter's own step, never RXP's.
function Trainer.StepSpellIds(idx)
    local R = guide()
    if not (R and R.Step) then return nil end
    local st
    pcall(function() st = R:Step(idx) end)
    if type(st) ~= "table" or type(st.directives) ~= "table" then return nil end
    local out = {}
    for i = 1, #st.directives do
        local d = st.directives[i]
        if type(d) == "table" and d.kind == "train" and not d.textOnly and not d.reverse
            and num(d.spellId) then
            out[#out + 1] = num(d.spellId)
        end
    end
    return out
end

-- A route action ({ spellId, spellIds, title, rank, text }) as a goal.
--
--   spellId  the spell `.train <id>` names; what "satisfied" is read from
--   name     its name: RestedXP's title, else the client's (C_Spell.GetSpellName)
--   rank     RestedXP's rank number, when it has one
--   text     the guide's own words for the step
--   all      "the list, not a row": the words say "class spells", or there are
--            no words at all (the rule the quest engine had before this file).
--            Only ever acted on at a trainer that reads NOT tradeskill.
--   wants    every spell the step lists ({ spellId, name, rank, primary }),
--            the goal's own first; more from act.spellIds when the adapter
--            sends them, or from the step itself (Visit)
--   pet      the words say the PET learns it by fighting (RXP-15)
--   riding   mount / riding training (O-4)
function Trainer.GoalFor(act)
    act = type(act) == "table" and act or {}
    local g = {
        spellId = num(act.spellId),
        name = str(act.title) or str(act.name),
        rank = num(act.rank),
        text = str(act.text),
    }
    if not g.name and g.spellId then g.name = spellName(g.spellId) end
    if act.all ~= nil then
        g.all = act.all and true or false
    else
        g.all = (g.text == nil) or isGeneric(g.text)
    end
    if g.spellId then
        g.wants = { want(g.spellId, g.name, g.rank, true) }
        -- The primary keeps RestedXP's rank (nil = any), not the client's.
        g.wants[1].rank = g.rank
    end
    -- Step-wide wants are classic_beta's (RXP-40); retail keeps one spell.
    if type(act.spellIds) == "table" and forever() then Trainer.AddWants(g, act.spellIds) end
    local t = lower(g.text)
    g.pet = (act.action == "petlearn" or act.kind == "petlearn"
        or anyIn(t, PET_LEARN)) and true or false
    local n = lower(g.name)
    g.riding = ((n and n:find("riding", 1, true)) or anyIn(t, RIDING_WORDS)) and true or false
    return g
end

-- Is this a pet ability no trainer sells? true and why, or false. The words
-- (RXP-15), or the pet's own book already holding the spell (then there is
-- nothing to buy either). A pet-book read of false or nil says nothing.
function Trainer.IsPetAbility(act)
    local g = Trainer.GoalFor(act)
    if g.pet then return true, "the guide says the pet learns it by fighting" end
    if g.spellId and Trainer.PetKnows(g.spellId) == true then
        return true, ("the pet already knows spell %d"):format(g.spellId)
    end
    return false
end

-- May this step be walked to at all, by the switches? true, or false and
-- why. Only a DEFINITE "this is a profession" / "this is the class list" /
-- "this is riding" / "this is a pet ability" stops a walk; everything else is
-- decided at the window, by what the trainer is.
function Trainer.Allowed(act)
    local s = Trainer.Settings()
    local g = Trainer.GoalFor(act)
    local pet, petWhy = false, nil
    if forever() then pet, petWhy = Trainer.IsPetAbility(act) end
    if pet then
        return false, "a pet ability -- no trainer sells it (" .. tostring(petWhy) .. ")"
    end
    -- O-4 fails closed on an unread flavour: no riding walk until it reads.
    -- (No owner switch since 2026-10-22: classic_beta and every other flavour
    -- that reads are allowed here.)
    if g.riding and flavourOrNil() == nil then
        return false, "mount and riding training is held: the game flavour cannot be read"
    end
    if s.professions and s.class then return true end
    local n = lower(g.name)
    local prof = (n and (Trainer.PRIMARY_NAMES[n] or Trainer.SECONDARY_NAMES[n])) and true
        or ((not n) and namesProfession(g.text))
    if prof then
        if not s.professions then
            return false, "training professions is switched off (quest.train_professions)"
        end
        return true
    end
    if not s.class and isGeneric(g.text) then
        return false, "training class skills is switched off (quest.train_class_skills)"
    end
    return true
end

-- Which KIND of trainer a step is about, for a caller that has to find one:
--   "profession", <its name>   the step names a profession (or its words do)
--   "class"                    the step means the class list, or names one
--                              spell that is neither a profession, a weapon
--                              skill nor riding (a Shaman's `.train 8017`)
--   "pet_trainer"              the step means the pet trainer's list (RXP-33)
--   "riding"                   mount / riding training (O-4)
--   nil                        cannot tell -- a weapon skill (a weapon
--                              master), a pet ability, no words at all
function Trainer.KindFor(act)
    local g = Trainer.GoalFor(act)
    local n = lower(g.name)
    if n and (Trainer.PRIMARY_NAMES[n] or Trainer.SECONDARY_NAMES[n]) then
        return "profession", g.name
    end
    local t = lower(g.text)
    if not n and t then
        for _, set in ipairs({ Trainer.PRIMARY_NAMES, Trainer.SECONDARY_NAMES }) do
            for name in pairs(set) do
                if wordIn(t, name) then
                    return "profession", (name:gsub("(%a)(%a*)", function(a, b) return a:upper() .. b end))
                end
            end
        end
    end
    -- Every other flavour: the rule it had before Wave 4.
    if not forever() then
        if isGeneric(g.text) and not (t and t:find("pet", 1, true)) then return "class" end
        return nil
    end
    if g.pet then return nil end
    if g.riding then return "riding" end
    if petWords(g.text) then return "pet_trainer" end
    if isGeneric(g.text) then return "class" end
    -- A named spell. A profession word inside it ("Journeyman First Aid") is
    -- that profession; otherwise it is a CLASS spell only when this class's
    -- spell table lists it (a recipe -- Heavy Linen Bandage, 3276 -- is not,
    -- and a weapon skill is a weapon master's). Unreadable -> nil, no walk.
    if n and g.spellId and not Trainer.IsWeaponSkill(n) then
        for _, set in ipairs({ Trainer.PRIMARY_NAMES, Trainer.SECONDARY_NAMES }) do
            for name in pairs(set) do
                if wordIn(n, name) then
                    return "profession", (name:gsub("(%a)(%a*)", function(a, b) return a:upper() .. b end))
                end
            end
        end
        if Trainer.IsClassSpell(g.spellId) == true then return "class" end
    end
    return nil
end

-- Is spell `id` one of this character's (or `cls`'s) CLASS spells, by the
-- client's own table (aa/data/classic_beta/class_spells.lua, AA.ClassSpells)?
-- true / false; nil when the class or the table cannot be read.
function Trainer.IsClassSpell(id, cls)
    id = num(id)
    if not id then return nil end
    if type(cls) == "string" then cls = cls:upper()
    else
        pcall(function()
            local _, t = E().UnitClass("player")
            cls = str(t)
        end)
    end
    if type(cls) ~= "string" then return nil end
    local CS = AA.ClassSpells
    local tbl = type(CS) == "table" and CS[cls] or nil
    if type(tbl) ~= "table" then return nil end
    Trainer._classIds = Trainer._classIds or {}
    local set = Trainer._classIds[cls]
    if not set or set._src ~= tbl then
        set = { _src = tbl }
        for _, ranks in pairs(tbl) do
            if type(ranks) == "table" then
                for i = 1, #ranks do
                    local r = ranks[i]
                    local sid = type(r) == "table" and tonumber(r[2]) or nil
                    if sid then set[sid] = true end
                end
            end
        end
        Trainer._classIds[cls] = set
    end
    return set[id] == true
end

-- === DECIDE ==============================================================

local function rankOf(row)
    local s = row and row.subText
    if not s then return nil end
    return tonumber(s:match("(%d+)"))
end

-- The rows of `line` that are the profession itself, not a recipe.
--   1. rows the client flags (GetTrainerServiceCost's second return);
--   2. with none flagged anywhere on that line: the SINGLE available row that
--      carries no item link. Two or more is a guess, and is not made.
local function professionRows(rows, line)
    local flagged, linkless = {}, {}
    for i = 1, #rows do
        local r = rows[i]
        if lower(r.skillLine) == line then
            if r.isRankRow == true then
                flagged[#flagged + 1] = r
            elseif r.isRankRow == nil and r.linkless == true and r.category == "available" then
                linkless[#linkless + 1] = r
            end
        end
    end
    if #flagged > 0 then return flagged, "the profession row" end
    if #linkless == 1 then return linkless, "the only available row with no item" end
    return {}, nil, #linkless
end

-- The rows that are spell `w` ({ spellId, name, rank }): its id on the row's
-- spell link (when the client gives one), or its name with RestedXP's rank
-- rule (RXPGuides.lua:636: a higher rank than the step names is left alone).
local function rowsForWant(w, rows)
    local out = {}
    local n = lower(w.name)
    for i = 1, #rows do
        local r = rows[i]
        local hit = false
        if w.spellId and r.spellId and r.spellId == w.spellId then
            hit = true
        elseif n and lower(r.name) == n then
            local have = rankOf(r)
            hit = not (w.rank and w.rank > 0 and have and have > w.rank)
        end
        if hit then out[#out + 1] = r end
    end
    return out
end

-- Every row the goal asks for BY NAME, in the order to try them. `asked` is
-- false when the goal names nothing this list could match against.
local function wantedRows(goal, rows, trade)
    local out, seen, rule, asked = {}, {}, nil, false
    local function add(r, why)
        if not seen[r] then seen[r] = true; out[#out + 1] = r; rule = rule or why end
    end
    local n = lower(goal.name)
    local hits = rowsForWant({ spellId = goal.spellId, name = goal.name, rank = goal.rank }, rows)
    -- No name to go by (the client's spell name unread): the id on a spell
    -- link is enough when there is one; otherwise the words below decide.
    if not n and #hits > 0 then
        for i = 1, #hits do add(hits[i], "by spell id") end
        return out, true, rule
    end
    if n then
        asked = true
        for i = 1, #hits do add(hits[i], "by name") end
        if #out == 0 and trade ~= false then
            local prof, why = professionRows(rows, n)
            for i = 1, #prof do add(prof[i], why) end
        end
        return out, asked, rule
    end
    -- THE STEP'S WORDS, with the weapon shorthand spelled out (RXP-38: "Train
    -- 2h Swords" is the row "Two-Handed Swords"). A row whose name sits INSIDE
    -- a longer row's match is not a second hit: "two-handed swords" holds
    -- "swords".
    local t = forever() and Trainer.ExpandText(goal.text) or lower(goal.text)
    if t then
        local spans = {}
        for i = 1, #rows do
            local r = rows[i]
            local a, b = wordAt(t, lower(r.name))
            if a then spans[#spans + 1] = { r = r, a = a, b = b } end
        end
        for i = 1, #spans do
            local s, inside = spans[i], false
            for j = 1, #spans do
                local o = spans[j]
                if j ~= i and o.a <= s.a and o.b >= s.b and (o.b - o.a) > (s.b - s.a) then
                    inside = true
                end
            end
            if not inside then add(s.r, "named in the step's words") end
        end
        -- Mount / riding training: the riding rows, by their own word. Only
        -- reached with riding cleared (Allowed / Decide refuse it before).
        if goal.riding then
            for i = 1, #rows do
                local rn = lower(rows[i].name)
                if rn and rn:find("riding", 1, true) then add(rows[i], "riding training") end
            end
        end
        if trade ~= false then
            local lines = {}
            for i = 1, #rows do
                local l = lower(rows[i].skillLine)
                if l and not lines[l] and wordIn(t, l) then
                    lines[l] = true
                    local prof, why = professionRows(rows, l)
                    for j = 1, #prof do add(prof[j], why) end
                end
            end
        end
        asked = #out > 0
    end
    return out, asked, rule
end

local function needs(row)
    local parts = {}
    if row.skillReqName and row.skillReqRank and row.skillReqRank > 0 then
        parts[#parts + 1] = ("%s %d"):format(row.skillReqName, row.skillReqRank)
    end
    if row.levelReq and row.levelReq > 1 then
        parts[#parts + 1] = ("level %d"):format(row.levelReq)
    end
    if #parts == 0 then return "its requirements are not met" end
    return "it needs " .. table.concat(parts, " and ")
end

-- Can `row` be paid for? A verdict table.
local function afford(row, ctx, named, rule)
    if row.cost == nil then
        return { verdict = "unknown", named = named, service = row,
                 why = ("the price of %q could not be read"):format(tostring(row.name)) }
    end
    if ctx.money == nil then
        return { verdict = "unknown", named = named, service = row,
                 why = "the purse could not be read" }
    end
    local reserve = tonumber(ctx.reserve) or 0
    if row.cost > (ctx.money - reserve) then
        return { verdict = "notnow", named = named, service = row,
                 need = row.cost + reserve, have = ctx.money,
                 why = ("%s needs %dc, have %dc%s"):format(tostring(row.name),
                     row.cost + reserve, ctx.money,
                     reserve > 0 and (" (%dc of it kept back)"):format(reserve) or "") }
    end
    return { verdict = "buy", named = named, service = row, rule = rule,
             why = ("%s for %dc"):format(tostring(row.name), row.cost) }
end

-- Would buying `row` take a NEW primary profession slot that is not free?
-- A reason string when it would; nil otherwise (including "cannot tell").
local function slotRefusal(row, goal, ctx)
    local line = lower(row.skillLine)
    if not line then return nil end
    local primary = Trainer.PRIMARY_NAMES[line]
    if not primary then return nil end
    -- Only the profession ROW takes a slot; a recipe never does.
    if row.isRankRow == false then return nil end
    local p = ctx.professions
    if type(p) ~= "table" then return nil end       -- unknown: not "full"
    if p.byName[line] then return nil end           -- raising a cap, not a new one
    local limit = tonumber(ctx.primaryLimit) or 2
    if (p.primaries or 0) < limit then return nil end
    return ("all %d primary profession slots are in use (%s) -- not learning %s, "
        .. "and nothing is ever unlearned"):format(limit,
        table.concat(p.primaryNames or {}, ", "), tostring(row.skillLine))
end

-- ctx.known(id), pcall'd: true / false / nil.
local function knownBy(ctx, id)
    if not (id and type(ctx) == "table" and ctx.known) then return nil end
    local k
    pcall(function() k = ctx.known(id) end)
    return k
end

-- SEVERAL SPELLS ON ONE STEP (goal.wants, RXP-40). Pure; the same verdicts as
-- Decide, or nil when nothing here is about the named spells.
--
--   * a spell that reads known (ctx.known) is finished, whatever its row says;
--   * the first AFFORDABLE available row of any listed spell is bought;
--   * none affordable but one available -> notnow (the primary's, if it is);
--   * otherwise the PRIMARY spell (the goal's own `.train`) decides: unknown,
--     done, unavailable or absent -- an extra this trainer does not offer is
--     only named in the reason. The step is judged by its own spell.
function Trainer._decideWants(goal, rows, ctx, trade)
    local short, notes = nil, {}
    local primaryState, primaryRow
    for i = 1, #goal.wants do
        local w = goal.wants[i]
        local known = knownBy(ctx, w.spellId)
        local cands, rule
        if w.primary then
            local c, _, r = wantedRows({ spellId = w.spellId, name = w.name, rank = w.rank,
                                         text = goal.text }, rows, trade)
            cands, rule = c, r
        else
            cands, rule = rowsForWant(w, rows), "listed on the step"
        end
        local state, srow = "absent", nil
        if known == true then state = "done" end
        for j = 1, #cands do
            local r = cands[j]
            local rn = lower(r.name) or lower(w.name)
            local ridingRow = rn and rn:find("riding", 1, true) and ridingO4() and ctx.allowRiding ~= true
            if ridingRow and r.category == "available" and known ~= true then
                -- O-4 on EVERY listed want, not only the primary.
                notes[#notes + 1] = ("%s: mount and riding training is not cleared at this window")
                    :format(tostring(r.name or w.name))
            elseif r.category == "available" and known ~= true then
                local no = slotRefusal(r, goal, ctx)
                if no then
                    if w.primary then
                        return { verdict = "refuse", named = true, service = r, why = no }
                    end
                    notes[#notes + 1] = no
                else
                    local d = afford(r, ctx, true, rule or "by name")
                    if d.verdict == "buy" then
                        d.wantId = w.spellId
                        return d
                    end
                    if not short or (w.primary and not short.wantPrimary) then
                        short = d
                        d.wantId, d.wantPrimary = w.spellId, w.primary
                    end
                    state, srow = d.verdict, r
                end
            elseif state == "absent" or state == "unavailable" then
                if r.category == "used" then state, srow = "done", r
                elseif r.category == "unavailable" and state == "absent" then state, srow = "unavailable", r
                elseif r.category ~= "available" and r.category ~= "unavailable" then
                    state, srow = "blind", r
                end
            end
        end
        if w.primary then
            primaryState, primaryRow = state, srow
        elseif state == "absent" or state == "unavailable" then
            notes[#notes + 1] = ("%s is %s here"):format(tostring(w.name or w.spellId),
                state == "absent" and "not offered" or "not learnable yet")
        end
    end
    if short then return short end
    local tail = #notes > 0 and (" (" .. table.concat(notes, "; ") .. ")") or ""
    local name = tostring(goal.name or goal.spellId or "the step's spell")
    if primaryState == "blind" then
        return { verdict = "unknown", named = true, service = primaryRow,
                 why = ("the state of %q could not be read"):format(name) }
    elseif primaryState == "done" then
        return { verdict = "done", named = true, service = primaryRow,
                 why = ("every spell the step lists that this trainer offers is learned%s"):format(tail) }
    elseif primaryState == "unavailable" then
        return { verdict = "unavailable", named = true, service = primaryRow,
                 why = ("%s is on the list but cannot be learned yet: %s%s"):format(
                     name, primaryRow and needs(primaryRow) or "?", tail) }
    elseif primaryState == "absent" then
        return { verdict = "absent", named = true,
                 why = ("this trainer does not offer %s (%d rows read)%s"):format(name, #rows, tail) }
    end
    return nil
end

-- WHAT TO BUY NEXT, for a goal and a list. Pure.
--
--   ctx = { money, reserve, isTradeskill, professions, primaryLimit,
--           allowProfessions, allowClass }
--
--   buy          service = the row
--   notnow       service, need, have           cannot be paid for
--   refuse       why                           a switch, or the primary slots
--   unavailable  service, why                  on the list, not learnable yet
--   absent       why                           not on this list
--   unknown      why                           a read failed -- never a guess
--   done         why                           nothing (more) the goal asks for
--
-- `named = true` marks a verdict about the row(s) the goal NAMES, as against
-- the "everything" pass.
function Trainer.Decide(goal, rows, ctx)
    goal = type(goal) == "table" and goal or {}
    ctx = type(ctx) == "table" and ctx or {}
    if type(rows) ~= "table" then
        return { verdict = "unknown", why = "the trainer's list could not be read" }
    end
    local trade = ctx.isTradeskill
    if trade == true and ctx.allowProfessions == false then
        return { verdict = "refuse",
                 why = "training professions is switched off (quest.train_professions)" }
    end
    if trade == false and ctx.allowClass == false then
        return { verdict = "refuse",
                 why = "training class skills is switched off (quest.train_class_skills)" }
    end

    if goal.riding and ridingRefused(ctx) then
        return { verdict = "refuse", named = true,
                 why = "mount and riding training is not cleared at this window" }
    end

    if not goal._namedOff and type(goal.wants) == "table" and #goal.wants > 1 then
        local d = Trainer._decideWants(goal, rows, ctx, trade)
        if d then return d end
    elseif not goal._namedOff and knownBy(ctx, goal.spellId) == true then
        -- The step's spell READS KNOWN: done, whatever its row still says (a
        -- list that lags a purchase must not sell it twice).
        return { verdict = "done", named = true,
                 why = ("%s is already known"):format(tostring(goal.name or goal.spellId)) }
    elseif not goal._namedOff then
        local cands, asked, rule = wantedRows(goal, rows, trade)
        local used, red, blind
        for i = 1, #cands do
            local r = cands[i]
            if r.category == "available" then
                local no = slotRefusal(r, goal, ctx)
                if no then return { verdict = "refuse", named = true, service = r, why = no } end
                local d = afford(r, ctx, true, rule)
                if goal.spellId then d.wantId = goal.spellId end
                return d
            elseif r.category == "used" then used = used or r
            elseif r.category == "unavailable" then red = red or r
            else blind = blind or r end
        end
        if asked then
            if blind then
                return { verdict = "unknown", named = true, service = blind,
                         why = ("the state of %q could not be read"):format(tostring(blind.name)) }
            end
            if used then
                return { verdict = "done", named = true, service = used,
                         why = ("%s is already learned"):format(tostring(used.name)) }
            end
            if red then
                return { verdict = "unavailable", named = true, service = red,
                         why = ("%s is on the list but cannot be learned yet: %s"):format(
                             tostring(red.name), needs(red)) }
            end
            return { verdict = "absent", named = true,
                     why = ("this trainer does not offer %s (%d rows read)"):format(
                         tostring(goal.name or "what the step names"), #rows) }
        end
    end

    -- EVERYTHING: only at a trainer that READS not-tradeskill. A profession
    -- trainer's list is recipes, and an unreadable kind is not a class trainer.
    if goal.all and trade == false then
        local short, blind = 0, 0
        local reserve = tonumber(ctx.reserve) or 0
        for i = 1, #rows do
            local r = rows[i]
            local rn = lower(r.name)
            -- Never riding on the "everything" pass unless cleared (O-4).
            local riding = rn and rn:find("riding", 1, true) and ridingRefused(ctx)
            if r.category == "available" and not riding then
                if r.cost == nil or ctx.money == nil then
                    blind = blind + 1
                elseif r.cost <= (ctx.money - reserve) then
                    return { verdict = "buy", service = r, rule = "everything on the list",
                             why = ("%s for %dc"):format(tostring(r.name), r.cost) }
                else
                    short = short + 1
                end
            end
        end
        if blind > 0 and ctx.money == nil then
            return { verdict = "unknown", why = "the purse could not be read" }
        end
        return { verdict = "done", short = short,
                 why = short > 0 and ("%d more cannot be paid for"):format(short)
                     or "nothing more to learn here" }
    end

    if goal._namedOff then
        return { verdict = "done", why = "nothing more the step asks for" }
    end
    return { verdict = "absent",
             why = "the step names nothing this trainer's list offers" }
end

-- === A GOSSIP MENU FIRST =================================================

-- Which option of a gossip menu opens training? index, how -- or nil, why.
--   type   the option says "trainer" itself (RXPGuides functions.lua:2597)
--   icon   no type, and the trainer icon
--   text   no type, and it is the ONE option whose words talk of training
-- An option whose type says something else is never picked on its icon or
-- words, and two candidates by words are a guess that is not made.
function Trainer.GossipPick(options)
    if type(options) ~= "table" then return nil, "no gossip options to read" end
    local n = #options
    if n == 0 then return nil, "the gossip menu has no options" end
    local types = {}
    for i = 1, n do
        local o = options[i]
        if type(o) == "table" then
            pcall(function() types[i] = str(o.type) end)
            if types[i] == "trainer" then return i, "type" end
        end
    end
    for i = 1, n do
        local o = options[i]
        if type(o) == "table" and types[i] == nil then
            local icon
            pcall(function() icon = num(o.icon) end)
            if icon == Trainer.cfg.GOSSIP_ICON then return i, "icon" end
        end
    end
    local hit, hits = nil, 0
    for i = 1, n do
        local o = options[i]
        if type(o) == "table" and types[i] == nil then
            local name
            pcall(function() name = lower(str(o.name)) end)
            if name and name:find("%f[%a]train") then hit = hit or i; hits = hits + 1 end
        end
    end
    if hits == 1 then return hit, "text" end
    return nil, ("none of the %d gossip option(s) could be identified as training%s"):format(
        n, hits > 1 and (" (%d talk of it)"):format(hits) or "")
end

-- ONE TICK OF "OPEN THE TRAINER WINDOW, THROUGH ITS GOSSIP MENU IF IT HAS ONE".
--
-- MEASURED (Cook Torka, npc 3191, 2026-11-08, classic_beta): ObjectInteract on
-- a profession trainer opens the GOSSIP frame, not the trainer window; its one
-- option is { gossipOptionID = 96866, name = "Train me.", icon = 132058,
-- status = 0, flags = 0 } with NO `type` field. SelectOption(96866) hides
-- GossipFrame and shows ClassTrainerFrame. See MD/classic_beta/trainer-gossip.md.
--
--   st   optional table the caller keeps between ticks. With it, the option is
--        pressed at most once per cfg.GOSSIP_PRESS_SECS. Without it every call
--        may press (the caller throttles).
--
-- Returns, never pressing on a guess:
--   "open",    {}                      the trainer window is up
--   "pressed", { index, how, n }       the training option was selected now
--   "waiting", { why }                 pressed lately, or nothing is up yet
--   "none",    { why, n }              a gossip menu is up and NONE of its
--                                      options is training (n = how many)
function Trainer.OpenViaGossip(st)
    if Trainer.WindowUp() then return "open", {} end
    local e = E()
    local G = e.C_GossipInfo
    local up = Trainer.GossipUp()
    if type(G) ~= "table" or type(G.GetOptions) ~= "function" then
        return "waiting", { why = "this client has no C_GossipInfo" }
    end
    if up == false then return "waiting", { why = "no gossip menu is up" } end
    local okO, opts = pcall(G.GetOptions)
    if not okO or type(opts) ~= "table" then
        return "waiting", { why = "the gossip options could not be read" }
    end
    if #opts == 0 then return "waiting", { why = "the gossip menu has no options (yet)" } end
    local t = now()
    if type(st) == "table" and st.pressAt and (t - st.pressAt) < Trainer.cfg.GOSSIP_PRESS_SECS then
        return "waiting", { why = "the training option was pressed a moment ago" }
    end
    local pick, how = Trainer.GossipPick(opts)
    if not pick then return "none", { why = how, n = #opts } end
    local o = opts[pick]
    local id
    pcall(function() id = o.gossipOptionID end)
    local sent = false
    if id ~= nil and type(G.SelectOption) == "function" then
        sent = pcall(G.SelectOption, id)
    elseif type(G.SelectOptionByIndex) == "function" then
        sent = pcall(G.SelectOptionByIndex, pick)
    elseif type(e.SelectGossipOption) == "function" then
        sent = pcall(e.SelectGossipOption, pick)
    else
        return "none", { why = "there is no way to select a gossip option", n = #opts }
    end
    if not sent then return "waiting", { why = "selecting the gossip option threw" } end
    if type(st) == "table" then st.pressAt = t end
    logf("Debug", "trainer: asked the gossip menu for training (option %d, %s).", pick, tostring(how))
    return "pressed", { index = pick, how = how, n = #opts }
end
Trainer.ProfessionTrainerGossip = Trainer.OpenViaGossip

-- Does the character's profession list PROVE the step's skill is learned?
-- `rank` is the guide's tier (1 Apprentice, 2 Journeyman ...); a profession's
-- tier is read from its cap (75 / 150 / 225 / 300). true, or false (not
-- proved -- never "proved not").
function Trainer.ProfessionProves(goal)
    if type(goal) ~= "table" then return false end
    local n = lower(goal.name)
    if not n or not (Trainer.PRIMARY_NAMES[n] or Trainer.SECONDARY_NAMES[n]) then return false end
    local p = Trainer.Professions()
    local row = p and p.byName[n]
    if not row then return false end
    local want = num(goal.rank)
    if want == nil or want <= 1 then return true end
    if row.max == nil then return false end
    return math.floor(row.max / 75) >= want
end

-- === CAMPING 101: A PROFESSION TRAIN GOAL (2026-11-22) ===================
--
-- MEASURED, classic_beta 1.60.1.71037 (MD/classic_beta/trainer-gossip.md):
--   Hunt, Camping 101: Cooking (96629) in the log, Cooking unknown: Gremlock
--     Pilsnor's GossipFrame holds "Train me." (gossipOptionID 0, icon 132058);
--     SelectOption(0) opens the list; "Apprentice Cook" is available at 100c with
--     NO cost flag and no item link (the single linkless available row).
--   Lock, Camping 101: Cooking (96655) NOT in the log, Cooking unknown: Cook
--     Torka answers with a QuestFrame greeting (his other quests) and no gossip
--     menu at all -- no training option is offered. Interact read that as "class
--     trainer never opened" three times and the step was passed unlearned.

-- Is a route `train` act a PROFESSION goal whose profession the character
-- already holds (at the guide's tier)? true, why -- or false. Only the
-- profession list decides; an unreadable list is false (never "known").
function Trainer.ProfessionKnown(act)
    local okK, kind, name = pcall(Trainer.KindFor, act)
    if not okK or kind ~= "profession" or type(name) ~= "string" then return false end
    local g = Trainer.GoalFor(act)
    g.name = name
    if Trainer.ProfessionProves(g) then
        return true, ("%s is already in the profession list"):format(name)
    end
    return false
end

-- How long a quest page has to stand, with no gossip menu and no trainer
-- window, before it is the NPC's whole answer (a page left from another NPC is
-- closed by Interact before it talks; one that lingers is not a verdict).
Trainer.cfg.QUEST_PAGE_SECS = 1.5

-- The quests the guide's step `idx` hands in to the trainer (`npcId` or its
-- name): { {id, title, inLog} }. Read from the active guide's raw step (the
-- Polestar adapter's RawGuide); {} when there is none to read.
function Trainer.StepTurninsAt(idx, npcId, npcName)
    local out = {}
    local R = guide()
    local raw
    pcall(function() raw = R and R.RawGuide and R.RawGuide() end)
    local st = type(raw) == "table" and type(raw.steps) == "table" and raw.steps[idx] or nil
    local goals = type(st) == "table" and st.goals or nil
    if type(goals) ~= "table" then return out end
    local e = E()
    local seen = {}
    for i = 1, #goals do
        local g = goals[i]
        local q = type(g) == "table" and g.t == "turnin" and num(g.quest) or nil
        local mine = q and ((npcId and num(g.npc) == npcId) or (npcName and str(g.npcName) == npcName))
        if mine and not seen[q] then
            seen[q] = true
            local row = { id = q, title = str(g.title) }
            pcall(function() row.inLog = tri(e.C_QuestLog.IsOnQuest(q)) end)
            if not row.title then pcall(function() row.title = str(e.C_QuestLog.GetTitleForQuestID(q)) end) end
            out[#out + 1] = row
        end
    end
    return out
end

-- ONE TICK OF "DID THIS PROFESSION TRAINER ANSWER WITH QUESTS ONLY?"
-- A why (string) when the act is a profession goal and, for QUEST_PAGE_SECS, a
-- quest page has stood with no gossip menu and no trainer window (and the page
-- is the trainer's, when the NPC's name reads); nil otherwise. The why names a
-- quest of the step that this trainer takes and that is not in the log. Never
-- presses or closes anything. The class trainer is never judged here.
function Trainer.NoTrainingHere(act, idx)
    local okK, kind, prof = pcall(Trainer.KindFor, act)
    if not okK or kind ~= "profession" then Trainer._qpage = nil return nil end
    local quest = frameShown("QuestFrame")
    if quest ~= true or Trainer.WindowUp() or Trainer.GossipUp() == true then
        Trainer._qpage = nil
        return nil
    end
    act = type(act) == "table" and act or {}
    local who = type(act.names) == "table" and str(act.names[1]) or nil
    local npc
    pcall(function() npc = str(E().UnitName("npc")) end)
    if who and npc and npc ~= who then Trainer._qpage = nil return nil end
    who = who or npc or "the trainer"
    local t = now()
    local q = Trainer._qpage
    if not (q and q.idx == idx) then
        Trainer._qpage = { idx = idx, since = t }
        return nil
    end
    if (t - q.since) < Trainer.cfg.QUEST_PAGE_SECS then return nil end
    local why = ("%s answered with a quest page and no training option, so %s cannot be learned here now"):format(
        who, tostring(prof))
    local list = Trainer.StepTurninsAt(idx, num(act.npcId), who)
    for i = 1, #list do
        local r = list[i]
        if r.inLog == false then
            why = why .. ("; %s (%d), which this step hands in to %s, is not in the quest log -- the "
                .. "trainer offers training only to a character on it (Gremlock Pilsnor did, with "
                .. "Camping 101 in the log), and an earlier guide step gives it"):format(
                tostring(r.title or "its quest"), r.id, who)
            break
        end
    end
    -- Said once per page: the next visit is timed from its own page.
    Trainer._qpage = nil
    return why
end

-- === ACT =================================================================

local function inCombat()
    local v
    pcall(function() v = tri(E().UnitAffectingCombat("player")) end)
    return v == true
end

local function findRow(rows, name, subText)
    if type(rows) ~= "table" then return nil end
    for i = 1, #rows do
        local r = rows[i]
        if r.name == name and r.subText == subText then return r end
    end
    return nil
end

local function hasProfession(line)
    local p = Trainer.Professions()
    if type(p) ~= "table" or not line then return nil end
    return p.byName[line:lower()] ~= nil
end

-- Is a visit in hand -- `key` given: THIS visit? A visit the caller walked
-- away from (its own wait ran out) is not the next step's visit.
function Trainer:Busy(key)
    local v = self._v
    if not v then return false end
    return key == nil or v.key == tostring(key)
end

function Trainer:Reset()
    self._v = nil
end

-- Press the frame's own Train button on row `index`. true, or false and why.
local function pressTrain(index)
    local e = E()
    local select = e.ClassTrainer_SetSelection or e.SelectTrainerService
    if type(select) ~= "function" then return false, "the frame has no selection function" end
    local okS, errS = pcall(select, index)
    if not okS then return false, "selecting the row threw: " .. tostring(errS) end
    local sel
    pcall(function() sel = num(e.GetTrainerSelectionIndex()) end)
    if sel ~= nil and sel ~= index then
        return false, ("the selection did not take (row %d is selected)"):format(sel)
    end
    local btn = e.ClassTrainerTrainButton
    if not (type(btn) == "table" and btn.Click) then return false, "there is no Train button" end
    local enabled
    pcall(function() enabled = tri(btn:IsEnabled()) end)
    if enabled == false then return false, "the Train button is disabled" end
    local okC, errC = invoke(btn.Click, btn)
    if not okC then return false, "the click threw: " .. tostring(errC) end
    return true
end

-- Issue ONE purchase for `row` on `path`, falling to the other path at once
-- when this one cannot even be called -- and never past cfg.TRIES in all.
function Trainer:_issue(v, row, path, try, tried, meta)
    tried = tried or {}
    meta = meta or {}
    local e = E()
    local t = now()
    local label, ok, err
    if path == "api" then
        local fn = e.BuyTrainerService
        label = ("BuyTrainerService(%d)"):format(row.index)
        if type(fn) ~= "function" then
            ok, err = false, "the function does not exist"
        else
            local viaUnlock
            ok, err, viaUnlock = invoke(fn, row.index)
            if viaUnlock then label = label .. " through Unlock" end
        end
    else
        label = ("the Train button (row %d)"):format(row.index)
        ok, err = pressTrain(row.index)
    end
    tried[#tried + 1] = label
    if not ok then
        logf("Warn", "trainer: %s refused: %s", label, tostring(err))
        if try < Trainer.cfg.TRIES then
            return self:_issue(v, row, path == "api" and "button" or "api", try + 1, tried, meta)
        end
        v.result = "failed"
        v.why = ("could not learn %q -- tried %s; neither could be issued"):format(
            tostring(row.name), table.concat(tried, ", then "))
        logf("Warn", "trainer: %s. Nothing was bought.", v.why)
        v.pending = nil
        return false
    end
    v.pending = {
        name = row.name, subText = row.subText, index = row.index, cost = row.cost,
        skillLine = row.skillLine, rankRow = row.isRankRow ~= false,
        named = meta.named, rule = meta.rule,
        path = path, label = label, try = try, tried = tried, at = t,
        moneyBefore = meta.money,
        hadProfession = meta.hadProfession,
        -- The listed spell this row was bought FOR, proved by IsSpellKnown.
        spellId = meta.spellId,
    }
    return true
end

-- Has the pending purchase shown an effect? The reason, or nil.
function Trainer:_confirmed(v)
    local p = v.pending
    local rows, info = Trainer.Read()
    if rows and Trainer.WindowUp() then
        local r = findRow(rows, p.name, p.subText)
        if not r then return "its row is gone from the list" end
        if r.category == "used" then return "its row reads used" end
    end
    if p.spellId and Trainer.KnowsSpell(p.spellId) == true then
        return ("spell %d reads known"):format(p.spellId)
    end
    if v.goal.spellId and p.named and Trainer.Satisfied(v.goal) == true then
        return ("spell %d reads known"):format(v.goal.spellId)
    end
    if p.rankRow and p.hadProfession == false and hasProfession(p.skillLine) == true then
        return tostring(p.skillLine) .. " is in the profession list"
    end
    local money = info and info.money
    if money == nil then pcall(function() money = num(E().GetMoney()) end) end
    if p.cost and p.cost > 0 and p.moneyBefore and money
        and money == p.moneyBefore - p.cost then
        return "the purse fell by the price"
    end
    return nil
end

-- The frame asks "learn this profession?" when its own button is pressed on a
-- profession row. Accepted once, and only while the row we pressed is still
-- the one selected.
function Trainer:_popup(v)
    local p = v.pending
    if not p or p.path ~= "button" or p.popupDone then return end
    local e = E()
    pcall(function()
        local find, click = e.StaticPopup_FindVisible, e.StaticPopup_OnClick
        if type(find) ~= "function" or type(click) ~= "function" then return end
        local f = find("CONFIRM_PROFESSION")
        if not f then return end
        p.popupDone = true
        local sel = num(e.GetTrainerSelectionIndex())
        if sel ~= nil and sel ~= p.index then
            logf("Warn", "trainer: a 'learn this profession?' box is up but row %d is "
                .. "selected, not row %d -- leaving it alone.", sel, p.index)
            return
        end
        click(f, 1)
        logf("Info", "trainer: accepted the 'learn this profession?' box for %s.",
            tostring(p.name))
    end)
end

function Trainer:_startClose(v, t)
    v.phase = "close"
    v.closeAt = t
    local fn = E().CloseTrainer
    if type(fn) == "function" then invoke(fn) end
end

-- The visit is over: report, and forget it.
function Trainer:_finish(v, status, why)
    local sat = Trainer.Satisfied(v.goal)
    if status == "done" and v.goal.spellId and sat ~= true then
        if v.bought > 0 and v.later then
            -- Nothing is wrong: the step names a later rank that the trainer
            -- lists as not learnable yet. Said once, at Info, and the visit is
            -- done -- by spell id, so it reads the same in every language.
            why = ("%s; the step's spell %d (%s) is a later rank, listed but not learnable yet: %s")
                :format(tostring(why or "learned"), v.goal.spellId, tostring(v.goal.name), tostring(v.later))
            logf("Info", "trainer: learned %s; the step's spell %d (%s) is a later rank that "
                .. "is not learnable yet (%s).", table.concat(v.names, ", "), v.goal.spellId,
                tostring(v.goal.name), tostring(v.later))
        elseif v.bought > 0 then
            status = "bought"
            why = ("%s, but spell %d does not read known"):format(
                tostring(why or "learned"), v.goal.spellId)
            logf("Warn", "trainer: learned %s, but the step's spell %d (%s) still does not "
                .. "read known.", table.concat(v.names, ", "), v.goal.spellId,
                tostring(v.goal.name))
        elseif v.miss then
            status, why = "absent", v.miss
        end
    end
    local detail = {
        status = status, why = why, bought = v.bought, names = v.names,
        satisfied = sat, need = v.short and v.short.need, have = v.short and v.short.have,
    }
    self._v = nil
    self._last = detail
    return status, detail
end

function Trainer:_closing(v, t)
    local up = Trainer.WindowUp()
    if up and (t - v.closeAt) < Trainer.cfg.CLOSE_SECS then return "wait", {} end
    if up then
        logf("Warn", "trainer: the window is still open %ds after CloseTrainer -- "
            .. "leaving it.", Trainer.cfg.CLOSE_SECS)
    end
    -- The spellbook can trail the list by a moment: a purchase that was proved
    -- by its row is given the rest of CONFIRM_SECS to read known.
    if v.result == "done" and v.goal.spellId and v.bought > 0 and v.boughtAt
        and Trainer.Satisfied(v.goal) ~= true
        and (t - v.boughtAt) < Trainer.cfg.CONFIRM_SECS then
        return "wait", {}
    end
    return self:_finish(v, v.result or "done", v.why)
end

-- One tick of a visit to the trainer window that is up.
--
--   "wait"     call again next tick. detail.progress is true on the tick a
--              purchase was proved.
--   "done"     the goal reads satisfied, or there was nothing (more) it asks for
--   "bought"   purchases were proved, but the goal's spell does not read known
--   "notnow"   cannot be paid for: detail.need / detail.have, in copper
--   "refused"  a switch is off, or the primary profession slots are full
--   "absent"   this trainer does not offer it, or not yet
--   "failed"   two unproved purchases, or the list could not be read
--   "closed"   the window went away under us
--
-- detail = { why, bought, names, satisfied, need, have }. The window is closed
-- (CloseTrainer, bounded) before any answer but "wait" and "closed".
function Trainer:Visit(goal, opts)
    opts = type(opts) == "table" and opts or {}
    local t = now()
    local key = tostring(opts.key or (type(goal) == "table"
        and (tostring(goal.spellId) .. "|" .. tostring(goal.name) .. "|" .. tostring(goal.text)))
        or "?")
    local v = self._v
    if not v or v.key ~= key then
        local g = {}
        for k, val in pairs(type(goal) == "table" and goal or {}) do g[k] = val end
        -- THE OTHER SPELLS THE STEP LISTS (RXP-40). The quest engine keys a
        -- route visit "step:<idx>"; the adapter's step is read for its other
        -- `.train` ids when the action did not carry them itself.
        local idx = forever() and tonumber(key:match("^step:(%d+)$")) or nil
        if g.spellId and idx and type(goal) == "table" and goal.spellIds == nil then
            local ids = Trainer.StepSpellIds(idx)
            if ids and #ids > 1 then Trainer.AddWants(g, ids) end
        end
        v = { key = key, goal = g, at = t, bought = 0, namedBought = 0, names = {} }
        self._v = v
    end

    -- NEVER IN COMBAT, and a fight does not run the clocks down. Nor does any
    -- other stretch in which the visit was not ticked (the quest engine does
    -- not reach its route arm while it fights, rests or is paused): a gap of
    -- more than TICK_GAP since the last tick that got this far is taken out of
    -- every clock here.
    if inCombat() then return "wait", { why = "in combat" } end
    if v.tickAt and (t - v.tickAt) > Trainer.cfg.TICK_GAP then
        local held = t - v.tickAt
        if v.pending then v.pending.at = v.pending.at + held end
        if v.closeAt then v.closeAt = v.closeAt + held end
        if v.boughtAt then v.boughtAt = v.boughtAt + held end
    end
    v.tickAt = t

    if v.phase == "close" then return self:_closing(v, t) end

    if Trainer.WindowUp() then
        v.sawWindow = true
    elseif not v.sawWindow then
        -- GOSSIP FIRST, WINDOW SECOND. The window has never been up in this
        -- visit: an NPC whose menu is up is asked for training, and a window
        -- still on its way is waited for -- neither is "the window went away".
        v.openAt = v.openAt or t
        local st, d = Trainer.OpenViaGossip(v)
        if st == "none" then
            return self:_finish(v, "absent", ("the NPC's gossip menu offers no training: %s")
                :format(tostring(d.why)))
        end
        if (t - v.openAt) < Trainer.cfg.OPEN_SECS then
            return "wait", { why = d.why or "asking the gossip menu for training" }
        end
        return self:_finish(v, "closed", "the trainer window never opened")
    else
        return self:_finish(v, "closed", "the trainer window went away")
    end

    local cfg = Trainer.cfg
    local p = v.pending
    if p then
        local proof = self:_confirmed(v)
        if proof then
            v.bought = v.bought + 1
            v.boughtAt = t
            v.names[#v.names + 1] = tostring(p.name)
            if p.named then v.namedBought = v.namedBought + 1 end
            self._path = p.path
            v.pending = nil
            logf("Info", "trainer: %s accepted -- %s learned for %dc (%s; taken as %s).",
                p.label, tostring(p.name), p.cost or 0, proof, tostring(p.rule or "asked for"))
            return "wait", { progress = true }
        end
        self:_popup(v)
        if (t - p.at) < cfg.CONFIRM_SECS then return "wait", {} end
        if p.try < cfg.TRIES then
            local rows, info = Trainer.Read()
            local row = findRow(rows, p.name, p.subText)
            if row and row.category == "available" then
                local other = p.path == "api" and "button" or "api"
                logf("Warn", "trainer: %s for %q was not confirmed in %ds -- trying %s once.",
                    p.label, tostring(p.name), cfg.CONFIRM_SECS,
                    other == "button" and "the Train button" or "BuyTrainerService")
                self:_issue(v, row, other, p.try + 1, p.tried, {
                    named = p.named, rule = p.rule, money = info and info.money,
                    hadProfession = p.hadProfession, spellId = p.spellId })
                if v.pending then return "wait", {} end
                -- _issue could not call anything: v.result is set.
                self:_startClose(v, t)
                return "wait", {}
            end
        end
        v.pending = nil
        v.result = "failed"
        v.why = ("could not learn %q -- tried %s; neither was confirmed in %ds"):format(
            tostring(p.name), table.concat(p.tried, ", then "), cfg.CONFIRM_SECS)
        logf("Warn", "trainer: %s. The row still reads available and nothing was bought.",
            v.why)
        self:_startClose(v, t)
        return "wait", {}
    end

    -- --- decide ------------------------------------------------------------
    if not v.result then
        local g = v.goal
        if g.spellId and not g.all and v.bought == 0 and Trainer.Satisfied(g) == true
            and Trainer.AllKnown(g) then
            v.result, v.why = "done", ("%s is already known"):format(tostring(g.name or g.spellId))
        elseif v.bought >= cfg.MAX_PER_VISIT then
            v.result, v.why = "done", ("stopped after %d purchases"):format(v.bought)
            logf("Warn", "trainer: stopped after %d purchases in one visit.", v.bought)
        else
            -- Some clients open the list with a remembered filter; a hidden
            -- "available" row would read as a trainer that teaches nothing.
            if not v.filtered then
                v.filtered = true
                local e = E()
                local on
                pcall(function() on = tri(e.GetTrainerServiceTypeFilter("available")) end)
                if on == false then
                    pcall(function() e.SetTrainerServiceTypeFilter("available", true) end)
                    return "wait", {}
                end
            end
            local rows, info = Trainer.Read()
            if rows and v.bought == 0 and Trainer.ProfessionProves(g) then
                -- The profession list says it is learned (Apprentice Cooking
                -- has no row once it is known): nothing to buy.
                v.result, v.why = "done", ("%s is already learned (it is in the profession list)")
                    :format(tostring(g.name))
            elseif not rows then
                v.result, v.why = "failed", tostring(info)
                logf("Warn", "trainer: %s -- nothing can be learned here.", v.why)
            else
                local s = Trainer.Settings()
                if not v.described then
                    v.described = true
                    Trainer.Describe(rows, info)
                end
                local ctx = { money = info.money, reserve = s.reserve,
                              isTradeskill = info.isTradeskill,
                              professions = Trainer.Professions(),
                              primaryLimit = (Trainer.PrimaryLimit()),
                              allowProfessions = s.professions, allowClass = s.class,
                              allowRiding = nil, known = nil }
                -- classic_beta -- or an unread flavour, the safe side: riding
                -- cleared only on a flavour that READS (O-4; no owner switch
                -- since 2026-10-22), and a listed spell that reads known is
                -- never bought again. Any other flavour: as before.
                if ridingO4() then
                    ctx.allowRiding = flavourOrNil() ~= nil
                    ctx.known = Trainer.KnowsSpell
                end
                local d
                for _ = 1, 2 do
                    d = Trainer.Decide(g, rows, ctx)
                    if d.verdict == "buy" then
                        local row = d.service
                        -- HUMAN TIMING (classic_beta; 0 elsewhere): a pause before each
                        -- Learn press. Nothing is pending yet, so no confirm clock runs
                        -- during it; the visit just waits a few more ticks.
                        local Hm = AA.Humanise
                        if Hm and Hm.InteractDelay then
                            if not v.humanDue then
                                v.humanDue = t + Hm:InteractDelay(false)
                            end
                            if t < v.humanDue then
                                v.tickAt = t
                                return "wait", { why = "a short human pause before learning" }
                            end
                            v.humanDue = nil
                        end
                        self:_issue(v, row, self._path or "api", 1, nil, {
                            named = d.named, rule = d.rule, money = info.money,
                            spellId = d.wantId,
                            hadProfession = ctx.professions
                                and (row.skillLine ~= nil
                                     and ctx.professions.byName[row.skillLine:lower()] ~= nil)
                                or nil })
                        if v.pending then return "wait", {} end
                        d = nil
                        break
                    end
                    -- A verdict about the NAMED row does not end an "everything"
                    -- visit: it is said once, and the rest of the list follows.
                    if d.named and g.all and info.isTradeskill == false
                        and d.verdict ~= "refuse" and d.verdict ~= "unknown" then
                        if d.verdict == "notnow" then
                            v.short = d
                            logf("Info", "trainer: not now -- %s.", d.why)
                        elseif d.verdict ~= "done" and v.namedBought == 0 then
                            v.miss = d.why
                            logf("Warn", "trainer: %s.", d.why)
                        end
                        g._namedOff = true
                    else
                        break
                    end
                end
                if d then
                    if d.verdict == "notnow" then
                        v.short = d
                        v.result, v.why = "notnow", d.why
                        logf("Info", "trainer: not now -- %s.", d.why)
                    elseif d.verdict == "refuse" then
                        v.result, v.why = "refused", d.why
                        logf("Warn", "trainer: %s.", d.why)
                    elseif d.verdict == "unknown" then
                        v.result, v.why = "failed", d.why
                        logf("Warn", "trainer: %s -- nothing was bought on a guess.", d.why)
                    elseif d.verdict == "unavailable" or d.verdict == "absent" then
                        if v.namedBought > 0 then
                            v.result, v.why = "done", "learned " .. table.concat(v.names, ", ")
                            -- The named row left is a LATER rank that is listed
                            -- but not learnable yet (Journeyman First Aid after
                            -- the Apprentice row): _finish must not call the
                            -- visit a failure for it. Issue #45.
                            if d.verdict == "unavailable" then v.later = d.why end
                        else
                            local avail = 0
                            for i = 1, #rows do
                                if rows[i].category == "available" then avail = avail + 1 end
                            end
                            if d.verdict == "absent" and avail == 0 and #rows > 0 then
                                -- A list with nothing AVAILABLE has nothing to
                                -- learn: not a failed errand.
                                v.result = "done"
                                v.why = ("nothing available to learn here (%d rows, none available)")
                                    :format(#rows)
                                logf("Info", "trainer: %s.", v.why)
                            else
                                v.result, v.why = "absent", d.why
                                logf("Warn", "trainer: %s.", d.why)
                            end
                        end
                    else
                        if v.short then
                            v.result, v.why = "notnow", v.short.why
                        else
                            v.result = "done"
                            v.why = v.bought > 0 and ("learned " .. table.concat(v.names, ", "))
                                or d.why
                        end
                    end
                end
            end
        end
    end

    self:_startClose(v, t)
    return "wait", {}
end

-- === WHERE, FOR A STEP THAT DOES NOT SAY (RXP-41) =========================
--
-- `G/GuideVault_001.lua:5879-5899` (Wetlands) and three more bare `.trainer`
-- steps list gotos for six classes and none for Shaman and Warlock; RXP's
-- `.trainer` with no goto is "go to your trainer". The quest engine's own
-- lookup (_routeTrainClaim) asks the imported claims within 500 yd, which in
-- the Wetlands finds nothing. This answers the same question wider, from the
-- two lists that name THIS character's trainers:
--
--   1. the trainer rows harvested from the user's own RestedXP guides
--      (AA.GuideServices, RXP-39) -- the NPC the guide's author walked to,
--      kept only when its detail is this character's class (or the step's
--      profession);
--   2. AA.ServiceClaims class_trainer / profession_trainer / riding_trainer
--      rows of that detail, ranked as that module ranks them.
--
-- Same continent only, within LOCATE.MAX_YD. The nearer wins, a guide row on
-- a tie (a claim's distance is already weighted by its confidence). Pure but
-- for the reads it is handed or makes: nothing walks here.
--
--   ctx = { x, y, map (required), class, faction, guideRows }  -- the last
--   three override the live reads (tests)
--
-- Returns { x, y, name, source = "guide" | "claim", d, kind, detail, conf },
-- or nil and why. A nil is a question: an unread class or position is "no
-- answer", never "the nearest trainer of any class".
Trainer.LOCATE = { MAX_YD = 4000 }

local CLASS_NAME = { WARRIOR = "Warrior", PALADIN = "Paladin", HUNTER = "Hunter", ROGUE = "Rogue",
                     PRIEST = "Priest", SHAMAN = "Shaman", MAGE = "Mage", WARLOCK = "Warlock",
                     DRUID = "Druid" }

function Trainer.PlayerClass()
    local token
    pcall(function()
        local _, t = E().UnitClass("player")
        token = str(t)
    end)
    return token and CLASS_NAME[token] or nil
end

local function playerFaction()
    local g
    pcall(function() g = str(E().UnitFactionGroup("player")) end)
    if g == "Alliance" or g == "Horde" then return g end
    return nil
end

-- Does the step name a weapon skill (by its goal's name, or in its words)?
function Trainer.NamesWeaponSkill(act)
    local g = Trainer.GoalFor(act)
    if Trainer.IsWeaponSkill(g.name) then return true end
    return Trainer.WeaponsIn(g.text) ~= nil
end

-- Is the guide's class-trainer row `r` a trainer of ANOTHER class (issue 69)?
-- A paladin in Ironforge was walked to Bilban Tosslespanner, the Warrior
-- Trainer: the guide row said "Train your class spells", which GuideServices
-- reads as this character's class. The claimed spawn's subtitle ("Warrior
-- Trainer") settles it. true only when that subtitle names a class and it is
-- not `want` (lowercase); no claim, no subtitle, unreadable -> false (kept).
local CLASS_WORDS = { warrior = true, paladin = true, hunter = true, rogue = true, priest = true,
    shaman = true, mage = true, warlock = true, druid = true, ["death knight"] = true,
    monk = true, ["demon hunter"] = true, evoker = true }
function Trainer._otherClassTrainer(r, want)
    if type(r) ~= "table" or type(want) ~= "string" then return false end
    local NS = AA.NpcSpawnClaims
    if not (NS and NS.Get) then return false end
    local ids = {}
    if num(r.id) then
        ids[1] = num(r.id)
    elseif type(r.name) == "string" and NS.IdsByName then
        pcall(function() ids = NS:IdsByName(r.name) or {} end)
    end
    local other = false
    for i = 1, #ids do
        local recs
        pcall(function() recs = NS:Get(ids[i]) end)
        for j = 1, #(type(recs) == "table" and recs or {}) do
            local sub = lower(recs[j].sub)
            local cls = sub and sub:match("^(.-) trainer$")
            if cls and CLASS_WORDS[cls] then
                if cls == want then return false end
                other = true
            end
        end
    end
    return other
end

function Trainer.Locate(act, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    if not forever() then return nil, "trainer lookup by kind is classic_beta's" end
    local x, y, map = num(ctx.x), num(ctx.y), num(ctx.map)
    if not (x and y and map) then return nil, "where the character is could not be read" end
    local kind, detail = Trainer.KindFor(act)
    local claimKind
    if kind == "class" then
        claimKind = "class_trainer"
        detail = ctx.class or Trainer.PlayerClass()
        if not detail then return nil, "this character's class could not be read" end
    elseif kind == "profession" then
        claimKind = "profession_trainer"
    elseif kind == "pet_trainer" then
        -- A hunter trains its pet at its own class trainer, so a hunter is
        -- sent there. Any other class is answered from the imported list's
        -- pet_trainer claims (2026-11-08), never "the nearest trainer of any
        -- class": an unread class is still no answer.
        detail = ctx.class or Trainer.PlayerClass()
        if not detail then return nil, "this character's class could not be read" end
        if detail == "Hunter" then
            claimKind = "class_trainer"
        else
            claimKind, detail = "pet_trainer", nil
        end
    elseif kind == "riding" then
        if flavourOrNil() == nil then
            return nil, "mount and riding training is held: the game flavour cannot be read"
        end
        claimKind, detail = "riding_trainer", nil
    elseif kind == nil and Trainer.NamesWeaponSkill(act) then
        -- KindFor stays silent on a weapon skill (its callers walk on a kind);
        -- the weapon masters are the imported list's weapon_master claims.
        claimKind, detail = "weapon_master", nil
    else
        return nil, "the step names no kind of trainer that can be looked up"
    end
    local maxYd = Trainer.LOCATE.MAX_YD
    local want = lower(detail)
    local best

    -- 1. The guide's own trainers.
    local GS = AA.GuideServices
    local rows = ctx.guideRows
    if rows == nil and GS and GS.Rows then pcall(function() rows = GS:Rows() end) end
    local mine = ctx.faction or playerFaction()
    if type(rows) == "table" and want then
        for i = 1, #rows do
            local r = rows[i]
            if type(r) == "table" and r.category == "trainer" and r.map == map
                and num(r.x) and num(r.y) and lower(r.detail) == want
                and not (mine and r.faction and r.faction ~= mine) then
                local skipped = false
                if GS and GS.IsSkipped then
                    pcall(function() skipped = GS:IsSkipped(r, "trainer") and true or false end)
                end
                if not skipped and claimKind == "class_trainer"
                    and Trainer._otherClassTrainer(r, want) then
                    skipped = true
                end
                local d = ((r.x - x) ^ 2 + (r.y - y) ^ 2) ^ 0.5
                if not skipped and d <= maxYd and (not best or d < best.eff) then
                    best = { x = r.x, y = r.y, name = r.name, source = "guide", d = d, eff = d,
                             kind = claimKind, detail = detail, conf = "guide" }
                end
            end
        end
    end

    -- 2. The imported claims.
    local SC = AA.ServiceClaims
    if SC and SC.Candidates then
        local on = false
        pcall(function() on = SC:Enabled() and true or false end)
        if on then
            local list
            pcall(function()
                list = SC:Candidates(claimKind, { x = x, y = y, map = map, detail = detail,
                                                  captured = true, reach = maxYd })
            end)
            local c = type(list) == "table" and list[1] or nil
            local rec = c and c.rec
            if type(rec) == "table" then
                local cx, cy = rec.x, rec.y
                if type(rec.cap) == "table" and num(rec.cap.x) and num(rec.cap.y) then
                    cx, cy = rec.cap.x, rec.cap.y
                end
                local eff = num(c.eff) or num(c.d)
                if num(cx) and num(cy) and eff and (not best or eff < best.eff) then
                    best = { x = cx, y = cy, name = rec.n, source = "claim", d = num(c.d) or eff,
                             eff = eff, kind = claimKind, detail = detail,
                             conf = rec.conf or "unknown" }
                end
            end
        end
    end

    if not best then
        return nil, ("no %s%s within %d yd on this continent"):format(
            claimKind:gsub("_", " "), detail and (" (" .. detail .. ")") or "", maxYd)
    end
    return best
end

-- "Where do I learn my class spells": the nearest trainer of THIS character's
-- class from where it stands (ctx may override map / x / y / faction / guideRows,
-- as Locate's). Returns Locate's answer, or nil and why.
function Trainer.NearestClassTrainer(ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local c = {}
    for k, v in pairs(ctx) do c[k] = v end
    if not (num(c.x) and num(c.y)) then
        pcall(function() c.x, c.y = (Trainer._env or Host).ObjectPosition("player") end)
    end
    if not num(c.map) then
        pcall(function() c.map = AA.Travel and AA.Travel:PlayerMapID() end)
    end
    return Trainer.Locate({ text = "Train your class spells" }, c)
end

AA.Trainer = Trainer
return Trainer
