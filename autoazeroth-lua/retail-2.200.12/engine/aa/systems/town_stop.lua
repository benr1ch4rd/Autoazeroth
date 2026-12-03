-- aa/systems/town_stop.lua -- AA.TownStop
--
-- RESUPPLY ON THE WAY THROUGH A TOWN.
--
-- Owner, 2026-10-15: "Towny - As soon as entering a town / city, check if we
-- require a resupply of food, ammo, or repair."
--
-- The quest engine's vendor gate (QuestEngine:_vendorGate) is the LOW-SUPPLY
-- logic: it fires when the bags are full or the armour is nearly broken, and
-- then walks up to Travel.AUTO_MAX_YD (1200 yd) to fix it. That is the right
-- answer in the field and the wrong one in a town, where the merchants are a
-- few yards away and topping up costs almost nothing. This is the town half:
--
--   1. AM I IN A TOWN?  Inside a known town (AA.ClassicTownsData, the
--      client's own AreaPOI town markers, within TOWN_ROW_YD of its walk-to
--      point), or IsResting() true (an inn's rest area, a capital), or the
--      imported service list (aa/systems/service_claims.lua) puts an innkeeper
--      within TOWN_INN_YD, or MERCHANTS_FOR_TOWN merchants within
--      TOWN_MERCH_YD. Out of combat, not dead, not on a taxi.
--   2. DO I NEED ANYTHING?  The Vendoring settings, NOT copies of them
--      (Settings > Inventory > Vendoring, through AA.VendorCfg): gear at or
--      below the repair percentage, bags at or below the free-slot count (with
--      the sell trip and Auto Sell on -- otherwise nothing would be sold), food,
--      drink or ammo below the amounts to keep (AA.Buying:Wants, buy.*).
--   3. WHO, HERE?  The service claims and the bot's own captures within
--      `town.reach` yd (default 150; town.enabled and town.reach are the only
--      settings of this module's own), ranked by the claims' own order
--      (confidence-weighted distance). A repair need wants a repairer, ammo a
--      bowyer / gunsmith, food a food & drink vendor or an innkeeper, selling
--      any merchant. What the bot has SEEN a merchant stock (buy.stock, written
--      by AA.Buying) beats what its title suggests.
--   4. GO, AND LET THE EXISTING SYSTEMS DO THE WORK.  Walk to the claim's spot
--      (AA.Navigation), open the NPC by name (AA.Interact), and AA.MerchantVisit
--      sells, repairs, buys and closes the window exactly as on any other visit.
--      Up to MAX_LEGS merchants per town, then the quest resumes.
--
-- NEVER LEAVES THE TOWN. Nothing beyond `town.reach` is considered, and a stop
-- that finds nobody suitable simply does not happen -- the vendor gate's own
-- thresholds still apply once we are back in the field.
--
-- A NIL IS A QUESTION. Unreadable durability, bags, position or map never
-- produce a need, and never mark a town "done".
--
-- ONE CALL FROM THE QUEST ENGINE: QuestEngine:Tick asks Gate(self) just above
-- its vendor gate; a string answer owns the tick. Runs offline:
-- tools/test_town_stop.lua.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local TS = { name = "TownStop" }
AA.TownStop = TS

local LOG = "TownStop"

TS.cfg = {
    -- Settings > Inventory > Vendoring. Only the switch and the reach are this
    -- module's own; every threshold is the Vendoring one (AA.VendorCfg).
    KEY_ENABLED   = "town.enabled",
    KEY_REACH     = "town.reach",
    DEF_ENABLED   = true,
    -- Fallbacks for a build without AA.VendorCfg: its own defaults.
    DEF_REPAIR    = 35,
    DEF_SLOTS     = 2,
    DEF_REACH     = 150,
    -- What a town is. A known town (AA.ClassicTownsData, the client's own
    -- AreaPOI markers) within this many yards of its walk-to point, by kind...
    TOWN_ROW_YD   = { city = 450, town = 220, village = 160 },
    -- ...or an innkeeper / merchants of the service list this close.
    TOWN_INN_YD   = 150,
    TOWN_MERCH_YD = 100,
    MERCHANTS_FOR_TOWN = 3,
    -- Bags and gear are read at most this often while in a town.
    CHECK_S       = 8,
    -- A stop in hand is abandoned this far from where it began; and no town's
    -- latch radius is smaller than this.
    LEAVE_YD      = 250,
    -- Merchants per stop, walks per merchant, and the whole stop.
    MAX_LEGS      = 3,
    MAX_WALKS     = 4,
    EPISODE_S     = 150,
    ARRIVE_YD     = 4,
    -- What a finished stop sets the vendor gate's retry window to: the gate
    -- must not set off on a long errand for what the town just could not sell.
    VENDOR_HOLD_S = 300,
}

-- Quest engine states during which a stop must not START (it would cut into a
-- hand-in, a pick-up or a conversation). A stop already running continues.
TS.BUSY_STATES = { TURNIN = true, TALK = true, PICKUP = true, TRAIN = true,
                   HEARTH = true, FLY = true, DEATHSKIP = true, SICK = true, ESCORT = true,
                   VENDOR = true, EQUIP = true }

-- ---------------------------------------------------------------- utilities

local function logf(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then L[level](L, LOG, fmt, ...) end
end

local function isSecret(v)
    local f = issecretvalue
    if type(f) ~= "function" then return false end
    local okS, s = pcall(f, v)
    return okS and s and true or false
end

local function num(v)
    if v == nil then return nil end
    if AA.UnwrapNum then
        local okU, u = pcall(AA.UnwrapNum, v)
        if okU then v = u end
    end
    if isSecret(v) then return nil end
    return tonumber(v)
end

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

local function cfgGet(key, def)
    local v
    pcall(function() if AA.Config and AA.Config.Get then v = AA.Config:Get(key, def) end end)
    if v == nil then return def end
    return v
end

local function cfgNum(key, def) return tonumber(cfgGet(key, def)) or def end

-- A Blizzard boolean: true / false / nil (could not tell).
local function tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local okC, v = pcall(fn, ...)
    if not okC or v == nil or isSecret(v) then return nil end
    local out
    pcall(function()
        if v == true or v == 1 then out = true elseif v == false or v == 0 then out = false end
    end)
    return out
end

local function lower(s) return type(s) == "string" and s:lower() or nil end

local function anyWord(text, words)
    text = lower(text)
    if not text then return false end
    for i = 1, #words do
        if text:find(words[i], 1, true) then return true end
    end
    return false
end

-- ------------------------------------------------------------ what sells what
--
-- A merchant's TITLE (the claims' `detail`) as evidence of its stock. Words, not
-- whole titles, matched against the 300-odd distinct titles in
-- aa/data/classic_beta/service_claims.lua. Ale and wine are left out on
-- purpose: they are not a drink a caster regenerates with.
TS.FOOD_WORDS = { "food", "drink", "baker", "bread", "cheese", "butcher", "meat",
                  "fruit", "mushroom", "fungus", "pie vendor", "general goods",
                  "general supplies", "general & trade", "innkeeper", "barmaid",
                  "bartender", "waitress", "beverage" }
-- Projectile subclass 2 = arrow, 3 = bullet (ItemSubClass, classic).
TS.AMMO_WORDS = {
    [2] = { "bow", "arrow", "fletch", "ammunition", "ammo" },
    [3] = { "gun", "ammunition", "ammo" },
}

-- What a candidate can do for us. `c` is one normalised candidate (see
-- _candidates); `book` is buy.stock ([name] = { food = true, ["ammo:2"] = ... }).
-- Returns { repair, food, ammo = { [subclass] = true }, sell }.
function TS.Serves(c, book)
    local s = { sell = true, ammo = {} }
    s.repair = c.repairs == true
    local seen = type(book) == "table" and type(c.name) == "string" and book[c.name] or nil
    if type(seen) == "table" then
        -- SEEN beats TITLE: we have stood at this merchant's window.
        s.food = seen.food == true
        for k in pairs(seen) do
            local sub = type(k) == "string" and tonumber(k:match("^ammo:(%d+)$"))
            if sub then s.ammo[sub] = true end
        end
        s.seen = true
    else
        s.food = (c.kind == "innkeeper") or anyWord(c.detail, TS.FOOD_WORDS)
        for sub, words in pairs(TS.AMMO_WORDS) do
            if anyWord(c.detail, words) then s.ammo[sub] = true end
        end
        -- CLAIMED STOCK (AA.VendorItems, classic_beta): the imported list says
        -- this NPC sells food/drink. It adds to the title guess, never removes
        -- from it. Ammo is claimed by category, not subclass, so it serves the
        -- subclass the title names, or any subclass when the title names none.
        if c.claimFood then s.food = true end
        if c.claimAmmo then
            local named = false
            for _ in pairs(s.ammo) do named = true break end
            if not named then
                for sub in pairs(TS.AMMO_WORDS) do s.ammo[sub] = true end
            end
        end
    end
    return s
end

-- ------------------------------------------------------------- the pure core

-- Is this a town? `resting` is IsResting() (true / false / nil), `near` what
-- is around us: { town = the name of a known town we are inside (ClassicTowns),
-- innD = yd to the nearest innkeeper claim or nil, merchants = count of merchant
-- claims within TOWN_MERCH_YD }.
function TS.IsTown(resting, near)
    if resting == true then return true, "resting" end
    near = type(near) == "table" and near or {}
    if type(near.town) == "string" then return true, near.town end
    if tonumber(near.innD) and near.innD <= TS.cfg.TOWN_INN_YD then return true, "innkeeper" end
    if (tonumber(near.merchants) or 0) >= TS.cfg.MERCHANTS_FOR_TOWN then return true, "merchants" end
    return false
end

-- The known town (rows shaped like AA.ClassicTownsData: { name, kind, m, x, y,
-- faction }) we are inside, or nil: the nearest row on this map within its
-- kind's radius (TOWN_ROW_YD). `side` "alliance" / "horde" / nil -- a hostile
-- town is not one to shop in; an unreadable side hides nothing.
-- Third return: a HOSTILE town whose radius we are inside (never shop there --
-- its claims and its guards are the other side's).
function TS.TownRadius(kind)
    return TS.cfg.TOWN_ROW_YD[kind] or TS.cfg.TOWN_ROW_YD.village
end
function TS.KnownTown(rows, px, py, map, side)
    if type(rows) ~= "table" or not (tonumber(px) and tonumber(py)) then return nil end
    local best, bestD, hostileRow
    for i = 1, #rows do
        local r = rows[i]
        if type(r) == "table" and r.m == map and tonumber(r.x) and tonumber(r.y) then
            local hostile = side and (r.faction == "alliance" or r.faction == "horde") and r.faction ~= side
            local lim = TS.TownRadius(r.kind)
            local dx, dy = r.x - px, r.y - py
            local d = (dx * dx + dy * dy) ^ 0.5
            if d <= lim then
                if hostile then hostileRow = hostileRow or r
                elseif not bestD or d < bestD then best, bestD = r, d end
            end
        end
    end
    return best, bestD, hostileRow
end

-- === ONCE PER TOWN VISIT ===================================================
-- A latch is { map, x, y, r }: a town a stop was made (or found nobody) in.
-- It holds -- with no time limit -- until the character has LEFT: seen outside
-- any town and further than r from it. Matched by map and position, never by
-- a name, so the same town reached by another road is the same town.
function TS.Latched(latches, px, py, map)
    for i = 1, #(latches or {}) do
        local l = latches[i]
        local dx, dy = px - l.x, py - l.y
        if l.map == map and (dx * dx + dy * dy) <= l.r * l.r then return l end
    end
    return nil
end
function TS.Unlatch(latches, px, py, map, inTown)
    for i = #(latches or {}), 1, -1 do
        local l = latches[i]
        local dx, dy = px - l.x, py - l.y
        if l.map ~= map or (not inTown and (dx * dx + dy * dy) > l.r * l.r) then
            table.remove(latches, i)
        end
    end
end

-- What we need, from facts read live (a nil anywhere is a question: it never
-- produces a need):
--   f.avg        AVERAGE equipped durability 0..1 (f.broken: an item is at 0)
--   f.free       free bag slots
--   f.autoSell   Auto Sell is on (nothing is sold otherwise)
--   f.buyOn      buy.enabled (the restock switch)
--   f.food, f.drink   counts the character can use (AA.Buying's consumables
--                count); f.foodKeep, f.drinkKeep the amounts to keep
--   f.mana       the character has a mana bar (drink only matters then)
--   f.ammo, f.ammoSub, f.ammoKeep   equipped ammo count, its subclass, keep
--   f.money, f.reserve   copper, and the never-spend-below amount
--   f.repairHeld a string while the repair waits for money (AA.MerchantVisit:RepairHeld)
-- th = { repairOn, repairPct, sellOn, freeSlots } (the Vendoring settings).
-- drop = { food = true, ammo = true, repair = true } : needs a visit this stop
-- already failed to raise (no money, wrong merchant) -- not needs any more.
--
-- A BUY NEED IS HALF THE KEEP AMOUNT. In a town the trip is short, but not so
-- short that 19 of 20 bread is worth one: below 50% of what is kept.
-- Returns nil, or { repair, sell, food, ammo = subclass, any = true, why = "..." }.
TS.BUY_FRACTION = 0.5
local function short(have, keep)
    have, keep = tonumber(have), tonumber(keep)
    if not (have and keep) or keep <= 0 then return false end
    return have < keep * TS.BUY_FRACTION
end
function TS.Needs(f, th, drop)
    f = type(f) == "table" and f or {}
    th = type(th) == "table" and th or {}
    drop = type(drop) == "table" and drop or {}
    local n, why = {}, {}
    local avg = tonumber(f.avg)
    local pct = tonumber(th.repairPct) or TS.cfg.DEF_REPAIR
    if not drop.repair and not f.repairHeld and th.repairOn ~= false and (f.broken == true or avg)
        and (f.broken == true or (avg * 100) < pct) then
        n.repair = true
        if f.broken == true then
            why[#why + 1] = "an item is broken"
        else
            why[#why + 1] = ("the most-worn item is at %d%%"):format(math.floor(avg * 100 + 0.5))
        end
    end
    local free = tonumber(f.free)
    if th.sellOn ~= false and f.autoSell == true and free and free <= (tonumber(th.freeSlots) or TS.cfg.DEF_SLOTS) then
        n.sell = true
        why[#why + 1] = ("%d bag slot%s free"):format(free, free == 1 and "" or "s")
    end
    -- NO MONEY, NOTHING TO BUY. Unreadable money is not "broke".
    local money, reserve = tonumber(f.money), tonumber(f.reserve) or 0
    local broke = money ~= nil and money <= reserve
    if f.buyOn ~= false and not broke then
        if not drop.food then
            if short(f.food, f.foodKeep) then
                n.food = true
                why[#why + 1] = ("food %d of %d"):format(f.food, f.foodKeep)
            end
            if f.mana == true and short(f.drink, f.drinkKeep) then
                n.food = true
                why[#why + 1] = ("drink %d of %d"):format(f.drink, f.drinkKeep)
            end
        end
        if not drop.ammo and tonumber(f.ammoSub) and short(f.ammo, f.ammoKeep) then
            n.ammo = tonumber(f.ammoSub)
            why[#why + 1] = ("ammo %d of %d"):format(f.ammo, f.ammoKeep)
        end
    end
    if not (n.repair or n.sell or n.food or n.ammo) then return nil end
    n.any = true
    n.why = table.concat(why, ", ")
    return n
end

-- The needs a merchant answers, as a count, and whether it answers `what`.
local function covers(s, needs, what)
    if what == "repair" then return s.repair end
    if what == "ammo" then return needs.ammo ~= nil and s.ammo[needs.ammo] == true end
    if what == "food" then return s.food end
    if what == "sell" then return s.sell end
    return false
end
local ORDER = { "repair", "ammo", "food", "sell" }
TS.ORDER = ORDER

local function needed(needs, what)
    if what == "ammo" then return needs.ammo ~= nil end
    return needs[what] == true
end

-- Which merchant to walk to. `cands` is a list of normalised candidates
-- ({ name, kind, detail, repairs, d, eff, key }); `opts.reach` the most yards
-- we walk; `opts.tried` names already visited this stop; `opts.book` buy.stock.
--
-- THE MOST PRESSING NEED FIRST (repair, then ammo, then food, then selling):
-- among the merchants who answer it, the one answering the MOST of our needs,
-- and between equals the claims' own ranking (`eff`, a confidence-weighted
-- distance). A repairer who also sells bread beats one who does not.
-- Returns the candidate, the need it was picked for, and what it serves.
function TS.Choose(cands, needs, opts)
    if type(cands) ~= "table" or type(needs) ~= "table" then return nil end
    opts = type(opts) == "table" and opts or {}
    local reach = tonumber(opts.reach) or TS.cfg.DEF_REACH
    local tried = type(opts.tried) == "table" and opts.tried or {}
    for o = 1, #ORDER do
        local what = ORDER[o]
        if needed(needs, what) then
            local best, bestN, bestS
            for i = 1, #cands do
                local c = cands[i]
                local d = tonumber(c.d)
                if d and d <= reach and not tried[lower(c.name) or ""] then
                    local s = TS.Serves(c, opts.book)
                    if covers(s, needs, what) then
                        local n = 0
                        for p = 1, #ORDER do
                            if needed(needs, ORDER[p]) and covers(s, needs, ORDER[p]) then n = n + 1 end
                        end
                        local eff = tonumber(c.eff) or d
                        if not best or n > bestN or (n == bestN and eff < (tonumber(best.eff) or best.d)) then
                            best, bestN, bestS = c, n, s
                        end
                    end
                end
            end
            if best then return best, what, bestS end
        end
    end
    return nil
end

-- --------------------------------------------------------------- live reads

local function playerPos()
    local x, y, z
    pcall(function()
        local OM = AA.ObjectManager
        if OM and OM.GetPlayerPosition then x, y, z = OM:GetPlayerPosition() end
    end)
    return num(x), num(y), num(z)
end

local function mapId()
    local m
    pcall(function() m = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID() end)
    return tonumber(m)
end

-- The LOWEST equipped durability across the slots that have any (0..1) and
-- whether an item is broken (0). nil when nothing could be read -- the rule is
-- AA.VendorCfg.Durability (owner, 2026-10-20: the lowest item, no longer the
-- average). Facts keeps the field name `avg` for its callers; it holds this.
function TS.Durability()
    local f = GetInventoryItemDurability
    local VC = AA.VendorCfg
    if type(f) ~= "function" or not (VC and VC.Durability) then return nil, false end
    local reads = {}
    for slot = 0, 18 do
        local okD, cur, max = pcall(f, slot)
        if okD and cur ~= nil then
            reads[#reads + 1] = { num(cur), num(max) }
        end
    end
    local avg, broken, seen = VC.Durability(reads)
    if not avg and not TS._noDurLogged then
        TS._noDurLogged = true
        logf("Info", "no readable equipment durability -- repair is not judged until it reads")
    end
    return avg, broken
end

-- The thresholds: the Vendoring ones (Settings > Inventory > Vendoring, one key
-- each, read through AA.VendorCfg -- aa/systems/vendor_cfg.lua). No copies.
-- Without AA.VendorCfg (an older build), its own defaults.
function TS:Thresholds()
    local VC = AA.VendorCfg
    local function vc(name, def)
        local v
        if VC and VC.Get then pcall(function() v = VC:Get(name) end) end
        if v == nil then return def end
        return v
    end
    return {
        repairOn = vc("repair", true) ~= false,
        repairPct = tonumber(vc("repair_pct", TS.cfg.DEF_REPAIR)) or TS.cfg.DEF_REPAIR,
        sellOn = vc("sell_trip", true) ~= false,
        freeSlots = tonumber(vc("free_slots", TS.cfg.DEF_SLOTS)) or TS.cfg.DEF_SLOTS,
        reach = cfgNum(TS.cfg.KEY_REACH, TS.cfg.DEF_REACH),
    }
end

local function itemSub(id)
    local sub
    pcall(function()
        local get = GetItemInfo or (C_Item and C_Item.GetItemInfo)
        if get then local r = { get(id) }; sub = num(r[13]) end
    end)
    return sub
end

function TS:Facts()
    local f = {}
    f.avg, f.broken = TS.Durability()
    pcall(function()
        if AA.Looting and AA.Looting.FreeBagSlots then
            local n = AA.Looting:FreeBagSlots()
            -- 99 is Looting's "unreadable"; it is above every threshold anyway.
            if type(n) == "number" then f.free = n end
        end
    end)
    f.autoSell = cfgGet("inventory.auto_sell", (AA.Selling and AA.Selling.AutoSellDefault and AA.Selling.AutoSellDefault() or false)) == true
    f.buyOn = cfgGet("buy.enabled", true) ~= false
    -- A keep amount the player never set is the class suggestion (VendorCfg).
    local function keep(name, def)
        local v
        local VC = AA.VendorCfg
        if VC and VC.Keep then pcall(function() v = VC:Keep(name) end) end
        return tonumber(v) or cfgNum("buy." .. name, def)
    end
    f.foodKeep = keep("foodKeep", 20)
    f.drinkKeep = keep("drinkKeep", 20)
    f.ammoKeep = keep("ammoKeep", 500)
    f.reserve = cfgNum("buy.reserve", 0)
    pcall(function()
        local cc = AA.Buying and AA.Buying._countConsumables
        if cc then f.food, f.drink = cc() end
    end)
    f.food, f.drink = num(f.food), num(f.drink)
    pcall(function()
        local id = num(GetInventoryItemID and GetInventoryItemID("player", 0))
        if id and id > 0 then
            f.ammo = num(GetInventoryItemCount and GetInventoryItemCount("player", 0))
            f.ammoSub = itemSub(id)
        end
    end)
    -- AMMO COUNTED ACROSS THE SLOT AND EVERY BAG, BY ITEM CLASS (issue 20): the
    -- slot alone read 0 for a hunter holding Sharp Arrows in the bags, or with the
    -- slot empty. Buying answers false for "no ammo user", nil for "cannot tell";
    -- on nil the slot read above stands.
    pcall(function()
        local B = AA.Buying
        if not (B and B.AmmoFacts) then return end
        local n, sub = B:AmmoFacts()
        if n == false then f.ammo, f.ammoSub = nil, nil
        elseif type(n) == "number" then f.ammo, f.ammoSub = n, sub end
    end)
    pcall(function()
        local m = num(UnitPowerMax and UnitPowerMax("player", 0))
        if m ~= nil then f.mana = m > 0 end
    end)
    pcall(function() f.money = num(GetMoney and GetMoney()) end)
    -- The last visit could not pay for even one damaged item (aa/systems/merchant_visit.lua,
    -- partial repair): no repair need until the purse has grown to it. A string or nil.
    pcall(function()
        local MV = AA.MerchantVisit
        if MV and MV.RepairHeld then
            local held = MV:RepairHeld()
            if type(held) == "string" then f.repairHeld = held end
        end
    end)
    return f
end

local function stockBook()
    local t = cfgGet("buy.stock", nil)
    return type(t) == "table" and t or {}
end

-- A claim the character's side may use: the list must SAY it is ours (or
-- both sides'). An unknown faction, or an unreadable side, is not good enough
-- to walk into a town for.
local function claimFits(SC, rec)
    local mine = SC.Faction and SC:Faction() or nil
    return SC.Fits and SC.Fits(rec.f, mine) == true
end
TS._claimFits = claimFits

-- Every merchant within `reach` of (px, py) on `map`: the imported claims
-- (with their captures) and the bot's own captures, one entry per NPC NAME.
-- Each entry: { name, id, kind, detail, repairs, x, y, z, d, eff, key, conf }.
function TS:_candidates(px, py, pz, map, reach)
    local byName, out = {}, {}
    local function add(c)
        local k = lower(c.name)
        if not k then return end
        local had = byName[k]
        if not had then
            byName[k] = c
            out[#out + 1] = c
            return
        end
        -- The same NPC under two kinds (a smith is a vendor AND a repairer).
        if c.repairs then had.repairs = true end
        if c.kind == "innkeeper" then had.kind = "innkeeper" end
        had.detail = had.detail or c.detail
        if c.eff < had.eff then had.eff = c.eff end
        if c.z and not had.z then had.z = c.z end
    end

    local SC = AA.ServiceClaims
    if SC and SC.Candidates and SC.Enabled and SC:Enabled() then
        for _, kind in ipairs({ "repair", "vendor", "innkeeper" }) do
            local okC, list = pcall(function()
                return SC:Candidates(kind, { x = px, y = py, map = map, reach = reach, captured = true,
                    sellTo = (kind == "vendor") })
            end)
            if okC and type(list) == "table" then
                for i = 1, #list do
                    local rec, d = list[i].rec, list[i].d
                    local cap = rec.cap
                    if claimFits(SC, rec) then
                    -- A capture that says this merchant cannot repair wins.
                    local repairs = (kind == "repair") and not (cap and cap.r == false)
                    add({ name = rec.n, id = rec.id, kind = kind, detail = rec.detail,
                          repairs = repairs and true or false,
                          x = cap and cap.x or rec.x, y = cap and cap.y or rec.y,
                          z = cap and cap.z or rec.z, d = d, eff = tonumber(list[i].eff) or d,
                          key = rec.key, conf = rec.conf, source = "claim" })
                    end
                end
            end
        end
    end

    -- The bot's own captures (every merchant it has opened): confirmed, so
    -- ranked as a high-confidence claim at the same distance.
    local data = AA.ServiceNPCData
    local cats = data and type(data.categories) == "table" and data.categories or nil
    if cats then
        for _, kind in ipairs({ "repair", "vendor", "innkeeper" }) do
            local list = cats[kind]
            for i = 1, #(type(list) == "table" and list or {}) do
                local r = list[i]
                local fits = nil
                if SC and SC.RowFits then pcall(function() fits = SC:RowFits(kind, r) end) end
                if type(r) == "table" and not r._guide and (r._user or r.id) and r.m == map
                    and tonumber(r.x) and tonumber(r.y) and type(r.n) == "string" and fits ~= false then
                    local dx, dy = r.x - px, r.y - py
                    local d = (dx * dx + dy * dy) ^ 0.5
                    if d <= reach then
                        local repairs = (kind == "repair" and r.r ~= false) or (r.r == true)
                        add({ name = r.n, id = r.id, kind = kind, detail = r.s or r.sub,
                              repairs = repairs and true or false,
                              x = r.x, y = r.y, z = r.z, d = d, eff = d,
                              key = ("cap:%s@%.0f,%.0f"):format(r.n, r.x, r.y),
                              conf = "seen", source = "capture" })
                    end
                end
            end
        end
    end
    -- WHO IS CLAIMED TO SELL FOOD / AMMO (AA.VendorItems, classic_beta only; an
    -- empty answer marks nothing and the title words stand). Matched by id.
    local VI = AA.VendorItems
    if VI and VI.Candidates and VI.Enabled and VI:Enabled() then
        for _, pair in ipairs({ { "food_drink", "claimFood" }, { "ammo", "claimAmmo" } }) do
            local okV, list = pcall(function()
                return VI:Candidates(pair[1], { x = px, y = py, map = map, reach = reach, captured = true })
            end)
            if okV and type(list) == "table" then
                local ids = {}
                for i = 1, #list do
                    local id = list[i].rec and list[i].rec.id
                    if id and SC and claimFits(SC, list[i].rec) then ids[id] = true end
                end
                for i = 1, #out do
                    if out[i].id and ids[out[i].id] then out[i][pair[2]] = true end
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.eff ~= b.eff then return a.eff < b.eff end
        return tostring(a.name) < tostring(b.name)
    end)
    return out
end

-- Where we are, as a town or not. Returns { why, x, y, map, r } or nil, and
-- as a second value true when we stand inside a HOSTILE known town.
function TS:_town(px, py, map)
    local resting = tri(IsResting)
    local near = { merchants = 0 }
    local row, hostile
    pcall(function()
        local CT = AA.ClassicTowns
        if CT and CT.Enabled and CT:Enabled() then
            local _
            row, _, hostile = TS.KnownTown(AA.ClassicTownsData, px, py, map, CT:PlayerSide())
        end
    end)
    if hostile and not row then return nil, true end
    if row then near.town = row.name end
    local inn
    local SC = AA.ServiceClaims
    if not row and SC and SC.Candidates and SC.Enabled and SC:Enabled() then
        pcall(function()
            local inns = SC:Candidates("innkeeper", { x = px, y = py, map = map,
                reach = TS.cfg.TOWN_INN_YD, captured = true })
            for i = 1, #inns do
                if claimFits(SC, inns[i].rec) then inn = inns[i]; near.innD = inns[i].d; break end
            end
        end)
        if not near.innD then
            local seen = {}
            for _, kind in ipairs({ "vendor", "repair" }) do
                pcall(function()
                    local list = SC:Candidates(kind, { x = px, y = py, map = map,
                        reach = TS.cfg.TOWN_MERCH_YD, captured = true })
                    for i = 1, #list do
                        local k = lower(list[i].rec.n)
                        if k and not seen[k] and claimFits(SC, list[i].rec) then
                            seen[k] = true; near.merchants = near.merchants + 1
                        end
                    end
                end)
            end
        end
    end
    local isTown, why = TS.IsTown(resting, near)
    if not isTown then return nil end
    -- Its centre and radius, for the once-per-visit latch.
    local cx, cy, r = px, py, TS.cfg.LEAVE_YD
    if row then
        cx, cy, r = row.x, row.y, TS.TownRadius(row.kind)
    elseif inn then
        cx, cy, r = inn.rec.x, inn.rec.y, TS.cfg.TOWN_INN_YD
    end
    if r < TS.cfg.LEAVE_YD then r = TS.cfg.LEAVE_YD end
    return { why = why, x = cx, y = cy, map = map, r = r, name = row and row.name }
end

-- ------------------------------------------------------------- the episode

local function interactBusy()
    local busy = false
    pcall(function() busy = AA.Interact and AA.Interact._busy and true or false end)
    return busy
end

local function visitHold()
    local held
    pcall(function()
        if AA.MerchantVisit and AA.MerchantVisit.Hold then held = AA.MerchantVisit:Hold() end
    end)
    return held
end

local function navigating()
    local on = false
    pcall(function() on = AA.Navigation and AA.Navigation.IsNavigating and AA.Navigation:IsNavigating() and true or false end)
    return on
end

-- The NPC, by name, in the object manager now -- or nil.
local function inSight(name)
    local obj
    pcall(function()
        local OM = AA.ObjectManager
        if not OM then return end
        -- The EXACT name first: "Smith" must not open "Smithy Joe".
        local want = lower(name)
        if OM.Nearest and want then
            obj = OM:Nearest("units", function(o)
                return type(o.name) == "string" and o.name:lower() == want
            end)
        end
        if not obj and OM.NearestByName then obj = OM:NearestByName("units", name) end
    end)
    return obj
end

function TS:_say(ep)
    local c = ep.pick
    return ("town stop (%s) -- %s %s"):format(ep.needs.why or "resupply",
        ep.phase == "visit" and "at" or "going to", tostring(c and c.name))
end

-- Open the merchant by name. Interact walks the last yards itself and starts
-- AA.MerchantVisit when the window confirms.
function TS:_open(ep)
    local I = AA.Interact
    if not (I and I.Run and I.TARGETS) then ep.phase = "failed"; ep.failWhy = "no interact"; return end
    local svc = ep.pick.repairs and ep.wantRepair and "repair" or "vendor"
    local base = I.TARGETS[svc]
    local preset = { service = base.service, confirm = base.confirm, label = base.label,
                     unitName = ep.pick.name }
    ep.phase = "open"
    local gen = ep.gen
    local started = false
    pcall(function()
        started = I:Run(preset, function(okI, why)
            if TS._ep ~= ep or ep.gen ~= gen then return end
            if okI then
                ep.phase = "visit"
            else
                ep.phase, ep.failWhy = "failed", tostring(why)
            end
        end) ~= false
    end)
    if not started and ep.phase == "open" then
        ep.phase, ep.failWhy = "failed", ep.failWhy or "interact refused"
    end
end

-- Walk to the merchant: straight to it when it is in sight, else to the
-- claim's spot first.
function TS:_walk(ep, t)
    ep.walks = (ep.walks or 0) + 1
    ep.walkAt = t
    if inSight(ep.pick.name) then return self:_open(ep) end
    local c = ep.pick
    local _, _, pz = playerPos()
    local z = tonumber(c.z)
    if not z then
        pcall(function()
            if AA.MapTravel and AA.MapTravel.GroundZNear then z = tonumber(AA.MapTravel.GroundZNear(c.x, c.y, pz)) end
        end)
    end
    z = z or pz
    local N = AA.Navigation
    if not (N and N.MoveTo and z) then ep.phase = "failed"; ep.failWhy = "no navigation"; return end
    ep.phase = "walk"
    local gen = ep.gen
    pcall(function()
        N:MoveTo(c.x, c.y, z, function(okN, why)
            if TS._ep ~= ep or ep.gen ~= gen then return end
            if okN then
                ep.phase = "arrived"
            else
                -- An interrupted walk (a fight, a pause) is walked again below.
                ep.phase, ep.walkWhy = "stopped", tostring(why)
            end
        end, nil, { owner = "travel", groundOnly = true, arriveWithin = TS.cfg.ARRIVE_YD })
    end)
end

-- Merchants that would not open, were not there, or could not be walked to:
-- not offered again this session. [map .. ":" .. lower name] = why.
TS._bad = {}
local function badKey(map, name) return tostring(map) .. ":" .. tostring(lower(name)) end

-- The names this stop must not pick: tried this stop, or bad this session.
function TS:_skipSet(ep)
    local skip = {}
    for k in pairs(ep.tried) do skip[k] = true end
    local pre = tostring(ep.map) .. ":"
    for k in pairs(TS._bad) do
        if k:sub(1, #pre) == pre then skip[k:sub(#pre + 1)] = true end
    end
    return skip
end

-- A visit is judged by what it CHANGED. A need the merchant was picked to
-- answer that did not move (no money, the title lied) is dropped for the
-- rest of the stop, so the stop does not walk the town buying nothing.
--   before / after  facts ({ food, drink, ammo, worst })
--   serves          what the merchant was expected to answer (TS.Serves)
--   noRepair        the window said it cannot repair (try another repairer)
-- Returns the updated drop set.
function TS.Judge(drop, needs, serves, before, after, noRepair)
    drop = drop or {}
    if type(needs) ~= "table" or type(serves) ~= "table" then return drop end
    before, after = before or {}, after or {}
    local function rose(k)
        local b, a = tonumber(before[k]), tonumber(after[k])
        return b ~= nil and a ~= nil and a > b
    end
    if needs.food and serves.food and not (rose("food") or rose("drink")) then drop.food = true end
    if needs.ammo and serves.ammo and serves.ammo[needs.ammo] and not rose("ammo") then drop.ammo = true end
    if needs.repair and serves.repair and not noRepair and not rose("avg") then drop.repair = true end
    return drop
end

-- Begin one leg at `pick`.
function TS:_leg(ep, pick, what, serves, t)
    ep.gen = (ep.gen or 0) + 1
    ep.pick, ep.what, ep.walks, ep.failWhy = pick, what, 0, nil
    ep.serves = serves or TS.Serves(pick, stockBook())
    ep.wantRepair = ep.needs.repair and true or false
    ep.before = self:Facts()
    ep.tried[lower(pick.name) or ""] = true
    ep.legs = (ep.legs or 0) + 1
    logf("Info", "%s -- %s: %s (%s, %s) %.0f yd away.", tostring(ep.townWhy),
        tostring(ep.needs.why), tostring(pick.name), tostring(what),
        tostring(pick.detail or pick.kind), tonumber(pick.d) or -1)
    self:_walk(ep, t)
end

-- This town is done until we leave it, and the quest engine's own vendor
-- gate stands back for its retry window: whatever the town could not supply,
-- a long walk from the town's edge is not the answer either.
function TS:_latch(town, qe, t)
    self._latches[#self._latches + 1] = { map = town.map, x = town.x, y = town.y, r = town.r }
    if type(qe) == "table" then
        local untilAt = t + TS.cfg.VENDOR_HOLD_S
        if not qe._vendorUntil or qe._vendorUntil < untilAt then qe._vendorUntil = untilAt end
    end
end

function TS:_finish(ep, how, t)
    if TS._ep ~= ep then return end
    TS._ep = nil
    self:_latch(ep.town, ep.qe, t)
    logf("Info", "town stop over (%s) after %d merchant%s -- back to questing.",
        tostring(how), ep.legs or 0, (ep.legs or 0) == 1 and "" or "s")
end

-- Stop whatever this stop was driving. The quest engine's stop, pause and
-- death (QuestEngine:_releaseGuards), its start, and a stop that lost its town
-- come through here.
function TS:Abort(reason)
    local ep = TS._ep
    if not ep then return false end
    TS._ep = nil
    pcall(function()
        if ep.phase == "walk" and AA.Navigation and AA.Navigation.Stop and navigating() then AA.Navigation:Stop() end
    end)
    pcall(function()
        if ep.phase == "open" and AA.Interact and AA.Interact.Stop then AA.Interact:Stop("town stop: " .. tostring(reason)) end
    end)
    logf("Info", "town stop abandoned (%s).", tostring(reason))
    return true
end

function TS:_failLeg(ep, why)
    ep.phase, ep.failWhy = "failed", why
end

-- The leg in hand. Returns the status reason, or nil when the stop is over.
function TS:_continue(ep, t)
    if (t - ep.at) > TS.cfg.EPISODE_S then
        self:Abort(("took longer than %d s"):format(TS.cfg.EPISODE_S))
        self:_latch(ep.town, ep.qe, t)
        return nil
    end
    -- LEFT THE TOWN (a teleport, a boat, a death run, something walked us off):
    -- this stop is over, and no latch is set -- it never finished.
    local px, py, pz = playerPos()
    local map = mapId()
    if px and map then
        local dx, dy = px - ep.x, py - ep.y
        local leave = ep.leave or TS.cfg.LEAVE_YD
        if map ~= ep.map or (dx * dx + dy * dy) > leave * leave then
            self:Abort("left the town")
            return nil
        end
    end
    -- The window is open and AA.MerchantVisit has it: hold on it.
    local held = visitHold()
    if held then
        ep.phase = "visit"
        return "town stop -- " .. held
    end
    if interactBusy() then return self:_say(ep) end

    if ep.phase == "walk" then
        if navigating() then return self:_say(ep) end
        -- The walk ended with no callback (Navigation:Stop drops it): a fight,
        -- a pause. Walk again, bounded.
        ep.phase = "stopped"
    end
    if ep.phase == "stopped" then
        if (ep.walks or 0) < TS.cfg.MAX_WALKS then
            self:_walk(ep, t)
            return self:_say(ep)
        end
        self:_failLeg(ep, "the walk kept stopping (" .. tostring(ep.walkWhy) .. ")")
    end
    if ep.phase == "arrived" then
        if inSight(ep.pick.name) then
            self:_open(ep)
            if ep.phase == "open" or ep.phase == "visit" then return self:_say(ep) end
        else
            -- Nobody of that name here. AA.ServiceClaims counts the miss on its
            -- own pass; this stop just moves on.
            self:_failLeg(ep, "not at the listed spot")
        end
    end
    -- Interact is no longer running and its answer never came (somebody
    -- stopped it): this merchant is done with.
    if ep.phase == "open" then self:_failLeg(ep, "the interact was stopped") end

    -- The leg is over: visited, or failed. What is still needed?
    local after = self:Facts()
    if ep.phase == "failed" then
        -- Remembered for the session: it would not open, or could not be
        -- walked to, or was not there.
        TS._bad[badKey(ep.map, ep.pick.name)] = tostring(ep.failWhy)
        logf("Info", "town stop: %s -- %s; trying the next.", tostring(ep.pick.name), tostring(ep.failWhy))
    else
        local last
        pcall(function() last = AA.MerchantVisit and AA.MerchantVisit.Last and AA.MerchantVisit:Last() end)
        ep.drop = TS.Judge(ep.drop, ep.needs, ep.serves, ep.before, after,
            type(last) == "table" and last.noRepair == true)
    end
    if (ep.legs or 0) >= TS.cfg.MAX_LEGS then self:_finish(ep, "merchant limit", t) return nil end
    local th = self:Thresholds()
    local needs = TS.Needs(after, th, ep.drop)
    if not needs then self:_finish(ep, "stocked", t) return nil end
    -- Selling is done at any window, so after one visit it is not a reason
    -- for a second merchant on its own.
    if ep.phase ~= "failed" then needs.sell = nil end
    if not (needs.repair or needs.food or needs.ammo or needs.sell) then
        self:_finish(ep, "stocked", t) return nil
    end
    ep.needs = needs
    if not px then self:_finish(ep, "position unreadable", t) return nil end
    local cands = self:_candidates(px, py, pz, ep.map, th.reach)
    local pick, what, serves = TS.Choose(cands, needs,
        { reach = th.reach, tried = self:_skipSet(ep), book = stockBook() })
    if not pick then self:_finish(ep, "nobody else here for " .. tostring(needs.why), t) return nil end
    self:_leg(ep, pick, what, serves, t)
    return self:_say(ep)
end

TS._ep = nil
TS._latches = {}
TS._checkAt = 0
TS._noneSaid = {}

function TS:Enabled()
    -- Classic-only (owner, 2026-10-18): a client that says it is not classic
    -- never stops in a town, whatever a stale saved town.enabled says. An
    -- unreadable flavour is a question, not a no.
    local F = AA.Flavour
    if F and F.IsClassic then
        local okF, isC = pcall(F.IsClassic, F)
        if okF and isC == false then return false end
    end
    return cfgGet(TS.cfg.KEY_ENABLED, TS.cfg.DEF_ENABLED) ~= false
end

-- On a boat, a zeppelin, a world route or its pending leg: the docks and the
-- zeppelin towers are IN towns, and a stop there would walk off the platform.
function TS.Travelling(qe)
    local busy = false
    pcall(function() if AA.Transport and AA.Transport.Active and AA.Transport:Active() then busy = true end end)
    pcall(function()
        local N = AA.Navigation
        if N and (N._worldRoute ~= nil or N._worldRoutePending ~= nil) then busy = true end
    end)
    if type(qe) == "table" and (qe._xmap ~= nil or qe._xmapStep ~= nil) then busy = true end
    pcall(function()
        local QE = AA.QuestEngine
        if QE and QE._xmapRiding and QE._xmapRiding() then busy = true end
    end)
    return busy
end

-- May a stop START now? `qe` is the quest engine.
function TS:_mayStart(qe, t)
    if AA.paused then return false end
    -- An escort's NPC walks on without us: no town stop, no trainer trip, no buying.
    do
        local QE = AA.QuestEngine
        if QE and QE.EscortKeep and QE.EscortKeep("a town stop") then return false end
    end
    if AA.SafeBool and AA.SafeBool(false, UnitAffectingCombat, "player") then return false end
    if tri(UnitIsDeadOrGhost, "player") ~= false then return false end
    if tri(UnitOnTaxi, "player") == true then return false end
    if TS.Travelling(qe) then return false end
    if type(qe) == "table" then
        if qe._vendoring or qe._routeSvc or qe._sick or qe._vendorRetryAt or qe._ds then return false end
        -- The vendor gate's retry window (ours too: _latch sets it).
        if qe._vendorUntil and t and t < qe._vendorUntil then return false end
        if TS.BUSY_STATES[tostring(qe._state)] then return false end
    end
    if interactBusy() or visitHold() then return false end
    local busy = false
    pcall(function() busy = AA.Travel and AA.Travel.Busy and AA.Travel:Busy() and true or false end)
    if busy then return false end
    -- A quest dialog or a merchant window up is someone else's moment.
    for _, name in ipairs({ "QuestFrame", "GossipFrame", "MerchantFrame" }) do
        local shown = false
        pcall(function()
            local f = AA.Host[name]
            shown = f and f.IsShown and tri(f.IsShown, f) == true or false
        end)
        if shown then return false end
    end
    return true
end

-- THE ONE CALL. From QuestEngine:Tick, above the vendor gate. Answers a status
-- reason while a town stop owns the tick, nil otherwise. Never throws.
function TS:Gate(qe)
    local okG, why = pcall(TS._gate, TS, qe)
    if okG then return why end
    if not TS._gateWarned then
        TS._gateWarned = true
        logf("Warn", "town stop failed: %s", tostring(why))
    end
    return nil
end

function TS:_gate(qe)
    local t = now()
    local ep = TS._ep
    if not self:Enabled() then
        if ep then self:Abort("switched off") end
        return nil
    end
    if ep then
        -- In a fight the quest engine's own combat code has the character;
        -- the stop picks up where it left off afterwards.
        if AA.SafeBool and AA.SafeBool(false, UnitAffectingCombat, "player") then return nil end
        if TS.Travelling(qe) then self:Abort("a boat, zeppelin or world route took over") return nil end
        return self:_continue(ep, t)
    end
    if (t - (TS._checkAt or 0)) < TS.cfg.CHECK_S then return nil end
    TS._checkAt = t

    local px, py, pz = playerPos()
    local map = mapId()
    if not (px and py and map) then return nil end
    local town, hostile = self:_town(px, py, map)
    -- Seen outside a town: a town left behind is checked afresh next time.
    TS.Unlatch(self._latches, px, py, map, town ~= nil)
    if not town or hostile then return nil end
    if TS.Latched(self._latches, px, py, map) then return nil end
    if not self:_mayStart(qe, t) then return nil end

    local th = self:Thresholds()
    local needs = TS.Needs(self:Facts(), th)
    if not needs then return nil end
    local cands = self:_candidates(px, py, pz, map, th.reach)
    local skip = self:_skipSet({ tried = {}, map = map })
    local pick, what, serves = TS.Choose(cands, needs, { reach = th.reach, tried = skip, book = stockBook() })
    if not pick then
        local key = ("%d:%.0f:%.0f"):format(map, town.x, town.y)
        if not TS._noneSaid[key] then
            TS._noneSaid[key] = true
            logf("Info", "in a town (%s) and need %s, but no suitable merchant is known within "
                .. "%d yd -- not leaving town for it.", tostring(town.why), tostring(needs.why), th.reach)
        end
        self:_latch(town, qe, t)
        return nil
    end
    ep = { at = t, town = town, townWhy = "in a town (" .. tostring(town.why) .. ")", qe = qe,
           x = px, y = py, map = map, needs = needs, tried = {}, legs = 0, drop = {},
           -- Abandoned past here: the reach plus a margin, never under LEAVE_YD.
           leave = math.max(TS.cfg.LEAVE_YD, th.reach + 50) }
    TS._ep = ep
    self:_leg(ep, pick, what, serves, t)
    return self:_say(ep)
end

-- For a probe:  return AA.TownStop:Report()
function TS:Report()
    local ep = TS._ep
    if not ep then return ("idle enabled=%s"):format(tostring(self:Enabled())) end
    return ("%s phase=%s legs=%d walks=%d"):format(self:_say(ep), tostring(ep.phase),
        ep.legs or 0, ep.walks or 0)
end

function TS:Init()
    logf("Debug", "ready")
    return self
end

return TS
