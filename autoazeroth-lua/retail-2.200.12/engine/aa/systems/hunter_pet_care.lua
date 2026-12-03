-- aa/systems/hunter_pet_care.lua -- AA.HunterPetCare
--
-- CARING FOR THE HUNTER'S PET (classic_beta "WoW: Forever"). Owner request,
-- 2026-11-08: "hunter rotation needs to feed pet and use beast training etc".
-- Idont (Troll Hunter L11) finished the pet chain and owns a real pet (a level 6
-- Boar); a newly tamed pet is very unhappy and RUNS AWAY if it is not fed.
--
-- Called by the classic hunter levelling rotation
-- (aa/rotations/advanced/hunter/leveling/aa-classic/actor.lua) out of combat,
-- once per tick, behind three switches that bundle's Pet tab owns:
-- hunter_pet_feed, hunter_pet_train, hunter_pet_keepalive. Taming, stabling and
-- the RXP `petlearn` arm stay in aa/systems/hunter_pet.lua.
--
--   HPC.Resurrect(f)   pure: "revive" | "call" | nil   (the order: revive first)
--   HPC.NeedsMend(f)   pure: true when Mend Pet is wanted
--   HPC:CareTick(opt)  ooc: stance, auto-cast, FEED, BEAST TRAINING. true = the
--                      tick is owned (a channel or window is in flight): do
--                      nothing else this tick.
--   HPC:CombatTick(o)  in combat: PetAttack on the target we shoot
--   HPC:FoodWanted()   AA.Buying asks: a string when the bags hold no food the
--                      pet can eat (a buy trip), else nil
--   HPC:BuyPick(stock) AA.Buying, at an open merchant: the cheapest edible item
--   HPC:TrainerTripWanted() / NoteTrainerVisit()  AA.ClassTrainerStop's hook
--
-- === A NIL IS A QUESTION ====================================================
-- Every read is pcall'd and an unreadable one is never a definite answer: an
-- unknown happiness, an unknown CanPetEatItem, an unknown training-point count
-- or an unreadable pet book does NOTHING (no feed, no buy trip, no training).
-- Only a definite "no food the pet can eat" asks for a buy trip.
--
-- === MEASURED (agent bridge, classic_beta, Idont, 2026-11-08) ===============
--   * the GLOBAL GetPetHappiness is nil; C_PetInfo.GetPetHappiness() returns
--     (happiness = 2, damagePercentage = 100, loyaltyRate = 5)
--   * C_PetInfo has GetPetFoodTypes, GetPetLoyalty, GetPetTrainingPoints,
--     CanPetEatItem, PetAbandon (NEVER called here), PetAssistMode, PetRename
--   * globals PetAttack, PetAggressiveMode, GetPetExperience, GetPetActionInfo
--     exist; PetDismiss works (NEVER called here)
--   * Feed Pet 6991 and Beast Training 5149 are in aa/data/classic_beta/
--     class_spells.lua; IsSpellKnown(2641) was false until the chain finished.
--
-- === NOT MEASURED (see MD/classic_beta/hunter-pet-care.md) ==================
--   * the feed click flow (CastSpellByID(6991) then UseContainerItem while the
--     cursor is up, or PickupContainerItem) -- tried in that order, bounded
--   * the pet-trainer rank gating by hunter level; the pet-book name / info
--     calls (C_SpellBook.GetSpellBookItemName / GetSpellBookItemInfo, Pet bank)
--     and C_Spell.GetSpellAutoCast / SetSpellAutoCastEnabled, which exist
--   * MEASURED LATER (2026-11-08): the Beast Training window is the normal
--     trainer window (ClassTrainerFrame, GetNumTrainerServices / BuyTrainerService);
--     GetPetHappiness is (true, 3, 125, 20); GetPetTrainingPoints is (0, 5)
-- Each unmeasured path fails SAFE: it logs once and does nothing more.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local HPC = { name = "HunterPetCare" }
AA.HunterPetCare = HPC

local LOG = "HunterPetCare"

HPC.FEED_SPELL     = 6991
HPC.TRAIN_SPELL    = 5149
HPC.HAPPY          = 3      -- 1 unhappy, 2 content, 3 happy
HPC.CHECK_S        = 4      -- bag / pet reads while something is wanted
HPC.IDLE_CHECK_S   = 30     -- the same scan when the pet is happy (food stock)
HPC.TARGET_WAIT_S  = 2      -- Feed Pet cast -> targeting cursor up
HPC.CHANNEL_WAIT_S = 1.5    -- item clicked -> the channel shows
HPC.MAX_TRIES      = 4      -- failed feed attempts per episode, then rest
HPC.MAX_FEEDS      = 6      -- feeds per episode (a pet that never reads happy)
HPC.REST_S         = 300    -- rest after an exhausted episode
HPC.FOOD_LOW       = 3      -- edible items in the bags below which we shop
HPC.FOOD_KEEP      = 12     -- ... and how many to buy up to
HPC.NO_STOCK_S     = 1800   -- a merchant with nothing edible: no trip for this long
HPC.TRAIN_OPEN_S   = 4      -- Beast Training cast -> window lists skills
HPC.TRAIN_WAIT_S   = 1.2    -- DoCraft -> the list shows the change
HPC.TRAIN_TRIES    = 2      -- windows per (pet, level, points) signature
HPC.MAX_TRAIN      = 6      -- skills trained per window
HPC.ACTIVE_CAP     = 4      -- active abilities a pet may hold
HPC.TRIP_MIN_TP    = 4      -- unspent points below which a trainer trip is not worth it
HPC.ATTACK_EVERY_S = 3      -- PetAttack per target, at most this often
HPC.CALL_SPELL     = 883    -- Call Pet: shown as "Call <pet name>" in the book, so ALWAYS by id
HPC.REVIVE_SPELL   = 982    -- Revive Pet
HPC.LIFE_EVERY_S   = 6      -- Call / Revive tries, at most this often (a 5-10 s cast)
HPC.STANCE_EVERY_S = 3      -- stance re-asserts, at most this often
HPC.GROWL_EVERY_S  = 5      -- Growl has a 5 s cooldown
HPC.HP_DROP        = 4      -- percent of our health lost between two ticks = "we were hit"
HPC.HP_DROP_S      = 3      -- ... within this many seconds
-- stance -> { global function name, C_PetInfo function name, action-bar mode token }
-- MEASURED 2026-11-09 (classic_beta): PetAssistMode is NOT a global, only C_PetInfo.PetAssistMode;
-- PetDefensiveMode / PetPassiveMode / PetAggressiveMode / PetAttack are globals. Pet action bar
-- slots 8 / 9 / 10 read PET_MODE_ASSIST / PET_MODE_DEFENSIVEASSIST / PET_MODE_PASSIVE and
-- GetPetActionInfo's 4th return is isActive.
HPC.STANCES        = {
    assist     = { "PetAssistMode", "PetAssistMode" },
    defensive  = { "PetDefensiveMode" },
    passive    = { "PetPassiveMode" },
    aggressive = { "PetAggressiveMode" },
}
HPC.STANCE_DEFAULT = "assist"
HPC.STANCE_TOKENS  = { PET_MODE_ASSIST = "assist", PET_MODE_DEFENSIVEASSIST = "defensive",
                       PET_MODE_DEFENSIVE = "defensive", PET_MODE_PASSIVE = "passive",
                       PET_MODE_AGGRESSIVE = "aggressive" }

