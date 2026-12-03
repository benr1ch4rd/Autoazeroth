-- aa/systems/island_expeditions.lua -- AA.IslandExpeditions, the RUNTIME of the
-- Island Expeditions script.
--
-- docs/superpowers/specs/2026-10-25-island-expeditions-design.md
-- docs/superpowers/plans/2026-10-25-island-expeditions.md
--
-- The decisions live in aa/systems/island_logic.lua (pure, tested offline).
-- This file reads the client, drives one self-rescheduling tick (the
-- world_quests.lua shape: a generation counter that Stop() bumps), and acts.
--
-- === MEASURED 2026-10-25 (retail, live) ====================================
--
--   * Plain AcceptProposal() is BLOCKED (ADDON_ACTION_BLOCKED). It goes through
--     Unlock. So do C_PartyInfo.LeaveParty, GetVignettePosition (which errors
--     on a missing Vector2DMixin otherwise) and GetWorldPosFromMapPos.
--   * Rares are vignettes with atlas "Islands-AzeriteBoss" ("Powerful Foe"),
--     island-wide. The client lists enemies only to ~140-180 yd however far the
--     object filter is set, so vignettes are the only way to see a far rare.
--   * The map->world conversion gives no z; AANav's SnapGround supplies it.
--   * Unit reads can be SECRET: every read is pcall'd and laundered, and
--     nothing raw is ever formatted or compared.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function ObjectBoundingRadius(...)
    local f = (AA and AA.Native and AA.Native.ObjectBoundingRadius) or AA.Host.ObjectBoundingRadius
    return f(...)
end

local LOG = "Islands"

local IE = { _gen = 0, _running = false, _state = "idle" }
AA.IslandExpeditions = IE

local FLYNN_ID = 131290
local SHIP_ID, SHIP_GATE_ID = 286962, 303199   -- Kul'Tiran Frigate and its gangway gate
local FLYNN_POS = { x = 935.9, y = -466.0, z = 8.4 }
local GOSSIP_MYTHIC = 46783
local BORALUS_MAP, BORALUS_UIMAP = 1643, 1161
local ISLAND_DIFFICULTY = 40
local SCORE_WIDGET = 7
local DUBLOON_CURRENCY = 1710
local ATLAS_RARE = "Islands-AzeriteBoss"
local ATLAS_AZERITE = { ["Islands-AzeriteChest"] = true, ["Islands-MarkedArea"] = true }
local SCAN_YD = 800
local ENEMY_BOAT_ATLAS = { ["Islands-HordeBoat"] = true }   -- v1 is Alliance only
local ENEMY_BOAT_YD = 80
local FAR_RARE_YD = 200
local NEAR_PACK_YD = 80
local EXTRACTOR_ATLAS = { ["CrossedFlags"] = true }   -- "Deployable Azerite Extractor"
local LEDGE_DZ = 12
local DRUID_TRAVEL_MIN_YD = 20  -- shorter hops stay in Cat Form: two shifts cost more than the walk
local ATTACKER_YD = 25  -- an enemy fighting us this close is fought at once, not ridden away from
local LEDGE_HOLD_S = 120
local HARD_STUCK_S = 60
local AREA_STUCK_S = 20   -- in one L.AREA_R_YD area with no Azerite gained
local INTERACT_YD = 4      -- 3D yards from an object's edge that an interact reaches
local PICKUP_YD = 2        -- flat yards from a lootable's edge where we stop and interact (owner,
                           -- 2026-10-27: "within 2yds of the lootables, not right ontop of them")
local TICK = 0.25
local RARE_ARRIVE_YD = 2   -- ON the rare: like any red mob it only aggroes then (measured 2026-10-25:
                           -- stood 29 yd from Chief Engineer Zazzy, targeted, nobody in combat)
local LEG_ARRIVE_YD = 8
-- A hop shorter than this is not worth a mount: measured 2026-10-25, a remount
-- costs ~3-4 s (GCD fail, 1.5 s cast, new route) for 10-30 yd hops between
-- packs. Mount 14 yd/s vs Ghost Wolf ~9 yd/s instant -> break-even ~60 yd;
-- on foot (7 yd/s) it is ~35 yd.
local SHORT_HOP_WOLF_YD = 60
local SHORT_HOP_FOOT_YD = 35
local TOUCH_YD = 1.5       -- standing on a mob (they aggro only then)
local NAV_RETRY_S = 1.5    -- a failed move is asked again after this

local function L() return AA.IslandLogic end
local function now() return GetTime() end

-- ------------------------------------------------------------- safe reads
local function plain(v)
    local ok, u = pcall(AA.Unwrap, v)
    if ok then return u end
    return v
end

local function field(o, k)
    local ok, v = pcall(function() return o[k] end)
    if not ok then return nil end
    return plain(v)
end

local function num(v)
    v = plain(v)
    if AA.UnwrapNum then
        local ok, n = pcall(AA.UnwrapNum, v)
        if ok and type(n) == "number" then return n end
    end
    return type(v) == "number" and v or nil
end

local function objPos(o)
    local x, y, z
    pcall(function() x, y, z = o.position() end)
    x, y, z = num(x), num(y), num(z)
    if x and y then return x, y, z end
    return nil
end

local function objPtr(o)
    local p
    pcall(function() p = o.truePointer or o.pointer end)
    if p == nil or type(p) == "table" then return nil end
    return p
end

local function playerXYZ()
    local ok, x, y, z = pcall(AA.ObjectManager.GetPlayerPosition, AA.ObjectManager)
    if ok and num(x) and num(y) then return { x = num(x), y = num(y), z = num(z) or 0 } end
    return nil
end

