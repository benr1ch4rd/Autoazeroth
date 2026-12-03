-- aa/systems/guide_services.lua -- AA.GuideServices
--
-- VENDORS, REPAIRERS, TRAINERS, FLIGHT MASTERS AND INNKEEPERS, READ OUT OF THE
-- RESTEDXP GUIDES THE USER HAS INSTALLED, and merged into AA.ServiceNPCData so
-- Travel can walk to them.
--
-- === WHY THIS EXISTS =====================================================
--
-- Owner, 2026-10-07: "we really need to find a better method of finding
-- vendors and repair NPC's too". The live log behind it:
--
--   [Interact]    vendor: none found nearby.
--   [QuestEngine] vendor run failed: not found
--   [Travel]      Vendor (Taldan) at 385 yd, via the service NPC table.
--
-- aa/data/classic_beta/service_npcs.lua is generated from client files and has
-- ZERO repairers: repair is an npcFlag, and no reader of them is measured on
-- this client (NPCFlags is untried here, 2026-10-31; aa/systems/npc_capture.lua
-- quotes the generated header on it). Until now the
-- only source was a person standing in front of each NPC and pressing capture.
--
-- The guide addon already holds the answer. A guide step that sends the player
-- to a merchant looks like this in memory (measured, see below):
--
--   goto    wx=-2659.45 wy=-4822.45 zone=1432 instance=0
--   (text)  "Talk to Gothor Brumn"
--   vendor  text="Vendor and Repair"
--   target  unitlist={ "Gothor Brumn" }
--
-- A world position, a continent, a name, and -- in the words of the step --
-- whether the guide's author repaired there.
--
-- === MEASURED LIVE, 2026-10-07 ===========================================
--
-- Build 1.60.1.70245 (interface 16001), RXP v4.11.9, Alliance warrior,
-- through the agent bridge, read-only:
--
--   * `RXP.guides` is the registry: a table keyed "<group>||<name>". It held
--     23 guides and ALL 23 were parsed (each has `.steps`); `RXP.guideCache`
--     and `RXP.embeddedGuides` were empty. 1967 steps in total.
--   * 56 steps carry a `vendor` element and all 56 also carry a goto with
--     world coordinates. 26 `trainer`, 9 `fp`, 8 `home`, likewise all placed.
--     4 of the 56 vendor steps say "repair".
--   * A goto element carries `instance`: the CONTINENT map id (0 Eastern
--     Kingdoms, 1 Kalimdor, 2991 Zephras Isle). That is the number Travel
--     filters on, so no map conversion is needed.
--   * RXP registers only the guides that apply to this character (faction,
--     class), and drops `<< Class` steps while parsing. So the registry is
--     already this character's, and a step's class tag is NOT in memory.
--
-- NOT MEASURED: a Horde character, and a client where RXP has NOT parsed
-- every guide. On such a client a guide is a metadata table with no `.steps`,
-- its text is closed over by a parser function, and this file does not call
-- that parser (see below). Those guides are counted as `unparsed` and logged.
--
-- === WHAT THIS FILE WILL NOT DO ==========================================
--
-- It READS the addon's tables and writes to none of them, the same promise
-- aa/systems/rxp_adapter.lua makes. In particular it never calls
-- RXP:FetchGuide or a guideCache parser to force a guide to load: ParseGuide
-- writes addon.step, addon.guide and addon.currentGuideName as it goes, and a
-- bot that mutates the thing it is reading cannot be reasoned about.
--
-- It stores NO z. A guide has no height; the row goes into the table without
-- one and Travel asks the ground probe when it routes
-- (AA.MapTravel.GroundZNear).
--
-- It touches classic_beta ONLY. On any other flavour, and on an unrecognised
-- client, Refresh declines and nothing reaches the table.
--
-- === A GUIDE'S WORD IS A CLAIM ===========================================
--
-- "Vendor and repair" in a guide is what its author did, on some build, on
-- some day. A repair row from a guide is therefore marked `claimed = true` and
-- Travel ranks it BELOW every confirmed repairer. It becomes `confirmed` when
-- a merchant window opens at that NPC and CanMerchantRepair() says yes, and it
-- is dropped for the session when CanMerchantRepair() says no, or when the bot
-- arrives and the NPC is not there. All three live in memory only; nothing is
-- written to disk here (persisting a confirmation is a later task -- note that
-- aa/systems/buying.lua already captures a merchant it opens, to user_npcs/).
local Host, AA = ...

