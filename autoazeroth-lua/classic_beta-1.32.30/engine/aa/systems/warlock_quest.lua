-- aa/systems/warlock_quest.lua
-- AA.WarlockQuest: the Warlock's guide needs -- Soul Shards before a step that
-- wants them (RXP-42), grimoires on a demon-trainer vendor step (RXP-43), and
-- the demon summons the guide waits on (RXP-44). RXP fix backlog Wave 4 P4-F.
--
-- === THE INTERFACE (called by AA.QuestArms:Prepare -- see quest_arms.lua) ===
--
--   WarlockQuest:Observe(act, idx, ctx) -> nothing
--       Called on EVERY route action, before the engine's arms. Owns no tick
--       and never moves the character. It may annotate the action in place
--       (act.buy on a grimoire vendor step; act.reagent on a demon summon),
--       and it does three small, non-moving jobs out of combat: places the
--       grimoire order once a merchant window is open, uses a grimoire the
--       pet can learn, and (only when the P4-A cast arm is not built) casts a
--       demon summon the guide waits on.
--   WarlockQuest:WantsShards() -> true | false | nil
--       true while a guide step near RXP's cursor collects Soul Shards (6265)
--       toward a count, the bags definitely hold fewer, and a bag slot is
--       free. nil when it cannot tell (a question -- the rotation does as
--       before). The classic Warlock rotation reads it to finish low-HP
--       targets with Drain Soul (aa-classic/actor.lua, questWantsShards).
--
-- A NIL IS A QUESTION: an unreadable count, bag, pet or spell is never a
-- definite no. It never makes the bot spend gold or a shard; it makes it wait.
--
-- DATA RULE: nothing here comes from a TrinityCore dump or the retail data
-- files. Item ids are read off the merchant window; grimoires are recognised
-- by their client name ("Grimoire of <Pet Spell>"). The pet-spell -> demon
-- table below is a hand list of the Classic pet abilities; an unlisted name is
-- NOT bought (a question, not a purchase). Verify it live (report, live list).
local Host, AA = ...

local WarlockQuest = { name = "WarlockQuest" }

local SHARD = 6265
WarlockQuest.SHARD = SHARD

-- Summon spell -> demon (key = lowercase pet family word used by guide text).
WarlockQuest.SUMMONS = {
    [688] = { pet = "imp",        shard = false },
    [697] = { pet = "voidwalker", shard = true },
    [712] = { pet = "succubus",   shard = true },
    [691] = { pet = "felhunter",  shard = true },
}

-- Pet ability (as named after "Grimoire of ") -> the demon that learns it.
WarlockQuest.GRIMOIRE_DEMON = {
    ["blood pact"] = "imp", ["fire shield"] = "imp", ["phase shift"] = "imp",
    ["firebolt"] = "imp",
    ["torment"] = "voidwalker", ["sacrifice"] = "voidwalker",
    ["suffering"] = "voidwalker", ["consume shadows"] = "voidwalker",
    ["lash of pain"] = "succubus", ["soothing kiss"] = "succubus",
    ["seduction"] = "succubus", ["lesser invisibility"] = "succubus",
    ["devour magic"] = "felhunter", ["tainted blood"] = "felhunter",
    ["spell lock"] = "felhunter", ["paranoia"] = "felhunter",
}

WarlockQuest.LOOK_BACK   = 8    -- steps before RXP's cursor (sticky steps sit there)
WarlockQuest.LOOK_AHEAD  = 8    -- steps after it
WarlockQuest.USE_GAP     = 6    -- s between grimoire uses
WarlockQuest.USE_MAX     = 3    -- tries per grimoire item per run
WarlockQuest.CAST_GAP    = 6    -- s between fallback summon casts
WarlockQuest.CAST_MAX    = 3    -- fallback summon casts per step
WarlockQuest.ORDER_SECS  = 90   -- how long a grimoire order stands
WarlockQuest.WANTS_SECS  = 2    -- WantsShards answer cache (the rotation asks every tick)
WarlockQuest.SCAN_GAP    = 5    -- s between bag scans for a grimoire

