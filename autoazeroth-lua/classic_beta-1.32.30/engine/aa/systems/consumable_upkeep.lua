-- aa/systems/consumable_upkeep.lua -- AA.ConsumableUpkeep: weapon stones, scrolls,
-- elixirs, flasks and buff potions kept up for the bot (WoW: Forever).
--
-- This part is the PURE half: what to use, given a snapshot of the character.
-- No WoW API call is made by anything below; the runtime (ticker, bag scan,
-- apply) is added to this file separately and feeds these functions.
--
--   * decideBuffs: per category (flask/elixir, scroll, buff potion) the owner ticks
--     WHEN it may be used (out of combat, always in combat, elites, bosses, health
--     in a range, several attackers, a target above our level). Use order is
--     flask -> elixir -> scroll -> buff potion; one use per call.
--   * pickStone: the best catalogued weapon stone/oil that fits the weapon in a slot.
--
-- A NIL IS A QUESTION. An unreadable input never fires a trigger and never counts
-- as "the buff is not up": nothing is spent on a misread. A missing trigger key in
-- a stored table reads as FALSE (the settings dropdown treats a missing key as
-- ticked, so defaults are written out in full), so an unconfigured profile spends
-- nothing.
local Host, AA = ...

local CU = {}
AA.ConsumableUpkeep = CU

-- Trigger keys, in the order the settings dropdown lists them.
CU.TRIGGERS = { "ooc", "combat", "elite", "boss", "health", "adds", "level" }
CU.TRIGGER_LABEL = {
    ooc    = "Keep up out of combat",
    combat = "Always in combat",
    elite  = "Elites",
    boss   = "Bosses",
    health = "Health in range",
    adds   = "Several attackers",
    level  = "Target above my level",
}

-- Use order: flask, elixir (one category, flasks sorted first), scroll, buff potion.
CU.CATEGORIES = {
    { key = "elixir",      kinds = { flask = true, elixir = true } },
    { key = "scroll",      kinds = { scroll = true } },
    { key = "buff_potion", kinds = { buff_potion = true } },
}

local function triggerSet(...)
    local t = {}
    for _, k in ipairs(CU.TRIGGERS) do t[k] = false end
    for _, k in ipairs({ ... }) do t[k] = true end
    return t
end
CU.DEFAULT_TRIGGERS = {
    scroll      = triggerSet("elite", "boss"),
    elixir      = triggerSet("ooc"),
    buff_potion = triggerSet("boss", "health"),
}

local function readCfg(k, d)
    local v
    pcall(function() v = AA.Config:Get("consumables." .. k, d) end)
    if v == nil then return d end
    return v
end

-- Config keys all live under consumables.*; fields here carry the same names.
function CU._cfg()
    local c = {
        enabled     = readCfg("enabled", false) and true or false,
        weapon      = readCfg("weapon", true) and true or false,
        scroll      = readCfg("scroll", false) == true,   -- == true: an old dev config may hold a table here
        elixir      = readCfg("elixir", false) == true,
        buff_potion = readCfg("buff_potion", false) == true,
        craft_stones = readCfg("craft_stones", true) and true or false,
        adds_n      = tonumber(readCfg("adds_n", 3)) or 3,
        level_n     = tonumber(readCfg("level_n", 2)) or 2,
        keep_last   = tonumber(readCfg("keep_last", 0)) or 0,
        health_lo   = tonumber(readCfg("health_lo", 20)) or 20,
        health_hi   = tonumber(readCfg("health_hi", 60)) or 60,
        triggers    = {},
    }
    for _, cat in ipairs(CU.CATEGORIES) do
        local t = readCfg(cat.key .. "_triggers", nil)
        c.triggers[cat.key] = type(t) == "table" and t or CU.DEFAULT_TRIGGERS[cat.key]
    end
    return c
end

-- PURE. Does `trigger` hold? true / false / nil (an input it needs is unreadable).
-- Everything but "ooc" is an in-combat trigger: out of combat it is false.
function CU.matches(trigger, s, cfg)
    local combat = s.combat
    if combat == nil then return nil end
    if trigger == "ooc" then return combat == false end
    if trigger == "combat" then return combat == true end
    if combat ~= true then return false end
    if trigger == "elite" then
        local c = s.targetClass
        if c == nil then return nil end
        return c == "elite" or c == "rareelite" or c == "worldboss"
    elseif trigger == "boss" then
        local c, lv = s.targetClass, s.targetLevel
        if c == "worldboss" or c == "rareelite" or lv == -1 then return true end
        if c == nil or lv == nil then return nil end
        return false
    elseif trigger == "health" then
        local hp = s.hp
        if hp == nil then return nil end
        return hp >= cfg.health_lo and hp <= cfg.health_hi
    elseif trigger == "adds" then
        if s.attackers == nil then return nil end
        return s.attackers >= cfg.adds_n
    elseif trigger == "level" then
        -- LIVE Forever: a world boss (Azuregos) reads level -1 ("??"): above us.
        if s.targetLevel == -1 then return true end
        if s.targetLevel == nil or s.level == nil then return nil end
        return s.targetLevel >= s.level + cfg.level_n
    end
    return nil
end

-- PURE. The first trigger ticked for the category that holds, else nil.
local function firstTrigger(catKey, s, cfg)
    local set = type(cfg.triggers) == "table" and cfg.triggers[catKey]
    if type(set) ~= "table" then return nil end
    for _, key in ipairs(CU.TRIGGERS) do
        if set[key] == true and CU.matches(key, s, cfg) == true then return key end
    end
    return nil
end

