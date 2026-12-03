-- aa/systems/auto_gear.lua
-- AA.AutoGear -- wear the best gear in the bags, judged by the item's STATS
-- for this character's class, and pick quest rewards the same way.
--
-- Owner wishlist (classic_beta first): "Auto gear (selects better gear based on
-- the stats, not just item level, but will take item level over worse stats)".
-- Plus the recorded death cause: the bot never put anything in the off hand.
--
-- === THE RULE, IN ONE PARAGRAPH ===========================================
--
-- Every equippable item gets a SCORE: the sum of its stats times this class's
-- weight for each stat (WEIGHTS below), plus weapon DPS times a per-hand
-- weight. A bag item replaces what is worn when its score is better by more
-- than a small band (TIE_BAND). Inside the band the two are treated as equal
-- and the higher ITEM LEVEL wins -- which is "item level over (slightly) worse
-- stats" and "item level breaks ties" at once. Anything unreadable -- stats,
-- level requirement, the worn item, whether a slot is empty -- answers nil and
-- nothing is swapped: a nil is a question, and swapping a good weapon out on a
-- misread costs the player real time.
--
-- === BUILT ON, NOT BESIDE =================================================
--
--   * the equip names the BAG SLOT, not the item id: C_Container.
--     PickupContainerItem + EquipCursorItem through Unlock (cursor cleared after),
--     and success is judged by the slot's LINK -- two "of the Bear" / "of the
--     Monkey" items share one id, and an id-based equip or check cannot tell
--     them apart. AA.Equipping:EquipItem is only the fallback when either call
--     is missing.
--   * the gate is AA.BagKeeper's: same context (combat, casting, dead, cursor,
--     targeting, loot window, merchant/mail/bank/trade/quest/gossip frames,
--     selling, destroying) and the same pure Gate. Anything that blocks a bag
--     swap blocks a gear swap.
--   * stats are C_Item.GetItemStats (the bare global is absent on this build --
--     aa/systems/equipping.lua:47-64), with a tooltip parse as the fallback.
--
-- === BIND ON EQUIP ========================================================
--
-- bag_keeper.lua skips unbound BoE bags because nothing answered the bind
-- popup. Here the setting "Equip bind-on-equip items" (default OFF, matching
-- bag_keeper) decides. ON: the EQUIP_BIND popup that OUR equip raised is
-- answered with EquipPendingItem through Unlock -- but an EPIC or better BoE is
-- never bound (it is worth more unbound), nor one of unknown quality. OFF: a BoE
-- item, or one whose bind state cannot be read, is never chosen, and a popup we
-- caused anyway is cancelled (CancelPendingEquip). A popup we did not cause is
-- never touched. An item on the Always Sell list is never equipped at all.
--
-- === ITEMS WE NEVER TOUCH =================================================
--
--   * a worn item the class rules do not cover (CanUse not true): a fishing
--     pole, an item the rules think unwearable -- its slot is left alone;
--   * anything at all while the Fishing script is the active script;
--   * a bag item whose tooltip shows a RED requirement line (level, skill,
--     class), and an item refused twice (session-long give-up, one Warn);
--   * an item a guide `.equip` step just put on (AutoGear:Hold, 10 minutes).
--
-- === DRUID / SHAMAN FORMS =================================================
--
-- Nothing is equipped while shapeshifted, armour included. Whether this client
-- accepts an armour swap in cat/bear/travel/ghost wolf is NOT measured, and a
-- refusal there would put a good item on the session-long give-up list after
-- two tries -- a worse cost than waiting for the form to drop.
--
-- === WHAT IS NOT MEASURED (see the report) ================================
--
--   * the stat KEYS C_Item.GetItemStats returns on 1.60.1 (assumed the modern
--     ITEM_MOD_*_SHORT / RESISTANCE0_NAME set, which equipping.lua's guides use);
--   * the EQUIP_BIND popup name and EquipPendingItem's argument on this build;
--   * whether a refused equip (no proficiency) is silent -- the outcome check
--     and the give-up list carry that either way.
local Host, AA = ...

local AutoGear = { name = "AutoGear" }

local LOG = "AutoGear"

-- Settings live under inventory.* (Settings > Inventory > Gear).
local DEFAULTS = {
    auto_equip_upgrades   = true,
    equip_boe             = false,
    quest_reward_by_stats = true,
}
AutoGear.DEFAULTS = DEFAULTS
-- WoW: Forever (any flavour but retail) reads some defaults of its own (owner, 2026-11-22,
-- "make tonight's settings the defaults"). An unreadable flavour is a question: the retail
-- default stands. tools/test_forever_defaults.lua.
local FOREVER_DEFAULTS = { equip_boe = true }
AutoGear.FOREVER_DEFAULTS = FOREVER_DEFAULTS

-- The default for `key` on this flavour (what a setting never stored reads).
function AutoGear.Default(key)
    local okF, retail = pcall(function() return AA.Flavour:IsRetail() end)
    if okF and retail == false and FOREVER_DEFAULTS[key] ~= nil then return FOREVER_DEFAULTS[key] end
    return DEFAULTS[key]
end

local function cfg(key)
    local def = AutoGear.Default(key)
    if not AA.Config then return def end
    local v = AA.Config:Get("inventory." .. key, def)
    if v == nil then return def end
    return v and true or false
end
AutoGear._cfg = cfg

-- Timings and limits, in one table (PUC 5.1 upvalue cap).
local K = {
    TICK        = 0.5,   -- s between ticker runs
    SCAN_GAP    = 3.0,   -- s between two bag scans
    EQUIP_GAP   = 3.0,   -- s between two equip attempts
    CONFIRM     = 2.5,   -- s an equip has to show up in the slot
    MAX_FAILS   = 2,     -- refusals before an item is given up on for the session
    HOLD        = 600,   -- s a guide-equipped item is left alone
    TIE_BAND    = 0.03,  -- fraction of the larger score treated as "equal"
    TIE_MIN     = 0.5,   -- ...and never less than this many points
    TIE_FLOOR_FRAC = 0.15, -- ...but that floor is at most this fraction of the larger score
    ARMOR_STEP  = 0.85,  -- score factor per armour tier below the class's best
    DAGGER_SOFT = 0.85,  -- unknown rogue builder: keep a dagger within 15% of the best
    TIP_TTL     = 60,    -- s a bag tooltip verdict (bind, red lines) is trusted
    EPIC        = 4,     -- quality from which a BoE is never bound
}
AutoGear.K = K

-- === STAT WEIGHTS =========================================================
--
-- Our own numbers, written for LEVELLING a solo bot, not for raiding. The unit
-- is "one point of attack power" for physical classes and "one point of spell
-- power" for casters, and every weight is set relative to that. The bot dies
-- when it runs dry or gets hit too hard, so stamina is never worthless and
-- casters value spirit (drinking less) more than a raid sheet would.
--
-- DPS_MH / DPS_OH / DPS_RANGED are per point of WEAPON DPS in that hand. In
-- Classic 14 attack power adds 1 DPS, so a physical class that lives off its
-- white hits weighs main-hand DPS at about 14. The off hand hits for half, so
-- about half that. A class whose damage does not come from the weapon gets ~0.
local WEIGHTS = {
    -- Warrior: everything is the weapon. Strength is 2 AP, agility is crit
    -- plus armour, stamina keeps a rage class without heals alive.
    WARRIOR = { STR = 2.0, AGI = 1.2, STA = 1.0, ARMOR = 0.04, AP = 1.0, CRIT = 10,
                HIT = 10, DEFENSE = 0.5, BLOCK = 2, BLOCK_VALUE = 0.3, DODGE = 3, PARRY = 3,
                HP5 = 1, DPS_MH = 14, DPS_OH = 7, DPS_RANGED = 1 },
    -- Paladin (no specs on this client, so a hybrid default): a melee levelling
    -- paladin swings a two-hander and heals itself between pulls, so strength
    -- and weapon first, with real value on intellect and mana regen.
    PALADIN = { STR = 2.0, AGI = 0.8, STA = 1.0, INT = 0.6, SPI = 0.3, ARMOR = 0.04,
                AP = 1.0, SPELL_POWER = 0.6, HEALING = 0.3, CRIT = 9, HIT = 8, SPELL_CRIT = 3,
                MP5 = 1.5, DEFENSE = 0.3, BLOCK_VALUE = 0.2, DPS_MH = 13, DPS_OH = 0, DPS_RANGED = 0 },
    -- Hunter: the pet and the gun do the work. Agility is ranged AP plus crit;
    -- the melee weapon is a stat stick, so its DPS is barely counted.
    HUNTER  = { AGI = 2.2, STR = 0.2, STA = 0.9, INT = 0.5, SPI = 0.2, ARMOR = 0.02,
                RAP = 1.0, AP = 0.3, CRIT = 10, HIT = 10, MP5 = 1, DPS_MH = 2, DPS_OH = 1,
                DPS_RANGED = 14 },
    -- Rogue: agility is AP, crit and dodge in one; both hands swing, and the
    -- ranged slot is only a pull.
    ROGUE   = { AGI = 2.2, STR = 1.0, STA = 0.8, ARMOR = 0.02, AP = 1.0, CRIT = 10,
                HIT = 12, DODGE = 2, DPS_MH = 14, DPS_OH = 7, DPS_RANGED = 1 },
    -- Priest: spirit is the levelling stat (Spirit Tap, less drinking), then
    -- intellect and spell power; the wand is a real damage source early on.
    PRIEST  = { INT = 1.0, SPI = 0.9, STA = 0.8, ARMOR = 0.005, SPELL_POWER = 1.0,
                HEALING = 0.6, SPELL_CRIT = 6, SPELL_HIT = 6, MP5 = 2, DPS_RANGED = 5 },
    -- Shaman (hybrid default): levels as enhancement with a two-hander or a
    -- weapon and shield, casting on the side.
    SHAMAN  = { STR = 1.6, AGI = 1.0, STA = 0.9, INT = 0.8, SPI = 0.3, ARMOR = 0.03,
                AP = 1.0, SPELL_POWER = 0.6, HEALING = 0.3, CRIT = 9, HIT = 8, SPELL_CRIT = 3,
                MP5 = 1.5, BLOCK_VALUE = 0.2, DPS_MH = 12, DPS_OH = 0, DPS_RANGED = 0 },
    -- Mage: intellect and spell power, spirit for regen, stamina so a resist
    -- does not mean a corpse run; the wand fills the gaps.
    MAGE    = { INT = 1.0, SPI = 0.6, STA = 0.8, ARMOR = 0.005, SPELL_POWER = 1.2,
                SPELL_CRIT = 8, SPELL_HIT = 8, MP5 = 2, DPS_RANGED = 5 },
    -- Warlock: stamina feeds Life Tap and the drain-tank style, so it sits
    -- level with intellect.
    WARLOCK = { STA = 1.0, INT = 0.8, SPI = 0.5, ARMOR = 0.005, SPELL_POWER = 1.2,
                SPELL_CRIT = 6, SPELL_HIT = 8, MP5 = 1.5, DPS_RANGED = 5 },
    -- Druid (hybrid default): cat and bear damage comes from the form, not the
    -- weapon, so agility/strength lead and weapon DPS hardly counts; caster
    -- stats keep the healing between pulls going.
    DRUID   = { AGI = 1.4, STR = 1.4, STA = 0.9, INT = 0.8, SPI = 0.5, ARMOR = 0.03,
                AP = 1.0, SPELL_POWER = 0.7, HEALING = 0.4, CRIT = 8, SPELL_CRIT = 3,
                MP5 = 1.5, DODGE = 2, DPS_MH = 1, DPS_OH = 0, DPS_RANGED = 0 },
}
AutoGear.WEIGHTS = WEIGHTS

-- === WHAT EACH CLASS MAY WEAR (Classic rules) ============================
--
-- Item class 2 (weapon) subclasses: 0 axe1H 1 axe2H 2 bow 3 gun 4 mace1H
-- 5 mace2H 6 polearm 7 sword1H 8 sword2H 10 staff 13 fist 15 dagger
-- 16 thrown 18 crossbow 19 wand. Item class 4 (armour): 0 misc 1 cloth
-- 2 leather 3 mail 4 plate 6 shield 7 libram 8 idol 9 totem.
-- armor[sub] = level from which the type may be worn. best = {low, high, at}:
-- the type a class should WEAR (low below level `at`, high from it).
local function set(...)
    local t = {}
    for i = 1, select("#", ...) do t[select(i, ...)] = true end
    return t
end
local RULES = {
    WARRIOR = { oneHand = set(0, 4, 7, 13, 15), twoHand = set(1, 5, 6, 8, 10),
                ranged = set(2, 3, 16, 18), armor = { 1, 1, 1, 40 }, shield = true,
                best = { 3, 4, 40 } },
    PALADIN = { oneHand = set(0, 4, 7), twoHand = set(1, 5, 6, 8),
                armor = { 1, 1, 1, 40 }, shield = true, relic = 7, best = { 3, 4, 40 } },
    -- No thrown for a hunter: Auto Shot and every shot need a bow or gun.
    HUNTER  = { oneHand = set(0, 7, 13, 15), twoHand = set(1, 6, 8, 10),
                ranged = set(2, 3, 18), armor = { 1, 1, 40 }, best = { 2, 3, 40 } },
    ROGUE   = { oneHand = set(4, 7, 13, 15), twoHand = {}, ranged = set(2, 3, 16, 18),
                armor = { 1, 1 }, best = { 2, 2, 1 }, dualWieldDefault = true },
    PRIEST  = { oneHand = set(4, 15), twoHand = set(10), ranged = set(19),
                armor = { 1 }, best = { 1, 1, 1 } },
    SHAMAN  = { oneHand = set(0, 4, 13, 15), twoHand = set(1, 5, 10),
                armor = { 1, 1, 40 }, shield = true, relic = 9, best = { 2, 3, 40 } },
    MAGE    = { oneHand = set(7, 15), twoHand = set(10), ranged = set(19),
                armor = { 1 }, best = { 1, 1, 1 } },
    WARLOCK = { oneHand = set(7, 15), twoHand = set(10), ranged = set(19),
                armor = { 1 }, best = { 1, 1, 1 } },
    DRUID   = { oneHand = set(4, 13, 15), twoHand = set(5, 10),
                armor = { 1, 1 }, relic = 8, best = { 2, 2, 1 } },
}
AutoGear.RULES = RULES

-- equipLoc -> inventory slots it can go in.
local LOC_SLOTS = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 },
    INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 },
    INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 },
    INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 },
    INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16 },
    INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_WEAPONOFFHAND = { 17 },
    INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 }, INVTYPE_RANGED = { 18 },
    INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 }, INVTYPE_RELIC = { 18 },
}
AutoGear.LOC_SLOTS = LOC_SLOTS