-- === SAFE READS ===========================================================
local function unwrap(v)
    if AA and AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
    end
    return v
end

local function unwrapNum(v)
    if AA and AA.UnwrapNum then
        local ok, r = pcall(AA.UnwrapNum, v)
        if ok then return r end
    end
    return type(v) == "number" and v or nil
end

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return t
end

-- Items held (bags only); nil when unreadable.
local function itemCount(id)
    local n
    pcall(function()
        local C = C_Item
        local f = (C and C.GetItemCount) or GetItemCount
        if f then n = unwrapNum(f(id, false)) end
    end)
    return n
end

-- Free bag slots, summed over the backpack and four bags; nil when not one
-- bag could be read (an unreadable bag is not "full").
local function freeSlots()
    local total, read = 0, false
    pcall(function()
        local C = C_Container
        local f = (C and C.GetContainerNumFreeSlots) or GetContainerNumFreeSlots
        if not f then return end
        for bag = 0, 4 do
            local ok, n = pcall(f, bag)
            n = ok and unwrapNum(n) or nil
            if type(n) == "number" then total = total + n; read = true end
        end
    end)
    if not read then return nil end
    return total
end

local function inCombat()
    local v
    pcall(function() v = unwrap(UnitAffectingCombat("player")) end)
    if v == true then return true end
    if v == false then return false end
    return nil
end

-- true / false / nil
local function hasPet()
    local v
    pcall(function() v = unwrap(UnitExists("pet")) end)
    if v == true then return true end
    if v == false then return false end
    return nil
end

local function playerLevel()
    local v
    pcall(function() v = unwrapNum(UnitLevel("player")) end)
    return v
end

local function knows(id)
    local r
    pcall(function()
        local a = IsPlayerSpell and unwrap(IsPlayerSpell(id))
        local b = IsSpellKnown and unwrap(IsSpellKnown(id))
        if a == true or b == true then r = true
        elseif a == false or b == false then r = false end
    end)
    return r
end

local function itemName(id)
    local n
    pcall(function()
        local f = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if f then n = unwrap((f(id))) end
    end)
    if type(n) == "string" and n ~= "" then return n end
    return nil
end

local function itemMinLevel(id)
    local lv
    pcall(function()
        local f = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if f then lv = unwrapNum((select(5, f(id)))) end
    end)
    return lv
end

-- "Rank 2" -> 2; nil when the text carries no readable rank.
local function rankOf(s)
    if type(s) ~= "string" then return nil end
    local okM, r = pcall(string.match, s, "[Rr]ank%s*(%d+)")
    return okM and tonumber(r) or nil
end
WarlockQuest.RankOf = rankOf

-- The pet's spellbook as a lowercase set: name -> highest rank read (a
-- number), or true when the name read but no rank did. nil when it cannot
-- be read -- which is not the same as an empty book. Classic lists every
-- rank as its own entry, so the highest wins.
local function petBookNames()
    local set, any = {}, false
    pcall(function()
        local SB = C_SpellBook
        local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Pet
        if not (SB and SB.GetSpellBookItemName and bank ~= nil) then return end
        for i = 1, 80 do
            local ok, name, sub = pcall(SB.GetSpellBookItemName, i, bank)
            name = ok and unwrap(name) or nil
            if type(name) ~= "string" or name == "" then break end
            local k = name:lower()
            local r = rankOf(unwrap(sub))
            local was = set[k]
            if r then
                if type(was) ~= "number" or r > was then set[k] = r end
            elseif was == nil then
                set[k] = true
            end
            any = true
        end
    end)
    if not any then return nil end
    return set
end

