-- aa/systems/looting.lua
-- Post-combat corpse work: loot dead enemies, then skin/herb/mine them.
--
-- Modelled on Baneto (MD/_vendor-source/Baneto Source.lua, 88,740 lines), which
-- is the reference implementation for this behaviour. The pieces taken from it,
-- with line numbers so the original can be re-read rather than re-guessed:
--
--   BANETO_SCAN_LOOT            :27854  nearest ObjectLootable within 50 yd, distance-sorted
--   BANETO_SCAN_SKINNING        :28217  nearest ObjectSkinnable, 5.5 yd to interact
--   BANETO_AttemptCombatLooting :11848  loots while STILL IN COMBAT (called from :11921)
--   state priority              :61113  LOOTING preempts SKINNING -- SKINNING aborts the
--                                       moment a loot candidate appears
--
-- === "HERB / MINE ENEMIES" IS ONE FLAG ===================================
--
-- The owner asked for looting AND for herbing/mining corpses. Those are not
-- three mechanics: in modern WoW ObjectSkinnable covers skinning a beast,
-- herbing a plant-type mob and mining an elemental. Which profession fires is
-- decided by the creature's type, server-side, off the same interact. So one
-- predicate serves all three and there is no profession branch here -- exactly
-- how Baneto does it (its "SKINNING" state gathers all three).
--
-- === BUT "WHICH PROFESSION" IS NOT "WHETHER YOU HAVE ONE" ================
--
-- That reasoning has a hole, and it cost a whole session. It is sound about
-- WHICH profession fires. It says nothing about a character who has NONE of
-- them -- and for that character the interact does nothing at all, which is
-- indistinguishable from a slow server. So the bot walked to the corpse,
-- waited, timed out, blacklisted it for 60s, and came back the moment the TTL
-- expired. For ever.
--
-- MEASURED on a live 1.60 client, 2026-09-25 -- a Warlock with Alchemy,
-- Herbalism, First Aid, Fishing and Cooking, and NO Skinning:
--
--   10:38:25 Gathering from Black Dragon Whelp
--   10:38:27 skin done: Black Dragon Whelp          <- it was not
--   10:38:41 Gathering from Black Dragon Whelp
--   10:40:08 skin timed out -- ignoring it for 120s
--   10:41:01 Gathering from Black Dragon Whelp      <- back again
--
-- Every one of those corpses read lootable=false, skinnable=true. To the owner
-- watching it, that is "the bot keeps trying to loot bodies with no loot", and
-- that is exactly what it was.
--
-- WHICH PROFESSIONS COUNT DEPENDS ON THE GAME. Herbing and mining CORPSES
-- arrived in Cataclysm; on a 1.60 client a skinnable corpse means Skinning and
-- nothing else, so having Herbalism (as that Warlock did) must not qualify.
-- Retail keeps all three, because there the flag really does cover all three.
--
-- === THE TWO GUID SETS ===================================================
--
-- Baneto keeps a skinnedlist and a blacklist because both failure modes are
-- real and neither is self-correcting: a corpse stays skinnable-looking for a
-- moment after a successful skin (so without the first set you re-skin forever),
-- and an unreachable corpse never stops being lootable (so without the second
-- you walk at it until the corpse despawns). Both are kept, both keyed by GUID
-- rather than pointer -- a pointer is a session address and is reused.
local Host, AA = ...

local LOG = "Looting"

local Looting = {
    _state = "idle",       -- idle | moving | acting
    _target = nil,         -- { ptr, guid, x, y, z, mode }
    _startedAt = nil,
    _scanAccum = 0,
    _looted = {},          -- [guid] = expiry
    _skinned = {},         -- [guid] = expiry
    _failed = {},          -- [guid] = expiry
    -- [guid] = how many times this corpse has already defeated us. Drives an
    -- ESCALATING backoff, because a flat retry on a corpse we can never loot is
    -- an infinite annoyance -- see FAIL_TTL.
    _failCount = {},
    -- LOOT DEBUG IN CHAT (see the block above generalBagCount).
    _said = {},            -- ["<guid>|<reason>"] = expiry: one chat line per corpse+reason
    _sayTimes = {},        -- recent chat-line timestamps, for the burst limit
    _seen = {},            -- [guid] = first time a flagless corpse was seen
    _lastWindow = nil,     -- { slots, at }: the last loot window we read
}

-- V2's AA.Config has NO RegisterDefaults. V1's did, and porting its call
-- across verbatim is what made this module fail to load on first deploy --
-- "attempt to call a nil value". The gatherer records the same gap at
-- script.lua:23 and flight.lua:526 guards for it. V2's convention is that a
-- default is supplied at the READ site, so they live in one table here and
-- every read goes through cfg(). Reading with NO default is the worse half of
-- the same bug: Get returns nil, nil is falsy, and an enabled-by-default
-- system silently never runs.
local DEFAULTS = {
    enabled = true,
    skinning = true,        -- also skin/herb/mine the corpse after looting it
    -- Owner: "autoloot should only work for things WE kill". Defaults ON, and
    -- now governs LOOTING as well as skinning -- it previously only restricted
    -- skinning, so the bot would walk to and open any corpse it was allowed to,
    -- including kills that were nothing to do with it.
    only_own_mobs = true,
    notice_range = 50,      -- yd: how far away a corpse is worth walking to (Baneto: 50)
    min_free_bags = 2,      -- refuse to start with fewer free slots than this
    loot_in_combat = false, -- Baneto loots mid-fight; off by default, it costs you the fight
}

local function cfg(key)
    return AA.Config:Get("looting." .. key, DEFAULTS[key])
end

-- === CAN THIS CHARACTER GATHER A CORPSE AT ALL? =========================
--
-- See the header. Skill line ids, not localised names: GetProfessionInfo's
-- `name` is translated and a string compare would silently answer "no
-- Skinning" on every non-English client.
--
--   393 Skinning     182 Herbalism     186 Mining
--
-- Classic wants Skinning ALONE. Corpse herbing and mining are Cataclysm+, so
-- on a 1.60 client a skinnable corpse is a skinning corpse and a Herbalist
-- must not qualify for it -- which is the exact character the bug was found on.
local SKIN_LINES_CLASSIC = { [393] = true }
-- Skinning Knife, Keen Skinning Knife (aa/data/classic_beta/item_names.lua).
local SKINNING_KNIVES = { 7005, 269716 }
local SKIN_LINES_RETAIL  = { [393] = true, [182] = true, [186] = true }

-- Cached, because this is read inside the corpse scan. 30s rather than for the
-- session: professions are learned mid-session, rarely but really, and a bot
-- that ignores every corpse until /reload after the user trains Skinning is a
-- support ticket nobody would connect to this.
local PROF_TTL = 30
local _profAt, _canGather = nil, nil

