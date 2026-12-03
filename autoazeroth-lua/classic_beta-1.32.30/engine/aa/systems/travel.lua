-- aa/systems/travel.lua
-- "Go to the nearest X" -- bank, mailbox, vendor, repair, flight master -- plus
-- the navigation path overlay.
--
-- === HOW A DESTINATION IS FOUND -- TWO STAGES ============================
--
-- It used to be one stage: ask the object manager, and if it cannot see the
-- thing, fail. That capped Travel at TRAVEL_RANGE (1000 yd) for a reason that
-- had nothing to do with 1000 yards -- the object manager only holds what the
-- CLIENT HAS STREAMED IN, so a bank three streets away simply has no readable
-- position. The cap was the honest edge of what we could see, not a choice.
--
-- aa/data/service_npcs.lua removes it. That file is generated from TDB and
-- carries the world coordinates of every service NPC in the game, so a
-- destination no longer has to be on screen to have a position.
--
--   STAGE 1 -- COARSE, FROM THE TABLE.
--     Filter AA.ServiceNPCData.categories[<category>] to entries whose `m`
--     matches the player's CURRENT map id, then take the nearest by 3D
--     distance. That is the route target when the live world has nothing.
--     This is the part that removes the distance cap.
--
--   STAGE 2 -- FINE, FROM THE LIVE WORLD.
--     The object manager lookup is unchanged and WINS whenever it returns
--     anything. A live object is the truth and the table is a snapshot: NPCs
--     wander, and phasing/instancing moves them wholesale. A table row says
--     where a banker STOOD when the DB was dumped.
--
--     So: live if we have it, table otherwise -- and once the character is
--     within RETARGET_RANGE of a coarse (table) target, re-ask the object
--     manager. By then the real NPC has streamed in, and if it is somewhere
--     else we re-route to where it ACTUALLY is rather than walking to a
--     remembered spot and stopping next to nothing.
--
-- === WHY THE MAP-ID FILTER IS NOT AN OPTIMISATION ========================
--
-- CROSS-CONTINENT TRAVEL DOES NOT WORK, and this filter is what enforces that
-- honestly. aa/systems/navigation.lua:821 Nav:WorldMoveTo is an explicit NOT
-- PORTED block -- hearthstones, portals, class teleports and boarding a flight
-- master are all V1 machinery that does not exist here, and it refuses rather
-- than pretending. Every continent has its OWN coordinate origin, so a table
-- row from another map is a perfectly plausible-looking (x,y,z) that AANav will
-- happily try to walk to. Filtering by the player's map id is what stops us
-- pathing into the ocean; a destination on another map fails with a message
-- that says so.
--
-- === HOW IT IS PATHED ====================================================
--
-- ALWAYS through AANav, including when the target is 10 yards away. The point
-- of routing a short hop is not distance, it is that the corridor is
-- collision-checked: a straight line to a mailbox on the far side of a wall
-- walks into the wall. Owner ruling 2026-07-30.
--
-- Smoothing is the engine's, not ours, in two layers:
--   1. SERVER: the path wrapper passes options.smooth (default true) through to
--      GenerateLocalPath as its 9th argument (utils/nav.lua:157), which our
--      shim forwards to AANav.
--   2. CLIENT: none, deliberately. AA.simplifyPath (utils/nav.lua:89) --
--      radial-distance culling then Douglas-Peucker -- USED to run over every
--      corridor here. It was removed 2026-09-24: measured on a live 16-point,
--      56.3 yd corridor it returned 3 points at EVERY tolerance from 0.75 down
--      to 0.10, because Douglas-Peucker preserves shape rather than density and
--      AANav's densified waypoints are nearly collinear by construction. It was
--      undoing the server's densify pass in full. See the long note above
--      TryRoute.
local Host, AA = ...

local Travel = {
    _path      = nil,   -- last route, for the overlay
    _pathAt    = 0,
    _dest      = nil,
    _visuals   = nil,
}