-- The order slots are looked at: weapons first (the off hand is the known
-- death cause), then armour, then the paired slots.
AutoGear.SLOT_ORDER = { 16, 17, 18, 5, 7, 1, 3, 10, 8, 6, 9, 15, 2, 11, 12, 13, 14 }

-- === THE PURE CORE ========================================================
--
-- No client reads in this block; tools/test_auto_gear.lua runs all of it.

-- Raw GetItemStats keys -> our short names. Anything not listed is kept under
-- its stripped name and simply has no weight.
local STAT_ALIAS = {
    STRENGTH = "STR", AGILITY = "AGI", STAMINA = "STA", INTELLECT = "INT", SPIRIT = "SPI",
    RESISTANCE0_NAME = "ARMOR", ARMOR = "ARMOR", DAMAGE_PER_SECOND = "DPS",
    ATTACK_POWER = "AP", MELEE_ATTACK_POWER = "AP", RANGED_ATTACK_POWER = "RAP",
    SPELL_POWER = "SPELL_POWER", SPELL_DAMAGE_DONE = "SPELL_POWER",
    SPELL_HEALING_DONE = "HEALING",
    CRIT_RATING = "CRIT", CRIT_MELEE_RATING = "CRIT", CRIT_RANGED_RATING = "CRIT",
    HIT_RATING = "HIT", HIT_MELEE_RATING = "HIT", HIT_RANGED_RATING = "HIT",
    CRIT_SPELL_RATING = "SPELL_CRIT", HIT_SPELL_RATING = "SPELL_HIT",
    MANA_REGENERATION = "MP5", POWER_REGEN0 = "MP5",
    HEALTH_REGEN = "HP5", HEALTH_REGENERATION = "HP5",
    DEFENSE_SKILL_RATING = "DEFENSE", BLOCK_RATING = "BLOCK", BLOCK_VALUE = "BLOCK_VALUE",
    DODGE_RATING = "DODGE", PARRY_RATING = "PARRY",
}