-- Does a read book hold this pet spell at this rank? true / false / nil.
-- A name that read with no rank is a yes for Rank 1 and a question above.
local function bookHas(book, sp, rank)
    if type(book) ~= "table" then return nil end
    local v = book[sp]
    if v == nil then return false end
    rank = rank or 1
    if type(v) == "number" then return v >= rank end
    if rank <= 1 then return true end
    return nil
end
WarlockQuest.BookHas = bookHas

-- The demon that is out, as the lowercase family word ("voidwalker"); nil
-- when no pet or the family cannot be read.
local function petFamily()
    local f
    pcall(function() f = unwrap(UnitCreatureFamily("pet")) end)
    if type(f) ~= "string" or f == "" then return nil end
    return f:lower()
end
WarlockQuest.PetFamily = petFamily

local function rxp() return AA and ((AA.Guide and AA.Guide()) or AA.RXP) end

-- Is the player a Warlock? true / false / nil. Observe runs on every class's
-- route, so everything below is behind this.
function WarlockQuest:IsWarlock()
    local cls
    pcall(function() cls = unwrap(select(2, UnitClass("player"))) end)
    if type(cls) ~= "string" then return nil end
    return cls == "WARLOCK"
end

-- === RXP-42: SOUL SHARDS =================================================

-- The step window around RXP's cursor: raw step tables are not needed, only
-- the adapter's normalised step. Returns the largest shard count any live
-- step near the cursor asks for (collect 6265 / "at least N Soul Shards"),
-- 0 when none does, nil when the guide cannot be read.
function WarlockQuest:_shardTarget(centre)
    local R = rxp()
    if type(R) ~= "table" or type(R.Step) ~= "function" then return nil end
    local want, read = 0, false
    local lo = math.max(1, centre - self.LOOK_BACK)
    for i = lo, centre + self.LOOK_AHEAD do
        local okS, step = pcall(R.Step, R, i)
        if okS and type(step) == "table" then
            read = true
            if type(step.directives) == "table" then
                for _, d in ipairs(step.directives) do
                    if d.kind == "collect" and d.itemId == SHARD and not d.questId then
                        local q = tonumber(d.qty) or 1
                        if q > want then want = q end
                    end
                end
            end
            local t = step.text
            if type(t) == "string" and t:find("Soul Shard", 1, true) then
                local n = t:match("[Aa]t least (%d+)[^%a]*[^%.]-Soul Shard")
                    or t:match("[Aa]t least (%d+)%s+Soul Shard")
                n = tonumber(n)
                if n and n > want then want = n end
            end
        end
    end
    if not read then return nil end
    return want
end

-- Cached: the rotation asks on every combat tick, and one honest answer
-- walks ~17 normalised guide steps plus the bags. 2 s of staleness costs
-- nothing (a shard only drops on a kill).
function WarlockQuest:WantsShards()
    local t = now()
    local c = self._wants
    if c and t >= c.at and (t - c.at) < self.WANTS_SECS then return c.v end
    local v = self:_wantsShards()
    if not c then c = {}; self._wants = c end
    c.at, c.v = t, v
    return v
end

function WarlockQuest:_wantsShards()
    local wl = self:IsWarlock()
    if wl == false then return false end
    if wl == nil then return nil end
    local R = rxp()
    if type(R) ~= "table" then return nil end
    local centre
    pcall(function() centre = R:MainIndex() end)
    centre = tonumber(centre) or self._lastIdx
    if not centre then return nil end
    local want = self:_shardTarget(centre)
    if want == nil then return nil end
    if want <= 0 then return false end
    local have = itemCount(SHARD)
    if have == nil then return nil end
    if have >= want then return false end
    local free = freeSlots()
    if free == nil then return nil end
    return free > 0
end

-- === RXP-43: GRIMOIRES ====================================================