HPC.state = {
    feed  = { stage = nil, tries = 0, feeds = 0, nextAt = 0, restUntil = 0 },
    train = { stage = nil },
    eat   = {},          -- [item id] = true | false for the CURRENT pet
    eatPet = nil,        -- whose diet `eat` is
    scan  = nil,         -- last bag scan { at, foods, total, unknown }
    needFood = false,
    noStockUntil = 0,
    stance = {},         -- [pet guid or name] = mode set
    autocast = {},       -- [pet key .. spell] = true once handled
    attack = {},         -- [target guid] = time of the last PetAttack
    life = { at = -100 },-- last Call / Revive try
    stanceAt = -100, growlAt = -100, hpSeen = nil,
    tripLevel = nil,     -- hunter level of the last pet-trainer trip
    said = {},
}

-- ---------------------------------------------------------------- helpers --

local function log(level, fmt, ...)
    local args = { ... }
    pcall(function()
        local L = AA and AA.Log
        if L and L[level] then L[level](L, LOG, fmt, unpack(args)) end
    end)
end

-- Said once per key (and again only after `again` seconds, when given).
local function sayOnce(key, level, fmt, ...)
    local s = HPC.state.said
    if s[key] then return end
    s[key] = true
    log(level, fmt, ...)
end

local function isSecret(v)
    local f = issecretvalue
    if type(f) ~= "function" then return false end
    local ok, s = pcall(f, v)
    return ok and s and true or false
end

local function unwrap(v)
    if AA and AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
    end
    return v
end

local function num(v)
    v = unwrap(v)
    if v == nil or isSecret(v) then return nil end
    return tonumber(v)
end

-- true / false / nil. A number 1 / 0 counts; anything else is a question.
-- (NOT `ok and tri(v) or nil`: that turns a definite false into nil. triOf is
-- for a pcall result.)
local function tri(v)
    v = unwrap(v)
    if v == nil or isSecret(v) then return nil end
    if v == true or v == 1 then return true end
    if v == false or v == 0 then return false end
    return nil
end

local function triOf(ok, v)
    if not ok then return nil end
    return tri(v)
end

local function rd(fn, ...)
    if type(fn) ~= "function" then return false end
    local r = { pcall(fn, ...) }
    if not r[1] then return false end
    return true, r[2], r[3], r[4], r[5], r[6], r[7]
end

-- Through Unlock (PetAttack, DoCraft, the stance calls and the item use are
-- protected); refused when Unlock is absent. Never throws.
local function prot(fn, ...)
    if type(fn) ~= "function" then return false end
    local H = AA.Host
    if not (H and type(H.Unlock) == "function") then
        log("Debug", "Unlock is unavailable; refusing a protected call.")
        return false
    end
    return rd(H.Unlock, fn, ...)
end

local function now()
    local ok, t = rd(function() return GetTime() end)
    return ok and tonumber(t) or 0
end

local function lower(s) return type(s) == "string" and s:lower() or nil end

local function inCombat()
    local ok, v = rd(function() return UnitAffectingCombat("player") end)
    return ok and tri(v) == true
end

local function mounted()
    local ok, v = rd(function() return IsMounted and IsMounted() end)
    return ok and tri(v) == true
end

local function playerDead()
    local ok, v = rd(function() return UnitIsDeadOrGhost("player") end)
    return ok and tri(v) == true
end

-- true = moving, false = standing, nil = cannot tell.
local function playerMoving()
    local ok, v = rd(function() return GetUnitSpeed("player") end)
    v = ok and num(v) or nil
    if v == nil then return nil end
    return v > 0.05
end

local function playerBusy()
    local ok, c = rd(function() return UnitCastingInfo and UnitCastingInfo("player") end)
    if ok and c ~= nil then return true end
    local ok2, ch = rd(function() return UnitChannelInfo and UnitChannelInfo("player") end)
    return ok2 and ch ~= nil
end

local function channelName()
    local ok, n = rd(function() return UnitChannelInfo and UnitChannelInfo("player") end)
    if ok and type(unwrap(n)) == "string" then return unwrap(n) end
    return nil
end

local function spellKnown(id)
    for _, name in ipairs({ "IsPlayerSpell", "IsSpellKnown" }) do
        local f = AA.Host[name]
        if type(f) == "function" then
            local ok, v = rd(f, id)
            local t = triOf(ok, v)
            if t ~= nil then return t end
        end
    end
    return nil
end

local function castSpell(id)
    local f = AA.Host and AA.Host.CastSpellByID
    if type(f) ~= "function" then return false end
    local ok = prot(f, id)
    return ok
end

local function playerLevel()
    local ok, v = rd(function() return UnitLevel("player") end)
    return ok and num(v) or nil
end

-- ------------------------------------------------------------ pet reads ----

-- "none" | "dead" | "alive" | nil (cannot tell)
function HPC.PetState()
    local ok, ex = rd(function() return UnitExists("pet") end)
    if not ok then return nil end
    ex = tri(ex)
    if ex == nil then return nil end
    if ex == false then return "none" end
    local ok2, d = rd(function() return UnitIsDead("pet") end)
    d = triOf(ok2, d)
    if d == true then return "dead" end
    if d == false then return "alive" end
    return nil
end

local function petKey()
    local ok, g = rd(function() return UnitGUID("pet") end)
    g = ok and unwrap(g) or nil
    if type(g) == "string" and not isSecret(g) then return g end
    local ok2, n = rd(function() return UnitName("pet") end)
    n = ok2 and unwrap(n) or nil
    if type(n) == "string" and not isSecret(n) then return n end
    return nil
end

local function petLevel()
    local ok, v = rd(function() return UnitLevel("pet") end)
    return ok and num(v) or nil
end

-- 1 unhappy / 2 content / 3 happy, or nil. The GLOBAL is nil on this client.
function HPC.Happiness()
    local PI = C_PetInfo
    if type(PI) ~= "table" or type(PI.GetPetHappiness) ~= "function" then return nil end
    local ok, a, b2 = rd(PI.GetPetHappiness)
    if not ok then return nil end
    a, b2 = unwrap(a), unwrap(b2)
    if type(a) == "table" then a = a.happiness end
    -- MEASURED two ways: (2, 100, 5) and (true, 3, 125, 20). A leading boolean
    -- is "has a pet / happiness available"; the mood is the next return.
    if type(a) == "boolean" then
        if a == false then return nil end
        a = b2
    end
    local h = num(a)
    if h and h >= 1 and h <= 3 then return h end
    return nil
end

-- Training points the pet has left, or nil. The shape is NOT MEASURED: two
-- numbers are read as (total, spent), one number as the points left, a table
-- by its fields.
function HPC.TrainingPoints()
    local PI = C_PetInfo
    local f = (type(PI) == "table" and PI.GetPetTrainingPoints) or GetPetTrainingPoints
    if type(f) ~= "function" then return nil end
    local ok, a, b = rd(f)
    if not ok then return nil end
    a = unwrap(a)
    if type(a) == "table" then
        local left = num(a.available or a.left or a.remaining or a.trainingPoints)
        if left then return left end
        local total, spent = num(a.total), num(a.spent or a.used)
        if total and spent then return total - spent end
        return nil
    end
    a, b = num(a), num(b)
    -- MEASURED (0, 5) with every point spent: total - spent = -5. Never below 0.
    if a and b then return math.max(0, a - b) end
    return a and math.max(0, a) or nil
end

-- ----------------------------------------------------------- feed: reads ----