local function dist(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

local function inCombat()
    local ok, v = pcall(UnitAffectingCombat, "player")
    if not ok then return nil end
    v = plain(v)
    if type(v) ~= "boolean" then return nil end
    return v
end

local function engagedCount()
    local n = 0
    pcall(function() for _ in pairs(AA.Threat:GetEngagedUnits() or {}) do n = n + 1 end end)
    return n
end

local function mounted()
    local ok, v = pcall(AA.IsMounted, "player")
    return ok and v == true
end

-- Summon a mount at most once per 3 s. The mounted read lags the summon (or
-- reads false outright), and a second summon while mounted SWAPS the mount
-- (owner, 2026-10-28: "it just mounted bruto, then as it got on, instantly
-- mounted mammoth"; measured: 3 summons in 3 s). Returns true when sent.
--
-- Which mount, and whether at all, is Settings > Travel (owner, 2026-10-28:
-- "if mounting is not enabled, no mounts and use the mounts added in the
-- settings there"): nav.use_mounts, then the picked ground mount, else the
-- picked flying one. Nothing picked = no mount, as Navigation does -- never a
-- random one.
local function pickedMounts()
    local ids = {}
    pcall(function()
        if AA.Config:Get("nav.use_mounts", true) == false then return end
        local travelForm = AA.Navigation and AA.Navigation.TRAVEL_FORM_MOUNT_ID
        for _, key in ipairs({ "nav.ground_mount_id", "nav.flying_mount_id" }) do
            local v = tonumber(AA.Config:Get(key))
            if v and v > 0 and v ~= travelForm then ids[#ids + 1] = v end
        end
    end)
    return ids
end

local function islandMountId() return pickedMounts()[1] end

-- Are we sat on something nobody picked? "Mounted" was all the farm ever asked,
-- so a mount we arrived on, or one anything else summoned (a repair yak, a
-- caravan brutosaur), was kept for the run. Only a plain false from the journal
-- on every picked mount says so: an unreadable flag is a question, and nothing
-- picked means anything will do. Returns false when it cannot tell.
local function onUnpickedMount()
    local ids = pickedMounts()
    if #ids == 0 then return false end
    for _, id in ipairs(ids) do
        local active
        pcall(function() active = plain((select(4, C_MountJournal.GetMountInfoByID(id)))) end)
        if active ~= false then return false end
    end
    return true
end

local function summonMount()
    local t = GetTime()
    if t - (AA.IslandExpeditions._mountSentAt or 0) < 3 then return false end
    local id = islandMountId()
    if not id then return false end
    -- MountById does not check the GCD or a cast, as Actions:Mount did before
    -- 1126c337. A summon on the last kill's GCD cannot start, yet counted as
    -- sent: a 2 s hold and a 3 s lockout stood still with no cast going. Not
    -- sending it leaves _tryMount retrying through the GCD, which is its job.
    local okV, can = pcall(function() return AA.Actions:_validate({ casting = true, gcd = true }) end)
    if okV and not can then return false end
    local ok, sent = pcall(function() return AA.Actions:MountById(id, "islands") end)
    if ok and sent then
        AA.IslandExpeditions._mountSentAt = t
        -- In the trace: "takes random mounts" is settled by reading this.
        local name
        pcall(function() name = plain((C_MountJournal.GetMountInfoByID(id))) end)
        AA.IslandExpeditions:_say("Summoning %s (mount id %d).", tostring(name), id)
        return true
    end
    return false
end

-- Somewhere a mount cannot be summoned: swimming or indoors. Each try there
-- stood still for 3 s and failed (measured 2026-10-27: 15 summons in 22 s
-- while swimming, 51 "Mount failed (indoors)" in a run and a half). A read
-- that fails is "can mount", so a broken read never stops the bot mounting.
local function noMountHere()
    local ok, v = pcall(function() return AA.IsSwimming("player") or IsIndoors() end)
    return (ok and v == true) or islandMountId() == nil
end

-- Turn toward what we are attacking (owner, 2026-10-25: "we need to ensure we
-- are facing enemies"). AA.Facing only turns toward something attacking us; a
-- passive mob we opened on, or a rare, can be behind us. Steering:FacePoint is
-- the bot's rate-limited turn and does nothing while a move owns the facing.
local function faceXY(x, y)
    if not (x and y) then return end
    pcall(function() AA.Steering:FacePoint(x, y) end)
end

local function unlock(fn, ...)
    local H = AA.Host
    if not (H and type(H.Unlock) == "function") or fn == nil then return false end
    local ok = pcall(H.Unlock, fn, ...)
    return ok
end

-- Auto-attack. The engine's protected StartAttack only exists when a rotation has
-- loaded the engine; Islands needs no rotation (nuke mode fights by itself), so
-- fall back to the plain client call through Unlock.
local function startAttack()
    local prot = AA.Engine and AA.Engine.protected
    if prot and type(prot.StartAttack) == "function" then
        if pcall(prot.StartAttack) then return true end
    end
    return unlock(StartAttack)
end

-- Red error text ("Locked", "You can't do that yet") right after an interact
-- means that object is not ours to open. Locked Sacks of Azerite carry no
-- readable flag (measured 2026-10-25: identical flags, lootable=true,
-- locked=false), so the error is the only tell (owner: "dont waste time on
-- locked objects").
IE._errFrame = IE._errFrame or CreateFrame("Frame")
IE._errFrame:UnregisterAllEvents()
IE._errFrame:RegisterEvent("UI_ERROR_MESSAGE")
IE._errFrame:SetScript("OnEvent", function(_, _, _, msg)
    IE._lastErr = { msg = tostring(msg), t = GetTime() }
    -- "You cannot attack that target": the mob reads hostile and attackable
    -- but the server refuses it (event NPCs, phased mobs). Measured
    -- 2026-10-29: 7 refusals in 15 min, one mob re-targeted for 17 s. It is
    -- dropped for the rest of the run.
    if tostring(msg):lower():find("cannot attack", 1, true) then
        pcall(function()
            local g = UnitGUID("target")
            local ok, plainG = pcall(AA.Unwrap, g)
            g = ok and plainG or g
            if type(g) == "string" then
                AA.IslandExpeditions._noAttack = AA.IslandExpeditions._noAttack or {}
                AA.IslandExpeditions._noAttack[g] = true
                pcall(AA.Host.Unlock, AA.Host.ClearTarget)
            end
        end)
    end
end)

-- ================================================================ READERS

function IE:ReadPlace()
    local out = { inIsland = false, inBoralus = false }
    local ok = pcall(function()
        local _, itype, diff, _, _, _, _, map = GetInstanceInfo()
        itype, diff, map = plain(itype), num(diff), num(map)
        local ui = num(C_Map.GetBestMapForUnit("player"))
        out.uiMap, out.map = ui, map
        out.inIsland = itype == "scenario" and diff == ISLAND_DIFFICULTY
        out.inBoralus = map == BORALUS_MAP and ui == BORALUS_UIMAP
    end)
    if not ok then return nil end
    return out
end

function IE:ReadScore()
    local ours, enemy, max
    pcall(function()
        local d = C_UIWidgetManager.GetDoubleStatusBarWidgetVisualizationInfo(SCORE_WIDGET)
        if d and num(d.shownState) ~= 0 then
            ours, enemy, max = num(d.leftBarValue), num(d.rightBarValue), num(d.leftBarMax)
        end
    end)
    return ours, enemy, max
end

-- Largest remaining start countdown, nil when none is shown.
function IE:ReadTimerLeft()
    local best
    pcall(function()
        local t = GetTime()
        for _, tm in ipairs(TimerTracker and TimerTracker.timerList or {}) do
            local e = num(tm.endTime)
            if e and tm:IsShown() then
                local left = e - t
                if not best or left > best then best = left end
            end
        end
    end)
    return best
end

-- Vignettes of the given atlas set -> { {guid, x, y, z, atlas} }, world coords.
-- z: AANav SnapGround, cached per guid (async); the player's z until it lands.
IE._zCache = {}
function IE:_vignettes(place, wantAtlas)
    local out = {}
    if not (place and place.uiMap) then return out end
    local me = playerXYZ()
    pcall(function()
        for _, g in ipairs(C_VignetteInfo.GetVignettes() or {}) do
            local v = C_VignetteInfo.GetVignetteInfo(g)
            local atlas = v and plain(v.atlasName)
            if type(atlas) == "string" and wantAtlas[atlas] then
                local guid = plain(v.objectGUID)
                local okP, mp = pcall(AA.Host.Unlock, C_VignetteInfo.GetVignettePosition, g, place.uiMap)
                if okP and type(mp) == "table" then
                    local okW, _cont, wp = pcall(AA.Host.Unlock, C_Map.GetWorldPosFromMapPos, place.uiMap, mp)
                    local wx, wy = okW and type(wp) == "table" and num(wp.x), okW and type(wp) == "table" and num(wp.y)
                    if wx and wy then
                        local key = tostring(guid or g)
                        local z = self._zCache[key]
                        if z == nil then
                            self._zCache[key] = false   -- requested
                            if AA.Nav and place.map then
                                pcall(AA.Nav.SnapGround, AA.Nav, place.map, { { x = wx, y = wy } }, function(res)
                                    local r = type(res) == "table" and res[1]
                                    if type(r) == "table" and tonumber(r.z) then IE._zCache[key] = tonumber(r.z) end
                                end)
                            end
                        end
                        out[#out + 1] = { guid = guid, key = key, atlas = atlas, x = wx, y = wy,
                                          z = (type(z) == "number" and z) or (me and me.z) or 0 }
                    end
                end
            end
        end
    end)
    return out
end

local RARE_SET = { [ATLAS_RARE] = true }
function IE:ReadRares(place) return self:_vignettes(place, RARE_SET) end
function IE:ReadAzeriteSpots(place)
    local spots = self:_vignettes(place, ATLAS_AZERITE)
    local g = {}
    for _, sp in ipairs(spots) do if sp.guid then g[sp.guid] = true end end
    self._markerGuids = g
    return spots
end

-- The live unit for a vignette guid, when it is within the client's range.
-- Ranged specs pull from casting range instead of walking onto the mob (owner,
-- 2026-10-27: "casters dont need to be right ontop of the targets, they can
-- cast from distance"). Targeting a hostile releases no-pull (Combat signal 3),
-- so the rotation opens on it. Spec id -> yards; a spec not listed is melee and
-- walks in as before.
local RANGED_SPECS = {
    [62] = 30, [63] = 30, [64] = 30,                 -- mage
    -- Druids open with Moonfire / Sunfire, 40 yd (owner, 2026-11-02: "we dont
    -- have to be at the enemies feet ... moonfire is 40yd range"). Guardian
    -- casts Moonfire in Bear Form; Feral (103) only with talent 155580,
    -- see castableFrom.
    [102] = 40, [104] = 40, [105] = 40,              -- balance, guardian, restoration druid
    [253] = 30, [254] = 30,                          -- beast mastery, marksmanship
    [256] = 30, [257] = 30, [258] = 30,              -- priest
    [262] = 30, [264] = 30,                          -- elemental, restoration shaman
    [265] = 30, [266] = 30, [267] = 30,              -- warlock
    [1467] = 20, [1468] = 20, [1473] = 20,           -- evoker (25 yd spells)
    [1480] = 25,                                     -- devourer demon hunter
}

-- Can we open on this unit from where we stand: a ranged spec, inside its
-- range, not a ledge above or below, and in sight. Any unreadable part is
-- "no", which walks in as a melee would -- never a cast into a wall.
local function castableFrom(me, unit)
    if not (me and unit) then return false end
    local r
    pcall(function()
        local spec = num(GetSpecializationInfo(GetSpecialization()))
        r = RANGED_SPECS[spec]
        -- Feral: Moonfire from Cat Form needs talent 155580; without
        -- it the cast drops Cat Form, so Feral walks in as a melee does.
        if spec == 103 and IsPlayerSpell(155580) then r = 40 end
    end)
    if not r then return false end
    local x, y, z = objPos(unit)
    if not x or dist(me, { x = x, y = y }) > r then return false end
    if math.abs((z or me.z) - me.z) > 12 then return false end
    return field(unit, "los") == true
end

function IE:FindUnitByGuid(guid)
    if not guid then return nil end
    for _, o in ipairs(AA.ObjectManager:List("units")) do
        if field(o, "guid") == guid then return o end
    end
    return nil
end

-- hostileOnly: red mobs only (reaction <= 3). Owner, 2026-10-25: "red mobs
-- will agro us if we stand exactly on them, yellow mobs (neutral) will not" --
-- touring a yellow one is wasted time. Unreadable reaction counts as red: a
-- pointless detour costs less than skipping a real pull.
function IE:ReadEnemies(hostileOnly)
    local out = {}
    local noAtk = self._noAttack or {}
    for _, o in ipairs(AA.ObjectManager:List("allEnemies")) do
        if field(o, "dead") ~= true and not noAtk[field(o, "guid") or ""] then
            local x, y, z = objPos(o)
            -- Below sea level is a swimmer (rays, puffers, fish): measured
            -- 2026-10-25, a "pack of 1" at z -2 had Steering jumping out of the
            -- sea on a loop. Not worth the water.
            -- Critters (a Sand Mouse at 78 HP, measured 2026-10-25) sit in the
            -- enemy list too; island mobs have tens of thousands.
            local hp = num(field(o, "health"))
            local react = num(field(o, "reaction"))
            if x and (z or 0) > -0.5 and (hp == nil or hp > 500)
               and not (hostileOnly and react and react > 3) then
                local cls = field(o, "classification")
                out[#out + 1] = { x = x, y = y, z = z or 0, ptr = objPtr(o), guid = field(o, "guid"),
                                  combat = field(o, "combat") == true,
                                  elite = cls == "elite" or cls == "rareelite",
                                  rare = cls == "rare" or cls == "rareelite", rareElite = cls == "rareelite" }
            end
        end
    end
    return out
end

-- Enemies really fighting us, nearest first: on AA.Threat's engaged list
-- (they target us), or in combat within 8 yd. A bare combat flag is not
-- enough -- island mobs leash and keep it up with nobody on us.
function IE:_foes(me)
    local engaged = {}
    for _, o in ipairs(AA.Threat:GetEngagedUnits() or {}) do
        local g = field(o, "guid")
        if g then engaged[g] = true end
    end
    local out = {}
    for _, e in ipairs(self:ReadEnemies()) do
        if e.ptr and me then
            e.d = dist(me, e)
            if (e.guid and engaged[e.guid]) or (e.combat and e.d <= 8) then out[#out + 1] = e end
        end
    end
    table.sort(out, function(a, b) return a.d < b.d end)
    return out
end

-- A pickup is a known Azerite object, or ANY object an Azerite minimap
-- marker points at (owner, 2026-10-25: "those chests you are pathing to, we
-- can right click them / interact with them"). Marker guids are refreshed
-- by ReadAzeriteSpots.
IE._markerGuids = {}
-- Azerite Energy (unit 135182): run through it for Azerite (owner,
-- 2026-10-25). Shaped as one-member packs, so the planner tours it like a mob.
local AZERITE_ENERGY_ID = 135182
function IE:ReadEnergy()
    local out = {}
    for _, o in ipairs(AA.ObjectManager:List("units")) do
        if num(field(o, "id")) == AZERITE_ENERGY_ID then
            local x, y, z = objPos(o)
            if x then
                local m = { x = x, y = y, z = z or 0 }
                out[#out + 1] = { x = x, y = y, z = z or 0, count = 1, members = { m }, energy = true,
                                  key = ("energy:%d:%d"):format(math.floor(x / 5), math.floor(y / 5)) }
            end
        end
    end
    return out
end

-- Azerite Fissures (unit 147068): stand in one and press the extra action
-- button, Heart of Azeroth (spell 285657, 5 yd) -- about 400 Azerite each
-- (owner, 2026-10-25; measured: 1,970 -> 2,638 and the fissure vanished).
local FISSURE_ID, FISSURE_SPELL = 147068, 285657
function IE:ReadFissures()
    local out = {}
    for _, o in ipairs(AA.ObjectManager:List("units")) do
        if num(field(o, "id")) == FISSURE_ID then
            local x, y, z = objPos(o)
            if x then out[#out + 1] = { x = x, y = y, z = z or 0, guid = field(o, "guid"),
                                        key = "fissure:" .. tostring(field(o, "guid")) } end
        end
    end
    return out
end

function IE:ReadPickups()
    local out, ids = {}, L().PICKUP_IDS
    for _, o in ipairs(AA.ObjectManager:List("objects")) do
        local id = num(field(o, "id"))
        local guid = field(o, "guid")
        -- Off on the Islands tab (Collect): not a pickup at all.
        if id and (ids[id] or (guid and self._markerGuids[guid])) and L().Wants(L().PICKUP_KIND[id]) then
            local x, y, z = objPos(o)
            -- Can we interact at all? `lootable` false = already emptied,
            -- `locked` true = not ours to open (owner, 2026-10-25: "always
            -- check, can i interact, am i in range to interact").
            local lootable, locked = field(o, "lootable"), field(o, "locked")
            if x and lootable ~= false and locked ~= true then
                local ptr = objPtr(o)
                local rad
                if ptr and ObjectBoundingRadius then
                    local okR, r = pcall(ObjectBoundingRadius, ptr)
                    rad = okR and num(r) or nil
                end
                -- ObjectBoundingRadius can read garbage for a gameobject
                -- (measured 2026-10-27: a Sack of Azerite at -6.1e36, two more
                -- at -5.5e-38), which put a sack we stood on "infinitely far".
                -- Anything outside 0..10 yd is unread, not a size.
                if rad and (rad ~= rad or rad < 0 or rad > 10) then rad = nil end
                out[#out + 1] = { id = id, x = x, y = y, z = z or 0, ptr = ptr, guid = guid, radius = rad or 0,
                                  marker = (guid and self._markerGuids[guid]) and true or nil }
            end
        end
    end
    return out
end

function IE:ReadDubloons()
    local q
    pcall(function()
        local c = C_CurrencyInfo.GetCurrencyInfo(DUBLOON_CURRENCY)
        q = c and num(c.quantity)
    end)
    return q
end

function IE:ReadProposal()
    local id
    pcall(function()
        local exists, pid = GetLFGProposal()
        if plain(exists) then id = num(pid) end
    end)
    return id
end

-- Reward bags in the bags -> list of {bag, slot}.
function IE:ReadRewardBags()
    local out, want = {}, {}
    for _, id in ipairs(L().REWARD_ITEMS) do want[id] = true end
    pcall(function()
        for bag = 0, 5 do
            local n = num(C_Container.GetContainerNumSlots(bag)) or 0
            for slot = 1, n do
                local id = num(C_Container.GetContainerItemID(bag, slot))
                if id and want[id] then out[#out + 1] = { bag = bag, slot = slot, id = id } end
            end
        end
    end)
    return out
end

-- ================================================================ CONTROL

-- Nuke mode (docs/superpowers/specs/2026-11-02-island-nuke-mode-design.md):
-- Islands fights by itself instead of borrowing the loaded rotation. On by
-- default; false runs the old hand-off unchanged.
local function nukeOn()
    if not AA.IslandNuke then return false end   -- module not loaded: the old path
    local ok, v = pcall(function() return AA.Config:Get("islands.nuke_mode", true) end)
    return not ok or v ~= false
end

local function syncGate()
    if AA.EngineBridge and AA.EngineBridge._syncGate then
        pcall(function() AA.EngineBridge:_syncGate() end)
    end
end

-- The hold is for riding PAST mobs, never for a fight already on us: it sets
-- AA.combatHold, which keeps the bridge's gate shut even after no-pull's own
-- supervisor sees the fight and lets go. Measured 2026-10-29: a rare and three
-- adds on us at 02:40:38, rotation gate shut until 02:40:44 (owner: "still
-- hesitating at rares"). `force` is the fissure channel only -- a cast there
-- breaks the channel, fight or not.
local function setHold(on, force)
    if on and not force and AA.SafeBool(false, UnitAffectingCombat, "player") then on = false end
    if on then
        AA.combatHold = "islands-pull"
        if AA.RotationControl then pcall(function() AA.RotationControl:Disable() end) end
        IE._held = true
    elseif IE._held then
        -- A nuke-mode run holds the rotation off for the WHOLE run (IE:Start);
        -- releasing the ride's hold hands back to that one, not to nobody.
        if AA.combatHold == "islands-pull" then AA.combatHold = IE._nukeHold and "islands-nuke" or nil end
        if AA.RotationControl then pcall(function() AA.RotationControl:Enable() end) end
        -- Open the bridge's gate now, not on its own 250 ms poll: the hold
        -- was cleared to fight, and every poll waited is time stood still.
        if AA.EngineBridge and AA.EngineBridge._syncGate then
            pcall(function() AA.EngineBridge:_syncGate() end)
        end
        IE._held = false
    end
end

-- Open a fight on the current target ourselves. Advanced rotations gate their
-- damage on the player already being in combat (an Elemental bundle: 87
-- `if not AA.player.combat then return` checks), so a target we picked that
-- has not aggroed was stood next to for 4-12 s, measured 2026-10-29 (owner:
-- "still hesitating at rares"). The game's own assisted-combat pick is the
-- spec's opener; once it lands we are in combat and the rotation takes over.
-- Out of combat only, and never mounted, casting or on the GCD.
local function openFight()
    if AA.SafeBool(false, UnitAffectingCombat, "player") then return end
    if AA.SafeBool(false, IsMounted) then return end
    if not (AA.Assist and AA.Actions) then return end
    local ok = AA.Actions:_validate({ dead = true, casting = true, gcd = true })
    if not ok then return end
    if not AA.SafeBool(false, UnitCanAttack, "player", "target") then return end
    if AA.SafeBool(true, UnitIsDeadOrGhost, "target") then return end
    -- Feral opens from Cat Form: off the mount it is in caster form, and the
    -- opener's caster Moonfire left it there for the fight (measured
    -- 2026-11-02: 6 caster Moonfires in 90 s, each right after a dismount).
    -- Cat Form is this tick's cast; the opener follows next tick.
    local formID, feral
    pcall(function() formID = num(GetShapeshiftFormID()) or 0 end)
    pcall(function() feral = select(2, GetSpecializationInfo(GetSpecialization())) == "Feral" end)
    if feral and formID ~= nil and formID ~= 1 then
        pcall(function() AA.Actions:UseSpell("Cat Form") end)
        return
    end
    -- Not GetNextCastSpell: out of combat it kept naming Stormkeeper (a buff,
    -- on its 60 s cooldown), so the "opener" never cast (measured 2026-10-29).
    -- The first spell of the spec's assisted rotation that hurts, is usable,
    -- is off cooldown and reaches the target.
    local ok2, list = pcall(C_AssistedCombat.GetRotationSpells)
    if not ok2 or type(list) ~= "table" then return end
    -- Instant spells first: a cast-time opener was walked off mid-cast
    -- ("Interrupted", 7 of 7 sampled stands, 2026-10-29). A cast-time spell
    -- only when no instant one is ready -- the tick holds still for it.
    local slow
    for _, id in ipairs(list) do
        local cd = 0
        pcall(function()
            local c = C_Spell.GetSpellCooldown(id)
            cd = (c and AA.UnwrapNum(c.duration)) or 0
        end)
        if cd <= 1.5
           and AA.SafeBool(false, C_Spell.IsSpellHarmful, id)
           and AA.SafeBool(false, C_Spell.IsSpellUsable, id)
           and AA.SafeBool(false, C_Spell.IsSpellInRange, id, "target") then
            local castMs
            pcall(function() local info = C_Spell.GetSpellInfo(id); castMs = info and AA.UnwrapNum(info.castTime) end)
            if castMs == 0 then AA.Assist:_cast(id) return end
            slow = slow or id
        end
    end
    if slow then AA.Assist:_cast(slow) end
end

-- An interact starts a gathering cast (Mining, Opening), which the GCD or a
-- cast in progress refuses with "Spell is not ready yet" -- and that error
-- dropped the object for the run (measured 2026-11-02, owner: "its running to
-- the items to mine too and not mining them"). So only interact when free.
local function canInteract()
    local ok = false
    pcall(function() ok = AA.Actions:_validate({ casting = true, gcd = true }) and true or false end)
    return ok
end

-- All three movers: Navigation:Stop alone left Steering walking its last
-- corridor, and that walk cancelled every mount cast (measured 2026-10-25:
-- "Summoned mount" every 8 s, never mounted).
local function stopMoving()
    if AA.Navigation then pcall(function() AA.Navigation:Stop() end) end
    if AA.Steering then pcall(function() AA.Steering:Stop() end) end
    if AA.ClickToMove then pcall(function() AA.ClickToMove:Stop() end) end
    IE._moving = nil
end

local function standingStill()
    local ok, sp = pcall(GetUnitSpeed, "player")
    sp = ok and num(sp) or nil
    return sp ~= nil and sp == 0
end

-- One MoveTo at a time; the callback only counts if it belongs to the current
-- request (a newer request or a Stop makes an old callback stale).
function IE:_moveTo(p, within, tag)
    self._moveSeq = (self._moveSeq or 0) + 1
    local seq = self._moveSeq
    self._moving = { x = p.x, y = p.y, z = p.z, tag = tag, at = now() }
    self._moveResult = nil
    pcall(function()
        AA.Navigation:MoveTo(p.x, p.y, p.z or 0, function(ok, why)
            if IE._moveSeq ~= seq then return end
            IE._moving = nil
            IE._moveResult = { ok = ok and true or false, why = why, tag = tag }
        end, nil, { owner = "travel", arriveWithin = within })
    end)
end

function IE:_say(fmt, ...)
    local msg = select("#", ...) > 0 and fmt:format(...) or fmt
    if msg ~= self._lastMsg then
        self._lastMsg = msg
        AA.Log:Info(LOG, "%s", msg)
    end
    if self.onUpdate then pcall(self.onUpdate) end
end

function IE:_setState(s)
    -- Per-run time per state, for the end-of-run summary (owner, 2026-10-25:
    -- islands must take under 10 minutes -- this says where the time goes).
    local run, t = self._run, now()
    -- Add only the time since the LAST call (this runs every tick).
    if run and run.stateTimes and self._state and self._stateTick then
        run.stateTimes[self._state] = (run.stateTimes[self._state] or 0) + (t - self._stateTick)
    end
    self._stateTick = t
    if self._state ~= s then
        self._state = s
        self._stateAt = now()
        AA.Log:Debug(LOG, "state -> %s", s)
        if self.onUpdate then pcall(self.onUpdate) end
    end
end

-- ================================================================ PUBLIC

function IE:IsRunning() return self._running end
function IE:State() return self._state end
function IE:LastMessage() return self._lastMsg end

function IE:Score()
    return self:ReadScore()
end

function IE:Stats()
    local s = self._stats or {}
    local st = L().Stats((s.won or 0) + (s.lost or 0) + (s.stuck or 0), s.startedAt, now(),
                         s.dubloonsStart, self:ReadDubloons())
    st.won, st.lost, st.stuck = s.won or 0, s.lost or 0, s.stuck or 0
    return st
end

-- May the bot pick this unit to attack on its own: a red (hostile) mob, not a
-- player, not a critter. Anything unreadable is no. A neutral that attacks us
-- is still fought: PvETargeting always takes engaged units first.
function IE.IsIslandTarget(u)
    local ok, yes = pcall(function()
        if u.player == true or u.dead == true then return false end
        if u.hostile ~= true then return false end
        local react = num(u.reaction)
        if not react or react > 3 then return false end           -- 4 neutral, 5+ friendly
        local hp = num(u.health)
        if hp and hp <= 500 then return false end                 -- critters (a Sand Mouse at 78)
        if tostring(u.creatureType):lower():find("critter") then return false end
        return true
    end)
    return ok and yes == true
end

function IE:Start()
    if self._running then return true end
    local faction
    pcall(function() faction = plain(UnitFactionGroup("player")) end)
    if faction ~= "Alliance" then
        self:_say("Island Expeditions v1 runs from Boralus (Alliance only).")
        return false, "alliance only"
    end
    self._gen = self._gen + 1
    local gen = self._gen
    self._running = true
    -- Nuke mode: the loaded rotation never runs during the run; IE:Stop
    -- clears this on every exit (stop button, leaving, outside, script stop).
    -- Another system's hold (the quest engine's death skip) is left alone.
    -- Decided ONCE here for the whole run (the fight state reads _nukeHold):
    -- a setting flipped mid-run applies at the next Start, so the hold and
    -- the fight path can never disagree.
    self._nukeHold = nil
    if nukeOn() and (AA.combatHold == nil or AA.combatHold == "islands-pull") then
        self._nukeHold = true
        AA.combatHold = "islands-nuke"
        syncGate()
    end
    self._stats = { won = 0, lost = 0, stuck = 0, startedAt = now(), dubloonsStart = self:ReadDubloons() }
    self._scanWas = AA.ObjectManager:ScanDistance()
    AA.ObjectManager:SetScanDistance(SCAN_YD)
    -- Engage what is near, not only what attacks: mobs this far below us do
    -- not aggro, and the default "DontEngage" left a full-health Mudsnout
    -- Gorer at 10 yd untouched (measured 2026-10-25). PvETargeting already
    -- stands down while AA.combatHold is set, i.e. while we ride.
    -- Red mobs and rares only (owner, 2026-11-02: "its also attacking critters,
    -- yello neutral mobs, only attack aggresive (red) mobs and rares").
    -- AttackEverything took anything UnitCanAttack allows, neutrals and
    -- critters included; Objective takes only what islandTarget says yes to.
    if AA.PvETargeting then
        pcall(function()
            self._pvetWas = AA.PvETargeting:GetMode()
            self._pvetPredWas = AA.PvETargeting._predicate
            AA.PvETargeting:SetObjectivePredicate(IE.IsIslandTarget)
            AA.PvETargeting:SetMode("Objective")
        end)
    end
    self._run = nil
    self._travel = nil
    self._skip = {}
    self:_say("Started.")
    self:_setState("starting")
    self:_scheduleTick(gen)
    if self._watchdog then self._watchdog:Cancel() end
    self._watchdog = C_Timer.NewTicker(2, function()
        if not self._running or self._gen ~= gen then return end
        if GetTime() - (self._lastTickAt or 0) > 3 then
            pcall(function() AA.Log:Warn(LOG, "tick chain stalled; restarting it") end)
            self:_scheduleTick(gen)
        end
    end)
    return true
end

function IE:Stop(reason)
    local was = self._running
    self._gen = self._gen + 1
    self._running = false
    -- First, so nothing below can leave the rotation held in every other mode.
    self._nukeHold = nil
    if AA.combatHold == "islands-nuke" then
        AA.combatHold = nil
        syncGate()
    end
    if self._watchdog then self._watchdog:Cancel() self._watchdog = nil end
    if AA.Engine then AA.Engine.islandRun = nil end
    stopMoving()
    setHold(false)
    if self._scanWas then
        pcall(function() AA.ObjectManager:SetScanDistance(self._scanWas) end)
        self._scanWas = nil
    end
    if self._pvetWas and AA.PvETargeting then
        pcall(function()
            AA.PvETargeting:SetObjectivePredicate(self._pvetPredWas)
            AA.PvETargeting:SetMode(self._pvetWas)
        end)
        self._pvetWas, self._pvetPredWas = nil, nil
    end
    self:_setState("idle")
    if was then self:_say("Stopped%s", reason and (": " .. tostring(reason)) or ".") end
end

-- The next tick is scheduled BEFORE this one runs, and even the error report
-- is protected: measured 2026-10-25, the chain died silently mid-fight (no
-- tick for 160 s, still "running") -- most likely the error log itself threw
-- on a secret value. A watchdog (Start) restarts a chain that stalls anyway.
function IE:_scheduleTick(gen)
    C_Timer.After(TICK, function()
        if self._gen ~= gen or not self._running then return end
        self:_scheduleTick(gen)
        self._lastTickAt = GetTime()
        local ok, err = pcall(function() self:_tick(gen) end)
        if not ok then pcall(function() AA.Log:Error(LOG, "tick error: %s", tostring(err)) end) end
    end)
end

-- Mount standing still, retrying through the GCD. Returns true while the
-- mount is still being attempted (caller must not move). Measured
-- 2026-10-25: "Mount failed (on_gcd)" then 3 s standing and a walk on foot --
-- the owner's "slowly edging forward".
function IE:_tryMount(run, t)
    if not islandMountId() then return false end     -- mounts off / none picked
    run.mountStartAt = run.mountStartAt or t
    if t - run.mountStartAt > 3 then                 -- give up for a while: walk
        run.mountStartAt, run.nextMountAt = nil, t + 6
        return false
    end
    local casting = false
    pcall(function() casting = UnitCastingInfo("player") ~= nil end)
    if casting then return true end                   -- the mount cast is going
    stopMoving()
    if not standingStill() then return true end
    if t - (run.mountTryAt or 0) >= 0.3 then
        run.mountTryAt = t
        summonMount()
    end
    return true
end

-- A spot we wedged on becomes a learned blocker circle (AA.Blocked "spot")
-- that every later route request carries -- it is never sent while we stand
-- inside it, so the way out is not blocked. Measured 2026-10-25: the unstuck
-- step freed us 15 yd at Jorundall (14125, 11725) and Molten Cay
-- (1300, 1604), and the next route walked straight back in, four times each,
-- until the run was lost. Learned circles persist, so the next run on the
-- same island already routes round it.
local WEDGE_R_YD = 6

-- Dead spots: places targets keep failing at, by map and position, so the
-- next target there is skipped up front. Keyed by position, not by object:
-- every run spawns new guids at the same unreachable rock (measured
-- 2026-10-28, Crestfall (1413, -562): a give-up or a wedge on every run, a
-- reload re-trying it at once). Two strikes within DEAD_R_YD make a spot dead;
-- a wedge counts double. SAVED in config (islands.dead_spots.<map>), so a
-- crash or reload keeps them (measured 2026-10-28: the 01:09 crash wiped them
-- and the bot wedged on the same Crestfall rock at 01:56).
local DEAD_R_YD = 8
function IE:_mapId()
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    return map
end
function IE:_deadList(map)
    AA._islandDeadSpots = AA._islandDeadSpots or {}
    local list = AA._islandDeadSpots[map]
    if not list then
        list = {}
        pcall(function()
            local saved = AA.Config:Get("islands.dead_spots." .. tostring(map))
            if type(saved) == "table" then
                for _, d in ipairs(saved) do
                    if tonumber(d.x) and tonumber(d.y) then
                        list[#list + 1] = { x = tonumber(d.x), y = tonumber(d.y), n = tonumber(d.n) or 1 }
                    end
                end
            end
        end)
        AA._islandDeadSpots[map] = list
    end
    return list
end
function IE:_strikeSpot(p, weight)
    local map = self:_mapId()
    if not (map and p and p.x) then return end
    local list, hit = self:_deadList(map), false
    for _, d in ipairs(list) do
        if dist(d, p) <= DEAD_R_YD then d.n = d.n + (weight or 1) hit = true break end
    end
    if not hit then
        list[#list + 1] = { x = math.floor(p.x * 10 + 0.5) / 10, y = math.floor(p.y * 10 + 0.5) / 10, n = weight or 1 }
    end
    pcall(function() AA.Config:Set("islands.dead_spots." .. tostring(map), list) end)
end
function IE:_deadSpot(p)
    local map = self:_mapId()
    if not (map and p and p.x) then return false end
    for _, d in ipairs(self:_deadList(map)) do
        if d.n >= 2 and dist(d, p) <= DEAD_R_YD then return true end
    end
    return false
end

-- Hot spots: where targets were found, by island, SAVED like dead spots
-- (islands.hot_spots.<map>). "Nothing worth Azerite in sight" used to WAIT --
-- measured 2026-10-29, Skittering Hollow: 1m41s of a 12m15s run stood in
-- "planning" -- while the rest of the island sat outside the client's view.
-- With nothing in sight we ride to the nearest hot spot we have not been near
-- this run, and new targets come into view on the way. C_Map's map->world
-- conversion is not usable here (Vector2DMixin is missing under the
-- unlocker), so the island is learned from what we find, not from its map.
local HOT_R_YD, HOT_MAX, EXPLORE_SEEN_YD = 30, 80, 50
function IE:_hotList(map)
    AA._islandHotSpots = AA._islandHotSpots or {}
    local list = AA._islandHotSpots[map]
    if not list then
        list = {}
        pcall(function()
            local saved = AA.Config:Get("islands.hot_spots." .. tostring(map))
            if type(saved) == "table" then
                for _, d in ipairs(saved) do
                    if tonumber(d.x) and tonumber(d.y) then
                        list[#list + 1] = { x = tonumber(d.x), y = tonumber(d.y), z = tonumber(d.z) or 0 }
                    end
                end
            end
        end)
        AA._islandHotSpots[map] = list
    end
    return list
end
function IE:_noteHot(p)
    local map = self:_mapId()
    if not (map and p and p.x) then return end
    local list = self:_hotList(map)
    for _, d in ipairs(list) do if dist(d, p) <= HOT_R_YD then return end end
    if #list >= HOT_MAX then table.remove(list, 1) end
    list[#list + 1] = { x = math.floor(p.x + 0.5), y = math.floor(p.y + 0.5), z = math.floor((p.z or 0) + 0.5) }
    pcall(function() AA.Config:Set("islands.hot_spots." .. tostring(map), list) end)
end
-- Breadcrumbs of ground we really walked, for retracing. The trail is only the
-- last 60 (about 300 yd), so what we have SEEN is kept apart from it: reading
-- that off the crumbs forgot a spot once we rode 300 yd on, and exploring then
-- led back to it.
function IE:_noteCrumb(run, me, t)
    run.crumbs = run.crumbs or {}
    run.crumbs[#run.crumbs + 1] = { x = me.x, y = me.y, z = me.z, t = t }
    if #run.crumbs > 60 then table.remove(run.crumbs, 1) end
    local map = self:_mapId()
    if not map then return end
    run.seenHot = run.seenHot or {}
    for _, h in ipairs(self:_hotList(map)) do
        if dist(me, h) <= EXPLORE_SEEN_YD then run.seenHot[h.x .. ":" .. h.y] = true end
    end
end

-- The nearest hot spot this run has not come within EXPLORE_SEEN_YD of, and not
-- a dead spot. Nil when every one is visited.
function IE:_exploreSpot(me, run)
    local map = self:_mapId()
    if not map then return nil end
    local best, bd
    for _, h in ipairs(self:_hotList(map)) do
        local seen = dist(me, h) <= EXPLORE_SEEN_YD or (run.seenHot and run.seenHot[h.x .. ":" .. h.y])
        if not seen and not self:_deadSpot(h)
           and (self._skip["explore:" .. h.x .. ":" .. h.y] or 0) < now() then
            local d = dist(me, h)
            if not bd or d < bd then best, bd = h, d end
        end
    end
    return best
end

function IE:_noteWedge(me)
    local B = AA.Blocked
    if not (B and B.NoteObject and me) then return end
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    if not map then return end
    -- Blocked sizes a circle from how far from its centre we were pinned.
    local pin = WEDGE_R_YD - (B.OBJ_R_PAD or 0.8)
    pcall(function()
        B:NoteObject({ map = map, x = me.x, y = me.y, z = me.z, px = me.x + pin, py = me.y,
                       id = "spot", spot = true, name = "island wedge" })
    end)
    self:_say("Wedged at (%.0f, %.0f); routes keep clear of it from now on.", me.x, me.y)
end

-- Tells AA.StuckUpload. Never allowed to matter.
function IE:_tellStuck(me, run, trigger, rung, outcome)
    local SU = AA.StuckUpload
    if not (SU and SU.Capture) then return end
    pcall(SU.Capture, SU, trigger, { px = me.x, py = me.y, pz = me.z, rung = rung, outcome = outcome,
        target = run and type(run.target) == "table" and run.target.name or nil })
end

-- ================================================================ THE TICK

function IE:_tick(gen)
    if AA.paused then return end
    local place = self:ReadPlace()
    if not place then return end
    local t = now()
    -- The engine's auto-repair summons its own mount; not inside a run.
    if AA.Engine then AA.Engine.islandRun = place.inIsland or nil end

    -- A run's bookkeeping starts the first tick we are inside it.
    if place.inIsland then
        if not self._run then
            self._run = { enteredAt = t, lastScore = 0, lastRiseAt = t, sub = "plan", stateTimes = {} }
            self._travel = nil
            self._zCache = {}
            self._skip = {}
            self._noAttack = {}
        end
    elseif self._run and not self._run.left then
        -- Out of the island without having left on purpose (disconnect, kicked).
        self._run = nil
    end

    -- A leftover leave-confirmation outside an island is ours to close.
    if not place.inIsland or (self._run and not self._run.left) then
        pcall(function()
            if StaticPopup_Visible and StaticPopup_Visible("CONFIRM_LEAVE_INSTANCE_PARTY") then
                StaticPopup_Hide("CONFIRM_LEAVE_INSTANCE_PARTY")
            end
        end)
    end

    local ours, enemy, max = self:ReadScore()
    local run = self._run
    if run and place.inIsland and ours then
        if ours > (run.lastScore or 0) then run.lastScore, run.lastRiseAt, run.lastGainAt = ours, t, t end
        -- The stuck clock only runs OUT of combat: a long fight with the enemy
        -- team's champions earns no Azerite but is not stuck (measured
        -- 2026-10-25: 3 min on Mooncaller Mozo'kas, the run was left at 3,892).
        if run.lastRiseAt and inCombat() then
            run.lastRiseAt = run.lastRiseAt + (t - (run.lastTickAt or t))
        end
        run.lastTickAt = t
    end

    local timerLeft = self:ReadTimerLeft()
    -- The countdown frame appears a moment after the zone-in; until it has had
    -- 5 s to show, a fresh run at 0 Azerite is still "countdown".
    if place.inIsland and run and not timerLeft and (ours or 0) == 0 and t - run.enteredAt < 5 then
        timerLeft = 1
    end

    local phase, reason = L().Phase({
        inIsland = place.inIsland, inBoralus = place.inBoralus,
        score = ours, enemy = enemy, max = max, timerLeft = timerLeft,
        lastRiseAt = run and run.lastRiseAt, now = t,
    })

    if run and run.left and place.inIsland then
        self:_tickLeave(run.leaveReason, t)
        return
    end
    if phase == "travel" then
        if run and run.left then self._run = nil end
        self:_tickBoralus(place, t)
    elseif phase == "countdown" then
        self:_setState("countdown")
        -- Mount on the boat while the timer runs: ready to go at zero (owner).
        if run and not mounted() and inCombat() == false and (timerLeft or 0) > 2 then
            run.nextMountAt = nil
            self:_tryMount(run, t)
        end
    elseif phase == "wait" then
        self:_setState("waiting")
    elseif phase == "farm" then
        -- The stuck clock starts when farming does, not at the zone-in (the
        -- boat countdown is a minute of no Azerite by design).
        if not run.farmStartedAt then run.farmStartedAt, run.lastRiseAt = t, t end
        -- HARD stuck: not 5 yd of movement in 45 s while farming (fights and
        -- fissures excepted) -- leave the instance and start a fresh run
        -- (owner, 2026-10-25: "if it gets hard stuck in island expos just
        -- leave instance"), never a hearthstone.
        local me = playerXYZ()
        if me then
            local SU = AA.StuckUpload
            if SU and SU.Sample then pcall(SU.Sample, SU, me.x, me.y, me.z) end
            local busy = run.sub == "fight" or run.sub == "fissure" or run.sub == "extractor" or run.sub == "loot"
            -- Moving, but going nowhere: see L.AreaClock. Past AREA_STUCK_S it
            -- runs the same ladder as the 5 yd clock, shifted so the first try
            -- lands at AREA_STUCK_S (owner, 2026-11-01: out by 60 s, not 95).
            run.area = run.area or {}
            local gained = run.lastGainAt ~= run.areaGainAt
            run.areaGainAt = run.lastGainAt
            local areaFor = L().AreaClock(run.area, me.x, me.y, t, busy or inCombat() or gained)
            if not run.posAt or dist(me, run.posAnchor) > 5 then
                run.posAt, run.posAnchor = t, { x = me.x, y = me.y }
                if areaFor < AREA_STUCK_S then run.unstuckTries = 0 end
                self:_noteCrumb(run, me, t)
            end
            if busy then run.posAt = t end
            -- Try to free ourselves first: leaving forfeits the run, and one
            -- left at 10,218 / 12,000 (measured 2026-10-25). At 20 s and 40 s:
            -- jump and walk 12 yd straight in a fresh direction, then re-plan.
            local stuckFor = math.max(t - run.posAt, areaFor)
            local tries = run.unstuckTries or 0
            if (stuckFor > AREA_STUCK_S and tries == 0) or (stuckFor > 2 * AREA_STUCK_S and tries == 1) then
                run.unstuckTries = tries + 1
                stopMoving()
                self:_noteWedge(me)
                self:_tellStuck(me, run, areaFor >= AREA_STUCK_S and "island area clock" or "island 5 yd clock",
                    ("island free try %d"):format(tries + 1))
                if run.target then self:_strikeSpot(run.target, 2) end
                -- First: retrace to where we stood ~20 s ago (ground we know we
                -- walked). Measured 2026-10-25: a random 12 yd step moved a
                -- wedged character 2 yd at Crestfall (1223, -485).
                local back
                for i = #(run.crumbs or {}), 1, -1 do
                    local c = run.crumbs[i]
                    if t - c.t >= 15 and dist(me, c) >= 15 then back = c break end
                end
                if tries == 0 and back then
                    self:_moveTo(back, 3, "retrace")
                else
                    local ang = math.random() * 2 * math.pi
                    local tx, ty = me.x + math.cos(ang) * 12, me.y + math.sin(ang) * 12
                    pcall(function() AA.Host.Unlock(AA.Host.JumpOrAscendStart) end)
                    pcall(function() AA.ClickToMove:To(tx, ty, me.z) end)
                end
                self:_say("Stuck %d s; trying to free myself (%d/2).", math.floor(stuckFor), tries + 1)
                run.sub, run.unstuckAt = "unstuck", t
                return
            end
            if stuckFor > HARD_STUCK_S then
                self:_say("Hard stuck for %d s; leaving the island.", HARD_STUCK_S)
                self:_tellStuck(me, run, areaFor >= AREA_STUCK_S and "island area clock" or "island 5 yd clock",
                    "island hard stuck", "left the island")
                self:_tickLeave("stuck", t)
                return
            end
        end
        self:_tickFarm(place, t)
    elseif phase == "leave" then
        self:_tickLeave(reason, t)
    elseif phase == "outside" then
        -- A zone-in reads as neither place for a few seconds (measured
        -- 2026-10-25: accept -> Crestfall stopped here mid-load). Only give up
        -- when it lasts.
        self._outsideAt = self._outsideAt or t
        self:_setState("waiting")
        if t - self._outsideAt > 15 then
            self._outsideAt = nil
            self:Stop("Go to Boralus (Flynn Fairwind) to start.")
        end
    end
    if phase ~= "outside" then self._outsideAt = nil end
end

-- ------------------------------------------------------------- Boralus
function IE:_tickBoralus(place, t)
    local tr = self._travel
    if not tr then
        tr = { sub = "bags", at = t }
        self._travel = tr
    end
    setHold(false)

    if tr.sub == "bags" then
        self:_setState("opening rewards")
        if inCombat() ~= false then return end
        if t - (tr.lastUse or 0) < 1.5 then return end
        local bags = self:ReadRewardBags()
        if #bags == 0 or (tr.uses or 0) > 30 then
            tr.sub, tr.at = "walk", t
            return
        end
        local b = bags[1]
        unlock(C_Container.UseContainerItem, b.bag, b.slot)
        tr.lastUse, tr.uses = t, (tr.uses or 0) + 1
        return
    end

    local me = playerXYZ()
    if tr.sub == "walk" then
        self:_setState("walking to Flynn")
        if me and dist(me, FLYNN_POS) <= 5 then
            stopMoving()
            tr.sub, tr.at = "talk", t
            return
        end
        if not self._moving and (not self._moveResult or t - tr.at > 2) then
            tr.at = t
            self:_moveTo(FLYNN_POS, 3, "flynn")
        end
        return
    end

    if tr.sub == "talk" then
        self:_setState("talking to Flynn")
        if t - (tr.lastTalk or 0) < 3 then
            local has = false
            pcall(function()
                for _, o in ipairs(C_GossipInfo.GetOptions() or {}) do
                    if num(o.gossipOptionID) == GOSSIP_MYTHIC then has = true end
                end
            end)
            if has then
                pcall(C_GossipInfo.SelectOption, GOSSIP_MYTHIC)
                tr.sub, tr.at = "proposal", t
            end
            return
        end
        local flynn = AA.ObjectManager:NearestById("units", FLYNN_ID)
        local ptr = flynn and objPtr(flynn)
        if not ptr then
            tr.sub, tr.at = "walk", t
            return
        end
        pcall(AA.Host.Unlock, AA.Host.ObjectInteract, ptr)
        tr.lastTalk = t
        return
    end

    if tr.sub == "proposal" then
        self:_setState("accepting")
        local id = self:ReadProposal()
        if id and L().ShouldAccept(id) then
            if t - (tr.lastAccept or 0) > 2 then
                unlock(AA.Host.AcceptProposal)
                tr.lastAccept = t
            end
            return
        end
        if t - tr.at > 15 then tr.sub, tr.at = "talk", t end   -- no popup: ask again
    end
end

-- ------------------------------------------------------------- leaving
function IE:_tickLeave(reason, t)
    local run = self._run
    if not run then return end
    self:_setState("leaving")
    if not run.left then
        stopMoving()
        setHold(false)
        run.left, run.leftAt, run.leaveReason = true, t, reason
        local s = self._stats
        s[reason] = (s[reason] or 0) + 1
        local parts = {}
        for k, v in pairs(run.stateTimes or {}) do parts[#parts + 1] = { k, v } end
        table.sort(parts, function(a, b) return a[2] > b[2] end)
        -- Minutes and seconds, "4m05s" (owner, 2026-10-27).
        local function mmss(sec)
            sec = math.floor(sec or 0)
            return ("%dm%02ds"):format(math.floor(sec / 60), sec % 60)
        end
        local txt = {}
        for i = 1, math.min(6, #parts) do txt[#txt + 1] = ("%s %s"):format(parts[i][1], mmss(parts[i][2])) end
        local total, farm = mmss(t - run.enteredAt), mmss(t - (run.farmStartedAt or run.enteredAt))
        -- Which island: run times vary 3-14 min by island, and a stuck run
        -- is a nav fault on ONE island -- without the name the summaries
        -- could not be told apart (2026-10-29).
        local isle
        pcall(function() local n, _, _, _, _, _, _, id = GetInstanceInfo(); isle = tostring(n) .. " #" .. tostring(id) end)
        self:_say("Run %s at %s in %s (farm %s) on %s: %s", tostring(reason), tostring(run.lastScore), total, farm,
            tostring(isle), table.concat(txt, ", "))
    end
    -- A WIN waits for the end screen before leaving: the rewards (the Sack of
    -- Plunder with the dubloons) are handed out when the scenario completes,
    -- a few seconds AFTER the bar reads 12,000. Measured 2026-10-25: two wins
    -- left on the instant, no reward bag either time (dubloons 32 -> 33),
    -- while the owner's manual run, left from the end screen, got the sack.
    if run.leaveReason == "won" then
        local pose = false
        pcall(function() pose = IslandsPartyPoseFrame and IslandsPartyPoseFrame:IsShown() and true or false end)
        if pose and not run.poseAt then run.poseAt = t end
        if not (run.poseAt and t - run.poseAt >= 2) and t - run.leftAt < 25 then return end
    end
    -- ONE leave call; retry only if still here 15 s later. A retry every 5 s
    -- landed during the load-out and left a "leave instance group?" popup
    -- (CONFIRM_LEAVE_INSTANCE_PARTY) waiting in the next instance (owner,
    -- 2026-10-25).
    if t - (run.lastLeave or 0) > 15 then
        unlock(C_PartyInfo.LeaveParty)
        run.lastLeave = t
    end
end

-- ------------------------------------------------------------- nuke mode
-- docs/superpowers/specs/2026-11-02-island-nuke-mode-design.md. AA.IslandNuke
-- (aa/systems/island_nuke.lua) decides; this reads the client and acts. The
-- character stands still ONLY for a cast bar: instants go off on the move, a
-- cast-time spell stops us for its bar, nothing castable walks in and
-- auto-attacks.
local NUKE_REACH_YD = 30    -- a spec not in RANGED_SPECS: unengaged mobs this close are "on the way"
local NUKE_IGNORE_S = 20    -- a target that took no damage is left alone this long
local NUKE_KILL_PCT = 0.1   -- a target last read at or below this share of health that leaves the list died
local NUKE_PASSIVE_S = 10   -- out of combat, unengaged mobs are opened on this long (the old cap)
local NUKE_BAD_S = 5        -- a cast-time spell that showed no cast bar is skipped this long
local NUKE_STILL_S = 0.5    -- longest wait for the stop before a cast-time spell

local function specId()
    local id
    pcall(function() id = num(GetSpecializationInfo(GetSpecialization())) end)
    return id
end

-- The spec's table spells plus racials; a spec the table does not know (or
-- no spec read yet: login, respec) falls back to the assisted-combat list.
local function nukeSpells(spec)
    local race
    pcall(function() race = plain((select(2, UnitRace("player")))) end)
    local ids = AA.IslandNuke.Candidates(spec, type(race) == "string" and race or nil, AA.IslandNukeSpells)
    if #ids == 0 then
        pcall(function()
            for _, id in ipairs(C_AssistedCombat.GetRotationSpells() or {}) do
                id = num(id)
                if id then ids[#ids + 1] = id end
            end
        end)
    end
    return ids
end

-- Live spell checks for AA.IslandNuke.PickSpell. Unreadable = nil / false.
local function cspell(k) return C_Spell and C_Spell[k] end
local NUKE_PROBE = {
    known = function(id) return AA.SafeBool(false, IsPlayerSpell, id) end,
    -- Seconds LEFT (startTime 0 = ready), not the duration: a long cooldown
    -- about to come back is as good as ready.
    cooldown = function(id)
        local left
        pcall(function()
            local c = C_Spell.GetSpellCooldown(id)
            local start, dur = num(c and c.startTime), num(c and c.duration)
            if start and dur then
                left = (start > 0 and dur > 0) and math.max(0, start + dur - GetTime()) or 0
            else
                left = dur
            end
        end)
        return left
    end,
    castMs = function(id)
        local ms
        pcall(function() local info = C_Spell.GetSpellInfo(id); ms = num(info and info.castTime) end)
        return ms
    end,
    harmful = function(id) return AA.SafeBool(false, cspell("IsSpellHarmful"), id) end,
    usable = function(id) return AA.SafeBool(false, cspell("IsSpellUsable"), id) end,
    inRange = function(id) return AA.SafeBool(false, cspell("IsSpellInRange"), id, "target") end,
}

-- Walk onto the target: one MoveTo, asked again only when it has moved.
function IE:_nukeClose(me, tgt)
    if dist(me, tgt) <= 2 then return end
    local mv = self._moving
    if not mv or mv.tag ~= "close" or math.abs(mv.x - tgt.x) > 3 or math.abs(mv.y - tgt.y) > 3 then
        self:_moveTo({ x = tgt.x, y = tgt.y, z = tgt.z }, 2, "close")
    end
end

-- The enemy list with `engaged` marked: on AA.Threat's list, or in combat
-- within 8 yd (as IE:_foes). Returns every listed enemy with a pointer, and
-- the set of guids listed at all.
function IE:_nukeEnemies(me)
    local engaged = {}
    pcall(function()
        for _, o in ipairs(AA.Threat:GetEngagedUnits() or {}) do
            local g = field(o, "guid")
            if g then engaged[g] = true end
        end
    end)
    local list, present = {}, {}
    for _, e in ipairs(self:ReadEnemies()) do
        if e.guid ~= nil then present[e.guid] = true end
        if e.ptr then
            e.engaged = (e.guid ~= nil and engaged[e.guid]) or (e.combat and dist(me, e) <= 8) or false
            list[#list + 1] = e
        end
    end
    return list, present
end

-- Make `target` the game's target (its range check reads "target"); at most
-- once a second for the same unit while the guid does not read back.
function IE:_nukeTarget(target, t, attack)
    local run = self._run
    local cur
    pcall(function() cur = plain(UnitGUID("target")) end)
    if target.guid ~= nil and cur == target.guid then return end
    if run.nukeTgtPtr == target.ptr and t - (run.nukeTargetAt or 0) <= 1 then return end
    run.nukeTgtPtr, run.nukeTargetAt = target.ptr, t
    pcall(AA.Host.Unlock, AA.Host.TargetUnit, target.ptr)
    if attack then startAttack() end
end

-- Remember when we last cast on `guid`, so the next cast goes to another enemy.
local function noteHit(run, guid, t)
    if guid == nil then return end
    local hit = run.nukeHit
    if not hit then hit = {}; run.nukeHit = hit end
    local n = 0
    for _ in pairs(hit) do n = n + 1 end
    if n > 64 then for g in pairs(hit) do hit[g] = nil end end
    hit[guid] = t
end

-- The castable candidates now: table/assisted list minus spells benched for
-- showing no cast bar; `instantOnly` keeps only castTime 0 (the ride).
local function nukeIds(run, spec, t, instantOnly)
    local ids = {}
    for _, id in ipairs(nukeSpells(spec)) do
        if not ((run.nukeBad[id] or 0) > t) and (not instantOnly or NUKE_PROBE.castMs(id) == 0) then
            ids[#ids + 1] = id
        end
    end
    return ids
end

local function playerCasting()
    local casting = false
    pcall(function() casting = UnitCastingInfo("player") ~= nil or UnitChannelInfo("player") ~= nil end)
    return casting
end

local function onGcd()
    local okV, can = pcall(function() return AA.Actions:_validate({ casting = true, gcd = true }) end)
    return okV and can == false
end

-- A rare that took no damage (immune, out of sight) is benched as a TARGET
-- too, or the plan picks it again at 0 yd and the fight restarts on it.
function IE:_nukeBenchRare(guid, t)
    local run = self._run
    local rt = run.targetIsRare and run.target
    if rt and guid ~= nil and rt.guid == guid and rt.key then
        self._skip[rt.key] = t + 120
        self:_say("Rare is taking no damage; skipping it for 120 s.")
    end
end

-- Nuke mode while RIDING on foot: never stops the ride. Something engaged
-- on us (or the pack mob this leg walks onto) gets an instant on the move.
-- Mounted: nothing (the fight state dismounts for an engaged enemy).
function IE:_nukeRideStrike(me, t, legGuid)
    local run, N = self._run, AA.IslandNuke
    if not N or mounted() or playerCasting() then return end
    run.nukeIgnore, run.nukeBad, run.nukeHit = run.nukeIgnore or {}, run.nukeBad or {}, run.nukeHit or {}
    local list = self:_nukeEnemies(me)
    local pool = {}
    for _, e in ipairs(list) do
        if e.engaged or (legGuid ~= nil and e.guid == legGuid) then pool[#pool + 1] = e end
    end
    if #pool == 0 then return end
    local spec = specId()
    local target = N.PickTarget(me, pool, { rangeYd = RANGED_SPECS[spec] or NUKE_REACH_YD,
                                            ignore = run.nukeIgnore, now = t, hit = run.nukeHit })
    if not target then return end
    self:_nukeTarget(target, t, false)
    if onGcd() then return end
    local spell = N.PickSpell(nukeIds(run, spec, t, true), NUKE_PROBE)
    if spell then
        pcall(function() AA.Assist:_cast(spell) end)
        noteHit(run, target.guid, t)
        run.nukeRideCastAt = t
    end
end

-- One tick of a nuke-mode fight. Leaves run.nukeAct = the decision's act;
-- "travel" with combat == false tells the fight state the fight is done.
function IE:_nukeFight(me, t, combat)
    local run, N = self._run, AA.IslandNuke
    run.nukeAct = nil
    if not N then return end
    run.nukeIgnore, run.nukeBad, run.nukeHit = run.nukeIgnore or {}, run.nukeBad or {}, run.nukeHit or {}
    if not run.nukeLive then
        run.nukeLive, run.nukeNoFoeAt = true, nil
        -- Back in a fight under 10 s after the last one with the flag still
        -- up is the SAME fight: the watch carries on, so its 45 s limit can
        -- fire however often plan -> ride -> fight goes round.
        local carry = run.nukeWatch ~= nil and run.nukeEndedAt ~= nil and t - run.nukeEndedAt < 10
                      and combat ~= false
        if not carry then
            run.nukeBeganAt = t
            run.nukeWatch = run.nukeWatch or N.NewWatch({ targetStallS = 6, fightMaxS = 45 })
            run.nukeWatch:Begin(t)
            run.nukeHit = {}
            run.nukeLastGuid, run.nukeHpGuid, run.nukeHp, run.nukeHpPct = nil, nil, nil, nil
            run.nukePending, run.nukeStillWait = nil, nil
            for g, u in pairs(run.nukeIgnore) do if u <= t then run.nukeIgnore[g] = nil end end
        end
    end

    -- Out of combat past NUKE_PASSIVE_S, only what is fighting us is a target.
    local passiveDone = combat == false and t - (run.nukeBeganAt or t) >= NUKE_PASSIVE_S
    local list, present = self:_nukeEnemies(me)
    local pool = {}
    for _, e in ipairs(list) do
        if e.engaged or not passiveDone then pool[#pool + 1] = e end
    end
    local spec = specId()
    local onMount = mounted()
    local opts = { rangeYd = RANGED_SPECS[spec] or NUKE_REACH_YD, ignore = run.nukeIgnore, now = t, hit = run.nukeHit,
                   -- Mounted we ride past anything not on us -- unless we
                   -- reached what we rode here for (a rare aggroes on touch).
                   mounted = onMount and not run.reached,
                   rareGuid = run.targetIsRare and run.target and run.target.guid or nil }
    local target = N.PickTarget(me, pool, opts)

    -- The watchdog: no damage on one target for 6 s drops it, no PROGRESS
    -- for 45 s ends the fight. Progress is a monotonic count fed to Observe as
    -- its kills: the Azerite score rising, the target's health dropping, or a
    -- target we hit dying. Azerite alone would abort a long winning fight
    -- with the enemy team's champions (no Azerite for them).
    local hp, hpMax
    if target and target.guid ~= nil then
        pcall(function()
            if plain(UnitGUID("target")) == target.guid then
                hp, hpMax = num(UnitHealth("target")), num(UnitHealthMax("target"))
            end
        end)
    end
    run.nukeProgress = run.nukeProgress or 0
    local score = num(run.lastScore)
    if score and run.nukeScore and score > run.nukeScore then run.nukeProgress = run.nukeProgress + 1 end
    if score then run.nukeScore = score end
    if run.nukeLastGuid and not present[run.nukeLastGuid] then
        -- Gone from the list is a kill only if it reads dead, or was nearly
        -- dead when last read: a mob flickering out of the list is not.
        local last, dead = run.nukeLastGuid, false
        pcall(function() dead = plain(UnitGUID("target")) == last and plain(UnitIsDead("target")) == true end)
        local low = run.nukeHpGuid == last and run.nukeHpPct ~= nil and run.nukeHpPct <= NUKE_KILL_PCT
        if dead or low then run.nukeProgress = run.nukeProgress + 1 end
        run.nukeLastGuid = nil
    end
    if target and hp then
        if run.nukeHpGuid == target.guid and run.nukeHp and hp < run.nukeHp then
            run.nukeProgress = run.nukeProgress + 1
        end
        run.nukeHpGuid, run.nukeHp = target.guid, hp
        run.nukeHpPct = (hpMax and hpMax > 0) and hp / hpMax or nil
    end
    if target and target.guid ~= nil then run.nukeLastGuid = target.guid end
    local verdict = run.nukeWatch:Observe(t, target and target.guid, hp, run.nukeProgress)
    if verdict == "abort-fight" then
        self:_say("Fight went %d s with no kill; moving on.", run.nukeWatch.fightMaxS)
        if target then self:_nukeBenchRare(target.guid, t) end
        run.nukeLive, run.nukeEndedAt = nil, nil     -- the next fight Begins afresh
        run.sub, run.planWhy, run.phantomUntil = "plan", "nuke-abort", t + 30
        return
    elseif verdict == "drop-target" and target and target.guid then
        run.nukeIgnore[target.guid] = t + NUKE_IGNORE_S
        self:_nukeBenchRare(target.guid, t)
        target = N.PickTarget(me, pool, opts)
    end

    local casting = playerCasting()
    -- A cast-time spell sent last tick with no cast bar now failed silently
    -- (line of sight, which IsSpellInRange does not check): benched for
    -- NUKE_BAD_S so we do not stand there re-sending it.
    local pend = run.nukePending
    if pend and (casting or t > pend.at) then
        if not casting then run.nukeBad[pend.id] = t + NUKE_BAD_S end
        run.nukePending = nil
    end
    if target and not casting then
        faceXY(target.x, target.y)
        self:_nukeTarget(target, t, not onMount)
    end
    local ids = (target and not casting) and nukeIds(run, spec, t, false) or {}
    local d = N.Decide({ casting = casting, target = target, probe = NUKE_PROBE, ids = ids })
    run.nukeAct = d.act
    if d.act == "stand" then stopMoving() return end     -- a cast bar: the one stand allowed
    if d.act == "travel" then
        -- Flag up with nothing to hit (the 2026-11-02 stall): back to the
        -- plan at once -- waiting here would be standing with no cast bar.
        -- The ride casts at anything engaged on the way (_nukeRideStrike).
        if combat ~= false then
            -- A target we REACHED with nothing to hit there (a rare whose
            -- unit is not here, a pack already gone) is done for 60 s, or the
            -- plan picks it again at 0 yd and we are straight back here.
            if run.reached and run.target and run.target.key then self._skip[run.target.key] = t + 60 end
            run.sub, run.planWhy, run.phantomUntil = "plan", "nuke-nofoe", t + 30
        end
        return
    end
    -- Nothing is cast from the saddle (measured 2026-10-25): off, then fight.
    if onMount then
        if t - (run.dismountAt or 0) > 1 then
            run.dismountAt = t
            pcall(function() AA.Actions:Dismount() end)
        end
        return
    end
    local tgt = d.target
    if d.act == "cast" then
        -- On the GCD (or casting): keep walking in, cast the tick it is ready.
        if onGcd() then self:_nukeClose(me, tgt) return end
        if (d.castMs or 0) > 0 then
            -- A cast-time spell needs us still. Wait for the stop at most
            -- NUKE_STILL_S; an unreadable speed is not waited on at all (it
            -- would never read 0). Only a cast bar may then keep us standing.
            stopMoving()
            local okS, sp = pcall(GetUnitSpeed, "player")
            sp = okS and num(sp) or nil
            if sp ~= nil and sp > 0 then
                local w = run.nukeStillWait
                if w and w.id == d.spell and t - w.at > NUKE_STILL_S then
                    run.nukeBad[d.spell], run.nukeStillWait = t + NUKE_BAD_S, nil
                    self:_nukeClose(me, tgt)
                elseif not (w and w.id == d.spell) then
                    run.nukeStillWait = { id = d.spell, at = t }
                end
                return
            end
            run.nukeStillWait = nil
            pcall(function() AA.Assist:_cast(d.spell) end)
            noteHit(run, tgt and tgt.guid, t)
            run.nukePending = { id = d.spell, at = t }   -- a bar must show by the next tick
            return
        end
        self:_nukeClose(me, tgt)                         -- instants go off on the move
        pcall(function() AA.Assist:_cast(d.spell) end)
        noteHit(run, tgt and tgt.guid, t)
        return
    end
    -- melee: nothing castable, walk in and auto-attack.
    self:_nukeClose(me, tgt)
    if t - (run.nukeAttackAt or 0) > 1 then
        run.nukeAttackAt = t
        startAttack()
    end
end

-- ------------------------------------------------------------- farming
-- Bigger pulls: once every mob of a pack has been touched, tour the nearest
-- untouched pack too before fighting, so several packs die in one fight
-- (owner, 2026-11-02: "need to lower this considerably"; every island mob
-- dies near instantly, so a fight per pack is mostly overhead). At most
-- CHAIN_MAX extra packs, CHAIN_YD away, never past CHAIN_ENGAGED_MAX mobs on
-- us, and only at CHAIN_HP or more health -- unreadable health means no chain.
local CHAIN_MAX, CHAIN_YD, CHAIN_ENGAGED_MAX, CHAIN_HP = 2, 30, 8, 0.7
function IE:_chainPack(run, me, t)
    if (run.chained or 0) >= CHAIN_MAX then return false end
    if engagedCount() >= CHAIN_ENGAGED_MAX then return false end
    local hp
    pcall(function()
        local h, m = AA.UnwrapNum(UnitHealth("player")), AA.UnwrapNum(UnitHealthMax("player"))
        if type(h) == "number" and type(m) == "number" and m > 0 then hp = h / m end
    end)
    if not hp or hp < CHAIN_HP then return false end
    local flat = {}
    for _, e in ipairs(self:ReadEnemies(true)) do
        if not e.combat and (not e.z or not me.z or math.abs(e.z - me.z) <= LEDGE_DZ) then flat[#flat + 1] = e end
    end
    local best, bestD
    for _, pk in ipairs(L().ClusterEnemies(flat, 25)) do
        local d = dist(me, pk)
        if d <= CHAIN_YD and (not bestD or d < bestD) then best, bestD = pk, d end
    end
    if not best then return false end
    run.chained = (run.chained or 0) + 1
    for _, m in ipairs(L().TouchOrder(me, best.members)) do
        run.legs[#run.legs + 1] = { x = m.x, y = m.y, z = m.z, touch = true, guid = m.guid }
    end
    self:_say("Chaining a pack of %d (%d yd) before fighting (%d/%d).", #best.members, math.floor(bestD),
        run.chained, CHAIN_MAX)
    return true
end

function IE:_tickFarm(place, t)
    local run = self._run
    local me = playerXYZ()
    if not me then return end
    local combat = inCombat()
    -- Any tick out of the fight state ends the nuke fight; when it ended is
    -- kept, so a re-entry within 10 s still in combat carries its watchdog
    -- on (IE:_nukeFight).
    if run.sub ~= "fight" then
        if run.nukeLive then run.nukeEndedAt = t end
        run.nukeLive = nil
    end

    -- A mount cast is going: NOTHING moves until it lands (owner, 2026-10-29:
    -- "if casting mount, dont move"). Measured: 6 of 28 mount casts failed,
    -- 4 of them summoned at planning and then walked by the ride's first move.
    -- 2 s covers the cast; a fight or a landed mount ends it at once.
    if not mounted() and t - (self._mountSentAt or 0) < 2
       and not AA.SafeBool(false, UnitAffectingCombat, "player") then
        stopMoving()
        return
    end
    -- Same for the opener: out of combat, a cast in progress is ours (the
    -- opener) and a step cancels it. Measured 2026-10-29: 7 of 7 sampled
    -- out-of-combat stands with a hostile, in-range target ended "Interrupted"
    -- -- the ride/fight walked in on its 4 s timer mid-cast.
    if not AA.SafeBool(false, UnitAffectingCombat, "player")
       and AA.SafeBool(false, function() return UnitCastingInfo("player") ~= nil end) then
        if self._moving then stopMoving() end
        return
    end

    -- The fissure's Heart of Azeroth is a CHANNEL (castTime 0, measured
    -- 2026-10-25). Anything we do mid-channel breaks it: owner, "fissures
    -- still not working" -- the cast went off, a mob hit us a second later,
    -- the fight state's rotation cast and the channel died. While it runs:
    -- stand still, rotation held, nothing else.
    local channel
    pcall(function() channel = plain(select(8, UnitChannelInfo("player"))) end)   -- 8th return: spellID
    if channel == FISSURE_SPELL then
        stopMoving()
        setHold(true, true)
        run.fissureAt = t
        return
    end
    -- Something is on us mid-ride: fight it now, not when the ride decides to.
    -- SafeBool, not `combat`: inCombat() reads nil when the flag is secret,
    -- and a nil never released (measured 2026-10-29: 2 s in combat, held).
    if self._held and AA.SafeBool(false, UnitAffectingCombat, "player") then setHold(false) end
    -- Standing in ANY fissure: the extra button carries 285657. Use it,
    -- whatever we were doing (owner, 2026-10-25: the bot stood in one on
    -- Crestfall and never cast -- ReadFissures had not listed it, so it was
    -- never a target). Not when something is on us: the channel would break.
    if run.sub ~= "fissure" and t - (run.oppFissureAt or 0) > 1.5 then
        local btnSpell
        pcall(function()
            if HasExtraActionBar() and ExtraActionButton1 and ExtraActionButton1.action then
                local kind, id = GetActionInfo(ExtraActionButton1.action)
                if kind == "spell" then btnSpell = plain(id) end
            end
        end)
        if btnSpell == FISSURE_SPELL and #self:_foes(me) == 0 then
            if not run.oppFissureSince then
                run.oppFissureSince = t
                -- Which unit is this? Learn fissure ids we do not know yet.
                local near, nd
                for _, o in ipairs(AA.ObjectManager:List("units")) do
                    local ox, oy = objPos(o)
                    if ox then
                        local d = dist(me, { x = ox, y = oy })
                        if d <= 6 and (not nd or d < nd) then near, nd = o, d end
                    end
                end
                self:_say("Standing in a fissure (nearest unit id %s, %s yd); using it.",
                    tostring(near and num(field(near, "id"))), nd and ("%.1f"):format(nd) or "?")
            end
            if t - run.oppFissureSince > 6 then          -- give up on this one
                run.oppFissureAt, run.oppFissureSince = t + 30, nil
            else
                stopMoving()
                if standingStill() then
                    run.oppFissureAt = t
                    run.oppTries = (run.oppTries or 0) + 1
                    if run.oppTries % 2 == 0 then unlock(AA.Host.UseAction, ExtraActionButton1.action)
                    else unlock(AA.Host.CastSpellByID, FISSURE_SPELL) end
                    self:_say("Fissure: cast %d by %s.", run.oppTries, run.oppTries % 2 == 0 and "button" or "spell")
                end
                return
            end
        else
            run.oppFissureSince = nil
        end
    end

    -- In combat on foot while riding is NOT a reason to stop: the pack follows
    -- us to the rare and dies there (owner, 2026-10-25: "as soon as their agro
    -- ring drops they are in combat with us, we then carry on to the rare").
    -- Ghost Wolf covers the speed; only low health stops us (below).

    -- On foot in combat for more than 6 s during a ride: something is keeping
    -- us flagged and we cannot remount -- go and kill it, then carry on. Not
    -- for 30 s after a fight ended with nothing to kill (phantom combat):
    -- each 6 s of riding would otherwise end in another 6 s empty "fight".
    if run.sub == "ride" and combat and not mounted() and t >= (run.phantomUntil or 0) then
        run.footCombatAt = run.footCombatAt or t
        -- Something fighting us within ATTACKER_YD: turn on it now, not after
        -- 6 s (owner, 2026-11-02: "it doesnt fight back instantly ... it runs
        -- away from the enemy team rather than fighting"). In Travel Form the
        -- bot outran what attacked it, so the 6 s never ran out. Nuke mode fights
        -- back on the move (_nukeRideStrike), so only the 6 s rule stops its ride.
        local attackerNear = false
        if self._nukeHold ~= true then
            for _, e in ipairs(self:ReadEnemies()) do
                if e.combat and dist(me, e) <= ATTACKER_YD then attackerNear = true break end
            end
        end
        if attackerNear or t - run.footCombatAt > 6 then
            run.footCombatAt = nil
            stopMoving()
            run.sub, run.fightAt, run.reached = "fight", t, false
            return
        end
    elseif run.sub == "ride" then
        run.footCombatAt = nil
    end

    -- Safety: below half health while riding, stop and fight where we stand.
    if run.sub == "ride" and combat then
        local hp
        pcall(function() hp = num(UnitHealth("player")) / num(UnitHealthMax("player")) end)
        if hp and hp < 0.5 then
            stopMoving()
            run.sub, run.fightAt = "fight", t
        end
    end

    -- Off the boat first. The navmesh has no ship deck, so a route from the
    -- deck runs into the rail (measured 2026-10-25: "wall ahead", nav loop).
    -- Walk straight through the ship's gate and 20 yd on, away from the hull
    -- centre -- measured: deck (950,1695,6) -> ground (979,1696,1).
    if not run.disembarked then
        self:_setState("leaving the boat")
        local ship = AA.ObjectManager:NearestById("objects", SHIP_ID)
        local gate = AA.ObjectManager:NearestById("objects", SHIP_GATE_ID)
        local sx, sy, gx, gy, gz
        if ship then sx, sy = objPos(ship) end      -- not `ship and objPos()`: that keeps one value
        if gate then gx, gy, gz = objPos(gate) end
        if not (sx and gx) or dist(me, { x = sx, y = sy }) > 30 then
            run.disembarked = true
            return
        end
        run.disembarkAt = run.disembarkAt or t
        if t - run.disembarkAt > 8 then run.disembarked = true return end
        local dx, dy = gx - sx, gy - sy
        local l = math.sqrt(dx * dx + dy * dy)
        if l > 0 and t - (run.ctmAt or 0) > 1.5 then
            run.ctmAt = t
            local tx, ty = gx + dx / l * 20, gy + dy / l * 20
            pcall(function() AA.ClickToMove:To(tx, ty, gz or me.z) end)
        end
        return
    end

    if run.sub == "plan" then
        self:_setState("planning")
        -- Safety net against plan loops: more than 6 plans in 10 s benches the
        -- target the loop keeps choosing for 60 s.
        run.planTimes = run.planTimes or {}
        local keep = {}
        for _, pt in ipairs(run.planTimes) do if t - pt < 10 then keep[#keep + 1] = pt end end
        keep[#keep + 1] = t
        run.planTimes = keep
        if #keep > 6 and run.lastPickKey then
            self:_say("Planning loop on %s; benching it for 60 s.", tostring(run.lastPickKey))
            self._skip[run.lastPickKey] = t + 60
            run.planTimes = {}
        end
        local spotsNow = self:ReadAzeriteSpots(place)   -- also refreshes the marker guids pickups use
        -- Never near the enemy team's boat (owner, 2026-10-25: "DO NOT path
        -- to the enemies boat.. not a good idea"). Anything within
        -- ENEMY_BOAT_YD of it is not a target, a pack on the way or a pickup.
        local boats = self:_vignettes(place, ENEMY_BOAT_ATLAS)
        local function nearBoat(p)
            for _, b in ipairs(boats) do if dist(p, b) < ENEMY_BOAT_YD then return true end end
            return false
        end
        run.nearBoat = nearBoat
        -- More than LEDGE_DZ yd above or below us and within 40 yd across is a
        -- ledge, not a slope: never a target or a touch point (owner,
        -- 2026-10-25: it tried to climb sheer cliff faces).
        local function onLedge(p)
            return p.z and me.z and math.abs(p.z - me.z) > LEDGE_DZ and dist(me, p) < 60
        end
        -- The 60 yd in that test made a ledge a target again from 60 yd away:
        -- turned down close in, picked from afar, ridden back to, turned down.
        -- Once seen as a ledge it stays one for LEDGE_HOLD_S, from anywhere.
        run.ledge = run.ledge or {}
        local function ledged(p, k)
            if onLedge(p) then
                if k then run.ledge[k] = t + LEDGE_HOLD_S end
                return true
            end
            return k ~= nil and (run.ledge[k] or 0) > t
        end
        local function flatOnly(list)
            local out = {}
            for _, e in ipairs(list) do if not ledged(e, e.guid) then out[#out + 1] = e end end
            return out
        end
        -- ONE list, scored by Azerite per yard (owner's table, Mythic x2):
        -- rares, fissures, chests and nodes, Azerite Energy, extractor sites
        -- and red packs. What a chest is worth dwarfs a normal mob (300 vs
        -- 20), so a chest 120 yd off beats a pack 20 yd off.
        local V = L().VALUE
        local cands = {}
        local function ok(c)
            return (not self._skip[c.key] or self._skip[c.key] < t) and not nearBoat(c) and not ledged(c, c.key)
                and not self:_deadSpot(c)
        end
        -- Nothing can be looted or interacted with in combat (owner,
        -- 2026-10-25): chests, markers and extractors are not candidates then.
        local interactOK = combat == false
        for _, f in ipairs(L().Wants("fissures") and self:ReadFissures() or {}) do
            f.kind, f.value = "fissure", V.fissure
            if ok(f) then cands[#cands + 1] = f end
        end
        local rareSeen = {}
        for _, r in ipairs(self:ReadRares(place)) do
            r.kind, r.value = "rare", V.rare
            if r.guid then rareSeen[r.guid] = true end
            if ok(r) then cands[#cands + 1] = r end
        end
        -- Rares with no minimap marker (owner, 2026-10-25: "Vile Cloud ... was
        -- also a rare"): any listed mob whose rank reads rare / rareelite.
        for _, e in ipairs(self:ReadEnemies()) do
            if e.rare and e.guid and not rareSeen[e.guid] then
                local r = { x = e.x, y = e.y, z = e.z, guid = e.guid, key = "rare:" .. tostring(e.guid),
                            kind = "rare", value = e.rareElite and V.rare or 350 }
                if ok(r) then cands[#cands + 1] = r end
            end
        end
        for _, pu in ipairs(self:ReadPickups()) do
            pu.kind = "pickup"
            pu.value = L().PICKUP_VALUE[pu.id] or V.marker
            pu.key = "pick:" .. tostring(pu.guid or pu.ptr)
            if interactOK and ok(pu) and not (run.tried and run.tried[tostring(pu.guid or pu.ptr)]) then cands[#cands + 1] = pu end
        end
        local pickupGuids = {}
        for _, c in ipairs(cands) do if c.kind == "pickup" and c.guid then pickupGuids[c.guid] = true end end
        for _, sp in ipairs(spotsNow) do
            -- Only a marker whose object is NOT loaded yet. Once the object is
            -- in the list it is a pickup, and once tried it is done: the marker
            -- must not bring us back to it (measured 2026-10-25: a locked sack
            -- tried once, then revisited through its marker on a loop).
            sp.kind, sp.value = "marker", V.marker
            local done = sp.guid and (pickupGuids[sp.guid] or (run.tried and run.tried[tostring(sp.guid)]))
            -- A marker's object is not loaded, so its kind is unknown: wanted
            -- while any pickup kind is on.
            local anyPick = L().Wants("crystals") or L().Wants("sacks") or L().Wants("chests")
            if interactOK and anyPick and ok(sp) and not done then cands[#cands + 1] = sp end
        end
        for _, en in ipairs(L().Wants("energy") and self:ReadEnergy() or {}) do
            en.kind, en.value = "energy", V.energy
            if ok(en) then cands[#cands + 1] = en end
        end
        for _, ex in ipairs(self:_vignettes(place, EXTRACTOR_ATLAS)) do
            ex.kind, ex.value = "extractor", V.extractor
            if interactOK and ok(ex) then cands[#cands + 1] = ex end
        end
        local red = flatOnly(self:ReadEnemies(true))
        for _, pk in ipairs(L().ClusterEnemies(red, 25)) do
            pk.key = ("pack:%d:%d"):format(math.floor(pk.x / 15), math.floor(pk.y / 15))
            pk.kind, pk.value = "pack", L().PackValue(pk.members)
            if ok(pk) then cands[#cands + 1] = pk end
        end
        if #red == 0 then   -- yellow packs only when no red is in sight
            for _, pk in ipairs(L().ClusterEnemies(flatOnly(self:ReadEnemies()), 25)) do
                pk.key = ("pack:%d:%d"):format(math.floor(pk.x / 15), math.floor(pk.y / 15))
                pk.kind, pk.value = "pack", L().PackValue(pk.members)
                if ok(pk) then cands[#cands + 1] = pk end
            end
        end
        run.reached = false
        run.bestD, run.bestDAt = nil, nil
        -- What existed when we chose: only something NEW may interrupt the ride.
        run.seenAtPlan = {}
        for _, c in ipairs(cands) do if c.key then run.seenAtPlan[c.key] = true end end
        -- Every enemy in sight now, candidate or not: measured 2026-10-25, a
        -- rare the plan had filtered out (not a candidate, so not in the list
        -- above) re-triggered the 40 yd divert every second -- 5 min of
        -- "Planning loop" at 11,272 on Crestfall.
        for _, e in ipairs(self:ReadEnemies()) do
            if e.guid then run.seenAtPlan[tostring(e.guid)] = true end
        end
        local target = L().PickTarget(me, cands, L().MAX - (run.lastScore or 0))
        if target then
            self:_noteHot(target)
        elseif run.emptySince and t - run.emptySince > 1.5 then
            -- Nothing in sight for 1.5 s: go and look (see _exploreSpot).
            local spot = self:_exploreSpot(me, run)
            if spot then
                target = { kind = "explore", key = "explore:" .. spot.x .. ":" .. spot.y,
                           x = spot.x, y = spot.y, z = spot.z, value = 0 }
                self:_say("Nothing in sight; exploring toward a spot we found targets at before (%d yd).",
                    math.floor(dist(me, spot)))
            end
        end
        if not target then
            -- Measured 2026-10-25: 3 min stood still, "Nothing worth Azerite"
            -- every 2 s while the loop net re-benched the same old key -- every
            -- rare and pack in reach was on the skip list. Waiting earns
            -- nothing: forget the skips (at most every 20 s) and try again.
            run.lastPickKey = nil
            run.emptySince = run.emptySince or t
            if t - run.emptySince > 3 and t - (run.skipClearAt or 0) > 20 then
                run.skipClearAt, run.emptySince = t, nil
                run.forgiven = run.forgiven or {}
                if L().ForgetSkips(self._skip, run.forgiven, t) > 0 then
                    self:_say("Nothing left in sight; forgetting skipped targets.")
                end
            elseif t - (run.emptySayAt or 0) > 10 then
                run.emptySayAt = t
                self:_say("Nothing worth Azerite in sight; waiting.")
            end
            return
        end
        run.emptySince = nil
        local kind = target.kind
        run.target = target
        run.lastPickKey = target.key
        run.targetIsRare = kind == "rare"
        run.targetIsFissure = kind == "fissure"
        run.targetIsPack = kind == "pack" or kind == "energy"
        run.targetIsExtractor = kind == "extractor"
        run.targetKind = kind
        if kind == "fissure" then
            run.legs, run.leg = { target }, 1
            run.navFails, run.navRetryAt = 0, nil
            run.sub, run.rideAt = "ride", t
            self._moveResult = nil
            self:_say("Heading for an Azerite Fissure (%d yd).", math.floor(dist(me, target)))
            setHold(true)
            return
        end
        local packs = {}
        -- Mobs on a ledge are not toured: Steering tried to climb sheer cliff
        -- faces to reach them (owner, 2026-10-25). More than LEDGE_DZ yd above
        -- or below us and within 40 yd across is a ledge, not a slope.
        for _, pk in ipairs(L().ClusterEnemies(flatOnly(self:ReadEnemies(true)), 25)) do
            if not nearBoat(pk) then packs[#packs + 1] = pk end
        end
        for _, en in ipairs(self:ReadEnergy()) do
            if not nearBoat(en) and (not self._skip[en.key] or self._skip[en.key] < t) then packs[#packs + 1] = en end
        end
        -- Every pack on the way (and a pack target itself) is toured mob by
        -- mob: stand on each one's exact position, because mobs this far
        -- below us only aggro when we are on top of them (owner, 2026-10-25).
        local legs, expanded, cur = L().PlanLeg(me, target, packs, 60), {}, me
        for i, lg in ipairs(legs) do
            if lg.members and (i < #legs or run.targetIsPack) then
                for _, m in ipairs(L().TouchOrder(cur, lg.members)) do
                    expanded[#expanded + 1] = { x = m.x, y = m.y, z = m.z, touch = true, guid = m.guid }
                    cur = m
                end
            else
                expanded[#expanded + 1] = lg
                cur = lg
            end
        end
        run.legs, run.leg, run.chained = expanded, 1, 0
        run.navFails, run.navRetryAt = 0, nil
        self._moveResult = nil
        run.sub, run.rideAt = "ride", t
        self:_say("Heading for %s worth %d (%d yd, %d touch point(s)) [after %s].", tostring(target.kind),
            math.floor(target.value or 0), math.floor(dist(me, target)), #run.legs - 1, tostring(run.planWhy))
        run.planWhy = nil
        setHold(true)
        -- No summon here: the ride's next tick decides, with what this could
        -- not know -- a short hop, swimming, still moving, on the GCD. A summon
        -- from here froze a 20 yd hop for the 2 s cast hold below.
        return
    end

    if run.sub == "ride" then
        self:_setState(run.targetIsRare and "pulling to rare" or (run.targetIsPack and "pulling a pack" or "pulling to Azerite"))
        local target = run.target
        local nuke = self._nukeHold == true   -- decided at IE:Start
        -- Nuke mode on foot: instants at whatever is on us (or the mob this
        -- leg walks onto) while the ride goes on -- nothing stops for it.
        if nuke then
            local lg = run.legs and run.legs[run.leg]
            self:_nukeRideStrike(me, t, lg and lg.touch and lg.guid or nil)
        end
        -- A rare turning up beside the route is never ridden past (owner,
        -- 2026-10-25: "why did bot try to run past it" -- a Vile Cloud with no
        -- minimap marker): re-plan, and its value picks it.
        if t - (run.rareScanAt or 0) > 1 then
            run.rareScanAt = t
            for _, e in ipairs(self:ReadEnemies()) do
                if e.rare and e.guid ~= target.guid and dist(me, e) <= 40
                   and math.abs((e.z or me.z) - me.z) <= LEDGE_DZ and not (run.nearBoat and run.nearBoat(e))
                   and not (run.seenAtPlan and (run.seenAtPlan["rare:" .. tostring(e.guid)]
                                                or run.seenAtPlan[tostring(e.guid)]))
                   and not (self._skip["rare:" .. tostring(e.guid)] and self._skip["rare:" .. tostring(e.guid)] > t)
                   and not (self._skip[tostring(e.guid)] and self._skip[tostring(e.guid)] > t) then
                    stopMoving()
                    run.sub, run.planWhy = "plan", "L1039"
                    return
                end
            end
        end
        -- Rares and fissures spawn at random during the game (owner,
        -- 2026-10-25), and one we planned past gets close as we ride (owner,
        -- 2026-10-28: "it just went past a fissure ... it should be pathing
        -- based on value and distance"). Every 2 s, anything whose Azerite per
        -- yard -- the plan's own score, value / (distance + travel cost) --
        -- beats the current target's by 25% takes over. This was "worth at
        -- least as much AND new since the plan", so a fissure (450) never beat
        -- a rare (650) however close we rode past it.
        if t - (run.respawnScanAt or 0) > 2 then
            run.respawnScanAt = t
            local TC = L().TRAVEL_COST_YD or 60
            local curS = (target.value or 0) / (dist(me, target) + TC)
            local function better(c, v)
                if c.key == target.key or (self._skip[c.key] and self._skip[c.key] > t) then return false end
                if run.nearBoat and run.nearBoat(c) then return false end
                if c.z and me.z and math.abs(c.z - me.z) > LEDGE_DZ and dist(me, c) < 60 then return false end
                if run.ledge and (run.ledge[c.key] or 0) > t then return false end
                if self:_deadSpot(c) then return false end
                return v / (dist(me, c) + TC) > curS * 1.25
            end
            for _, r in ipairs(self:ReadRares(place)) do
                if better(r, L().VALUE.rare) then stopMoving(); run.sub, run.planWhy = "plan", "L1058"; return end
            end
            for _, f in ipairs(L().Wants("fissures") and self:ReadFissures() or {}) do
                if better(f, L().VALUE.fissure) then stopMoving(); run.sub, run.planWhy = "plan", "L1061"; return end
            end
            -- An extractor we are passing (owner, 2026-10-28: "if we are close
            -- to one or passing one.. use it"). Not in combat: it is an interact.
            if combat == false then
                for _, ex in ipairs(self:_vignettes(place, EXTRACTOR_ATLAS)) do
                    ex.key = ex.key or ("extractor:%d:%d"):format(math.floor(ex.x / 5), math.floor(ex.y / 5))
                    if better(ex, L().VALUE.extractor) then stopMoving(); run.sub, run.planWhy = "plan", "L1064"; return end
                end
            end
        end
        -- The rare may be dead (gone from the minimap): plan again.
        if run.targetIsRare and t - (run.lastCheck or 0) > 1 then
            run.lastCheck = t
            -- Alive = its minimap marker is up OR its unit is alive in the list.
            -- A rank-found rare has no marker: the marker check alone read it
            -- dead at once and looped plan -> ride -> loot every second
            -- (measured 2026-10-25).
            local still = false
            for _, r in ipairs(self:ReadRares(place)) do if r.key == target.key then still = true end end
            if not still and target.guid then
                local u = self:FindUnitByGuid(target.guid)
                if u and field(u, "dead") ~= true then still = true end
                if not u and dist(me, target) > 120 then still = true end   -- out of unit range: trust it
            end
            if not still then
                stopMoving()
                run.sub = combat and "fight" or "loot"
                run.fightAt = t
                return
            end
        end
        -- Use the live unit's position once it is in range.
        local unit = run.targetIsRare and self:FindUnitByGuid(target.guid)
        if unit then
            local x, y, z = objPos(unit)
            if x then target.x, target.y, target.z = x, y, z or target.z end
        end
        if run.targetIsExtractor and dist(me, target) <= 4 then
            stopMoving()
            run.sub, run.extractorAt = "extractor", t
            return
        end
        if run.targetIsFissure and dist(me, target) <= 3 then
            stopMoving()
            run.sub, run.fissureAt, run.fissureTries = "fissure", t, 0
            return
        end
        if run.targetIsRare and (dist(me, target) <= RARE_ARRIVE_YD
           or (dist(me, target) <= 36 and castableFrom(me, self:FindUnitByGuid(target.guid)))) then   -- 36, not 40: the fight branch rides on past 40, so 40 ping-ponged (2026-11-02)
            stopMoving()
            run.sub, run.fightAt, run.reached = "fight", t, true
            -- Engage on THIS tick: release, dismount and target now rather
            -- than on the fight branch's first pass a tick later (owner,
            -- 2026-10-29: "it stands next to a rare doing nothing for a second").
            setHold(false)
            if mounted() then
                run.dismountAt = t
                pcall(function() AA.Actions:Dismount() end)
            end
            local ptr = unit and objPtr(unit)
            if ptr then
                run.lastTarget = t
                pcall(AA.Host.Unlock, AA.Host.TargetUnit, ptr)
                startAttack()
            end
            return
        end
        local leg = run.legs[run.leg] or target
        if leg.touch then
            -- On the mob, or the mob is already fighting us: next one, straight
            -- away -- no stop, no retry wait (owner, 2026-10-25: "the bot stands
            -- around a lot after aggroing enemies, as soon as their agro ring
            -- drops they are in combat with us, we then carry on"). The last
            -- mob of a pack target ends the ride.
            -- Find the mob live: is it fighting us yet, and where is it now?
            local live
            if leg.guid then
                for _, e in ipairs(self:ReadEnemies()) do
                    if e.guid == leg.guid then live = e break end
                end
            end
            local engaged = live and live.combat or false
            local gone = leg.guid and not live            -- dead or out of the list
            -- Follow the mob, not where it stood at planning: the walk below
            -- aims at leg, and a mob that wandered off left us "already at
            -- the destination" every second until the 15 s give-up dropped
            -- the whole rare (measured 2026-10-28, Jorundall (14284, 11465)).
            if live then leg.x, leg.y, leg.z = live.x, live.y, live.z or leg.z end
            local function nextLeg()
                run.leg, run.touchAt, run.castAt = run.leg + 1, nil, nil
                run.navRetryAt = 0
                if run.leg > #run.legs and not run.targetIsRare then self:_chainPack(run, me, t) end
                if run.leg > #run.legs then
                    if target.key then self._skip[target.key] = t + 60 end
                    stopMoving()
                    run.sub, run.fightAt, run.reached = "fight", t, true
                    return
                end
                local nl = run.legs[run.leg]
                self:_moveTo(nl, (nl.touch or run.targetIsRare) and 2 or LEG_ARRIVE_YD, "leg")
            end
            -- Left only once it is ON us (owner, 2026-10-25: it ran into a
            -- mob's aggro ring and out again "even when that mob is not in
            -- combat with us"). Close: step onto its live position and wait,
            -- 2.5 s at most.
            if engaged or gone then nextLeg() return end
            local lx, ly, lz = (live and live.x) or leg.x, (live and live.y) or leg.y, (live and live.z) or leg.z
            -- A caster opens on it from range: stand, face, target, and the
            -- rotation casts. Not on us within 4 s: walk in as before. Only for
            -- a PACK's own mobs: mobs tagged on the way to a rare are ridden
            -- through mounted -- pulling each from range dismounted at every
            -- one and remount-failed in combat (owner, 2026-10-28: "mount,
            -- unmount, pull, fight, mount ? what ?").
            -- Nuke mode: no stand here; _nukeRideStrike casts on the walk in.
            if not nuke and not run.targetIsRare and leg.guid and dist(me, { x = lx, y = ly }) <= 40 then
                local u = self:FindUnitByGuid(leg.guid)
                if castableFrom(me, u) then
                    run.castAt = run.castAt or t
                    if t - run.castAt <= 4 then
                        if self._moving then stopMoving() end
                        if mounted() and t - (run.dismountAt or 0) > 1 then
                            run.dismountAt = t
                            pcall(function() AA.Actions:Dismount() end)
                        end
                        faceXY(lx, ly)
                        if t - (run.lastTarget or 0) > 1 then
                            run.lastTarget = t
                            local ptr = objPtr(u)
                            -- The ride holds the rotation OFF (setHold); a
                            -- target we chose is a fight we want, so release
                            -- it or nothing casts (owner, 2026-10-28: "as soon
                            -- as we target an enemy ... we engage").
                            if ptr then
                                setHold(false)
                                pcall(AA.Host.Unlock, AA.Host.TargetUnit, ptr)
                            end
                        end
                        openFight()
                        return
                    end
                end
            end
            if dist(me, { x = lx, y = ly }) <= 3 then
                run.touchAt = run.touchAt or t
                -- 1.5 s, was 2.5: a hostile mob we stand on aggroes at once,
                -- and three touch points stood 7.5 s+ (owner, 2026-10-29: "still
                -- hesitating far too much").
                if t - run.touchAt > 1.5 then nextLeg() return end
                if dist(me, { x = lx, y = ly }) > 0.8 and t - (run.touchStepAt or 0) > 0.5 then
                    run.touchStepAt = t
                    self._moving = nil
                    pcall(function() AA.Navigation:Stop() end)
                    pcall(function() AA.ClickToMove:To(lx, ly, lz or me.z) end)
                end
                return
            end
        elseif not run.targetIsRare and not run.targetIsFissure and not run.targetIsExtractor
               and run.leg >= #run.legs and dist(me, leg) <= LEG_ARRIVE_YD then
            stopMoving()
            if run.targetKind == "explore" then
                -- Looked: there is nothing to fight here by definition. Plan
                -- again at once with what has come into view.
                if target.key then self._skip[target.key] = t + 300 end
                run.sub, run.planWhy = "plan", "explore"
                return
            end
            run.sub, run.fightAt, run.reached = "fight", t, true
            return
        end
        -- Mount standing still: moving cancels the cast (owner, 2026-10-25:
        -- "when mounting the bot moves, so it doesnt finish mounting").
        -- Yards still to ride: this leg plus every leg after it.
        local rem = dist(me, leg)
        for i = run.leg + 1, #run.legs do rem = rem + dist(run.legs[i - 1], run.legs[i]) end
        local cls
        pcall(function() cls = plain(select(2, UnitClass("player"))) end)
        local shortHop = rem < ((cls == "SHAMAN" or cls == "DRUID") and SHORT_HOP_WOLF_YD or SHORT_HOP_FOOT_YD)
        -- Travel Form is instant, so no hop is too short for it: the switch to
        -- Cat Form with under 60 yd left crawled the last stretch to a rare
        -- (owner, 2026-11-02: "slowly edged towards rare"). The fight branch
        -- shifts to Cat Form when the fight starts.
        -- But under DRUID_TRAVEL_MIN_YD the two shifts (Travel there, Cat to fight)
        -- cost more than walking: 13 Cat Form + 12 Travel Form casts in 90 s,
        -- each a GCD, on hops between pack mobs and pickups (2026-11-02).
        if cls == "DRUID" and AA.SafeBool(false, IsPlayerSpell, 783) and AA.SafeBool(false, IsOutdoors) then
            shortHop = rem < DRUID_TRAVEL_MIN_YD
        end
        local noMount = noMountHere()
        -- Twice a run at most: a flag that lied would be a mount loop.
        if mounted() and combat == false and (run.mountSwaps or 0) < 2 and t - (run.dismountAt or 0) > 1
           and onUnpickedMount() then
            run.mountSwaps, run.dismountAt = (run.mountSwaps or 0) + 1, t
            stopMoving()
            self:_say("Not on a mount picked in Settings > Travel; changing.")
            pcall(function() AA.Actions:Dismount() end)
            return
        end
        -- A druid's Travel Form is instant, as fast as a mount on the ground, and
        -- shifts straight to Cat Form: the Big Battle Bear was summoned 15-20
        -- times a run, 1.5 s each and standing still (owner, 2026-11-02:
        -- "need to lower this considerably"). Form IDs: 3 travel, 1 cat.
        local formID
        if cls == "DRUID" then pcall(function() formID = num(GetShapeshiftFormID()) or 0 end) end
        local travelling = formID == 3
        if not mounted() and combat == false and not shortHop and not noMount and t >= (run.nextMountAt or 0) then
            if cls == "DRUID" and AA.SafeBool(false, IsPlayerSpell, 783)
               and AA.SafeBool(false, IsOutdoors) and formID ~= nil then
                if not travelling and t - (run.wolfAt or 0) > 1.5 then
                    run.wolfAt = t
                    pcall(function() AA.Actions:UseSpell("Travel Form") end)
                end
            elseif self:_tryMount(run, t) then
                return
            end
        end
        if mounted() then run.mountingUntil, run.mountStartAt = nil, nil end
        -- On foot, in combat, on a short hop, or where no mount can be had: a
        -- shaman's Ghost Wolf is instant and works in combat and indoors.
        if (combat or shortHop or noMount) and not mounted() and t - (run.wolfAt or 0) > 2 then
            local hasWolf
            if cls == "SHAMAN" then
                -- The form, not the aura: measured 2026-10-25, the aura read
                -- said "no wolf" every second from the tick while the bridge
                -- saw it, so each recast toggled the wolf OFF again. A cast
                -- while in the form cancels it, so any doubt means no cast.
                pcall(function() hasWolf = (GetShapeshiftForm() or 0) ~= 0 end)
                if hasWolf == false then
                    run.wolfAt = t
                    pcall(function() AA.Actions:UseSpell("Ghost Wolf") end)
                end
            elseif cls == "DRUID" then
                -- Cat Form, by its form ID (1), not the bar index, which moves
                -- with the druid's known forms (measured 2026-11-02, Feral:
                -- index 2, ID 1). Unreadable means no cast: casting Cat Form
                -- while in it would drop it. In combat only for Feral, whose
                -- fighting form it is; a caster druid stays in caster form.
                local formID, feral
                pcall(function() formID = num(GetShapeshiftFormID()) or 0 end)
                pcall(function() feral = select(2, GetSpecializationInfo(GetSpecialization())) == "Feral" end)
                if formID ~= nil and formID ~= 1 and (combat == false or feral)
                   and AA.SafeBool(false, IsPlayerSpell, 768) then
                    run.wolfAt = t
                    pcall(function() AA.Actions:UseSpell("Cat Form") end)
                end
            end
        end
        -- Dash (or Tiger Dash) on cooldown whenever we are moving (owner,
        -- 2026-11-02: "we also need to use Dash on cooldown"). It puts the
        -- druid in Cat Form, so never from Travel Form, which is faster.
        if cls == "DRUID" and not mounted() and not travelling and self._moving and t - (run.dashAt or 0) > 3 then
            local dash = AA.SafeBool(false, IsPlayerSpell, 252216) and 252216
                or (AA.SafeBool(false, IsPlayerSpell, 1850) and 1850) or nil
            local cd
            pcall(function() local c = C_Spell.GetSpellCooldown(dash); cd = c and AA.UnwrapNum(c.duration) end)
            if dash and cd ~= nil and cd <= 1.5 then
                run.dashAt = t
                pcall(function() AA.Actions:UseSpell(dash == 252216 and "Tiger Dash" or "Dash") end)
            end
        end
        -- A failed move is retried after a pause, never on the next tick
        -- (measured 2026-10-25: immediate re-asks gave "nav loop" x10 per
        -- second). Four failures on one target: skip it and plan again.
        local mr = self._moveResult
        -- Navigation stopping a few yards short of a mob (it stands where the
        -- mesh ends: "path exhausted, 3 yd short") is as close as we get: that
        -- counts as touched, not as a failure.
        if mr and not mr.ok and leg.touch and dist(me, leg) <= 7 then
            -- Navigation stopped a few yards short (the mob stands where the
            -- mesh ends): walk the rest straight on; the touch check above
            -- then waits for the mob to engage.
            self._moveResult = nil
            self._moving = nil
            -- Keys, not ClickToMove: a route that fell short is not handed to CTM. Steering owns a
            -- leg, so it is only started when it is not already running one.
            pcall(function()
                if AA.Steering and not AA.Steering:IsActive() then
                    AA.Steering:MoveTo(leg.x, leg.y, leg.z or me.z, function() end,
                        { allowStraightLine = true, owner = "island:touchwalk" })
                end
            end)
            return
        end
        if mr and not mr.ok then
            self._moveResult = nil
            -- Two failures skip the target, so this ask goes out twice and never
            -- reaches Navigation's 3 in 15 s ("nav loop"). It was 5 s from when
            -- three failures were allowed: 5 s stood still for nothing.
            run.navFails = (run.navFails or 0) + 1
            run.navRetryAt = t + NAV_RETRY_S
            local wet = tostring(mr.why):find("in the water", 1, true) ~= nil
            if run.navFails >= 2 or wet then
                self:_say("Cannot path to the target (%s); skipping it.", tostring(mr.why))
                -- A route that ends well short is the mesh, not a passing
                -- blocker: skip it for the run, not 2 min (measured 2026-10-28,
                -- Crestfall (1412, -567): six tries in one run, each partial).
                local short = tonumber(tostring(mr.why):match("(%d+) yd short"))
                self._skip[target.key] = t + ((wet or (short and short > 10)) and 900 or 120)
                self:_strikeSpot(target)
                run.navFails = 0
                run.sub, run.planWhy = (combat and "fight" or "plan"), "L1201"
                run.fightAt = t
                return
            end
        end
        -- Ask Navigation again only when the goal itself moved (a rare walking)
        -- or the last move ended, and never faster than every 1.5 s: it
        -- refuses the same route more than 3 times in 15 s ("nav loop",
        -- aa/systems/nav.lua LOOP_MAX), which is what kept failing legs here.
        -- No progress for 4 s while asked to move counts as a failed move.
        if self._moving then
            if not run.progAt or dist(me, run.progPos) > 3 then run.progAt, run.progPos = t, { x = me.x, y = me.y } end
            if t - run.progAt > 3 then
                run.progAt = nil
                stopMoving()
                self._moveResult = { ok = false, why = "no progress", tag = "leg" }
                return
            end
        else
            run.progAt = nil
        end
        local mv = self._moving
        local moved = mv and (math.abs(mv.x - leg.x) > 6 or math.abs(mv.y - leg.y) > 6)
        if (not mv or moved) and t >= (run.navRetryAt or 0) then
            run.navRetryAt = t + 1.5
            self:_moveTo(leg, (leg.touch or run.targetIsRare or run.targetIsFissure or run.targetIsExtractor) and 2 or LEG_ARRIVE_YD, "leg")
        end
        -- Not closing on the target: 5 yd nearer every 15 s or it is skipped.
        -- A 90 s give-up let one unreachable rare eat minutes (measured
        -- 2026-10-25, Jorundall: 258 s of a stuck run spent riding to rares).
        local curLeg = run.legs[run.leg] or target
        if run.bestLeg ~= run.leg then run.bestLeg, run.bestD, run.bestDAt = run.leg, nil, nil end
        local dT = dist(me, curLeg)
        if not run.bestD or dT < run.bestD - 5 then run.bestD, run.bestDAt = dT, t end
        if t - (run.bestDAt or t) > 15 then
            self:_say("Not getting closer to the %s; skipping it.", tostring(run.targetKind))
            if target.key then self._skip[target.key] = t + 120 end
            self:_strikeSpot(target)
            run.bestD, run.bestDAt = nil, nil
            stopMoving()
            run.sub, run.planWhy = (combat and "fight" or "plan"), "L1240"
            run.fightAt = t
            return
        end
        if t - run.rideAt > 90 then
            -- Could not reach it: skip it for two minutes.
            self._skip[target.key] = t + 120
            stopMoving()
            run.sub, run.planWhy = (combat and "fight" or "plan"), "L1248"
            run.fightAt = t
        end
        return
    end

    -- Deploy an Azerite Extractor (owner, 2026-10-25): 626 Azerite and 64 more
    -- every 15 s until destroyed. Interact with the site, standing still.
    if run.sub == "extractor" then
        self:_setState("deploying extractor")
        stopMoving()
        if combat then
            run.sub, run.fightAt, run.reached = "fight", t, false
            return
        end
        local still = false
        for _, ex in ipairs(self:_vignettes(place, EXTRACTOR_ATLAS)) do if ex.key == run.target.key then still = true end end
        if not still or t - run.extractorAt > 8 then
            self._skip[run.target.key] = t + 600
            run.sub, run.planWhy = (combat and "fight" or "plan"), "L1267"
            run.fightAt = t
            return
        end
        if mounted() and t - (run.dismountAt or 0) > 1 then
            run.dismountAt = t
            pcall(function() AA.Actions:Dismount() end)
            return
        end
        local unit = self:FindUnitByGuid(run.target.guid)
        local ptr = unit and objPtr(unit)
        if ptr and standingStill() and t - (run.extractorUseAt or 0) > 2 then
            run.extractorUseAt = t
            pcall(AA.Host.Unlock, AA.Host.ObjectInteract, ptr)
        end
        return
    end

    -- Escaping a wedge: let the retrace / step run (up to 8 s), then re-plan.
    if run.sub == "unstuck" then
        self:_setState("freeing myself")
        local mr = self._moveResult
        if (mr and mr.tag == "retrace") or t - (run.unstuckAt or t) > 8 then
            self._moveResult = nil
            run.sub, run.planWhy = "plan", "unstuck"
        end
        return
    end

    if run.sub == "fissure" then
        self:_setState("using fissure")
        -- Fight first only when something is really on us: measured
        -- 2026-10-25, a combat flag with no attackers bounced fissure -> fight
        -- -> plan -> fissure every 3 s, the rotation flicking on and off.
        if combat and #self:_foes(me) > 0 then
            stopMoving()
            run.sub, run.fightAt, run.reached = "fight", t, false   -- kill first, then back to it
            return
        end
        local still = false
        for _, f in ipairs(self:ReadFissures()) do if f.key == run.target.key then still = true end end
        if not still or t - run.fissureAt > 10 then
            self._skip[run.target.key] = t + 300
            run.sub, run.planWhy = (combat and "fight" or "plan"), "L1296"
            run.fightAt = t
            return
        end
        if mounted() and t - (run.dismountAt or 0) > 1 then
            run.dismountAt = t
            pcall(function() AA.Actions:Dismount() end)
            return
        end
        local hasExtra = false
        pcall(function() hasExtra = HasExtraActionBar() and true or false end)
        -- The button only appears standing IN the fissure (owner, 2026-10-25:
        -- "went to a fissure and never used the spell" -- stopped 3 yd off,
        -- no button, timed out). No button: step onto its centre.
        if not hasExtra then
            local f = run.target
            if dist(me, f) > 0.8 and t - (run.fissureStepAt or 0) > 0.8 then
                run.fissureStepAt = t
                pcall(function() AA.ClickToMove:To(f.x, f.y, f.z or me.z) end)
            end
            return
        end
        stopMoving()
        if hasExtra and standingStill() and t - (run.fissureCastAt or 0) > 1.5 then
            run.fissureCastAt = t
            -- Alternate the spell and the extra button itself (action 217,
            -- spell 285657 measured 2026-10-25): which one the client takes
            -- from host code is not measured.
            run.fissureTries = (run.fissureTries or 0) + 1
            local how = "spell"
            if run.fissureTries % 2 == 0 then
                local slot
                pcall(function() slot = ExtraActionButton1 and ExtraActionButton1.action end)
                if slot then how = "button"; unlock(AA.Host.UseAction, slot) else unlock(AA.Host.CastSpellByID, FISSURE_SPELL) end
            else
                unlock(AA.Host.CastSpellByID, FISSURE_SPELL)
            end
            self:_say("Fissure: cast %d by %s.", run.fissureTries, how)
        end
        return
    end

    if run.sub == "fight" then
        self:_setState("fighting")
        local nuke = self._nukeHold == true   -- decided at IE:Start
        setHold(false)   -- in nuke mode this hands back to the run's "islands-nuke" hold
        -- A target we have given up on is dropped, not held: measured
        -- 2026-10-25, a rare 18 yd up a ledge was "skipped" yet stayed the
        -- fight's target and the state never changed.
        local tk = run.target and run.target.key
        if tk and self._skip[tk] and self._skip[tk] > t and combat == false then
            run.sub, run.planWhy = "plan", "L1334"
            return
        end
        -- The rotation does not cast from the saddle: measured 2026-10-25, a
        -- mounted pack sat at 0 Azerite until the dismount, then died at once
        -- (0 -> 746).
        -- Nuke mode dismounts in IE:_nukeFight, and only for something to fight.
        if not nuke and mounted() and t - (run.dismountAt or 0) > 1 then
            run.dismountAt = t
            pcall(function() AA.Actions:Dismount() end)
        end
        -- The druid's "dismount": Travel Form casts nothing, and the opener's
        -- Cat Form shift is out of combat only. Measured 2026-11-02: fighting
        -- went 1m52s -> 5m04s a run the moment Travel Form replaced the mount.
        -- Feral goes to Cat Form; any other spec leaves Travel Form for caster.
        if t - (run.formFixAt or 0) > 1 then
            local fid, feral
            pcall(function() fid = num(GetShapeshiftFormID()) or 0 end)
            if fid == 3 or (fid ~= nil and fid ~= 1) then
                pcall(function() feral = select(2, GetSpecializationInfo(GetSpecialization())) == "Feral" end)
                if feral then
                    run.formFixAt = t
                    pcall(function() AA.Actions:UseSpell("Cat Form") end)
                elseif fid == 3 then
                    run.formFixAt = t
                    pcall(function() AA.Host.Unlock(AA.Host.CancelShapeshiftForm) end)
                end
            end
        end
        local target = run.target
        local unit = run.targetIsRare and target and self:FindUnitByGuid(target.guid)
        -- A rare we stand on that never fights back (not attackable yet, an
        -- event rare, no aggro) is skipped after 6 s out of combat -- measured
        -- 2026-10-25, the bot stood on one for minutes.
        if unit and field(unit, "dead") ~= true and combat == false and t - run.fightAt > 6
           and target and target.key and (function()
               local x, y = objPos(unit)
               return not x or dist(me, { x = x, y = y }) <= 6   -- only one we stand on
           end)() then
            self._skip[target.key] = t + 300
            run.sub, run.planWhy = "plan", "L1352"
            return
        end
        local ux, uy
        if unit and field(unit, "dead") ~= true then ux, uy = objPos(unit) end
        -- Only a rare in range is ours to target. A far one (we fell into a
        -- fight with trash on the way) is left alone -- targeting it 69 yd off
        -- stopped every cast (measured 2026-10-25) -- and once the trash is
        -- dead we ride on to it. While still in combat the trash logic below
        -- runs (target, close, stale check): measured 2026-10-25, returning
        -- here held "fighting" for 7 min with combat=true, engaged 0 and the
        -- rare 157 yd off -- the stale check below was never reached.
        -- 50, not 40: a ranged opener stops at 36 and a rare that drifted to 42
        -- turned the fight back into a ride (measured 2026-11-02). Between 40
        -- and 50 the walk-in below closes the gap instead.
        if ux and dist(me, { x = ux, y = uy }) > 50 then
            if combat == false then
                if nuke or t - run.fightAt > 1.5 then     -- nuke mode: no wait (R5)
                    -- Why a rare fight turned back into a ride (owner, 2026-11-02:
                    -- "pulling to rare / fighting" flipping three times a minute).
                    self:_say("Rare %d yd off (target %d yd, fight %.1fs); riding on.",
                        math.floor(dist(me, { x = ux, y = uy })), math.floor(dist(me, run.target or me)), t - run.fightAt)
                    run.sub, run.rideAt, run.engageAt = "ride", t, nil
                    setHold(true)
                end
                return
            end
            unit = nil
        end
        -- The fight is over: a rare not up yet gets a moment, then to the loot.
        local function finish()
            if nuke then
                -- No waiting at rares (nuke spec): a rare whose unit is not
                -- here is skipped for 60 s at once, and no 1.5 s minimum.
                if run.targetIsRare and not unit and target and target.key then
                    self._skip[target.key] = t + 60
                    run.sub, run.planWhy = "plan", "nuke-rare-gone"
                    return
                end
            else
                if t - run.fightAt < 1.5 then return end
                if run.targetIsRare and not unit and t - run.fightAt < 20 then
                    -- At the marker but no unit yet: give it a moment, then skip it.
                    local still = false
                    for _, r in ipairs(self:ReadRares(place)) do if r.key == target.key then still = true end end
                    if still then return end
                end
            end
            -- Only a target we actually REACHED is done. A fight that interrupted
            -- the ride (the enemy team on the way to a fissure, measured
            -- 2026-10-25) must not drop the target: plan picks it again.
            if run.reached and target and target.key then self._skip[target.key] = t + 120 end
            run.sub, run.lootAt = "loot", t
        end
        -- Nuke mode owns the rest: no rare branch that returns before the
        -- escapes (the 2026-11-02 34-minute stall), its own watchdog instead.
        if nuke then
            self:_nukeFight(me, t, combat)
            if run.sub == "fight" and combat == false and run.nukeAct == "travel" then finish() end
            return
        end
        if unit and field(unit, "dead") ~= true then
            -- A rare we cannot reach: the walk-in below failed ("nav loop") or
            -- we have stood out of combat 20 s with nothing gained. Skip it, as
            -- the ride does after two failures. Measured 2026-11-02: a rare 40-50
            -- yd off up a slope held "fighting" 105 s, re-asking nav every tick.
            local mrr = self._moveResult
            -- A path that stopped a few yards short is close enough: melee reach,
            -- Wild Charge or the walk-in finish it ("path exhausted, 5 yd short"
            -- skipped a rare, 2026-11-02). Only a failure further off is a skip.
            local farFail = mrr and not mrr.ok and mrr.tag == "rare" and ux and dist(me, { x = ux, y = uy }) > 8
            if mrr and not mrr.ok and mrr.tag == "rare" and not farFail then
                self._moveResult = nil
                -- Keys, not ClickToMove (see the touch walk above).
                pcall(function()
                    if AA.Steering and not AA.Steering:IsActive() then
                        AA.Steering:MoveTo(ux, uy, me.z, function() end,
                            { allowStraightLine = true, owner = "island:rarewalk" })
                    end
                end)
            end
            if farFail
               or (combat == false and t - run.fightAt > 20 and t - (run.lastGainAt or run.fightAt) > 20) then
                self._moveResult = nil
                stopMoving()
                if target and target.key then self._skip[target.key] = t + 300 end
                self:_say("Cannot reach the rare (%s); skipping it.", mrr and tostring(mrr.why) or "20 s, nothing gained")
                run.sub, run.planWhy = "plan", "rare-unreachable"
                return
            end
            faceXY(ux, uy)
            local fromRange = combat == false and t - run.fightAt <= 4 and castableFrom(me, unit)
            if fromRange then
                if self._moving then stopMoving() end
            elseif ux and dist(me, { x = ux, y = uy }) > 4
                   and (combat == false or t - (run.lastGainAt or run.fightAt) > 4) then
                -- In combat too, once nothing has been gained for 4 s: a melee
                -- spec at range casts nothing (measured 2026-11-02, Feral in Cat
                -- Form stood 4 min beside a rare with 3 mobs at 100%; as a
                -- caster its Moonfire had reached).
                local mv = self._moving
                if not mv or math.abs(mv.x - ux) > 3 or math.abs(mv.y - uy) > 3 then
                    local _, _, uz = objPos(unit)
                    self:_moveTo({ x = ux, y = uy, z = uz }, 1, "rare")
                end
            end
            if t - (run.lastTarget or 0) > 1 then
                run.lastTarget = t
                local ptr = objPtr(unit)
                if ptr then
                    pcall(AA.Host.Unlock, AA.Host.TargetUnit, ptr)
                    startAttack()
                end
            end
            openFight()
            return
        end
        -- Closing in only holds this off for 12 s while the target's health
        -- does not move: an unreachable mob (one gone underground, measured
        -- 2026-10-28: a Profit-O-Matic at 100% for 5 min) kept the close-in
        -- going forever and the move-on below never ran.
        local closing = self._moving and self._moving.tag == "close" and t - (run.closeSince or t) < 12
        if combat and t - run.fightAt > 6 and t - (run.lastGainAt or run.fightAt) > 6 and not closing then
            run.closeSince = nil
            -- Flagged in combat but nothing is dying: island mobs that leash or
            -- sit on a ledge keep the flag up (owner, 2026-10-25: "it says im in
            -- combat and cant mount, but nothing is chasing"; measured: Defend
            -- re-targeting a spider 39 yd away and 11 yd up). Move on.
            run.sub, run.planWhy, run.phantomUntil = "plan", "L1392", t + 30
            return
        end
        if combat then
            -- Face the current target, whoever picked it -- and if it is not
            -- dying (out of range / out of sight, measured 2026-10-25), close
            -- to within 6 yd so it dies and we can remount (owner: "we must go
            -- closer and then kill them so we can remount and carry on").
            local tgt
            pcall(function()
                local tg = plain(UnitGUID("target"))
                if type(tg) == "string" then
                    for _, e in ipairs(self:ReadEnemies()) do
                        if e.guid == tg then tgt = e break end
                    end
                end
            end)
            if tgt then
                faceXY(tgt.x, tgt.y)
                local hp
                pcall(function() hp = num(UnitHealth("target")) end)
                if hp and (not run.tgtHp or hp < run.tgtHp or run.tgtGuid ~= tgt.guid) then
                    run.tgtHp, run.tgtHpAt, run.tgtGuid = hp, t, tgt.guid
                    run.closeSince = nil   -- it is taking damage (or a new one): closing is working
                end
                local d = dist(me, tgt)
                local stalled = run.tgtHpAt and t - run.tgtHpAt > 3
                -- In range and still not dropping for 5 s (an immune pet: the
                -- enemy team's Water Elemental sat at full health for 2 min,
                -- measured 2026-10-25): switch to another enemy fighting us.
                if stalled and d <= 8 and t - run.tgtHpAt > 5 and t - (run.swapAt or 0) > 5 then
                    run.swapAt = t
                    local alt, ad
                    for _, e in ipairs(self:ReadEnemies()) do
                        if e.combat and e.guid ~= tgt.guid and e.ptr then
                            local de = dist(me, e)
                            if de <= 40 and (not ad or de < ad) then alt, ad = e, de end
                        end
                    end
                    if alt then
                        pcall(AA.Host.Unlock, AA.Host.TargetUnit, alt.ptr)
                        startAttack()
                        run.tgtHp, run.tgtHpAt, run.tgtGuid = nil, t, alt.guid
                    end
                end
                if (d > 25 or (stalled and d > 6)) and t - (run.closeAt or 0) > 1.5 then
                    run.closeAt = t
                    run.closeSince = run.closeSince or t
                    self:_moveTo({ x = tgt.x, y = tgt.y, z = tgt.z }, 5, "close")
                elseif d <= 6 and self._moving and self._moving.tag == "close" then
                    stopMoving()
                end
            end
            -- In combat with nothing targeted and nothing listed as engaged
            -- (measured 2026-10-25: combat=true, target nil, engaged 0 for a
            -- minute -- the rotation had nothing to hit): take the nearest live
            -- enemy within 30 yd; with none for 3 s, stop waiting and move on.
            local hasTarget = false
            pcall(function() hasTarget = UnitExists("target") and not UnitIsDead("target") and true or false end)
            -- One at a time (owner, 2026-10-25: "target one, kill it, target
            -- the next, kill it till theyre all gone"): the nearest enemy that
            -- is fighting us, retargeted as soon as the current one is dead or
            -- is not one of them.
            local foes = self:_foes(me)
            if #foes > 0 and t - (run.lastTarget or 0) > 0.5 then
                local onFoe = false
                if hasTarget and tgt then
                    for _, f in ipairs(foes) do if f.guid == tgt.guid then onFoe = true break end end
                end
                if not onFoe then
                    run.lastTarget = t
                    pcall(AA.Host.Unlock, AA.Host.TargetUnit, foes[1].ptr)
                    startAttack()
                    faceXY(foes[1].x, foes[1].y)
                    run.tgtHp, run.tgtHpAt, run.tgtGuid = nil, t, foes[1].guid
                    hasTarget = true
                end
            end
            if not hasTarget then
                local best, bd
                for _, e in ipairs(self:ReadEnemies()) do
                    local d = dist(me, e)
                    if d <= 30 and e.ptr and (not bd or d < bd) then best, bd = e, d end
                end
                if best and t - (run.lastTarget or 0) > 1 then
                    run.lastTarget = t
                    pcall(AA.Host.Unlock, AA.Host.TargetUnit, best.ptr)
                    startAttack()
                end
                if best then run.noFoeAt = nil else run.noFoeAt = run.noFoeAt or t end
                if run.noFoeAt and t - run.noFoeAt > 2 then
                    run.noFoeAt = nil
                    run.sub, run.planWhy, run.phantomUntil = "plan", "L1445", t + 30
                end
            end
            return
        end
        run.noFoeAt = nil
        -- Out of combat with live mobs still beside us: they are passive (mobs
        -- this far below us do not aggro -- measured 2026-10-25, a pack of 4
        -- left standing after a 1.5 s "fight"). Open on the nearest one; done
        -- only when none is left within 30 yd (10 s cap per fight).
        if t - run.fightAt < 10 then
            local best, bd
            for _, e in ipairs(self:ReadEnemies()) do
                local d = dist(me, e)
                if d <= 30 and e.ptr and (not bd or d < bd) then best, bd = e, d end
            end
            if best then
                faceXY(best.x, best.y)
                if t - (run.lastTarget or 0) > 1 then
                    run.lastTarget = t
                    pcall(AA.Host.Unlock, AA.Host.TargetUnit, best.ptr)
                    startAttack()
                end
                -- Targeting alone stood here up to 10 s: the rotation waits
                -- for combat (measured 2026-10-29, 8 s after a rare died).
                openFight()
                return
            end
        end
        finish()
        return
    end

    if run.sub == "loot" then
        self:_setState("picking up")
        run.lootAt = run.lootAt or t   -- some ways in (a rare dying mid-ride) never set it
        if run.lootPass ~= run.lootAt then
            -- A fresh loot pass, however it began (a rare dying sets lootAt
            -- itself): the per-pickup clock starts again, so a fight that
            -- interrupted a pickup is not counted as pickup time (a 42.5 s and a
            -- 27.7 s "pickup" were mostly fights, 2026-11-02).
            run.lootPass = run.lootAt
            run.pickLogKey, run.pickLogAt = nil, nil
        end
        if combat then run.sub, run.fightAt, run.lootAt = "fight", t, nil return end   -- a fight ends this loot pass (fresh clocks after it)
        run.tried = run.tried or {}
        -- The per-pickup cap, checked BEFORE the interact in progress below,
        -- which returns early on every tick it waits: an 18.8 s Sack got past
        -- the cap further down (2026-11-02).
        if run.looting and run.pickLogKey and t - (run.pickLogAt or t) > 12 then
            self:_say("Pickup %s given up after %.0fs mid-interact.", run.pickLogKey:sub(-6), t - run.pickLogAt)
            run.tried[run.pickLogKey] = true
            run.looting = nil
            stopMoving()
            return
        end
        if run.looting then
            -- Hold still for the whole cast: any movement cancels it (owner,
            -- 2026-10-25: "bot also moves whilst trying to interact with
            -- items, a big no go"). No cast after 1 s: one more try.
            stopMoving()
            local casting = false
            pcall(function() casting = (UnitCastingInfo("player") ~= nil) or (UnitChannelInfo("player") ~= nil) end)
            -- An error right after the interact (locked, too far, busy): this
            -- object is dropped for the run, no second try.
            local err = self._lastErr
            if not casting and err and err.t >= run.looting.at - 0.1 and not run.looting.errSaid then
                -- Why a pickup fails, in the trace (owner, 2026-11-02: "its running
                -- to the items to mine too and not mining them").
                run.looting.errSaid = true
                local fid
                pcall(function() fid = num(GetShapeshiftFormID()) end)
                self:_say("Pickup error: %s (form %s).", tostring(err.msg), tostring(fid))
            end
            if not casting and err and err.t >= run.looting.at - 0.1 then
                local em = tostring(err.msg):lower()
                if em:find("moving") and not run.looting.movedRetry then
                    -- Not the object's fault: stop fully, try again.
                    run.looting.movedRetry = true
                    run.looting.at = t
                    self._lastErr = nil
                    stopMoving()
                    if standingStill() and run.looting.ptr then pcall(AA.Host.Unlock, AA.Host.ObjectInteract, run.looting.ptr) end
                    return
                end
                -- "Spell is not ready yet": the GCD, not the object. Wait for it
                -- and try again, up to 3 times.
                if (em:find("not ready") or em:find("interrupt")) and (run.looting.readyRetries or 0) < 3 then   -- "Interrupted" too (2026-11-02)
                    if not canInteract() then return end
                    run.looting.readyRetries = (run.looting.readyRetries or 0) + 1
                    run.looting.at, run.looting.errSaid = t, nil
                    self._lastErr = nil
                    if run.looting.ptr then pcall(AA.Host.Unlock, AA.Host.ObjectInteract, run.looting.ptr) end
                    return
                end
                -- Only an error about the OBJECT drops it. The last UI error can be
                -- the rotation's ("Target too close" from Wild Charge dropped a
                -- chest, 2026-11-02): anything else is ignored, and the per-pickup
                -- cap ends a pickup that really is stuck.
                local objErr = em:find("locked") or em:find("learned") or em:find("requires")
                    or em:find("can't") or em:find("cannot") or em:find("far") or em:find("range")
                    or em:find("already")
                if not objErr then
                    self._lastErr = nil
                    return
                end
                -- A reach try (below) that was too far is not a dead object: walk
                -- in as usual. Any other object error drops it for the run.
                local reach = run.looting.reach
                local far = tostring(err.msg):lower():find("far") ~= nil or tostring(err.msg):lower():find("range") ~= nil   -- "Out of range" too (2026-11-02)
                if reach and not far then run.tried[reach] = true end
                run.looting = nil   -- locked / not usable: dropped for the run (already in run.tried)
                return
            end
            if not casting and not run.looting.retried and t - run.looting.at > 1 and run.looting.ptr then
                run.looting.retried = true
                if standingStill() then pcall(AA.Host.Unlock, AA.Host.ObjectInteract, run.looting.ptr) end
            end
            if casting then run.looting.castSeen = t end
            -- An instant pickup (no cast) is done once the object has gone from
            -- the lootable list, not after a fixed 3 s (owner, 2026-10-27: "its
            -- stood around a lot trying to loot").
            if not casting and not run.looting.castSeen and t - run.looting.at > 0.6 then
                local still = false
                for _, o in ipairs(self:ReadPickups()) do
                    if o.ptr == run.looting.ptr then still = true break end
                end
                if not still then run.looting = nil end
            end
            if run.looting then
                if t - run.looting.at < 3 or (run.looting.castSeen and t - run.looting.castSeen < 0.5) then return end
                run.looting = nil
            end
        end
        local cands = {}
        for _, o in ipairs(self:ReadPickups()) do
            if not run.tried[tostring(o.guid or o.ptr)] and not (run.nearBoat and run.nearBoat(o)) then cands[#cands + 1] = o end
        end
        local p = L().PickPickup(me, cands, 30, combat, L().CHEAP_PICKUP_YD)
        -- One trace line per pickup with its time, so the 2 min a run "picking
        -- up" can be split into walking, waiting to stand still and casting
        -- (owner, 2026-11-02: "look at the pickups too").
        local pk = p and tostring(p.guid or p.ptr)
        if run.pickLogKey ~= pk then
            if run.pickLogKey then
                self:_say("Pickup %s: %.1fs (id %s, %s yd at start).", run.pickLogKey:sub(-6), t - run.pickLogAt,
                    tostring(run.pickLogId), tostring(run.pickLogYd))
            end
            run.pickLogKey, run.pickLogAt = pk, t
            run.pickLogId, run.pickLogYd = p and p.id, p and math.floor(dist(me, p))
        end
        -- 8 s for any one pickup, however it is stuck: measured 2026-11-02, one
        -- Azerite Chunk 14 yd off took the whole 30 s loot window (and 12.8 s,
        -- 16.0 s for two more), never interacting. Dropped for the run.
        -- 12 s once a cast has been seen: a cast that keeps failing held one
        -- Wooden Strongbox 21.7 s (2026-11-02).
        local cap = (run.looting and run.looting.castSeen) and 12 or 8
        if pk and t - run.pickLogAt > cap then
            self:_say("Pickup %s given up after %.0fs (id %s).", pk:sub(-6), t - run.pickLogAt, tostring(p and p.id))
            run.tried[pk] = true
            run.looting = nil
            stopMoving()
            return
        end
        if not p or t - run.lootAt > 30 then
            -- run.tried lasts the whole run: a locked or empty object is never retried
            run.lootAt = nil
            run.sub, run.planWhy = "plan", "L1530"
            return
        end
        -- In range = the 3D distance to the object's EDGE (bounding radius) is
        -- within INTERACT_YD, OR we stand within PICKUP_YD of its edge across
        -- the ground. The 3D test alone never passed for a chest on a crate or
        -- a ledge: the height kept it "far" however close we stood, and the
        -- bot walked on the spot for 8 s and gave up (measured 2026-10-27, 24 s
        -- at one chest). A real miss still errors and drops the object.
        local dz = (p.z or me.z) - me.z
        local flat = dist(me, p) - (p.radius or 0)
        local edge = math.sqrt(dist(me, p) ^ 2 + dz * dz) - (p.radius or 0)
        if edge > INTERACT_YD and flat > PICKUP_YD then
            -- The last few yards straight on (owner, 2026-10-25: "bot needs to
            -- get closer to pickup items, its too far"): Navigation tends to
            -- stop a few yards short of an object. Inside 6 yd ONLY click-move
            -- drives: on the ticks between clicks the old code fell through to
            -- a Navigation move, which read "already there" and stopped the
            -- click-move (measured 2026-10-27: 18 clicks, 28 "already at the
            -- destination", barely moving).
            -- Within 6 yd: try the interact from here first, once. The game's
            -- reach is longer than ours, and an object on a rock past the mesh
            -- edge had the click-move wedging into the rock (measured
            -- 2026-10-28, Crestfall (1411, -564): stuck 25 s, then came back).
            -- "Too far" just walks in as before.
            local rkey = tostring(p.guid or p.ptr)
            run.reachTried = run.reachTried or {}
            if edge <= 6 and p.ptr and not run.reachTried[rkey] then
                stopMoving()
                if not standingStill() or not canInteract() then return end
                run.reachTried[rkey] = true
                pcall(AA.Host.Unlock, AA.Host.ObjectInteract, p.ptr)
                run.looting = { at = t, ptr = p.ptr, reach = rkey }
                return
            end
            if dist(me, p) <= 6 and AA.ClickToMove then
                if run.pickKey ~= tostring(p.guid or p.ptr) then run.pickKey, run.pickAt = tostring(p.guid or p.ptr), t end
                if t - run.pickAt > 8 then run.tried[run.pickKey] = true; stopMoving(); return end
                if t - (run.pickCtmAt or 0) > 0.7 then
                    run.pickCtmAt = t
                    self._moving = nil
                    pcall(function() AA.Navigation:Stop() end)
                    pcall(function() AA.ClickToMove:To(p.x, p.y, p.z or me.z) end)
                end
                return
            end
            -- An unreachable pickup is given up after a failed move or 8 s,
            -- never sat on for the whole loot window.
            local key = tostring(p.guid or p.ptr)
            if run.pickKey ~= key then run.pickKey, run.pickAt = key, t end
            local mr = self._moveResult
            if (mr and not mr.ok and mr.tag == "pickup") or t - run.pickAt > 8 then
                self._moveResult = nil
                run.tried[key] = true
                stopMoving()
                return
            end
            local mv = self._moving
            if not mv or math.abs(mv.x - p.x) > 2 or math.abs(mv.y - p.y) > 2 then self:_moveTo(p, PICKUP_YD, "pickup") end
            return
        end
        stopMoving()
        if not standingStill() then return end   -- interact only once fully stopped
        if not canInteract() then return end     -- and off the GCD (see canInteract)
        if p.ptr then pcall(AA.Host.Unlock, AA.Host.ObjectInteract, p.ptr) end
        run.tried[tostring(p.guid or p.ptr)] = true
        run.looting = { at = t, ptr = p.ptr }
        return
    end
end

-- THE SPOT LISTS ARE A PER-PROFILE CACHE. _deadList / _hotList fill them lazily
-- from AA.Config and _strikeSpot / hot-spot saves write the WHOLE list back, so
-- a list first read before the character's profile finished loading (empty) was
-- written over the saved one, and a profile switch kept the old character's
-- spots. Dropped when the profile changes; the next read rebuilds from the
-- profile now in force.
if AA.Events and AA.Events.On then
    AA.Events:On("CONFIG_PROFILE_CHANGED", function()
        AA._islandDeadSpots, AA._islandHotSpots = nil, nil
    end)
end

return IE