-- "Grimoire of Torment (Rank 2)" -> "torment", 2 (rank 1 when none is named)
local function grimoirePetSpell(name)
    if type(name) ~= "string" then return nil end
    local s = name:match("^[Gg]rimoire of (.-)%s*%(")
        or name:match("^[Gg]rimoire of (.+)$")
    if not s then return nil end
    return s:lower(), rankOf(name:match("%((.-)%)")) or 1
end
WarlockQuest.GrimoirePetSpell = grimoirePetSpell

local DEMON_WORDS = { "imp", "voidwalker", "succubus", "felhunter" }
local SUMMON_OF = { imp = 688, voidwalker = 697, succubus = 712, felhunter = 691 }

-- Which demons does a grimoire step buy for? The ones the text names; for
-- "your pets", every demon whose summon spell definitely reads known.
function WarlockQuest:_demonsFor(text)
    local out, any = {}, false
    local low = type(text) == "string" and text:lower() or ""
    for _, w in ipairs(DEMON_WORDS) do
        if low:find(w, 1, true) then out[w] = true; any = true end
    end
    if any then return out end
    for w, sid in pairs(SUMMON_OF) do
        if knows(sid) == true then out[w] = true; any = true end
    end
    if any then return out end
    return nil
end

function WarlockQuest:IsGrimoireStep(step)
    if type(step) ~= "table" or type(step.text) ~= "string" then return false end
    return step.text:lower():find("grimoire", 1, true) ~= nil
end