-- The active Guide Provider's reader; AA.RXP itself by default (and when AA.Guide is absent).
local function guide() return (AA.Guide and AA.Guide()) or AA.RXP end

local GS = {
    name = "GuideServices",
    _rows = {},        -- the last walk
    _stats = nil,
    _sig = nil,        -- registry signature the last walk was made against
    _walks = 0,
    _confirmed = {},   -- [npc key] = true : CanMerchantRepair() said yes
    _skipped = {},     -- [npc key] = { all = true } or { repair = true }
}
AA.GuideServices = GS

local LOG = "GuideServices"

GS.cfg = {
    -- The only flavour this runs on.
    FLAVOUR = "classic_beta",
    -- Two steps name the same NPC when they are this close. A guide revisits a
    -- vendor many times and its coordinates wander by a yard between visits
    -- (measured: -5639.71 and -5638.85 for one NPC).
    DEDUPE_YD = 10,
    -- A guide row and a generated or captured row of the same NAME are the
    -- same NPC inside this distance. Generous: a capture is taken where the
    -- NPC stood that day and some of them pace.
    TIE_YD = 60,
    -- Whatever its name, a guide row this close to a row the table already has
    -- adds nothing Travel could use. The generated flight rows are taxi NODES
    -- under the node's name, 0-3 yd from the NPC.
    SAME_SPOT_YD = 8,
}