-- PURE. The closed label of a category's trigger dropdown (settings): the ticked
-- trigger names, in CU.TRIGGERS order, when one or two are ticked and they fit;
-- otherwise "N of 7"; "none" when nothing is. `fits(text)` (optional) says
-- whether a candidate text fits the control.
function CU.TriggerSummary(values, fits)
    local names = {}
    for _, k in ipairs(CU.TRIGGERS) do
        if type(values) == "table" and values[k] == true then names[#names + 1] = CU.TRIGGER_LABEL[k] or k end
    end
    local prefix = "Use when: "
    if #names == 0 then return prefix .. "none" end
    if #names <= 2 then
        local text = prefix .. table.concat(names, ", ")
        if type(fits) ~= "function" or fits(text) then return text end
    end
    return prefix .. ("%d of %d"):format(#names, #CU.TRIGGERS)
end

-- Is the buff this candidate gives already on us? true / false / nil (cannot tell).
local function buffUp(row, s)
    if type(s.auras) ~= "table" then return nil end
    if row.stack then
        if type(s.stacks) ~= "table" then return nil end
        if s.stacks[row.stack] then return true end
    end
    if not row.aura then return nil end
    if s.auras[row.aura] then return true end
    return false
end

-- Elixir blocks: a battle elixir is refused while one is up, a guardian likewise.
-- Only rows that carry an elixirType are checked; a nil type never is. A typed
-- row whose flag is unreadable is treated as blocked (a nil is a question).
local function blockedByType(row, s)
    local flag
    if row.elixirType == "battle" then flag = s.battleUp
    elseif row.elixirType == "guardian" then flag = s.guardianUp
    else return false end
    return flag ~= false
end

local function kindOn(row, cfg)
    -- flasks belong to the elixir category and its toggle
    if row.kind == "flask" or row.kind == "elixir" then return cfg.elixir == true end
    return cfg[row.kind] == true
end

-- Flasks before elixirs, otherwise the given order. Does not touch the input.
local function ordered(list)
    local flasks, rest = {}, {}
    for _, c in ipairs(list) do
        local into = (c.row and c.row.kind == "flask") and flasks or rest
        into[#into + 1] = c
    end
    for _, c in ipairs(rest) do flasks[#flasks + 1] = c end
    return flasks
end

-- M3 (final review 2026-12-01): stat scrolls the class has no use for are skipped.
-- `stat` is the aura-29 misc value (0 str, 1 agi, 2 sta, 3 int, 4 spi). Stamina,
-- armor and rows without a stat suit everyone. An unreadable class refuses the
-- class-dependent ones (a nil is a question).
CU.NO_MANA = { WARRIOR = true, ROGUE = true, DEATHKNIGHT = true }
CU.PURE_CASTER = { MAGE = true, PRIEST = true, WARLOCK = true }
function CU.statUseful(stat, class)
    if stat == nil or stat == 2 then return true end
    if type(class) ~= "string" then return false end
    if stat == 3 or stat == 4 then return not CU.NO_MANA[class] end
    if stat == 0 or stat == 1 then return not CU.PURE_CASTER[class] end
    return true
end

local function usable(c, catKey, s, cfg)
    local row = c.row
    if not row or not kindOn(row, cfg) then return false end
    if row.kind == "scroll" and not CU.statUseful(row.stat, s.class) then return false end
    -- One scroll buff at a time: any scroll aura up, or unreadable, blocks them all.
    if row.kind == "scroll" and s.scrollUp ~= false then return false end
    if catKey == "buff_potion" and s.potionGuard ~= false then return false end
    if blockedByType(row, s) then return false end
    return buffUp(row, s) == false
end

-- PURE. What to use now: { cand, cat, trigger } or nil, why.
-- `cands[catKey]` is the list of bag candidates { bag, slot, itemID, row }.
function CU.decideBuffs(s, cfg, cands)
    if not cfg.enabled then return nil, "off" end
    if s.casting ~= false then return nil, "casting" end
    for _, cat in ipairs(CU.CATEGORIES) do
        local list = cands and cands[cat.key]
        if list and #list > 0 then
            local trig = firstTrigger(cat.key, s, cfg)
            if trig then
                for _, c in ipairs(ordered(list)) do
                    if usable(c, cat.key, s, cfg) then
                        return { cand = c, cat = cat.key, trigger = trig }
                    end
                end
            end
        end
    end
    return nil, "none"
end

-- Does bit `sub` (weapon subclass) of `mask` hold? Lua 5.1 has no bit operators.
local function maskHas(mask, sub)
    return math.floor(mask / 2 ^ sub) % 2 == 1
end

-- PURE. The best stone/oil for the weapon in a slot: fits the weapon subclass
-- (mask 0 = any weapon), reqLevel <= level, highest power. Combat-proc enchants
-- (poisons, Frost/Shadow Oil) are never picked. nil for no weapon.
-- `prefer` ("oil" | "stone" | nil = either): the best of that enchantKind wins;
-- the other kind only when none of the preferred one fits (a row without an
-- enchantKind counts as a stone). `banned` (itemID -> expiry time, or true for
-- good) are not picked while the ban runs: items that failed FAILS_MAX times on
-- this slot. `now` is the current time; without it a timed ban still excludes.
-- Undead-only enchants (CU.UNDEAD_ONLY) are never picked -- nor crafted, since
-- the craft path picks its product through here too.
CU.UNDEAD_ONLY = {
    [23122] = true,  -- Consecrated Sharpening Stone
    [23123] = true,  -- Blessed Wizard Oil
}
local function isBanned(banned, id, now)
    local v = type(banned) == "table" and banned[id]
    if not v then return false end
    if type(v) == "number" and type(now) == "number" then return now < v end
    return true
end

function CU.pickStone(slot, weaponSubclass, cands, level, prefer, banned, now)
    if type(weaponSubclass) ~= "number" or type(level) ~= "number" then return nil end
    local best, other
    for _, c in ipairs(cands or {}) do
        local r = c.row
        if r and r.kind == "weapon_enchant" and r.proc ~= true and not CU.UNDEAD_ONLY[c.itemID]
           and not isBanned(banned, c.itemID, now)
           and (r.reqLevel or 0) <= level
           and ((r.weaponMask or 0) == 0 or maskHas(r.weaponMask, weaponSubclass)) then
            local mine = prefer == nil or (r.enchantKind or "stone") == prefer
            if mine then
                if not best or (r.power or 0) > (best.row.power or 0) then best = c end
            elseif not other or (r.power or 0) > (other.row.power or 0) then
                other = c
            end
        end
    end
    return best or other
end

-- Keep the last N of an item: use one only while more than N remain.
function CU.keepOk(itemCount, keepLast)
    return (itemCount or 0) > (keepLast or 0)
end

-- =============================================================================
-- RUNTIME (WoW: Forever only; see Init). Its own 4 Hz ticker, like CombatPotions.
--
--   * WEAPON (out of combat): a slot whose enchant reads DEFINITELY absent gets
--     the best fitting stone in the bags, or one crafted first (craft_stones).
--     The apply runs through GuideCraft's useslot flow, unchanged -- it never
--     accepts a replace-enchant popup. While a job runs, Navigation:MoveTo HOLDS
--     moves (ShouldHold / HoldMove, the AA.Rest contract) and replays the newest
--     one when the job ends. A slave starts a job only while its master readably
--     stands still -- checked at job START only (a job is ~3 s; the master's
--     follow moves are held for that long, then replayed). Two failed applies of one item on
--     a slot ban that item there for 30 minutes (the slot rests 30 s, then the
--     next pick gets its turn). Oil or stone by class (CU.ENCHANT_KIND); shamans
--     get neither (their imbues own the slot).
--   * BUFFS: decideBuffs over the bag candidates (cooldowns read strictly by
--     AA.Consumables:Candidates), keep_last counted over every stack, one use per
--     tick, 1.5 s after any use or weapon action.
-- Every client read is a seam on CU.io (tools/test_consumable_upkeep.lua).
-- =============================================================================
local LOG = "Consumables"
local TICK = 0.25
local USE_GAP = 1.5        -- s after any use / weapon action
local UNREAD_BACKOFF = 30  -- s a slot rests after its enchant would not read
local FAIL_BACKOFF = 300   -- s a slot rests after a job ran past JOB_MAX
local FAILS_MAX = 2        -- failed applies of ONE item on a slot before that item is banned there
local BAN_BACKOFF = 30     -- s a slot rests after banning an item (the next pick then gets its turn)
local BAN_SECS = 1800      -- s an item stays banned on a slot after FAILS_MAX failures
local REUSE_GAP = 60      -- s before the same buff item id may be TRIED again (ping-pong backstop)
local CONFIRM_SECS = 2     -- s a buff use has to show (count dropped or aura up) before it counts as failed
local FIZZLE_BACKOFF = 90  -- s an item rests after a use that did not go off
local BUFF_OOC_EVERY = 1.0 -- s between two buff evaluations out of combat (4 Hz in combat)
local CRAFT_BACKOFF = 300  -- s after a craft passed (or nothing to craft)
local JOB_MAX = 120        -- s: a job still running after this is abandoned
local APPLY_MIN = 20       -- s of JOB_MAX a finished craft needs left to apply in the same job
local SAY_EVERY = 10       -- s between two Debug lines for one skip reason
local SLOTS = { 16, 17 }
local CRAFT_SLUGS = { "blacksmithing", "enchanting", "alchemy", "engineering" }
local CAT_KINDS = { weapon = { weapon_enchant = true } }

CU._back, CU._fails, CU._craftBack, CU._said, CU._banned = {}, {}, {}, {}, {}
CU._usedAt = {}   -- buff item id -> time last TRIED (REUSE_GAP)
CU._pending = {}  -- buff item id -> { at, count, aura, name }: a use not yet confirmed
CU._failBack = {} -- buff item id -> time before which it is not tried (FIZZLE_BACKOFF)

local function unwrap(v) return AA.Unwrap and AA.Unwrap(v) or v end
local function unwrapNum(v)
    local x = AA.UnwrapNum and AA.UnwrapNum(v) or v
    if type(x) == "number" then return x end
    return nil
end
local function isSecret(v)
    local f = (AA.Native and AA.Native.issecretvalue) or Host.issecretvalue
    return type(f) == "function" and f(v) and true or false
end

-- TRUE / FALSE / NIL for a client boolean read (CombatPotions' strict pattern):
-- a throw, a secret or a non-boolean is nil.
local function tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local args, n = { ... }, select("#", ...)
    local ok, out = pcall(function()
        local v = fn(unpack(args, 1, n))
        if isSecret(v) then v = unwrap(v) end
        if isSecret(v) then return nil end
        if v == true or v == false then return v end
        return nil
    end)
    if not ok then return nil end
    return out
end

local function castRead(f, ...)
    local name = f(...)
    if isSecret(name) then name = unwrap(name) end
    if isSecret(name) then error("secret", 0) end
    return name ~= nil
end

local io = {}
CU.io = io

function io.now() return (type(GetTime) == "function" and GetTime()) or 0 end
function io.combat() return tri(UnitAffectingCombat, "player") end
function io.dead() return tri(UnitIsDeadOrGhost, "player") end
function io.taxi() return tri(UnitOnTaxi, "player") end
function io.mounted() return tri(IsMounted) end

-- Casting or channelling? FALSE only when both reads answered "nothing".
function io.casting()
    local any = false
    for _, fn in ipairs({ UnitCastingInfo, UnitChannelInfo }) do
        if type(fn) ~= "function" then return nil end
        local ok, busy = pcall(castRead, fn, "player")
        if not ok and type(Host.Unlock) == "function" then ok, busy = pcall(castRead, Host.Unlock, fn, "player") end
        if not ok then return nil end
        if busy then any = true end
    end
    return any
end

-- Eating or drinking: a meal aura that READS up (AA.Rest's own record).
-- true / false; nil when AA.Rest is there but the read threw.
function io.eating()
    local R = AA.Rest
    if not (R and R.MealAuraUp) then return false end
    local ok, v = pcall(R.MealAuraUp, R, io.now())
    if not ok then return nil end
    return v == true
end
-- Resting, or walking out of aggro range before a rest (Rest._walk, not done).
-- true / false; nil when the read threw.
function io.resting()
    local R = AA.Rest
    if not R then return false end
    local ok, v = pcall(function()
        if R.IsResting and R:IsResting() then return true end
        local w = R._walk
        return type(w) == "table" and not w.done
    end)
    if not ok then return nil end
    return v == true
end
-- A loot window with items in it. Only a READ "open" blocks: a loot window
-- spends nothing, and GuideCraft clears the cursor itself.
function io.lootOpen()
    local n
    pcall(function() n = unwrapNum(GetNumLootItems()) end)
    return type(n) == "number" and n > 0
end

-- I1: a window where UseContainerItem does something else (sells to the merchant,
-- attaches to mail, moves to the bank, offers in a trade or the auction house) or
-- that an NPC talk owns. Read-only IsShown. TRUE when any reads shown OR any read
-- is unreadable; FALSE only when every frame that exists reads hidden. A frame
-- that does not exist (a load-on-demand UI never opened) cannot be open.
local INTERACT_FRAMES = {
    function() return MerchantFrame end, function() return MailFrame end,
    function() return BankFrame end, function() return TradeFrame end,
    function() return AuctionFrame end, function() return GossipFrame end,
}
function io.interacting()
    for _, get in ipairs(INTERACT_FRAMES) do
        local okF, f = pcall(get)
        if not okF then return true end
        if f ~= nil then
            local ok, v = pcall(function() return unwrap(f:IsShown()) end)
            if not ok or (v ~= true and v ~= false) then return true end
            if v == true then return true end
        end
    end
    return false
end

-- The class token ("MAGE", ...), nil when it will not read.
function io.class()
    local c
    pcall(function()
        local _, tok = UnitClass("player")
        tok = unwrap(tok)
        if type(tok) == "string" and tok ~= "" then c = tok end
    end)
    return c
end

-- Which kind of weapon enchant a class wants: a FIXED table (follow-up
-- 2026-12-01; the power type is no longer read -- a druid in bear form is still
-- an oil user). false = no weapon job at all: a shaman's weapon imbues share the
-- temporary-enchant slot, so the rotation would overwrite the stone every time.
CU.ENCHANT_KIND = {
    MAGE = "oil", PRIEST = "oil", WARLOCK = "oil", DRUID = "oil",
    WARRIOR = "stone", ROGUE = "stone", HUNTER = "stone", PALADIN = "stone",
    SHAMAN = false,
}
-- "oil" / "stone" / false (none); nil when the class will not read or is not
-- in the table (no stone is then picked).
function io.enchantPrefer()
    local c = io.class()
    if not c then return nil end
    return CU.ENCHANT_KIND[c]
end

function io.level()
    local v
    pcall(function() v = unwrapNum(UnitLevel("player")) end)
    return v
end

function io.hp()
    local hp
    pcall(function()
        local cur, max = unwrapNum(UnitHealth("player")), unwrapNum(UnitHealthMax("player"))
        if cur and max and max > 0 then hp = cur / max * 100 end
    end)
    return hp
end

-- The target's classification and level; nil, nil when there is none or it will not read.
function io.target()
    if tri(UnitExists, "target") ~= true then return nil, nil end
    local c, lv
    pcall(function()
        c = unwrap(UnitClassification("target"))
        if type(c) ~= "string" then c = nil end
    end)
    pcall(function() lv = unwrapNum(UnitLevel("target")) end)
    return c, lv
end

-- Hostile units fighting the player or the pet: AA.Threat's attacker set, which
-- is built from AA.ObjectManager:List("enemies") (target on player/pet, or the
-- inferred attacker when a target does not read -- it never reads on Forever).
-- nil when it cannot tell (no rescan, stale, engine down).
function io.attackers()
    local T = AA.Threat
    if not (T and T.AttackerSet) then return nil end
    local ok, set = pcall(T.AttackerSet, T)
    if not ok or type(set) ~= "table" then return nil end
    local n = 0
    for _ in pairs(set) do n = n + 1 end
    return n
end

-- Is the buff up? true / false / nil (unreadable).
function io.aura(spell)
    if type(spell) ~= "number" then return nil end
    local C = C_UnitAuras
    local fn = C and C.GetPlayerAuraBySpellID
    if type(fn) ~= "function" then return nil end
    -- THROUGH UNLOCK ONLY. Measured live on Forever 2026-12-01 (Pala, NilName):
    -- in combat the BARE call returns nil without throwing while the aura is up
    -- (Unlock'd: the table), so "no table" from a bare call is not an answer --
    -- it re-drank an elixir whose hour-long buff was on. No Unlock, no read.
    if type(Host.Unlock) ~= "function" then return nil end
    local ok, a = pcall(Host.Unlock, fn, spell)
    if not ok or isSecret(a) then return nil end
    return type(a) == "table"
end

-- Seconds of GLOBAL cooldown left, read on the spell AA.Classic learned as its
-- GCD probe (the first cast spell with no cooldown of its own; it then reports
-- the GCD only). LIVE Forever 2026-12-01: a scroll used right after a rotation
-- cast failed "Spell is not ready yet". Through Unlock only. 0 = no GCD; nil =
-- cannot tell (no probe, no Unlock, a failed read, or a duration too long to be
-- a GCD -- the probe is on a real cooldown).
local MAX_GCD = 1.6
function io.gcdLeft()
    local C = AA.Classic
    local probe = C and C._gcdProbe
    if not probe or type(Host.Unlock) ~= "function" then return nil end
    local fn = C_Spell and C_Spell.GetSpellCooldown
    if type(fn) ~= "function" then return nil end
    local ok, info = pcall(Host.Unlock, fn, probe)
    if not ok or type(info) ~= "table" then return nil end
    local start, dur = unwrapNum(info.startTime), unwrapNum(info.duration)
    if not start or not dur then return nil end
    if dur <= 0 or start <= 0 then return 0 end
    if dur > MAX_GCD then return nil end
    local left = start + dur - io.now()
    return left > 0 and left or 0
end

-- The PRE-CHECK: { [16] = bool|nil, [17] = bool|nil }. Main hand is the 1st
-- return, off hand the 5th; only a boolean is an answer. Not GuideCraft.io.enchant:
-- that one does not launder a secret value (a secret reads as nil there, so
-- unreadable); this one unwraps first, then still accepts only a boolean.
function io.enchant()
    local out = {}
    local ok, a, _, _, _, e = pcall(function() return GetWeaponEnchantInfo() end)
    if not ok then return out end
    a, e = unwrap(a), unwrap(e)
    if a == true or a == false then out[16] = a end
    if e == true or e == false then out[17] = e end
    return out
end

-- The weapon subclass in a slot (item class 2 only), else nil.
function io.subclass(slot)
    local sub
    pcall(function()
        local id = unwrapNum(GetInventoryItemID("player", slot))
        if not id then return end
        local _, _, _, _, _, classID, subID = C_Item.GetItemInfoInstant(id)
        if unwrapNum(classID) == 2 then sub = unwrapNum(subID) end
    end)
    return sub
end

-- item id -> count over every stack, nil when the bags will not read.
function io.counts()
    local G = AA.GuideCraft
    if not (G and G.io and G.io.counts) then return nil end
    local ok, c = pcall(G.io.counts)
    if ok and type(c) == "table" then return c end
    return nil
end

-- Known recipes that make a catalogued weapon stone/oil and whose reagents are
-- all in the bags: { { spell, itemId, row } }. Read from GuideCraft's own
-- game-file packs and recipe-book read; nil when the bags will not read.
function io.recipes()
    local G, C = AA.GuideCraft, AA.Consumables
    local items = C and C._items
    if not (G and G.io and G.io.pack and G.io.known and type(items) == "table") then return {} end
    local counts = io.counts()
    if not counts then return nil end
    -- M4: a reagent an active quest is collecting is not ours to craft with --
    -- GuideCraft's own reserved() rule. An unreadable quest log crafts nothing.
    local wants = G.io.questWants and G.io.questWants()
    if type(wants) ~= "table" or type(G.Reserved) ~= "function" then return {} end
    local out = {}
    for _, slug in ipairs(CRAFT_SLUGS) do
        local data = G.io.pack(slug)
        for spell, r in pairs(data and data.recipes or {}) do
            local id = type(r) == "table" and type(r.creates) == "table" and r.creates[1]
            local row = id and items[id]
            if row and row.kind == "weapon_enchant" and type(r.reagents) == "table" and #r.reagents > 0 then
                local have = true
                for _, rg in ipairs(r.reagents) do
                    if (counts[rg[1]] or 0) < (tonumber(rg[2]) or 1) then have = false end
                end
                if have and G.Reserved(r, data.itemName, wants) ~= false then have = false end
                if have and G.io.known(spell) == true then out[#out + 1] = { spell = spell, itemId = id, row = row } end
            end
        end
    end
    return out
end

-- Stop the feet for the apply (as AA.Rest does on starting a rest).
function io.stopMoving()
    for _, m in ipairs({ AA.Navigation, AA.Steering, AA.ClickToMove }) do
        if m and m.Stop then pcall(m.Stop, m) end
    end
end

function io.after(fn)
    if C_Timer and C_Timer.After then C_Timer.After(0, fn) end
end

-- === LOGGING ================================================================

function CU:_skip(reason, fmt, ...)
    local now = io.now()
    if (now - (self._said[reason] or -1e9)) < SAY_EVERY then return end
    self._said[reason] = now
    pcall(AA.Log.Debug, AA.Log, LOG, fmt, ...)
end

-- === SNAPSHOT ===============================================================

local function cfgOn(key, d)
    local v
    pcall(function() v = AA.Config:Get(key, d) end)
    if v == nil then return d end
    return v
end

-- TRUE while combat potions are on and a heal or mana potion is held (a buff
-- potion would take their shared cooldown); FALSE when readably neither.
-- ONE BAG SWEEP PER TICK (review 2026-12-01): the bag list and the per-item
-- counts are read lazily, once, into the tick's cache `tk`, and shared by every
-- reader in that tick. false in the cache = read and failed.
local function bagsOf(tk)
    if tk.bags == nil then
        local C, ok, b = AA.Consumables, false, nil
        if C and C._bags then ok, b = pcall(C._bags) end
        tk.bags = (ok and type(b) == "table") and b or false
    end
    return tk.bags or nil
end
local function countsOf(tk)
    if tk.counts == nil then tk.counts = io.counts() or false end
    return tk.counts or nil
end

function CU._potionGuard(tk)
    if not cfgOn("combat_potions.enabled", true) then return false end
    local C = AA.Consumables
    if not (C and C.Entry) then return nil end
    local bags = bagsOf(tk or {})
    if not bags then return nil end
    for _, b in ipairs(bags) do
        local okE, row = pcall(C.Entry, C, b.itemID)
        if okE and type(row) == "table" and (row.kind == "heal_potion" or row.kind == "mana_potion") then
            return true
        end
    end
    return false
end

-- The catalogue's stack groups, typed elixirs and scroll auras, indexed once
-- per catalogue. LIVE 2026-12-01: on Forever one scroll's buff REPLACES any
-- other scroll's, so all scrolls are one exclusion group (idx.scroll).
function CU._index()
    local items = AA.Consumables and AA.Consumables._items
    if CU._idx and CU._idxOf == items then return CU._idx end
    local idx = { stack = {}, battle = {}, guardian = {}, scroll = {} }
    local seen = {}
    for _, row in pairs(type(items) == "table" and items or {}) do
        if type(row) == "table" and type(row.aura) == "number" then
            if row.kind == "scroll" and not seen[row.aura] then
                seen[row.aura] = true
                table.insert(idx.scroll, row.aura)
            end
            if row.stack then
                idx.stack[row.stack] = idx.stack[row.stack] or {}
                table.insert(idx.stack[row.stack], row.aura)
            end
            if idx[row.elixirType or ""] then table.insert(idx[row.elixirType], row.aura) end
        end
    end
    CU._idx, CU._idxOf = idx, items
    return idx
end

-- Any of these auras up? true / false / nil (none up, one unreadable).
local function anyUp(list)
    local unread = false
    for _, id in ipairs(list or {}) do
        local v = io.aura(id)
        if v == true then return true end
        if v == nil then unread = true end
    end
    if unread then return nil end
    return false
end

-- s.auras / s.stacks / s.battleUp / s.guardianUp, read only for what the
-- candidates need. One unreadable aura makes the whole table nil (a question).
local function readAuras(s, cands)
    local idx = CU._index()
    local auras, stacks = {}, {}
    for _, list in pairs(cands or {}) do
        for _, c in ipairs(list) do
            local row = c.row or {}
            if row.aura then
                local v = io.aura(row.aura)
                if v == nil then auras = nil elseif v and auras then auras[row.aura] = true end
            end
            if row.stack and stacks and stacks[row.stack] == nil then
                local up = anyUp(idx.stack[row.stack])
                if up == nil then stacks = nil else stacks[row.stack] = up end
            end
        end
    end
    s.auras, s.stacks = auras, stacks
    s.battleUp, s.guardianUp = anyUp(idx.battle), anyUp(idx.guardian)
    -- Any scroll's aura up (true / false / nil): read only with a scroll to use.
    if type(cands) == "table" and type(cands.scroll) == "table" and #cands.scroll > 0 then
        s.scrollUp = anyUp(idx.scroll)
    end
end

function CU:_snapshot(now, cands, tk)
    tk = tk or {}
    local s = {}
    s.combat = io.combat()
    s.casting = io.casting()
    s.hp = io.hp()
    s.level = io.level()
    s.targetClass, s.targetLevel = io.target()
    s.attackers = io.attackers()
    s.potionGuard = CU._potionGuard(tk)
    s.class = io.class()
    readAuras(s, cands)
    return s
end

-- === WEAPON JOBS ============================================================

-- Is the character free to stop and put a stone on? true, or false + why.
function CU:_idle(now)
    if io.combat() ~= false then return false, "in combat (or unreadable)" end
    if io.dead() ~= false then return false, "dead (or unreadable)" end
    if io.casting() ~= false then return false, "casting (or unreadable)" end
    if io.taxi() ~= false then return false, "on a taxi (or unreadable)" end
    if io.mounted() ~= false then return false, "mounted (or unreadable)" end
    if io.eating() ~= false then return false, "eating or drinking (or unreadable)" end
    if io.resting() ~= false then return false, "resting (or unreadable)" end
    if io.lootOpen() then return false, "loot window open" end
    if io.interacting() ~= false then return false, "a merchant/mail/bank/trade/auction/gossip window is open (or unreadable)" end
    return true
end

-- I3: true while a weapon job (craft or apply) runs, so other systems that use
-- items or interact (quest engine via Resting:Tick, looting, grind errands, the
-- gatherer, low recovery) stand down. Expires on its own evidence like
-- ShouldHold: a stopped bot or a job past JOB_MAX is not busy. No side effects.
function CU:IsBusy()
    local job = self._job
    if not job or AA.running ~= true then return false end
    return io.now() - (job.started or 0) <= JOB_MAX
end

-- A SLAVE waits for its master to stand still: AA.Slave running as "slave",
-- and AA.SlaveFollow's fresh velocity sample under MOVING_YDS. Unknown = wait.
function CU._masterStill(now)
    local S = AA.Slave
    if not (S and S._running == true) then return true end
    local role
    pcall(function() role = S.cfg().role end)
    if role ~= "slave" then return role == "master" end
    local F = AA.SlaveFollow
    local v, samp, cfg = F and F._vel, F and F._samp, F and F.cfg
    if type(v) ~= "table" or type(v.speed) ~= "number" or type(cfg) ~= "table" then return false end
    if type(samp) ~= "table" or type(samp.t) ~= "number" then return false end
    if now - samp.t > (cfg.SAMPLE_STALE or 2) + 1 then return false end
    return v.speed < (cfg.MOVING_YDS or 1.5)
end

-- The count rule for any item: true when one may be spent.
local function keepAllows(itemId, keepLast, tk)
    if (keepLast or 0) <= 0 then return true end
    local counts = countsOf(tk)
    if not counts then return false end
    return CU.keepOk(counts[itemId], keepLast)
end

function CU:_startJob(now, kind, slot, itemId, act)
    self._job = { slot = slot, itemId = itemId, memo = {}, started = now, kind = kind, act = act }
    io.stopMoving()
end

local function applyAct(slot, itemId, name)
    return { action = "useitem", useOnSlot = slot, itemId = itemId, itemName = name }
end

-- End the job; the newest held move is replayed a frame later when `replay`.
function CU:_endJob(now, replay)
    self._job, self._lastUse = nil, now
    local held = self._held
    self._held = nil
    if not (held and replay and AA.running == true) then return end
    io.after(function()
        if AA.running ~= true or io.combat() ~= false then return end
        -- A frame later someone else may own the next move: AA.Rest sat us down
        -- (its own move/hold is newer -- replaying ours into Rest's hold would
        -- overwrite it), or Navigation accepted a newer MoveTo since we held.
        if io.resting() ~= false or io.eating() ~= false then return end
        if type(held.nav) == "table" and held.nav._lastMoveToAt ~= held.lastAt then return end
        pcall(held.nav.MoveTo, held.nav, held.x, held.y, held.z, held.cb, held.it, held.opts)
    end)
end

-- What GuideCraft leaves up mid-job and only clears on its own exits: the
-- item-targeting cursor (a pending pick would swallow the next item use -- a
-- heal potion in the fight that cancelled us), an item on the cursor, and a
-- profession window a tradeskill craft opened.
local function guideCleanup(job)
    local G = AA.GuideCraft
    local gio = G and G.io
    if type(gio) ~= "table" then return end
    pcall(function() if gio.targeting() == true then gio.stopTargeting() end end)
    pcall(function() if gio.cursorItem() ~= false then gio.clearCursor() end end)
    local m = job.memo
    if job.kind == "craft" and type(m) == "table" and (m.method == "tradeskill" or (m.opens or 0) > 0) then
        pcall(gio.closeTrade)
    end
end

-- `replay` (M1): a cancel that is not combat and not a stopped bot (took too
-- long, GuideCraft missing) replays the held move once, a frame later, under
-- the same conditions as a done/pass. A cancel from inside ShouldHold never
-- replays: the MoveTo being let through IS the newer move. Nor does a rest or
-- meal beginning: AA.Rest owns the next move.
function CU:_cancel(why, replay)
    local job = self._job
    if not job then return end
    AA.Log:Debug(LOG, "weapon stone on slot %s abandoned: %s", tostring(job.slot), tostring(why))
    guideCleanup(job)
    self:_endJob(io.now(), replay == true)
end

function CU:_jobDone(now, job, why)
    local name = tostring(job.act.itemName or job.itemId)
    if job.kind == "craft" then
        AA.Log:Info(LOG, "crafted %s for slot %d (trigger: weapon)", name, job.slot)
        -- The apply keeps the CRAFT's start: craft + apply together are capped at
        -- JOB_MAX (IsBusy / ShouldHold / _jobTick), never 2 x JOB_MAX. With
        -- under APPLY_MIN left, end here (no backoff, held move replayed): the
        -- stone is in the bags and the next tick applies it as a fresh job.
        if JOB_MAX - (now - (job.started or now)) < APPLY_MIN then
            return self:_endJob(now, true)
        end
        self._job = { slot = job.slot, itemId = job.itemId, memo = {}, started = job.started, kind = "apply",
                      act = applyAct(job.slot, job.itemId, job.act.itemName) }
        return
    end
    AA.Log:Info(LOG, "applied %s to slot %d (trigger: weapon) -- %s", name, job.slot, tostring(why))
    self._fails[job.slot] = nil
    self:_endJob(now, true)
end

function CU:_jobPass(now, job, why)
    local slot = job.slot
    if job.kind == "craft" then
        self._craftBack[slot] = now + CRAFT_BACKOFF
    else
        -- I2: FAILS_MAX failures of the SAME item ban that item on this slot for
        -- BAN_SECS (it may not fit); the slot rests briefly, then the next pick
        -- gets its turn.
        local f = self._fails[slot]
        if type(f) ~= "table" or f.itemId ~= job.itemId then f = { itemId = job.itemId, n = 0 } end
        f.n = f.n + 1
        self._fails[slot] = f
        if f.n >= FAILS_MAX then
            self._banned[slot] = self._banned[slot] or {}
            self._banned[slot][job.itemId] = now + BAN_SECS
            self._fails[slot], self._back[slot] = nil, now + BAN_BACKOFF
            AA.Log:Warn(LOG, "slot %d: %s failed %d times -- not tried on this slot for 30 minutes",
                slot, tostring(job.act and job.act.itemName or job.itemId), FAILS_MAX)
        end
    end
    AA.Log:Debug(LOG, "slot %d: %s gave up: %s", slot, job.kind, tostring(why))
    self:_endJob(now, true)
end

function CU:_jobTick(now)
    local job = self._job
    if AA.running ~= true then return self:_cancel("the bot stopped") end
    local combat = io.combat()
    if combat == true then return self:_cancel("combat") end
    if now - job.started > JOB_MAX then
        self._back[job.slot] = now + FAIL_BACKOFF
        return self:_cancel("took too long", true)
    end
    -- I3: AA.Rest sat us down (a meal, or the walk out to rest): give way. NO
    -- replay (follow-up F5): Rest has issued its own newer move/hold by now.
    if io.resting() == true or io.eating() == true then
        return self:_cancel("a rest or a meal began")
    end
    if combat == nil then return end              -- a question: wait a tick
    local G = AA.GuideCraft
    if not (G and G.Handle) then return self:_cancel("GuideCraft is not loaded", true) end
    local verdict, why = G:Handle(job.act, { key = job.kind == "craft" and "craft" or "useslot",
                                             memo = job.memo, now = now })
    if verdict == "done" then return self:_jobDone(now, job, why) end
    if verdict == "pass" then return self:_jobPass(now, job, why) end
end

-- A craft job for the best stone that fits, when a known recipe can make one.
function CU:_tryCraft(now, slot, sub, level, cfg, prefer)
    if not cfg.craft_stones or now < (self._craftBack[slot] or 0) then return false end
    local list = io.recipes()
    local cands = {}
    for _, r in ipairs(list or {}) do cands[#cands + 1] = { itemID = r.itemId, row = r.row, spell = r.spell } end
    local pick = CU.pickStone(slot, sub, cands, level, prefer, self._banned[slot], now)
    if not pick then
        self._craftBack[slot] = now + CRAFT_BACKOFF
        self:_skip("nocraft" .. slot, "slot %d: no stone in the bags and none craftable", slot)
        return false
    end
    self:_startJob(now, "craft", slot, pick.itemID, { action = "craft", recipeSpellId = pick.spell,
        itemId = pick.itemID, itemName = pick.row.name, qty = 1 })
    return true
end

-- One slot: start a job if it reads bare and a stone fits. true when started.
function CU:_trySlot(now, slot, ench, cands, level, cfg, tk)
    if now < (self._back[slot] or 0) then return false end
    local e = ench[slot]
    if e == nil then
        self._back[slot] = now + UNREAD_BACKOFF
        self:_skip("unread" .. slot, "slot %d: the weapon enchant would not read -- left alone", slot)
        return false
    end
    if e == true then return false end
    local prefer = io.enchantPrefer()
    if prefer == false then
        -- No pick and no craft: their imbues own the temporary-enchant slot.
        self:_skip("imbue", "no weapon stones: shamans keep their weapon imbues")
        return false
    end
    if prefer == nil then
        self:_skip("prefer", "weapon stones wait: class would not read")
        return false
    end
    local sub = io.subclass(slot)
    if not sub then return false end
    local pick = CU.pickStone(slot, sub, cands, level, prefer, self._banned[slot], now)
    if pick then
        if not keepAllows(pick.itemID, cfg.keep_last, tk) then
            self:_skip("keep" .. slot, "slot %d: keeping the last %d %s", slot, cfg.keep_last, tostring(pick.row.name))
            return false
        end
        self:_startJob(now, "apply", slot, pick.itemID, applyAct(slot, pick.itemID, pick.row.name))
        return true
    end
    return self:_tryCraft(now, slot, sub, level, cfg, prefer)
end

function CU:_weaponTick(now, tk)
    tk = tk or {}
    if self._job then return self:_jobTick(now) end
    if AA.running ~= true then return end
    local cfg = CU._cfg()
    if not (cfg.enabled and cfg.weapon) then return end
    if self._lastUse and now - self._lastUse < USE_GAP then return end
    -- A shaman has no weapon job at all: say so ONCE a session (the class never
    -- changes; a throttled line repeated every 10 s live) and read nothing else --
    -- no idle gates, no enchant read, no bag sweep.
    if io.enchantPrefer() == false then
        if self._said.imbue then return end
        return self:_skip("imbue", "no weapon stones: shamans keep their weapon imbues")
    end
    local idle, why = self:_idle(now)
    if not idle then return self:_skip("idle", "weapon stones wait: %s", why) end
    if not CU._masterStill(now) then return self:_skip("master", "weapon stones wait for the master to stop") end
    local ench = io.enchant()
    local level = io.level()
    local C = AA.Consumables
    local cands = {}
    if (ench[16] == false or ench[17] == false) and C and C.Candidates then
        local bags = bagsOf(tk)
        local ok, list = false, nil
        if bags then ok, list = pcall(C.Candidates, C, CAT_KINDS.weapon, nil, bags) end
        if ok and type(list) == "table" then cands = list end
    end
    for _, slot in ipairs(SLOTS) do
        if self:_trySlot(now, slot, ench, cands, level, cfg, tk) then
            return self:_jobTick(now)
        end
    end
end

-- === HOLDING MOVES (Navigation:MoveTo; the AA.Rest contract) ================

-- THE HOLD EXPIRES ON ITS OWN EVIDENCE (as Rest's does): a stopped bot or a
-- job past JOB_MAX holds nothing, so a dead ticker can never swallow every
-- MoveTo. Rest's own moves (opts.rest) always pass.
function CU:ShouldHold(opts)
    local job = self._job
    if not job then return false end
    if type(opts) == "table" and opts.rest then return false end
    if AA.running ~= true then
        self:_cancel("the bot stopped")
        return false
    end
    local now = io.now()
    if now - job.started > JOB_MAX then
        self._back[job.slot] = now + FAIL_BACKOFF
        self:_cancel("took too long")
        return false
    end
    if type(opts) == "table" and opts.owner == "combat" then
        self:_cancel("combat move")
        return false
    end
    return true
end

-- `lastAt`: Navigation's own stamp of the last MoveTo it ACCEPTED (a held move
-- never sets it). If it has changed when the replay runs, a newer move went
-- through after this one was held, and the replay is dropped. (Not Nav._gen:
-- Nav:Stop bumps it too -- our own stopMoving would read as a newer move.)
function CU:HoldMove(nav, x, y, z, cb, it, opts)
    local lastAt = type(nav) == "table" and nav._lastMoveToAt or nil
    self._held = { nav = nav, x = x, y = y, z = z, cb = cb, it = it, opts = opts, lastAt = lastAt }
end

-- === BUFF ITEMS =============================================================

-- Bag candidates per ENABLED category, minus those the keep_last rule protects
-- and any item id used within REUSE_GAP (a ping-pong backstop whatever the aura
-- read says). A category that is off yields nothing, so nothing is read for it.
local function recentlyUsed(itemId, now)
    local t = CU._usedAt[itemId]
    if type(t) == "number" and type(now) == "number" and now - t < REUSE_GAP then return true end
    local b = CU._failBack[itemId]
    return type(b) == "number" and type(now) == "number" and now < b
end
local function buffCands(cfg, tk, now)
    local C = AA.Consumables
    if not (C and C.Candidates) then return nil end
    local bags = bagsOf(tk)
    if not bags then return nil end
    local out, any = {}, false
    for _, cat in ipairs(CU.CATEGORIES) do
        local ok, list = false, nil
        if cfg[cat.key] == true then ok, list = pcall(C.Candidates, C, cat.kinds, nil, bags) end
        local kept = {}
        for _, c in ipairs(ok and type(list) == "table" and list or {}) do
            if not recentlyUsed(c.itemID, now) and keepAllows(c.itemID, cfg.keep_last, tk) then
                kept[#kept + 1] = c
            end
        end
        out[cat.key] = kept
        if #kept > 0 then any = true end
    end
    return any and out or nil
end

-- LIVE Forever 2026-12-01: UseContainerItem can silently do nothing (the
-- shared potion cooldown: "You can't do that yet."). A use is CONFIRMED when
-- the item's bag count dropped OR its own aura reads up (an item whose count
-- does not drop -- several charges -- still shows its aura). Neither within
-- CONFIRM_SECS: it did not go off, and the item rests FIZZLE_BACKOFF. Logged at
-- Info so a tester's log says so; the backoff keeps it to once per item per
-- ~92 s (REUSE_GAP 60 is inside that window). An unreadable count is not a
-- confirmation (a nil is a question), but the backoff still ends the wait.
function CU:_confirmUses(now, tk)
    if next(self._pending) == nil then return end
    local counts = countsOf(tk)
    for id, p in pairs(self._pending) do
        local n = counts and counts[id]
        local dropped = type(n) == "number" and type(p.count) == "number" and n < p.count
        if not dropped and type(n) ~= "number" and type(p.count) == "number" and counts then
            dropped = p.count == 1   -- the last one: the id is gone from a readable bag
        end
        if dropped or (p.aura and io.aura(p.aura) == true) then
            self._pending[id] = nil
            AA.Log:Info(LOG, "used %s", tostring(p.name))
        elseif now - p.at >= CONFIRM_SECS then
            self._pending[id] = nil
            self._failBack[id] = now + FIZZLE_BACKOFF
            AA.Log:Info(LOG, "%s did not go off (count and aura unchanged) -- not tried for %d s",
                tostring(p.name), FIZZLE_BACKOFF)
        end
    end
end

function CU:_buffTick(now, tk)
    tk = tk or {}
    self:_confirmUses(now, tk)
    if AA.running ~= true or self._job then return end
    local cfg = CU._cfg()
    if not cfg.enabled or not (cfg.scroll or cfg.elixir or cfg.buff_potion) then return end
    if self._lastUse and now - self._lastUse < USE_GAP then return end
    -- M5: 4 Hz in combat, 1 Hz out of it (an unreadable combat flag counts as out).
    local combat = io.combat()
    if combat ~= true then
        if self._buffAt and now - self._buffAt < BUFF_OOC_EVERY then return end
        self._buffAt = now
    end
    if io.dead() ~= false then return end
    -- Never while AA.Rest has us seated with a meal or walking out to rest: a
    -- use stands the character up and wastes the meal. Unreadable = no use.
    if io.eating() ~= false or io.resting() ~= false then
        return self:_skip("buffrest", "buff items wait: eating or resting (or unreadable)")
    end
    -- I1: UseContainerItem sells / mails / banks / trades the item while one of
    -- those windows is open; out of combat, never mounted or on a flight either.
    if io.interacting() ~= false then
        return self:_skip("buffwin", "buff items wait: an NPC/merchant/mail/bank/trade window is open (or unreadable)")
    end
    if combat ~= true and (io.mounted() ~= false or io.taxi() ~= false) then
        return self:_skip("buffmount", "buff items wait: mounted or on a flight (or unreadable)")
    end
    local cands = buffCands(cfg, tk, now)
    if not cands then return self:_skip("nobuff", "no usable buff item in the bags") end
    local s = self:_snapshot(now, cands, tk)
    local pick, why = CU.decideBuffs(s, cfg, cands)
    if not pick then return self:_skip("buff:" .. tostring(why), "buff items: nothing to use (%s)", tostring(why)) end
    local c = pick.cand
    -- Inside the global cooldown the use would fail ("Spell is not ready yet"):
    -- wait, with no reuse gap and no backoff. An UNKNOWN GCD (nil) goes ahead --
    -- owner's call 2026-12-01: it costs at most one caught failed attempt, while
    -- blocking would mean no buffs at all until the rotation has cast once.
    local gcd = io.gcdLeft()
    if type(gcd) == "number" and gcd > 0 then
        return self:_skip("buffgcd", "buff items wait: global cooldown (%.1f s)", gcd)
    end
    local C = AA.Consumables
    local counts = countsOf(tk)
    local before = counts and counts[c.itemID]
    -- REUSE_GAP is keyed on the ATTEMPT: a use that fizzles is not retried sooner.
    if c.itemID ~= nil then self._usedAt[c.itemID] = now end
    if C:Use(c.bag, c.slot) then
        self._lastUse = now
        local name = tostring(c.row.name or c.itemID)
        if c.itemID ~= nil then
            self._pending[c.itemID] = { at = now, count = before, aura = c.row.aura, name = name }
        end
        AA.Log:Info(LOG, "using %s (trigger: %s)", name, tostring(CU.TRIGGER_LABEL[pick.trigger] or pick.trigger))
    end
end

-- === TICKER =================================================================

function CU:_tick(now)
    local tk = {}
    self:_weaponTick(now, tk)
    self:_buffTick(now, tk)
end

-- WoW: Forever (classic_beta) only; anywhere else no ticker is made.
function CU:Init()
    if self._ticker then return end
    local F = AA.Flavour
    if not (F and F.IsClassic and F:IsClassic() == true and F:Get() == "classic_beta") then return end
    if not (C_Timer and C_Timer.NewTicker) then return end
    self._ticker = C_Timer.NewTicker(TICK, function()
        local ok, err = pcall(function() CU:_tick(io.now()) end)
        if not ok then AA.Log:Error(LOG, "tick error: %s", tostring(err)) end
    end)
end

return CU