-- Pure: which stock entries to buy. stock = Buying:Stock() rows {itemId, name,
-- index, price, isPurchasable, hasExtendedCost}; demons = set; books = demon
-- word -> that demon's READ spell book (see petBookNames; {} = definitely
-- empty); a demon with no entry has an unread book and gets NOTHING (a nil
-- is a question, and gold is not spent on one); level = player level;
-- held(id) -> count|nil; minLevel(id) -> level|nil. Ranks count: a Rank 2
-- grimoire is wanted while the book holds Rank 1. Returns {itemId, name, qty=1}.
function WarlockQuest.PickGrimoires(stock, demons, books, level, held, minLevel)
    local out = {}
    if type(stock) ~= "table" or type(demons) ~= "table" then return out end
    for _, e in ipairs(stock) do
        local sp, rank = grimoirePetSpell(e.name)
        local demon = sp and WarlockQuest.GRIMOIRE_DEMON[sp]
        if demon and demons[demon] and e.itemId
            and e.isPurchasable ~= false and not e.hasExtendedCost then
            local book = type(books) == "table" and books[demon] or nil
            local learned = bookHas(book, sp, rank)
            local have = held and held(e.itemId)
            local lv = minLevel and minLevel(e.itemId)
            local fits = type(lv) == "number" and type(level) == "number" and lv <= level
            if learned == false and have == 0 and fits then
                out[#out + 1] = { itemId = e.itemId, name = e.name, qty = 1 }
            end
        end
    end
    return out
end

-- Called when the vendor action is current. Places the order once per step
-- and visit-window; Buying judges the reserve (buy.reserve) at the purchase.
function WarlockQuest:_orderGrimoires(act, idx)
    local B = AA and AA.Buying
    if not (type(B) == "table" and type(B.Stock) == "function" and type(B.Order) == "function") then return end
    local memo = self._orders
    if not memo then memo = {}; self._orders = memo end
    if memo[idx] and (now() - memo[idx]) < self.ORDER_SECS then return end
    local okS, stock = pcall(B.Stock, B)
    if not (okS and type(stock) == "table" and #stock > 0) then return end   -- window not open
    local R = rxp()
    local step
    if type(R) == "table" and type(R.Step) == "function" then
        local ok, s = pcall(R.Step, R, idx)
        if ok then step = s end
    end
    if not self:IsGrimoireStep(step) then return end
    memo[idx] = now()
    local demons = self:_demonsFor(step.text)
    if not demons then
        AA.Log:Debug("WarlockQuest", "grimoire step %s: which demon is unreadable, buying none.", tostring(idx))
        return
    end
    local picks = WarlockQuest.PickGrimoires(stock, demons, self:_books(), playerLevel(),
        itemCount, itemMinLevel)
    if #picks == 0 then
        AA.Log:Debug("WarlockQuest", "grimoire step %s: nothing on this merchant is wanted "
            .. "(known, held, too high a level, or not a grimoire of those demons).", tostring(idx))
        return
    end
    local list = {}
    if type(act.buy) == "table" then for _, it in ipairs(act.buy) do list[#list + 1] = it end end
    local names = {}
    for _, p in ipairs(picks) do list[#list + 1] = p; names[#names + 1] = tostring(p.name) end
    act.buy = list
    pcall(B.Order, B, list, now() + self.ORDER_SECS)
    AA.Log:Info("WarlockQuest", "Grimoire step %s: ordered %s (within buy.reserve).",
        tostring(idx), table.concat(names, ", "))
end

-- Remember the book of the demon that is out (it is the only one the client
-- can show), and answer every demon's book: the remembered read, {} for a
-- demon whose summon definitely reads unknown (never summoned, so it was
-- never taught), nil otherwise.
function WarlockQuest:_noteBook()
    local fam = petFamily()
    if not (fam and SUMMON_OF[fam]) then return nil, nil end
    local book = petBookNames()
    if book then
        self._bookOf = self._bookOf or {}
        self._bookOf[fam] = book
    end
    return fam, book
end

function WarlockQuest:_books()
    if hasPet() == true then self:_noteBook() end
    local out = {}
    for w, sid in pairs(SUMMON_OF) do
        local b = self._bookOf and self._bookOf[w]
        if b then out[w] = b
        elseif knows(sid) == false then out[w] = {} end
    end
    return out
end

-- Use a grimoire in the bags on the demon that is out -- only a grimoire for
-- THAT demon, read from UnitCreatureFamily (unreadable -> nothing used), and
-- only one its read book does not already hold -- then confirm it learned.
-- Out of combat only, throttled (the bag scan too), bounded per item.
function WarlockQuest:_useGrimoires()
    if inCombat() ~= false or hasPet() ~= true then return end
    local t = now()
    if self._lastUse and (t - self._lastUse) < self.USE_GAP then return end
    if self._scanAt and t >= self._scanAt and (t - self._scanAt) < self.SCAN_GAP then return end
    self._scanAt = t
    local fam, book = self:_noteBook()
    if not fam then return end
    local C = C_Container
    if not (C and C.GetContainerNumSlots and C.GetContainerItemInfo) then return end
    self._uses = self._uses or {}
    local found
    pcall(function()
        for bag = 0, 4 do
            local n = unwrapNum(C.GetContainerNumSlots(bag)) or 0
            for slot = 1, n do
                local info = C.GetContainerItemInfo(bag, slot)
                local nm = type(info) == "table" and unwrap(info.itemName) or nil
                local id = type(info) == "table" and unwrapNum(info.itemID) or nil
                local sp, rank = grimoirePetSpell(nm)
                if sp and id and WarlockQuest.GRIMOIRE_DEMON[sp] == fam
                    and bookHas(book, sp, rank) ~= true then
                    local u = self._uses[id]
                    if not (u and u.tries >= self.USE_MAX) then
                        found = { id = id, name = nm, spell = sp, rank = rank }
                        return
                    end
                end
            end
        end
    end)
    if not found then return end
    local u = self._uses[found.id]
    if not u then u = { tries = 0 }; self._uses[found.id] = u end
    local before = itemCount(found.id)
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.UseItemByName) then return end
    local fired = false
    pcall(function() P.UseItemByName(found.id, ""); fired = true end)
    self._lastUse = t
    u.tries = u.tries + 1
    if not fired then return end
    AA.Log:Debug("WarlockQuest", "used %s on the pet (try %d).", tostring(found.name), u.tries)
    u.confirmAt = t + 3
    u.spell, u.rank, u.name, u.before = found.spell, found.rank, found.name, before
end

-- Confirm a used grimoire: the pet's book now lists the spell.
function WarlockQuest:_confirmGrimoires()
    if not self._uses then return end
    local t = now()
    for id, u in pairs(self._uses) do
        if u.confirmAt and t >= u.confirmAt then
            u.confirmAt = nil
            local book = petBookNames()
            if book and bookHas(book, u.spell, u.rank) == true then
                u.tries = self.USE_MAX
                AA.Log:Info("WarlockQuest", "The pet learned %s (%s).", tostring(u.spell), tostring(u.name))
            elseif book then
                AA.Log:Warn("WarlockQuest", "%s used but the pet's book does not list %s yet.",
                    tostring(u.name), tostring(u.spell))
            else
                local after = itemCount(id)
                if type(after) == "number" and type(u.before) == "number" and after < u.before then
                    u.tries = self.USE_MAX
                    AA.Log:Debug("WarlockQuest", "%s was consumed; the pet book is unreadable, "
                        .. "so the lesson is unconfirmed.", tostring(u.name))
                end
            end
        end
    end
end

-- === RXP-44: DEMON SUMMONS ================================================

local function summonOf(act)
    local ids = type(act.spellIds) == "table" and act.spellIds or { act.spellId }
    for _, id in ipairs(ids) do
        local s = WarlockQuest.SUMMONS[id]
        if s then return id, s end
    end
    return nil
end

local function castIsReal()
    local Q = AA and AA.QuestCast
    return type(Q) == "table" and type(Q.Handle) == "function" and not Q.stub
end

function WarlockQuest:_summon(act, idx)
    local sid, s = summonOf(act)
    if not sid then return end
    -- Annotate the reagent so the cast arm can refuse a summon with no shard.
    if s.shard and act.reagent == nil then act.reagent = SHARD end
    local pet = hasPet()
    local st = self._summons
    if not st then st = {}; self._summons = st end
    local e = st[idx]
    if not e then e = { casts = 0 }; st[idx] = e end
    if e.at and not e.confirmed and pet == true then
        e.confirmed = true
        AA.Log:Info("WarlockQuest", "Summon %d: the demon is out.", sid)
    end
    if castIsReal() then return end              -- P4-A owns the cast
    if pet ~= false or e.confirmed then return end   -- out already, or unreadable
    if inCombat() ~= false or knows(sid) ~= true then return end
    if e.casts >= self.CAST_MAX then return end
    local t = now()
    if e.at and (t - e.at) < self.CAST_GAP then return end
    if s.shard then
        local have = itemCount(SHARD)
        if have ~= nil and have < 1 then
            if not e.warned then
                e.warned = true
                AA.Log:Warn("WarlockQuest", "Summon %d needs a Soul Shard and the bags hold none.", sid)
            end
            return
        end
        if have == nil then return end           -- a question: wait
    end
    local E = AA.Engine
    if not (E and E.CastByID) then return end
    local ok = pcall(E.CastByID, sid)
    e.at, e.casts = t, e.casts + 1
    if ok then AA.Log:Debug("WarlockQuest", "cast demon summon %d (try %d).", sid, e.casts) end
end

-- === THE OBSERVER =========================================================
function WarlockQuest:Observe(act, idx, ctx)
    if type(act) ~= "table" then return end
    if self:IsWarlock() ~= true then return end
    if type(idx) == "number" then self._lastIdx = idx end
    local ok, err = pcall(function()
        if act.action == "vendor" then self:_orderGrimoires(act, idx) end
        if act.action == "cast" then self:_summon(act, idx) end
        self:_confirmGrimoires()
        self:_useGrimoires()
    end)
    if not ok and AA and AA.Log then
        AA.Log:Error("WarlockQuest", "Observer error: %s", tostring(err))
    end
end

AA.WarlockQuest = WarlockQuest
return WarlockQuest