local function canGatherCorpses()
    local now = GetTime and GetTime() or 0
    if _profAt and (now - _profAt) < PROF_TTL then return _canGather end

    -- UNREADABLE MEANS YES. If the profession APIs cannot be reached we must
    -- not silently stop gathering for everyone -- the failure this replaces
    -- (chasing corpses forever) is annoying, but refusing to skin on a
    -- skinner's character because one API moved is worse and far harder to
    -- spot. Same fail-open rule as the kill-credit gate below.
    local want = (AA.Flavour and AA.Flavour.IsRetail and AA.Flavour:IsRetail())
        and SKIN_LINES_RETAIL or SKIN_LINES_CLASSIC
    local found, readable = false, false
    pcall(function()
        if type(GetProfessions) ~= "function"
            or type(GetProfessionInfo) ~= "function" then return end
        local slots = { GetProfessions() }
        for i = 1, #slots do
            local idx = AA.Unwrap(slots[i])
            if type(idx) == "number" then
                -- name, icon, rank, maxRank, numSpells, spelloffset, skillLine
                local _, _, _, _, _, _, line = GetProfessionInfo(idx)
                line = AA.UnwrapNum and AA.UnwrapNum(line) or AA.Unwrap(line)
                if want[line] then found = true end
            end
        end
        -- LAST, NOT FIRST. Setting this before the calls meant an API that
        -- EXISTS but THROWS read as "enumerated fine, found nothing" -- a
        -- definite no built out of a failed question, which is the one thing
        -- the fail-open above exists to prevent. Reaching this line is the only
        -- proof the enumeration actually completed.
        readable = true
    end)

    -- A SKINNER WITHOUT A KNIFE CANNOT SKIN (owner, 2026-11-05: "bot is waiting
    -- around a lot trying to skin"). Measured live: Skinning 3 known, 0 Skinning
    -- Knives, "skin timed out on Stonetusk Boar" every 10 s. Classic only; retail
    -- needs no tool. Bags and worn items both count. An unreadable count is a
    -- question, so it is not a "no knife".
    local noKnife = false
    if found and not (AA.Flavour and AA.Flavour.IsRetail and AA.Flavour:IsRetail()) then
        pcall(function()
            local count = (C_Item and C_Item.GetItemCount) or GetItemCount
            if type(count) ~= "function" then return end
            local have = 0
            for i = 1, #SKINNING_KNIVES do
                local n = AA.UnwrapNum and AA.UnwrapNum(count(SKINNING_KNIVES[i])) or tonumber(count(SKINNING_KNIVES[i]))
                if type(n) ~= "number" then return end
                have = have + n
            end
            noKnife = have == 0
        end)
    end

    _canGather = (not readable) or (found and not noKnife)
    _profAt = now
    if noKnife then
        AA.Log:Debug(LOG, "skinning is known but there is no Skinning Knife in the bags or worn, "
            .. "so skinnable corpses will be ignored (re-checked every %ds)", PROF_TTL)
    elseif not _canGather then
        AA.Log:Debug(LOG, "no gathering profession for corpses, skinnable corpses will be ignored "
            .. "(re-checked every %ds)", PROF_TTL)
    end
    return _canGather
end

-- Baneto's BANETO_SKINNING_DISTANCE is 5.5. The extra half-yard over a round 5
-- is not decoration -- the interact fails at the boundary and the retry costs a
-- whole approach, so it is cheaper to stand slightly too close.
local INTERACT_RANGE = 5.5
local SCAN_INTERVAL  = 0.5   -- s between scans; corpses do not move
local ACT_TIMEOUT    = 15    -- s: stop this attempt on one corpse (it comes straight back, see FAIL_TTL)
local MOVE_TIMEOUT   = 40    -- s: ditto for the approach
local DONE_TTL       = 300   -- s to remember a finished corpse (longer than despawn)
local FAIL_TTL       = 5     -- s to ignore a corpse that would not cooperate,
                             -- DOUBLING on each further failure (see _finish).
                             -- Owner, 2026-11-06: loot must always be obtained, so a failed
                             -- corpse comes back within seconds, for as long as it exists.
-- A corpse despawns in roughly five minutes, so this ceiling is "for the rest
-- of that body's life" without pretending to be permanent -- the guid is
-- recycled by the server and a permanent blacklist would eventually refuse a
-- brand new corpse that happened to reuse the number.
local FAIL_TTL_MAX   = 20

-- Creature types that report skinnable but yield nothing. Baneto filters
-- "Mechanical" and "Not specified" by name (and carries a German locale string
-- alongside, which is the tell that this is a localised read). Reading a
-- localised type name and comparing it to an English literal is a bug waiting
-- for a German client, so this filters on the NUMERIC creature type instead.
-- Unreadable means "allow": a wasted interact costs ACT_TIMEOUT, a
-- wrongly-skipped corpse costs the hide.
--
-- MECHANICAL IS 9. It was 10 here, which is "Not specified" -- V1 excluded BOTH
-- ("skin excludes creature types 9 (Mechanical) / 10 (Not specified)",
-- MD/02-engine/engine-architecture.md:928) and this file kept the wrong half of
-- that pair, so the one id it did carry named the wrong type. The order is the
-- client's own and is not ours to choose: aa/ported/utils/lists.lua:58 is
-- indexed by this same id and its 9th entry is "Mechanical".
local CREATURE_TYPE_MECHANICAL = 9

-- Squared yards of slack when asking "is Navigation still walking to OUR
-- corpse?" -- see the displacement check in _tickMoving. Three yards: a leg
-- aimed within that of the body is the same walk as far as this system is
-- concerned, and INTERACT_RANGE is wider still.
local ROUTE_DRIFT_SQ = 3 * 3

-- === THE BODY IS NOT WHERE IT WAS READ (tester, 2026-11-23) ==============
-- A mob that dies while fleeing, or one a mage Novas, backs off from and
-- kills, is read at the pick somewhere it no longer is: the position settles
-- after the death. The approach used to walk to the pick-time point, then
-- interact from out of range three times and wait out ACT_TIMEOUT, standing
-- still. Now the walk follows the live position (_tickMoving re-routes when
-- it moved more than ROUTE_DRIFT_SQ from the leg's end) and the interact
-- never fires from beyond INTERACT_RANGE -- it walks closer instead, capped.
local REROUTE_MAX  = 6   -- re-routes of one approach to a body that moved
local CLOSE_IN_MAX = 3   -- short walks from "acting" to a body still out of range

-- === IN RANGE IS MEASURED TO THE CENTRE, NOT THE EDGE (tester #103) ======
-- On Forever the object manager's `distance` is surface to surface: centre
-- distance minus both combat reaches ([CBAPI-30.1]). A Raging Cliff Stormer
-- read "3.5yd" -- inside INTERACT_RANGE -- so three interacts fired from where
-- the loot cursor never showed, none opened a window, and the bot stood out
-- ACT_TIMEOUT; one interact from on top of the body looted first time.
-- Baneto walks until the player is within 5 yd of the corpse's CENTRE in 3D
-- (BANETO_PlayerPosition(x, y, z, 5)) and only then interacts. Forever does
-- the same. Retail keeps `distance` against INTERACT_RANGE, as before.
local LOOT_REACH = 5.0

-- Player to the body's centre in 3D, or nil (retail, or anything unreadable --
-- then the caller falls back to the old `distance` test: a nil is a question).
local function centreDist(t)
    if AA.Flavour and AA.Flavour.IsRetail and AA.Flavour:IsRetail() then return nil end
    if not (t and t.x and t.y and t.z) then return nil end
    local OM = AA.ObjectManager
    if not (OM and OM.GetPlayerPosition) then return nil end
    local ok, px, py, pz = pcall(OM.GetPlayerPosition, OM)
    if not ok or type(px) ~= "number" or type(py) ~= "number" or type(pz) ~= "number" then
        return nil
    end
    return math.sqrt((t.x - px) ^ 2 + (t.y - py) ^ 2 + (t.z - pz) ^ 2)
end

-- === HELPERS =============================================================

-- PROTECTED, like every other trait read in this file. `pointer` is a lazy
-- field too, and reading it bare threw straight through _scan: caught by
-- tools/test_looting_haswork.lua, whose all-reads-throw corpse killed the whole
-- scan from inside ptrOf while HasWork (which pcalls per corpse) survived.
--
-- LAUNDERED, NOT CONVERTED. AA.Unwrap is a pass-through for anything that is
-- not a Secret Value, so ObjectInteract still receives the REAL pointer --
-- handing a native anything else is a memory access violation no pcall catches.
local function ptrOf(obj)
    if type(obj) ~= "table" then return obj end
    local v
    if not pcall(function() v = obj.pointer end) then return nil end
    return AA.Unwrap(v)
end

-- Every one of these is a LAZY field on the engine's object table: it computes on
-- access and, under ForceTaint_Strong, can hand back a Secret Value that throws
-- the instant it is compared or tested for truth. pcall + launder, always.
local function field(obj, name)
    if type(obj) ~= "table" then return nil end
    local v
    local ok = pcall(function() v = obj[name] end)
    if not ok then return nil end
    return AA.Unwrap(v)
end

local function fieldNum(obj, name)
    local v = field(obj, name)
    if type(v) == "number" then return v end
    return nil
end

-- A REAL server GUID looks like "Creature-0-4618-0-..." / "Player-..." . The
-- prefix is the object KIND, and both facts below depend on telling a real one
-- from the pointer fallback.
local function guidKind(g)
    if type(g) ~= "string" then return nil end
    return g:match("^(%a+)%-")
end

-- Returns guid, isReal.
--
-- isReal MATTERS. The pointer fallback is fine for the local dedupe sets (they
-- carry TTLs, so a reused pointer self-heals) but it is NOT a server GUID and
-- can never match one. KillCredit is keyed on combat-log GUIDs, so asking it
-- about a pointer-string always answers "not ours" -- which, with
-- only_own_mobs on, would skip that corpse forever. Callers must not enforce
-- ownership on a guid that is not real.
local function guidOf(obj)
    local g = field(obj, "guid")
    if type(g) == "string" then return g, true end
    -- Fall back to the pointer's own string form. Weaker (a pointer is reused
    -- across a session) but the sets carry TTLs, so a collision self-heals
    -- rather than permanently hiding a corpse.
    local p = ptrOf(obj)
    if p ~= nil then return tostring(p), false end
    return nil, false
end

local function expired(set, guid, now)
    local until_ = set[guid]
    if not until_ then return true end
    if now >= until_ then set[guid] = nil return true end
    return false
end

-- Periodic sweep so the three sets cannot grow without bound over a long
-- session. Each entry is a string key and a number; a few thousand is harmless,
-- but a bot left running overnight in a dense area is not a few thousand.
local function sweep(set, now)
    for guid, until_ in pairs(set) do
        if now >= until_ then set[guid] = nil end
    end
end

-- === LOOT DEBUG IN CHAT =================================================
--
-- Owner, 2026-10-15: "we also need debug for looting in the chat... what its
-- looting, where, and if it doesnt loot, why?" ONE SWITCH, Settings > Combat >
-- "Loot debug" (combat.loot_debug, default OFF), read at call time. ON: one
-- AA.Log:Info line per event, which reaches chat. OFF: nothing at all -- the
-- existing Looting log lines are untouched either way.
--
-- Two limits keep it readable: a reason is printed ONCE per corpse (the _said
-- table, keyed guid|reason, expiring with the corpse), and the chat never gets
-- more than CHAT_BURST lines in CHAT_WINDOW seconds. A line the burst limit
-- drops does not consume its key, so a skip reason simply appears on the next
-- scan instead.
local CHAT_BURST, CHAT_WINDOW = 3, 1.0
local SAY_TTL = 300             -- s: a corpse's reasons stay "said" this long
local PAUSE_SAY_EVERY = 10      -- s: combat / full-bags notices

function Looting.DebugOn()
    local on = false
    pcall(function() on = AA.Config:Get("combat.loot_debug", false) and true or false end)
    return on
end

-- "2x Linen Cloth, Wolf Meat, 12 Copper". slots = { {kind, name, count}, ... }.
-- A slot whose name could not be read is "unknown item": a nil is a question,
-- never a definite "nothing".
function Looting.FormatItems(slots)
    if type(slots) ~= "table" or #slots == 0 then return "nothing" end
    local parts = {}
    for i = 1, #slots do
        local s = slots[i]
        local nm = type(s) == "table" and s.name or nil
        if type(nm) ~= "string" or nm == "" then
            nm = "unknown item"
        else
            nm = nm:gsub("[\r\n]+", " ")
        end
        local n = type(s) == "table" and s.count or nil
        if type(s) == "table" and s.kind ~= "money" and type(n) == "number" and n > 1 then
            parts[#parts + 1] = ("%dx %s"):format(n, nm)
        else
            parts[#parts + 1] = nm
        end
    end
    return table.concat(parts, ", ")
end

-- "Giant Grizzled Bear (12 yd, -9123, 210) -- going to loot"
function Looting.FormatTarget(name, dist, x, y, verb)
    if type(name) ~= "string" or name == "" then name = "corpse" end
    local where = {}
    if type(dist) == "number" then where[#where + 1] = ("%d yd"):format(dist + 0.5) end
    if type(x) == "number" and type(y) == "number" then
        where[#where + 1] = ("%d, %d"):format(x, y)
    end
    local w = (#where > 0) and (" (" .. table.concat(where, ", ") .. ")") or ""
    return ("%s%s -- going to %s"):format(name, w, verb or "loot")
end

-- Reads the open loot window into slots, or nil when it is empty/unreadable.
-- Link first (item name between the brackets), then the slot's own name; the
-- money slot's name is the coin text. Descending is not needed: it only reads.
function Looting._readLootWindow()
    local n
    pcall(function() n = AA.UnwrapNum(GetNumLootItems()) end)
    if type(n) ~= "number" or n < 1 then return nil end
    local slots = {}
    for i = 1, n do
        local kind, name, count = "item", nil, nil
        pcall(function()
            local st = GetLootSlotType and AA.Unwrap(GetLootSlotType(i))
            if st == 2 then kind = "money" end
            local link = GetLootSlotLink and AA.Unwrap(GetLootSlotLink(i))
            if type(link) == "string" then name = link:match("%[(.-)%]") end
            local _, iname, qty = GetLootSlotInfo(i)
            iname, qty = AA.Unwrap(iname), AA.Unwrap(qty)
            if not name and type(iname) == "string" then name = iname end
            if type(qty) == "number" then count = qty end
        end)
        slots[#slots + 1] = { kind = kind, name = name, count = count }
    end
    return slots
end

local function nameOf(obj)
    local n = field(obj, "name")
    if type(n) == "string" and n ~= "" then return n end
    return "corpse"
end

-- Returns true when a line was printed. guid may be nil for a notice that is
-- not about one corpse (combat, full bags); ttl is how long the key stays said.
function Looting:_say(guid, key, ttl, fmt, ...)
    if not Looting.DebugOn() then return false end
    local now = GetTime()
    local k = tostring(guid or "*") .. "|" .. tostring(key)
    local exp = self._said[k]
    if exp and now < exp then return false end
    local fresh = {}
    for _, t in ipairs(self._sayTimes) do
        if now - t < CHAT_WINDOW then fresh[#fresh + 1] = t end
    end
    self._sayTimes = fresh
    if #fresh >= CHAT_BURST then return false end
    local ok, msg = pcall(string.format, fmt, ...)
    if not ok then return false end
    fresh[#fresh + 1] = now
    self._said[k] = now + (ttl or SAY_TTL)
    pcall(function() AA.Log:Info("Loot", "%s", msg) end)
    return true
end

-- Why a corpse in range is being passed over.
function Looting:_why(obj, guid, key, fmt, ...)
    return self:_say(guid, key, SAY_TTL, "skipping %s: " .. fmt, nameOf(obj), ...)
end

-- The nearest corpse that looks lootable and in range, for the pause notices.
function Looting:_pendingCorpse()
    local OM = AA.ObjectManager
    if not OM or not OM.Dead then return nil end
    local ok, list = pcall(function() return OM:Dead() end)
    if not ok or type(list) ~= "table" then return nil end
    local range = tonumber(cfg("notice_range")) or DEFAULTS.notice_range
    local now = GetTime()
    for i = 1, #list do
        local o = list[i]
        local g = guidOf(o)
        local d = fieldNum(o, "distance")
        if g and d and d <= range and field(o, "lootable") == true
           and expired(self._looted, g, now) and expired(self._failed, g, now) then
            return o, d
        end
    end
    return nil
end

function Looting:_sayPaused(why)
    -- Cheap exit first: this runs every 0.1s tick while paused.
    local said = self._said["*|" .. why]
    if said and GetTime() < said then return end
    local o, d = self:_pendingCorpse()
    if not o then return end
    self:_say(nil, why, PAUSE_SAY_EVERY, "not looting %s (%d yd) yet: %s",
        nameOf(o), d + 0.5, (why == "combat") and "in combat" or "bags full")
end

-- How many GENERAL-PURPOSE bags this client has, the client's own answer.
-- Retail publishes 4 (backpack plus bags 1-4) and puts the reagent bag beyond
-- it at `NUM_BAG_SLOTS + 1` .. `+ NUM_REAGENTBAG_SLOTS`. See the block above
-- `_freeBagSlots` for why the distinction is load-bearing.
local function generalBagCount()
    local n = AA.UnwrapNum(NUM_BAG_SLOTS)
    return (type(n) == "number" and n >= 0) and n or 4
end

-- Public wrapper. AA.State's SELL provider needs this and reaching into another
-- system's underscore method would be a dependency nobody could see; this makes
-- it a declared one. Same laundering, same 99-on-unreadable fallback.
function Looting:FreeBagSlots()
    return self:_freeBagSlots()
end

-- TOTAL slots across the backpack and the general-purpose bags -- the ceiling
-- for the "sell when this many free" setting, so the box cannot be set to a
-- number the character can never reach (owner, 2026-08-05: "1 - (users max)").
--
-- Same bound as `_freeBagSlots` below and for the same reason: the reagent bag
-- is not capacity this system can ever use, so counting it would let the slider
-- go above what the free-slot reader can ever return.
--
-- Returns nil when unreadable rather than a guess: the caller then falls back
-- to a safe fixed ceiling instead of silently clamping to a wrong maximum.
function Looting:TotalBagSlots()
    local total = 0
    local ok = pcall(function()
        local C = C_Container
        local numSlots = C and C.GetContainerNumSlots
        if not numSlots then return end
        -- THE SAME FAMILY BOUND AS _freeBagSlots, because the comment above
        -- requires it: this is the ceiling for the "sell when this many free"
        -- setting, so counting a quiver's six slots here would let the slider go
        -- above anything the free-slot reader can ever return. GetContainerNumSlots
        -- does not report the family, so it is read from the free-slots call.
        local freeOf = C and C.GetContainerNumFreeSlots
        for bag = 0, generalBagCount() do
            local n = AA.UnwrapNum(numSlots(bag))
            local family
            if freeOf then
                local _, f = freeOf(bag)
                family = AA.UnwrapNum(f)
            end
            if n and (not family or family == 0) then total = total + n end
        end
    end)
    if not ok or total <= 0 then return nil end
    return total
end

-- === WHY THIS COUNTS BAGS ITSELF AND NOT `CalculateTotalNumberOfFreeBagSlots` ===
--
-- ~~The client will total it for us.~~ **REVERTED 2026-09-21, MEASURED ON THE
-- OWNER'S RETAIL CLIENT.** That function counts the **REAGENT BAG**, and a
-- reagent bag cannot hold loot, junk, or anything this system is asked about:
--
--     bag 0  Backpack                     16 slots,  0 free
--     bag 1-4 Shrouded Cloth Bag       4x 30 slots,  1 free  (total)
--     bag 5  Simply Stitched Reagent Bag  32 slots, 27 free
--
--     CalculateTotalNumberOfFreeBagSlots()  ->  28    <- counts bag 5
--     sum of bags 0-4                       ->   1    <- the honest number
--
-- With genuinely-full bags this answered 28, so **Auto Destroy never fired**:
-- `destroying.lua` returns when `freeSlots() > destroy_free_slots`, and 28 > 10.
-- Auto Sell's `sell_free_slots` and every "bags full" decision in this file were
-- wrong by the same 27. The adoption note said the API "cannot miss a bag the
-- client counts and we do not (a reagent bag...)" -- on retail that is exactly
-- backwards: the reagent bag is the one bag that MUST NOT count.
--
-- The `free, family` second return is NOT the way to spot it either -- measured
-- on the same client, the reagent bag reports **family 0**, the same as the
-- backpack. Bag INDEX is the only reliable signal.
--
-- So: loop, bounded by `NUM_BAG_SLOTS` rather than a hard-coded 4. That is the
-- general-purpose bag count the client itself publishes (4 on retail, with the
-- reagent bag living at `NUM_BAG_SLOTS + 1` .. `+ NUM_REAGENTBAG_SLOTS`), so a
-- build that adds a real fifth bag slot is followed automatically -- which was
-- the only legitimate half of the original argument for the API.
function Looting:_freeBagSlots()
    local free = 0
    local ok = pcall(function()
        local C = C_Container
        local numSlots = C and C.GetContainerNumFreeSlots
        -- 99, NOT a fall-through to 0. Returning early here left `free` at 0 and
        -- `ok` at true, so "there is no API to ask" answered BAGS FULL -- the
        -- exact opposite of the pcall-failure path two lines below, which
        -- answers 99 = unreadable, do not block. The two adjacent branches
        -- contradicted each other. Unreachable on both measured flavours
        -- (GetContainerNumFreeSlots is in the classic_beta capture,
        -- MD/classic_beta/captures/api-capture.md:2849, and retail has it), but
        -- the readers act on the answer: fishing.lua:1881 calls AA.StopBot on it
        -- and skips its own legacy-global bag loop.
        if not numSlots then free = 99; return end
        -- === THE SAME BUG HAD A SECOND DOOR =============================
        --
        -- The note above fixed "there is no API to ask" answering BAGS FULL.
        -- It did not fix "the API is here and every bag answered nil", which
        -- left `free` at 0 with `ok` true and said exactly the same wrong
        -- thing.
        --
        -- Measured live 2026-09-28, one second after the bot started:
        --
        --   16:28:06 [Core] Bot started.
        --   16:28:07 [QuestEngine] bags are full and 'Sell at a vendor when
        --            bags are full' is on, but Auto Sell ... is off
        --
        -- and the bags at that moment held 22 free slots of 26, against a
        -- threshold of 3. The container API is simply not answering yet that
        -- early. The owner's report was "logs in chat dont seem right lol?".
        --
        -- A nil is a QUESTION. Not one bag answering means the bags are
        -- UNREADABLE, which is 99 -- do not block on it -- and never 0.
        -- === A QUIVER IS NOT BAG SPACE ==================================
        --
        -- GetContainerNumFreeSlots answers TWO values: the count, and the bag's
        -- FAMILY. Family 0 is general purpose; anything else is a restricted
        -- bag -- a quiver, an ammo pouch, a soul bag, a herb bag -- which can
        -- hold only its own kind and can never take loot.
        --
        -- Measured live 2026-09-28 on a hunter, while the owner reported "its
        -- still attacking mobs for grind and looting, but bags are full??":
        --
        --   bag 0: slots=20  free=0  family=0     <- the backpack, FULL
        --   bag 1: slots=6   free=5  family=1     <- the quiver
        --   Looting:FreeBagSlots() = 5
        --
        -- Five free slots that could only ever hold arrows were being counted
        -- as room for loot, so _bagsOk said there was space, looting opened
        -- every corpse it could not empty, and each one timed out after eight
        -- seconds and blacklisted the creature for sixty:
        --
        --   loot timed out on Mangy Nightsaber -- skipping it.
        --   Mangy Nightsaber failed 1 time(s) -- ignoring it for 60s.
        --
        -- The file already excludes the REAGENT bag one line up, in
        -- generalBagCount, for exactly this reason. That bound was drawn by bag
        -- INDEX, which catches retail's reagent slot and nothing else; classic
        -- puts its restricted bags in the ordinary slots, so the family is the
        -- only thing that can tell them apart.
        --
        -- AN UNREADABLE FAMILY IS COUNTED. It is the pre-existing behaviour and
        -- the cheaper mistake: over-counting wedges looting (measured above),
        -- but that only happens on a build that answers the count and withholds
        -- the family, whereas refusing to count on a nil would report 0 free on
        -- any build that does not return a family at all -- which reads as bags
        -- full, the exact failure the 99 below exists to prevent.
        local answered = 0
        for bag = 0, generalBagCount() do
            local n, family = numSlots(bag)
            n = AA.UnwrapNum(n)
            family = AA.UnwrapNum(family)
            if n then
                answered = answered + 1
                if not family or family == 0 then free = free + n end
            end
        end
        if answered == 0 then free = 99 end
    end)
    if not ok then return 99 end   -- unreadable: do not block on it
    return free
end

-- "Is there room for what a corpse would give us?" -- the one refusal that is
-- about the BAGS rather than about a corpse, so it lives beside the counter
-- instead of inside the per-corpse filter.
--
-- SHARED because update() gates on it before it scans and HasWork must gate on
-- exactly the same thing: a HasWork that promised work the very next tick
-- refuses is the freeze it was written to end.
--
-- tonumber, because the setting comes back from config and a COMPARISON against
-- a string throws (and against a Secret Value throws harder) -- which would take
-- the whole tick out rather than merely mis-answering.
function Looting:_bagsOk()
    local need = tonumber(cfg("min_free_bags")) or DEFAULTS.min_free_bags
    local free = self:_freeBagSlots()
    if free >= need then return true end
    -- === THE RESERVE IS FOR QUEST LOOT, SO QUEST LOOT MAY USE IT ==========
    -- 2026-10-19, 06-10 Durotar step 39: a 16-slot backpack with one slot
    -- free, and Lieutenant Benedict's corpse holds Benedict's Key -- the
    -- quest item the next step's chest needs. With min_free_bags = 2 nothing
    -- was looted at all. While a quest in the log still wants an ITEM, the
    -- last slots are opened up (an unreadable log keeps the reserve).
    return free >= 1 and self:_questWantsItem() == true
end

-- Does any quest in the log still want an item objective? true / false / nil.
-- Read at most once every 5 s.
function Looting:_questWantsItem()
    local t = GetTime()
    if self._qwiAt and (t - self._qwiAt) < 5 then return self._qwi end
    self._qwiAt = t
    local v
    pcall(function()
        local QS = AA.QuestState
        if not (QS and QS.Log and QS.Objectives) then return end
        v = false
        for _, q in ipairs(QS:Log() or {}) do
            local id = q.questID or q.id
            for _, o in ipairs(QS:Objectives(id) or {}) do
                if o.type == "item" and o.finished ~= true then v = true return end
            end
        end
    end)
    self._qwi = v
    return v
end

-- === FULL BAGS STILL OPEN A QUEST CORPSE (owner, 2026-10-20) ============
--
-- "the bot just killed Benedict, all good, but it didnt loot the key due to
-- full bags, at this point the bot should defo sacrifice a junk item for a
-- quest item lol!" -- 0 free slots, so _bagsOk refused every corpse and the
-- loot window that would have shown Benedict's Key was never opened.
--
-- Below the reserve, a corpse is still worth opening when it may hold a quest
-- item: any corpse while a quest in the log wants an ITEM objective, or a
-- corpse whose name a quest objective / title names (Lieutenant Benedict,
-- whose kill objective is already finished but whose key opens the chest).
-- The open window is then handled by _questLootPass: a quest item gets a
-- junk item destroyed for it, anything else is left and the corpse closed.
-- Skinning is never done this way (it needs a slot and wants no quest item).
-- An unreadable quest log answers false: no quest, no reason to open it.
function Looting:_questOnlyOk()
    local names = self:_questNames()
    return type(names) == "table" and (names.wantsItem or #names > 0)
end

-- Lower-cased quest titles and objective texts, plus wantsItem. Read at most
-- once every 5 s; nil when the log cannot be read.
function Looting:_questNames()
    local t = GetTime()
    if self._qnAt and (t - self._qnAt) < 5 then return self._qn end
    self._qnAt = t
    local out
    pcall(function()
        local QS = AA.QuestState
        if not (QS and QS.Log and QS.Objectives) then return end
        local acc = { wantsItem = false, items = {} }
        for _, q in ipairs(QS:Log() or {}) do
            local id = q.questID or q.id
            if type(q.title) == "string" and q.title ~= "" then acc[#acc + 1] = q.title:lower() end
            for _, o in ipairs(QS:Objectives(id) or {}) do
                if type(o.text) == "string" and o.text ~= "" then acc[#acc + 1] = o.text:lower() end
                if o.type == "item" and o.finished ~= true then
                    acc.wantsItem = true
                    if type(o.text) == "string" and o.text ~= "" then acc.items[#acc.items + 1] = o.text:lower() end
                end
            end
        end
        out = acc
    end)
    self._qn = out
    return out
end

-- May this corpse hold a quest item? See _questOnlyOk.
function Looting:_questCorpse(obj)
    local names = self:_questNames()
    if type(names) ~= "table" then return false end
    if names.wantsItem then return true end
    local n = field(obj, "name")
    if type(n) ~= "string" or n == "" then return false end
    n = n:lower()
    for i = 1, #names do
        if names[i]:find(n, 1, true) then return true end
    end
    return false
end

-- === ITEMS THE CLIENT WILL REFUSE: UNIQUE AND ALREADY CARRIED ============
--
-- Owner, 2026-11-09 02:50: "can only carry 1, but trying to loot a second".
-- The window listed Dull Storm Orb (Unique, begins a quest, kept for the guide)
-- while we already carried one. The quest pass saw a quest item and LootSlot'd
-- it every 0.5 s ("You can't carry any more of those items." x N, ERR_ITEM_MAX_COUNT),
-- each pass restarting the corpse's timeout, then the corpse was filed as
-- UNREACHABLE and retried. A refusal is "nothing more to take", not a failure.
--
-- Two layers, both fail OPEN (a nil is a question, never a "no"):
--   1. BEFORE: a slot whose item is Unique (N) and GetItemCount(id, true) >= N
--      is not LootSlot'd. Unknown uniqueness or unknown count -> try it once.
--   2. AFTER: UI_ERROR_MESSAGE ERR_ITEM_MAX_COUNT / ERR_INV_FULL marks the item
--      refused for REFUSE_TTL, so the same item is never tried twice.
-- A window whose every remaining item slot is refused is closed and its corpse
-- filed DONE (not failed).
local REFUSE_TTL = 600
Looting._refused = Looting._refused or {}     -- [itemId] = expiry (GetTime)
Looting._refLogged = Looting._refLogged or {} -- [itemId] = true, one log line per id

local function linkOf(i)
    local link
    pcall(function() link = GetLootSlotLink and AA.Unwrap(GetLootSlotLink(i)) end)
    if type(link) == "string" then return link end
    return nil
end

local function idOfLink(link)
    if type(link) ~= "string" then return nil end
    return tonumber(link:match("item:(%d+)"))
end

-- How many we carry (bank included, as the uniqueness rule counts it). nil = unknown.
function Looting._carried(id)
    local n
    pcall(function()
        local I = C_Item
        if I and I.GetItemCount then n = AA.UnwrapNum(I.GetItemCount(id, true))
        elseif GetItemCount then n = AA.UnwrapNum(GetItemCount(id, true)) end
    end)
    return n
end

-- The carry limit of an item: 0 = definitely not unique, N = "Unique (N)" / plain
-- Unique (1), nil = cannot tell. slot (optional) lets the loot tooltip answer
-- when no uniqueness API exists on this flavour.
function Looting._uniqueLimit(id, slot)
    if not id then return nil end
    local I = C_Item
    local fns = { I and I.GetItemUniquenessByID, GetItemUniquenessByID,
                  I and I.GetItemUniqueness, GetItemUniqueness }
    for k = 1, 4 do
        local fn = fns[k]
        if fn then
            local ok, a, b, c = pcall(fn, id)
            if ok then
                a = AA.Unwrap(a)
                if a == true then
                    c = AA.UnwrapNum(c)
                    return (c and c > 0) and c or 1
                elseif a == false then return 0
                elseif type(a) == "number" then return (a > 0) and a or 0 end
            end
        end
    end
    -- Tooltip line "Unique" / "Unique (N)" (Unique-Equipped does not match).
    local limit
    pcall(function()
        local TI = C_TooltipInfo
        if not (slot and TI and TI.GetLootItem) then return end
        local d = TI.GetLootItem(slot)
        for _, ln in ipairs(d and d.lines or {}) do
            local txt = AA.Unwrap(ln.leftText)
            if type(txt) == "string" then
                if txt == "Unique" then limit = 1 return end
                local n = txt:match("^Unique %((%d+)%)$")
                if n then limit = tonumber(n) return end
            end
        end
    end)
    return limit
end

-- Why slot i must not be LootSlot'd, or nil. Item slots only.
function Looting._slotRefusal(i)
    local link = linkOf(i)
    local id = idOfLink(link)
    if not id then return nil end
    local name = (link:match("%[(.-)%]")) or ("item " .. id)
    local exp = Looting._refused[id]
    if exp and GetTime() < exp then return "refused by the client", id, name end
    local lim = Looting._uniqueLimit(id, i)
    if lim and lim > 0 then
        local have = Looting._carried(id)
        if have and have >= lim then
            return ("unique and already carried (%d)"):format(have), id, name
        end
    end
    return nil
end

-- One Info line per item id, however many windows list it.
function Looting._logRefusal(id, name, why)
    if not id or Looting._refLogged[id] then return end
    Looting._refLogged[id] = true
    AA.Log:Info(LOG, "loot: skipping %s: %s", tostring(name), tostring(why))
end

-- Item slots in the open window: total, and how many are refused. A window with
-- items > 0 and refused == items has nothing left we can take.
function Looting._windowLeftovers()
    local n
    pcall(function() n = AA.UnwrapNum(GetNumLootItems()) end)
    if type(n) ~= "number" or n < 1 then return 0, 0 end
    local items, refused = 0, 0
    for i = 1, n do
        local st
        pcall(function() st = GetLootSlotType and AA.Unwrap(GetLootSlotType(i)) end)
        if st == nil or st == 1 then
            items = items + 1
            local why, id, name = Looting._slotRefusal(i)
            if why then
                refused = refused + 1
                Looting._logRefusal(id, name, why)
            end
        end
    end
    return items, refused
end

local function isMaxCountMsg(m)
    if type(m) ~= "string" then return false end
    if ERR_ITEM_MAX_COUNT and m == ERR_ITEM_MAX_COUNT then return true end
    return m:find("can't carry any more of those", 1, true) ~= nil
        or m:find("cannot carry any more of those", 1, true) ~= nil
end
local function isInvFullMsg(m)
    if type(m) ~= "string" then return false end
    if ERR_INV_FULL and m == ERR_INV_FULL then return true end
    return m:find("Inventory is full", 1, true) ~= nil
end

-- UI_ERROR_MESSAGE (type, text). Attributes the refusal to the item we last
-- LootSlot'd (within 3 s), else -- for max-count -- to every window item we
-- already carry. Returns true when it marked something.
function Looting._onUIError(a, b)
    local msg
    for _, v in ipairs({ a, b }) do
        local ok, s = pcall(function() return type(v) == "string" and v or nil end)
        if ok and s and (isMaxCountMsg(s) or isInvFullMsg(s)) then msg = s end
    end
    if not msg then return false end
    local maxc = isMaxCountMsg(msg)
    local now = GetTime()
    Looting._lastRefusalAt = now
    local ls, marked = Looting._lastSlot, false
    if ls and now - ls.at <= 3 then
        Looting._refused[ls.id] = now + REFUSE_TTL
        Looting._logRefusal(ls.id, ls.name, maxc and "the client refuses a second one (max count)" or "inventory is full")
        marked = true
    elseif maxc then
        local n
        pcall(function() n = AA.UnwrapNum(GetNumLootItems()) end)
        for i = 1, (n or 0) do
            local id = idOfLink(linkOf(i))
            local have = id and Looting._carried(id)
            if have and have >= 1 then
                Looting._refused[id] = now + REFUSE_TTL
                Looting._logRefusal(id, (linkOf(i):match("%[(.-)%]")), "the client refuses a second one (max count)")
                marked = true
            end
        end
    end
    return marked
end

-- Closes a window with nothing takeable and files its corpse DONE (never
-- "failed": a refusal is not an unreachable corpse).
function Looting:_closeRefusedWindow(t, why)
    Looting._closeLoot()
    if t and t.guid then self._looted[t.guid] = GetTime() + DONE_TTL end
    AA.Log:Debug(LOG, "%s: %s, window closed.", tostring(t and t.name or "corpse"), why)
    self:_clear(nil)
end

-- === THE LOOT WINDOW: A QUEST ITEM BEATS A JUNK ITEM =====================
--
-- The slots of the open loot window that hold a quest item: the slot's own
-- quest flag / quest id (GetLootSlotInfo's 7th / 8th returns), an item of
-- class 12 Quest or 13 Key (Benedict's Key is a Key), or an item whose name an
-- UNFINISHED item objective names. Descending, because LootSlot re-indexes as
-- slots clear (MD/classic_beta/client-api.md, loot section).
function Looting._questLootSlots()
    local out = {}
    local n
    pcall(function() n = AA.UnwrapNum(GetNumLootItems()) end)
    if type(n) ~= "number" or n < 1 then return out end
    local names = Looting:_questNames()
    for i = n, 1, -1 do
        pcall(function()
            if GetLootSlotType and AA.Unwrap(GetLootSlotType(i)) ~= 1 then return end
            -- Unique and already carried / refused by the client: never a candidate.
            local why, rid, rname = Looting._slotRefusal(i)
            if why then Looting._logRefusal(rid, rname, why) return end
            local r = { GetLootSlotInfo(i) }
            local name = AA.Unwrap(r[2])
            local link = GetLootSlotLink and AA.Unwrap(GetLootSlotLink(i))
            if type(link) == "string" then name = link:match("%[(.-)%]") or name end
            local quest = (AA.Unwrap(r[7]) == true)
            local qid = AA.UnwrapNum(r[8])
            if qid and qid > 0 then quest = true end
            if not quest and type(link) == "string" then
                local I = C_Item
                local fn = I and I.GetItemInfoInstant
                if fn then
                    local c = AA.UnwrapNum((select(6, fn(link))))
                    if c == 12 or c == 13 then quest = true end
                end
            end
            if not quest and type(name) == "string" and name ~= "" and type(names) == "table" then
                local ln, items = name:lower(), names.items or {}
                for k = 1, #items do
                    if items[k]:find(ln, 1, true) then quest = true break end
                end
            end
            if quest then
                out[#out + 1] = { slot = i, name = (type(name) == "string" and name) or "quest item" }
            end
        end)
    end
    return out
end

local function lootShown()
    local shown = false
    pcall(function()
        local f = LootFrame
        shown = (f and f.IsShown and f:IsShown()) and true or false
    end)
    if shown then return true end
    local n
    pcall(function() n = AA.UnwrapNum(GetNumLootItems()) end)
    return type(n) == "number" and n > 0
end

local function lootSlot(i)
    return pcall(function()
        local H = AA.Host
        if not (H and type(H.Unlock) == "function" and type(H.LootSlot) == "function") then
            AA.Log:Debug("Looting", "LootSlot refused: Unlock or Host.LootSlot is unavailable.")
            return
        end
        H.Unlock(H.LootSlot, i)
    end)
end

function Looting._closeLoot()
    pcall(function()
        local H = AA.Host
        if not (H and type(H.Unlock) == "function" and type(H.CloseLoot) == "function") then
            AA.Log:Debug("Looting", "CloseLoot refused: Unlock or Host.CloseLoot is unavailable.")
            return
        end
        H.Unlock(H.CloseLoot)
    end)
end

local SACRIFICE_GAP = 3.0   -- s between two destroys (the delete is a server round trip)
local LOOTSLOT_GAP  = 0.5   -- s between two LootSlot calls

-- One pass over the open loot window, whoever opened it (a corpse of ours, or
-- a chest the quest engine clicked). Returns:
--   nil         no window, bot stopped, or bags unreadable
--   "none"      the window holds no quest item
--   "looted"    a quest item was taken (a slot was free)
--   "making"    a junk item was destroyed for it; the LootSlot follows when
--               the slot reads free
--   "waiting"   inside a gap
--   "stuck"     bags full of things we keep -- said once, vendor note left
function Looting:_questLootPass(source)
    if not AA.running then return nil end
    if not lootShown() then return nil end
    local q = Looting._questLootSlots()
    if #q == 0 then return "none" end
    local free = self:_freeBagSlots()
    if free == 99 then return nil end
    local now = GetTime()
    local first = q[1]
    -- A STACK TAKES IT WITHOUT A SLOT (2026-10-21). A quest item that goes
    -- onto a partial stack we already carry needs no free slot, so nothing is
    -- destroyed for it -- and Questing's "stay for a stack" relies on exactly
    -- this to keep collecting with the bags full (aa/systems/vendor_defer.lua).
    local stackRoom = 0
    if free < 1 and AA.VendorDefer and AA.VendorDefer.StackRoom then
        local okR, r = pcall(AA.VendorDefer.StackRoom, first.name)
        if okR and type(r) == "number" then stackRoom = r end
    end
    if free >= 1 or stackRoom >= 1 then
        -- HUMAN TIMING (classic_beta; both draws are 0 elsewhere): one 1-3s pause
        -- when a pass starts, then 0.3-1.2s between slots instead of the fixed gap.
        local Hm = AA.Humanise
        if Hm and Hm.InteractDelay then
            if not self._passSeenAt or now - self._passSeenAt > 5 then
                self._passHoldUntil = now + Hm:InteractDelay(false)
            end
            self._passSeenAt = now
            if self._passHoldUntil and now < self._passHoldUntil then return "waiting" end
        end
        if self._lootSlotAt and now - self._lootSlotAt < (self._slotGap or LOOTSLOT_GAP) then return "waiting" end
        self._lootSlotAt = now
        do
            local g = Hm and Hm.LootGap and Hm:LootGap() or 0
            self._slotGap = g > 0 and g or LOOTSLOT_GAP
        end
        do  -- remembered so a refusal event can be pinned on this item
            local lid = idOfLink(linkOf(first.slot))
            Looting._lastSlot = lid and { id = lid, name = first.name, at = now } or nil
        end
        lootSlot(first.slot)
        AA.Log:Info(LOG, "Looting quest item %s.", tostring(first.name))
        return "looted"
    end
    if self._sacAt and now - self._sacAt < SACRIFICE_GAP then return "waiting" end
    local D = AA.Destroying
    local ok, what = false, "no destroying module"
    if D and D.SacrificeForQuestLoot then
        local okC, a, b = pcall(D.SacrificeForQuestLoot, D, first.name)
        if okC then ok, what = a, b else what = tostring(a) end
    end
    if ok then
        self._sacAt = now
        AA.Log:Info(LOG, "Bags full, destroyed %s to make room for quest item %s.",
            tostring(what), tostring(first.name))
        return "making"
    end
    -- Nothing qualifies (or the delete refused): one clear line per item per
    -- minute, and a note the vendor logic can read to go sooner.
    self._stuckSaid = self._stuckSaid or {}
    local key = tostring(first.name)
    if not self._stuckSaid[key] or now - self._stuckSaid[key] > 60 then
        self._stuckSaid[key] = now
        AA.Log:Warn(LOG, "bags full of things we keep; quest item %s left on the %s (%s).",
            key, tostring(source or "corpse"), tostring(what))
    end
    self._vendorSoonAt = now
    self._vendorSoonFor = key
    return "stuck"
end

-- === EVERYTHING ELSE IN THE WINDOW (owner, 2026-11-30) ===================
--
-- The bot no longer writes Blizzard's autoLootDefault (see AUTO-LOOT TOGGLE at
-- the bottom). With the player's own auto loot OFF, interacting with a corpse
-- opens a window and takes nothing, so this pass takes it: one slot per gap,
-- highest slot first (LootSlot re-indexes), the same human timing as the quest
-- pass. With auto loot ON the window has usually emptied itself before this
-- runs; a LootSlot on a slot that just emptied is a harmless no-op.
--
-- Skipped: slots the client will refuse (_slotRefusal), locked slots (a group
-- roll owns them), and items while the bags have no free slot and no stack to
-- go onto. Coins and currency need no bag slot. Returns:
--   nil        no window or bot stopped
--   "none"     nothing left that we can take
--   "looted"   a slot was taken
--   "waiting"  inside a gap
function Looting:_takeAllPass()
    if not AA.running then return nil end
    if not lootShown() then return nil end
    local n
    pcall(function() n = AA.UnwrapNum(GetNumLootItems()) end)
    if type(n) ~= "number" or n < 1 then return "none" end
    local free = self:_freeBagSlots()
    local pick, pickName
    for i = n, 1, -1 do
        local st, info
        pcall(function() st = GetLootSlotType and AA.Unwrap(GetLootSlotType(i)) end)
        pcall(function() info = { GetLootSlotInfo(i) } end)
        local name = info and AA.Unwrap(info[2])
        local locked = info and AA.Unwrap(info[6]) == true
        if st ~= 0 and not locked then
            if st == 2 or st == 3 then
                pick, pickName = i, name or "coins"
                break
            end
            -- An item (or an unreadable type: a nil is a question, try it).
            local refused = Looting._slotRefusal(i)
            if not refused then
                local room = (free ~= 99 and free >= 1)
                if not room and AA.VendorDefer and AA.VendorDefer.StackRoom and name then
                    local okR, r = pcall(AA.VendorDefer.StackRoom, name)
                    room = okR and type(r) == "number" and r >= 1
                end
                if room then
                    pick, pickName = i, name
                    break
                end
            end
        end
    end
    if not pick then return "none" end

    local now = GetTime()
    local Hm = AA.Humanise
    if Hm and Hm.InteractDelay then
        if not self._passSeenAt or now - self._passSeenAt > 5 then
            self._passHoldUntil = now + Hm:InteractDelay(false)
        end
        self._passSeenAt = now
        if self._passHoldUntil and now < self._passHoldUntil then return "waiting" end
    end
    if self._lootSlotAt and now - self._lootSlotAt < (self._slotGap or LOOTSLOT_GAP) then return "waiting" end
    self._lootSlotAt = now
    do
        local g = Hm and Hm.LootGap and Hm:LootGap() or 0
        self._slotGap = g > 0 and g or LOOTSLOT_GAP
    end
    do  -- remembered so a refusal event can be pinned on this item
        local lid = idOfLink(linkOf(pick))
        Looting._lastSlot = lid and { id = lid, name = pickName, at = now } or nil
    end
    lootSlot(pick)
    AA.Log:Debug(LOG, "Looting slot %d (%s).", pick, tostring(pickName))
    return "looted"
end

-- THE VENDOR NOTE. When a quest item had to be left behind because nothing in
-- the bags could be destroyed, this answers the time (GetTime) and the item;
-- nil otherwise, or once ten minutes have passed. For the vendor decision to
-- read ("go sooner") -- it changes nothing by itself.
--
-- === SPENT ONCE THERE IS ROOM (2026-10-21, "vendoring too often") ========
-- The quest engine's vendor gate only reads this note when the bags are ABOVE
-- the full threshold -- at 0 free the ordinary bags-full trip is already
-- wanted. So the note only ever acted AFTER room came back (a vendor run, a
-- turn-in, a destroy), and for ten minutes it sent the bot back to a merchant
-- with near-empty bags for any single grey the filter would sell. A free slot
-- now spends it: the item it was left for can be looted again. An unreadable
-- count (99) answers nil without spending it.
function Looting:WantsVendorSoon()
    local at = self._vendorSoonAt
    if not at or GetTime() - at > 600 then return nil end
    local free = self:_freeBagSlots()
    if free >= 1 then
        if free ~= 99 then self._vendorSoonAt, self._vendorSoonFor = nil, nil end
        return nil
    end
    return at, self._vendorSoonFor
end

-- === IS COMBAT REFUSING TO WORK A CORPSE RIGHT NOW? ======================
--
-- "AFTER combat" is the whole point of the feature. Baneto does loot mid-fight
-- (BANETO_AttemptCombatLooting), and that is available behind a setting, but it
-- is off by default: walking to a corpse with a live mob on you is how a
-- grinder dies.
--
-- ASK THE COMBAT QUESTION DIRECTLY, NOT Combat:_fightIsReal. That predicate
-- answers a DIFFERENT question -- "may the rotation run?" -- and grants
-- permission on three signals, the third being playerHasHostileTarget():
-- UnitExists("target") and UnitCanAttack and not dead, with no combat involved
-- at all. So merely holding a live hostile selected suppressed all looting OUT
-- of combat, and on the PvE path that is the NORMAL state between kills --
-- pve_targeting hard-sets the next target and latches it, so the corpses we
-- just made were never looted.
--
-- SHARED WITH HasWork, for the same reason _bagsOk is. This refusal was inline
-- in update() and HasWork() did not mirror it, and the caller does not mirror
-- it either (quest_engine mirrors dead/ghost and Recovery, not this). MEASURED
-- REACHABLE: the engine's _doDefend answers false with an empty threat list and
-- no live target -- a DoT tail, a fleeing caster, a mob outside the object
-- manager's plateau -- so "in combat with nothing to defend against" falls into
-- the engine's loot gate, which sets state LOOT and returns above its own
-- decision for up to lootYieldSecs while this system quietly declines to move.
-- Nothing moves and nothing loots for the whole episode. A promise the very
-- next tick refuses is the freeze HasWork exists to end.
--
-- === THE COMBAT FLAG IS NOT THE FIGHT (2026-10-07) =======================
--
-- Owner, 11:46, Ameth'Aran: "its killed something and went down to 30%HP, then
-- attacked something else close by, it also doesnt loot mobs if it chain
-- attacks". The log after every kill: `defend: letting go` and, in the SAME
-- second, `kill: mob via tooltip at 24yd`. UnitAffectingCombat("player") stays
-- true for seconds after the last attacker dies -- measured 2026-10-06 22:24:23,
-- `inCombat=true engaged=0 target=false` -- so for that whole window this
-- answered "blocked", HasWork answered "no work", the quest engine did not
-- stand down, chose the next mob, and by the time the flag dropped a new fight
-- had begun. The corpses were never looted.
--
-- AA.Threat:AttackerCount() is the better witness: how many are ON us, and nil
-- when it cannot tell (never 0 for "do not know"). So:
--
--   count known     blocked iff count > 0 -- or something is on the PET
--   count unknown   the flag decides, then the old engaged list, as before
function Looting:_combatBlocked()
    -- A FEIGN DEATH HOLD (AA.Feign, aa/classic/framework.lua): combat dropped
    -- but the mob lives on the pet. Unset = no effect.
    do
        local Fg = AA.Feign
        if type(Fg) == "table" and Fg.Active then
            local okG, fz = pcall(Fg.Active, Fg)
            if okG and fz then return true end
        end
    end
    -- A RETREAT IS RUNNING (aa/systems/fleeing.lua). Ahead of everything,
    -- loot_in_combat included: the attacker count can read 0 for a moment with
    -- the mobs still chasing, this system moves the character with a route of
    -- its own, and a corpse is not worth stopping the run for. A throw is
    -- "not fleeing".
    do
        local F = AA.Fleeing
        if F and F.IsFleeing then
            local okF, fleeing = pcall(F.IsFleeing, F)
            if okF and fleeing then return true end
        end
    end
    if cfg("loot_in_combat") then return false end
    local T = AA.Threat
    local count
    if T and T.AttackerCount then
        pcall(function() count = T:AttackerCount() end)
    end
    if type(count) == "number" then
        if count > 0 then return true end
        local onPet = 0
        if T.GetPetAttackerCount then
            pcall(function() onPet = tonumber(T:GetPetAttackerCount()) or 0 end)
        end
        return onPet > 0
    end
    local inFight = AA.SafeBool(false, UnitAffectingCombat, "player")
    if not inFight and AA.Threat and AA.Threat.GetEngagedCount then
        pcall(function() inFight = (AA.Threat:GetEngagedCount() or 0) > 0 end)
    end
    return inFight and true or false
end

-- === SCAN ================================================================
--
-- One pass over the `dead` bucket, returning the nearest candidate and what to
-- do with it. LOOT WINS OVER SKIN at equal distance, and a loot candidate at any
-- distance beats a skin candidate -- Baneto's rule (:61113), and the right one:
-- loot despawns with the corpse, and skinning a corpse you have not looted
-- destroys the loot on some corpse types.
-- The answers every corpse in one sweep shares: the config reads, the
-- profession question and the clock. Built ONCE per pass so a sweep cannot
-- change its mind halfway down the list, and so HasWork pays for them once too.
function Looting:_scanContext()
    return {
        -- tonumber for the SAME reason as _bagsOk above, and here it is worse:
        -- `dist > ctx.range` in _classify is a COMPARISON, so a saved
        -- notice_range that is a string throws (and a Secret Value throws
        -- harder). HasWork pcalls per corpse, so there the throw only answers
        -- false and the engine silently never stands down for loot -- but _scan
        -- has no per-corpse pcall, so the same throw unwinds the WHOLE sweep and
        -- nothing is ever looted, with only "tick error" in the log to show it.
        range = tonumber(cfg("notice_range")) or DEFAULTS.notice_range,
        -- The toggle says the user WANTS to gather corpses; canGatherCorpses says
        -- the character CAN. Both, or we walk to corpses we can do nothing with.
        wantSkin = (cfg("skinning") ~= false) and canGatherCorpses(),
        onlyOwn = cfg("only_own_mobs") == true,
        now = GetTime(),
        -- Loot debug in chat: read ONCE per sweep so a corpse costs nothing extra
        -- when it is off.
        dbg = Looting.DebugOn(),
        -- Grind blacklist circles, once per sweep (nil outside a grind run, or
        -- when the route has none -- looting is global and questing uses it).
        black = Looting._blackCircles(),
    }
end

-- The grind run's blacklist circles, or nil. A missing AA.GrindMode is a no-op.
function Looting._blackCircles()
    local GM, G = AA.GrindMode, AA.GrindLogic
    if not (GM and GM.BlacklistCircles and G and G.InCircle) then return nil end
    local ok, c = pcall(GM.BlacklistCircles, GM)
    if ok and type(c) == "table" and c[1] ~= nil then return c end
    return nil
end

-- Is this corpse inside a blacklist circle (pad 0)? true = inside, false =
-- outside, nil = position unreadable. A nil is a question, not an answer: the
-- caller skips the corpse this tick rather than call it outside.
function Looting._inBlack(circles, x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" then return nil end
    local G = AA.GrindLogic
    local ok, hit = pcall(function()
        if type(z) == "number" then return G.InCircle(circles, x, y, z, 0) end
        for i = 1, #circles do
            local c = circles[i]
            if c and G.InCircle({ c }, x, y, tonumber(c.z) or 0, 0) then return c end
        end
        return nil
    end)
    if not ok then return nil end
    return hit ~= nil and hit ~= false
end

-- === THE ONE FILTER ======================================================
--
-- What would this system DO with this one corpse right now? Returns
-- "loot" or "skin" plus the distance, or nil when it would refuse it.
--
-- EXTRACTED, not copied, because HasWork() below answers the same question for
-- the quest engine and two copies of these conditions would drift inside a
-- single session -- at which point the engine is told there is work that the
-- scan then declines to do, which is the freeze HasWork exists to end.
-- The loot half of the ownership test, unchanged, shared with the debug lines.
function Looting:_lootOwned(ctx, guid, guidIsReal)
    local KC = AA.KillCredit
    return (not ctx.onlyOwn)
        or (not KC) or (not KC:IsReady())
        or (not guidIsReal)
        or KC:IsOurs(guid)
end

function Looting:_classify(obj, ctx)
    local guid, guidIsReal = guidOf(obj)

    -- === THE BUCKET IS UNITS ONLY, AND THIS KEEPS IT THAT WAY =============
    --
    -- MEASURED: `lootable` is meaningless on GameObjects -- 58 of 58
    -- nearby ones report lootable == true, including Mailboxes, Anvils and
    -- a Lodestone. On UNITS it is meaningful (a dead boar reads
    -- lootable=false, skinnable=true).
    --
    -- The dead bucket cannot contain a GameObject today: AA.loadUnits
    -- (aa/ported/utils/unit.lua:742) fills `internal.dead` only from
    -- processObjectTypes({5, 6}) -- units and players -- while GameObjects
    -- are type 8 and go to `internal.objects` through a branch that returns
    -- early. Confirmed live: the dead bucket's entries carry Creature- GUIDs.
    --
    -- So this rejects nothing today. It is here because the COST of the
    -- invariant breaking is a bot that beelines to a mailbox and tries to
    -- loot it forever, and the check is one string match. Only a POSITIVE
    -- identification rejects -- an unreadable guid still gets looted,
    -- because failing closed here would stop looting entirely.
    local kind = guidIsReal and guidKind(guid) or nil
    if kind == "GameObject" then guid = nil end
    if not guid then return nil end

    local dist = fieldNum(obj, "distance")
    if not expired(self._failed, guid, ctx.now) then
        if ctx.dbg and dist and dist <= ctx.range then
            self:_why(obj, guid, "failed", "it failed earlier (blacklisted), retry in %ds",
                math.ceil((self._failed[guid] or ctx.now) - ctx.now))
        end
        return nil
    end

    -- An unreadable distance is NOT "in range". Every other read here fails
    -- open, but this one cannot: without a number there is nowhere to walk to,
    -- and HasWork must never promise work on a corpse the scan will not pick.
    if not dist or dist > ctx.range then
        if ctx.dbg and field(obj, "lootable") == true
           and expired(self._looted, guid, ctx.now)
           and self:_lootOwned(ctx, guid, guidIsReal) then
            if not dist then
                self:_why(obj, guid, "range", "its distance is unreadable")
            else
                self:_why(obj, guid, "range", "out of range (%d yd, limit %d yd)",
                    dist + 0.5, ctx.range)
            end
        end
        return nil
    end
    if field(obj, "exists") == false then return nil end

    -- A corpse inside a grind blacklist zone is left unlooted (loot AND skin).
    -- Unreadable position with circles present = skip this tick, never "outside".
    if ctx.black then
        if Looting._inBlack(ctx.black, fieldNum(obj, "x"), fieldNum(obj, "y"),
                fieldNum(obj, "z")) ~= false then
            return nil
        end
    end

    if expired(self._looted, guid, ctx.now) and field(obj, "lootable") == true then
        -- DID WE KILL IT? "lootable" only means the server would
        -- let us open it, which is not the same question -- a group
        -- member's kill or a corpse someone walked away from reads
        -- exactly the same.
        --
        -- An UNREADY tracker permits everything on purpose. If the
        -- combat log subscription failed, IsOurs answers false for
        -- every corpse in the world and enforcing it would silently
        -- stop looting altogether -- a far worse failure than
        -- occasionally opening a corpse we did not earn.
        --
        -- NOT A REAL GUID => DO NOT ENFORCE. KillCredit is keyed on
        -- combat-log GUIDs; a pointer-string fallback can never
        -- match one, so asking about it always answers "not ours"
        -- and the corpse would be skipped forever. Same fail-open
        -- reasoning as an unready tracker.
        local ownedOk = self:_lootOwned(ctx, guid, guidIsReal)
        if ownedOk and ctx.questOnly and not self:_questCorpse(obj) then
            if ctx.dbg then
                self:_why(obj, guid, "bagsfull", "bags full and it is not a quest corpse")
            end
            return nil
        end
        if ownedOk then return "loot", dist end
        -- Deliberately NOT falling through to the skin branch: this is the
        -- `elseif` this filter was extracted from, and a corpse whose loot we
        -- are not entitled to is not one whose hide we are either.
        if ctx.dbg then
            self:_why(obj, guid, "notours", field(obj, "tapped") == true
                and "tapped by someone else (not our kill)"
                or "not our kill (only_own_mobs is on)")
        end
        return nil
    elseif ctx.wantSkin and not ctx.questOnly and expired(self._skinned, guid, ctx.now)
           and field(obj, "skinnable") == true then
        -- Baneto restricts skinning to mobs it tagged when
        -- ONLYSKINOWNMOBS is set. We have no pulled-list of our own
        -- yet, so the nearest honest equivalent is "we can loot it",
        -- which is the same tap ownership the server enforces.
        -- Kill credit when we have it, tap ownership as the
        -- fallback -- the latter was only ever an approximation of
        -- "we tagged it" (see the note in the loot branch above).
        local KC = AA.KillCredit
        local ownedOk
        if not ctx.onlyOwn then
            ownedOk = true
        elseif KC and KC:IsReady() and guidIsReal then
            -- guidIsReal for the same reason as the loot branch:
            -- a pointer-string never matches a combat-log GUID.
            ownedOk = KC:IsOurs(guid)
        else
            -- === THE FALLBACK ASKED A QUESTION IT WAS ALREADY ANSWERED ====
            --
            -- This was `field(obj, "canLoot") == true`, and canLoot is NOT a
            -- second opinion about tap ownership: the object model ALIASES it
            -- to lootable. aa/ported/utils/objects.lua:2352-2353 is
            -- `handlers.canloot = handlers.loot; handlers.lootable =
            -- handlers.loot`, and the __index at :4675-4692 lowercases the key
            -- before the handler lookup, so both names reach the same read.
            -- We only get here through the `elseif`, which required
            -- lootable ~= true -- so the fallback re-asked a question whose
            -- answer was already "no" and refused EVERY skinnable corpse
            -- whenever KillCredit could not answer. A Skinner then skinned
            -- nothing at all, silently, because "no candidate" is this
            -- system's normal quiet answer. Both of KillCredit's subscription
            -- routes really can fail (kill_credit.lua:126-166: the native one
            -- needs ClassicCombatLog:IsRunning(), the fallback needs
            -- Engine.addEventCallback), and a pointer-string guid is unaskable
            -- by construction, so this is the live path, not a corner.
            --
            -- FAIL OPEN, exactly as the loot branch above does for the same
            -- unanswerable question: an ownership tracker that is not up must
            -- not disable the feature. A POSITIVE tap denial still refuses --
            -- that is the server's own answer to "is this corpse yours", and
            -- it is the signal the comment above meant -- while a nil is a
            -- question, not a no (quest_engine.lua:904 states the same rule
            -- for the same API). UnitIsTapDenied is present on classic_beta
            -- (MD/classic_beta/captures/api-capture.md:1439); where the
            -- pointer form does not answer, field() returns nil and we are
            -- back to failing open.
            ownedOk = (field(obj, "tapped") ~= true)
        end
        -- THE TRAIT IS NOT ALWAYS A NUMBER, so read it both ways. fieldNum
        -- alone meant this filter had NEVER ONCE FIRED: the object model's
        -- handler (objects.lua:2163-2168) maps the id through AA.creatureTypes
        -- and hands back that entry -- a STRING -- so fieldNum answered nil for
        -- every corpse and `mechanical` was permanently false.
        --
        -- The string compare is against the model's own table entry rather than
        -- a word typed in here, so there is still no English literal to go
        -- wrong on a German client. MEASURED INERT ON CLASSIC_BETA either way,
        -- and recorded so nobody re-derives it: nilname routes AA.CreatureType
        -- to UnitCreatureType (aa/ported/lock/n.lua:224), whose return is a
        -- localised string, and indexing an array with a string yields nil, so
        -- the handler answers "None" there. Unreadable still means ALLOW.
        local ctype = field(obj, "creatureType")
        local mechanical = false
        if type(ctype) == "number" then
            mechanical = (ctype == CREATURE_TYPE_MECHANICAL)
        elseif type(ctype) == "string" then
            local names = AA.creatureTypes
            local want = (type(names) == "table") and names[CREATURE_TYPE_MECHANICAL]
            mechanical = (type(want) == "string") and (ctype == want)
        end
        if ownedOk and not mechanical then return "skin", dist end
        if ctx.dbg then
            self:_why(obj, guid, "noskin", mechanical
                and "mechanical, nothing to skin" or "not our kill, so not skinning it")
        end
    end
    if ctx.dbg then self:_whyNothing(obj, guid, ctx) end
    return nil
end

-- The reasons that fall out at the bottom of _classify: no flag at all, or a
-- skinnable corpse we are not set up to skin. Corpses we already finished are
-- silent. A flagless corpse is only reported once it has stood flagless for
-- 3s, because the flag lands a moment after the kill.
function Looting:_whyNothing(obj, guid, ctx)
    local lootable = field(obj, "lootable")
    if lootable == true then return end   -- looted already / not ours, said above
    local skinnable = field(obj, "skinnable")
    if skinnable == true then
        if not expired(self._skinned, guid, ctx.now) then return end
        if not ctx.wantSkin then
            self:_why(obj, guid, "noskin", (cfg("skinning") == false)
                and "skinning is off in settings" or "no Skinning profession or no Skinning Knife")
        end
        return
    end
    if not expired(self._looted, guid, ctx.now) then return end
    local first = self._seen[guid]
    if not first then self._seen[guid] = ctx.now return end
    if ctx.now - first >= 3 then
        self:_why(obj, guid, "noflag",
            "nothing to take (no lootable flag%s)", lootable == false and "" or ", unreadable")
    end
end

function Looting:_scan(questOnly)
    local OM = AA.ObjectManager
    if not OM or not OM.Dead then return nil end
    local ok, list = pcall(function() return OM:Dead() end)
    if not ok or type(list) ~= "table" then return nil end

    local ctx = self:_scanContext()
    ctx.questOnly = questOnly and true or false

    local bestLoot, bestLootD
    local bestSkin, bestSkinD

    for i = 1, #list do
        local obj = list[i]
        local mode, dist = self:_classify(obj, ctx)
        if mode == "loot" then
            if not bestLootD or dist < bestLootD then
                bestLoot, bestLootD = obj, dist
            end
        elseif mode == "skin" then
            if not bestSkinD or dist < bestSkinD then
                bestSkin, bestSkinD = obj, dist
            end
        end
    end

    if bestLoot then
        return { obj = bestLoot, dist = bestLootD, mode = "loot" }
    end
    if bestSkin then
        return { obj = bestSkin, dist = bestSkinD, mode = "skin" }
    end
    return nil
end

-- === IS THERE A CORPSE WORTH HANDING US THE BOT FOR? =====================
--
-- The quest engine's loot gate was `#OM:Lootable() > 0 -> state = LOOT, call
-- AA.Looting:update(), return`. OM:Lootable() iterates the whole dead bucket on
-- the `lootable` TRAIT alone: no distance bound, no ownership test, and no
-- knowledge of anything this file has already refused. So with bags full, or a
-- corpse already in the escalating _failed backoff (60s doubling to 600s), or
-- somebody else's kill 60 yd away, the engine returned on EVERY tick until that
-- corpse despawned -- about five minutes of a bot that looked broken.
--
-- This answers the question the engine actually meant: is there at least one
-- corpse I WOULD ACT ON RIGHT NOW? It is the scan's own filter (_classify) and
-- the scan's own bag gate, so it cannot promise work the next tick declines.
--
-- It answers on the FIRST candidate rather than finding the nearest -- the
-- caller only asked whether there is any.
--
-- A FAILED READ MUST NOT READ AS YES. Every throw below lands on false: an
-- unreachable object manager, a bucket that is not a table, a corpse whose
-- fields throw. The cost of a false negative is one more engine tick doing
-- something else; the cost of a false positive is the freeze above.
function Looting:HasWork()
    if not cfg("enabled") then return false end
    if not self:AutoLootEnabled() then return false end
    -- update() does nothing while paused, so promise nothing (see update).
    if AA.paused then return false end

    -- IN COMBAT, update() REFUSES EVERY CORPSE -- and it asks before it looks at
    -- our state, so this asks in the same order rather than promising work that
    -- the same tick then Stops. The caller mirrors update()'s dead/ghost and
    -- Recovery gates itself but not this one, which is what made the asymmetry
    -- a stand-down with nothing underneath it. See _combatBlocked.
    if self:_combatBlocked() then return false end

    -- Mid-approach or mid-interact IS work, whatever the corpse reads like this
    -- instant. Answering false here would let the caller take our feet away in
    -- the middle of a walk we are 19 of 20 seconds into; both states are
    -- timeout-bounded, so this cannot latch.
    if self:IsBusy() then return true end

    local questOnly = not self:_bagsOk()
    if questOnly and not self:_questOnlyOk() then return false end

    local OM = AA.ObjectManager
    if not OM or not OM.Dead then return false end
    local ok, list = pcall(function() return OM:Dead() end)
    if not ok or type(list) ~= "table" then return false end

    local okCtx, ctx = pcall(self._scanContext, self)
    if not okCtx or type(ctx) ~= "table" then return false end
    ctx.questOnly = questOnly

    for i = 1, #list do
        -- pcall per corpse where _scan has none, for one reason only: _scan runs
        -- inside our own ticker, which logs and carries on, while this runs
        -- inside the CALLER's tick. A throw here must cost a false, not the
        -- quest engine's whole update.
        local okOne, mode = pcall(self._classify, self, list[i], ctx)
        if okOne and mode then return true end
    end
    return false
end

-- === STATE ===============================================================

function Looting:IsBusy()
    return self._state ~= "idle"
end

-- At the corpse, mid-interact (not walking to it). AA.Rest does not START a
-- meal across this second: the loot would land in the middle of it.
function Looting:IsActing()
    return self._state == "acting"
end

-- === WHICH CORPSE, SO THE CALLER CAN TELL PROGRESS FROM A WEDGE ==========
--
-- The quest engine stands down while HasWork() is true and caps that stand-down
-- on the wall clock, because a HasWork stuck true forever would stop questing
-- for the rest of the run. But the CAP cannot tell "one corpse wedged for a
-- minute" from "twelve corpses handled properly in a row" from the clock alone,
-- and a post-fight pile keeps HasWork continuously true -- so a cumulative cap
-- walks off in the middle of a perfectly healthy cleanup, and the corpse it
-- abandoned gets written into _failed with the escalating backoff for the
-- engine's mistake.
--
-- This is the progress signal: the guid of the corpse we are busy with right
-- now. When it CHANGES the caller re-bases its episode, so the belt still
-- catches a HasWork wedged on ONE corpse and never fires on a queue.
--
-- nil when idle, which is not a failure -- HasWork() is already false then and
-- the caller clears its stamp anyway. Already LAUNDERED: _target.guid comes
-- from guidOf, which pcalls and AA.Unwraps both the trait and the pointer
-- fallback, so what leaves here can be compared without throwing.
function Looting:CurrentTarget()
    local t = self._target
    if type(t) ~= "table" then return nil end
    local g = t.guid
    if type(g) ~= "string" then return nil end
    return g
end

-- === WHICH KIND OF JOB, FOR WHOEVER SHOWS IT ============================
--
-- "loot" or "skin" for the corpse we are busy with right now; nil when there
-- is none (or its mode is not one we can name). READ-ONLY -- it decides
-- nothing here. The quest engine's stand-down is the same for both and is
-- labelled by this: LOOT for a corpse being looted, GATHER for one being
-- skinned / herbed / mined (owner, 2026-10-09: "GATHER is another state we
-- need too"). A nil is a question: the caller shows LOOT, as it always did.
function Looting:CurrentMode()
    local t = self._target
    if type(t) ~= "table" then return nil end
    local m = t.mode
    if type(m) ~= "string" then return nil end
    return m
end

function Looting:_clear(reason)
    if self._state ~= "idle" and reason then
        AA.Log:Debug(LOG, "clearing (%s)", tostring(reason))
        local t = self._target
        if t and Looting.DebugOn() then
            self:_say(t.guid, "clear:" .. tostring(reason), 5,
                "stopped %s %s: %s", (t.mode == "skin") and "gathering from" or "looting",
                tostring(t.name or "corpse"), tostring(reason))
        end
    end
    self._state = "idle"
    self._target = nil
    self._startedAt = nil
end

-- Marks the current corpse done in the right set and drops back to idle, so the
-- next scan moves on instead of re-picking it.
function Looting:_finish(setName, why)
    local t = self._target
    -- A SKIN THAT DID NOTHING IS "NOTHING TO SKIN", NOT "TRY AGAIN" (issue 53, owner: if there is
    -- loot, loot; if there is not, don't). The loot was already taken; a skin that never casts is a
    -- skill too low for the mob or no tool, and no wait changes that. The corpse is finished with
    -- for its life, like a skin that worked. Loot that fails keeps the short retry below.
    if setName == "failed" and t and t.mode == "skin" then
        AA.Log:Info(LOG, "%s: nothing to skin (%s), leaving it.", tostring(t.name or "corpse"),
            tostring(why or "no skin"))
        setName = "skinned"
    end
    if t and t.guid then
        local set = (setName == "failed" and self._failed)
                 or (t.mode == "skin" and self._skinned)
                 or self._looted
        local ttl
        if setName == "failed" then
            -- === ESCALATING BACKOFF, NOT A FLAT RETRY =====================
            --
            -- Owner, 2026-09-21: "bot is also running me to loot bodies that
            -- have no loot for me, its annoying".
            --
            -- FAIL_TTL was flat at 60s with no memory, so a corpse we can never
            -- loot came back every single minute for as long as it existed.
            -- Corpses last about five minutes, so that is roughly FIVE wasted
            -- walks each, and in a dense grinding spot several of them are in
            -- range at once. The bot was not wrong about any individual
            -- decision -- it just never learned from the last one.
            --
            -- Doubling means the second attempt is a real retry (a corpse
            -- genuinely CAN be blocked for a moment -- mid-combat, a body in
            -- the way, a nav hiccup) while the third gives up for longer than
            -- the corpse will exist. So a transient failure still recovers and
            -- a permanent one costs at most two trips instead of five.
            local n = (self._failCount[t.guid] or 0) + 1
            if n == 1 then
                self._failCountN = (self._failCountN or 0) + 1
            end
            self._failCount[t.guid] = n
            ttl = FAIL_TTL * (2 ^ (n - 1))
            if ttl > FAIL_TTL_MAX then ttl = FAIL_TTL_MAX end
            -- WARN, with the reason: issue 25 (a quest wanted one more
            -- Goretusk Liver and the log showed only "failed 1 time(s)") could
            -- not be diagnosed because the cause was never written down.
            AA.Log:Warn(LOG, "%s failed %d time(s) (%s), ignoring it for %ds.",
                tostring(t.name or "corpse"), n, tostring(why or "unknown"), ttl)
            if Looting.DebugOn() then
                self:_say(t.guid, "gaveup", 5, "gave up on %s: %s, ignoring it for %ds",
                    tostring(t.name or "corpse"), tostring(why or "failed"), ttl)
            end
        else
            ttl = DONE_TTL
            -- Succeeded, so forget the grudge: the guid is recycled by the
            -- server and a future corpse must not inherit this one's history.
            if self._failCount[t.guid] then
                self._failCountN = (self._failCountN or 1) - 1
            end
            self._failCount[t.guid] = nil
        end
        set[t.guid] = GetTime() + ttl
    end
    self:_clear(nil)
end

function Looting:Stop(reason)
    if self._state == "moving" and AA.Navigation and AA.Navigation:IsNavigating() then
        pcall(AA.Navigation.Stop, AA.Navigation)
    end
    self:_clear(reason or "stopped")
end

-- === TICK ================================================================

function Looting:update(elapsed)
    if not cfg("enabled") then
        if self:IsBusy() then self:Stop("disabled") end
        return
    end
    -- The Settings "Auto loot" switch: off = never walk to or open a corpse.
    if not self:AutoLootEnabled() then
        if self:IsBusy() then self:Stop("auto loot off") end
        return
    end
    if not AA.running then
        if self:IsBusy() then self:Stop("bot stopped") end
        return
    end
    -- PAUSED IS PAUSED (owner, 2026-11-25, tester #103: an interact fired 4 s
    -- after "Bot paused."). AA.SetPaused only sets AA.paused, and this gate
    -- read AA.running alone. Stop, not fail: _clear writes no backoff, so the
    -- corpse is simply picked again on resume.
    if AA.paused then
        if self:IsBusy() then self:Stop("paused") end
        return
    end

    -- Never work a corpse while dead, and never fight the recovery system for
    -- the feet -- a corpse run outranks a loot every time.
    if AA.SafeBool(true, UnitIsDeadOrGhost, "player") then
        if self:IsBusy() then self:Stop("dead") end
        return
    end
    if AA.Recovery and AA.Recovery:IsRecovering() then
        if self:IsBusy() then self:Stop("recovering") end
        return
    end

    -- Combat, through the shared predicate HasWork asks as well -- see the
    -- block above _combatBlocked for the reads and for what the asymmetry cost.
    if self:_combatBlocked() then
        if self:IsBusy() then
            self:Stop("combat")
        elseif Looting.DebugOn() then
            self:_sayPaused("combat")
        end
        return
    end

    if self._state == "moving" then return self:_tickMoving() end
    if self._state == "acting" then return self:_tickActing() end

    -- === DO NOT START A CORPSE IN THE MIDDLE OF A MEAL ===================
    --
    -- Owner, 2026-10-01: "i start to eat, loot, then eat, so each rest takes 2
    -- food item". Interacting with a corpse stands the character up and ends
    -- the food buff, and Rest then eats again. Rest now waits for looting
    -- before it STARTS (rest.lua, "LOOT FIRST, THEN EAT"); this is the other
    -- half, for a corpse that only becomes lootable once the meal has begun.
    -- Only a NEW corpse is held -- one already being walked to or opened was
    -- returned on above -- and a rest is short and bounded (rest.max_secs).
    local resting = false
    pcall(function() resting = AA.Rest and AA.Rest.IsResting and AA.Rest:IsResting() end)
    if resting then return end
    if AA.ConsumableUpkeep and AA.ConsumableUpkeep.IsBusy and AA.ConsumableUpkeep:IsBusy() then return end  -- a weapon stone is going on

    -- Idle: scan on a throttle. Corpses do not move, so there is nothing to gain
    -- from scanning the dead bucket every frame.
    self._scanAccum = (self._scanAccum or 0) + (elapsed or 0)
    if self._scanAccum < SCAN_INTERVAL then return end
    self._scanAccum = 0

    local now = GetTime()
    sweep(self._looted, now); sweep(self._skinned, now); sweep(self._failed, now)
    sweep(self._said, now)
    for g, t in pairs(self._seen) do
        if now - t > SAY_TTL then self._seen[g] = nil end
    end
    -- _failCount deliberately OUTLIVES its _failed entry -- that is what makes
    -- the backoff escalate rather than reset every time the ban lapses. So it
    -- needs its own bound, or an overnight grind in a dense area accumulates a
    -- row per corpse forever. Dropping the whole table is safe: the only cost
    -- is that a corpse still lying around starts its escalation again, and the
    -- threshold is far above the number of corpses that can be in range at once.
    if self._failCountN and self._failCountN > 500 then
        self._failCount, self._failCountN = {}, 0
        AA.Log:Debug(LOG, "cleared the corpse failure history (over 500 entries)")
    end

    -- Shared with HasWork(), so the promise and the tick cannot disagree.
    -- Full bags still open QUEST corpses (see _questOnlyOk): the loot window
    -- is where a junk item can be traded for the quest item (_questLootPass).
    local questOnly = not self:_bagsOk()
    if questOnly and not self:_questOnlyOk() then
        if Looting.DebugOn() then self:_sayPaused("bags") end
        return
    end

    local pick = self:_scan(questOnly)
    if not pick then return end
    self:_begin(pick)
end

function Looting:_begin(pick)
    local obj = pick.obj
    local x, y, z = fieldNum(obj, "x"), fieldNum(obj, "y"), fieldNum(obj, "z")
    if not (x and y and z) then
        if Looting.DebugOn() then
            self:_why(obj, guidOf(obj), "nopos", "its position is unreadable")
        end
        return
    end

    self._target = {
        ptr = ptrOf(obj), guid = guidOf(obj),
        x = x, y = y, z = z, mode = pick.mode,
        name = field(obj, "name"),
    }
    self._startedAt = GetTime()
    if Looting.DebugOn() then
        self:_say(self._target.guid, "go", 5, "%s", Looting.FormatTarget(
            self._target.name, pick.dist, x, y, (pick.mode == "skin") and "skin" or "loot"))
    end

    local cd = centreDist(self._target)
    if (cd and cd <= LOOT_REACH) or (not cd and pick.dist <= INTERACT_RANGE) then
        self._state = "acting"
        self:_interact()
        return
    end

    self._state = "moving"
    local ok, answer = self:_walkTo(self._target, false)
    if not ok then self:_finish("failed", "navigation error") return end

    -- MoveTo RETURNS FALSE WHEN THE ARBITER REFUSES IT. One system owns the feet
    -- at a time (navigation.lua's arbiter) and ours is "interaction" at priority
    -- 2, so a combat pull at 3 keeps them for up to NAV_OWNER_TTL -- and our
    -- callback was never installed, so nothing would have moved us out of
    -- "moving" until MOVE_TIMEOUT, whose _finish("failed") writes the corpse
    -- into the escalating 60 -> 600 s backoff. The corpse refused us nothing.
    -- _clear writes no backoff at all, and the next scan re-picks this corpse
    -- half a second later if it is still worth having.
    if answer == false then self:_clear("the feet are claimed by something else") end
end

-- One leg to t.x/y/z, the body's latest known position. Records the leg's end
-- in t.legX/Y/Z: that, not t.x, is what Navigation's destination is compared
-- against (the route-loss check in _tickMoving), because t.x follows the live
-- body and the leg is only re-issued once the two are ROUTE_DRIFT_SQ apart.
-- The caller sets _state = "moving" FIRST: an "already there" arrival is
-- synchronous. Returns pcall's ok and MoveTo's answer (false = refused).
--
-- closeIn: a short walk from "acting". Its arrival -- or failure -- hands back
-- to _interact, which measures the live distance again and decides.
-- groundOnly: a corpse is on the floor a few dozen yards away. Taking off for
-- it would cost more than the loot is worth, and the flight path is the one
-- with no terrain plan (see the divert fix, gatherer script.lua).
function Looting:_walkTo(t, closeIn)
    t.legX, t.legY, t.legZ = t.x, t.y, t.z
    t.closeInLeg = closeIn and true or false
    return pcall(function()
        return AA.Navigation:MoveTo(t.x, t.y, t.z, function(success)
            if not AA.running then return end
            if self._state ~= "moving" or self._target ~= t then return end
            if success or t.closeInLeg then
                self._state = "acting"
                self._startedAt = GetTime()
                self:_interact()
            else
                AA.Log:Debug(LOG, "could not reach %s, skipping it.",
                    tostring(t.name or "corpse"))
                self:_finish("failed", "unreachable (no route to it)")
            end
        end, nil, { owner = "interaction", groundOnly = true })
    end)
end

-- The live object-manager entry for a corpse we are already walking to, by guid.
--
-- Returns the entry, or nil when it cannot be found -- and NIL IS NOT "IT IS
-- GONE". A corpse streams in and out, and the caller must treat a nil as "no
-- news" rather than as permission to abandon the approach.
function Looting:_findDead(guid)
    if not guid then return nil end
    local OM = AA.ObjectManager
    if not OM then return nil end
    local ok, list = pcall(function() return OM:Dead() end)
    if not ok or type(list) ~= "table" then return nil end
    for i = 1, #list do
        local e = list[i]
        if guidOf(e) == guid then return e end
    end
    return nil
end

function Looting:_tickMoving()
    -- === GIVE UP AS SOON AS THE CORPSE STOPS BEING WORTH IT ==============
    --
    -- Owner, 2026-09-21: "running me to loot bodies that have no loot for me".
    --
    -- The approach used to be UNCONDITIONAL: once _begin committed, the only
    -- thing that could stop it was the 20s timeout or arrival. So a corpse
    -- picked at up to notice_range (50 yards) on a `lootable` reading was walked
    -- to in full even when it stopped being lootable a step later -- because
    -- somebody else took it, because the flag was stale when we read it at
    -- range, or because the body was already empty. The bot arrived, found
    -- nothing, and the trip was pure waste.
    --
    -- Re-read it during the walk and turn back the moment the answer changes.
    --
    -- ONLY ON A POSITIVE READING. A corpse that cannot be found right now is a
    -- streaming gap, not evidence -- "a nil is a question, not an answer" -- so
    -- an absent entry leaves the approach running and the timeout still guards
    -- it. We abandon only when we can SEE the entry and it tells us no.
    local now = GetTime()
    if now >= (self._nextRecheck or 0) then
        self._nextRecheck = now + SCAN_INTERVAL
        local t = self._target
        local e = t and self:_findDead(t.guid)
        local black = e and Looting._blackCircles()
        if black and Looting._inBlack(black, fieldNum(e, "x"), fieldNum(e, "y"),
                fieldNum(e, "z")) == true then
            -- Inside a blacklist zone: turn back rather than walk in. Positive
            -- reading only (an unreadable position leaves the approach running).
            if AA.Navigation and AA.Navigation:IsNavigating() then
                pcall(AA.Navigation.Stop, AA.Navigation)
            end
            AA.Log:Debug(LOG, "%s is inside a blacklist zone, turning back.",
                tostring(t.name or "corpse"))
            self:_finish(t.mode == "skin" and "skinned" or "looted")
            return
        end
        if e then
            local want = (t.mode == "skin") and "skinnable" or "lootable"
            if field(e, want) ~= true then
                if AA.Navigation and AA.Navigation:IsNavigating() then
                    pcall(AA.Navigation.Stop, AA.Navigation)
                end
                AA.Log:Debug(LOG, "%s is no longer %s, turning back.",
                    tostring(t.name or "corpse"), want)
                -- NOT a failure: nothing went wrong and the corpse did not
                -- defeat us, so it must not feed the escalating fail backoff.
                -- It is simply finished with.
                if Looting.DebugOn() then
                    self:_say(t.guid, "gone", 5,
                        "%s is no longer %s (already emptied or taken by someone else), turning back",
                        tostring(t.name or "corpse"), want)
                end
                self:_finish(t.mode == "skin" and "skinned" or "looted")
                return
            end
            -- FOLLOW THE BODY (see REROUTE_MAX). A mob that died fleeing, or
            -- was killed after a Nova and a back-off, was read at the pick
            -- somewhere it is not. Track the live position, and re-route once
            -- it is more than ROUTE_DRIFT_SQ from where this leg ends. An
            -- unreadable position is no news: the leg we have keeps running.
            local x, y, z = fieldNum(e, "x"), fieldNum(e, "y"), fieldNum(e, "z")
            if x and y and z then
                t.x, t.y, t.z = x, y, z
                local lx, ly, lz = t.legX or x, t.legY or y, t.legZ or z
                local sq = (x - lx) ^ 2 + (y - ly) ^ 2 + (z - lz) ^ 2
                if sq > ROUTE_DRIFT_SQ and (t.reroutes or 0) < REROUTE_MAX then
                    t.reroutes = (t.reroutes or 0) + 1
                    AA.Log:Debug(LOG, "%s is %.1fyd from where we are walking, re-routing (%d/%d)",
                        tostring(t.name or "corpse"), math.sqrt(sq), t.reroutes, REROUTE_MAX)
                    if Looting.DebugOn() then
                        self:_say(t.guid, "reroute" .. t.reroutes, 5,
                            "%s is not where it was seen (%.1fyd off), following it",
                            tostring(t.name or "corpse"), math.sqrt(sq))
                    end
                    local ok, answer = self:_walkTo(t, t.closeInLeg)
                    if not ok then
                        self:_finish("failed", "navigation error")
                    elseif answer == false then
                        self:_clear("the feet are claimed by something else")
                    end
                    -- Next tick re-checks the leg; an "already there" arrival
                    -- has moved us on to "acting" by now anyway.
                    return
                end
            end
        end
    end

    -- === DID SOMETHING ELSE TAKE THE ROUTE? ==============================
    --
    -- One system owns the feet, and a stronger claim wins: our "interaction" is
    -- priority 2 and a combat pull asks at 3, which the arbiter lets through
    -- (navigation.lua:987-1021). The winner's MoveTo then OVERWRITES _callback
    -- for its own leg, and Nav:Stop clears it without invoking it -- that is the
    -- documented contract, and the right one (a dropped callback means "we chose
    -- to abandon", not "unreachable").
    --
    -- But our arrival closure is the ONLY way out of this state. Losing it left
    -- us sitting here until MOVE_TIMEOUT, and _finish("failed") then wrote the
    -- corpse into the escalating 60 -> 600 s backoff -- punishing a perfectly
    -- good corpse because somebody else needed the feet for 20 seconds. Three
    -- fights over one body and it is ignored for ten minutes.
    --
    -- So notice the displacement and _clear, which writes nothing:
    --   * IsNavigating() false while we still believe we are walking -- a Stop
    --     from anywhere took our callback with it;
    --   * a destination that is no longer ours -- a new leg was accepted over
    --     the top of ours.
    -- A NIL DESTINATION IS NOT EVIDENCE. Only a readable position that is
    -- somewhere else counts; anything unreadable leaves the timeout guarding it,
    -- exactly as the trait re-check above leaves a streaming gap alone.
    local Nav = AA.Navigation
    local tt = self._target
    if Nav and tt then
        local lost = false
        if Nav.IsNavigating and not Nav:IsNavigating() then
            lost = true
        elseif Nav.GetDestination then
            local dest
            pcall(function() dest = Nav:GetDestination() end)
            if type(dest) == "table" then
                local dx = AA.UnwrapNum(dest.x)
                local dy = AA.UnwrapNum(dest.y)
                local dz = AA.UnwrapNum(dest.z)
                -- Against the LEG we issued (t.legX), not t.x: t.x follows
                -- the live body and may sit up to ROUTE_DRIFT_SQ off the leg.
                local lx, ly, lz = tt.legX or tt.x, tt.legY or tt.y, tt.legZ or tt.z
                if dx and dy and dz and lx and ly and lz then
                    local sq = (dx - lx) ^ 2 + (dy - ly) ^ 2 + (dz - lz) ^ 2
                    if sq > ROUTE_DRIFT_SQ then lost = true end
                end
            end
        end
        if lost then
            AA.Log:Debug(LOG,
                "something with a stronger claim took the route to %s, letting it go.",
                tostring(tt.name or "corpse"))
            self:_clear("route taken")
            return
        end
    end

    if GetTime() - (self._startedAt or 0) > MOVE_TIMEOUT then
        if AA.Navigation and AA.Navigation:IsNavigating() then
            pcall(AA.Navigation.Stop, AA.Navigation)
        end
        AA.Log:Debug(LOG, "approach timed out, skipping that corpse.")
        self:_finish("failed", ("timed out walking to it (%ds)"):format(MOVE_TIMEOUT))
    end
end

-- ObjectInteract takes the POINTER, never the engine object table. Handing it the
-- table silently does nothing -- measured on 2026-08-03, ObjectName(table)=nil
-- against ObjectName(pointer)="Orb of Translocation" -- and that is precisely
-- the bug that left the Gatherer unable to gather anything.
--
-- === ONE SHOT WAS NOT ENOUGH (owner, 2026-10-19, a repeat) ================
--
-- "the looting bug when npc dies and returning to loot doesn't loot the dead
-- npc" -- the bot walked back to the body and stood there. This used to fire
-- ObjectInteract ONCE, on the pointer captured at PICK time, in the same frame
-- Steering released the keys (Steering:_finish runs ReleaseAll, then the
-- arrival callback). Each of these loses that one shot silently, and then
-- _tickActing waited out ACT_TIMEOUT and backed a perfectly good corpse off:
--
--   * STALE POINTER. A pointer is a session address. A corpse that streamed
--     out and back in, or a walk interrupted by a fight, hands back a new one
--     -- the object table we picked is not the object that is there now. So
--     the live entry is RE-RESOLVED by guid on every attempt.
--   * STILL MOVING. The interact is dropped as a moving action. Stop first,
--     and interact on a later tick once the speed reads zero.
--   * OUT OF RANGE. The arrival radius is Steering's, 2D and lenient on height
--     by design; the corpse's CURRENT distance is the one that matters. Beyond
--     INTERACT_RANGE, a short MoveTo to the fresh position (up to
--     CLOSE_IN_MAX of them), and never an interact from out of range.
--
-- And _tickActing re-interacts while the corpse still reads lootable and no
-- loot window has opened -- see INTERACT_RETRY below.
local INTERACT_TRIES = 3        -- interacts per corpse, the first included
local INTERACT_RETRY = 1.0      -- s between them
local STOP_SETTLE    = 0.25     -- s to let a stop land before interacting
local STOP_WAITS_MAX = 4        -- settles before interacting regardless
local CAST_WAITS_MAX = 24       -- settles (6s) to let a cast end before interacting
local HOLDS_MAX       = 6        -- timeouts forgiven while casting or resting
local SKIN_SETTLE    = 2.5      -- s after a skinning cast ends before another interact (the corpse reads skinnable a moment longer; a second interact lands on an emptied corpse)
local REOPEN_AFTER   = 2.0      -- s a window may be shut with the corpse still flagged before a re-interact

-- True only while AA.Rest has a meal or bandage going. A throw is "not resting".
local function restingNow()
    local r = false
    pcall(function() r = (AA.Rest and AA.Rest.IsResting and AA.Rest:IsResting()) and true or false end)
    pcall(function() r = r or (AA.ConsumableUpkeep and AA.ConsumableUpkeep.IsBusy and AA.ConsumableUpkeep:IsBusy()) and true or false end)
    return r
end

-- True only when the player is definitely casting or channelling.
local function playerCasting()
    for _, fn in ipairs({ "UnitCastingInfo", "UnitChannelInfo" }) do
        local name
        pcall(function() name = AA.Unwrap(AA.Host[fn]("player")) end)
        if type(name) == "string" and name ~= "" then return true end
    end
    return false
end

function Looting:_interact()
    local t = self._target
    if not t then self:_finish("failed", "no object pointer to interact with") return end
    local now = GetTime()

    -- The LIVE entry, by guid. Not found is "no news" (see _findDead): keep the
    -- pointer we have and say so.
    local e = self:_findDead(t.guid)
    local changed, dist = false, nil
    if e then
        local p = ptrOf(e)
        if p ~= nil then
            changed = (p ~= t.ptr)
            t.ptr = p
        end
        local x, y, z = fieldNum(e, "x"), fieldNum(e, "y"), fieldNum(e, "z")
        if x and y and z then t.x, t.y, t.z = x, y, z end
        dist = fieldNum(e, "distance")
    else
        AA.Log:Debug(LOG, "%s is not in the object list right now, interacting with the pointer from the pick",
            tostring(t.name or "corpse"))
    end
    if not t.ptr then self:_finish("failed", "no object pointer to interact with") return end

    -- Too far from where the body IS: walk, never interact. An interact from
    -- out of range does nothing, and three of them followed by ACT_TIMEOUT was
    -- the bot standing still beside a body that slid after the pick (tester,
    -- 2026-11-23 -- see REROUTE_MAX). Up to CLOSE_IN_MAX short walks to the live
    -- position; still out of range after that, give the corpse up on the
    -- short, escalating fail TTL so a fresh approach comes back for it. An
    -- unreadable distance is a question, not "too far" -- interact.
    -- Forever measures to the body's CENTRE (see LOOT_REACH); `distance` is
    -- the fallback when that is unreadable, and retail's only test.
    local cd = centreDist(t)
    local gap, reach = dist, INTERACT_RANGE
    if cd then gap, reach = cd, LOOT_REACH end
    if gap and gap > reach then
        if (t.closeIns or 0) >= CLOSE_IN_MAX or not (t.x and t.y and t.z) then
            AA.Log:Debug(LOG, "%s still %.1fyd off after %d close-ins, not interacting from out of range",
                tostring(t.name or "corpse"), gap, t.closeIns or 0)
            self:_finish("failed", ("could not get within interact range (%.1fyd)"):format(gap))
            return
        end
        t.closeIns = (t.closeIns or 0) + 1
        AA.Log:Debug(LOG, "%s is %.1fyd off%s (> %.1f), closing in before interacting (%d/%d)",
            tostring(t.name or "corpse"), gap, cd and " its centre" or "", reach, t.closeIns, CLOSE_IN_MAX)
        if Looting.DebugOn() then
            self:_say(t.guid, "closein" .. t.closeIns, 5, "%s is %.1fyd away, stepping closer first",
                tostring(t.name or "corpse"), gap)
        end
        -- State BEFORE the call: an "already there" arrival is synchronous.
        -- Arrival or failure hands back here (closeIn), to measure again.
        self._state = "moving"
        self._startedAt = now
        local ok, answer = self:_walkTo(t, true)
        if not ok then
            self:_finish("failed", "navigation error")
        elseif answer == false then
            -- The arbiter refused the feet, exactly as in _begin: no backoff.
            self:_clear("the feet are claimed by something else")
        end
        return
    end

    -- Still moving: stop, and come back once it has landed. Bounded, so a
    -- speed that never reads zero (a slope, a knockback) cannot hold us here.
    if AA.IsMoving and AA.IsMoving("player") and (t.stopWaits or 0) < STOP_WAITS_MAX then
        t.stopWaits = (t.stopWaits or 0) + 1
        if AA.Navigation and AA.Navigation.IsNavigating and AA.Navigation:IsNavigating() then
            pcall(AA.Navigation.Stop, AA.Navigation)
        end
        if AA.Steering and AA.Steering.ReleaseAll then
            pcall(function() AA.Steering:ReleaseAll() end)
        end
        t.nextTry = now + STOP_SETTLE
        AA.Log:Debug(LOG, "still moving at %s, stopping before the interact", tostring(t.name or "corpse"))
        return
    end

    -- A cast in progress swallows the interact: the window opens but nothing is
    -- taken, and the corpse then times out and sits on the ignore list. Wait
    -- for the cast to end (bounded, and ACT_TIMEOUT still runs). An unreadable
    -- cast is a question, not a cast: interact.
    -- On Forever the wait is not capped at 6 s while AA.CastHold says a cast is in
    -- flight (aa/classic/framework.lua, bounded by the cast's own end time): a
    -- 10 s Revive Pet must be let finish, not interacted over at 6 s.
    local castHeld = false
    pcall(function() castHeld = type(AA.CastHold) == "function" and AA.CastHold() == true end)
    if castHeld or ((t.castWaits or 0) < CAST_WAITS_MAX and playerCasting()) then
        t.castWaits = (t.castWaits or 0) + 1
        t.castSeenAt = now
        t.nextTry = now + STOP_SETTLE
        AA.Log:Debug(LOG, "casting, waiting to interact with %s", tostring(t.name or "corpse"))
        return
    end

    t.tries = (t.tries or 0) + 1
    t.firstTry = t.firstTry or now
    t.nextTry = now + INTERACT_RETRY
    local H = AA.Host
    local ok = H and type(H.Unlock) == "function" and type(H.ObjectInteract) == "function"
        and pcall(H.Unlock, H.ObjectInteract, t.ptr)
    if not ok then
        self:_finish("failed", "the interact call failed")
        return
    end
    local dtxt = cd and ("%.1fyd from its centre"):format(cd)
        or (dist and ("%.1fyd"):format(dist) or "?yd")
    local ptxt = (not e) and "pointer from the pick (not in the list)"
        or (changed and "pointer CHANGED since the pick" or "same pointer")
    AA.Log:Debug(LOG, "interact %d/%d with %s at %s, %s", t.tries, INTERACT_TRIES,
        tostring(t.name or "corpse"), dtxt, ptxt)
    if Looting.DebugOn() then
        self:_say(t.guid, "try" .. t.tries, 5, "interact %d/%d with %s at %s (%s)",
            t.tries, INTERACT_TRIES, tostring(t.name or "corpse"), dtxt, ptxt)
    end
    if t.tries == 1 then
        AA.Log:Debug(LOG, "%s %s", (t.mode == "skin") and "Gathering from" or "Looting",
            tostring(t.name or "corpse"))
    end
end

-- Has a loot window opened for THIS corpse? Then the interact landed, and
-- another one would only reopen it. LOOT_OPENED is caught below whatever the
-- debug toggle says (autoloot can open and close it between two of our ticks);
-- LootFrame is the window that is up right now. Unreadable reads as "no".
function Looting:_lootWindowSeen()
    local t = self._target
    local since = t and t.firstTry
    if since and self._lootOpenedAt and self._lootOpenedAt >= since then return true end
    local shown = false
    pcall(function()
        local f = LootFrame
        shown = (f and f.IsShown and f:IsShown()) and true or false
    end)
    return shown
end

-- Completion is read off the corpse itself rather than from an event. The flag
-- is the ground truth the scan already trusts, so using it here keeps one
-- definition of "done" instead of two that can disagree: when the corpse stops
-- reporting lootable/skinnable, the job is done, whatever the UI did.
function Looting:_tickActing()
    local t = self._target
    if not t then self:_clear("no target") return end

    local OM = AA.ObjectManager
    local stillFlagged = false
    local found = false
    if OM then
        local ok, list = pcall(function() return OM:Dead() end)
        if ok and type(list) == "table" then
            for i = 1, #list do
                if guidOf(list[i]) == t.guid then
                    local f = (t.mode == "skin") and "skinnable" or "lootable"
                    stillFlagged = (field(list[i], f) == true)
                    found = true
                    break
                end
            end
        end
    end

    -- Loot debug: catch the loot window while it is open (the LOOT_OPENED
    -- handler below is the other net). Costs one config read when off.
    local dbg = Looting.DebugOn()
    if dbg and not (self._lastWindow and self._lastWindow.at >= (self._startedAt or 0)) then
        local s = Looting._readLootWindow()
        if s then self._lastWindow = { slots = s, at = GetTime() } end
    end

    -- === A QUEST ITEM IN THE WINDOW, BAGS FULL (owner, 2026-10-20) ======
    -- Autoloot took what fits; what is left waits in the open window. A
    -- quest item gets a junk item destroyed for it (_questLootPass). With the
    -- bags at 0 free and no quest item left, nothing more can be taken, so the
    -- corpse is closed and finished now instead of after ACT_TIMEOUT.
    if t.mode == "loot" and stillFlagged and self:_lootWindowSeen() then
        -- Everything still listed is refused (unique and carried, or the client
        -- said so): nothing more to take. Close it and file the corpse DONE.
        local items, refused = Looting._windowLeftovers()
        if items > 0 and refused == items then
            self:_closeRefusedWindow(t, "nothing left that can be taken")
            return
        end
        local r = self:_questLootPass(t.name or "corpse")
        -- No quest item left: take the rest ourselves (Blizzard's auto loot may
        -- be off, and the bot never turns it on). Coins still go with full bags.
        if r == "none" then
            local a = self:_takeAllPass()
            if a == "looted" or a == "waiting" then r = a end
        end
        if r == nil and (t.questPasses or 0) > 0 and not t.reopened and AA.running then
            -- The window closed while we were making room: open it once more,
            -- within the corpse's lifetime, to take the quest item.
            t.reopened = true
            t.tries = 0
            self._startedAt = GetTime()
            self._lootOpenedAt = nil
            t.firstTry = nil
            self:_interact()
            return
        elseif r == "stuck" then
            Looting._closeLoot()
            self:_finish("failed", "bags full of things we keep")
            return
        elseif r == "none" and self:_freeBagSlots() == 0 then
            t.fullAt = t.fullAt or GetTime()
            if GetTime() - t.fullAt >= 1.0 then
                AA.Log:Debug(LOG, "%s: bags full and no quest item in it, leaving the rest",
                    tostring(t.name or "corpse"))
                Looting._closeLoot()
                self._looted[t.guid] = GetTime() + DONE_TTL
                self:_clear(nil)
                return
            end
        elseif (r == "making" or r == "looted" or r == "waiting") and (t.questPasses or 0) < 40 then
            -- Still working the window: keep the corpse's timeout from firing
            -- -- bounded, so a LootSlot that never lands still times out.
            t.questPasses = (t.questPasses or 0) + 1
            self._startedAt = GetTime()
            t.fullAt = nil
        end
    end

    -- A gather (skin/herb/mine) with Blizzard's auto loot off opens a window too.
    if t.mode == "skin" and stillFlagged and self:_lootWindowSeen() then
        local a = self:_takeAllPass()
        if (a == "looted" or a == "waiting") and (t.questPasses or 0) < 40 then
            t.questPasses = (t.questPasses or 0) + 1
            self._startedAt = GetTime()
        end
    end

    if not stillFlagged then
        AA.Log:Debug(LOG, "%s done: %s", t.mode, tostring(t.name or "corpse"))
        if dbg then
            local w = self._lastWindow
            local what = (w and w.at >= (self._startedAt or 0))
                and Looting.FormatItems(w.slots)
                or "(item list unavailable: the window closed before it could be read)"
            if found then
                self:_say(t.guid, "done", 5, "%s %s: %s",
                    (t.mode == "skin") and "gathered from" or "looted",
                    tostring(t.name or "corpse"), what)
            else
                self:_say(t.guid, "done", 5,
                    "%s is gone (despawned or out of view), %s not confirmed",
                    tostring(t.name or "corpse"), (t.mode == "skin") and "gather" or "loot")
            end
        end
        -- A LOOTED corpse may still be skinnable. Clearing rather than marking
        -- it lets the very next scan pick the same corpse up in skin mode, which
        -- is the "loot then skin" order Baneto's state machine produces.
        if t.mode == "loot" then
            self._looted[t.guid] = GetTime() + DONE_TTL
            self:_clear(nil)
        else
            self:_finish(nil)
        end
        return
    end

    -- Still flagged. Interact again: a stop that has now landed, or another try
    -- on a fresh pointer -- unless a loot window shows the last one landed.
    -- A window that opened and has since shut with the corpse still flagged did
    -- not deliver (the 8s timeout then ignored the corpse for a minute): try again.
    local retry = not self:_lootWindowSeen() and not restingNow()
    -- A skinning cast that has just ended: autoloot is taking the leather and the
    -- flag has not cleared yet. Another interact now lands on an emptied corpse.
    if retry and t.mode == "skin" and t.castSeenAt then
        if playerCasting() then t.castSeenAt = GetTime() end
        if (GetTime() - t.castSeenAt) < SKIN_SETTLE then retry = false end
    end
    if not retry and self._lootOpenedAt and not lootShown() and not restingNow()
        and GetTime() - self._lootOpenedAt >= REOPEN_AFTER then
        retry = true
        self._lootOpenedAt = nil
    end
    if t.nextTry and GetTime() >= t.nextTry and (t.tries or 0) < INTERACT_TRIES
        and retry then
        self:_interact()
        if self._state ~= "acting" then return end
    end

    if GetTime() - (self._startedAt or 0) > ACT_TIMEOUT then
        -- A meal or a cast in progress is why nothing was taken, not the corpse:
        -- wait it out (bounded) rather than ignore the body for a minute.
        if (t.holds or 0) < HOLDS_MAX and (playerCasting() or restingNow()) then
            t.holds = (t.holds or 0) + 1
            t.tries = 0
            t.nextTry = GetTime() + STOP_SETTLE
            self._startedAt = GetTime()
            AA.Log:Debug(LOG, "%s: busy casting/resting, holding the %s (%d/%d)",
                tostring(t.name or "corpse"), t.mode, t.holds, HOLDS_MAX)
            return
        end
        -- A refusal seen during this attempt means "nothing more to take", not
        -- "unreachable": close the window and file the corpse done.
        if Looting._lastRefusalAt and Looting._lastRefusalAt >= (t.firstTry or self._startedAt or 0) - 1 then
            self:_closeRefusedWindow(t, "the client refused the item")
            return
        end
        AA.Log:Debug(LOG, "%s timed out on %s, skipping it.", t.mode,
            tostring(t.name or "corpse"))
        self:_finish("failed", ("still flagged after %ds (empty window, locked item or full bags?)")
            :format(ACT_TIMEOUT))
    end
end

-- Own ticker: V2 has no central loop over AA.systems (see the note above the
-- flight ticker in aa/core/bootstrap.lua). C_Timer rather than OnUpdate because
-- nothing here needs frame resolution -- the scan is throttled to 0.5s anyway.
-- === AUTO-LOOT TOGGLE ===
--
-- Owner, 2026-11-30: "we should NOT be touching blizzards auto loot settings"
-- and "our auto loot setting toggle should stop the bot from going to a mob and
-- looting it... simple as that". So:
--   * inventory.auto_loot is OUR switch and nothing else: OFF = the Looting
--     system never walks to or opens a corpse, whatever script is running
--     (rotation only, grinding, questing, Slave). It gates update/HasWork.
--   * Blizzard's autoLootDefault CVar is the player's and is never written. It
--     used to be mirrored from this setting (and forced ON by Questing), which
--     both overrode the player's own choice and left this switch unable to stop
--     the walk. With the CVar off a window opens on interact, and
--     _takeAllPass empties it slot by slot instead.
-- Default ON.
function Looting:AutoLootEnabled()
    return AA.Config:Get("inventory.auto_loot", true) and true or false
end

-- Called by the Settings checkbox. Persists only.
function Looting:SetAutoLoot(on)
    on = on and true or false
    AA.Config:Set("inventory.auto_loot", on)
    AA.Config:Save()
    if not on and self:IsBusy() then self:Stop("auto loot off") end
    AA.Log:Info(LOG, "auto-loot %s", on and "ON" or "OFF")
    return on
end

AA.Looting = Looting

if AA.systems then table.insert(AA.systems, Looting) end

-- Loot debug: remember the window the moment it opens, before autoloot empties
-- it. The stamp is ALWAYS taken (it is what stops _tickActing re-interacting a
-- corpse whose window already opened); the item read returns first thing when
-- the toggle is off.
pcall(function()
    local f = CreateFrame("Frame")
    f:RegisterEvent("LOOT_OPENED")
    pcall(f.RegisterEvent, f, "UI_ERROR_MESSAGE")
    f:SetScript("OnEvent", function(_, event, a, b)
        if event == "UI_ERROR_MESSAGE" then
            pcall(Looting._onUIError, a, b)
            return
        end
        Looting._lootOpenedAt = GetTime()
        -- A window this system is not working (a chest the quest engine
        -- opened): re-check it a few times as autoloot settles, so a quest
        -- item in it still gets its slot. Our own corpses are handled in
        -- _tickActing; the pass is gap-throttled so the two cannot double up.
        pcall(function()
            if not (C_Timer and C_Timer.After) then return end
            local delays = { 0.4, 1.2, 2.4, 3.6, 5.0 }
            -- the human pause before the first slot (up to 3s) eats into those
            if AA.Humanise and AA.Humanise.Enabled and AA.Humanise:Enabled() then
                delays = { 0.4, 1.2, 2.4, 3.6, 5.0, 6.5, 8.0 }
            end
            for _, d in ipairs(delays) do
                C_Timer.After(d, function()
                    if Looting._state == "acting" then return end
                    pcall(Looting._questLootPass, Looting, "chest")
                end)
            end
        end)
        if not Looting.DebugOn() then return end
        local s = Looting._readLootWindow()
        if s then Looting._lastWindow = { slots = s, at = GetTime() } end
    end)
end)

do
    local last = GetTime()
    local ticker = CreateFrame("Frame")
    ticker:SetScript("OnUpdate", function()
        local now = GetTime()
        local dt = now - last
        if dt < 0.1 then return end
        last = now
        if not AA.Looting then return end
        local ok, err = pcall(Looting.update, Looting, dt)
        if not ok then AA.Log:Error(LOG, "tick error: %s", tostring(err)) end
    end)
end

return Looting