-- === WALL CLEARANCE ======================================================
--
-- READ THIS BEFORE ADDING A CLIENT-SIDE WALL PROBE.
--
-- The 1.5 yd push-away already exists and is done SERVER-SIDE by AANav: the V2
-- corridor waypoint builder runs QueryPipeline::avoidObjects() (a wrapper over
-- pushAroundObjects) plus avoidEdge() for cliff/wall clearance, and both use a
-- geometry test for walkable tops so they do NOT false-trigger on stairs,
-- ramps or bridges (MD 07-navigation/nav.md, "Object overlay -- current
-- truth").
--
-- V1 tried the client-side version and DELETED it. Its note, verbatim from
-- AA/engine/systems/navigation.lua:1498-1504:
--
--     No client-side wall probe here. The server's V2 corridor ... already
--     re-derives a collision-checked path on every advance. A flat horizontal
--     TraceLine can't distinguish a wall from a ramp/step, so it
--     false-positived on slopes (all over Orgrimmar) and triggered constant
--     replans -> zig-zag.
--
-- So we do not push corners ourselves. What we DO is show the server's work:
-- every waypoint carries `edge_dist`, the distance to a true mesh edge, and a
-- corner sitting inside EDGE_MARK yards of one is a corner the avoid pass had
-- to shove. Those render in the "amended" colour.
--
-- Separately, `nav.aanav_wobble = 1.5` in V1 is NOT clearance -- it is random
-- +/-1.5 yd humanisation jitter on the aim point, applied only to waypoints the
-- server flagged wobble_safe. Do not confuse the two numbers.
local EDGE_MARK = 1.5

-- === DESTINATIONS ========================================================
--
-- `service` resolves an NPC by its <Title>, `name` resolves a gameobject by
-- name. Both go through the object manager. SERVICE/NAME text is English-only
-- and needs localising before this ships outside enUS.
-- `service` keys MUST be ones OM.SERVICE_TITLES actually defines -- it warns
-- "unknown service" and returns nothing otherwise. MEASURED: "bank" is not a
-- key; the banker NPC is under "banker", and a Bank is also a gameobject, so
-- that entry carries both and takes whichever is nearer.
-- STAGE 1's key into AA.ServiceNPCData.categories comes from `service` through
-- TABLE_CATEGORY below -- the two vocabularies do NOT match and translating
-- them is not optional. `category` is spelled out only where there is no
-- service key to translate FROM: a mailbox is a gameobject, so the object
-- manager resolves it by name and there is no OM service for it at all.
local DESTINATIONS = {
    -- `interact` is the AA.Interact.TARGETS preset to fire ON ARRIVAL (owner,
    -- 2026-08-05: "if we path to a bank, mailbox, vendor, repair, whatever.. we
    -- need to interact with that NPC / Object when we arrive"). Travel used to
    -- walk you there and stop, leaving the last click to you. Every one of these
    -- presets already existed in aa/systems/interact.lua with its own confirm
    -- frame; nothing was missing but the wiring.
    { key = "bank",     label = "Bank",          service = "banker", name = "Bank",
      interact = "bank" },
    -- `caravanService` / `caravanInteract` are the CARAVAN-ONLY overrides, read
    -- by the AA.Caravan hook in GoTo and by nothing else. A mailbox is a
    -- gameobject you walk to, but the mount's mailbox is Melanie Morten, a
    -- <Mail Courier> NPC -- so the walking route and the mount route need
    -- different ways of finding the thing while sharing the MailFrame confirm.
    --
    -- Kept OFF `service`, deliberately: putting "mailbox" there would change
    -- Resolve's search for the walking route too, and the gameobject lookup that
    -- already works is not what needs fixing.
    { key = "mailbox",  label = "Mailbox",       name = "Mailbox",
      category = "mailbox", interact = "mailbox",
      caravanService = "mailbox", caravanInteract = "mail_courier" },
    { key = "vendor",   label = "Vendor",        service = "vendor",
      interact = "vendor" },
    { key = "repair",   label = "Repair",        service = "repair",
      interact = "repair" },
    { key = "flight",   label = "Flight Master", service = "flightmaster",
      interact = "flightmaster" },
    -- Auction House (owner, 2026-08-05: "we need to add 'Auction House' to the
    -- goto nearest as well please").
    --
    -- Costs nothing but this line: both stages already knew how to find one.
    -- The object manager has `auctioneer` in NPC_FLAGS (0x200000) AND in
    -- SERVICE_TITLES ("auctioneer"), and TABLE_CATEGORY already maps
    -- auctioneer -> auctioneer for the service-NPC table. Only the picker entry
    -- was missing.
    --
    -- NO `name` field, deliberately. "Bank" is a real gameobject you can stand
    -- at, so that entry carries a name and takes whichever is nearer; an auction
    -- house is the NPC, and giving it name="Auction House" would send the
    -- name-search stage hunting a gameobject that does not exist under that name
    -- in any locale -- the exact mistake the comment above this table records
    -- for "Bank".
    { key = "auction",  label = "Auction House", service = "auctioneer",
      interact = "auction" },
}

-- === MORE DESTINATIONS WHERE THE IMPORTED SERVICE LIST EXISTS (2026-10-13) ==
--
-- classic_beta carries aa/data/classic_beta/service_claims.lua -- third-party
-- CLAIMS about where service NPCs stand (aa/systems/service_claims.lua). It
-- knows innkeepers and trainers the object manager has no way to find by
-- title, so those become destinations THERE and nowhere else: on every other
-- flavour Destinations() answers the six rows above, the same table as ever.
--
-- `category` with no `service` is a table-only lookup. `detail` narrows it to
-- one class or profession; "class" means the character's own.
local CLAIM_DESTINATIONS = {
    { key = "innkeeper",      label = "Innkeeper",      service = "innkeeper",
      interact = "innkeeper" },
    { key = "class_trainer",  label = "Class Trainer",  category = "class_trainer",
      detail = "class" },
    { key = "riding_trainer", label = "Riding Trainer", category = "riding_trainer" },
    -- 2026-11-08: claim kinds the imported list gained. Table-only, like the trainers: the
    -- stable master's CLAIM kind is "stablemaster" (the service table's own spelling,
    -- "stable_master", is the other vocabulary -- see TABLE_CATEGORY).
    { key = "stable_master",  label = "Stable Master",  category = "stablemaster" },
    { key = "weapon_master",  label = "Weapon Master",  category = "weapon_master" },
    { key = "portal_trainer", label = "Portal Trainer", category = "portal_trainer" },
    -- 2026-11-10 (owner: "Go to nearest has no Ammo Vendor entry"). Not a claim KIND:
    -- the imported seller list (AA.VendorItems, category "ammo") says who sells
    -- ammo, the service claims say where they stand. Specific to the character's
    -- ammo family -- arrows for a bow or crossbow, bullets for a gun (Buying:AmmoFamily);
    -- a family that will not read lists every ammo seller, and no ammo weapon at
    -- all lists none. Table-only (no live stage) and walk-only (no interact).
    { key = "ammo_vendor",    label = "Ammo Vendor",    category = "ammo_vendor",
      ammoVendor = true },
}
local CLAIM_PROFESSIONS = { "Alchemy", "Blacksmithing", "Cooking", "Enchanting", "Engineering",
                            "First Aid", "Fishing", "Herbalism", "Leatherworking", "Mining",
                            "Skinning", "Tailoring" }

-- AA.ServiceClaims when it is loaded AND enabled (classic_beta with its data
-- file), else nil. Every claims branch in this file hangs off this one test.
local function claimsOn()
    local SC = AA.ServiceClaims
    if SC and SC.Enabled and SC:Enabled() then return SC end
    return nil
end

function Travel:Destinations()
    if not claimsOn() then return DESTINATIONS end
    if not self._destsAll then
        local all = {}
        for i = 1, #DESTINATIONS do all[#all + 1] = DESTINATIONS[i] end
        for i = 1, #CLAIM_DESTINATIONS do all[#all + 1] = CLAIM_DESTINATIONS[i] end
        for i = 1, #CLAIM_PROFESSIONS do
            local p = CLAIM_PROFESSIONS[i]
            all[#all + 1] = { key = "trainer_" .. p:lower():gsub(" ", "_"),
                              label = p .. " Trainer", category = "profession_trainer", detail = p }
        end
        self._destsAll = all
    end
    return self._destsAll
end

local CLASS_NAME = { WARRIOR = "Warrior", PALADIN = "Paladin", HUNTER = "Hunter", ROGUE = "Rogue",
                     PRIEST = "Priest", SHAMAN = "Shaman", MAGE = "Mage", WARLOCK = "Warlock",
                     DRUID = "Druid" }

-- The class or profession a destination is narrowed to: nil when it is not
-- narrowed, false + why when it should be and cannot be read (a nil is a
-- question -- the nearest trainer of ANY class is not an answer to it).
function Travel:_detailFor(dest)
    if not dest.detail then return nil end
    if dest.detail ~= "class" then return dest.detail end
    local token
    pcall(function()
        local _, t = UnitClass("player")
        token = AA.Unwrap and AA.Unwrap(t) or t
    end)
    local name = type(token) == "string" and CLASS_NAME[token] or nil
    if not name then return false, "could not read this character's class" end
    return name
end

-- === A CLASS TRAINER MUST TEACH THE CHARACTER'S OWN CLASS (2026-11-09) ====
--
-- Tester: "using travel, going to class trainer must respect the player's class
-- and go to the CORRECT trainer". The lookup already narrows by class, but the
-- narrowing was a substring test inside the claims lookup, so one stray row
-- (or a future detail text such as "Hunter Pet") would be a wrong trainer, and
-- a trainer row with NO class text was never ruled out at this end. This is the
-- last word on it: a row is a trainer for `className` only when its own
-- `detail` IS that class, whole and case-insensitive. A row whose class cannot
-- be read is not a match (a nil is a question, not a yes).
function Travel.TeachesClass(rec, className)
    if type(rec) ~= "table" or type(className) ~= "string" then return false end
    local det = rec.detail
    if type(det) ~= "string" then return false end
    return det:lower() == className:lower()
end

-- Why there is no trainer of `className` to walk to. Pure. `maps` is the list
-- of map ids on which a trainer of that class (for this faction) is known.
function Travel.NoClassTrainerWhy(className, mapId, maps)
    local list, here = {}, false
    for i = 1, #(maps or {}) do
        if maps[i] == mapId then here = true else list[#list + 1] = tostring(maps[i]) end
    end
    if here then
        return ("every known %s trainer on this map was ruled out (unreachable, too far, or not "
            .. "answering)"):format(className)
    end
    if #list > 0 then
        return ("no %s trainer is known on this map (%s); the known ones are on map %s, and "
            .. "Travel does not cross continents"):format(className, tostring(mapId), table.concat(list, ", "))
    end
    return ("no %s trainer is known for this faction in the data (nothing was guessed from another "
        .. "class)"):format(className)
end

-- Map ids on which a trainer of `className` is known to this character: the
-- imported list (its own faction only) and the guide's harvested trainers.
function Travel:_classTrainerMaps(className)
    local seen, out = {}, {}
    local function add(m)
        m = tonumber(m)
        if m and not seen[m] then seen[m] = true; out[#out + 1] = m end
    end
    local SC = claimsOn()
    local D = AA.ServiceClaimsData
    local kinds = D and D.kinds and D.kinds.class_trainer
    if SC and type(kinds) == "table" then
        local mine = SC:Faction()
        for m, rows in pairs(kinds) do
            for i = 1, #rows do
                local raw = rows[i]
                local det = raw.d and D.details and D.details[raw.d] or nil
                if SC.Fits(raw[5], mine) ~= false
                    and Travel.TeachesClass({ detail = det }, className) then
                    add(m)
                    break
                end
            end
        end
    end
    local data = AA.ServiceNPCData
    local list = data and type(data.categories) == "table" and data.categories.trainer
    if type(list) == "table" then
        for i = 1, #list do
            local e = list[i]
            if type(e) == "table" and e._guide and Travel.TeachesClass(e, className) then add(e.m) end
        end
    end
    table.sort(out)
    return out
end

-- === THE TWO VOCABULARIES DO NOT MATCH, AND THAT IS HANDLED HERE =========
--
-- V2's object manager names its services in OM.SERVICE_TITLES / OM.NPC_FLAGS;
-- the generated table names its categories in AA.ServiceNPCData.categories.
-- They agree on banker / vendor / repair / flightmaster / innkeeper /
-- auctioneer / trainer -- and DISAGREE on exactly one:
--
--     object manager : "stablemaster"     (object_manager.lua:639, 679)
--     service table  : "stable_master"
--
-- That is the whole reason this map exists instead of `dest.service` being
-- passed straight through as the category. Nothing in DESTINATIONS uses the
-- stable master today, so a passthrough would have looked correct forever and
-- then silently found nothing on the first day someone added one -- and a
-- lookup that returns nothing is indistinguishable from "there isn't one
-- nearby". Written down and translated, not left to be discovered.
--
-- The table also carries categories the object manager has NO service key for
-- at all (mailbox, spirit_healer, barber, transmogrifier, void_storage,
-- guild_master, class_trainer, profession_trainer). Those are table-only: the
-- live stage cannot resolve them by service, and for mailbox it does not need
-- to -- a mailbox is a GAMEOBJECT and resolves by name instead.
local TABLE_CATEGORY = {
    banker       = "banker",
    vendor       = "vendor",
    repair       = "repair",
    flightmaster = "flightmaster",
    innkeeper    = "innkeeper",
    auctioneer   = "auctioneer",
    trainer      = "trainer",
    stablemaster = "stable_master",   -- THE MISMATCH. Do not "tidy" this away.
}

-- Object-manager service key -> service-table category. Returns nil and warns
-- for anything unmapped rather than guessing that the two names are the same.
function Travel:TableCategory(service)
    if type(service) ~= "string" then return nil end
    local cat = TABLE_CATEGORY[service]
    if not cat then
        AA.Log:Warn("Travel",
            "service '%s' has no service-table category, table lookup skipped "
            .. "(add it to TABLE_CATEGORY in aa/systems/travel.lua).", service)
        return nil
    end
    return cat
end

-- The LIVE stage's reach. Not the reach of Travel as a whole any more.
--
-- The buckets only hold what is inside pve_object_distance, so a bank three
-- streets away is invisible to NearestService no matter how large a maxDist it
-- is given. OM:FindFar sweeps the raw object list instead, which is why it
-- exists, and it is the fallback here. Past this, stage 1 takes over.
local TRAVEL_RANGE = 1000

function Travel:Range() return TRAVEL_RANGE end

-- HOW FAR A `service` LOOKUP ACTUALLY REACHES, which is NOT TRAVEL_RANGE.
--
-- OM:NearestService only ever walks the `units` bucket, and that bucket is
-- distance-filtered by the engine's pve_object_distance (OM:ScanDistance, measured
-- 250 on this client) -- there is no long-range sweep for a SERVICE at all,
-- only for a `name`. So passing 1000 and then reporting "no vendor within
-- 1000 yd" states a fact about a distance nothing looked at, and the user reads
-- it as "there is no vendor in this city".
--
-- Returns the SMALLER of the two. Falls back to TRAVEL_RANGE if the scan
-- distance is unreadable -- a nil is a question, and answering it with a
-- confident small number would under-report the reach instead of over-.
function Travel:ServiceReach()
    local reach = TRAVEL_RANGE
    local OM = AA.ObjectManager
    if OM and OM.ScanDistance then
        local ok, d = pcall(function() return OM:ScanDistance() end)
        d = ok and tonumber(d) or nil
        if d and d > 0 and d < reach then reach = d end
    end
    return reach
end

-- How close to a COARSE (table) target we have to get before re-asking the live
-- world. 200 yd is comfortably outside the object manager's default PvE scan
-- distance (250 yd), so by the time we arrive the real NPC has had a chance to
-- stream in and be seen.
local RETARGET_RANGE = 200

-- Don't re-route for a target that has barely moved. A live object a few yards
-- off the table row is the same NPC standing where it always stands; tearing
-- down a working route for that is churn, not accuracy.
local RETARGET_MIN_MOVE = 8

-- The player's current instance/map id, THE SAME WAY THE REST OF THE CODEBASE
-- READS IT: AA.GetMapID(), aa/core/compat.lua:44 -- the ported V1 shim that
-- prefers the unlocker's own GetMapID and falls back to GetInstanceInfo's 8th
-- return through Unlock. aa/systems/flight.lua:2282 calls it bare. No new
-- reader was invented here and none should be.
--
-- TRAP, INHERITED AND KEPT: it returns 0 rather than nil when it cannot read
-- anything, which is V1's contract -- and 0 is ALSO the real map id of Eastern
-- Kingdoms. So an unreadable map id looks exactly like standing in Stormwind.
-- We keep the contract (changing it would break flight, which compares without
-- a guard) and note it here: if stage 1 ever starts offering Eastern Kingdoms
-- coordinates while you are demonstrably somewhere else, this is why.
-- DELIBERATELY NOT AA.GetMapID(), and this is not a style preference.
--
-- aa/core/compat.lua:43 returns 0 when BOTH its reads fail -- "Returns 0 rather
-- than nil so callers can compare without a guard -- V1's contract, kept". For
-- aa/systems/flight.lua, which only asks "am I still on the same map", that is
-- the right trade. HERE IT IS DANGEROUS: 0 is also Eastern Kingdoms, so a failed
-- read while standing in Kalimdor would silently pass the cross-continent gate
-- and hand back a Stormwind bank -- and flying at it is the exact "into the
-- ocean" outcome the gate exists to prevent.
--
-- So this re-derives the id with an explicit success signal instead of
-- inheriting the sentinel. compat.lua is left alone: flight depends on its
-- contract, and changing it under flight to suit travel would be the tail
-- wagging the dog.
--
-- Returns nil when the map genuinely could not be read. Every caller already
-- treats nil as "refuse", which is the safe direction.
-- === GetInstanceInfo FIRST, AND THE ORDER IS THE WHOLE FIX ==============
--
-- Owner, 2026-09-26: "map click thinks im on a diff map? im not?"
--
-- MEASURED standing in Elwynn Forest on classic_beta:
--
--     GetMapID()                  -> 1429    Elwynn's uiMapID
--     GetInstanceInfo instanceId  ->    0    Eastern Kingdoms, the WORLD map id
--
-- This used to try GetMapID FIRST, inheriting the order from AA.GetMapID
-- (compat.lua:44), V1's shim. That order is only correct where the unlocker's
-- GetMapID answers a world map id -- and on this client it answers a uiMapID.
--
-- So "where am I" came back 1429 while MapTravel:Resolve had already turned the
-- click into a WORLD map id via GetWorldPosFromMapPos (Eastern Kingdoms = 0).
-- Two different number spaces compared directly at map_travel.lua:182, which
-- can never match, so every map click was refused as cross-continent and every
-- leg after it failed with "no route".
--
-- map_travel.lua's own header documents this exact trap -- and uses Elwynn 1429
-- against Eastern Kingdoms 0 as its worked example. The destination side got it
-- right; the "where am I" side walked into it.
--
-- GetInstanceInfo's 8th return is a Blizzard API with a defined meaning on
-- every flavour: the instance/world map id. The unlocker's GetMapID is a native
-- whose semantics vary by build. Preferring the defined one is not a
-- preference, it is the only reading that cannot silently mean two things.
--
-- RETAIL IS UNAFFECTED. Where GetMapID already answered the world map id, both
-- reads agree and the swap is a no-op; only the client where they disagree
-- changes, and there the new answer is the correct one.
--
-- compat.lua is deliberately left alone. flight.lua only asks "am I still on
-- the same map", and a uiMapID compared against a uiMapID answers that
-- correctly -- changing the shim under flight to suit travel would be the tail
-- wagging the dog, exactly as the note above says.
function Travel:PlayerMapID()
    local id
    pcall(function()
        local unlock = AA.Host and AA.Host.Unlock
        if type(unlock) ~= "function" then return end
        local _, _, _, _, _, _, _, instanceId = unlock(AA.Host.GetInstanceInfo)
        id = tonumber(instanceId)
    end)
    if id then return id end
    -- Fallback only. Kept because a build where Unlock or GetInstanceInfo is
    -- unreachable should still answer something rather than refuse every
    -- destination -- and on such a build GetMapID is the only reader left.
    pcall(function()
        if AA.Host and type(AA.Host.GetMapID) == "function" then id = tonumber(AA.Host.GetMapID()) end
    end)
    -- No `or 0` fallback on purpose -- see above.
    return id
end

local function dist3(ax, ay, az, bx, by, bz)
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return (dx * dx + dy * dy + dz * dz) ^ 0.5
end

-- === STAGE 2: THE LIVE WORLD (unchanged) =================================
--
-- Returns the object handle, or nil + why. Everything about this is as it was;
-- it is now the SECOND half of the resolve rather than the whole of it.
function Travel:_find(dest)
    local OM = AA.ObjectManager
    if not OM then return nil, "object manager unavailable" end

    local obj, kind
    -- The reach the SERVICE leg really has (see Travel:ServiceReach). Computed
    -- once so the search and the refusal message cannot disagree.
    local serviceReach = self:ServiceReach()
    -- `_cheap` (Travel:Preview, the panel's "what would Go find" line): the
    -- title scan costs a mouseover swap per unit and the raw sweep walks every
    -- object, so neither runs for a preview.
    if dest.service and OM.NearestService and not self._cheap then
        -- The third answer says HOW it was found: "known" (a name a merchant
        -- window proved), "candidate" (a title match, unconfirmed), or nil.
        local ok, res, _, how = pcall(function() return OM:NearestService(dest.service, serviceReach) end)
        if ok then obj, kind = res, how end
    end
    if not obj and dest.name and OM.NearestByName then
        for _, bucket in ipairs({ "objects", "units" }) do
            local ok, res = pcall(function() return OM:NearestByName(bucket, dest.name) end)
            if ok and res then obj = res break end
        end
    end
    -- Raw sweep beyond the buckets. Only reached when the managed lists have
    -- nothing, so the cost is paid once per failed lookup rather than per click.
    if not obj and dest.name and OM.FindFar and not self._cheap then
        local ok, res = pcall(function() return OM:FindFar(dest.name, TRAVEL_RANGE) end)
        if ok then obj = res end
    end
    if not obj then
        -- REPORT THE DISTANCE THAT WAS ACTUALLY SEARCHED. A `name` destination
        -- does get the full TRAVEL_RANGE, because OM:FindFar above sweeps the
        -- raw object list; a service-only destination never leaves the units
        -- bucket and gets serviceReach. Printing 1000 for the second case is
        -- how "nothing nearby" got read as "nothing in this city".
        local reach = dest.name and TRAVEL_RANGE or serviceReach
        return nil, ("no %s within %d yd"):format(dest.label:lower(), reach)
    end
    return obj, kind
end

-- The live stage as a TARGET rather than a handle: { x, y, z, name, distance,
-- source = "live" }. nil + why when the object manager has nothing readable.
function Travel:_liveTarget(dest)
    local obj, why = self:_find(dest)
    if not obj then return nil, why end
    local kind = why   -- on success the second answer is how it was found
    local d = AA.ObjectManager:Describe(obj) or {}
    if not d.x then
        return nil, ("%s has no readable position"):format(dest.label)
    end
    return { x = d.x, y = d.y, z = d.z, name = d.name,
             distance = tonumber(d.distance), source = "live",
             via = (kind == "known") and "capture" or nil,
             candidate = (kind == "candidate") and true or nil,
             service = dest.service }
end

-- === STAGE 1: THE GENERATED TABLE ========================================
--
-- Nearest entry of `category` ON THE PLAYER'S CURRENT MAP, by 3D distance.
-- Returns { x, y, z, name, id, m, distance, source = "table" } or nil + why.
--
-- Linear scan, deliberately. The biggest category is vendor at ~2000 rows and
-- this runs once per click, not per tick; an index would be a cache to keep
-- correct for no measurable gain.
--
-- === THREE KINDS OF ROW, AND REPAIR RANKS THEM (2026-10-07) ===============
--
-- The table now holds rows from three places: the GENERATED file, the user's
-- CAPTURES (npc_capture.lua, `_user`), and the RestedXP GUIDES the user has
-- installed (guide_services.lua, `_guide`). Owner: "we really need to find a
-- better method of finding vendors and repair NPC's too" -- the generated
-- classic_beta file has no repairers at all, and the guides name hundreds of
-- merchants with world coordinates.
--
-- A guide row has NO z (a guide has no height), so it is measured flat and its
-- height is asked of the ground probe when it is chosen -- never stored.
--
-- For most categories the nearest row wins whatever its source, as before. A
-- repair row from a guide is only a CLAIM ("Vendor and repair" is what the
-- guide's author did): it carries `claimed = true` and every confirmed
-- repairer on the map is preferred to it, however much nearer the claim is.
-- Being wrong about a claim costs a walk to a merchant who cannot repair;
-- guide_services.lua then drops that claim for the session.
Travel.VIA_LABEL = {
    guide   = "the guide",
    capture = "a capture",
    table   = "the service NPC table",
    claim   = "the imported service list (a claim, not confirmed)",
}

-- Where a table row came from: "guide", "capture", "claim" or "table".
function Travel.RowVia(row)
    if type(row) ~= "table" then return "table" end
    if row._guide then return "guide" end
    if row._user then return "capture" end
    if row._claim then return row.cap and "capture" or "claim" end
    return "table"
end

-- 1 = a row to trust, 2 = a guide's unconfirmed repair claim, 3 = a row of the
-- imported service list (aa/systems/service_claims.lua) nobody has confirmed.
function Travel.RowTier(row)
    if type(row) ~= "table" then return 1 end
    if row._claim then return row.cap and 1 or 3 end
    return row.claimed and 2 or 1
end

-- === WHAT A TARGET IS WORTH, SAID ON THE TARGET (2026-10-13) ==============
--
-- Every target Resolve hands out says how it is known:
--
--   tier  "seen"       the object manager holds it right now
--         "confirmed"  a capture, or a row generated from the game's own files
--         "guide"      a RestedXP guide names it
--         "claim"      the imported service list names it, and nothing else does
--   conf  "high" / "medium" / "low" for a claim; "low" for a guide's repair claim
--   certain  true only for "confirmed", and for "seen" when it is neither a
--         title guess nor a listed NPC whose role nobody has proved
--   tag   the same in the panel's words: "seen", "confirmed", "listed",
--         "listed, unverified"
--
-- A claim is never handed to a caller as certain, and never worded as one.
function Travel.Tag(t)
    if type(t) ~= "table" then return t end
    local row = type(t.row) == "table" and t.row or nil
    if row and row._claim then
        t.conf = row.conf
        t.zone = t.zone or row.zone
        t.detail = t.detail or row.detail
    elseif row and row.claimed then
        t.conf = "low"
    end
    if t.source == "live" then
        t.tier = "seen"
    elseif row and row._claim then
        t.tier = row.cap and "confirmed" or "claim"
    elseif row and row._guide then
        t.tier = "guide"
    elseif t.source == "table" then
        t.tier = "confirmed"
    end
    -- In sight is certain about WHERE, not about WHAT: a listed NPC nobody has
    -- seen do its job is no more certain for standing in front of us.
    local unproven = row and ((row._claim and not row.cap) or row.claimed)
    t.certain = ((t.tier == "seen" and not t.candidate and not unproven)
        or t.tier == "confirmed") and true or false
    if t.tier == "seen" or t.tier == "confirmed" then
        t.tag = t.tier
    elseif t.tier == "guide" then
        t.tag = (row and row.claimed) and "listed, unverified" or "listed"
    elseif t.tier == "claim" then
        t.tag = (row.c == 1 and not row.posSeen) and "listed, unverified" or "listed"
    end
    return t
end

-- The guide rows are merged lazily: RestedXP parses its guides after login, so
-- at engine load there may be none to read. Cheap when nothing has changed.
function Travel:_refreshGuideRows()
    pcall(function()
        local G = AA.GuideServices
        if G and G.Refresh then G:Refresh() end
    end)
end

-- What a target says about its source, for the log: "via <this>."
function Travel.SourceLabel(target)
    local via = target and target.via
    if target and target.source == "table" then
        return Travel.VIA_LABEL[via] or Travel.VIA_LABEL.table
    end
    if target and target.source == "live" then
        if via == "claim" then return "the object manager (an NPC the imported service list names)" end
        if via == "guide" then return "the object manager (an NPC the guide names)" end
        if via == "capture" then return "the object manager (an NPC we captured)" end
        if target.candidate then
            return "the object manager (a likely one by its title, not confirmed)"
        end
        return "the object manager"
    end
    return "the given position"
end

-- === CONFIRMED FIRST, BUT NOT AT ANY PRICE (owner, 2026-10-07) ===========
--
-- A confirmed repairer is preferred to an unconfirmed one -- a guide's claim, or
-- a candidate picked by its title -- UNLESS the unconfirmed one is more than
-- CONFIRMED_SLACK_YD closer. The first cut was strict, and strict walks 1500 yd
-- to a known smith past a claimed one 100 yd away. Being wrong about the nearer
-- one costs a short walk; it is then dropped for the session and the confirmed
-- one is next.
Travel.CONFIRMED_SLACK_YD = 300

-- dConfirmed / dUnconfirmed: distances, nil when there is none of that kind.
function Travel.PreferUnconfirmed(dConfirmed, dUnconfirmed)
    if not dUnconfirmed then return false end
    if not dConfirmed then return true end
    return (dConfirmed - dUnconfirmed) > Travel.CONFIRMED_SLACK_YD
end

-- === A TABLE ROW MUST BE REACHABLE AND WORTH THE WALK (2026-10-09) =======
--
-- Live log, 2026-10-07 19:17 and again 2026-10-08 16:17, a level 18 warrior
-- questing in Darkshore:
--
--   [Travel] Repair (Brannol Eaglemoon) at 3252 yd, via the guide. The guide
--            says this one repairs; not confirmed yet.
--   [Steering] blocked: wall at (6697, -47, 31) CONFIRMED (stalled here 200 times ...
--   [Travel] Repair: failed (blocked: wall ...)
--
-- Brannol Eaglemoon is in Teldrassil -- the same map id as Darkshore (Kalimdor,
-- 1) and a separate island. The row was the nearest on the map by straight
-- line, and nothing else was asked: not how far is too far, not whether there
-- is a way there. The character walked to the coast and ground against it.
--
-- Two tests now stand between a table row and a walk. Neither applies to an
-- NPC the object manager can SEE: that one is a few hundred yards off at most
-- and is not a table pick.
--
--   1. WORTH IT. An errand the bot starts by itself (the quest engine's vendor
--      run, repair, the Resurrection Sickness chore) does not use a row more
--      than AUTO_MAX_YD away in a straight line. A trip from the Travel panel
--      is not capped: the user asked for it.
--   2. REACHABLE. AANav is asked for the route BEFORE the walk
--      (Nav:RouteFacts). No route, a PARTIAL route, or a walk more than
--      DETOUR_RATIO times the straight line (an island, a mountain range)
--      strikes the row and the next candidate is tried -- MAX_CANDIDATES at
--      most, then the errand says "no reachable ..." and walks nowhere.
--      NO ANSWER (a timeout, a server loading its tiles) is not "unreachable":
--      nothing is struck, nothing is walked on a guess, and the question is
--      put again after AUTO_RETRY_SECS -- the quest engine's own vendor
--      cooldown is the same 300 s.
--
-- A STRIKE IS NOT GuideServices:Skip, on purpose. Skip says the ROW IS WRONG
-- (nobody there, not a merchant) and removes it from the table. A strike says
-- the row cannot be WALKED TO FROM HERE; the row is right and stays, and from
-- less than half the distance it was struck at it is a candidate again --
-- Brannol Eaglemoon is a perfectly good repairer for a character in Teldrassil.
Travel.AUTO_MAX_YD     = 1200
Travel.DETOUR_RATIO    = 3
-- The ratio is only read for a walk longer than this. A merchant 100 yd away
-- behind a building is 3x its straight line and is not an island.
Travel.DETOUR_MIN_YD   = 400
Travel.MAX_CANDIDATES  = 3
Travel.AUTO_RETRY_SECS = 300

Travel._struck   = {}   -- [row key] = { why = string, d = yd it was struck from }
Travel._skipSaid = {}   -- [row key .. kind] = true : named in the log already
Travel._noneSaid = {}   -- [destination key] = true : "no reachable" was Warned
Travel._askHold  = {}   -- [destination key] = GetTime() the route may be asked again
Travel._noneAt   = {}   -- [destination key] = GetTime() an errand last ended with nobody to walk to

-- Did an errand for `key` end with nobody reachable at or after `since`?
function Travel:NoneReachableSince(key, since)
    local at = self._noneAt[key]
    return (at and since and at >= since) and true or false
end

-- What a row is called in the strike list. The name and the spot, not the
-- table object: GuideServices:Merge rebuilds its rows on every merge.
function Travel.RowKey(row)
    if type(row) ~= "table" or not (tonumber(row.x) and tonumber(row.y)) then return nil end
    return ("%s@%.0f,%.0f"):format(tostring(row.n or row.name or row.id), row.x, row.y)
end

-- Out for this session, as seen from `d` yd away.
function Travel:Strike(row, d, why)
    local key = Travel.RowKey(row)
    if not key then return false end
    self._struck[key] = { why = tostring(why), d = tonumber(d) }
    return true
end

-- === A STRIKE TAKES ITS NEIGHBOURS WITH IT (2026-10-20) ====================
--
-- Live, 06-12 Mulgore, bags full at the foot of Thunder Bluff: the six nearest
-- merchants were Kuruk, Pakwa, Shadi Mistrunner, Thrumn, Jyn Stonehoof and
-- Kurm Stonehoof -- all up on the mesas, which only the lifts reach. Each was
-- asked about in turn ("the route stops short of it (out_of_nodes)"), three per
-- errand, and the errand ended "no reachable vendor" while Bloodhoof Village's
-- merchants, 450 yd off on the plain and walkable, were never reached in the
-- list. Ten strikes and four errands later it got there.
--
-- A route that cannot reach one merchant cannot reach the one standing 30 yd
-- from it on the same ledge. So an unroutable answer (no route, or a PARTIAL
-- one -- not a long detour) strikes every row of the category within
-- NEIGHBOUR_YD and NEIGHBOUR_DZ of the struck one, without spending a try.
-- The rule that lifts a strike (half the distance) lifts these too.
Travel.NEIGHBOUR_YD = 80
Travel.NEIGHBOUR_DZ = 25

function Travel.Near(a, b)
    if not (tonumber(a.x) and tonumber(a.y) and tonumber(b.x) and tonumber(b.y)) then return false end
    local dx, dy = a.x - b.x, a.y - b.y
    if (dx * dx + dy * dy) > Travel.NEIGHBOUR_YD * Travel.NEIGHBOUR_YD then return false end
    -- A row with no height (a guide row) is judged on the flat.
    if tonumber(a.z) and tonumber(b.z) and math.abs(a.z - b.z) > Travel.NEIGHBOUR_DZ then
        return false
    end
    return true
end

-- Strike the rows of `category` beside `row` (see above). `px, py, pz` is where
-- the character stands, for the distance each is struck from. Returns how many.
function Travel:StrikeNeighbours(category, row, px, py, pz, mapId, why)
    if type(row) ~= "table" or not (category and px) then return 0 end
    local n = 0
    local function take(e)
        local key = Travel.RowKey(e)
        if not key or self._struck[key] or e == row then return end
        if Travel.RowKey(row) == key then return end
        if not Travel.Near(row, e) then return end
        local d = dist3(px, py, pz or 0, e.x, e.y, tonumber(e.z) or pz or 0)
        self._struck[key] = { why = tostring(why) .. " (beside a struck one)", d = d }
        n = n + 1
    end
    local data = AA.ServiceNPCData
    local list = data and type(data.categories) == "table" and data.categories[category]
    if type(list) == "table" then
        for i = 1, #list do
            local e = list[i]
            if e.m == mapId then take(e) end
        end
    end
    local claims = claimsOn()
    if claims and claims.Candidates then
        pcall(function()
            local cc = claims:Candidates(category, { x = row.x, y = row.y, z = row.z,
                map = mapId, reach = Travel.NEIGHBOUR_YD, captured = true })
            for i = 1, #cc do take(cc[i].rec) end
        end)
    end
    return n
end

-- "struck", "far", or nil when the row may be used. `d` is how far it is now.
function Travel:_rowOut(row, d)
    local key = Travel.RowKey(row)
    local s = key and self._struck[key]
    if s then
        if s.d and d < 0.5 * s.d then
            self._struck[key] = nil
            self._skipSaid[key .. "|route"] = nil
        else
            return "struck"
        end
    end
    local cap = self._capYd
    if cap and d > cap then return "far" end
    return nil
end

-- Once per candidate per session, and once per KIND of reason: a row passed
-- over for being far and later found unroutable is worth both lines.
function Travel:_saySkip(row, d, why, kind)
    local key = Travel.RowKey(row)
    if not key then return end
    key = key .. "|" .. tostring(kind or "route")
    if self._skipSaid[key] then return end
    self._skipSaid[key] = true
    AA.Log:Debug("Travel", "%s %.0f yd: %s, skipping.",
        tostring(row.n or row.name), tonumber(d) or -1, tostring(why))
end

-- Why this route answer rules the candidate out, or nil when it does not.
-- `facts` is Nav:RouteFacts' answer and is never nil here: no answer is not a
-- verdict, and the caller deals with it before asking.
Travel.PARTIAL_NEAR_YD = 6
Travel.PARTIAL_NEAR_DZ = 4.5
-- A GUESSED target height (a claim row has none, so the route is planned at OUR
-- z) makes the server end the route on the wrong floor: measured live 2026-11-07,
-- Goldshire -> Stormwind AH, guess 56.7: partial out_of_nodes, flat gap 7.7,
-- gapZ 39.4; at the true z 95 it is a complete 955 yd route. So for a guess the
-- flat gap alone decides, with room for that: the walk starts, and
-- _watchRetarget re-plans the last leg from the object manager's NPC / the
-- ground probe inside RETARGET_RANGE (200 yd).
Travel.PARTIAL_NEAR_GUESS_YD = 15

-- A walk that ended "path exhausted, N yd short" with N within PARTIAL_NEAR_YD:
-- N, else nil. For Travel's own use only -- Steering still calls it a failure.
function Travel.NearGapEnding(why)
    local n = tostring(why):match("^path exhausted, (%d+) yd short")
    n = tonumber(n)
    if n and n <= Travel.PARTIAL_NEAR_YD then return n end
    return nil
end

function Travel.RouteVerdict(facts, straight, zGuess)
    if type(facts) ~= "table" then return nil end
    if not facts.ok then
        return ("no route there on foot (%s)"):format(tostring(facts.code or "no path"))
    end
    if facts.partial then
        -- A partial route that ends within PARTIAL_NEAR_YD of the target is a walk
        -- (a mesh gap in front of the NPC): the Interact step finishes the hop. An
        -- unreadable gap is unknown, and unknown keeps the old refusal.
        -- The flat gap is compared as the raw number (never its %.0f text), and the
        -- height apart: another floor is not "a few yards". A guessed target z is
        -- not trusted, so the height check is dropped and the flat limit tightens.
        -- Interact walks to UNIT_RANGE 3.5 yd and tries from RANGE 10: finishing up
        -- to 6 yd short may end in "never opened" and a Strike. Bounded, accepted.
        local gap, gapZ = tonumber(facts.gap), tonumber(facts.gapZ)
        local near
        if zGuess then
            near = gap and gap >= 0 and gap <= Travel.PARTIAL_NEAR_GUESS_YD
        else
            near = gap and gapZ and gap >= 0 and gap <= Travel.PARTIAL_NEAR_YD
                and gapZ <= Travel.PARTIAL_NEAR_DZ
        end
        if not near then
            return "the route stops short of it"
                .. (facts.reason and (" (" .. tostring(facts.reason) .. ")") or "")
        end
    end
    local total = tonumber(facts.total)
    straight = tonumber(straight)
    if total and straight and total > Travel.DETOUR_MIN_YD
        and total > Travel.DETOUR_RATIO * straight then
        return ("the walk is %.0f yd, more than %dx the straight line")
            :format(total, Travel.DETOUR_RATIO)
    end
    return nil
end

-- === THE IMPORTED SERVICE LIST IS THE LAST TIER (2026-10-13) =============
--
-- aa/systems/service_claims.lua answers with CLAIMS: rows of a third-party
-- list, already filtered to the character's faction, with what AA.Unreachable
-- holds and what has been demoted left out, and ordered so a lower confidence
-- has to be nearer to win. The strike list and the automatic-errand cap apply
-- to them exactly as to any other row (the veto below is _rowOut).
--
-- Returns the claim to use and its distance. With a `detail` (a class, a
-- profession) a claim whose NPC has a CAPTURE comes back too, as a row to
-- trust: the capture files do not say which class a trainer teaches, the list
-- does, so the list is the only way to ask for "a mage trainer" at all.
function Travel:_claimPick(SC, category, px, py, pz, mapId, detail)
    local far, farD
    local okC, cands, passed = pcall(function()
        local ctx = {
            x = px, y = py, z = pz, map = mapId, detail = detail,
            captured = (detail and true) or (category == "ammo_vendor"),
            -- A "go to the vendor" trip sells junk: a quartermaster or
            -- token redeemer is not a buyer (SC:CanBuyJunk).
            sellTo = (category == "vendor"),
            skip = function(rec, d)
                local out = self:_rowOut(rec, d)
                if out == "far" and (not farD or d < farD) then far, farD = rec, d end
                return out
            end,
        }
        -- The Ammo Vendor (2026-11-10): the imported seller list, narrowed to
        -- the character's ammo family (Buying:AmmoSellers).
        if category == "ammo_vendor" then
            local B = AA.Buying
            if not (B and B.AmmoSellers and B.AmmoFamily) then return {}, 0 end
            local fam = B:AmmoFamily()
            if fam == false then return {}, 0 end
            return B:AmmoSellers(fam, ctx)
        end
        return SC:Candidates(category, ctx)
    end)
    if not okC or type(cands) ~= "table" then return nil end
    if category == "class_trainer" then
        -- Only a trainer of exactly the asked class (Travel.TeachesClass).
        local kept = {}
        for i = 1, #cands do
            if Travel.TeachesClass(cands[i].rec, detail) then kept[#kept + 1] = cands[i] end
        end
        cands = kept
    end
    self._passedOver = (self._passedOver or 0) + (tonumber(passed) or 0)
    if far and #cands == 0 then
        self:_saySkip(far, farD,
            ("further than the %d yd an automatic errand walks"):format(self._capYd or 0), "far")
    end
    -- The list is best-first. The first captured one and the first that is
    -- not, when both exist, are weighed as confirmed against unconfirmed.
    local trusted, claim
    for i = 1, #cands do
        local c = cands[i]
        if c.rec.cap then trusted = trusted or c else claim = claim or c end
        if trusted and claim then break end
    end
    local pick = claim
    if trusted and not Travel.PreferUnconfirmed(trusted.d, claim and claim.d or nil) then pick = trusted end
    if not pick then return nil end
    return pick.rec, pick.d
end

-- === THE GUIDE'S TRAINERS, BY WHAT THEY TEACH (W4-E hand-off d) ==========
--
-- AA.GuideServices (RXP-39) writes the trainers the user's RestedXP guides
-- walk to into categories.trainer, each with the class or profession it
-- teaches as `detail` (nil when that could not be read -- never a guess). A
-- lookup narrowed to a class or profession used to drop the table and ask
-- only the imported list; the guide rows of that detail answer it too.
-- Only GuideServices writes `_guide` rows (classic_beta), so elsewhere this is
-- always empty and nothing changes.
function Travel:_guideDetailRows(category, detail)
    local out = {}
    if type(detail) ~= "string" then return out end
    if category ~= "class_trainer" and category ~= "profession_trainer" then return out end
    local data = AA.ServiceNPCData
    local list = data and type(data.categories) == "table" and data.categories.trainer
    if type(list) ~= "table" then return out end
    local want = detail:lower()
    for i = 1, #list do
        local e = list[i]
        if type(e) == "table" and e._guide and type(e.detail) == "string"
            and e.detail:lower() == want then
            out[#out + 1] = e
        end
    end
    return out
end

-- `onlyTier` (1, 2 or 3) restricts the answer to that tier; nil applies the
-- rules above between them. `detail` narrows the lookup to one class or
-- profession, which only the imported list can answer.
function Travel:_tableTarget(category, onlyTier, detail)
    if not category then return nil, "no table category for this destination" end
    self:_refreshGuideRows()
    local claims = claimsOn()
    local data = AA.ServiceNPCData
    if not (data and type(data.categories) == "table") then
        -- Not a crash and not silent: the panel prints this, because it is the
        -- difference between "nothing nearby" and "the data file never loaded".
        return nil, "service NPC table not loaded (aa/data/service_npcs.lua)"
    end
    local list = data.categories[category]
    if type(list) ~= "table" or detail then
        -- A lookup narrowed to a class or profession: the guide's own trainer
        -- rows that teach it (RXP-39), then the imported list.
        local guideRows = self:_guideDetailRows(category, detail)
        if not claims and #guideRows == 0 then
            return nil, ("service NPC table has no category '%s'"):format(tostring(category))
        end
        -- A category only the imported list has rows for, or a lookup only it
        -- can narrow: only the guide's matching trainers are in the table.
        list = guideRows
    end

    local px, py, pz
    if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
        pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    end
    if not px then return nil, "player position unreadable" end

    local mapId = self:PlayerMapID()
    if not mapId then return nil, "map id unreadable" end

    -- The nearest row of EACH tier: [1] rows to trust, [2] a guide's unconfirmed
    -- repair claims. Which of the two is used is decided below.
    local rowOf, distOf = {}, {}
    -- The nearest row of each tier that was passed over for being too far for
    -- an automatic errand (Travel.AUTO_MAX_YD). Named in the log below.
    local farRow, farD = {}, {}
    for i = 1, #list do
        local e = list[i]
        -- The map test comes FIRST and is not negotiable -- see the header.
        -- A row with no z is accepted only from the guide, which never has one;
        -- any other row missing its height is malformed and stays ignored.
        -- A row whose NPC the imported list places in the OTHER faction is not
        -- for this character: a taxi node whose flight master it names (`fm`),
        -- or a capture another character on this install made.
        if e.m == mapId and e.x and e.y and (e.z or e._guide)
            and not (claims and claims:RowFits(category, e) == false) then
            -- Flat when the row has no height: `or pz` makes dz zero.
            local d = dist3(px, py, pz, e.x, e.y, e.z or pz)
            local tier = Travel.RowTier(e)
            local out = self:_rowOut(e, d)
            if out then
                -- Struck this session, or beyond the cap: not a candidate.
                self._passedOver = (self._passedOver or 0) + 1
                if out == "far" and (not farD[tier] or d < farD[tier]) then
                    farRow[tier], farD[tier] = e, d
                end
            elseif not distOf[tier] or d < distOf[tier] then
                rowOf[tier], distOf[tier] = e, d
            end
        end
    end
    -- Say who would have been picked, were it not so far. Only the nearest of
    -- a tier that has nobody nearer: a table can hold thousands of far rows.
    for tier = 1, 2 do
        if farRow[tier] and not rowOf[tier] and (not onlyTier or onlyTier == tier) then
            self:_saySkip(farRow[tier], farD[tier],
                ("further than the %d yd an automatic errand walks"):format(self._capYd or 0),
                "far")
        end
    end
    local pick = onlyTier
    if not pick then
        pick = Travel.PreferUnconfirmed(distOf[1], distOf[2]) and 2 or 1
    end
    local best, bestD = rowOf[pick], distOf[pick]
    -- The imported list, last: used when it is the only answer, or more than
    -- CONFIRMED_SLACK_YD nearer than whatever the table has.
    if claims and (onlyTier == nil or onlyTier == 3) then
        local rec, d = self:_claimPick(claims, category, px, py, pz, mapId, detail)
        if rec and (rec.cap or onlyTier == 3 or Travel.PreferUnconfirmed(bestD, d)) then
            best, bestD = rec, d
        end
    end
    if not best then
        return nil, ("no %s in the service table on map %d"):format(tostring(category), mapId)
    end
    -- Last gate for a class trainer: whatever won must teach exactly this class.
    if category == "class_trainer" and not Travel.TeachesClass(best, detail) then
        return nil, ("no %s trainer in the service table on map %d"):format(tostring(detail), mapId)
    end

    -- HEIGHT FOR A ROW THAT HAS NONE. Asked of the ground probe, nearest our
    -- own height (map_travel.lua GroundZNear -- the lowest layer under a city
    -- is buried terrain). The probe only answers where terrain is streamed in,
    -- so far out it can come back empty; then our own z is the routing hint,
    -- exactly as QuestEngine:_routeWalkTo does for a guide goto, the target
    -- says so (`zGuess`), and _watchRetarget asks again once we are close.
    -- A claim whose NPC has a capture is walked to where the CAPTURE stood.
    local at = (best._claim and best.cap) or best
    local z, zGuess = at.z, nil
    if not z then
        if AA.MapTravel and AA.MapTravel.GroundZNear then
            pcall(function() z = tonumber(AA.MapTravel.GroundZNear(at.x, at.y, pz)) end)
        end
        if not z then z, zGuess = pz, true end
    end
    return { x = at.x, y = at.y, z = z, name = best.n, id = best.id,
             m = best.m, distance = bestD, source = "table",
             via = Travel.RowVia(best), row = best, claimed = best.claimed,
             zGuess = zGuess,
             -- The flight master the imported list names at a taxi node.
             npcName = best.fm and best.fm.n or nil }
end

-- === A KNOWN NPC THAT IS IN SIGHT ========================================
--
-- The live stage above finds a service NPC by its TITLE where no flag answers
-- (classic unmeasured; retail reads NPCFlags, 2026-10-31). That misses every merchant whose title is not in the
-- keyword list -- and for repair the keywords themselves are a guess: the
-- generated file's header records that 'Weaponsmith' and 'Armorer' are vendors
-- as often as repairers.
--
-- The table knows NAMES: a capture is an NPC somebody stood in front of, a
-- guide row is one the guide sends players to. So look for those, by name,
-- among the units the object manager holds now. Only rows inside the scan
-- distance are asked about, best first, and only a handful -- each ask is a
-- walk of the units bucket.
Travel.KNOWN_LOOKUPS = 6

function Travel:_liveKnown(dest, onlyTier)
    local OM = AA.ObjectManager
    if not (OM and OM.NearestByName and OM.Describe and OM.GetPlayerPosition) then return nil end
    -- Read straight from the map, not through TableCategory: that one WARNS
    -- on an unmapped service, and Resolve is about to ask it anyway.
    local category = dest.category or TABLE_CATEGORY[dest.service or false]
    if not category then return nil end
    self:_refreshGuideRows()
    local claims = claimsOn()
    -- A lookup narrowed to a class or profession is the imported list's alone.
    local detail = self:_detailFor(dest)
    if detail == false then return nil end
    local data = AA.ServiceNPCData
    local list = data and type(data.categories) == "table" and data.categories[category]
    if type(list) ~= "table" or detail then
        local guideRows = self:_guideDetailRows(category, detail)
        if not claims and #guideRows == 0 then return nil end
        list = guideRows
    end

    local px, py, pz
    pcall(function() px, py, pz = OM:GetPlayerPosition() end)
    local mapId = self:PlayerMapID()
    if not (px and mapId) then return nil end

    local reach = self:ServiceReach()
    local cands = {}
    for i = 1, #list do
        local e = list[i]
        -- Only rows whose `n` is an NPC's name. A generated flight row with no
        -- id is named after its taxi NODE, which no unit is called -- unless
        -- the imported list names the flight master standing at it (`fm`).
        if e.m == mapId and e.x and e.y and type(e.n) == "string"
            and (e._guide or e._user or e.id or (claims and e.fm))
            and not (claims and claims:RowFits(category, e) == false) then
            local d = dist3(px, py, pz, e.x, e.y, pz)
            local tier = Travel.RowTier(e)
            if d <= reach and (not onlyTier or tier == onlyTier) then
                cands[#cands + 1] = { e = e, d = d, tier = tier }
            end
        end
    end
    table.sort(cands, function(a, b)
        if a.tier ~= b.tier then return a.tier < b.tier end
        return a.d < b.d
    end)
    -- The imported list's NPCs inside the scan distance, best first, after
    -- everything above and with an allowance of their own. Not a mailbox: that
    -- is a gameobject, and the name search in _find already looks for one.
    local nKnown = math.min(#cands, Travel.KNOWN_LOOKUPS)
    if claims and category ~= "mailbox" and (not onlyTier or onlyTier == 3 or detail) then
        local okC, cc = pcall(function()
            return claims:Candidates(category, { x = px, y = py, z = pz, map = mapId,
                reach = reach, detail = detail, captured = detail and true or false,
                sellTo = (category == "vendor") })
        end)
        for i = 1, math.min(okC and type(cc) == "table" and #cc or 0, Travel.KNOWN_LOOKUPS) do
            local tier = Travel.RowTier(cc[i].rec)
            if (not onlyTier or tier == onlyTier)
                and (category ~= "class_trainer" or Travel.TeachesClass(cc[i].rec, detail)) then
                nKnown = nKnown + 1
                cands[nKnown] = { e = cc[i].rec, d = cc[i].d, tier = tier }
            end
        end
    end

    for i = 1, nKnown do
        local e = cands[i].e
        local want = (e.fm and e.fm.n) or e.n
        local okF, obj
        -- A claim carries the creature id, which is exact where a name is a
        -- substring match ("Thor" is also the start of "Thorgrum").
        local id = e._claim and e.id or (e.fm and e.fm.id) or nil
        if id and OM.NearestById then
            okF, obj = pcall(function() return OM:NearestById("units", id) end)
        end
        if not (okF and obj) then
            okF, obj = pcall(function() return OM:NearestByName("units", want) end)
        end
        if okF and obj then
            local d = OM:Describe(obj) or {}
            if d.x then
                return { x = d.x, y = d.y, z = d.z, name = d.name or want,
                         distance = tonumber(d.distance), source = "live",
                         via = Travel.RowVia(e), row = e, claimed = e.claimed }
            end
        end
    end
    return nil
end

-- The live half of Resolve: what the object manager can see NOW.
--
-- For REPAIR a known repairer in sight is asked for before the title match,
-- because there the title is the weaker evidence (see above). Everywhere else
-- the title match comes first, as it always did -- it is the NEAREST merchant,
-- and for selling junk any merchant will do.
function Travel:_resolveLive(dest)
    -- The Ammo Vendor has no live stage: nothing in sight is known to sell ammo
    -- but the imported seller list (table stage, _claimPick).
    if dest.ammoVendor then return nil, "the ammo vendor is a table lookup" end
    local knownFirst = (dest.service == "repair")
    if knownFirst then
        local known = self:_liveKnown(dest)
        if known then return known end
    end
    local live, liveWhy = self:_liveTarget(dest)
    if live then return live end
    if not knownFirst then
        local known = self:_liveKnown(dest)
        if known then return known end
    end
    return nil, liveWhy
end

-- Which service-table category a destination searches. The explicit `category`
-- field wins (that is the table-only case, e.g. mailbox); otherwise the OM
-- service key is TRANSLATED -- never assumed to be the same string.
function Travel:CategoryFor(dest)
    if dest.category then return dest.category end
    return self:TableCategory(dest.service)
end

-- The two stages, in order of authority: live first, table second.
-- Returns target, why.
--
-- REPAIR IS DIFFERENT, because for repair "in sight" is not the same as
-- "right": everything the object manager and the table can offer is sorted
-- into CONFIRMED (a capture, in sight or in the table) and UNCONFIRMED (a
-- guide's claim, or a title candidate in sight), the nearest of each is taken,
-- and Travel.PreferUnconfirmed chooses between them.
function Travel:_resolveRepair(dest)
    local category = self:CategoryFor(dest)
    local title, titleWhy = self:_liveTarget(dest)
    local titleTier = 1
    if title and (title.candidate
        or (title.via ~= "capture" and not (AA.ObjectManager and AA.ObjectManager.HasNpcFlags and AA.ObjectManager:HasNpcFlags()))) then
        titleTier = 2
    end
    local options = {
        { self:_liveKnown(dest, 1), 1 },
        -- A title match is only CONFIRMED where it came from an npcFlag. On a
        -- client with no flag reader it is a guess whether or not the object
        -- manager labelled it a candidate (it does only under a policy).
        { title, titleTier },
        { (self:_tableTarget(category, 1)), 1 },
        { self:_liveKnown(dest, 2), 2 },
        { (self:_tableTarget(category, 2)), 2 },
    }
    -- The imported service list, in sight and out of it: tier 3. Nothing is
    -- added where it is not loaded (every flavour but classic_beta).
    if claimsOn() then
        options[#options + 1] = { self:_liveKnown(dest, 3), 3 }
        options[#options + 1] = { (self:_tableTarget(category, 3)), 3 }
    end
    -- Live options are listed before the table's and the comparison is strict,
    -- so at equal distance the one we can see wins.
    local best = {}
    for i = 1, #options do
        local t, tier = options[i][1], options[i][2]
        if t then
            local d = tonumber(t.distance) or math.huge
            if not best[tier] or d < best[tier].d then best[tier] = { t = t, d = d } end
        end
    end
    local dC = best[1] and best[1].d or nil
    local dU = best[2] and best[2].d or nil
    local pick = Travel.PreferUnconfirmed(dC, dU) and best[2] or best[1]
    -- A claim from the imported list is the answer only when there is nothing
    -- better, or it is more than CONFIRMED_SLACK_YD nearer than what there is.
    if best[3] and Travel.PreferUnconfirmed(pick and pick.d or nil, best[3].d) then pick = best[3] end
    if pick then return pick.t end
    local _, tableWhy = self:_tableTarget(category)
    return nil, ("%s; %s"):format(tostring(titleWhy), tostring(tableWhy))
end

-- Returns target, why. The target says how it is known (Travel.Tag): its
-- `tier`, a claim's `conf`, and `certain` -- false for anything nobody has
-- confirmed.
function Travel:Resolve(dest)
    local target, why = self:_resolve(dest)
    if target then Travel.Tag(target) end
    return target, why
end

-- What Go would find for `key`, WITHOUT setting off: the same target Resolve
-- answers, tagged, or nil + why. For the panel's line under the picker.
--
-- Cheap on purpose, because the panel asks on a timer: no title scan (a
-- mouseover swap per unit) and no raw object sweep -- so an NPC that only its
-- <Title> would find is not in a preview, and Go may do better than this says.
-- Never capped: a preview is what the USER would get.
function Travel:Preview(key)
    local dest
    for _, d in ipairs(self:Destinations()) do if d.key == key then dest = d break end end
    if not dest then return nil, "unknown destination" end
    local capWas, passWas = self._capYd, self._passedOver
    self._capYd, self._cheap = nil, true
    local okR, target, why = pcall(self.Resolve, self, dest)
    self._capYd, self._passedOver, self._cheap = capWas, passWas, nil
    if not okR then return nil, tostring(target) end
    return target, why
end

function Travel:_resolve(dest)
    if dest.service == "repair" then return self:_resolveRepair(dest) end
    -- "The nearest trainer of my class" with the class unreadable has no answer.
    local detail, detailWhy = self:_detailFor(dest)
    if detail == false then return nil, detailWhy end
    -- No ammo weapon: no ammo vendor to want (a nil family is a question and
    -- lists every ammo seller, in _claimPick).
    if dest.ammoVendor then
        local B = AA.Buying
        if B and B.AmmoFamily and B:AmmoFamily() == false then
            return nil, "no bow, crossbow or gun equipped, so no ammo to buy"
        end
    end
    local live, liveWhy = self:_resolveLive(dest)
    if live then return live end

    local coarse, tableWhy = self:_tableTarget(self:CategoryFor(dest), nil, detail)
    if coarse then return coarse end

    -- A class trainer with nobody to walk to says so in the class's own words,
    -- never the generic pair below and never another class's trainer.
    if dest.detail == "class" and type(detail) == "string" then
        return nil, Travel.NoClassTrainerWhy(detail, self:PlayerMapID(), self:_classTrainerMaps(detail))
    end

    -- Report BOTH failures. "No vendor nearby" when the real problem is that
    -- the data file did not load is the kind of half-truth that costs an hour.
    return nil, ("%s; %s"):format(tostring(liveWhy), tostring(tableWhy))
end

-- === CITIES ==============================================================
--
-- WHERE THESE COORDINATES COME FROM, AND WHY NONE OF THEM ARE TYPED IN HERE.
--
-- Not one x/y/z below. Each city is an ANCHOR: a category plus the npc id of a
-- specific NPC in aa/data/service_npcs.lua, and the position is looked up out
-- of that file at runtime. Hand-typed capital coordinates are a claim nobody
-- can check; an anchor id either resolves against the shipped table or it does
-- not, and when it does not the entry says so on screen instead of routing
-- somewhere invented.
--
-- HOW THE LIST WAS DERIVED (2026-08-02, TDB 1200.26021): the `banker` category
-- is small (87 rows) and bankers only exist in real hubs, so clustering it at a
-- 200 yd radius per map yields the cities directly. Every cluster with an
-- auctioneer and a mailbox pack around it is a capital or a major hub; the
-- banker nearest each cluster centre is the anchor. Booty Bay, Gadgetzan and
-- Everlook fall out of the same pass and are kept because they are genuinely
-- where people go.
--
-- WHAT IS DELIBERATELY MISSING, AND WHY -- this is not an oversight:
--   * Valdrakken (map 2444), the Pandaria shrines (870), Dazar'alor (1642) and
--     Warspear (1116): this TDB dump has NO banker or auctioneer cluster on
--     those maps at all -- 870 contains nothing but spirit healers, 1642 a
--     single auctioneer. There is no anchor to hang a label on, and guessing a
--     label onto an unidentified coordinate is exactly the lie this file is
--     written to avoid.
--   * Dalaran over the Broken Isles (1220): the only candidate is a lone
--     innkeeper/barber/transmog trio at z=655. Almost certainly Dalaran, and
--     "almost certainly" is not good enough to print a city name.
--   * Anything in Khaz Algar: the dump has no rows for it.
-- When the extractor is re-run against a newer TDB, re-run the clustering and
-- add whatever now has an anchor.
--
-- `faction` is metadata for the UI, which colours the list by it. It is NOT in
-- the table (TDB does not carry it here) and is the one curated field.
--
-- === `onlyOn`: A HAND-PLACED COORDINATE IS NOT FLAVOUR-FREE ==============
--
-- REVIEW FINDING, 2026-09-26. Every row but one resolves its position by looking
-- its anchor NPC up in AA.ServiceNPCData, so on a flavour whose data file has no
-- banker rows those rows come back unavailable and the panel greys them out --
-- correct, and self-correcting when the data lands. A row carrying explicit
-- x/y/z/m skips that lookup entirely and so skipped the only thing that was
-- checking anything: Silvermoon was `available = true` on all five flavours from
-- coordinates captured on retail Midnight.
--
-- The measured consequence on classic_beta: aa/data/classic_beta/
-- service_npcs.lua has no banker category at all, so all 14 anchored rows read
-- "(no data)" and are disabled -- Stormwind, Ironforge and Orgrimmar among them,
-- cities that certainly exist on 1.60 -- and the ONE row the user can actually
-- click is the one whose coordinates have never been seen on this client. `m = 0`
-- matches a player in Eastern Kingdoms, so the panel hands it to the same-map
-- router rather than refusing it, and the character walks north-east until the
-- stuck watchdog ends the journey.
--
-- `onlyOn` is a set of AA.Flavour:Get() names the row is offered on. It is a
-- WHITELIST because the fact it encodes is positive -- "this coordinate was
-- captured here" -- and a blacklist would silently start offering the row on the
-- next flavour that is added.
--
-- AN UNKNOWN FLAVOUR STILL GETS THE ROW. Flavour:Get() answers nil for a client
-- it does not recognise (aa/core/flavour.lua), and removing a destination on a
-- guess is the failure direction this project keeps out of gates: the cost of
-- being wrong here is one refused or abandoned walk, which the watchdog already
-- ends, while the cost of a false negative is a city the user cannot travel to
-- with no way to override it.
-- === `worldMap`: WHICH CONTINENT THE ROW IS ON, AND WHY IT IS HERE =======
--
-- OWNER, 2026-09-28: "cities we can keep as well, but we only need cities in
-- eastern kingdom and kalimdor now" -- said of classic_beta (Forever 1.60),
-- where six of these fifteen rows name a place the client does not contain.
-- They can never resolve there, so they sit in the dropdown as permanent
-- "(no data)" clutter.
--
-- NOT TYPED FROM MEMORY. Each number below is the `m` of that city's OWN anchor
-- row in the shipped retail table, aa/data/service_npcs.lua -- read out of the
-- file, one grep per id:
--
--   43822  Thomas Westmill      m=0       124720 Wixler Brass        m=1643
--   2461   Bailey Stonemantle   m=0       44853  Branzlit            m=1
--   4209   Garryeth             m=1       2996   Torn                m=1
--   18350  Jaela                m=530     4550   Ophelia Montague    m=0
--   88468  Bartham Flintbrow    m=1116    19318  Gromden             m=530
--   8123   Rickle Goldgrubber   m=0       28677  Teller Hanners      m=571
--   7799   Gimblethorn          m=1       156479 Keeper of Worth     m=2222
--   13917  Izzy Coppergrab      m=1
--
-- Silvermoon has no anchor id, so its worldMap is the m it already carries.
--
-- HOW IT IS USED -- and it is NOT a hardcoded "1.x has two continents" rule,
-- because that is a fact about the game rather than about this repo. Cities()
-- asks the FLAVOUR'S OWN service table which world maps it knows (see
-- _knownWorldMaps below) and drops a row whose worldMap is not among them.
-- On classic_beta that set is {0, 1, 30} -- measured, it is what the 73
-- TaxiNodes.db2 rows and the live harvest in aa/data/classic_beta/
-- service_npcs.lua actually carry -- so the six Outland/Northrend/Draenor/
-- Kul Tiran/Shadowlands rows go and the nine Eastern Kingdoms + Kalimdor rows
-- stay. On retail every one of those maps is present in the table, so the
-- filter removes nothing; the other classic flavours have no service_npcs.lua
-- of their own and fall back to the retail one, so they are untouched too.
--
-- THE FILTER CANNOT REMOVE A CITY THAT WOULD HAVE WORKED. A row only resolves
-- by finding its anchor IN THAT SAME TABLE, so a resolvable row's map is in the
-- known set by construction. Everything this can drop was already going to read
-- "(no data)" and be greyed out. That is the whole safety argument, and it is
-- why no flavour name appears in the rule.
local CITIES = {
    -- Alliance
    { key = "stormwind",   label = "Stormwind",          faction = "alliance", cat = "banker", id = 43822, worldMap = 0 },
    { key = "ironforge",   label = "Ironforge",          faction = "alliance", cat = "banker", id = 2461, worldMap = 0 },
    { key = "darnassus",   label = "Darnassus",          faction = "alliance", cat = "banker", id = 4209, worldMap = 1 },
    { key = "exodar",      label = "The Exodar",         faction = "alliance", cat = "banker", id = 18350, worldMap = 530 },
    { key = "stormshield", label = "Stormshield",        faction = "alliance", cat = "banker", id = 88468, worldMap = 1116 },
    { key = "boralus",     label = "Boralus",            faction = "alliance", cat = "banker", id = 124720, worldMap = 1643 },
    -- Horde
    { key = "orgrimmar",   label = "Orgrimmar",          faction = "horde",    cat = "banker", id = 44853, worldMap = 1 },
    { key = "thunderbluff",label = "Thunder Bluff",      faction = "horde",    cat = "banker", id = 2996, worldMap = 1 },
    { key = "undercity",   label = "Undercity",          faction = "horde",    cat = "banker", id = 4550, worldMap = 0 },
    -- Neutral
    -- SILVERMOON IS NEUTRAL IN MIDNIGHT (owner, 2026-08-05: "in Midnight,
    -- Silvermoon is neutral"), so it moves out of the Horde block. It was
    -- faction="horde" with anchor NPC 17631, which is the pre-Midnight banker.
    --
    -- Placed by EXPLICIT COORDINATES rather than that anchor, captured from the
    -- owner standing where they want the bot to arrive. The NPC anchor put you
    -- wherever that banker happens to stand, which is not the same thing as a
    -- good arrival point -- and on a revamped map an old NPC id is exactly the
    -- kind of thing that quietly moves or disappears.
    -- `m` IS AN INSTANCE ID, NOT A UI MAP ID. This shipped as 2393 in 2.88.2 and
    -- was wrong: 2393 is what C_Map.GetBestMapForUnit returns (the UI map), while
    -- Travel:PlayerMapID reads GetMapID/GetInstanceInfo, which is the INSTANCE --
    -- 0 for Eastern Kingdoms. The two are different ID spaces that both look like
    -- plausible small integers, so the mismatch produced "Silvermoon City is on
    -- map 2393, you are on map 0" while standing in Silvermoon.
    --
    -- Every other city gets `m` from the service NPC table, which is already in
    -- instance space (stormwind 0, orgrimmar 1), so a hand-placed entry must use
    -- the same. Capture it with Travel:PlayerMapID(), never GetBestMapForUnit.
    -- The x/y/z are unaffected: those are world coordinates either way.
    --
    -- onlyOn = retail: the coordinates were captured by the owner standing in
    -- Midnight's Silvermoon, and that is the only client they have been seen on.
    -- The city does not exist AT ALL on the two 1.x clients (Eversong Woods and
    -- Silvermoon arrived with TBC 2.0), and on anniversary/classic it exists but
    -- at an arrival point nobody has measured -- "probably about there" is not a
    -- coordinate to walk a character at. Widen this set by CAPTURING the point on
    -- that client, not by assuming.
    { key = "silvermoon",  label = "Silvermoon City",    faction = "neutral",  cat = "banker",
      x = 8456.50, y = -4873.60, z = 50.72, m = 0, anchor = "owner-set arrival point",
      onlyOn = { retail = true }, worldMap = 0 },
    { key = "shattrath",   label = "Shattrath City",     faction = "neutral",  cat = "banker", id = 19318, worldMap = 530 },
    { key = "dalaran",     label = "Dalaran (Northrend)",faction = "neutral",  cat = "banker", id = 28677, worldMap = 571 },
    { key = "oribos",      label = "Oribos",             faction = "neutral",  cat = "banker", id = 156479, worldMap = 2222 },
    { key = "bootybay",    label = "Booty Bay",          faction = "neutral",  cat = "banker", id = 8123, worldMap = 0 },
    { key = "gadgetzan",   label = "Gadgetzan",          faction = "neutral",  cat = "banker", id = 7799, worldMap = 1 },
    { key = "everlook",    label = "Everlook",           faction = "neutral",  cat = "banker", id = 13917, worldMap = 1 },
}

-- Every world map id the CURRENTLY LOADED service table mentions, as a set.
--
-- Not a list of continents and not keyed on a flavour name: it is whatever this
-- client's own data file happens to carry. nil -- never an empty set -- when
-- there is no table to ask, so a missing data file removes nothing. A nil is a
-- question.
local function _knownWorldMaps(data)
    if type(data) ~= "table" or type(data.categories) ~= "table" then return nil end
    local seen, any = {}, false
    for _, list in pairs(data.categories) do
        if type(list) == "table" then
            for i = 1, #list do
                local m = tonumber(list[i].m)
                if m then seen[m] = true any = true end
            end
        end
    end
    if not any then return nil end
    return seen
end

-- Cities with their anchor resolved against the shipped table.
--
-- Each entry gains: x, y, z, m (from the table) and `available` -- false with a
-- `why` when the anchor id is not in the data file, which is what happens if
-- the extractor is re-run and that NPC is gone. The list is cached because the
-- data file is static within a session; nothing here re-reads per frame.
--
-- NOTE: `available` means "we know where this is", NOT "you can go there now".
-- Reachability is a separate question -- compare `m` against Travel:PlayerMapID()
-- -- and the panel is what greys the ones on another map.
function Travel:Cities()
    -- classic_beta: the client-derived towns list (aa/systems/classic_towns.lua).
    -- The retail banker anchors below can never resolve against that client's
    -- service table, which is why Stormwind and Orgrimmar read "(no data)" there.
    local CT = AA.ClassicTowns
    if CT and CT.Enabled and CT:Enabled() then return CT:List() end
    if self._cities then return self._cities end
    local data = AA.ServiceNPCData
    local cats = (type(data) == "table" and type(data.categories) == "table")
        and data.categories or nil
    -- Read ONCE, not per row. nil for an unrecognised client, which every
    -- `onlyOn` test below treats as "do not remove the row" -- see the banner
    -- above CITIES.
    local flav = AA.Flavour and AA.Flavour.Get and AA.Flavour:Get() or nil
    -- Read ONCE as well, and for the same reason: see the `worldMap` banner
    -- above CITIES. nil means "nothing to ask", and then nothing is dropped.
    local known = _knownWorldMaps(data)
    local out = {}
    for i = 1, #CITIES do
        local ct = CITIES[i]
        local e = { key = ct.key, label = ct.label, faction = ct.faction }
        -- EXPLICIT COORDINATES take precedence over an anchor NPC.
        --
        -- Every other city resolves its position by looking an NPC id up in the
        -- shipped service table. An entry carrying x/y/z/m skips that lookup
        -- entirely, which is how a city is placed when the extractor has no
        -- usable anchor for it -- see Silvermoon in CITIES above.
        --
        -- Checked FIRST so a hand-placed coordinate can never be silently
        -- overridden by a stale NPC row.
        --
        -- FLAVOUR FIRST, and it applies to BOTH branches. An `onlyOn` row is not
        -- offered on a flavour outside the set, whichever way its position would
        -- have been resolved -- an anchored row could gain the same problem the
        -- day a service_npcs harvest lands for a city that client does not have.
        local wrongFlavour = (ct.onlyOn and flav and not ct.onlyOn[flav]) and true or false
        local hit
        if wrongFlavour then
            hit = nil
        elseif ct.x and ct.y and ct.z and ct.m then
            hit = { x = ct.x, y = ct.y, z = ct.z, m = ct.m,
                    n = ct.anchor or "fixed coordinates" }
        else
            local list = cats and cats[ct.cat]
            for j = 1, (list and #list or 0) do
                if list[j].id == ct.id then hit = list[j] break end
            end
        end

        if hit then
            e.x, e.y, e.z, e.m = hit.x, hit.y, hit.z, hit.m
            e.anchor = hit.n
            e.available = true
        else
            e.available = false
            -- THREE DIFFERENT REASONS, and the panel prints this string, so they
            -- must not be collapsed into one -- "not on this client" is permanent
            -- and "no data yet" is a harvest away.
            --
            -- The flavour case is checked FIRST for a mechanical reason as well as
            -- a readable one: an onlyOn row need not carry an anchor id at all
            -- (Silvermoon does not), and the single `("... %d ..."):format(ct.id)`
            -- that used to be here has no safe answer for a nil id. MEASURED on
            -- tools/lua51: it does not throw, it prints ZERO -- so the panel would
            -- have told the user "anchor NPC 0 is not in the service table any
            -- more" about a row that never had an anchor. A confident wrong reason
            -- is worse than a vague right one, because it sends whoever reads it
            -- to look for NPC 0.
            if wrongFlavour then
                e.why = ("not on this client (%s)"):format(tostring(flav))
            elseif not cats then
                e.why = "service NPC table not loaded (aa/data/service_npcs.lua)"
            elseif ct.id then
                e.why = ("anchor NPC %d is not in the service table any more")
                    :format(ct.id)
            else
                e.why = "no anchor NPC and no fixed coordinates"
            end
        end

        -- === THE CONTINENT CUT, LAST ====================================
        --
        -- Owner, 2026-09-28: "we only need cities in eastern kingdom and
        -- kalimdor now". Applied only to a row that did NOT resolve, which
        -- costs nothing: a resolved row got its position out of this very
        -- table, so its map is in `known` by construction and this branch is
        -- unreachable for it. See the `worldMap` banner above CITIES.
        --
        -- `known` nil (no table loaded at all) removes nothing.
        if (not e.available) and known and ct.worldMap and not known[ct.worldMap] then
            AA.Log:Debug("Travel",
                "%s is on world map %d, which this client's service table does "
                .. "not know, not offering it.", ct.label, ct.worldMap)
        else
            out[#out + 1] = e
        end
    end
    -- Cache ONLY once the data file has actually been seen. Caching a fully
    -- unavailable list built before aa/data/service_npcs.lua loaded would make
    -- the Cities section permanently empty for the session, and it would look
    -- like the feature was never wired.
    if cats then self._cities = out end
    return out
end

function Travel:CityByKey(key)
    local list = self:Cities()
    for i = 1, #list do if list[i].key == key then return list[i] end end
    return nil
end

-- === SAVED LOCATIONS =====================================================
--
-- Per-character, because AA.Config IS the per-character profile (config.lua
-- binds it to Name-Realm). Stored as a plain array under "travel.saved":
--   { name = "...", x = , y = , z = , m = <map id> }
--
-- The map id is stored WITH the point and not assumed to be the current one:
-- these coordinates are meaningless anywhere else, and GoToPoint refuses to
-- walk to a point recorded on another map.
local SAVED_KEY = "travel.saved"

-- The live array. Mutating it is not persistence -- call Travel:_writeSaved()
-- (or one of the mutators below, which do it for you).
function Travel:SavedLocations()
    local list = AA.Config and AA.Config:Get(SAVED_KEY, nil)
    if type(list) ~= "table" then return {} end
    return list
end

function Travel:_writeSaved(list)
    if not AA.Config then return false end
    AA.Config:Set(SAVED_KEY, list)   -- Config:Set saves and fires CONFIG_CHANGED
    return true
end

-- Where the character is standing, plus the map it is standing on. Returns
-- x, y, z, mapId -- or nil when the position is unreadable, which the capture
-- button reports rather than silently writing zeros.
function Travel:CurrentPosition()
    local x, y, z
    if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
        pcall(function() x, y, z = AA.ObjectManager:GetPlayerPosition() end)
    end
    if not x then return nil end
    return x, y, z, self:PlayerMapID()
end

-- Add (index = nil) or replace (index = n). Returns index, or false + why.
function Travel:SaveLocation(entry, index)
    entry = entry or {}
    local name = tostring(entry.name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local x, y, z = tonumber(entry.x), tonumber(entry.y), tonumber(entry.z)
    if name == "" then return false, "give it a name" end
    if not (x and y and z) then return false, "x, y and z must all be numbers" end
    local m = tonumber(entry.m)
    if not m then return false, "map id must be a number" end

    local list = self:SavedLocations()
    local rec = { name = name, x = x, y = y, z = z, m = m }
    index = tonumber(index)
    if index and list[index] then list[index] = rec else
        index = #list + 1
        list[index] = rec
    end
    self:_writeSaved(list)
    AA.Log:Info("Travel", "saved location '%s' (%.1f, %.1f, %.1f) map %d.", name, x, y, z, m)
    return index
end

function Travel:DeleteSavedLocation(index)
    index = tonumber(index)
    local list = self:SavedLocations()
    if not (index and list[index]) then return false, "no such saved location" end
    local name = list[index].name
    table.remove(list, index)
    self:_writeSaved(list)
    AA.Log:Info("Travel", "deleted saved location '%s'.", tostring(name))
    return true
end

-- Walk to a saved location. Refuses across maps for the usual reason.
function Travel:GoToSaved(index)
    local list = self:SavedLocations()
    local rec = list[tonumber(index) or 0]
    if not rec then return false, "no such saved location" end
    return self:GoToPoint(rec.x, rec.y, rec.z,
        { label = rec.name, name = rec.name, mapId = rec.m, source = "saved" })
end

-- === ROUTING =============================================================

-- === ROUTING IS ASYNCHRONOUS ============================================
--
-- MEASURED: a single call to AA.Engine.path can NEVER succeed from cold. Our shim
-- (systems/nav.lua:322) fires the HTTP request and returns nil on a cache miss
-- -- nil is a real answer meaning "not yet", and the engine copes because its
-- rotation calls path() every tick and picks the answer up on a later one.
-- One-shot callers do not get that for free and must poll.
--
-- A straight-line fallback is deliberately NOT substituted on timeout: this
-- walks the character, and a straight line to a target behind a wall walks into
-- the wall. Failing to move is the correct outcome.
local ROUTE_TRIES    = 40
local ROUTE_INTERVAL = 0.25

-- How far a target may be and still be walked to in a straight line when AANav
-- has no corridor. See the SHORT-HOP DIRECT WALK block in _startRoute -- this
-- number IS the safety argument, so it is small on purpose. 60yd is about the
-- length of a bank hall: far enough to cover "it is right there and AANav has no
-- mesh here", short enough that a wall in the way is a few seconds of Steering's
-- stuck ladder rather than a walk off a cliff.
local DIRECT_WALK_MAX_YD = 60

-- === WE NO LONGER SIMPLIFY THE CORRIDOR =================================
--
-- This used to run the engine's client-side simplify over every route:
--
--     LN.simplifyPath(pts, 0.75, false, "x", "y")
--
-- with the note that the tolerance was "deliberately small: corridor corners
-- exist to route around geometry, and a large tolerance cuts exactly the ones
-- that matter". That reasoning is wrong, and measurably so. Douglas-Peucker
-- preserves SHAPE, not DENSITY -- on a near-straight densified path every
-- intermediate point is within a fraction of a yard of the line between the
-- ends, so it deletes them all however tight the tolerance is set.
--
-- MEASURED 2026-09-24 on the owner's live corridor, 16 points over 56.3 yd:
--
--     tolerance 0.75 -> 3 points
--     tolerance 0.50 -> 3 points
--     tolerance 0.25 -> 3 points
--     tolerance 0.10 -> 3 points
--
-- Lowering it does nothing, because the problem is not the tolerance.
--
-- It was harmless when AANav answered with sparse CORNERS, where simplifying
-- only removed jitter. AANav now DENSIFIES deliberately -- ~5 yd spacing, plus
-- a first-leg densify -- precisely so the character hugs the corridor instead
-- of cutting between distant corners. Simplifying is the exact inverse of that
-- work, and undid all of it the moment the route arrived. The owner:
-- "im still only seeing 3-4 points which is annoying.... this is the reason
-- for poor obstacle avoidance".
--
-- So the corridor is now used as the server sent it. If jitter ever needs
-- removing again, remove it on the SERVER, where the mesh is, rather than
-- throwing away waypoints the server chose to emit.

-- Synchronous attempt. Returns the corridor, or nil if it is not cached yet.
-- Stamp each waypoint with its ORIGINAL position in the route, once, at the
-- point the route is stored. The overlay label reads this rather than the live
-- array index, so a node keeps its number as the ones in front of it are pruned
-- -- otherwise the number on the disc ahead of you counts DOWN as you walk,
-- which says nothing about where you are in the route.
local function stampIndices(pts)
    if type(pts) ~= "table" then return pts end
    for i = 1, #pts do
        if type(pts[i]) == "table" then pts[i].idx = i end
    end
    return pts
end

-- NO ENGINE NEEDED TO ASK FOR A CORRIDOR (CLASSIC). AA.Engine.path is only a thin
-- wrapper: it reads our position, adds the map id and calls GenerateLocalPath,
-- which is AA.Nav's shim (nav.lua) -- host code, no engine involved. The engine
-- only comes up when an ADVANCED rotation loads, so a classic tester opening
-- the Travel tab with none loaded got "AANav gave no corridor (engine not
-- loaded)" on every Go (Gun Morogh -> Thelsamar, 2026-11-10). With no engine
-- the same call is made here directly. Retail is left as it was.
local function askNavDirect(nav, x, y, z)
    local classic = false
    pcall(function() classic = AA.Flavour and AA.Flavour:IsClassic() == true end)
    if not (classic and nav and nav.GenerateLocalPath) then return false end
    local px, py, pz
    pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    if type(px) ~= "number" or type(py) ~= "number" or type(pz) ~= "number" then return false end
    local mapId = nav:ResolveMapId(nil)
    if not mapId then return false end
    local ok = pcall(nav.GenerateLocalPath, nav, mapId, px, py, pz, x, y, z, nil, true)
    return ok
end

function Travel:TryRoute(x, y, z)
    local LN = AA.Engine
    local engineUp = LN and type(LN.path) == "function" and LN.player
    -- Read BEFORE any ask goes out, so the loop guard's count is compared
    -- across the direct ask below as it is across AA.Engine.path.
    local nav = AA.Nav
    local seq = nav and nav.LoopSeq and nav:LoopSeq() or nil
    if not engineUp and not askNavDirect(nav, x, y, z) then
        return nil, "engine not loaded"
    end
    -- smooth = true is AA.Engine.path's default, stated explicitly because it is
    -- the whole reason we route rather than walk a straight line.
    --
    -- THE LOOP GUARD'S REFUSAL IS AN ANSWER (2026-10-10). AA.Nav sends the same
    -- ask -- same start, same target -- at most three times in 15 s (nav.lua
    -- _loopAllow) and counts each one it refuses. A count that moved across
    -- this call means OUR ask was not sent: there is no route coming, and
    -- whatever is still in the cache is the corridor that has already failed.
    -- "nav loop" is the distinct reason; Route below fails on it at once
    -- instead of polling ten seconds for nothing.
    local ok, pts
    if engineUp then
        ok, pts = pcall(LN.path, LN.player, { x = x, y = y, z = z }, { smooth = true })
    else
        -- The ask above has gone out; the corridor, when it lands, is in Nav's
        -- keyed cache. Two stand-in points stand for AA.Engine.path's own straight
        -- line, so the cache read below decides, exactly as it does with it.
        ok, pts = true, { {}, {} }
    end
    if seq and nav:LoopSeq() ~= seq then return nil, "nav loop" end
    -- A RETREAT'S JUDGE REFUSED THIS ROUTE (nav.lua, A RETREAT NEVER RUNS
    -- THROUGH A CAMP): it is not asked again for a few seconds, so nothing is
    -- coming -- "refused" fails the move now, like "nav loop", instead of
    -- polling ten seconds while the character stands in the fight.
    if nav and nav.RefusedFor then
        local okR, refused = pcall(nav.RefusedFor, nav, x, y, z)
        if okR and refused == true then return nil, "refused" end
    end
    if not ok or type(pts) ~= "table" or #pts < 2 then return nil, "not ready" end

    -- Trust the shim's cache FOR THIS DESTINATION, not AA.Engine.path's return.
    --
    -- AA.Engine.path substitutes its own two-point straight line whenever the
    -- native returns nothing (utils/nav.lua:158), and that is indistinguishable
    -- from a real 2-point corridor. Nav:PathFor keys on the destination, so it
    -- cannot hand back a corridor to somewhere else -- which the unkeyed
    -- version of this check did, and is how a route to the bank came back as
    -- the path to the mailbox we had just left.
    --
    -- ONE WAYPOINT IS A VALID CORRIDOR (corrected 2026-08-20).
    --
    -- This used to require >= 2, with the note "a 1-point response is a real
    -- thing AANav returns and is NOT usable: one node is a position, not a
    -- route". The first half is right and the conclusion is wrong: AANav emits
    -- the CORNERS to walk, so a straight shot answers with exactly one -- the
    -- target. That is a route. Rejecting it is what produced "AANav gave no
    -- corridor" for every short hop, including the old "mailbox sat 58 yd away"
    -- symptom recorded here.
    --
    -- The keyed cache is what makes accepting 1 safe. The reason for the old
    -- gate was that AA.Engine.path fakes a two-point straight line when the native
    -- returns nothing -- but that concern is about LN.path's return, checked
    -- separately above. Nav._cache only ever holds what AANav itself answered,
    -- for THIS destination.
    local cached = nav and nav.PathFor and nav:PathFor(x, y, z)
    if type(cached) ~= "table" or #cached < 1 then
        return nil, "not ready"
    end
    pts = cached

    -- No refine() here any more -- see the note above the removed function.
    -- The corridor goes to steering exactly as AANav sent it.
    self._path = stampIndices(pts)
    self._pathAt = GetTime()
    return pts
end

-- Polls until the shim's cache fills, then calls back(points) or back(nil, why).
function Travel:Route(x, y, z, back)
    local pts, why = self:TryRoute(x, y, z)
    if pts then if back then back(pts) end return pts end
    if why == "engine not loaded" or why == "nav loop" or why == "refused" then
        if back then back(nil, why) end
        return nil, why
    end

    local tries = 0
    local ticker
    ticker = C_Timer.NewTicker(ROUTE_INTERVAL, function()
        tries = tries + 1
        local got, gotWhy = Travel:TryRoute(x, y, z)
        if got then
            ticker:Cancel()
            if back then back(got) end
        elseif gotWhy == "nav loop" or gotWhy == "refused" then
            -- Refused mid-poll (a server that answers no_path is re-asked on
            -- every poll): nothing more is coming.
            ticker:Cancel()
            if back then back(nil, gotWhy) end
        elseif tries >= ROUTE_TRIES then
            ticker:Cancel()
            if back then back(nil, "AANav returned no route") end
        end
    end)
    return nil, "pending"
end

-- === ONE JOURNEY AT A TIME ===============================================
--
-- Every start bumps this counter, and every asynchronous continuation (the
-- route poll's callback, the retarget watcher, the steering callback) captures
-- it and checks it before touching anything. Routing takes up to ten seconds of
-- polling, so a second click, a Stop, or a retarget can easily land in the
-- middle of one -- without this, the OLD route's callback arrives late and
-- starts steering to a destination the user has already moved on from. Same
-- defect class as the nav cache serving the previous destination's route
-- (fixed in 2.44.1); the fix is the same shape -- key the answer to the ask.
Travel._journey = 0

function Travel:_cancelRetarget()
    if self._retargetTicker then
        pcall(function() self._retargetTicker:Cancel() end)
        self._retargetTicker = nil
    end
end

-- Route to `target` and hand the corridor to steering. Assumes the caller has
-- already bumped _journey.
-- === STOP WHEN INTERACTABLE, NOT WHEN "ARRIVED" =========================
--
-- Owner 2026-08-05: "we keep running to the banker and then into a wall because
-- we cant get within X range, as long as we can interact its fine."
--
-- Bankers, vendors and auctioneers stand BEHIND counters. Their coordinates are
-- on the far side of a solid object, so Steering can never satisfy its arrival
-- test -- it closes to the desk and then grinds, because "reach the point" is a
-- goal the world will not allow. Meanwhile we have been standing in interaction
-- range for the whole time.
--
-- So the trip ends on RANGE, not on arrival: poll the live distance and, the
-- moment it is inside INTERACT_RANGE_YD, stop steering and interact. Steering's
-- own arrival callback still exists for the cases where it genuinely does
-- arrive; whichever happens first wins, and the journey guard makes the loser a
-- no-op.
--
-- 4.5yd against WoW's ~5yd interaction distance. Deliberately just inside it:
-- stopping exactly at the limit means any drift, or an NPC that shifts its feet,
-- puts the interact out of range on the very tick we try it.
local INTERACT_RANGE_YD = 4.5
local RANGE_POLL        = 0.2

-- === AND WHEN WE CANNOT GET THAT CLOSE AT ALL ============================
--
-- Owner, after the 4.5yd stop shipped: "still runs into wall and then freaks
-- out."
--
-- 4.5yd assumed the NPC is reachable. A banker behind a counter is NOT: the desk
-- is between us and her coordinates, so the distance floors out at six or seven
-- yards and the threshold NEVER fires. Steering, still told to reach the point,
-- grinds into the counter and runs its stuck ladder -- jump, jump, jiggle. That
-- is the "freaking out".
--
-- The owner's own rule is the fix: "as long as we can interact its fine". So
-- stop measuring whether we ARRIVED and start testing whether we can ACT. Once
-- inside TRY_RANGE_YD, if the distance stops improving we are as close as the
-- world will let us get -- so stop, and try the interact from here. Its own
-- confirm frame decides whether that was close enough; a failure is bounded and
-- reported, not an infinite walk into furniture.
--
-- TRY_RANGE_YD is generous on purpose. WoW measures interaction between model
-- extents rather than centres, so an NPC whose CENTRE is 8yd away across a desk
-- is routinely interactable. Being wrong here costs one failed interact; being
-- too strict costs the wall-grind this exists to end.
local TRY_RANGE_YD    = 12
local NO_PROGRESS_YD  = 0.4   -- closing less than this counts as not closing
-- 0.8s, NOT 1.5s. This has to win the race against Steering's stuck ladder --
-- if the ladder starts jumping and jiggling before we call it, the character is
-- already doing the thing the owner described as "freaking out". Detecting the
-- wall a beat sooner is the whole point, and the cost of being early is one
-- interact attempt from slightly further away, which the confirm frame catches.
local NO_PROGRESS_SEC = 0.8

function Travel:_watchInteractRange(label, x, y, z, interact, journey)
    if not interact then return end          -- nothing to stop early FOR
    self:_cancelRangeWatch()
    self._rangeBest, self._rangeBestAt = nil, nil
    local ticker
    ticker = C_Timer.NewTicker(RANGE_POLL, function()
        if journey ~= Travel._journey then
            if ticker then ticker:Cancel() end
            if Travel._rangeWatch == ticker then Travel._rangeWatch = nil end
            return
        end
        local px, py, pz
        if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
            pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
        end
        if not px then return end
        local d = dist3(px, py, pz, x, y, z)

        -- Reason 1: genuinely in range.
        local why = (d <= INTERACT_RANGE_YD) and "within interaction range" or nil

        -- Reason 2: close, but no longer getting closer -- a counter, a railing,
        -- a locked door. This is the wall-grind case, and stopping here is what
        -- keeps Steering from running its stuck ladder against furniture.
        if not why and d <= TRY_RANGE_YD then
            local best = Travel._rangeBest
            if not best or (best - d) >= NO_PROGRESS_YD then
                Travel._rangeBest = d              -- still closing; reset the clock
                Travel._rangeBestAt = GetTime()
            elseif (GetTime() - (Travel._rangeBestAt or GetTime())) >= NO_PROGRESS_SEC then
                why = ("as close as we can get (%.1f yd, not closing)"):format(d)
            end
        else
            Travel._rangeBest, Travel._rangeBestAt = nil, nil
        end

        if not why then return end

        -- Stop the walk FIRST -- interacting while still driving keys would walk
        -- us past the NPC mid-gossip.
        if ticker then ticker:Cancel() end
        if Travel._rangeWatch == ticker then Travel._rangeWatch = nil end
        if AA.Steering then pcall(function() AA.Steering:Stop() end) end
        AA.Log:Info("Travel", "%s: %s. Stopping here.", label, why)
        Travel:_arrive(label, interact, journey)
    end)
    self._rangeWatch = ticker
end

function Travel:_cancelRangeWatch()
    self._rangeBest, self._rangeBestAt = nil, nil
    if self._rangeWatch then
        pcall(function() self._rangeWatch:Cancel() end)
        self._rangeWatch = nil
    end
end

-- Fire the arrival interaction, if this destination has one. Guarded and
-- journey-checked: a Stop or a new Go between arriving and interacting must not
-- pop a bank frame for a trip the user already abandoned.
function Travel:_arrive(label, interact, journey)
    self:_cancelRetarget()
    self:_cancelRangeWatch()
    self:ClearPath()
    self:_errandDone(journey)
    if not interact then return end
    if journey ~= self._journey then return end
    if not (AA.Interact and AA.Interact.Run) then
        AA.Log:Warn("Travel", "%s: arrived, but AA.Interact is unavailable.", label)
        return
    end

    -- === ASK FOR THE NPC WE WALKED TO, BY NAME ==========================
    --
    -- The preset finds its NPC by TITLE on this client, and the row we walked
    -- to was chosen precisely because the table knows something a title does
    -- not: a captured repairer is called <Blacksmithing Supplies>, a guide's
    -- vendor is an <Innkeeper>. Arriving and then asking for "the nearest unit
    -- titled repair" finds nobody, or somebody else.
    --
    -- AA.Interact takes `unitName` on a preset and looks for that unit first,
    -- falling back to the kind when it is not there. The shared preset is
    -- COPIED, never written to. Only for a captured or guide row: their `n` is
    -- an NPC's name, where a generated flight row's is a taxi node's.
    local row = (self._routeRowJourney == journey) and self._routeRow or nil
    local cand = (self._routeRowJourney == journey) and self._routeCand or nil
    local spec = interact
    local wantName = (type(row) == "table" and (row._guide or row._user) and row.n)
        -- A row of the imported list is an NPC's name too (a mailbox is not an
        -- NPC), and a taxi node may name the flight master standing at it.
        or (type(row) == "table" and row._claim and row.kind ~= "mailbox" and row.n)
        or (type(row) == "table" and row.fm and row.fm.n)
        or (cand and cand.name)
        -- A GoToPoint trip that named its NPC (a grinding route's slot).
        or ((self._routeRowJourney == journey) and self._routeUnit) or nil
    if type(wantName) == "string"
        and type(interact) == "string" and type(AA.Interact.TARGETS) == "table"
        and type(AA.Interact.TARGETS[interact]) == "table" then
        spec = {}
        for k, v in pairs(AA.Interact.TARGETS[interact]) do spec[k] = v end
        spec.unitName = wantName
    end

    AA.Log:Info("Travel", "%s: arrived, interacting.", label)
    pcall(function()
        AA.Interact:Run(spec, function(okI, whyI)
            AA.Log:Debug("Travel", "%s: interact %s (%s)", label,
                okI and "ok" or "failed", tostring(whyI))
            if not okI then
                Travel:_judgeGuideRow(row, whyI)
                Travel:_judgeCandidate(cand, whyI)
                Travel:_judgeClaim(row, whyI, journey)
                Travel:_judgeCaptured(row, whyI, journey)
            end
        end)
    end)
end

-- A CAPTURED row (user_npcs/) we walked to, interacted with, and got no
-- merchant window from -- and no gossip either, so it is not a merchant we
-- failed to talk to. Owner, 2026-10-13: "the bot ran to Master Vornal, that is
-- NOT a vendor at all???" -- a quest NPC saved as a vendor by a bad capture
-- (see buying.lua), walked to again on every errand because a captured row was
-- never judged. Struck for the session; the errand goes on to the next
-- candidate. The file is not edited here: one failed visit is not proof.
function Travel:_judgeCaptured(row, why, journey)
    if not (type(row) == "table" and row._user) then return false end
    if not tostring(why):find("MerchantFrame never opened", 1, true) then return false end
    -- A GOSSIP MENU IS NOT "NO WINDOW" (owner, 2026-10-13: "for some merchants
    -- / trainers we have optional dialog to open too"). Up now, or met at any
    -- point of that interact (Interact._sawGossip -- the quest engine closes a
    -- menu it has no use for within a few ticks): that is a merchant we failed
    -- to get through to, and the row stays.
    local gossip = false
    pcall(function()
        gossip = (GossipFrame and GossipFrame:IsShown() and true or false)
            or (AA.Interact and AA.Interact._sawGossip == true)
    end)
    if gossip then return false end
    local d
    pcall(function()
        local px, py = AA.ObjectManager:GetPlayerPosition()
        d = ((px - row.x) ^ 2 + (py - row.y) ^ 2) ^ 0.5
    end)
    if not self:Strike(row, d, "no merchant window opened") then return false end
    AA.Log:Warn("Travel", "%s: interacted and no merchant window opened, so not a "
        .. "merchant as far as we can tell. Not offered again this session. If it "
        .. "is wrong, remove it in Route Recorder > Service NPCs.", tostring(row.n))
    self:_nextCandidate(journey, row, "no merchant window opened")
    return true
end

-- A row of the IMPORTED LIST we walked to and could not use, on the same
-- evidence as a guide row: nobody of that name there, or no window and no
-- gossip. It is struck for the session (aa/systems/service_claims.lua counts
-- the visit towards dropping it for good) and the errand goes on to the next
-- candidate.
function Travel:_judgeClaim(row, why, journey)
    if not (type(row) == "table" and row._claim) then return false end
    why = tostring(why)
    local bad
    if why == "not found" then
        local there = false
        pcall(function()
            local OM = AA.ObjectManager
            if OM and OM.NearestByName and type(row.n) == "string" then
                there = OM:NearestByName(row.kind == "mailbox" and "objects" or "units", row.n)
                    and true or false
            end
        end)
        if there then
            AA.Log:Warn("Travel", "%s is here, but the interact lookup did not find "
                .. "them, keeping the listed row.", tostring(row.n))
            return false
        end
        bad = "nobody was where the list said"
    elseif why:find("never opened", 1, true) and (row.kind == "vendor" or row.kind == "repair") then
        -- MERCHANTS ONLY. "never opened" is Interact's confirm frame not
        -- showing, and only MerchantFrame is known to be the right frame on
        -- this client: the auction preset waits for AuctionHouseFrame, retail's
        -- name for it (1.x calls it AuctionFrame), and nobody has measured the
        -- bank's or the mail's here. A confirm that looks for the wrong frame
        -- is not evidence about the NPC, and must not walk the character from
        -- one auctioneer to the next.
        local gossip = false
        pcall(function()
            gossip = (GossipFrame and GossipFrame:IsShown() and true or false)
                or (AA.Interact and AA.Interact._sawGossip == true)
        end)
        if gossip then return false end
        bad = "no window opened when we interacted"
    end
    if not bad then return false end
    local d
    pcall(function()
        local px, py = AA.ObjectManager:GetPlayerPosition()
        d = ((px - row.x) ^ 2 + (py - row.y) ^ 2) ^ 0.5
    end)
    self:Strike(row, d, bad)
    AA.Log:Warn("Travel", "%s: %s. Not offered again this session from here.",
        tostring(row.n), bad)
    self:_nextCandidate(journey, row, bad)
    return true
end

-- === THE NEXT CANDIDATE, AT MOST THREE PER ERRAND (2026-10-13) ============
--
-- An errand used to end with its first candidate: a walk that failed struck
-- the row and the caller found out on its own cooldown, five minutes later.
-- With a few hundred listed repairers to choose from that is the wrong place
-- to stop. When the walk fails on evidence about the place (_judgeWalk), the
-- NPC is not there (_judgeClaim), or its merchant window says it cannot repair
-- (VisitFailed, from AA.MerchantVisit), the errand asks for the next one --
-- MAX_CANDIDATES in all, then the ordinary "no reachable ..." ending, said
-- once and naming what was tried.
--
-- `_errand` is the trip in hand: { dest, st, journey, row, name }.
function Travel:_nextCandidate(journey, row, why)
    local e = self._errand
    if not (e and e.dest and e.st and e.journey == journey and journey == self._journey) then return false end
    local st = e.st
    st.names = st.names or {}
    st.names[#st.names + 1] = ("%s (%s)"):format(
        tostring((type(row) == "table" and (row.n or row.name)) or e.name), tostring(why))
    st.passed = (st.passed or 0) + 1
    st.chained = true
    e.done = true
    if (st.tried or 0) >= Travel.MAX_CANDIDATES then
        self:_noCandidate(e.dest, st, nil)
        return false
    end
    return (self:_tryCandidate(e.dest, st)) and true or false
end

-- A merchant the bot opened for `service` turned out not to offer it (today:
-- "repair", and CanMerchantRepair() answered false). Called by
-- AA.MerchantVisit when that visit is over.
function Travel:VisitFailed(service, who, why)
    local dest
    local dests = self:Destinations()
    for i = 1, #dests do if dests[i].service == service then dest = dests[i] break end end
    if not dest then return false end
    -- The title scan must not hand the same NPC straight back. service_learn
    -- says this too when it identified the window's owner; said twice it is
    -- news once (OM:ServiceReject).
    pcall(function()
        local OM = AA.ObjectManager
        if OM and OM.ServiceReject and type(who) == "string" then
            OM:ServiceReject(service, who, why)
        end
    end)
    local e = self._errand
    if e and e.dest == dest and e.journey == self._journey then
        -- Our own trip ended at this window. The row is struck: it stays out
        -- for the session whatever kind of row it was.
        if type(e.row) == "table" then self:Strike(e.row, 0, why) end
        return self:_nextCandidate(self._journey, e.row or { n = who }, why)
    end
    -- Nobody travelled: the quest engine found this one standing in sight
    -- (through AA.Interact). It counts as the errand's first candidate.
    local st = { manual = false, tried = 1, passed = 1, chained = true,
                 names = { ("%s (%s)"):format(tostring(who), tostring(why)) } }
    return (self:_tryCandidate(dest, st)) and true or false
end

-- Is an errand that moved on to another candidate still under way? The quest
-- engine's vendor run holds on this, as it holds on its own first walk.
function Travel:Chaining()
    local p = self._probe
    if p and p.st and p.st.chained and p.journey == self._journey then return true end
    local e = self._errand
    return (e and e.st and e.st.chained and not e.done and e.journey == self._journey) and true or false
end

-- Is ANY trip of ours under way -- a route being asked about, or an errand
-- still walking? The quest engine's vendor run holds on this for the trip it
-- handed over. Navigation:IsNavigating() cannot answer it: nobody is
-- navigating for the second AANav takes to answer the first question.
--
-- AN ERRAND NOBODY IS WALKING IS NOT BUSY. A mover that takes the feet (a
-- fight's chase) replaces our Follow without a word to its callback, so the
-- errand record alone would say "under way" for ever. It counts only while a
-- route is being asked for or something is actually moving.
function Travel:Busy()
    local p = self._probe
    if p and p.journey == self._journey then return true end
    local e = self._errand
    if not (e and not e.done and e.journey == self._journey) then return false end
    if self._routingJourney == self._journey then return true end
    local moving = false
    pcall(function()
        -- A CHASE IS NEVER OUR WALK (issues #86, #87): Travel never calls Steering:Chase,
        -- and a fight's straight chase left live after its mob died kept Steering
        -- active with no waypoints, so the vendor trip read "under way" with the
        -- character standing still until the trip timed out.
        local St = AA.Steering
        local chasing = St and St.IsChasing and St:IsChasing()
        moving = (AA.Navigation and AA.Navigation.IsNavigating and AA.Navigation:IsNavigating())
            or (St and St.IsActive and St:IsActive() and not chasing)
    end)
    -- Log only (2026-11-09): the walk was replaced or dropped without its
    -- callback, which is otherwise silent. Once per journey.
    if not moving and self._droppedSaid ~= self._journey then
        self._droppedSaid = self._journey
        pcall(function()
            AA.Log:Info("Travel", "%s: the walk stopped before arriving and no word came back "
                .. "(moving the character now: %s).",
                tostring(e.dest and e.dest.label or e.name or "trip"), Travel.MoverNow())
        end)
    end
    return moving and true or false
end

-- Who has the feet right now, read from Navigation's own fields (log text).
function Travel.MoverNow()
    local s = "unknown"
    pcall(function()
        local N = AA.Navigation
        if not N then return end
        if N._owner and N._active then s = tostring(N._owner)
        elseif N._owner then s = tostring(N._owner) .. " (its leg is not active)"
        elseif N._active ~= nil then s = "nobody" end
    end)
    return s
end

-- A GUIDE row we walked to and could not use is dropped for the session.
--
-- Only on a failure that is evidence about the NPC:
--   "not found"     -- nobody of that name or kind where the guide put them.
--   "never opened"  -- we interacted and no merchant window came up. NOT when
--                      a gossip window is showing: an innkeeper sells through
--                      a gossip option, and that is a merchant we failed to
--                      talk to, not a row that is wrong.
-- "travel: stuck", "busy", "stopped short" say nothing about the NPC and skip
-- nothing. Captured and generated rows are never judged here
-- (GuideServices:Skip refuses them).
function Travel:_judgeGuideRow(row, why)
    local G = AA.GuideServices
    if not (type(row) == "table" and row._guide and G and G.Skip) then return end
    why = tostring(why)
    if why == "not found" then
        -- LOOK FOR OURSELVES BEFORE BELIEVING IT. "not found" is Interact's
        -- answer, and an Interact that does not honour `unitName` (the build
        -- before that field existed) searches by TITLE alone -- so it says
        -- "not found" about a merchant standing right there whose title is not
        -- in the keyword list. A unit of that name in the object manager means
        -- the row is RIGHT and the lookup was the thing that failed.
        local there = false
        pcall(function()
            local OM = AA.ObjectManager
            if OM and OM.NearestByName and type(row.n) == "string" then
                there = OM:NearestByName("units", row.n) and true or false
            end
        end)
        if there then
            AA.Log:Warn("Travel", "%s is here, but the interact lookup did not find "
                .. "them, keeping the guide's row.", tostring(row.n))
            return
        end
        pcall(function() G:Skip(row, nil, "nobody was where the guide said") end)
    elseif why:find("never opened", 1, true) then
        local gossip = false
        pcall(function()
            gossip = GossipFrame and GossipFrame:IsShown() and true or false
        end)
        if gossip then
            AA.Log:Debug("Travel", "%s answered with a gossip window, not a merchant "
                .. "one, keeping the guide's row.", tostring(row.n))
            return
        end
        pcall(function() G:Skip(row, nil, "no window opened when we interacted") end)
    end
end

-- A title CANDIDATE we walked to and could not use, on the same evidence rules
-- as a guide row: nobody of that name there, or no window and no gossip. The
-- object manager is told, and stops offering it this session. A candidate whose
-- window DID open is judged by service_learn.lua instead, from what the window
-- said.
function Travel:_judgeCandidate(cand, why)
    local OM = AA.ObjectManager
    if not (type(cand) == "table" and type(cand.name) == "string" and cand.service
        and OM and OM.ServiceReject) then return end
    why = tostring(why)
    if why == "not found" then
        local there = false
        pcall(function()
            if OM.NearestByName then there = OM:NearestByName("units", cand.name) and true or false end
        end)
        if there then return end
        pcall(function() OM:ServiceReject(cand.service, cand.name, "it was gone when we got there") end)
    elseif why:find("never opened", 1, true) then
        local gossip = false
        pcall(function()
            gossip = GossipFrame and GossipFrame:IsShown() and true or false
        end)
        if gossip then return end
        pcall(function() OM:ServiceReject(cand.service, cand.name, "no window opened when we interacted") end)
    end
end

-- `interact` is an AA.Interact.TARGETS key, fired ON ARRIVAL. See DESTINATIONS.
--
-- ARRIVAL IS "CLOSE ENOUGH", NOT "ON THE COORDINATES" (owner, 2026-08-05: "we do
-- not need to path EXACTLY to the NPC's coordinates, we just need to be within
-- interaction range"). Steering already stops within a few yards, and
-- AA.Interact re-finds the target itself and has its own range handling -- so
-- the honest arrival test is "Interact could reach it", which is exactly what
-- firing Interact here asks. We do not tighten Steering's tolerance to chase an
-- exact position that was never the requirement.
function Travel:_startRoute(label, target, interact)
    local journey = self._journey
    local x, y, z = target.x, target.y, target.z
    local arriveWithin = tonumber(target.arriveWithin)

    self._dest = { label = label, name = target.name, x = x, y = y, z = z,
                   source = target.source, via = target.via }
    -- THE TABLE ROW THIS TRIP IS FOR, kept apart from _dest: ClearPath drops
    -- _dest (and the overlay driver calls ClearPath when the corridor drains,
    -- which can be before arrival is reported), and _arrive needs the row to
    -- ask for the NPC by name and to judge a guide row that was not there.
    -- Stamped with the journey so a stale row can never be read for a new trip.
    self._routeRow, self._routeRowJourney = target.row, journey
    -- A title CANDIDATE has no row; what _arrive needs is its name and the
    -- service it was a candidate for.
    self._routeCand = target.candidate and { name = target.name, service = target.service } or nil
    -- A point trip's own NPC name (GoToPoint opts.unitName), for _arrive.
    self._routeUnit = type(target.unitName) == "string" and target.unitName or nil
    -- Says what was FOUND, not what happens next -- the next line does that, and
    -- since 2.94.0 it is not always AANav. A fixed "asking AANav..." here was
    -- printing immediately above "walking straight there (no AANav)".
    --
    -- AND WHERE THE ROW CAME FROM (2026-10-07): "via the guide", "via a
    -- capture", "via the service NPC table". See Travel.SourceLabel.
    AA.Log:Info("Travel", "%s (%s) at %.0f yd, via %s.%s",
        label, tostring(target.name), tonumber(target.distance) or -1,
        Travel.SourceLabel(target),
        target.claimed and " The guide says this one repairs; not confirmed yet."
            or (target.tier == "claim"
                and (" Listed with %s confidence; not confirmed yet."):format(tostring(target.conf)))
            or "")

    -- Armed BEFORE asking AANav, not inside the callback. Routing polls for up
    -- to 10s, and a target we are ALREADY standing next to would otherwise sit
    -- through that whole wait before anyone noticed it was in reach. It also
    -- covers the walk itself, so whichever finishes first -- range or Steering's
    -- own arrival -- ends the trip.
    self:_watchInteractRange(label, x, y, z, interact, journey)

    -- === DON'T ASK AANAV FOR A HOP WE CAN SEE ===========================
    --
    -- Owner 2026-08-05: "why are we even asking aanav when we are less than 300
    -- yards away?" -- after every short trip spent ~10s in "asking AANav..."
    -- before falling through to the direct walk anyway.
    --
    -- WHY AANAV SAYS NO, since it is not broken: asked directly for an open
    -- point 42yd out it returns a route instantly. What it cannot do is snap a
    -- destination that has no walkable polygon -- and a banker's coordinates are
    -- behind a counter, indoors. There is no mesh there to path TO. Same
    -- geometry that stopped Steering reaching her.
    --
    -- So for a target the object manager can currently SEE, at direct-walk
    -- range, the routing request is a 10-second wait for a "no" we can predict.
    -- Skip it and walk.
    --
    -- STILL BOUNDED BY DIRECT_WALK_MAX_YD (60), not the 300 in the question.
    -- 60yd is roughly what "we can see it" buys us; a 300yd straight line
    -- through a city walks into buildings, and that is exactly the case the
    -- original always-route ruling was protecting. Raise it if the walk proves
    -- reliable further out -- but raise it deliberately, not as a side effect.
    local dHere = tonumber(target.distance)
    if AA.Navigation and target.source == "live" and dHere and dHere <= DIRECT_WALK_MAX_YD then
        AA.Log:Debug("Travel",
            "%s: %.0f yd and in sight, short leg, routing.", label, dHere)
        -- ROUTED, not straight-lined (changed 2026-08-21). This branch used to
        -- skip AANav outright for anything inside DIRECT_WALK_MAX_YD, on the
        -- reasoning that a short leg in sight needs no route. A short leg is
        -- exactly where the pet battler drove into a building: 11 yards, in
        -- sight, and a wall in between. Owner rule: AANav does ALL pathing,
        -- same map included (MD/CLAUDE.md).
        --
        -- AANav answers short legs happily -- MEASURED: a 10-yard hop returns
        -- corridor=true with 4 corners. And if it declines, the fallback further
        -- down still walks us there, so nothing is lost by asking first.
        AA.Navigation:MoveTo(x, y, z, function(okDone, whyDone)
            if journey ~= Travel._journey then return end
            AA.Log:Info("Travel", "%s: %s (%s, direct walk)", label,
                okDone and "arrived" or "failed", tostring(whyDone))
            if okDone then Travel:_arrive(label, interact, journey)
            else Travel:_errandDone(journey) end
        end, nil, { owner = "travel:short-leg" })
        if AA.TravelPanel then pcall(function() AA.TravelPanel:Refresh() end) end
        return
    end

    -- === THE LONG LEG GOES THROUGH NAVIGATION TOO (2026-10-13) =============
    --
    -- Owner: "when runnning to vendor / repair its running through agro
    -- rings, should be avoiding still? avoidance should applyto ALL pathing".
    --
    -- Routing round aggro rings lives in AA.Navigation:MoveTo -- it arms the
    -- rings on the AANav request and looks ahead while the leg is walked
    -- (navigation.lua, the AVOID section). The leg below asks Travel:Route
    -- and hands the corridor to Steering:Follow itself, so nothing was ever
    -- armed: every Travel trip (vendor, repair, trainer, a saved location)
    -- was planned as if the zone were empty. It was the only mover left that
    -- did not go through that door.
    --
    -- Navigation's ground leg is this one's twin -- same Route, same Follow,
    -- same replanner and window extender -- so the walk is handed to it and
    -- the two endings Travel owns are kept: the no-route fallback, and
    -- _judgeWalk on a walk that failed. CLASSIC FLAVOURS ONLY, which is where
    -- avoidance exists; elsewhere MoveTo would also decide about flying, and
    -- this leg stays exactly as it was. groundOnly as well, for the same
    -- reason.
    local viaNav = AA.Navigation and AA.Navigation.MoveTo
        and AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true
    self._routingJourney = journey
    AA.Log:Debug("Travel", "%s: asking AANav for a route...", label)
    local function onRoute(pts, err)
        if Travel._routingJourney == journey then Travel._routingJourney = nil end
        if journey ~= Travel._journey then return end
        if not pts then
            -- === SHORT-HOP DIRECT WALK ==================================
            --
            -- Owner 2026-08-05, having watched Go To Nearest find Ceera at 45yd
            -- and then refuse to move: "if we know where they are via XYZ object
            -- manager... we can just navigate there using keys press and hold?
            -- we dont need NAV since weve found it in object manager?"
            --
            -- Right, WITHIN LIMITS. The refusal above is not a bug -- the note on
            -- ROUTE_TRIES says a straight-line fallback was deliberately not
            -- substituted, "a straight line to a target behind a wall walks into
            -- the wall. Failing to move is the correct outcome." That reasoning
            -- holds for a 900yd haul across unseen terrain. It does not hold for
            -- something 45yd away that the object manager can currently SEE.
            --
            -- So the fallback is bounded by exactly what makes it safe:
            --   * DIRECT_WALK_MAX_YD. Short enough that "roughly towards it" and
            --     "the right way" are the same sentence.
            --   * A LIVE target only. source == "live" means the object manager
            --     is reading this NPC right now, so the coordinates are current
            --     rather than a database guess about where someone once stood.
            --     A stale table position is precisely the case the original
            --     objection was written about.
            --
            -- Steering, not a raw key-hold: it drives the same WASD keys but
            -- brings its stuck ladder (jump, jump, jiggle) and its arrival test.
            -- Walking into a wall therefore recovers or reports instead of
            -- pressing W forever, which is the other half of the original
            -- objection answered.
            local dNow = tonumber(target.distance)
            -- Not after "nav loop": AANav did not decline that leg, it answered
            -- it three times already and the character has not moved since.
            local canDirect = AA.Steering and target.source == "live"
                and dNow and dNow <= DIRECT_WALK_MAX_YD and err ~= "nav loop"
            if canDirect then
                AA.Log:Debug("Travel",
                    "%s: %s. Close (%.0f yd) and visible to the object manager, "
                    .. "walking straight there.", label, tostring(err), dNow)
                -- MoveTo, NOT Follow. Follow expects a CORRIDOR; handed a single
        -- waypoint it reported "already there" from 23 yards away and never
        -- moved, which then failed the interact at 25.7yd. MoveTo is the
        -- single-point mover and is what aa/systems/interact.lua uses.
                -- allowStraightLine, EXPLICITLY. This is the one legitimate
                -- straight walk in this file: AANav has ALREADY declined this
                -- leg, the target is close and the object manager can see it,
                -- so a direct line is the last resort rather than a shortcut.
                -- Steering:MoveTo refuses to invent a line without this flag
                -- (steering.lua:MoveTo), which is what stops the silent
                -- straight-lining everywhere else.
                AA.Steering:MoveTo(x, y, z, function(okDone, whyDone)
                    if journey ~= Travel._journey then return end
                    AA.Log:Info("Travel", "%s: %s (%s, direct walk)", label,
                        okDone and "arrived" or "failed", tostring(whyDone))
                    if okDone then Travel:_arrive(label, interact, journey)
                    else Travel:_errandDone(journey) end
                end, { allowStraightLine = true, owner = "travel:aanav-declined" })
                if AA.TravelPanel then pcall(function() AA.TravelPanel:Refresh() end) end
                return
            end

            AA.Log:Warn("Travel", "%s: %s. Not moving.", label, tostring(err))
            Travel:_errandDone(journey)
            Travel:_cancelRangeWatch()
            Travel:ClearPath()
            if AA.TravelPanel then pcall(function() AA.TravelPanel:Refresh() end) end
            return
        end
        AA.Log:Debug("Travel", "%s: AANav corridor, %d waypoints.", label, #pts)
        if AA.TravelPanel then pcall(function() AA.TravelPanel:Refresh() end) end

        if not AA.Steering then
            AA.Log:Warn("Travel", "steering unavailable.")
            return
        end
        -- Replanner. Handed to steering so that when it walks into a wall it can
        -- stop, face the opening and ask for a corridor from the NEW position,
        -- rather than shuffling along a route already proven wrong.
        local replan = function(cb)
            -- ASK THE SERVER, do not re-serve the spent corridor. Travel:Route
            -- goes through Nav's destination-keyed cache, and a replan asks for
            -- the SAME destination -- so without this it is handed back the
            -- exact path that just ran out, and the follow exhausts again
            -- immediately. Measured live: six replans in one second, all
            -- identical, all 169 yd short.
            if AA.Nav and AA.Nav.Invalidate then
                pcall(function() AA.Nav:Invalidate() end)
            end
            Travel:Route(x, y, z, function(fresh)
                if journey ~= Travel._journey then cb(nil) return end
                if fresh then Travel._path = stampIndices(fresh) end
                cb(fresh)
            end)
        end

        -- Window extender. NOT a replan: this continues the corridor already
        -- being walked, by asking the OPEN AANav session for its next batch
        -- ([NAV-22.3] -- a batch is ~60 yd, and `complete` says whether more
        -- is owed). Without it every route longer than one batch ended ~60 yd
        -- in, which the log reported as "waypoints ran out N yd short".
        --
        -- Nav owns the session and the consumed index; Travel only forwards
        -- the answer, and a nil answer simply drops Steering through to the
        -- ordinary replan ladder.
        local extend = function(cb)
            if not (AA.Nav and AA.Nav.Continue and AA.Nav:HasMore()) then return cb(nil) end
            AA.Nav:Continue(function(morePts, why)
                if journey ~= Travel._journey then return cb(nil) end
                if not morePts then
                    AA.Log:Debug("Travel", "%s: window closed (%s).", label, tostring(why))
                    return cb(nil)
                end
                -- Keep the panel's view of the path honest: it is the corridor
                -- being walked, not just the first batch of it.
                Travel._path = stampIndices(morePts)
                cb(morePts)
            end)
        end

        AA.Steering:Follow(pts, function(okDone, whyDone)
            if journey ~= Travel._journey then return end
            AA.Log:Info("Travel", "%s: %s (%s)", label,
                okDone and "arrived" or "failed", tostring(whyDone))
            if okDone or Travel.NearGapEnding(whyDone) then
                Travel:_arrive(label, interact, journey)
            elseif not Travel:_judgeWalk(journey, whyDone) then
                Travel:_errandDone(journey)
            end
        end, { replan = replan, extend = extend, goal = { x = x, y = y, z = z },
               arriveWithin = arriveWithin })
    end

    if not viaNav then
        self:Route(x, y, z, onRoute)
        return
    end
    local started = AA.Navigation:MoveTo(x, y, z, function(okDone, whyDone)
        if Travel._routingJourney == journey then Travel._routingJourney = nil end
        if journey ~= Travel._journey then return end
        -- AANav had no corridor: the fallback above, as it always was.
        if not okDone and (whyDone == "no route" or whyDone == "nav loop") then
            return onRoute(nil, whyDone)
        end
        AA.Log:Info("Travel", "%s: %s (%s)", label,
            okDone and "arrived" or "failed", tostring(whyDone))
        if okDone or Travel.NearGapEnding(whyDone) then
            Travel:_arrive(label, interact, journey)
        elseif not Travel:_judgeWalk(journey, whyDone) then
            Travel:_errandDone(journey)
        end
    end, nil, { owner = "travel", groundOnly = true, arriveWithin = arriveWithin })
    -- Navigation was asked and the route is its to report from here.
    self._routingJourney = nil
    if started == false then
        -- A fight or an interaction owns the feet (navigation.lua's arbiter).
        -- No callback comes for a refusal, so the trip ends here.
        -- Info since 2026-11-09 (a vendor trip that never walks needs the
        -- reason in a tester log); said once per label and mover, again
        -- after 30 s, so a caller retrying every few seconds cannot spam it.
        local mover = Travel.MoverNow()
        local key, tnow = tostring(label) .. "|" .. mover, GetTime()
        if self._refusedSaid ~= key or (tnow - (self._refusedSaidAt or 0)) > 30 then
            self._refusedSaid, self._refusedSaidAt = key, tnow
            AA.Log:Info("Travel", "%s: not walking, Navigation refused the move because %s is "
                .. "moving the character. The trip ends here.", label, mover)
        else
            AA.Log:Debug("Travel", "%s: something else is moving the character, not "
                .. "starting this walk now.", label)
        end
        self:_errandDone(journey)
        self:_cancelRangeWatch()
        self:ClearPath()
    end
    if AA.TravelPanel then pcall(function() AA.TravelPanel:Refresh() end) end
end

-- === STAGE 2, AGAIN, ON ARRIVAL ==========================================
--
-- Only ever armed for a COARSE (table) target. Polls the distance to it and,
-- once inside RETARGET_RANGE, asks the object manager one more time -- because
-- by then the real NPC has streamed in. If it is somewhere meaningfully
-- different, the route is re-planned to where the NPC ACTUALLY is.
--
-- Re-routing calls Steering:Follow again, which takes over cleanly from the
-- previous run (steering.lua:620 ReleaseAll's the old one rather than stacking
-- two drivers). The superseded journey's arrival callback is dropped by the
-- _journey check above -- that is intentional: it belongs to a route we
-- abandoned, and letting it fire would report an arrival that never happened.
function Travel:_watchRetarget(dest, coarse)
    self:_cancelRetarget()
    local journey = self._journey
    self._retargetTicker = C_Timer.NewTicker(1.0, function()
        if journey ~= Travel._journey then Travel:_cancelRetarget() return end
        local px, py, pz
        if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
            pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
        end
        if not px then return end
        if dist3(px, py, pz, coarse.x, coarse.y, coarse.z) > RETARGET_RANGE then return end

        -- One shot. Whatever the answer, the coarse position has been checked
        -- against the live world and there is nothing to gain from asking again
        -- every second for the rest of the walk.
        Travel:_cancelRetarget()

        -- _resolveLive, not _liveTarget: the same order Resolve uses, so a
        -- trip to a known repairer is not re-pointed at a title guess that
        -- happens to stand nearer.
        local live = Travel:_resolveLive(dest)
        -- A title candidate that came into view does not displace a row we
        -- trust: we set off for a confirmed NPC and that is still the answer.
        if live and live.candidate and not (coarse.claimed or coarse.candidate) then live = nil end
        if not live then
            -- A GUIDE ROW'S HEIGHT, ASKED AGAIN. Chosen from far away the
            -- ground probe may have had no terrain to answer with, and the
            -- route was planned at our own z (`zGuess`). The terrain has
            -- streamed in by now; if the real floor is somewhere else, plan
            -- the last leg to it.
            if coarse.zGuess and AA.MapTravel and AA.MapTravel.GroundZNear then
                local z
                pcall(function() z = tonumber(AA.MapTravel.GroundZNear(coarse.x, coarse.y, pz)) end)
                if z and math.abs(z - coarse.z) >= 3 then
                    AA.Log:Debug("Travel", "%s: the ground there is at z %.1f, not the "
                        .. "%.1f we guessed, re-routing.", dest.label, z, coarse.z)
                    local fixed = {}
                    for k, v in pairs(coarse) do fixed[k] = v end
                    fixed.z, fixed.zGuess = z, nil
                    fixed.distance = dist3(px, py, pz, fixed.x, fixed.y, z)
                    Travel._journey = Travel._journey + 1
                    Travel:_carryErrand(journey)
                    Travel:_startRoute(dest.label, fixed, dest.interact)
                    return
                end
            end
            AA.Log:Debug("Travel",
                "%s: inside %d yd of the table position, object manager still sees "
                .. "nothing, keeping the table position.", dest.label, RETARGET_RANGE)
            return
        end
        local moved = dist3(live.x, live.y, live.z, coarse.x, coarse.y, coarse.z)
        if moved < RETARGET_MIN_MOVE then
            AA.Log:Debug("Travel", "%s: live object confirms the table position (%.1f yd off).",
                dest.label, moved)
            return
        end
        AA.Log:Debug("Travel",
            "%s: the real one is %.0f yd from the table position, re-routing to it.",
            dest.label, moved)
        Travel._journey = Travel._journey + 1
        Travel:_carryErrand(journey, live.row)
        -- dest.interact carried through: a retarget is still the SAME trip, and
        -- dropping it here would mean the one journey that needed a second
        -- routing leg is the one that silently stops short of interacting.
        Travel:_startRoute(dest.label, live, dest.interact)
    end)
end

-- A retarget bumps the journey for the SAME errand: its record follows, with
-- the row the new leg is walking to when that changed.
function Travel:_carryErrand(oldJourney, row)
    local e = self._errand
    if not (e and e.journey == oldJourney) then return end
    e.journey = self._journey
    if row ~= nil then e.row = row end
end

-- The trip of `journey` is over and nothing took it further.
function Travel:_errandDone(journey)
    local e = self._errand
    if e and e.journey == journey then e.done = true end
end

-- `opts.manual = true` is a trip the USER asked for (the Travel panel): not
-- capped by distance. Everything else is an errand the bot started by itself
-- and is. Both are checked for a route before a table row is walked to.
function Travel:GoTo(key, opts)
    local dest
    for _, d in ipairs(self:Destinations()) do if d.key == key then dest = d break end end
    if not dest then return false, "unknown destination" end
    local manual = (type(opts) == "table" and opts.manual == true)

    -- The same ask is already with AANav. Asking again would open a second
    -- session for a question whose answer is on its way.
    local p = self._probe
    if p and p.key == key and p.journey == self._journey and p.manual == manual then
        return true, "asking AANav about the route"
    end

    -- CARAVAN MOUNT FIRST (owner, 2026-08-05: "this should mount my bruto and
    -- then interact with the repair vendor"). If the character owns a mount
    -- carrying this service, summoning it beats every journey -- the vendor
    -- arrives instead of us.
    --
    -- Fetch returns false when it declines (feature off, no mount for this
    -- service, already running), and only then do we walk. It is deliberately
    -- asked BEFORE Resolve: Resolve failing with "no vendor nearby" is exactly
    -- the case the mount solves, so asking after would refuse the good answer.
    local cSvc = dest.caravanService or dest.service
    local cAct = dest.caravanInteract or dest.interact
    if cSvc and cAct and AA.Caravan then
        local took = false
        pcall(function()
            took = AA.Caravan:Fetch(cSvc, cAct) and true or false
        end)
        if took then
            self._journey = self._journey + 1
            self:_cancelRetarget()
            return true
        end
    end

    return self:_tryCandidate(dest, { manual = manual, tried = 0, passed = 0 })
end

-- Set off for `target`. Everything GoTo did once it had one.
function Travel:_commit(dest, target, st)
    self._journey = self._journey + 1
    self:_cancelRetarget()
    -- The errand this trip belongs to, for _nextCandidate. Set BEFORE the
    -- route starts: a walk can end inside _startRoute.
    self._errand = st and { dest = dest, st = st, journey = self._journey,
                            row = target.row, name = target.name } or nil
    self:_startRoute(dest.label, target, dest.interact)
    if target.source == "table" then self:_watchRetarget(dest, target) end
    return true
end

-- Nobody to go to. When rows were passed over (struck, or too far for an
-- automatic errand) that is "no reachable one", said ONCE at Warn per session
-- and destination; the caller's own cooldown decides when to ask again.
function Travel:_noCandidate(dest, st, why)
    -- When it was said, for the caller that handed the walk over and is now
    -- waiting to see whether one started (QuestEngine's vendor run: it must
    -- not set off again at a vendor list that has just been exhausted).
    self._noneAt[dest.key] = GetTime()
    if (st.passed or 0) > 0 then
        local msg = ("%s: no reachable %s known (%d passed over: too far, or no route "
            .. "on foot), so not walking anywhere for it."):format(
            dest.label, tostring(dest.label):lower(), st.passed)
        if type(st.names) == "table" and #st.names > 0 then
            msg = msg .. " Tried: " .. table.concat(st.names, "; ") .. "."
        end
        if self._noneSaid[dest.key] then
            AA.Log:Debug("Travel", "%s", msg)
        else
            self._noneSaid[dest.key] = true
            AA.Log:Warn("Travel", "%s", msg)
        end
        return false, msg
    end
    AA.Log:Warn("Travel", "%s", tostring(why))
    return false, why
end

-- Resolve the next candidate and, when it came out of a table, ask AANav about
-- the route before walking. See "A TABLE ROW MUST BE REACHABLE AND WORTH THE
-- WALK" above. `st` is one errand: { manual, tried, passed }.
--
-- Returns what GoTo returns: true when a trip started OR the route is still
-- being asked about, false + why when there is nothing to walk to.
function Travel:_tryCandidate(dest, st)
    -- The cap and the count of rows passed over are read by _tableTarget.
    -- Set for this one Resolve and cleared whatever it does.
    self._capYd = (not st.manual) and Travel.AUTO_MAX_YD or nil
    self._passedOver = 0
    local okR, target, why = pcall(self.Resolve, self, dest)
    st.passed = (st.passed or 0) + (self._passedOver or 0)
    self._capYd, self._passedOver = nil, nil
    if not okR then target, why = nil, tostring(target) end
    if not target then return self:_noCandidate(dest, st, why) end

    -- An NPC in sight is not a table pick. And a nav.lua from before
    -- RouteFacts has nothing to ask: the trip is what it always was.
    local Nav = AA.Nav
    if target.source ~= "table" or not (Nav and Nav.RouteFacts) then
        st.tried = (st.tried or 0) + 1
        return self:_commit(dest, target, st)
    end

    -- AANav did not answer a moment ago. Not asked again on every tick.
    local hold = (not st.manual) and self._askHold[dest.key] or nil
    if hold and GetTime() < hold then
        AA.Log:Debug("Travel", "%s: waiting %.0f s before asking AANav about the route again.",
            dest.label, hold - GetTime())
        return false, "AANav has not answered about the route -- asking again later"
    end

    local px, py, pz, mapId
    pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    pcall(function() mapId = Nav.ResolveMapId and tonumber(Nav:ResolveMapId()) or nil end)
    mapId = mapId or self:PlayerMapID()
    if not (px and mapId) then return self:_onRouteFacts(dest, st, target, nil) end

    st.tried = (st.tried or 0) + 1
    -- A new ask supersedes whatever was under way, as a new trip always did.
    self._journey = self._journey + 1
    self:_cancelRetarget()
    local journey = self._journey
    local probe = { key = dest.key, journey = journey, manual = st.manual, st = st }
    self._probe = probe
    AA.Log:Debug("Travel", "%s: asking AANav whether %s (%.0f yd) can be walked to...",
        dest.label, tostring(target.name), tonumber(target.distance) or -1)

    local answered, result, resultWhy = false, nil, nil
    local function onFacts(facts)
        if answered then return end
        answered = true
        if Travel._probe == probe then Travel._probe = nil end
        -- Stopped, or another trip started, while the question was in the air.
        if journey ~= Travel._journey then return end
        result, resultWhy = Travel:_onRouteFacts(dest, st, target, facts)
        -- An answer that came back LATER has nobody to return to: the panel
        -- is told directly.
        if st.late and AA.TravelPanel then
            pcall(function()
                if result == false and st.manual and AA.TravelPanel._say then
                    AA.TravelPanel:_say(tostring(resultWhy))
                end
                AA.TravelPanel:Refresh()
            end)
        end
    end
    local okP = pcall(function()
        Nav:RouteFacts(mapId, px, py, pz, target.x, target.y, target.z, onFacts, { wantGap = true })
    end)
    if not okP then onFacts(nil) end
    if answered then return result, resultWhy end
    st.late = true
    return true, "asking AANav about the route"
end

-- AANav's answer about the route to a table candidate.
function Travel:_onRouteFacts(dest, st, target, facts)
    if facts == nil then
        -- A NIL IS A QUESTION. Not struck, not walked on a guess.
        if not st.manual then
            self._askHold[dest.key] = GetTime() + Travel.AUTO_RETRY_SECS
        end
        AA.Log:Debug("Travel", "%s: AANav did not answer about the route to %s (%.0f yd). "
            .. "Not walking there on a guess; it will be asked again.",
            dest.label, tostring(target.name), tonumber(target.distance) or -1)
        return false, "AANav did not answer about the route -- not walking on a guess"
    end
    self._askHold[dest.key] = nil

    local bad = Travel.RouteVerdict(facts, target.distance, target.zGuess)
    if not bad then return self:_commit(dest, target, st) end

    self:Strike(target.row, target.distance, bad)
    self:_saySkip(target.row, target.distance, bad, "route")
    -- Unroutable (not merely a long way round): the rows beside it go too.
    if not tostring(bad):find("^the walk is") then
        local n = 0
        pcall(function()
            local px, py, pz = AA.ObjectManager:GetPlayerPosition()
            local mapId = (type(target.row) == "table" and target.row.m) or self:PlayerMapID()
            n = self:StrikeNeighbours(self:CategoryFor(dest), target.row, px, py, pz, mapId, bad)
        end)
        if n > 0 then
            st.passed = (st.passed or 0) + n
            AA.Log:Debug("Travel", "%s: %d more beside %s struck with it, the same "
                .. "route cannot reach them either.", dest.label, n, tostring(target.name))
        end
    end
    st.passed = (st.passed or 0) + 1
    st.names = st.names or {}
    st.names[#st.names + 1] = ("%s (%s)"):format(tostring(target.name), bad)
    if (st.tried or 0) >= Travel.MAX_CANDIDATES then
        return self:_noCandidate(dest, st, nil)
    end
    return self:_tryCandidate(dest, st)
end

-- A walk to a table row that ended without arriving. Two endings are evidence
-- about whether the NPC can be reached from here, and strike it exactly as an
-- unroutable answer would have:
--   "blocked: ..."        Steering re-routed round a CONFIRMED block its
--                         allowed number of times and still could not pass.
--   "path exhausted, ..." the corridor ran out short of the NPC and a replan
--                         did not close the gap -- a partial route, walked.
--   "stuck"               the whole stuck ladder -- every jump, every jiggle,
--                         the re-routes -- spent on the way there. It used to
--                         strike nobody ("says nothing about the NPC"), and so
--                         the same vendor was offered again and walked at
--                         again; it is the same evidence the quest engine and
--                         AA.Unreachable now count (2026-10-10).
-- "timeout" and "stopped" say nothing about the NPC and strike nobody.
function Travel:_judgeWalk(journey, why)
    local row = (self._routeRowJourney == journey) and self._routeRow or nil
    if type(row) ~= "table" then return false end
    why = tostring(why)
    if not (why == "stuck" or why:find("^blocked") or why:find("^path exhausted")) then
        return false
    end
    local d
    pcall(function()
        local px, py = AA.ObjectManager:GetPlayerPosition()
        if px and row.x and row.y then
            d = ((px - row.x) ^ 2 + (py - row.y) ^ 2) ^ 0.5
        end
    end)
    if not self:Strike(row, d, why) then return false end
    AA.Log:Warn("Travel", "%s: the walk there failed (%s), not offered again this "
        .. "session from here.", tostring(row.n or row.name), why)
    -- On to the next candidate, if this errand has any left.
    self:_nextCandidate(journey, row, why)
    return true
end

-- Route to a bare world position -- what the Cities and Saved Locations lists
-- use. `opts` = { label, name, mapId, source, arriveWithin, interact, unitName }.
--
-- `interact` (an AA.Interact.TARGETS key) and `unitName` (grinding v1,
-- 2026-10-21): a route's own Vendor / Repair / Mailbox / Bank slot is a point
-- with a known NPC. On arrival the preset is run with that unit's name first,
-- exactly as a captured row's is (_arrive). Such a trip is an ERRAND for
-- Travel:Busy(), so the quest engine's vendor run holds on it while AANav is
-- still being asked about the route.
--
-- opts.mapId is the honesty gate. Coordinates only mean anything on the map
-- they were recorded on (every continent has its own origin), and the thing
-- that would carry us to another one -- Nav:WorldMoveTo -- is explicitly not
-- ported. So a mismatch REFUSES with a message naming both maps, rather than
-- handing AANav a plausible-looking point in the middle of the sea.
function Travel:GoToPoint(x, y, z, opts)
    opts = opts or {}
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y and z) then return false, "need a numeric x, y and z" end
    local label = opts.label or ("%.0f, %.0f, %.0f"):format(x, y, z)

    local want = tonumber(opts.mapId)
    local here = self:PlayerMapID()
    if want and here and want ~= here then
        local why = ("%s is on map %d and you are on map %d: cross-continent travel "
            .. "is not available in V2."):format(label, want, here)
        AA.Log:Warn("Travel", "%s", why)
        return false, why
    end

    local d
    local px, py, pz
    if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
        pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    end
    if px then d = dist3(px, py, pz, x, y, z) end

    self._journey = self._journey + 1
    self:_cancelRetarget()
    local interact = type(opts.interact) == "string" and opts.interact or nil
    -- An errand with no destination to chain to: _nextCandidate and
    -- VisitFailed see no `dest` and leave it alone.
    self._errand = interact and { journey = self._journey, name = opts.unitName or opts.name,
                                  point = true } or nil
    self:_startRoute(label, { x = x, y = y, z = z, name = opts.name or label,
                              unitName = opts.unitName,
                              distance = d, source = opts.source or "point",
                              -- How close this caller actually needs to get.
                              -- Carried on the target rather than as a new
                              -- _startRoute parameter so the three existing
                              -- call sites are untouched; nil keeps steering's
                              -- own ARRIVE_FINAL. See Steering:Follow.
                              arriveWithin = tonumber(opts.arriveWithin) }, interact)
    return true
end

-- Walk to the nearest merchant CLAIMED to sell what a buy trip is short of
-- (`keys`: Buying:Wants' keys -- "food", "ammo:<n>"), instead of the nearest
-- merchant of any kind. classic_beta only (AA.VendorItems through
-- Buying:ClaimedSeller: captured positions first, then the claims). Returns
-- true + the seller's name when a trip started; false + why otherwise, and the
-- caller carries on with what it did before. Same strike list and automatic
-- errand cap as the other claim picks (_rowOut).
function Travel:GoToSeller(keys)
    local B = AA.Buying
    if not (claimsOn() and B and B.ClaimedSeller) then return false, "no seller claims" end
    -- A BAG IS WORTH THE WALK: the merchant that sells one may be a zone away, and the normal
    -- reach (food and ammo are everywhere) would never pick it (2026-11-19: 1287 yd vs 250).
    local reach = self:ServiceReach()
    for i = 1, type(keys) == "table" and #keys or 0 do if keys[i] == "bag" then reach = 6000 break end end
    -- NO DRINK AT ALL IS WORTH A LONGER WALK (2026-11-21): four casters with 0
    -- drink logged "no merchant in reach is known to sell it" at 250 yd and
    -- never went. A drink want for a mana user holding none looks TRAVEL_RANGE out.
    if reach < TRAVEL_RANGE and type(keys) == "table" and type(keys.axes) == "table"
        and keys.axes.drink and B.DrinkStarved then
        local okD, starved = pcall(B.DrinkStarved, B)
        if okD and starved == true then
            reach = TRAVEL_RANGE
            AA.Log:Info("Travel", "no drink at all: looking for a seller out to %d yd.", reach)
        end
    end
    local pick = B:ClaimedSeller(keys, {
        reach = reach,
        skip = function(rec, d) return self:_rowOut(rec, d) end,
    })
    if not pick then return false, "no claimed seller in reach" end
    local rec = pick.rec
    local cap = rec.cap
    local x, y = cap and cap.x or rec.x, cap and cap.y or rec.y
    local z = tonumber(cap and cap.z) or tonumber(rec.z)
    if not z then
        pcall(function() local _, _, pz = AA.ObjectManager:GetPlayerPosition(); z = tonumber(pz) end)
    end
    if not (tonumber(x) and tonumber(y) and z) then return false, "claimed seller has no position" end
    AA.Log:Debug("Travel", "%s: %s sells it (%s), %.0f yd.", tostring(pick.cat),
        tostring(rec.n), cap and "captured" or "claimed", tonumber(pick.d) or -1)
    local okG, why = self:GoToPoint(x, y, z, { label = rec.n or "Seller", name = rec.n,
        unitName = rec.n, mapId = self:PlayerMapID(), interact = "vendor", source = "seller" })
    if okG == false then return false, why end
    return true, rec.n
end

function Travel:Stop()
    self._journey = self._journey + 1
    self._probe = nil
    self._errand = nil
    self:_cancelRetarget()
    self:_cancelRangeWatch()
    if AA.Steering then pcall(function() AA.Steering:Stop() end) end
    self:ClearPath()
    AA.Log:Info("Travel", "stopped.")
end

-- Clears BOTH backends, not just the active one. The path may have been drawn
-- before the vector tree finished loading (or after a fallback), and a layer
-- left behind on the loser is geometry frozen on screen with nothing left to
-- clear it. Clearing an empty layer costs a table lookup.
local function clearBoth()
    if AA.VectorDraw then pcall(function() AA.VectorDraw:Clear("travel") end) end
    if AA.WorldDraw then pcall(function() AA.WorldDraw:Clear("travel") end) end
end

-- How long Steering can be idle before a drawn corridor counts as abandoned,
-- and how far its first node may be from us before it is obviously not ours.
-- On the table rather than as file locals, matching the gatherer's convention
-- for the same reason -- these files run close to Lua 5.1's local ceiling.
Travel.PATH_ABANDON_SECS = 3
Travel.PATH_FAR_YD = 500

function Travel:ClearPath()
    self._path, self._dest = nil, nil
    clearBoth()
end

function Travel:Path() return self._path end

-- === VISUALS =============================================================
--
-- A small circle at each corridor node, lines between consecutive nodes, and a
-- distinct colour for nodes the server's avoid pass had to move (see the
-- WALL CLEARANCE note above -- these are read from edge_dist, not computed).
-- 1.5 yd. Large enough to see the corner, small enough that a dense corridor
-- does not become one continuous smear of overlapping discs.
local NODE_RADIUS   = 1.5
local COL_NODE      = { 0.25, 0.65, 1.00 }   -- plain corridor node, blue
local COL_AMENDED   = { 1.00, 0.45, 0.10 }   -- pushed off a wall/edge, orange
local COL_DEST      = { 0.20, 1.00, 0.45 }   -- destination, green
local COL_LINE      = { 0.45, 0.80, 1.00 }

function Travel:VisualsEnabled()
    if self._visuals == nil then
        local v = AA.Config and AA.Config:Get("travel.visuals", false)
        self._visuals = v and true or false
    end
    return self._visuals
end

function Travel:SetVisuals(on)
    self._visuals = on and true or false
    if AA.Config then
        AA.Config:Set("travel.visuals", self._visuals)
        AA.Config:Save()
    end
    if not self._visuals then clearBoth() end
    AA.Log:Info("Travel", "path visuals %s.", self._visuals and "ON" or "OFF")
end

-- True when the server had to shove this corner clear of a wall or drop.
local function amended(node)
    local ed = tonumber(node and node.edge_dist)
    if ed and ed <= EDGE_MARK then return true end
    return (node and (node.narrow or node.door)) and true or false
end

-- The travel path IS a navigation draw, so it asks NAVIGATION which backend to
-- draw it with rather than deciding for itself.
--
-- IT USED TO DECIDE FOR ITSELF, and that is the bug this replaces. These two
-- lines were `if AA.VectorDraw and AA.VectorDraw:Available() then return
-- AA.VectorDraw end; return AA.WorldDraw` -- vector first, unconditionally --
-- justified by the 2026-08-04 "navigation draws vectors" directive. That
-- directive was RETIRED on 2026-09-25: "we need to use the worlddraw rather
-- than aavec, aavec is causing frame rate issues". navigation.lua honoured the
-- reversal through nav.draw_backend; this file never read that setting, so the
-- corridor overlay -- the one drawn on every ground journey, at 24 world-space
-- line segments per node circle -- kept paying the cost the switch existed to
-- remove, and the escape hatch silently did nothing here.
--
-- AA.Navigation.Draw.geometryLib is that single picker (aa/systems/
-- navigation.lua). It returns (lib, kind); only the library is wanted here.
--
-- AA.Navigation, NOT AA.Nav: AA.Nav is the AANav HTTP client (aa/systems/
-- nav.lua:1415) and has no Draw at all, so naming it here would have silently
-- taken the fallback every frame and changed nothing. aa/scripts/esp/core.lua:370
-- reads the same table the same way.
--
-- THE OLD BEHAVIOUR IS STILL THE FALLBACK, for two different absences: no
-- AA.Navigation yet (it loads after this file is parsed, and a draw could in
-- principle be requested before it), and no picker on it (an older engine bundle
-- against a newer panel). Both keep an overlay rather than losing one.
--
-- Every backend exposes the same Begin/Circle/Line/Finish signatures, so nothing
-- below cares which it got; Text is asked for by capability at the call site,
-- because only some of them have it.
local function drawBackend()
    local D = AA.Navigation and AA.Navigation.Draw
    if D and D.geometryLib then
        local lib = D.geometryLib()
        if lib then return lib end
    end
    if AA.VectorDraw and AA.VectorDraw:Available() then return AA.VectorDraw end
    return AA.WorldDraw
end

-- How close counts as "reached" for the OVERLAY. Deliberately looser than the
-- steering arrival test: this only decides when a disc stops being drawn, and a
-- waypoint you have visibly walked over should disappear rather than linger
-- because the pather wanted another half yard.
local REACHED_YD = 4.0

-- Drop waypoints the player has already walked past, and report whether any
-- remain (owner, 2026-08-06: "we should be removing each ground nav pathing
-- node / waypoint as it is reached").
--
-- LEADING NODES ONLY. It walks from the front and stops at the first node still
-- ahead, rather than removing every node within range anywhere in the list --
-- a route that doubles back past its own start would otherwise delete the
-- waypoints it is about to need.
--
-- `idx` is stamped once when the path is stored, so the label keeps the node's
-- ORIGINAL number. Renumbering the survivors 1..n each frame would make the
-- displayed number count down as you walk, which tells you nothing about where
-- you are in the route.
function Travel:_pruneReached()
    local pts = self._path
    if not pts or #pts == 0 then return false end

    local px, py, pz = self:CurrentPosition()
    if not px then return true end   -- position unreadable: keep what we have

    local removed = 0
    while #pts > 0 do
        local n = pts[1]
        local dx, dy, dz = (n.x or 0) - px, (n.y or 0) - py, (n.z or 0) - pz
        if math.sqrt(dx * dx + dy * dy + dz * dz) > REACHED_YD then break end
        table.remove(pts, 1)
        removed = removed + 1
    end

    if removed > 0 then
        AA.Log:Debug("Travel", "pruned %d reached waypoint(s), %d left.", removed, #pts)
    end
    return #pts > 0
end

function Travel:_drawPath()
    -- ONE PATH DRAWING, NOT TWO. Owner, 2026-10-10: "we have 2 path draws (for
    -- some reason)" -- this corridor (a circle, a label and a line per node)
    -- and the route in aa/systems/navigation.lua, which now draws as an
    -- AA.MeshDraw ribbon. While that ribbon is up this draws nothing, and takes
    -- down anything it had already put up. It still draws when the ribbon
    -- cannot (see RouteIsRibbon), so a client the library does not work on
    -- keeps what it had.
    local N = AA.Navigation
    if N and N.RouteIsRibbon and N:RouteIsRibbon() then
        if self._corridorUp then
            self._corridorUp = false
            if AA.VectorDraw then pcall(function() AA.VectorDraw:Clear("travel") end) end
            if AA.WorldDraw then pcall(function() AA.WorldDraw:Clear("travel") end) end
        end
        return
    end

    local WD = drawBackend()
    local pts = self._path
    if not (WD and pts and #pts > 0) then return end
    self._corridorUp = true

    WD:Begin("travel")

    local px, py, pz = self:CurrentPosition()

    for i = 1, #pts do
        local n = pts[i]
        local col = COL_NODE
        if i == #pts then
            col = COL_DEST
        elseif amended(n) then
            col = COL_AMENDED
        end
        WD:Circle("travel", n.x, n.y, n.z, NODE_RADIUS,
            col[1], col[2], col[3], 0.22, 0.75)

        -- Node number and live distance (owner). The number is the node's
        -- ORIGINAL index so it stays meaningful as earlier nodes are pruned;
        -- the distance is from the player, recomputed each frame.
        --
        -- Guarded on the BACKEND ACTUALLY HAVING Text -- a capability test, not a
        -- backend-name test: calling a nil primitive would take out the whole
        -- overlay rather than just the label, and a library that grows or loses
        -- Text later needs no edit here.
        --
        -- NOT because AA.WorldDraw lacks Text. It said that until the final review
        -- on 2026-09-26, and WorldDraw grew Text on 2026-09-25
        -- (aa/ui/world_draw.lua:722; navigation.lua's picker banner records the
        -- same growth). The sentence was merely out of date about a fallback
        -- nobody hit; once nav.draw_backend started defaulting to "texture",
        -- AA.WorldDraw became what the picker returns on every ground journey, so
        -- the comment was telling the reader that the library carrying these
        -- labels cannot draw labels. The guard is right; only its reason was wrong.
        if WD.Text then
            local label = ("#%d"):format(n.idx or i)
            if px then
                local dx, dy, dz = (n.x or 0) - px, (n.y or 0) - py, (n.z or 0) - pz
                label = ("%s  %.0fyd"):format(label, math.sqrt(dx * dx + dy * dy + dz * dz))
            end
            -- Lifted above the disc so the text does not z-fight the ring.
            pcall(function()
                WD:Text("travel", label, n.x, n.y, n.z + 1.2,
                    col[1], col[2], col[3], 0.9)
            end)
        end

        if i < #pts then
            local m = pts[i + 1]
            -- Raised slightly so the line reads above the discs rather than
            -- fighting them for the same pixels.
            WD:Line("travel", n.x, n.y, n.z + 0.5, m.x, m.y, m.z + 0.5,
                COL_LINE[1], COL_LINE[2], COL_LINE[3], 0.35, 2)
        end
    end

    WD:Finish("travel")
end

function Travel:Init()
    if self._driver then return end
    local driver = CreateFrame("Frame", nil, UIParent)
    driver:SetScript("OnUpdate", function()
        if not (Travel:VisualsEnabled() and Travel._path) then return end

        -- === AN ABANDONED PATH MUST NOT KEEP DRAWING =====================
        --
        -- Owner, 2026-08-06: "there are still ground nav draws miles away from
        -- where i am, they persist because the bot did not complete the walk...
        -- theyre killing FPS."
        --
        -- The clear below is on the COMPLETION signal -- the last waypoint
        -- draining. That covers a walk that finishes and nothing else. A walk
        -- that is ABANDONED never drains: the node gets deferred, flight takes
        -- the leg instead, a nearer node diverts us, the leg aborts into a
        -- re-plan. In every one of those the corridor stays in Travel._path and
        -- this driver keeps drawing it, at full cost, forever -- and by then
        -- it is a mile away and describes a trip nobody is taking.
        --
        -- Two guards, because they catch different failures:
        local now = GetTime()

        -- 1. NOBODY IS WALKING IT. Steering going idle is what "abandoned"
        --    actually means. Grace period because a fresh corridor is drawn a
        --    moment before Steering:Follow picks it up, and clearing in that
        --    window would delete the path we are about to walk.
        local walking = false
        pcall(function() walking = AA.Steering and AA.Steering:IsActive() and true or false end)
        if walking then
            Travel._pathIdleSince = nil
        else
            Travel._pathIdleSince = Travel._pathIdleSince or now
            if (now - Travel._pathIdleSince) >= (Travel.PATH_ABANDON_SECS or 3) then
                AA.Log:Debug("Travel", "clearing an abandoned corridor: nothing has been walking it for %.0fs.",
                    now - Travel._pathIdleSince)
                Travel._pathIdleSince = nil
                pcall(function() Travel:ClearPath() end)
                return
            end
        end

        -- 2. IT IS NOWHERE NEAR US. Backstop for the case where something is
        --    walking (so guard 1 stays quiet) but the drawn corridor belongs to
        --    an older, distant trip. Measured against the FIRST waypoint, which
        --    is the one we would be heading to if this path were ours.
        local first = Travel._path and Travel._path[1]
        if first then
            local px, py, pz
            pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
            if px and first.x then
                local dx, dy, dz = px - first.x, py - first.y, (pz or 0) - (first.z or 0)
                if ((dx * dx + dy * dy + dz * dz) ^ 0.5) > (Travel.PATH_FAR_YD or 500) then
                    AA.Log:Debug("Travel", "clearing a stale corridor: its first node is %.0f yd away.",
                        (dx * dx + dy * dy + dz * dz) ^ 0.5)
                    Travel._pathIdleSince = nil
                    pcall(function() Travel:ClearPath() end)
                    return
                end
            end
        end
        -- PRUNE FIRST, AND CLEAR WHEN THE ROUTE RUNS OUT.
        --
        -- Travel:_arrive clears the overlay, but it only runs for a destination
        -- that has an `interact`. A plain route -- a city, a saved location,
        -- GoToPoint -- never reaches it, so the layer was never cleared and the
        -- finished path stayed on screen for the rest of the session (owner,
        -- 2026-08-06: "when a ground nav has completed its path, the draws do
        -- not get removed").
        --
        -- Draining the last waypoint is the one completion signal every route
        -- shares, so the clear belongs here rather than in each arrival path.
        local ok, remaining = pcall(function() return Travel:_pruneReached() end)
        if ok and not remaining then
            pcall(function() Travel:ClearPath() end)
            return
        end
        pcall(function() Travel:_drawPath() end)
    end)
    self._driver = driver
end

AA.Travel = Travel
return Travel