-- Guide element tag -> service table category.
--
-- RXP-39 (2026-10-22): `.train <id>` and `.stable` are service steps too. The
-- Horde Shaman route has 82 `.train` lines and 1 `.trainer` (Shaman audit);
-- Druids and every Horde class are alike. A `.train` names its trainer in the
-- step's `.target` and stands at the step's goto, so it is a trainer row --
-- but only an ERRAND (not RXP's textOnly / reverse gate, functions.lua:3927)
-- with a `.target` and a PINNED goto, and never a pet ability learned by
-- fighting (its target is a beast). `.stable` is a stable master
-- (`stable_master` is the service table's spelling; travel.lua's
-- TABLE_CATEGORY says why).
local CATEGORY = {
    vendor  = "vendor",
    trainer = "trainer",
    train   = "trainer",
    fp      = "flightmaster",
    home    = "innkeeper",
    stable  = "stable_master",
}
local CATEGORY_ORDER = { "vendor", "trainer", "train", "fp", "home", "stable" }

-- The words of a `.train` the PET learns by fighting (rxp_adapter.lua's
-- isPetLearn, RXP-15): its `.target` is the beast to tame, not a trainer.
local PET_LEARN = { "attack mobs with it to learn", "[tame beast]" }

local PROFESSIONS = { ["alchemy"] = "Alchemy", ["blacksmithing"] = "Blacksmithing",
                      ["enchanting"] = "Enchanting", ["engineering"] = "Engineering",
                      ["herbalism"] = "Herbalism", ["leatherworking"] = "Leatherworking",
                      ["mining"] = "Mining", ["skinning"] = "Skinning",
                      ["tailoring"] = "Tailoring", ["cooking"] = "Cooking",
                      ["first aid"] = "First Aid", ["fishing"] = "Fishing" }

-- ---------------------------------------------------------------- utilities

local function logf(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then L[level](L, LOG, fmt, ...) end
end

local function num(v)
    if type(v) == "number" then return v end
    return nil
end

-- Guide text is addon data, not a WoW API return, but it is laundered anyway
-- where the helper exists: rxp_adapter.lua does the same for the same strings.
local function str(v)
    if AA.Unwrap then
        local okU, u = pcall(AA.Unwrap, v)
        if okU then v = u end
    end
    if type(v) ~= "string" or v == "" then return nil end
    return v
end

local function dist2(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return (dx * dx + dy * dy) ^ 0.5
end

-- "Alliance", "Alliance !Hunter", "Horde/Undead". nil for anything else: a
-- guide with no faction tag (Zephras Isle) is not evidence of a faction.
local function factionOf(enabledFor)
    local s = str(enabledFor)
    if not s then return nil end
    if s:find("Alliance", 1, true) and not s:find("!Alliance", 1, true) then return "Alliance" end
    if s:find("Horde", 1, true) and not s:find("!Horde", 1, true) then return "Horde" end
    return nil
end

-- One identity for an NPC across categories and re-walks: its name when the
-- guide gives one, its id otherwise, on a continent.
function GS.KeyOf(row)
    if type(row) ~= "table" then return nil end
    if type(row.gkey) == "string" then return row.gkey end
    local name = row.name or row.n
    local map = row.map or row.m
    local ident
    if type(name) == "string" and name ~= "" then
        ident = name:lower()
    elseif type(row.id) == "number" then
        ident = "#" .. tostring(row.id)
    end
    if not (ident and map) then return nil end
    return ident .. "@" .. tostring(map)
end

-- ------------------------------------------------------------------ one step

-- The world position a service step means, converted by the ADAPTER.
--
-- rxp_adapter.lua owns the coordinate convention (RXP's wx is our y -- see the
-- note above `waypoint` there) and its conversion is not exported, so the
-- chosen element is handed to RXP.NormaliseStep as a one-element step and the
-- directive read back. One conversion in the codebase, not two.
local function convert(el)
    local R = guide()
    if not (R and R.NormaliseStep and R.First) then return nil end
    local okN, step = pcall(R.NormaliseStep, { elements = { el } }, 0)
    if not okN or type(step) ~= "table" then return nil end
    local d = R.First(step, "goto") or R.First(step, "waypoint")
    if not (d and num(d.wx) and num(d.wy)) then return nil end
    return d
end

-- Names off the step's `.target` lines, in guide order, without repeats.
--
-- RXP's CheckNpcIds (functions.lua:4886) leaves three shapes in `unitlist`: a
-- plain name; "Name::1234" when the client language is not English; and a bare
-- "1234" when it could not resolve a name. The last two carry an npc id.
local function targetsOf(elements)
    local names, seen, id = {}, {}, nil
    for i = 1, #elements do
        local e = elements[i]
        if type(e) == "table" and e.tag == "target" then
            local list = e.unitlist
            if type(list) ~= "table" then list = e.targets end
            if type(list) == "table" then
                for j = 1, #list do
                    local s = str(list[j])
                    if s then
                        local nm, nid = s:match("^(.+)::(%d+)$")
                        if nm then
                            s = nm
                            id = id or tonumber(nid)
                        elseif s:match("^%d+$") then
                            id = id or tonumber(s)
                            s = nil
                        end
                        if s and not seen[s] then
                            seen[s] = true
                            names[#names + 1] = s
                        end
                    end
                end
            end
        end
    end
    return names, id
end

-- Is this `.train` element an errand to a trainer? Not RXP's gate forms
-- (flag 0x1 textOnly = "only for characters who have / lack it", 0x2
-- reverse; functions.lua:3956), and not a pet ability the pet learns by
-- fighting.
local function trainErrand(e)
    if e.textOnly == true or e.reverse == true then return false end
    local f = num(e.flags)
    if f and (f % 2 == 1 or math.floor(f / 2) % 2 == 1) then return false end
    local t = str(e.text)
    t = t and t:lower() or ""
    for i = 1, #PET_LEARN do
        if t:find(PET_LEARN[i], 1, true) then return false end
    end
    return true
end

-- WHICH trainer a row is: kind, detail.
--   "class",      <the character's class>   a class spell, "Train your class spells"
--   "profession", <its name>                a profession the step names
--   "pet",        "Pet"                     "Train your pet spells" (RXP-33)
--   "weapon",     nil                       a weapon skill (a weapon master)
--   nil, nil                                cannot tell
-- The registry RXP keeps is this character's own (its `<< Class` lines are
-- dropped at parse), so a class spell on it is this character's class.
-- info.class nil (unread) leaves the detail nil -- never a guessed class.
local function trainerDetail(e, tag, info)
    local cls = info and info.class or nil
    local T = AA.Trainer
    local title = str(e.title)
    if tag == "train" then
        if not title and info and info.spellName and num(e.id) then
            pcall(function() title = str(info.spellName(num(e.id))) end)
        end
        local low = title and title:lower() or nil
        if low and PROFESSIONS[low] then return "profession", PROFESSIONS[low] end
        if low and T and T.IsWeaponSkill and T.IsWeaponSkill(low) then return "weapon", nil end
        -- A profession word INSIDE the title: "Journeyman First Aid",
        -- "Apprentice Cooking" -- that profession's trainer.
        if low then
            for word, nm in pairs(PROFESSIONS) do
                local okF, at = pcall(string.find, low, "%f[%a]" .. word .. "%f[%A]")
                if okF and at then return "profession", nm end
            end
            -- Riding (O-4) is never a class-trainer row.
            if low:find("riding", 1, true) then return nil, nil end
        end
        -- A CLASS row only for a spell this class's own spell table lists
        -- (aa/data/classic_beta/class_spells.lua). A recipe (Heavy Linen
        -- Bandage at a First Aid trainer) is not; unreadable is a question --
        -- no kind, never a guessed class trainer.
        local isClass
        if T and T.IsClassSpell and num(e.id) then
            pcall(function() isClass = T.IsClassSpell(num(e.id), cls) end)
        end
        if isClass == true then return "class", cls end
        return nil, nil
    end
    if not (T and T.KindFor) then return nil, nil end
    local kind, name
    pcall(function() kind, name = T.KindFor({ text = str(e.text) }) end)
    if kind == "class" then return "class", cls end
    if kind == "profession" then return "profession", name end
    if kind == "pet_trainer" then return "pet", "Pet" end
    local weapons
    if T.WeaponsIn then pcall(function() weapons = T.WeaponsIn(str(e.text)) end) end
    if weapons then return "weapon", nil end
    return nil, nil
end

-- Every service row ONE raw guide step yields, or nil.
--
-- A row needs a service element AND a goto with world coordinates. A step can
-- yield more than one row: "set your hearthstone and buy milk" is an innkeeper
-- row and a vendor row for the same NPC.
function GS.StepRows(raw, info, index)
    if type(raw) ~= "table" or type(raw.elements) ~= "table" then return nil end
    local elements = raw.elements

    local svc, any = {}, false
    for i = 1, #elements do
        local e = elements[i]
        if type(e) == "table" and CATEGORY[e.tag] and not svc[e.tag]
            and (e.tag ~= "train" or trainErrand(e)) then
            svc[e.tag] = e
            any = true
        end
    end
    -- One trainer row per step: a `.trainer` line already makes it.
    if svc.trainer then svc.train = nil end
    if not next(svc) then return nil end

    -- WHICH GOTO. A step may carry several: RXP marks the ones that are only
    -- path points `hidePin` (measured, step 53 of 11-13 Loch Modan: two
    -- hidePin gotos, then the plain one at the trainer). The first PINNED goto
    -- is the place the step is about; with none pinned, the last one walked to.
    local pick, last
    for i = 1, #elements do
        local e = elements[i]
        if type(e) == "table" and (e.tag == "goto" or e.tag == "waypoint")
            and num(e.wx) and num(e.wy) then
            last = e
            if not pick and e.hidePin ~= true then pick = e end
        end
    end
    -- A `.train` row only at a PINNED goto: a step whose every goto is a path
    -- point says where to walk, not where the trainer stands.
    if svc.train and not pick then
        svc.train = nil
        if not next(svc) then return nil end
    end
    pick = pick or last
    if not pick then return nil end

    local d = convert(pick)
    if not d then return nil end
    -- The (0,0) read that sent V1 flying at the map centre. Never store it.
    if d.wx == 0 and d.wy == 0 then return nil end

    local names, targetId = targetsOf(elements)

    -- "repair", anywhere the step says it: the vendor line, another line, or
    -- the block RXP composed from them.
    local saysRepair = false
    local function scan(v)
        local s = str(v)
        if s and s:lower():find("repair", 1, true) then saysRepair = true end
    end
    for i = 1, #elements do
        if type(elements[i]) == "table" then scan(elements[i].text) end
    end
    scan(raw.text)
    scan(raw.hiddentext)

    local out = {}
    for _, tag in ipairs(CATEGORY_ORDER) do
        local e = svc[tag]
        if e then
            -- `.vendor 1362` and `.trainer 461` carry the npc id. `.home` and
            -- `.fp` do not: their `id`-shaped fields are an area and a taxi
            -- node, and a taxi node id in a creature-id field looks exactly
            -- like a right one (service_npcs.lua's header on flight rows).
            -- `.stable <id>` is the stable master's npc id too
            -- (functions.lua:3748, element.id). A `.train` id is a SPELL.
            local id
            if tag == "vendor" or tag == "trainer" or tag == "stable" then id = num(e.id) end
            id = id or targetId
            local row = {
                category = CATEGORY[tag],
                name = names[1],
                names = (#names > 0) and names or nil,
                id = id,
                x = d.wx, y = d.wy,
                map = num(d.instance),
                zone = num(d.zone),
                faction = info and info.faction or nil,
                source = "guide",
                guide = info and info.name or nil,
                step = index,
            }
            if tag == "vendor" and saysRepair then row.repair = true end
            if tag == "trainer" or tag == "train" then
                row.trainerKind, row.detail = trainerDetail(e, tag, info)
            end
            -- A `.train` row must name its NPC: the target line is how the
            -- step says which trainer (a spell id is not an NPC).
            if tag == "train" and not row.name then row = nil end
            if row and (row.name or row.id) then out[#out + 1] = row end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- ------------------------------------------------------------------ the walk

-- Every service row in a registry of guides. Returns rows, stats. Pure: it is
-- handed the tables and reads nothing else.
--
-- DEDUPED by (name or id) and position: the same category, the same continent,
-- within DEDUPE_YD, and either the same npc id or the same name. A duplicate
-- contributes what the first sighting lacked -- an id, a repair claim.
function GS.Walk(guides, opts)
    opts = type(opts) == "table" and opts or {}
    local rows = {}
    local stats = { guides = 0, steps = 0, serviceSteps = 0, unparsed = 0, unplaced = 0 }
    if type(guides) ~= "table" then return rows, stats end

    -- Sorted, so the walk -- and which duplicate is "first" -- does not depend
    -- on hash order.
    local keys = {}
    for k, g in pairs(guides) do
        if type(g) == "table" and type(g.steps) == "table" then
            keys[#keys + 1] = k
        else
            stats.unparsed = stats.unparsed + 1
        end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)

    local function same(a, b)
        if a.category ~= b.category or a.map ~= b.map then return false end
        if dist2(a.x, a.y, b.x, b.y) > GS.cfg.DEDUPE_YD then return false end
        if a.id and b.id then return a.id == b.id end
        if a.name and b.name then return a.name == b.name end
        return false
    end

    for _, k in ipairs(keys) do
        local g = guides[k]
        stats.guides = stats.guides + 1
        local info = { name = str(g.name), faction = factionOf(g.enabledFor),
                       class = opts.class, spellName = opts.spellName }
        local n = #g.steps
        for i = 1, n do
            stats.steps = stats.steps + 1
            local okS, got = pcall(GS.StepRows, g.steps[i], info, i)
            if okS and got then
                stats.serviceSteps = stats.serviceSteps + 1
                for j = 1, #got do
                    local row = got[j]
                    local dup
                    for r = 1, #rows do
                        if same(rows[r], row) then dup = rows[r] break end
                    end
                    if dup then
                        dup.id = dup.id or row.id
                        dup.name = dup.name or row.name
                        dup.names = dup.names or row.names
                        dup.detail = dup.detail or row.detail
                        dup.trainerKind = dup.trainerKind or row.trainerKind
                        if row.repair then dup.repair = true end
                    else
                        rows[#rows + 1] = row
                        if not row.map then stats.unplaced = stats.unplaced + 1 end
                    end
                end
            end
        end
    end
    return rows, stats
end

-- The addon's registry, or nil + why. ONE place that knows where RXP keeps it.
local function registry()
    local G = RXP
    if type(G) ~= "table" then return nil, "the RestedXP addon is not loaded" end
    local guides, current
    pcall(function() guides, current = G.guides, G.currentGuide end)
    if type(guides) == "table" and next(guides) ~= nil then return guides end
    -- The registry is where the addon keeps it today. Should a release move
    -- it, the guide on screen is still better than nothing.
    if type(current) == "table" and type(current.steps) == "table" then
        return { current }
    end
    return nil, "RestedXP has no guides registered yet"
end

-- Every service row in every guide the addon has registered for this
-- character. Also published as AA.RXP.ServiceSteps. Returns rows, stats -- or
-- an empty list and a reason.
-- What a live walk is handed: the character's class (Travel's spelling,
-- "Warrior") and the client's spell-name reader. Either may be nil.
local CLASS_NAME = { WARRIOR = "Warrior", PALADIN = "Paladin", HUNTER = "Hunter", ROGUE = "Rogue",
                     PRIEST = "Priest", SHAMAN = "Shaman", MAGE = "Mage", WARLOCK = "Warlock",
                     DRUID = "Druid" }
function GS.LiveOpts()
    local o = {}
    pcall(function()
        local _, t = UnitClass("player")
        t = str(t)
        o.class = t and CLASS_NAME[t] or nil
    end)
    local C = C_Spell
    if type(C) == "table" and type(C.GetSpellName) == "function" then
        o.spellName = function(id)
            local n
            pcall(function() n = str(C.GetSpellName(id)) end)
            return n
        end
    end
    return o
end

function GS.ServiceSteps()
    local guides, why = registry()
    if not guides then return {}, why end
    local okW, rows, stats = pcall(GS.Walk, guides, GS.LiveOpts())
    if not okW then return {}, "the guide walk failed: " .. tostring(rows) end
    return rows, stats
end

-- A cheap fingerprint of the registry: how many guides, how many steps. RXP
-- parses its embedded guides in batches after login, so the engine can load
-- before any of them exist; Refresh re-walks only when this changes.
local function signature(guides)
    local nG, nS = 0, 0
    for _, g in pairs(guides) do
        nG = nG + 1
        if type(g) == "table" and type(g.steps) == "table" then nS = nS + #g.steps end
    end
    return nG .. ":" .. nS
end

function GS:Rows() return self._rows end

-- How many rows of each kind the last walk produced.
function GS:Counts()
    local c = { vendor = 0, repair_claimed = 0, trainer = 0, flightmaster = 0, innkeeper = 0,
                stable_master = 0 }
    for i = 1, #self._rows do
        local r = self._rows[i]
        c[r.category] = (c[r.category] or 0) + 1
        if r.repair then c.repair_claimed = c.repair_claimed + 1 end
    end
    return c
end

-- -------------------------------------------------------------------- merge

local function isSkipped(self, key, category)
    local s = key and self._skipped[key]
    if not s then return false end
    if s.all then return true end
    return (category and s[category]) and true or false
end

-- Splice the guide rows into AA.ServiceNPCData.categories.
--
-- APPEND ONLY and idempotent, the same contract as NpcCapture:Merge: rows this
-- file added carry `_guide = true` and are stripped before re-adding; nothing
-- generated or captured is edited, moved or removed.
--
-- GENERATED AND CAPTURED ROWS WIN TIES. A guide row is not added when the
-- category already holds the same NPC (same id; or same name within TIE_YD) or
-- any row on the same spot (SAME_SPOT_YD).
function GS:Merge()
    local data = AA.ServiceNPCData
    if not (data and type(data.categories) == "table") then return false end
    local cats = data.categories

    for _, list in pairs(cats) do
        if type(list) == "table" then
            for i = #list, 1, -1 do
                if type(list[i]) == "table" and list[i]._guide then table.remove(list, i) end
            end
        end
    end

    local function tied(list, row)
        for i = 1, #list do
            local e = list[i]
            if type(e) == "table" and not e._guide and e.m == row.map
                and num(e.x) and num(e.y) then
                if row.id and e.id == row.id then return true end
                local d = dist2(e.x, e.y, row.x, row.y)
                if d <= GS.cfg.SAME_SPOT_YD then return true end
                if row.name and type(e.n) == "string"
                    and e.n:lower() == row.name:lower() and d <= GS.cfg.TIE_YD then
                    return true
                end
            end
        end
        return false
    end

    local function add(category, row, key, flags)
        if isSkipped(self, key, category) then return end
        local list = cats[category]
        if type(list) ~= "table" then
            -- A category the generated file OMITTED. `repair` and `vendor`
            -- are both omitted on classic_beta, so this is the main path.
            list = {}
            cats[category] = list
        end
        if tied(list, row) then return end
        list[#list + 1] = {
            n = row.name, id = row.id, x = row.x, y = row.y, m = row.map,
            zone = row.zone, _guide = true, src = "guide", gkey = key,
            detail = row.detail,
            claimed = flags and flags.claimed or nil,
            confirmed = flags and flags.confirmed or nil,
        }
    end

    -- A CLAIM A MERCHANT WINDOW HAS ALREADY ANSWERED. service_learn.lua writes
    -- what CanMerchantRepair() said onto the captured VENDOR row (`r`). A
    -- definite false there outlives the session, so the guide's claim about
    -- that NPC stays down after a reload too.
    local function refuted(row)
        local list = cats.vendor
        if type(list) ~= "table" then return false end
        for i = 1, #list do
            local e = list[i]
            if type(e) == "table" and e._user and e.r == false and e.m == row.map then
                if row.id and e.id == row.id then return true end
                if row.name and type(e.n) == "string" and e.n:lower() == row.name:lower()
                    and num(e.x) and num(e.y)
                    and dist2(e.x, e.y, row.x, row.y) <= GS.cfg.TIE_YD then
                    return true
                end
            end
        end
        return false
    end

    for i = 1, #self._rows do
        local row = self._rows[i]
        -- No continent, no row: Travel filters on the map id, and a row
        -- without one could only ever be reached by guessing.
        if row.map then
            local key = GS.KeyOf(row)
            add(row.category, row, key, nil)
            if row.category == "vendor" then
                if key and self._confirmed[key] then
                    add("repair", row, key, { confirmed = true })
                elseif row.repair and not refuted(row) then
                    add("repair", row, key, { claimed = true })
                end
            end
        end
    end
    return true
end

-- Walk the registry if it has changed, and merge. Cheap when nothing changed:
-- Travel calls this on every table lookup.
function GS:Refresh(force)
    local flavour = AA.Flavour and AA.Flavour.Get and AA.Flavour:Get() or nil
    if flavour ~= GS.cfg.FLAVOUR then
        return false, "guide services run on " .. GS.cfg.FLAVOUR .. " only"
    end
    local guides, why = registry()
    if not guides then return false, why end
    local okS, sig = pcall(signature, guides)
    if not okS then return false, "the guide registry is unreadable" end
    if sig == self._sig and not force then
        -- Same registry. Walked again only when the class was unread last
        -- time and reads now (the check is two pcalls, no walk).
        if self._class or not GS.LiveOpts().class then return true end
    end

    local opts = GS.LiveOpts()
    local okW, rows, stats = pcall(GS.Walk, guides, opts)
    if not okW then return false, "the guide walk failed: " .. tostring(rows) end
    self._rows, self._stats, self._sig = rows, stats, sig
    -- An unread class leaves the class trainers without a detail; it is read
    -- again on later calls rather than remembered as "none".
    self._class = opts.class
    self._walks = self._walks + 1
    self:Merge()

    local c = self:Counts()
    logf("Info", "%d guide(s), %d steps: %d vendor (%d say repair), %d trainer, "
        .. "%d flight master, %d innkeeper, %d stable master row(s) read from RestedXP.",
        stats.guides, stats.steps, c.vendor, c.repair_claimed, c.trainer,
        c.flightmaster, c.innkeeper, c.stable_master)
    if stats.unparsed > 0 then
        logf("Info", "%d registered guide(s) are not parsed yet and were not read "
            .. "-- open them in the RXP window to load them.", stats.unparsed)
    end
    if stats.unplaced > 0 then
        logf("Debug", "%d guide row(s) have no continent id and were not merged.",
            stats.unplaced)
    end
    return true
end

-- ------------------------------------------------------- skip and confirm

-- Is this guide NPC out for the session? `category` nil asks "entirely".
function GS:IsSkipped(row, category)
    return isSkipped(self, GS.KeyOf(row), category)
end

-- Drop a GUIDE row for the rest of the session: the bot went there and the NPC
-- was not there, or was not what the guide said. `category` nil drops the NPC
-- everywhere; "repair" drops only the repair claim.
--
-- Only a guide row can be skipped here. A captured or generated row answers
-- false and is left alone: those are not this file's to judge.
function GS:Skip(row, category, why)
    if type(row) ~= "table" then return false end
    if not (row._guide or row.source == "guide") then return false end
    local key = GS.KeyOf(row)
    if not key then return false end
    local s = self._skipped[key] or {}
    if category then s[category] = true else s.all = true end
    self._skipped[key] = s
    logf("Info", "%s (%s) skipped%s for this session -- %s.",
        tostring(row.n or row.name or row.id), key,
        category and (" as " .. category) or "", tostring(why or "no reason given"))
    self:Merge()
    return true
end

-- A merchant window is open at `name`, and CanMerchantRepair() answered
-- `canRepair`: true, false, or nil for "could not read". Returns "confirmed",
-- "refuted", or nil when this says nothing about a guide row.
--
-- nil CHANGES NOTHING. An unreadable answer is not "cannot repair".
function GS:NoteMerchant(name, canRepair, mapId)
    if type(name) ~= "string" or name == "" then return nil end
    if canRepair == nil then return nil end
    local want = name:lower()
    local hit
    for i = 1, #self._rows do
        local r = self._rows[i]
        if r.category == "vendor" and r.map and r.map == mapId
            and type(r.name) == "string" and r.name:lower() == want then
            hit = r
            break
        end
    end
    if not hit then return nil end
    local key = GS.KeyOf(hit)
    if not key then return nil end

    if canRepair == true then
        if self._confirmed[key] then return "confirmed" end
        self._confirmed[key] = true
        logf("Info", "%s repairs -- confirmed at the merchant window%s.", hit.name,
            hit.repair and " (the guide said so)" or " (the guide did not say)")
        self:Merge()
        return "confirmed"
    end

    -- A definite no. Only worth recording against a row that claimed it.
    if hit.repair and not isSkipped(self, key, "repair") then
        local s = self._skipped[key] or {}
        s.repair = true
        self._skipped[key] = s
        logf("Info", "%s cannot repair, whatever the guide says -- not offered "
            .. "as a repairer again this session.", hit.name)
        self:Merge()
        return "refuted"
    end
    return nil
end

-- MERCHANT_SHOW. Reads who the window belongs to and whether it repairs.
--
-- CanMerchantRepair is a Blizzard boolean and can be secret on this client
-- (MD/CLAUDE.md: booleans go through AA.SafeBool, never bare truthiness). It
-- is asked TWICE with opposite defaults: if the two answers agree the read was
-- real, and if they differ it was refused and the answer is nil.
function GS:OnMerchantShow()
    local name
    pcall(function() name = str(UnitName and UnitName("npc")) end)
    if not name then
        pcall(function() name = str(UnitName and UnitName("target")) end)
    end
    if not name then return nil end

    local can
    local fn = CanMerchantRepair
    if type(fn) == "function" then
        if AA.SafeBool then
            local a = AA.SafeBool(false, fn)
            local b = AA.SafeBool(true, fn)
            if a == b then can = a and true or false end
        else
            local okC, v = pcall(function() return fn() and true or false end)
            if okC then can = v end
        end
    end

    local mapId = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID() or nil
    if not mapId then return nil end
    return self:NoteMerchant(name, can, mapId)
end

-- --------------------------------------------------------------------- init

function GS:Init()
    -- The name the brief asked for, without editing rxp_adapter.lua.
    if AA.RXP and AA.RXP.ServiceSteps == nil then AA.RXP.ServiceSteps = GS.ServiceSteps end

    local okR, why = self:Refresh()
    if not okR then logf("Debug", "nothing merged at load: %s", tostring(why)) end

    -- NO EVENT FRAME HERE ANY MORE (2026-10-07). MERCHANT_SHOW is owned by
    -- aa/systems/service_learn.lua, which identifies the NPC, writes it to the
    -- capture store and calls NoteMerchant on this module. Two frames handling
    -- one event would judge the same window twice. OnMerchantShow stays as a
    -- callable for a client where that file did not load.
    return self
end

return GS