function AutoGear.StatName(raw)
    if type(raw) ~= "string" then return nil end
    local k = raw:gsub("^ITEM_MOD_", ""):gsub("_SHORT$", "")
    return STAT_ALIAS[k] or k
end

-- A plain { RAW_KEY = number } table -> { SHORT = number }. nil in, nil out.
function AutoGear.NormalizeStats(raw)
    if type(raw) ~= "table" then return nil end
    local out = {}
    for k, v in pairs(raw) do
        local name = AutoGear.StatName(k)
        if name and type(v) == "number" then out[name] = (out[name] or 0) + v end
    end
    return out
end

-- Tooltip lines (array of strings) -> stats, English only. Used when
-- GetItemStats does not answer, and to fill a missing DPS / armour value.
local TIP_STATS = { Strength = "STR", Agility = "AGI", Stamina = "STA",
                    Intellect = "INT", Spirit = "SPI" }
function AutoGear.ParseTooltip(lines)
    if type(lines) ~= "table" then return nil end
    local out = {}
    for i = 1, #lines do
        local t = lines[i]
        if type(t) == "string" then
            t = t:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
            local n, word = t:match("^%+(%d+) (%a+)$")
            if n and TIP_STATS[word] then out[TIP_STATS[word]] = tonumber(n) end
            local a = t:match("^(%d+) Armor$")
            if a then out.ARMOR = tonumber(a) end
            local d = t:match("%(([%d%.]+) damage per second%)")
            if d then out.DPS = tonumber(d) end
            local ap = t:match("^Equip: %+(%d+) Attack Power")
                or t:match("^Equip: Increases attack power by (%d+)")
            if ap then out.AP = (out.AP or 0) + tonumber(ap) end
            local sp = t:match("^Equip: Increases damage and healing done by magical spells and effects by up to (%d+)")
            if sp then out.SPELL_POWER = (out.SPELL_POWER or 0) + tonumber(sp) end
            local cr = t:match("^Equip: Improves your chance to get a critical strike by (%d+)%%")
            if cr then out.CRIT = (out.CRIT or 0) + tonumber(cr) end
            local ht = t:match("^Equip: Improves your chance to hit by (%d+)%%")
            if ht then out.HIT = (out.HIT or 0) + tonumber(ht) end
        end
    end
    return out
end

-- Does a tooltip carry a RED line -- the client's own "you cannot use this"
-- (level, skill, class requirement, an armour or weapon type not trained)?
-- colours: array of { r, g, b } (either side of a line), line 1 (the name)
-- excluded by the caller. true / false; nil when no colour was readable.
function AutoGear.HasRedLine(colours)
    if type(colours) ~= "table" then return nil end
    local seen = false
    for i = 1, #colours do
        local c = colours[i]
        if type(c) == "table" and type(c.r) == "number" and type(c.g) == "number"
            and type(c.b) == "number" then
            seen = true
            if c.r > 0.9 and c.g < 0.25 and c.b < 0.25 then return true end
        end
    end
    if not seen then return nil end
    return false
end

-- Which ammunition a ranged weapon fires: bows and crossbows arrows, guns
-- bullets, anything else none.
function AutoGear.AmmoFamily(item)
    if type(item) ~= "table" or item.class ~= 2 then return nil end
    if item.sub == 2 or item.sub == 18 then return "arrow" end
    if item.sub == 3 then return "bullet" end
    return nil
end

-- The profile one character is scored with. opts: { dualWield = bool|nil,
-- daggerMode = "lock" | "soft" | nil }. nil for a class we have no rules for.
--   lock -- the rogue rotation's builder is Backstab: the main hand stays a dagger
--   soft -- builder unreadable: keep a worn dagger unless a weapon beats it by >15%
function AutoGear.Profile(classToken, level, opts)
    opts = opts or {}
    local r = RULES[classToken]
    local w = WEIGHTS[classToken]
    if not r or not w or type(level) ~= "number" then return nil end
    local best = (level >= r.best[3]) and r.best[2] or r.best[1]
    local dw = opts.dualWield
    if dw == nil then dw = r.dualWieldDefault and true or false end
    return {
        class = classToken, level = level, weights = w, rules = r,
        bestArmor = best, dualWield = dw and true or false,
        daggerMode = opts.daggerMode,
    }
end

-- Can this character wear it at all? true / false / nil (cannot tell).
-- item: { loc, class, sub, minLevel }
function AutoGear.CanUse(p, item)
    if type(p) ~= "table" or type(item) ~= "table" then return nil end
    if type(item.minLevel) ~= "number" then return nil end
    if item.minLevel > p.level then return false end
    local loc = item.loc
    if type(loc) ~= "string" then return nil end
    if not LOC_SLOTS[loc] then return false end
    local c, s, r = item.class, item.sub, p.rules
    if type(c) ~= "number" or type(s) ~= "number" then return nil end
    if c == 4 then
        if s == 0 then return true end
        if s >= 1 and s <= 4 then
            local from = r.armor[s]
            return (from ~= nil and p.level >= from) and true or false
        end
        if s == 6 then return r.shield and true or false end
        if s == 7 or s == 8 or s == 9 then return r.relic == s end
        return false
    end
    if c == 2 then
        if loc == "INVTYPE_2HWEAPON" then return r.twoHand[s] and true or false end
        if loc == "INVTYPE_RANGED" or loc == "INVTYPE_RANGEDRIGHT" or loc == "INVTYPE_THROWN" then
            return (r.ranged and r.ranged[s]) and true or false
        end
        return r.oneHand[s] and true or false
    end
    return false
end