-- === DIETS (owner table, WoW Forever, 2026-11-09) ==========================
-- Fallback ONLY: the live C_PetInfo.GetPetFoodTypes / CanPetEatItem answer first.
-- Keyed by UnitCreatureFamily("pet"), lower case. A family not listed (Fox ...) has
-- no fallback: CanPetEatItem or nothing.
local OMNI = { meat = true, fish = true, cheese = true, bread = true, fungus = true, fruit = true }
HPC.FAMILY_DIET = {
    bear = OMNI, boar = OMNI,
    cat = { meat = true, fish = true }, crocolisk = { meat = true, fish = true },
    ["carrion bird"] = { meat = true, fish = true },
    raptor = { meat = true }, wolf = { meat = true }, spider = { meat = true },
    scorpid = { meat = true }, ["bird of prey"] = { meat = true },
    gorilla = { fungus = true, fruit = true }, bat = { fungus = true, fruit = true },
    crab = { fish = true, bread = true, fungus = true, fruit = true },
    turtle = { fish = true, fungus = true, fruit = true },
    hyena = { meat = true, fruit = true },
    tallstrider = { cheese = true, fungus = true, fruit = true },
    ["wind serpent"] = { fish = true, cheese = true, bread = true },
}

-- Item name -> diet type (meat / fish / cheese / bread / fungus / fruit) or nil.
-- The client files carry NO food type per item, so this is a keyword guess used
-- only when CanPetEatItem will not answer. First hit wins, in this order.
local FOOD_WORDS = {
    { "cheese", { "cheese", "dalaran sharp", "dwarven mild", "alterac swiss", "bleu", "cheddar",
                  "stormwind brie", "brie" } },
    { "fungus", { "mushroom", "morel", "truffle", "fungus", "bolete", "chanterelle" } },
    { "fish",   { "fish", "sunfish", "bass", "trout", "salmon", "eel", "snapper", "catfish",
                  "clam", "crab", "lobster", "tuna", "herring", "mackerel", "perch", "yellowtail",
                  "stonescale", "oilfish", "firefin", "darter" } },
    { "fruit",  { "apple", "melon", "berry", "berries", "banana", "pear", "fruit", "grape",
                  "etherfruit", "sunfruit", "pineapple", "plum", "peach" } },
    { "bread",  { "bread", "rye", "pumpernickel", "biscuit", "muffin", "cake", "roll", "sourdough",
                  "cornbread", "pie", "pretzel", "strudel", "tart" } },
    { "meat",   { "jerky", "meat", "steak", "ribs", "haunch", "sausage", "chop", "bacon", "ham",
                  "wing", "venison", "chicken", "mutton", "quail", "boar", "roast", "brisket",
                  "bear", "wolf", "tenderloin", "cutlet", "leg", "drumstick", "spleen" } },
}
function HPC.ClassifyFood(name)
    local n = lower(name)
    if not n then return nil end
    for i = 1, #FOOD_WORDS do
        local ws = FOOD_WORDS[i][2]
        for j = 1, #ws do
            if n:find(ws[j], 1, true) then return FOOD_WORDS[i][1] end
        end
    end
    return nil
end