-- The slots this character could put it in (dual wield decides the off hand).
function AutoGear.SlotsFor(p, item)
    local base = item and LOC_SLOTS[item.loc]
    if not base then return {} end
    local out = {}
    for i = 1, #base do
        local s = base[i]
        local ok = true
        if s == 17 and (item.loc == "INVTYPE_WEAPON" or item.loc == "INVTYPE_WEAPONOFFHAND") then
            ok = p.dualWield
        end
        if ok then out[#out + 1] = s end
    end
    return out
end

local function dpsWeight(p, slot)
    local w = p.weights
    if slot == 16 then return w.DPS_MH or 0 end
    if slot == 17 then return w.DPS_OH or 0 end
    if slot == 18 then return w.DPS_RANGED or 0 end
    return 0
end

-- The item's score in that slot, or nil when it cannot be judged.
function AutoGear.Score(p, item, slot)
    if type(item) ~= "table" or type(item.stats) ~= "table" then return nil end
    local w = p.weights
    local s = 0
    for k, v in pairs(item.stats) do
        if k ~= "DPS" then s = s + (w[k] or 0) * v end
    end
    local dw = dpsWeight(p, slot)
    if item.class == 2 and dw > 0 then
        -- A weapon whose DPS cannot be read cannot be compared by a class that
        -- lives off its weapon.
        if type(item.stats.DPS) ~= "number" then return nil end
        s = s + dw * item.stats.DPS
    end
    -- Wear the class's best armour type: a tier below it counts for less.
    if item.class == 4 and type(item.sub) == "number" and item.sub >= 1 and item.sub <= 4
        and item.loc ~= "INVTYPE_CLOAK" and item.sub < p.bestArmor then
        s = s * (K.ARMOR_STEP ^ (p.bestArmor - item.sub))
    end
    return s
end

-- The one tie band: a fraction of the LARGER of the two scores, so "clearly
-- better" and "about equal" are the same test seen from either side.
local function bandOf(a, b)
    local band = math.max(math.abs(a), math.abs(b)) * K.TIE_BAND
    -- The floor is for stat noise on real scores; on a tiny score (an
    -- armour-only starter piece scores 0.2-0.6) it would swallow every
    -- difference, so it never exceeds a fraction of the larger score.
    local floor = math.min(K.TIE_MIN, math.max(math.abs(a), math.abs(b)) * K.TIE_FLOOR_FRAC)
    if band < floor then band = floor end
    return band
end
AutoGear._bandOf = bandOf

-- Does a candidate (score cs, item level ci) beat the worn one (us, ui)?
-- Clearly better -> yes. Within the band -> the higher item level wins.
function AutoGear.Better(cs, ci, us, ui)
    if type(cs) ~= "number" or type(us) ~= "number" then return false end
    local band = bandOf(cs, us)
    if cs > us + band then return true end
    if math.abs(cs - us) <= band and type(ci) == "number" and type(ui) == "number"
        and ci > ui then
        return true
    end
    return false
end

-- Strictly better by more than the band, item level ignored. Used to switch
-- between a two-hander and a main + off hand pair, where the two sides are
-- built from several items and an item-level tie-break would have no single
-- level to compare.
local function clearlyBetter(a, b) return a > b + bandOf(a, b) end

local function isDagger(item) return item and item.class == 2 and item.sub == 15 end
local function is2H(item) return item and item.loc == "INVTYPE_2HWEAPON" end

-- Score of what is worn in a slot: number, 0 for a confirmed-empty slot, nil
-- for unknown. A worn item is ALSO unknown -- left alone -- when the class
-- rules do not cover it (a fishing pole, anything CanUse does not say true
-- to) or a guide step put it on a moment ago (opts.held).
local function wornScore(p, equipped, slot, opts)
    local e = equipped[slot]
    if type(e) ~= "table" then return nil end
    if e.state == "empty" then return 0, nil end
    if e.state ~= "item" or type(e.item) ~= "table" then return nil end
    if opts and opts.held and opts.held[e.item.id] then return nil end
    if AutoGear.CanUse(p, e.item) ~= true then return nil end
    local s = AutoGear.Score(p, e.item, slot)
    if s == nil then return nil end
    return s, e.item.ilvl
end
AutoGear._wornScore = wornScore

local function sigOf(it) return it.sig or it.id end

-- Bag items usable in `slot`, each with its score there. exclude: a key not
-- to return. opts:
--   allowBoE   bool      -- the setting
--   bad        set       -- given up on (by sig, else id)
--   alwaysSell fn(id)    -- true = on the Always Sell list, never equipped
--   ammo       set       -- ammo families in the bags ("arrow" / "bullet")
--   wornAmmo   string    -- the family the worn ranged weapon fires
local function candidatesFor(p, bags, slot, opts, exclude)
    local out = {}
    for i = 1, #bags do
        local it = bags[i]
        local ok = it.key ~= exclude
            and not (opts.bad and opts.bad[sigOf(it)])
            and it.restricted ~= true
            and AutoGear.CanUse(p, it) == true
        if ok and it.boe ~= false then
            -- BoE (or unknown): only with the setting on, and never an epic.
            ok = opts.allowBoE and it.boe == true and type(it.quality) == "number"
                and it.quality < K.EPIC
        end
        if ok and opts.alwaysSell and opts.alwaysSell(it.id) then ok = false end
        if ok and slot == 18 then
            -- A bow for a gun user with no arrows in the bags fires nothing.
            local fam = AutoGear.AmmoFamily(it)
            if fam and fam ~= opts.wornAmmo and not (opts.ammo and opts.ammo[fam]) then
                ok = false
            end
        end
        if ok then
            local fits = false
            local slots = AutoGear.SlotsFor(p, it)
            for j = 1, #slots do if slots[j] == slot then fits = true end end
            if fits then
                local s = AutoGear.Score(p, it, slot)
                if s ~= nil then out[#out + 1] = { item = it, score = s } end
            end
        end
    end
    -- Deterministic: best score, then item level, then lower id, then key.
    table.sort(out, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        local ai, bi = a.item.ilvl or 0, b.item.ilvl or 0
        if ai ~= bi then return ai > bi end
        if a.item.id ~= b.item.id then return a.item.id < b.item.id end
        return tostring(a.item.key) < tostring(b.item.key)
    end)
    return out
end
AutoGear._candidatesFor = candidatesFor

-- The rogue dagger rule on one main-hand candidate. curMH is the worn score.
local function daggerAllows(p, wornIsDagger, curMH, c)
    if p.daggerMode == "lock" then return isDagger(c.item) and true or false end
    if p.daggerMode == "soft" and wornIsDagger and not isDagger(c.item) then
        return curMH < K.DAGGER_SOFT * c.score
    end
    return true
end

-- === THE MAIN HAND ========================================================
--
-- Two SETUPS compete: a two-hander, or a one-hander plus the best off hand.
-- Each side is valued at its best -- over the worn items AND the bags -- so the
-- number for "the pair" is the same before and after a switch. That is what
-- stops 2H <-> 1H+OH flip-flopping: a switch needs to win by more than the
-- band, and the way back would need the same two numbers to win the other way.
local function planMainHand(p, equipped, bags, opts)
    local mh, oh = equipped[16], equipped[17]
    if type(mh) ~= "table" or type(oh) ~= "table" then return nil end
    local mhEmpty = mh.state == "empty"
    local curMH, curI = wornScore(p, equipped, 16, opts)
    if curMH == nil then return nil end
    local worn2H = (not mhEmpty) and is2H(mh.item)
    local wornDagger = (not mhEmpty) and isDagger(mh.item)

    -- The worn off hand as part of a pair: under a two-hander it is empty and
    -- adds nothing. Unknown -> the pair cannot be valued.
    local wornOH
    if worn2H then wornOH = 0 else wornOH = wornScore(p, equipped, 17, opts) end
    local ohCands = candidatesFor(p, bags, 17, opts)
    local function bestOH(excludeKey)
        local b = wornOH or 0
        for i = 1, #ohCands do
            if ohCands[i].item.key ~= excludeKey then
                if ohCands[i].score > b then b = ohCands[i].score end
                break
            end
        end
        return b
    end

    local all = candidatesFor(p, bags, 16, opts)
    local ones, twos = {}, {}
    for i = 1, #all do
        local c = all[i]
        if daggerAllows(p, wornDagger, curMH, c) then
            if is2H(c.item) then twos[#twos + 1] = c else ones[#ones + 1] = c end
        end
    end

    -- Same kind of weapon only, when the off hand cannot be read.
    if wornOH == nil then
        local list = worn2H and twos or ones
        local c = list[1]
        if c and (mhEmpty or AutoGear.Better(c.score, c.item.ilvl, curMH, curI)) then
            return { item = c.item, slot = 16, why = ("main hand: %.1f over %.1f"):format(c.score, curMH) }
        end
        return nil
    end

    -- Best pair (worn one-hander or a bag one) and best two-hander.
    local best1, best1Item
    if not mhEmpty and not worn2H then best1 = curMH + bestOH(nil) end
    for i = 1, #ones do
        local v = ones[i].score + bestOH(ones[i].item.key)
        if best1 == nil or v > best1 then best1, best1Item = v, ones[i].item end
    end
    local best2, best2Item
    if worn2H then best2 = curMH end
    if twos[1] and (best2 == nil or twos[1].score > best2) then
        best2, best2Item = twos[1].score, twos[1].item
    end

    -- A rogue locked to daggers whose main hand is not one: the best dagger.
    if p.daggerMode == "lock" and not wornDagger and ones[1] then
        return { item = ones[1].item, slot = 16, why = "main hand: dagger for Backstab" }
    end

    if mhEmpty then
        if best2Item and (best1 == nil or best2 > best1) then
            return { item = best2Item, slot = 16, why = ("main hand (empty): two-hander %.1f"):format(best2) }
        end
        if best1Item then
            return { item = best1Item, slot = 16, why = ("main hand (empty): %.1f"):format(best1) }
        end
        return nil
    end

    if worn2H then
        if best1Item and clearlyBetter(best1, curMH) then
            return { item = best1Item, slot = 16,
                     why = ("main hand: one-hander + off hand %.1f over two-hander %.1f"):format(best1, curMH) }
        end
        local c = twos[1]
        if c and AutoGear.Better(c.score, c.item.ilvl, curMH, curI) then
            return { item = c.item, slot = 16, why = ("main hand: %.1f over %.1f"):format(c.score, curMH) }
        end
        return nil
    end

    -- A one-hander is worn.
    if best2Item and clearlyBetter(best2, best1) then
        return { item = best2Item, slot = 16,
                 why = ("main hand: two-hander %.1f over the pair %.1f"):format(best2, best1) }
    end
    local c = ones[1]
    if c and AutoGear.Better(c.score, c.item.ilvl, curMH, curI) then
        return { item = c.item, slot = 16, why = ("main hand: %.1f over %.1f"):format(c.score, curMH) }
    end
    return nil
end

local function planSingle(p, equipped, bags, opts, slot)
    local cur, curI = wornScore(p, equipped, slot, opts)
    if cur == nil then return nil end
    local e = equipped[slot]
    if slot == 17 then
        -- Never put anything in the off hand under a two-hander (the client
        -- would take the two-hander off), and not when the main hand is unread
        -- or not ours to judge.
        local mh = equipped[16]
        if type(mh) ~= "table" or wornScore(p, equipped, 16, opts) == nil then return nil end
        if mh.state == "item" and is2H(mh.item) then return nil end
    end
    -- Trinkets are mostly on-use effects the stat table does not show: only
    -- ever fill an EMPTY trinket slot, never swap one.
    if (slot == 13 or slot == 14) and e.state ~= "empty" then return nil end
    local c = candidatesFor(p, bags, slot, opts)[1]
    if not c then return nil end
    if e.state == "empty" or AutoGear.Better(c.score, c.item.ilvl, cur, curI) then
        return { item = c.item, slot = slot,
                 why = ("slot %d: %.1f over %.1f%s"):format(slot, c.score, cur,
                    e.state == "empty" and " (empty)" or "") }
    end
    return nil
end

-- Rings and trinkets: the candidate is weighed against the WEAKER of the two,
-- and an empty one is filled first.
local function planPair(p, equipped, bags, opts, a, b)
    local ea, eb = equipped[a], equipped[b]
    if type(ea) ~= "table" or type(eb) ~= "table" then return nil end
    if ea.state == "empty" then return planSingle(p, equipped, bags, opts, a) end
    if eb.state == "empty" then return planSingle(p, equipped, bags, opts, b) end
    local sa = wornScore(p, equipped, a, opts)
    local sb = wornScore(p, equipped, b, opts)
    if sa == nil or sb == nil then return nil end
    local weak = (sb < sa) and b or a
    return planSingle(p, equipped, bags, opts, weak)
end

-- The one equip to make now, or nil.
-- equipped[slot] = { state = "empty" } | { state = "item", item = <item> } |
--                  { state = "unknown" } (or absent)
-- bags = array of items { key, id, sig, loc, class, sub, minLevel, ilvl,
--                         quality, stats, boe, restricted }
-- opts: see candidatesFor, plus held = { [id] = true }
function AutoGear.PlanEquip(p, equipped, bags, opts)
    if type(p) ~= "table" or type(equipped) ~= "table" or type(bags) ~= "table" then return nil end
    opts = opts or {}
    if opts.wornAmmo == nil then
        local r = equipped[18]
        if type(r) == "table" and r.state == "item" then opts.wornAmmo = AutoGear.AmmoFamily(r.item) end
    end
    local done = {}
    for _, slot in ipairs(AutoGear.SLOT_ORDER) do
        if not done[slot] then
            local plan
            if slot == 16 then
                plan = planMainHand(p, equipped, bags, opts)
            elseif slot == 11 or slot == 12 then
                done[11], done[12] = true, true
                plan = planPair(p, equipped, bags, opts, 11, 12)
            elseif slot == 13 or slot == 14 then
                done[13], done[14] = true, true
                plan = planPair(p, equipped, bags, opts, 13, 14)
            else
                plan = planSingle(p, equipped, bags, opts, slot)
            end
            if plan then return plan end
        end
    end
    return nil
end

-- How much a candidate would add over what it replaces.
-- Returns gain, unknown: gain is the best improvement (nil = no slot it would
-- improve); unknown is true when a slot it could go in, or the item itself,
-- could not be scored -- "cannot tell", which is not "no gain".
local function gainOf(p, equipped, item)
    local best, unknown = nil, false
    local slots = AutoGear.SlotsFor(p, item)
    for i = 1, #slots do
        local slot = slots[i]
        local cs = AutoGear.Score(p, item, slot)
        local us, ui
        local applies = true
        if cs == nil then
            unknown = true
            applies = false
        elseif slot == 11 or slot == 12 or slot == 13 or slot == 14 then
            local a, b = (slot <= 12) and 11 or 13, (slot <= 12) and 12 or 14
            local sa, ia = wornScore(p, equipped, a)
            local sb, ib = wornScore(p, equipped, b)
            if sa ~= nil and sb ~= nil then
                if sb < sa then us, ui = sb, ib else us, ui = sa, ia end
            end
        elseif slot == 16 and is2H(item) then
            local mh, mi = wornScore(p, equipped, 16)
            local e = equipped[16]
            if mh ~= nil and e and e.state == "item" and is2H(e.item) then
                us, ui = mh, mi
            elseif mh ~= nil then
                local oh = wornScore(p, equipped, 17)
                if oh ~= nil then us, ui = mh + oh, mi end
            end
        elseif slot == 17 then
            local e = equipped[16]
            if type(e) ~= "table" or (e.state ~= "empty" and e.state ~= "item") then
                us = nil                         -- main hand unread: unknown
            elseif e.state == "item" and is2H(e.item) then
                applies = false                  -- not an off-hand candidate now
            else
                us, ui = wornScore(p, equipped, 17)
            end
        else
            us, ui = wornScore(p, equipped, slot)
        end
        if applies then
            if us == nil then
                unknown = true
            elseif AutoGear.Better(cs, item.ilvl, us, ui) then
                local g = cs - us
                if best == nil or g > best then best = g end
            end
        end
    end
    return best, unknown
end
AutoGear._gainOf = gainOf

-- Quest reward choice. choices[i] = { item = <item>|nil, usable = bool|nil }
-- (usable is the game's own "can this character equip it" answer).
-- Returns index, why -- or nil for "no opinion", the caller's own policy then
-- deciding. No opinion whenever anything that could change the answer is
-- unread: no profile, a choice without facts, gear without stats, a usable
-- answer that did not read, or a usable piece of gear whose gain cannot be
-- told (an unread worn slot). Ranking the readable ones would quietly rank the
-- unread one last -- on a press that cannot be undone.
function AutoGear.PickQuestReward(p, equipped, choices)
    if type(p) ~= "table" then return nil end
    if type(choices) ~= "table" or #choices == 0 then return nil end
    for i = 1, #choices do
        local ch = choices[i]
        local it = ch and ch.item
        if type(it) ~= "table" then return nil end
        if LOC_SLOTS[it.loc] then
            if type(it.stats) ~= "table" then return nil end
            if ch.usable == nil then return nil end
        end
    end
    local bestI, bestG, bestL
    local sellI, sellV
    for i = 1, #choices do
        local ch = choices[i]
        local it = ch.item
        if LOC_SLOTS[it.loc] and ch.usable == true then
            local can = AutoGear.CanUse(p, it)
            if can == nil then return nil end
            if can == true then
                local g, unknown = gainOf(p, equipped or {}, it)
                if unknown then return nil end
                if g ~= nil then
                    local l = it.ilvl or 0
                    if bestG == nil or g > bestG or (g == bestG and l > bestL) then
                        bestI, bestG, bestL = i, g, l
                    end
                end
            end
        end
        if type(it.sell) == "number" and (sellV == nil or it.sell > sellV) then
            sellI, sellV = i, it.sell
        end
    end
    if bestI then return bestI, ("upgrade, +%.1f"):format(bestG) end
    if sellI then return sellI, ("no upgrade, best vendor value %dc"):format(sellV) end
    return nil
end

-- === LIVE READS ===========================================================

local function unwrap(v)
    if AA.Unwrap then return AA.Unwrap(v) end
    return v
end
local function unwrapNum(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return type(v) == "number" and v or nil
end
local function safeBool(default, fn, ...)
    if AA.SafeBool then return AA.SafeBool(default, fn, ...) end
    local ok, v = pcall(fn, ...)
    if not ok then return default end
    return v and true or false
end
local function nowT()
    local t
    pcall(function() t = unwrapNum(GetTime()) end)
    return t or 0
end

-- Tooltip of a link as an array of left-hand strings, or nil.
local function linkTooltip(link)
    local lines
    pcall(function()
        local T = C_TooltipInfo
        if not (T and T.GetHyperlink) then return end
        local data = T.GetHyperlink(link)
        if type(data) ~= "table" or type(data.lines) ~= "table" then return end
        local out = {}
        for _, ln in ipairs(data.lines) do
            local t = unwrap(ln.leftText)
            if type(t) == "string" then out[#out + 1] = t end
        end
        lines = out
    end)
    return lines
end

-- The item string of a link ("item:1234:0:..."): what tells two items of one
-- id apart (random suffix, enchant). Compared, never parsed further.
function AutoGear.SigOf(link)
    if type(link) ~= "string" then return nil end
    return link:match("item:[%-%d:]+")
end

local function rawStats(link)
    local t
    pcall(function()
        local P = AA.Engine and AA.Engine.protected
        local fn = (P and P.GetItemStats)
            or (C_Item and C_Item.GetItemStats) or GetItemStats
        if not fn then return end
        local r = fn(link)
        if type(r) ~= "table" then return end
        local plain = {}
        for k, v in pairs(r) do
            local key, val = unwrap(k), unwrapNum(v)
            if type(key) == "string" and type(val) == "number" then plain[key] = val end
        end
        t = plain
    end)
    return t
end

-- Item facts by link, cached (a link names one item, enchants included).
-- Returns nil while the client has not loaded the item yet.
local factCache, factCount = {}, 0
AutoGear._factCache = factCache

local function remember(link, it)
    factCount = factCount + 1
    if factCount > 2000 then   -- a long session: start over rather than grow
        for k in pairs(factCache) do factCache[k] = nil end
        factCount = 1
    end
    factCache[link] = it
end

function AutoGear:ItemFacts(link)
    if type(link) ~= "string" then return nil end
    local c = factCache[link]
    if c then return c end
    local id = tonumber(link:match("item:(%d+)"))
    if not id then return nil end
    local CI = C_Item
    local cached = false
    pcall(function() cached = unwrap(CI.IsItemDataCachedByID(id)) == true end)
    if not cached then
        pcall(function() CI.RequestLoadItemDataByID(id) end)
        return nil
    end
    local it = { id = id, link = link, sig = AutoGear.SigOf(link) }
    local ok = pcall(function()
        local fn = CI.GetItemInfo or GetItemInfo
        local r = { fn(link) }
        it.quality = unwrapNum(r[3])
        it.ilvl, it.minLevel = unwrapNum(r[4]), unwrapNum(r[5])
        local loc = unwrap(r[9])
        if type(loc) == "string" then it.loc = loc end
        it.sell = unwrapNum(r[11])
        it.class, it.sub = unwrapNum(r[12]), unwrapNum(r[13])
    end)
    if not ok or not it.loc then return nil end
    if not LOC_SLOTS[it.loc] then
        remember(link, it)   -- not gear: remembered so it is not re-read
        return it
    end
    local stats = AutoGear.NormalizeStats(rawStats(link))
    -- A weapon without DPS, or a piece of armour without armour, is a read that
    -- did not finish: ask the tooltip for the missing part.
    local needDps = it.class == 2 and not (stats and stats.DPS)
    local needArmor = it.class == 4 and it.sub and ((it.sub >= 1 and it.sub <= 4) or it.sub == 6)
        and not (stats and stats.ARMOR)
    if stats == nil or needDps or needArmor then
        local tip = AutoGear.ParseTooltip(linkTooltip(link))
        if tip then
            if stats == nil then stats = tip
            else
                if needDps then stats.DPS = tip.DPS end
                if needArmor then stats.ARMOR = tip.ARMOR end
            end
        end
        if stats and ((it.class == 2 and not stats.DPS) or (needArmor and not stats.ARMOR)) then
            stats = nil   -- still incomplete: a question, not a zero
        end
    end
    it.stats = stats
    if stats then remember(link, it) end
    return it
end

local function slotId(slot)
    local id
    pcall(function() id = unwrapNum(GetInventoryItemID("player", slot)) end)
    return id
end
local function slotLink(slot)
    local l
    pcall(function()
        local v = unwrap(GetInventoryItemLink("player", slot))
        if type(v) == "string" then l = v end
    end)
    return l
end

-- Positive evidence that a slot is empty: no id, no link, and the client's
-- own item-exists answer (or, without one, other slots reading fine).
local function slotEmpty(slot, othersReadable)
    if slotId(slot) or slotLink(slot) then return false end
    local exists
    pcall(function()
        local IL = ItemLocation
        if not (IL and IL.CreateFromEquipmentSlot) then return end
        local loc = IL:CreateFromEquipmentSlot(slot)
        exists = safeBool(nil, C_Item.DoesItemExist, loc)
    end)
    if exists == false then return true end
    if exists == nil and othersReadable then return true end
    return nil
end

function AutoGear:_equipped()
    local out, anyRead = {}, false
    for _, slot in ipairs(AutoGear.SLOT_ORDER) do
        local link = slotLink(slot)
        if link then
            anyRead = true
            local it = self:ItemFacts(link)
            out[slot] = it and { state = "item", item = it } or { state = "unknown" }
        end
    end
    for _, slot in ipairs(AutoGear.SLOT_ORDER) do
        if not out[slot] then
            out[slot] = slotEmpty(slot, anyRead) and { state = "empty" } or { state = "unknown" }
        end
    end
    return out
end

local function hasBindLine(lines)
    if AA.BagKeeper and AA.BagKeeper._hasBindLine then return AA.BagKeeper._hasBindLine(lines) end
    local w = ITEM_BIND_ON_EQUIP or "Binds when equipped"
    for _, t in ipairs(lines) do if t:find(w, 1, true) then return true end end
    return false
end

-- One read of a bag item's tooltip: its left-hand texts, and the colours of
-- every non-empty text after the name line (for the red-requirement test).
local function bagTip(bag, slot)
    local lines, colours
    pcall(function()
        local data = C_TooltipInfo.GetBagItem(bag, slot)
        if type(data) ~= "table" or type(data.lines) ~= "table" then return end
        local L, C = {}, {}
        for i, ln in ipairs(data.lines) do
            local t = unwrap(ln.leftText)
            if type(t) == "string" then L[#L + 1] = t end
            if i > 1 then
                for _, side in ipairs({ { ln.leftText, ln.leftColor }, { ln.rightText, ln.rightColor } }) do
                    local txt, col = unwrap(side[1]), side[2]
                    if type(txt) == "string" and txt ~= "" and type(col) == "table" then
                        C[#C + 1] = { r = unwrapNum(col.r), g = unwrapNum(col.g), b = unwrapNum(col.b) }
                    end
                end
            end
        end
        lines, colours = L, C
    end)
    return lines, colours
end

-- Bind state and red-line verdict of one bag item, cached per position + item
-- + character level (a level-up clears a "Requires Level" line).
--   boe        true = unbound BoE, false = no popup will come, nil = cannot tell
--   restricted true = a red requirement line, false = none, nil = cannot tell
function AutoGear:_bagVerdict(info, it, level, t)
    local v = self._tip[it.key]
    if v and v.sig == it.sig and v.level == level and (t - v.at) < K.TIP_TTL then
        return v.boe, v.restricted
    end
    local lines, colours = bagTip(it.bag, it.slot)
    local boe
    if safeBool(nil, function() return info.isBound end) == true then
        boe = false
    elseif lines then
        boe = hasBindLine(lines)
    end
    -- THE TOOLTIP IS UNREADABLE ON FOREVER (C_TooltipInfo.GetBagItem throws "unable to find
    -- mixin or metatable (ColorMixin)", measured 2026-11-21), so every unbound item read
    -- boe = nil and the planner refused it: no white or grey drop was ever worn (#90).
    -- GetItemInfo's bindType answers it (measured: Feet of the Lynx 2, Worn Dagger 0,
    -- quest rewards 1). Only BoE (2) asks for a bind confirmation on equip; none (0),
    -- BoP (1) and bind-on-use (3) do not. Anything else stays a question.
    if boe == nil then
        pcall(function()
            local r = { (C_Item and C_Item.GetItemInfo or GetItemInfo)(unwrap(info.hyperlink) or unwrapNum(info.itemID)) }
            local bt = unwrapNum(r[14])
            if bt == 2 then boe = true elseif bt == 0 or bt == 1 or bt == 3 then boe = false end
        end)
    end
    local restricted = AutoGear.HasRedLine(colours)
    -- NOT C_Item.IsUsableItem (issue #90). It answers whether an item has a "Use:" the
    -- character can fire, not whether it can be worn: MEASURED 2026-11-21 on Forever
    -- 1.60.1.71037 it is false for Squire's Pants, Squire's Boots and Battleworn Hammer
    -- while the paladin was WEARING them. Read as "restricted" it threw out every bag
    -- item and AutoGear equipped nothing on any class. A proficiency refusal the tooltip
    -- misses ("Fightin' Fish" on a rogue) is caught by the outcome check and the
    -- two-strike give-up in the equip step.
    self._tip[it.key] = { sig = it.sig, level = level, at = t, boe = boe, restricted = restricted }
    return boe, restricted
end

-- Equippable bag items (with stats) and the ammo families the bags hold.
function AutoGear:_bagItems(level, t)
    local out, ammo = {}, {}
    local C = C_Container
    local nb = unwrapNum(NUM_BAG_SLOTS) or 4
    for bag = 0, nb do
        local n
        pcall(function() n = unwrapNum(C.GetContainerNumSlots(bag)) end)
        for slot = 1, n or 0 do
            local info
            pcall(function() info = C.GetContainerItemInfo(bag, slot) end)
            if type(info) == "table" then
                local link = unwrap(info.hyperlink)
                local f = type(link) == "string" and self:ItemFacts(link) or nil
                if f and f.class == 6 then
                    if f.sub == 2 then ammo.arrow = true elseif f.sub == 3 then ammo.bullet = true end
                elseif f and f.stats and LOC_SLOTS[f.loc] then
                    local it = {}
                    for k, v in pairs(f) do it[k] = v end
                    it.key, it.bag, it.slot = bag .. ":" .. slot, bag, slot
                    it.boe, it.restricted = self:_bagVerdict(info, it, level, t)
                    out[#out + 1] = it
                end
            end
        end
    end
    return out, ammo
end

-- The rogue rotation's builder: "backstab" locks the main hand to daggers; any
-- other readable choice leaves it free; unreadable (rotation not loaded, value
-- not a string) is the soft rule.
AutoGear.ROGUE_NS = "Rogue Levelling (Classic)"
local function rogueDaggerMode()
    local v
    pcall(function()
        local s = AA.UI and AA.UI.Settings and AA.UI:Settings(AutoGear.ROGUE_NS)
        if type(s) == "table" then v = s.rgc_builder end
    end)
    if v == "backstab" then return "lock" end
    if type(v) == "string" then return nil end
    return "soft"
end

function AutoGear:_profile()
    local cls, lvl
    pcall(function()
        local _, t = UnitClass("player")
        cls = unwrap(t)
        lvl = unwrapNum(UnitLevel("player"))
    end)
    if type(cls) ~= "string" then return nil end
    local dw
    if type(CanDualWield) == "function" then
        local ok, v = pcall(CanDualWield)
        if ok and v ~= nil then dw = safeBool(nil, function() return v end) end
    end
    return AutoGear.Profile(cls, lvl, { dualWield = dw,
        daggerMode = (cls == "ROGUE") and rogueDaggerMode() or nil })
end

-- Nothing while shapeshifted (druid/shaman) -- see the header. Unreadable
-- form for those classes = wait.
local function formBlocks(cls)
    if cls ~= "DRUID" and cls ~= "SHAMAN" then return false end
    local f
    pcall(function() f = unwrapNum(GetShapeshiftForm()) end)
    if f == nil then return true end
    return f > 0
end

-- The Fishing script owns the main hand (the pole) -- hands off entirely.
local function fishingActive()
    local SM = AA.ScriptManager
    if not (SM and SM.GetActive) then return false end
    local ok, act = pcall(SM.GetActive, SM)
    return ok and type(act) == "table" and type(act.slug) == "string"
        and act.slug:find("^fishing") ~= nil
end

local function call(fn, ...)
    if type(Host.Unlock) ~= "function" then
        AA.Log:Debug(LOG, "Host.Unlock unavailable; protected call refused.")
        return nil
    end
    return Host.Unlock(fn, ...)
end

-- === THE BIND POPUP =======================================================

local BIND_POPUPS = { "EQUIP_BIND", "EQUIP_BIND_TRADEABLE", "EQUIP_BIND_REFUNDABLE" }

-- Is this bind popup about the item WE are equipping? true / false / nil.
-- Evidence, in order: a link the popup carries (itemLink, a link in data2, or
-- an ItemLocation in data) compared by item string; else the bag slot we took
-- the item from reading LOCKED and still holding our item -- the client locks
-- the item while the bind question is open. Nothing readable -> nil.
function AutoGear:_popupIsOurs(f, p)
    local link
    pcall(function()
        local l = unwrap(f.itemLink)
        if type(l) ~= "string" then
            local d2 = unwrap(f.data2)
            if type(d2) == "string" then l = d2 end
        end
        if type(l) ~= "string" and type(f.data) == "table" and C_Item and C_Item.GetItemLink then
            l = unwrap(C_Item.GetItemLink(f.data))
        end
        if type(l) == "string" and l:find("item:", 1, true) then link = l end
    end)
    if link then return AutoGear.SigOf(link) == p.sig end
    if p.bag and p.bslot then
        local info
        pcall(function() info = C_Container.GetContainerItemInfo(p.bag, p.bslot) end)
        if type(info) == "table" then
            local locked = safeBool(nil, function() return info.isLocked end)
            local l = unwrap(info.hyperlink)
            if locked == true and type(l) == "string" and AutoGear.SigOf(l) == p.sig then
                return true
            end
        end
    end
    return nil
end

function AutoGear:_answerBindPopup()
    local p = self._pending
    if not p then return end
    pcall(function()
        local find = StaticPopup_FindVisible
        if type(find) ~= "function" then return end
        for _, which in ipairs(BIND_POPUPS) do
            local f = find(which)
            if f then
                local data = unwrapNum(f.data) or 0
                -- Accept ONLY a popup shown to be about our item, with the
                -- setting on. Not ours, or cannot tell: cancel -- binding the
                -- wrong item cannot be undone, a cancelled equip can be retried.
                local accept = p.allowBoE and self:_popupIsOurs(f, p) == true
                local fn = accept and Host.EquipPendingItem or Host.CancelPendingEquip
                if type(fn) == "function" then call(fn, data) end
                -- StaticPopup_Hide runs Blizzard's popup OnHide/OnCancel
                -- chain; called bare from our tainted code it taints the
                -- popup system. Through Unlock (refused when absent), raw
                -- function, never a bare fallback.
                if type(Host.StaticPopup_Hide) == "function" then
                    pcall(call, Host.StaticPopup_Hide, which)
                end
                AA.Log:Info(LOG, "%s the bind-on-equip prompt for %s.",
                    accept and "accepted" or "cancelled", tostring(p.link or p.id))
                return
            end
        end
    end)
end

-- === TICK =================================================================

function AutoGear:Reset()
    self._pending   = nil
    self._fails     = {}
    self._bad       = {}
    self._holds     = {}
    self._tip       = {}
    self._lastScan  = 0
    self._lastEquip = 0
end
AutoGear:Reset()

-- A guide step equipped this item: leave it on for K.HOLD seconds whatever the
-- stats say (called by quest_engine's `.equip` step).
function AutoGear:Hold(itemId)
    itemId = tonumber(itemId)
    if itemId then self._holds[itemId] = nowT() + K.HOLD end
end

function AutoGear:_held(t)
    local out = {}
    for id, untilT in pairs(self._holds) do
        if t < untilT then out[id] = true else self._holds[id] = nil end
    end
    return out
end

-- Put a bag item into an inventory slot BY ITS BAG POSITION.
function AutoGear:_equip(it, slot)
    local C = Host.C_Container
    local pick, put = C and C.PickupContainerItem, Host.EquipCursorItem
    if type(pick) == "function" and type(put) == "function" and it.bag and it.slot then
        pcall(call, pick, it.bag, it.slot)
        pcall(call, put, slot)
        self:_answerBindPopup()
    else
        pcall(function() AA.Equipping:EquipItem(it.id, slot) end)
        self:_answerBindPopup()
    end
    -- Never leave an item on the cursor: the next click would drop it. ALWAYS,
    -- not "when the cursor reads full" -- an unreadable cursor is a question,
    -- and ClearCursor on an empty one does nothing.
    if type(Host.ClearCursor) == "function" then pcall(call, Host.ClearCursor) end
end

function AutoGear:_judgePending(t)
    local p = self._pending
    if not p then return false end
    local link = slotLink(p.slot)
    local landed
    if p.sig then landed = AutoGear.SigOf(link) == p.sig else landed = slotId(p.slot) == p.id end
    if landed then
        AA.Log:Info(LOG, "Equipped %s in slot %d (%s).", tostring(p.link or p.id), p.slot, p.why)
        self._pending = nil
        self._fails[p.sig or p.id] = nil
        return true
    end
    self:_answerBindPopup()
    if t - p.at < K.CONFIRM then return true end
    self._pending = nil
    local key = p.sig or p.id
    self._fails[key] = (self._fails[key] or 0) + 1
    if self._fails[key] >= K.MAX_FAILS and not self._bad[key] then
        self._bad[key] = true
        AA.Log:Warn(LOG, "%s would not go into slot %d after %d tries, leaving it alone "
            .. "for this session.", tostring(p.link or p.id), p.slot, K.MAX_FAILS)
    end
    return false
end

function AutoGear:update()
    if AA.running ~= true then return end
    if not cfg("auto_equip_upgrades") then return end
    local t = nowT()
    if self:_judgePending(t) then return end
    if t - self._lastScan < K.SCAN_GAP then return end
    self._lastScan = t
    if fishingActive() then return end

    local BK = AA.BagKeeper
    if not (BK and BK._ctx and BK.Gate) then return end
    local ctx = BK:_ctx(K.EQUIP_GAP, nil)
    ctx.lastAt = self._lastEquip
    if not BK.Gate(ctx) then return end

    local prof = self:_profile()
    if not prof or formBlocks(prof.class) then return end
    local allowBoE = cfg("equip_boe")
    local bags, ammo = self:_bagItems(prof.level, t)
    local S = AA.Selling
    local plan = AutoGear.PlanEquip(prof, self:_equipped(), bags, {
        allowBoE = allowBoE, bad = self._bad, held = self:_held(t), ammo = ammo,
        alwaysSell = (S and S.ListHas) and function(id)
            local ok, v = pcall(S.ListHas, S, "always", id)
            return ok and v == true
        end or nil,
    })
    if not plan then return end

    self._lastEquip = t
    self._pending = { id = plan.item.id, sig = plan.item.sig, link = plan.item.link,
                      bag = plan.item.bag, bslot = plan.item.slot,
                      slot = plan.slot, at = t, why = plan.why, allowBoE = allowBoE }
    AA.Log:Debug(LOG, "equipping %s into slot %d (%s).", tostring(plan.item.link or plan.item.id),
        plan.slot, plan.why)
    self:_equip(plan.item, plan.slot)
end

-- === QUEST REWARD (called from QuestInteraction:ChooseReward) ============
--
-- Returns an index or nil. nil hands the choice back to the caller's own
-- policy, so a failure here can never leave a reward dialog unanswered.
function AutoGear:ChooseQuestReward(n)
    if not cfg("quest_reward_by_stats") then return nil end
    if type(n) ~= "number" or n < 2 then return nil end
    local choices = {}
    for i = 1, n do
        local link
        pcall(function()
            local v = unwrap(GetQuestItemLink("choice", i))
            if type(v) == "string" then link = v end
        end)
        local usable = safeBool(nil, function()
            return (select(5, GetQuestItemInfo("choice", i)))
        end)
        choices[i] = { item = link and self:ItemFacts(link) or nil, usable = usable }
    end
    local idx, why = AutoGear.PickQuestReward(self:_profile(), self:_equipped(), choices)
    if idx then AA.Log:Info(LOG, "Quest reward: choice %d of %d (%s).", idx, n, why) end
    return idx
end

-- === MAY A PIECE OF GEAR BE SOLD? (owner, 2026-10-20) =====================
--
-- aa/systems/selling.lua sells white vendor trash, and a white weapon or piece
-- of armour is trash only when THIS evaluator says it is no use: the class
-- cannot wear it at all, or it is no upgrade over what is worn in any slot it
-- could go in. Everything else keeps -- an upgrade, an item for a later level,
-- one a guide step is holding, and every "cannot tell" (no profile, item facts
-- or stats still loading, a worn slot unread). PURE: returns sellable, reason.
function AutoGear.SellableGear(p, equipped, item, held)
    if type(p) ~= "table" then return false, "gear: class/level unreadable" end
    if type(item) ~= "table" or type(item.loc) ~= "string" then
        return false, "gear: item facts unreadable"
    end
    if not LOC_SLOTS[item.loc] then return false, "gear: not a slot the evaluator judges" end
    if type(item.minLevel) ~= "number" then return false, "gear: level requirement unreadable" end
    if item.minLevel > p.level then return false, "gear: for a later level" end
    if held and item.id and held[item.id] then return false, "gear: held by a guide step" end
    local can = AutoGear.CanUse(p, item)
    if can == nil then return false, "gear: cannot tell if usable" end
    if can == false then return true, "gear: this class cannot use it" end
    if type(item.stats) ~= "table" then return false, "gear: stats unreadable" end
    local gain, unknown = gainOf(p, equipped or {}, item)
    if unknown then return false, "gear: cannot compare with what is worn" end
    if gain ~= nil then return false, "gear: an upgrade" end
    return true, "gear: no better than what is worn"
end

-- Live form, by bag item link.
function AutoGear:SellableGearLink(link)
    local okc, sell, why = pcall(function()
        local p = self:_profile()
        local item = self:ItemFacts(link)
        if type(item) ~= "table" then return false, "gear: item facts loading" end
        return AutoGear.SellableGear(p, self:_equipped(), item, self:_held(nowT()))
    end)
    if not okc then return false, "gear: evaluator error" end
    return sell == true, why
end

AA.AutoGear = AutoGear

do
    local last = 0
    local ticker = CreateFrame("Frame")
    ticker:SetScript("OnUpdate", function()
        local now = GetTime()
        if now - last < K.TICK then return end
        last = now
        if not AA.AutoGear then return end
        local ok, err = pcall(AutoGear.update, AutoGear)
        if not ok then AA.Log:Error(LOG, "Tick error: %s", tostring(err)) end
    end)
end

return AutoGear