-- The set of diet types the CURRENT pet eats, and where it came from:
-- "live" (GetPetFoodTypes) | "family" (the table above) | nil.
function HPC.Diet()
    local PI = C_PetInfo
    if type(PI) == "table" and type(PI.GetPetFoodTypes) == "function" then
        local ok, a, b2, c, d, e, f2, g = rd(PI.GetPetFoodTypes)
        if ok then
            local toks = {}
            local first = unwrap(a)
            if type(first) == "table" then
                for _, v in pairs(first) do toks[#toks + 1] = v end
            else
                toks = { a, b2, c, d, e, f2, g }
            end
            local set, any = {}, false
            for i = 1, 8 do
                local t = lower(unwrap(toks[i]))
                if t then
                    for _, ty in ipairs({ "meat", "fish", "cheese", "bread", "fungus", "fruit" }) do
                        if t:find(ty, 1, true) then set[ty], any = true, true end
                    end
                end
            end
            if any then return set, "live" end
        end
    end
    local ok2, fam = rd(function() return UnitCreatureFamily("pet") end)
    fam = ok2 and lower(unwrap(fam)) or nil
    if fam and HPC.FAMILY_DIET[fam] then return HPC.FAMILY_DIET[fam], "family" end
    return nil
end

-- An item's name: the caller's, the consumables catalogue, then the client.
local function itemName(id, name)
    if type(name) == "string" and name ~= "" then return name end
    local D = AA and AA.ConsumablesData
    local it = D and type(D.items) == "table" and D.items[id]
    if type(it) == "table" and type(it.name) == "string" then return it.name end
    local CI = C_Item
    if type(CI) == "table" and type(CI.GetItemNameByID) == "function" then
        local ok, n = rd(CI.GetItemNameByID, id)
        n = ok and unwrap(n) or nil
        if type(n) == "string" and n ~= "" and not isSecret(n) then return n end
    end
    return nil
end

-- true / false / nil for "can THIS pet eat item `id`" (`name` helps the
-- fallback). The live answer is cached per pet; when it will not answer, the
-- diet (live types, else the family table) judged against the item's name type.
-- An unknown diet or an unclassifiable name stays nil: never "inedible".
local function canEat(id, name)
    local st = HPC.state
    local key = petKey()
    if key ~= st.eatPet then st.eat, st.eatPet = {}, key end
    if st.eat[id] ~= nil then return st.eat[id] end
    local PI = C_PetInfo
    if type(PI) == "table" and type(PI.CanPetEatItem) == "function" then
        local ok, v = rd(PI.CanPetEatItem, id)
        v = triOf(ok, v)
        if v ~= nil then st.eat[id] = v; return v end
    end
    local diet = HPC.Diet()
    local ty = HPC.ClassifyFood(itemName(id, name))
    if diet and ty then return diet[ty] == true end
    return nil
end
HPC.CanEat = canEat

local function isHunter()
    local ok, _, cls = rd(function() return UnitClass("player") end)
    cls = ok and unwrap(cls) or nil
    return type(cls) == "string" and cls:upper() == "HUNTER"
end

-- true / false / nil: can the PLAYER use food item `id` at his level? From the
-- consumables catalogue (kind "food" and reqLevel); nil when it is not there.
function HPC.PlayerCanUse(id)
    local D = AA and AA.ConsumablesData
    local it = D and type(D.items) == "table" and D.items[id]
    if type(it) ~= "table" then return nil end
    if it.kind ~= "food" then return false end
    local lvl = playerLevel()
    local req = tonumber(it.reqLevel)
    if lvl and req and req > lvl then return false end
    return true
end

-- Every stack in the bags: { bag, slot, itemId, count } or nil when the bags
-- cannot be read at all.
local function bagItems()
    local CC = C_Container
    if type(CC) ~= "table" or type(CC.GetContainerNumSlots) ~= "function"
        or type(CC.GetContainerItemInfo) ~= "function" then return nil end
    local out = {}
    for bag = 0, 4 do
        local ok, slots = rd(CC.GetContainerNumSlots, bag)
        slots = ok and num(slots) or nil
        if slots then
            for slot = 1, slots do
                local ok2, info = rd(CC.GetContainerItemInfo, bag, slot)
                if ok2 and type(info) == "table" then
                    local id = num(info.itemID)
                    if id then
                        out[#out + 1] = { bag = bag, slot = slot, itemId = id,
                                          count = num(info.stackCount) or 1 }
                    end
                end
            end
        end
    end
    return out
end

-- Pure: the edible stacks among `items`, given `eat(id) -> true|false|nil`.
-- Returns foods (largest stack first), total count, unknown (any nil answer).
function HPC.EdibleFrom(items, eat)
    local foods, total, unknown = {}, 0, false
    for i = 1, #items do
        local it = items[i]
        local e = eat(it.itemId, it.name)
        if e == true then
            foods[#foods + 1] = it
            total = total + (it.count or 1)
        elseif e == nil then
            unknown = true
        end
    end
    table.sort(foods, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        if a.bag ~= b.bag then return a.bag < b.bag end
        return a.slot < b.slot
    end)
    return foods, total, unknown
end

-- One scan of the bags, throttled. nil when the bags cannot be read.
local function scan(force, every)
    local st = HPC.state
    local t = now()
    if not force and st.scan and (t - st.scan.at) < (every or HPC.CHECK_S) then return st.scan end
    local items = bagItems()
    if not items then return nil end
    local foods, total, unknown = HPC.EdibleFrom(items, canEat)
    st.scan = { at = t, foods = foods, total = total, unknown = unknown }
    return st.scan
end

-- ------------------------------------------------------------- feed: pure ---

-- What the feeding rule says, from plain facts.
--   f = { enabled, combat, mounted, playerDead, petState, happiness, moving,
--         scan = { foods, total, unknown } | nil }
-- Returns "feed", item | "nofood" | "wait" | nil, why
--   "nofood"  definitely nothing the pet can eat in the bags (a buy trip)
--   "wait"    something blocks it right now (moving) -- not a failure
function HPC.FeedRule(f)
    if not f.enabled then return nil, "switched off" end
    if f.combat or f.mounted or f.playerDead then return nil, "not now" end
    if f.petState ~= "alive" then return nil, "no live pet" end
    if f.happiness == nil then return nil, "happiness unreadable" end
    if f.happiness >= HPC.HAPPY then return nil, "happy" end
    local s = f.scan
    if not s then return nil, "bags unreadable" end
    if #s.foods == 0 then
        if s.unknown then return nil, "diet unreadable" end
        return "nofood", "no food the pet can eat"
    end
    if f.moving == true then return "wait", "moving" end
    return "feed", s.foods[1]
end

-- ----------------------------------------------------------- feed: action ---

local function useBagItem(bag, slot, method)
    local CC = C_Container
    if method == "pickup" then
        local f = (type(CC) == "table" and CC.PickupContainerItem) or (AA.Host and AA.Host.PickupContainerItem)
        return prot(f, bag, slot)
    end
    local f = (type(CC) == "table" and CC.UseContainerItem) or (AA.Host and AA.Host.UseContainerItem)
    return prot(f, bag, slot)
end

local function isTargeting()
    local ok, v = rd(function() return SpellIsTargeting() end)
    return ok and tri(v) == true
end

local function stopTargeting()
    if AA.Host and type(AA.Host.SpellStopTargeting) == "function" then prot(AA.Host.SpellStopTargeting) end
end

local function feedFinish(st, why, success)
    local fs = st.feed
    fs.stage = nil
    if success then
        fs.feeds = fs.feeds + 1
        fs.nextAt = now() + 1
    else
        fs.tries = fs.tries + 1
        fs.nextAt = now() + 3
        log("Debug", "feeding did not take (%s), try %d of %d.", tostring(why), fs.tries, HPC.MAX_TRIES)
    end
end

-- The feeding episode. Returns true while it owns the tick.
function HPC:_feed(opt)
    local st = self.state
    local fs = st.feed
    local t = now()

    -- A flow in flight.
    if fs.stage == "targeting" then
        if inCombat() then stopTargeting(); fs.stage = nil; return false end
        if isTargeting() then
            local it = fs.item
            local ok = it and useBagItem(it.bag, it.slot, fs.method)
            fs.stage, fs.at, fs.sawChannel = "channel", t, false
            if not ok then feedFinish(st, "item use refused", false) end
            return true
        end
        if (t - fs.at) > HPC.TARGET_WAIT_S then
            stopTargeting()
            feedFinish(st, "the Feed Pet cursor never came up", false)
            fs.method = (fs.method == "use") and "pickup" or "use"
            return false
        end
        return true
    end
    if fs.stage == "channel" then
        if inCombat() then fs.stage = nil; return false end
        local ch = channelName()
        if ch then fs.sawChannel = true; return true end
        if not fs.sawChannel and (t - fs.at) < HPC.CHANNEL_WAIT_S then return true end
        if isTargeting() then stopTargeting() end
        if fs.sawChannel then
            feedFinish(st, "fed", true)
            log("Info", "fed the pet (%s), happiness now %s.", tostring(fs.item and fs.item.itemId),
                tostring(HPC.Happiness()))
        else
            feedFinish(st, "no feeding channel appeared", false)
            fs.method = (fs.method == "use") and "pickup" or "use"
        end
        return false
    end

    -- Idle: should an episode start?
    local petState = HPC.PetState()
    local hap = HPC.Happiness()
    if hap == HPC.HAPPY then fs.tries, fs.feeds, fs.exhausted = 0, 0, nil end
    -- Only with the pet out: CanPetEatItem answers for the pet that is there.
    local s = nil
    if petState == "alive" then
        s = scan(false, (hap and hap < HPC.HAPPY) and HPC.CHECK_S or HPC.IDLE_CHECK_S)
    end
    if s then
        -- A standing food stock: the buy-trip flag follows the bags, not the mood.
        local was = st.needFood
        st.needFood = (#s.foods == 0 or s.total < HPC.FOOD_LOW) and not s.unknown or false
        if st.needFood and not was then
            sayOnce("nofood", "Info", "the bags hold %d item(s) the pet can eat; asking for a food trip.", s.total)
        elseif not st.needFood then
            st.said.nofood = nil
        end
    end

    if t < fs.nextAt or t < fs.restUntil then return false end
    if fs.tries >= HPC.MAX_TRIES or fs.feeds >= HPC.MAX_FEEDS then
        if not fs.exhausted then
            fs.exhausted = true
            log("Warn", "feeding the pet gave up this round (%d tries, %d feeds); resting %d s.",
                fs.tries, fs.feeds, HPC.REST_S)
        end
        fs.restUntil = t + HPC.REST_S
        fs.tries, fs.feeds = 0, 0
        return false
    end
    fs.exhausted = nil

    local act, item = HPC.FeedRule({
        enabled = opt.feed ~= false, combat = inCombat(), mounted = mounted(),
        playerDead = playerDead(), petState = petState, happiness = hap,
        moving = playerMoving(), scan = s,
    })
    if act == "nofood" then
        if not st.needFood then st.needFood = true end
        sayOnce("nofood", "Info", "the pet is unhappy (%s) and nothing in the bags suits it; asking for a food trip.",
            tostring(hap))
        return false
    end
    if act ~= "feed" then return false end
    if playerBusy() then return false end
    if spellKnown(HPC.FEED_SPELL) ~= true then
        sayOnce("nofeedspell", "Info", "Feed Pet (%d) is not known or not readable; not feeding.", HPC.FEED_SPELL)
        return false
    end
    fs.item = item
    fs.method = fs.method or "use"
    if castSpell(HPC.FEED_SPELL) then
        fs.stage, fs.at = "targeting", t
        return true
    end
    feedFinish(st, "Feed Pet cast refused", false)
    return false
end

-- ------------------------------------------------------- food: buy trips ----

-- AA.Buying:Wants asks. A string = a trip for pet food is wanted.
function HPC:FoodWanted()
    local st = self.state
    if not st.needFood then return nil end
    if now() < (st.noStockUntil or 0) then return nil end
    return ("pet food %d of %d"):format(st.scan and st.scan.total or 0, HPC.FOOD_KEEP)
end

-- Pure: the cheapest edible, purchasable stock entry as a purchase pick.
-- stock entries are AA.Buying's: { index, itemId, name, price, stackCount,
-- maxStack, isPurchasable, hasExtendedCost, numAvailable }.
-- Returns pick | nil, unknown (any entry's diet could not be read)
function HPC.PickStocked(stock, eat, playerOk)
    if type(stock) ~= "table" then return nil, false end
    local best, bestBoth, unknown = nil, nil, false
    for i = 1, #stock do
        local e = stock[i]
        local id = type(e) == "table" and num(e.itemId) or nil
        if id and e.isPurchasable ~= false and not e.hasExtendedCost
            and (e.numAvailable == nil or e.numAvailable < 0 or e.numAvailable > 0) then
            local ok = eat(id, e.name)
            if ok == nil then
                unknown = true
            elseif ok == true then
                local p, n = tonumber(e.price), tonumber(e.stackCount)
                if p and p > 0 then
                    if not n or n <= 0 then n = 1 end
                    local unit = p / n
                    local cand = { index = e.index, unit = unit, name = e.name, itemId = id,
                                   maxStack = e.maxStack }
                    if not best or unit < best.unit then best = cand end
                    -- Food the player can ALSO use beats pet-only food (a pet
                    -- item above the player's level is not wanted when one exists).
                    if playerOk and playerOk(id) == true
                        and (not bestBoth or unit < bestBoth.unit) then
                        bestBoth = cand
                    end
                end
            end
        end
    end
    return bestBoth or best, unknown
end

-- AA.Buying, hunters only, at an open merchant: the player's food purchase
-- PREFERS the cheapest item BOTH the player (level, catalogue) and the pet eat.
-- `base` is Buying's own pick; it stands when no item does both, when there is
-- no pet out, or for any other class. `rank` (optional, 2026-11-09) is Buying's
-- best-within-budget picker: given the stock entries both eat it answers the
-- pick among them; without it (or when it answers nil) the cheapest of them.
function HPC:PreferFood(stock, base, rank)
    self.state.bothPick = nil
    if type(stock) ~= "table" or not isHunter() then return base end
    if HPC.PetState() ~= "alive" then return base end
    local best, both = nil, {}
    for i = 1, #stock do
        local e = stock[i]
        local id = type(e) == "table" and num(e.itemId) or nil
        if id and e.isPurchasable ~= false and not e.hasExtendedCost
            and (e.numAvailable == nil or e.numAvailable < 0 or e.numAvailable > 0)
            and HPC.PlayerCanUse(id) == true and canEat(id, e.name) == true then
            local p, n = tonumber(e.price), tonumber(e.stackCount)
            if p and p > 0 then
                both[#both + 1] = e
                if not n or n <= 0 then n = 1 end
                local unit = p / n
                if not best or unit < best.unit then
                    best = { index = e.index, unit = unit, name = e.name, itemId = id,
                             maxStack = e.maxStack }
                end
            end
        end
    end
    if not best then return base end
    if type(rank) == "function" then
        local okR, r = pcall(rank, both)
        if okR and type(r) == "table" and r.itemId then best = r end
    end
    self.state.bothPick = best.itemId
    return best
end

-- AA.Buying at an open merchant. Returns pick, short (how many to buy), or nil.
function HPC:BuyPick(stock, credit)
    local st = self.state
    if not st.needFood then return nil end
    local pick, unknown = HPC.PickStocked(stock, canEat, HPC.PlayerCanUse)
    if not pick then
        -- Nothing here suits the pet. Only a definite "none" stops the trips.
        if not unknown and type(stock) == "table" and #stock > 0 then
            st.noStockUntil = now() + HPC.NO_STOCK_S
            log("Info", "this merchant sells nothing the pet can eat; no food trip for %d s.", HPC.NO_STOCK_S)
        end
        return nil
    end
    -- Food bought this visit that BOTH eat (PreferFood) is not in the bags yet.
    local have = (st.scan and st.scan.total or 0) + (st.bothPick and tonumber(credit) or 0)
    local short = HPC.FOOD_KEEP - have
    if short <= 0 then return nil end
    return pick, short
end

-- ----------------------------------------------------------- life (pure) ----

-- Revive before call: a dead pet is "out", so Call Pet would only dismiss the
-- corpse. Never while mounted, dead ourselves, or when the switch is off.
--   f = { keep, revive, summon, petState, mounted, playerDead, combat }
function HPC.Resurrect(f)
    if f.keep == false or f.mounted or f.playerDead then return nil end
    if f.combat and not f.combatOk then return nil end   -- caller vouches that a long cast is safe
    if f.petState == "dead" and f.revive ~= false then return "revive" end
    if f.petState == "none" and f.summon ~= false then return "call" end
    return nil
end

-- Mend Pet: only a definite pet health below the threshold.
--   f = { keep, mend, petState, hp, hpMax, threshold, haveMana }
function HPC.NeedsMend(f)
    if f.keep == false or f.mend == false then return false end
    if f.petState ~= "alive" then return false end
    if type(f.hp) ~= "number" or type(f.hpMax) ~= "number" or f.hpMax <= 0 then return false end
    if f.haveMana == false then return false end
    return f.hp <= f.threshold
end

-- ------------------------------------------------- stance / auto-cast / attack

local function baseNameOf(name)
    local n = lower(name)
    if not n then return nil end
    return (n:gsub("%s*%(.-%)", ""):gsub("%s+[Rr]ank%s+%d+", ""):gsub("%s+$", ""))
end

-- Pure: the stance the pet is in from the action bar rows, or nil (unreadable).
--   info(i) -> name token, isActive   for i = 1..12
function HPC.ReadStance(info)
    local found
    for i = 1, 12 do
        local ok, name, _, _, active = pcall(info, i)
        if ok and type(name) == "string" and HPC.STANCE_TOKENS[name] then
            if active == true then
                if found and found ~= HPC.STANCE_TOKENS[name] then return nil end
                found = HPC.STANCE_TOKENS[name]
            end
        end
    end
    return found
end

-- Pure: should the stance be (re)asserted? want = "assist"|"defensive"|"passive"|"aggressive"|"leave"
-- current = what the bar reads or nil; setBefore = we already set it for this pet.
function HPC.StanceRule(want, current, setBefore, sinceLast)
    if not HPC.STANCES[want] then return false end            -- "leave" or garbage
    if sinceLast ~= nil and sinceLast < HPC.STANCE_EVERY_S then return false end
    if current ~= nil then return current ~= want end         -- read: set only when it differs
    return not setBefore                                      -- unreadable: once per pet, never a loop
end

local function readStance()
    return HPC.ReadStance(function(i) return GetPetActionInfo(i) end)
end

local function stanceFn(want)
    local names = HPC.STANCES[want]
    if not names then return nil end
    local f = AA.Host and AA.Host[names[1]]
    if type(f) == "function" then return f end
    if names[2] then
        local PI = C_PetInfo
        if type(PI) == "table" and type(PI[names[2]]) == "function" then return PI[names[2]] end
    end
    return nil
end

local function setStance(opt)
    local want = lower(opt.stance) or HPC.STANCE_DEFAULT
    if not HPC.STANCES[want] then return end                  -- "leave"
    local key = petKey()
    if not key then return end
    local st = HPC.state
    local cur
    if type(GetPetActionInfo) == "function" then cur = readStance() end
    local t = now()
    if st.stanceKey ~= key then st.stanceKey, st.stanceAt = key, -100 end
    if not HPC.StanceRule(want, cur, st.stance[key] == want, t - st.stanceAt) then return end
    local f = stanceFn(want)
    if not f then
        sayOnce("nostance" .. want, "Warn", "no function to set the pet stance %s on this client.", want)
        return
    end
    st.stanceAt = t
    if prot(f) then
        st.stance[key] = want
        log("Debug", "pet stance set to %s (was %s).", want, tostring(cur))
    end
end

-- The pet's spell book: { { index, name, spellId } } or nil. MEASURED present:
-- C_SpellBook.HasPetSpells() (9 on the L6 Boar), PetHasSpellbook(). The name and
-- info calls (C_SpellBook.GetSpellBookItemName / GetSpellBookItemInfo with the
-- Pet bank) are the retail shape and NOT YET MEASURED: unreadable = nil.
local function petBank()
    local E = Enum
    local bank = E and E.SpellBookSpellBank and E.SpellBookSpellBank.Pet
    return tonumber(bank) or 1
end
local function petBook()
    local SB = C_SpellBook
    if type(SB) ~= "table" or type(SB.HasPetSpells) ~= "function"
        or type(SB.GetSpellBookItemName) ~= "function" then return nil end
    local ok, n = rd(SB.HasPetSpells)
    n = ok and num(n) or nil
    if not n or n <= 0 then return nil end
    local bank = petBank()
    local book = {}
    for i = 1, n do
        local ok2, nm = rd(SB.GetSpellBookItemName, i, bank)
        nm = ok2 and unwrap(nm) or nil
        if type(nm) == "string" then
            local id
            if type(SB.GetSpellBookItemInfo) == "function" then
                local ok3, info = rd(SB.GetSpellBookItemInfo, i, bank)
                if ok3 and type(info) == "table" then id = num(info.spellID or info.actionID) end
            end
            book[#book + 1] = { index = i, name = nm, spellId = id }
        end
    end
    return book
end
HPC.PetBook = petBook

-- Growl (and Charge) auto-cast ON, once per pet: only when the client reads the
-- state definitely OFF. C_Spell.GetSpellAutoCast(spellID) -> allowed, enabled;
-- C_Spell.SetSpellAutoCastEnabled(spellID, true). An unreadable state does nothing.
local AUTOCAST = { growl = true, charge = true }
local function setAutoCast()
    local key = petKey()
    if not key then return end
    local CS = C_Spell
    if type(CS) ~= "table" or type(CS.GetSpellAutoCast) ~= "function"
        or (type(CS.SetSpellAutoCastEnabled) ~= "function" and type(CS.ToggleSpellAutoCast) ~= "function") then
        return
    end
    local book = petBook()
    if not book then return end
    for i = 1, #book do
        local nm = baseNameOf(book[i].name)
        local mark = key .. ":" .. tostring(nm)
        if nm and AUTOCAST[nm] and book[i].spellId and not HPC.state.autocast[mark] then
            local ok, able, on = rd(CS.GetSpellAutoCast, book[i].spellId)
            able, on = triOf(ok, able), triOf(ok, on)
            if able == true and on == false then
                if type(CS.SetSpellAutoCastEnabled) == "function" then
                    prot(CS.SetSpellAutoCastEnabled, book[i].spellId, true)
                else
                    prot(CS.ToggleSpellAutoCast, book[i].spellId)
                end
                log("Info", "turned %s auto-cast on for the pet.", book[i].name)
            end
            if able ~= nil and on ~= nil then HPC.state.autocast[mark] = true end
        end
    end
end

-- ------------------------------------------------------------ beast training

-- Active abilities (they take one of the four slots) vs passives.
HPC.ACTIVE = { growl = true, bite = true, claw = true, charge = true, screech = true,
               dash = true, dive = true, cower = true, prowl = true,
               ["lightning breath"] = true, ["fire breath"] = true, ["scorpid poison"] = true,
               ["furious howl"] = true, thunderstomp = true, ["shell shield"] = true,
               gore = true, ["poison spit"] = true, ["savage rend"] = true }
-- Never wanted: Cower lowers threat, Prowl/Dive/Dash break the leash behaviour.
HPC.AVOID = { cower = true, prowl = true, dive = true, dash = true }
-- Higher = trained earlier. Growl is also free.
HPC.PRIORITY = { growl = 100, ["great stamina"] = 90, ["natural armor"] = 80,
                 bite = 70, claw = 70, charge = 65, gore = 65, screech = 50, ["lightning breath"] = 55,
                 ["fire breath"] = 55, ["scorpid poison"] = 50, ["furious howl"] = 45 }

local function baseName(name)
    local n = lower(name)
    if not n then return nil end
    return (n:gsub("%s*%(.-%)", ""):gsub("%s+[Rr]ank%s+%d+", ""):gsub("%s+$", ""))
end
HPC.BaseName = baseName

-- Pure pick. rows = { { index, name, rank, tp, reqLevel, learned } }; `learned`
-- rows are what the pet already has (shown, never picked). known = set of base
-- names the pet holds (lower case) or nil when unreadable.
-- Returns the best row, or nil, why.
function HPC.PickTraining(rows, tp, petLvl, known, cap)
    cap = cap or HPC.ACTIVE_CAP
    local activeHeld, activeKnown = 0, known ~= nil
    if known then
        for n in pairs(known) do if HPC.ACTIVE[n] then activeHeld = activeHeld + 1 end end
    end
    local best, bestScore
    for i = 1, #rows do
        local r = rows[i]
        local n = baseName(r.name)
        if n and not r.learned and r.available ~= false and not HPC.AVOID[n] then
            local cost = r.tp
            -- Growl is free (training points 0). Any other row with a cost the
            -- client did not give is trained only when the client calls it
            -- available AND the pet has points to spend.
            if cost == nil and n == "growl" then cost = 0 end
            local costOk
            if tp == nil then
                costOk = (cost == 0)
            elseif cost == nil then
                costOk = tp > 0
            else
                costOk = type(cost) == "number" and cost <= tp
            end
            local lvlOk = (type(r.reqLevel) ~= "number" or type(petLvl) ~= "number" or r.reqLevel <= petLvl)
            local slotOk = true
            if HPC.ACTIVE[n] and n ~= "growl" and not (known and known[n]) then
                -- A new active ability needs a free slot and a readable book.
                slotOk = activeKnown and activeHeld < cap
            end
            if costOk and lvlOk and slotOk then
                local score = (HPC.PRIORITY[n] or 10) * 1000 + (tonumber(r.rank) or 0) * 10
                    - (type(cost) == "number" and cost or 0) / 1000
                if cost == 0 and n == "growl" then score = score + 100000 end   -- free Growl first
                if not bestScore or score > bestScore then best, bestScore = r, score end
            end
        end
    end
    if not best then return nil, "nothing trainable and affordable" end
    return best
end

-- The Beast Training window IS THE NORMAL TRAINER WINDOW (MEASURED 2026-11-08:
-- CastSpellByID(5149) shows ClassTrainerFrame; GetNumTrainerServices() = 2;
-- GetTrainerServiceInfo(i) -> name, category ("available" / "unavailable" /
-- "used"), icon: 1 Growl available, 2 Growl unavailable (next rank, pet level
-- too low)). The same calls AA.Trainer uses. No craft API exists on this build.
-- Rows carry no training-point cost we can trust (GetTrainerServiceCost, when
-- present, is the trainer's money cost): cost stays nil.
function HPC.TrainerApi()
    local n, info, buy = GetNumTrainerServices, GetTrainerServiceInfo, AA.Host and AA.Host.BuyTrainerService
    if type(n) ~= "function" or type(info) ~= "function" or type(buy) ~= "function" then return nil end
    return {
        count = function()
            local fr = ClassTrainerFrame
            if type(fr) == "table" and type(fr.IsShown) == "function" then
                local okS, shown = rd(fr.IsShown, fr)
                if okS and tri(shown) == false then return nil end   -- window not up
            end
            local ok, v = rd(n)
            return ok and num(v) or nil
        end,
        row = function(i)
            local ok, name, cat = rd(info, i)
            if not ok then return nil end
            name, cat = unwrap(name), lower(unwrap(cat))
            if type(name) ~= "string" then return nil end
            return { index = i, name = name, category = cat,
                     header = (cat == "header"), learned = (cat == "used"),
                     available = (cat == "available") }
        end,
        train = function(i) return prot(buy, i) end,
        close = function()
            if AA.Host and type(AA.Host.CloseTrainer) == "function" then prot(AA.Host.CloseTrainer) end
            local fr = ClassTrainerFrame
            if type(fr) == "table" and type(fr.Hide) == "function" then prot(fr.Hide, fr) end
        end,
    }
end

-- What a Beast Training look was about. With the points UNREADABLE the signature
-- is coarse (pet, hunter level, trainer visits): one blind look per hunter level.
local function trainSig(st)
    local tp = HPC.TrainingPoints()
    if tp == nil then
        return table.concat({ tostring(petKey()), "?", tostring(playerLevel()),
            tostring(st.train.visits or 0) }, ":")
    end
    return table.concat({ tostring(petKey()), tostring(petLevel()), tostring(tp),
        tostring(playerLevel()), tostring(st.train.visits or 0) }, ":")
end

local function readRows(api)
    local n = api.count()
    if not n or n <= 0 then return nil end
    local rows, known = {}, {}
    for i = 1, n do
        local r = api.row(i)
        if r and not r.header then
            rows[#rows + 1] = r
            if r.learned then known[baseName(r.name)] = true end
        end
    end
    return rows, known
end

local function trainFinish(why, noPick)
    local tr = HPC.state.train
    local api = tr.api or HPC.TrainerApi()
    if api then api.close() end
    tr.stage, tr.api = nil, nil
    tr.done = trainSig(HPC.state)
    tr.nothing = noPick and true or false
    log("Info", "Beast Training finished: %s (trained %d).", tostring(why), tr.count or 0)
end

-- The training episode. Returns true while it owns the tick.
function HPC:_train(opt)
    local st = self.state
    local tr = st.train
    local t = now()

    if tr.stage then
        if inCombat() then trainFinish("combat started"); return false end
        local api = tr.api or HPC.TrainerApi()
        if not api then
            trainFinish("the Beast Training window API is not available on this client")
            sayOnce("notrainapi", "Warn", "no GetNumTrainerServices/GetTrainerServiceInfo/BuyTrainerService: cannot drive Beast Training.")
            return false
        end
        tr.api = api
        if tr.stage == "open" then
            local rows, known = readRows(api)
            if not rows then
                if (t - tr.at) > HPC.TRAIN_OPEN_S then trainFinish("the window never listed skills") return false end
                return true
            end
            tr.stage = "pick"
            tr.rows, tr.known = rows, known
        end
        if tr.stage == "wait" then
            if (t - tr.at) < HPC.TRAIN_WAIT_S then return true end
            tr.stage = "pick"
            local rows, known = readRows(api)
            tr.rows, tr.known = rows or tr.rows, known or tr.known
        end
        if tr.stage == "pick" then
            if (tr.count or 0) >= HPC.MAX_TRAIN then trainFinish("trained the most allowed in one visit") return false end
            local tp = HPC.TrainingPoints()
            -- The active-ability count needs the WHOLE pet book. Without it the
            -- known set is nil and no new active ability (but Growl) is taught.
            local book = petBook()
            local known = nil
            if book then
                known = {}
                for k in pairs(tr.known or {}) do known[k] = true end
                for i = 1, #book do known[baseName(book[i].name)] = true end
            end
            local row, why = HPC.PickTraining(tr.rows or {}, tp, petLevel(), known)
            if not row then trainFinish(why, true) return false end
            if api.train(row.index) then
                tr.count = (tr.count or 0) + 1
                tr.stage, tr.at = "wait", t
                log("Info", "training the pet: %s (%s, cost %s, points %s).", row.name,
                    tostring(row.category), tostring(row.tp), tostring(tp))
                -- The row is spent whatever the window says next.
                row.learned = true
                return true
            end
            trainFinish("the train call was refused")
            return false
        end
        return true
    end

    -- Idle: should a window be opened?
    if not (opt.train ~= false) then return false end
    if inCombat() or mounted() or playerDead() then return false end
    if HPC.PetState() ~= "alive" then return false end
    if playerMoving() ~= false or playerBusy() then return false end
    if spellKnown(HPC.TRAIN_SPELL) ~= true then return false end
    if t < (tr.nextAt or 0) then return false end
    local tp = HPC.TrainingPoints()
    -- tp <= 0 still opens the window: free Growl needs no points (the signature
    -- holds the points, so a spent pet is looked at once, not every tick).
    local sig = trainSig(st)
    if tr.done == sig then return false end                    -- already looked at this state
    tr.tries = (tr.sigTries and tr.sigTries[sig]) or 0
    if tr.tries >= HPC.TRAIN_TRIES then tr.done = sig return false end
    tr.sigTries = { [sig] = tr.tries + 1 }
    tr.nextAt = t + 10
    if castSpell(HPC.TRAIN_SPELL) then
        tr.stage, tr.at, tr.count = "open", t, 0
        return true
    end
    return false
end

-- ----------------------------------------------------- the class-trainer hook

-- AA.ClassTrainerStop: the hunter knows nothing more to teach the pet (the last
-- Beast Training window found no affordable pick) while the pet still has
-- training points -- the class trainer sells the rest. One trip per hunter level.
function HPC:TrainerTripWanted()
    local st = self.state
    if not st.train.nothing then return false end
    local tp = HPC.TrainingPoints()
    if not tp or tp < HPC.TRIP_MIN_TP then return false end
    local lvl = playerLevel()
    if not lvl or st.tripLevel == lvl then return false end
    return true
end

function HPC:NoteTrainerVisit()
    local st = self.state
    st.tripLevel = playerLevel()
    st.train.visits = (st.train.visits or 0) + 1      -- new skills: the window may differ
    st.train.nothing, st.train.done = false, nil
end

-- ------------------------------------------------------------------ ticks ---

-- Out of combat, once per rotation tick. opt = { feed, train, stance }.
-- Returns true when the tick is owned.
function HPC:CareTick(opt)
    opt = opt or {}
    local ok, owned = pcall(function()
        if inCombat() or playerDead() then
            -- A flow in flight does not survive a fight: drop the cursor, close
            -- the window, and say nothing of it (the next calm tick starts over).
            if self.state.feed.stage then
                stopTargeting()
                self.state.feed.stage = nil
            end
            if self.state.train.stage then trainFinish("combat started") end
            return false
        end
        if self.state.feed.stage then return self:_feed(opt) end
        if self.state.train.stage then return self:_train(opt) end
        if HPC.PetState() == "alive" and not mounted() then
            setStance(opt)
            setAutoCast()
        end
        if opt.feed ~= false and self:_feed(opt) then return true end
        if opt.train ~= false and self:_train(opt) then return true end
        return false
    end)
    if not ok then
        sayOnce("careerr", "Warn", "pet care failed: %s", tostring(owned))
        return false
    end
    return owned and true or false
end

-- ---------------------------------------------------------- call / revive ----

-- Pure: may a Call Pet / Revive Pet cast be tried now?
function HPC.LifeCastOk(f)
    if f.known == false then return false end            -- unreadable (nil) still tries
    if f.busy or f.moving == true then return false end
    if f.sinceLast ~= nil and f.sinceLast < HPC.LIFE_EVERY_S then return false end
    return true
end

local function lifeCast(id)
    local st = HPC.state
    local t = now()
    if not HPC.LifeCastOk({ known = spellKnown(id), busy = playerBusy(), moving = playerMoving(),
                            sinceLast = t - st.life.at }) then return false end
    st.life.at = t
    local ok = castSpell(id)
    if ok then log("Info", "cast spell %d (%s the pet).", id, id == HPC.CALL_SPELL and "calling" or "reviving") end
    return ok
end

-- Call Pet by SPELL ID: the book names it after the pet ("Call Boar"), so a lookup by the
-- name "Call Pet" can miss. true = the cast went out.
function HPC:CallPet() return lifeCast(HPC.CALL_SPELL) end
function HPC:RevivePet() return lifeCast(HPC.REVIVE_SPELL) end

-- ---------------------------------------------------------------- Growl ------

-- Pure: the pet-bar slot holding a spell called `name` (lower case), or nil.
function HPC.FindPetSlot(info, name)
    for i = 1, 12 do
        local ok, n = pcall(info, i)
        if ok and type(n) == "string" and n:lower() == name then return i end
    end
    return nil
end

-- Pure: is the enemy on US rather than the pet? true / false / nil (cannot tell).
--   f = { threat = number|nil (UnitThreatSituation("player", target): 0-3),
--         ttPlayer = bool|nil ("targettarget" is us), hpDrop = bool|nil }
-- A definite signal wins in this order: threat, targettarget, then "we just lost health while
-- the pet is engaged". Mob targets themselves are unreadable on this client (CBAPI-27).
function HPC.EnemyOnUs(f)
    if type(f.threat) == "number" then return f.threat >= 2 end
    if f.ttPlayer ~= nil then return f.ttPlayer end
    if f.hpDrop == true then return true end
    return nil
end

-- Pure: Growl now?  f = { enabled, petState, slot, onUs, sinceLast, cdLeft, combat }
function HPC.GrowlRule(f)
    if f.enabled == false or not f.combat then return false end
    if f.petState ~= "alive" or not f.slot then return false end
    if f.onUs ~= true then return false end                  -- nil is a question, not a yes
    if f.sinceLast ~= nil and f.sinceLast < HPC.GROWL_EVERY_S then return false end
    if type(f.cdLeft) == "number" and f.cdLeft > 0.2 then return false end
    return true
end

local function playerHpPct()
    local ok, h, m = rd(function() return UnitHealth("player"), UnitHealthMax("player") end)
    h, m = ok and num(h) or nil, ok and num(m) or nil
    if h and m and m > 0 then return h / m * 100 end
    return nil
end

-- Did we lose health since the last tick (inside HP_DROP_S)? true / false / nil.
local function noteHpDrop()
    local st, t, hp = HPC.state, now(), playerHpPct()
    if hp == nil then st.hpSeen = nil; return nil end
    local prev = st.hpSeen
    st.hpSeen = { hp = hp, at = t }
    if not prev or (t - prev.at) > HPC.HP_DROP_S then return nil end
    return (prev.hp - hp) >= HPC.HP_DROP
end

local function growl(o)
    local st = HPC.state
    local t = now()
    local drop = noteHpDrop()
    if o.growl == false or type(GetPetActionInfo) ~= "function" or type(AA.Host and AA.Host.CastPetAction) ~= "function" then return end
    local f = { enabled = true, combat = true, petState = HPC.PetState(), sinceLast = t - st.growlAt }
    if f.petState ~= "alive" then return end
    f.slot = HPC.FindPetSlot(function(i) return GetPetActionInfo(i) end, "growl")
    if not f.slot then return end
    local ok1, th = rd(function() return UnitThreatSituation("player", "target") end)
    f.threat = ok1 and num(th) or nil
    local okE, exv = rd(function() return UnitExists("targettarget") end)
    if okE and tri(exv) == true then
        local ok2, tt = rd(function() return UnitIsUnit("targettarget", "player") end)
        if ok2 then f.ttPlayer = tri(tt) end
    end
    f.hpDrop = drop
    f.onUs = HPC.EnemyOnUs(f)
    if type(GetPetActionCooldown) == "function" then
        local okc, start, dur = rd(function() return GetPetActionCooldown(f.slot) end)
        start, dur = okc and num(start) or nil, okc and num(dur) or nil
        if start and dur and dur > 0 then f.cdLeft = start + dur - t end
    end
    if HPC.GrowlRule(f) then
        st.growlAt = t
        if prot(AA.Host and AA.Host.CastPetAction, f.slot) then log("Debug", "Growl (pet bar slot %d): the enemy is on us.", f.slot) end
    end
end

-- ------------------------------------------------------------- PetAttack -----

-- Pure: send the pet at the target? mode "send" (default) | "stance" (leave it to the stance).
--   f = { mode, attack(switch), petState, tg, pg, sinceLast }
function HPC.AttackRule(f)
    if f.attack == false or f.mode == "stance" then return false end
    if f.petState ~= "alive" then return false end
    if type(f.tg) ~= "string" then return false end
    if type(f.pg) == "string" and f.pg == f.tg then return false end
    if f.sinceLast ~= nil and f.sinceLast < HPC.ATTACK_EVERY_S then return false end
    return true
end

-- In combat: send the pet at the target we shoot; Growl when the enemy turns on us.
--   o = { attack = true|false, mode = "send"|"stance", growl = true|false, targetOk = bool }
function HPC:CombatTick(o)
    o = o or {}
    local ok = pcall(function()
        if HPC.PetState() ~= "alive" then return end
        pcall(growl, o)
        if not o.targetOk then return end
        local ok1, tg = rd(function() return UnitGUID("target") end)
        tg = ok1 and unwrap(tg) or nil
        if type(tg) ~= "string" or isSecret(tg) then tg = nil end
        local ok2, pg = rd(function() return UnitGUID("pettarget") end)
        pg = ok2 and unwrap(pg) or nil
        if isSecret(pg) then pg = nil end
        local t = now()
        if not HPC.AttackRule({ attack = o.attack, mode = o.mode, petState = "alive", tg = tg, pg = pg,
                                sinceLast = t - (HPC.state.attack[tg or ""] or -100) }) then return end
        HPC.state.attack[tg] = t
        if AA.Host and type(AA.Host.PetAttack) == "function" then prot(AA.Host.PetAttack) end
    end)
    return ok
end

function HPC:Reset()
    local s = self.state
    s.feed = { stage = nil, tries = 0, feeds = 0, nextAt = 0, restUntil = 0 }
    s.train = { stage = nil }
    s.eat, s.eatPet, s.scan, s.needFood = {}, nil, nil, false
    s.noStockUntil, s.stance, s.autocast, s.attack, s.said = 0, {}, {}, {}, {}
    s.life, s.stanceAt, s.growlAt, s.hpSeen = { at = -100 }, -100, -100, nil
    s.tripLevel = nil
end

function HPC:Init()
    return self
end

return HPC
