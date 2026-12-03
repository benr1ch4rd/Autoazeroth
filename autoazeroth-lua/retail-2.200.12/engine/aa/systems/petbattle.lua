-- aa/systems/petbattle.lua
-- AA.PetBattle -- the pet battle FSM.
--
-- IDLE -> PREPARE -> HEALING -> TRAVELING -> ENGAGING -> BATTLING -> POSTBATTLE -> PREPARE ...
--
-- Driven by its own 0.3s OnUpdate tick (plain CreateFrame("Frame"), matching
-- V1 -- see aa/systems/pb_api.lua's Host.CreateEventFrame for the ONE place
-- that touches real pet-battle EVENTS; this file's tick frame is not that).
-- Gated on AA.running and not AA.paused, AND on this module's own _running
-- flag -- inert until :Start() is called.
--
-- Everything client-facing routes through the modules this composes, per the
-- design spec (docs/superpowers/specs/2026-08-18-petbattle-bakhushek-
-- powerlevel-design.md, sections 5-6 and the Phase 0 findings):
--   AA.PBApi     the only C_PetBattles / C_PetJournal caller
--   AA.PBScript  the PBS/tdBattlePetScript-compatible per-turn brain
--   AA.PBTeam    pet + ability loadout loader
--   AA.PetBattleData  the encounter registry (Bakhushek is entry one)
--
-- The decision functions (IsUnwinnable, CarryAtRisk, DecideHeal) are pure --
-- they read state and return an answer, they never touch the client -- so
-- they are testable offline; see tools/test_petbattle.lua.
local Host, AA = ...

local PetBattle = { name = "PetBattle" }

-- ---------------------------------------------------------------------------
-- Config. V2 has no Config:RegisterDefaults; every AA.Config:Get carries an
-- explicit default at the call site (bundled into one table, fishing.lua's
-- cfg()/DEFAULTS idiom, so this module only ever picks up ONE upvalue for
-- every tuning knob rather than one per constant -- PUC-Lua 5.1 caps a
-- function at 60 upvalues).
-- ---------------------------------------------------------------------------
local DEFAULTS = {
    use_stable_master   = true,
    use_bandages        = true,
    use_revive_spell    = true,
    stop_at_level       = 90,
    engage_range        = 5,
    arrive_timeout      = 60,
    -- Stable-master revive price, in COPPER. 10 silver as measured by the owner
    -- 2026-08-19. A key rather than a literal so a price change is an edit, and
    -- so the panel's "gold spent" figure can never silently drift from reality
    -- without someone choosing it. See GetStats for why this is not a
    -- GetMoney() delta.
    revive_cost_copper  = 1000,
    -- Which battle master to farm, by Encounters[].key. Empty means "the first
    -- runnable one", which is also the fallback when a saved key no longer
    -- exists -- see PetBattle:SelectedEncounter.
    encounter           = "bakhushek",
    -- Consecutive arrive_timeouts in ENGAGING before the run gives up. A stall
    -- is normally transient (tamer contested, respawning, gossip not yet
    -- offered), so each one retries via PREPARE; this only stops a run that is
    -- getting nowhere. Counter resets on every completed battle, so a farm that
    -- is making progress can never accumulate its way into a stop.
    engage_max_retries  = 5,
    -- Heal when a carry drops to or below this % health, not only when one has
    -- DIED (owner, 2026-08-19). 0 disables the check and restores the old
    -- death-only behaviour.
    --
    -- 50 because that is the threshold CarryAtRisk already uses for "this carry
    -- is in trouble", so the farm acts on the same number it was already
    -- measuring rather than introducing a second, different idea of "low".
    heal_below_pct      = 50,
    -- RUNAWAY-LOOP BACKSTOP on stable-master spending. **0 = unlimited, and 0 is
    -- the default** (owner, 2026-08-19: "it should be unlimited use of heal pets
    -- via tirren until we are level 90").
    --
    -- It was 20, which was wrong twice over: at ~10s a revive it capped spending
    -- at 2 gold -- negligible as protection -- while being low enough that an
    -- overnight farm hit it and silently lost its best heal source mid-run.
    --
    -- THE REAL STOP CONDITION IS stop_at_level, not a purchase count. The farm
    -- ends when the character reaches the configured level; gold spent on the way
    -- is a COST TO REPORT, not a limit to enforce -- see GetStats, which tracks
    -- revives and spend and surfaces both on the Stats tab.
    --
    -- Any value > 0 re-arms the backstop that caught the 2026-08-18 runaway (a
    -- missing purchase latch re-accepting the fee popup every 0.3s tick for 73+
    -- seconds, spending gold each time). That latch bug is fixed, so this is
    -- belt-and-braces and settable in the panel.
    max_heal_purchases = 0,
}
local function cfg(key)
    return AA.Config:Get("petbattle." .. key, DEFAULTS[key])
end

-- A live position this close to the origin is a FAILED READ, not a location --
-- nothing legitimately stands on (0,0,0). Declared up here because both the
-- encounter and the healer position guards use it, and a local declared beside
-- only one of them is nil inside the other (measured: the offline suite caught
-- exactly that, "attempt to compare number with nil").
local LIVE_POS_MIN_SANE = 1.0   -- yards from (0,0,0)

local function log(level, fmt, ...)
    if AA.Log and AA.Log[level] then pcall(AA.Log[level], AA.Log, "PetBattle", fmt, ...) end
end

-- ---------------------------------------------------------------------------
-- Object helpers -- copied idiom from aa/systems/interact.lua, which is
-- proven. A later task calls all three directly (AA.PetBattle._pointerOf /
-- _livePos / _liveRange), so they are attached to the module table, not left
-- as pure file-locals.
-- ---------------------------------------------------------------------------
local function _pointerOf(obj)
    return rawget(obj, "truePointer") or rawget(obj, "pointer") or obj
end

local function _playerPos()
    local f = Host.ObjectPosition
    if type(f) ~= "function" then return nil end
    local ok, x, y, z = pcall(f, "player")
    if not ok or type(x) ~= "number" then return nil end
    return x, y, z
end

-- LIVE position: ObjectPosition(pointer) under pcall, falling back to
-- obj.position() then obj.x/y/z.
local function _livePos(obj)
    if type(obj) ~= "table" then return nil end
    local ptr = rawget(obj, "truePointer") or rawget(obj, "pointer")
    if ptr and type(Host.ObjectPosition) == "function" then
        local ok, x, y, z = pcall(Host.ObjectPosition, ptr)
        if ok and type(x) == "number" then return x, y, z end
    end
    local ok2, x2, y2, z2 = pcall(function() return obj.position() end)
    if ok2 and type(x2) == "number" then return x2, y2, z2 end
    if type(obj.x) == "number" then return obj.x, obj.y, obj.z end
    return nil
end

-- Distance from the player's LIVE position to `obj`'s live position. A nil
-- range must NEVER be treated as in-range -- every caller below checks
-- `dist == nil or dist > range`, never the inverse.
local function _liveRange(obj)
    local px, py, pz = _playerPos()
    if not px then return nil end
    local ox, oy, oz = _livePos(obj)
    if type(ox) ~= "number" then return nil end
    local dx, dy, dz = ox - px, oy - py, (oz or pz) - pz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Distance from the player's LIVE position to a plain {x,y,z} destination
-- (encounter.pos, Healer.pos) -- same "never nil-as-in-range" contract.
local function _distTo(x, y, z)
    local px, py, pz = _playerPos()
    if not px or type(x) ~= "number" then return nil end
    local dx, dy, dz = x - px, y - py, (z or pz) - pz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

PetBattle._pointerOf = _pointerOf
PetBattle._livePos   = _livePos
PetBattle._liveRange = _liveRange

-- ---------------------------------------------------------------------------
-- Decision functions. Pure: they read self._encounter / AA.PBApi / AA.Config
-- and return an answer; they never call a protected action. Exposed as
-- methods so tools/test_petbattle.lua can exercise them with fakes and no
-- client at all.
-- ---------------------------------------------------------------------------

-- Merge the in-battle dead-slot OBSERVER (deadSlots, populated only while a
-- battle is running) with the JOURNAL (PBApi.JournalDeadSlots(), authoritative
-- and always readable -- the observer is empty after a /reload or at the very
-- start of a fresh session). Returns merged[slot]=true map, aliveCount.
function PetBattle:_mergedDead(deadSlots)
    local merged, alive = {}, 3
    local api = AA.PBApi
    local journalDead
    if api and api.JournalDeadSlots then
        local jd, al = api.JournalDeadSlots()
        journalDead = jd
        if type(jd) == "table" then
            for slot in pairs(jd) do merged[slot] = true end
        end
        if type(al) == "number" then alive = al end
    end

    -- The journal is authoritative for CURRENT liveness; the in-battle
    -- observer (self._deadSlots) exists only to catch a death DURING a
    -- battle, where a journal read can lag the live fight. A union can only
    -- ever ADD dead slots, so out of battle -- where the journal is ground
    -- truth -- a clean journal (no dead slots reported) must drop any stale
    -- observer entry rather than let it override forever.
    --
    -- MEASURED live (fix round 8): this parked the bot at Tirren
    -- permanently after a SUCCESSFUL heal -- deadCount=0, alive=3, every
    -- slot 100% HP, and DecideHeal still returned "wait" because the
    -- observer still held a death recorded during the PREVIOUS battle.
    local journalClean = type(journalDead) == "table" and next(journalDead) == nil
    local inBattle = api and api.IsInBattle and api.IsInBattle()
    if journalClean and not inBattle then
        self._deadSlots = {}
        deadSlots = nil
    end

    if type(deadSlots) == "table" then
        for slot in pairs(deadSlots) do merged[slot] = true end
    end
    return merged, alive
end

-- Is the current encounter unwinnable RIGHT NOW?
--   aliveCount <= 0 -> unwinnable, REGARDLESS of require_alive (V1's bug was
--   returning "winnable" whenever an encounter declared no require_alive
--   list, even with a fully wiped team).
--   Otherwise unwinnable only when EVERY require_alive slot is dead.
function PetBattle:IsUnwinnable(deadSlots)
    local merged, alive = self:_mergedDead(deadSlots)
    if (alive or 0) <= 0 then return true end
    local enc = self._encounter
    local req = enc and enc.require_alive
    if type(req) ~= "table" or #req == 0 then return false end
    for i = 1, #req do
        if not merged[req[i]] then return false end
    end
    return true
end

-- True only when a required carry is dead AND a SURVIVING required carry
-- reads <= 50%. An unreadable HP (nil from SlotHealthPct) is NEVER treated
-- as low -- only a confirmed low read trips this.
function PetBattle:CarryAtRisk(deadSlots)
    local enc = self._encounter
    local req = enc and enc.require_alive
    if type(req) ~= "table" or #req == 0 then return false end
    local merged = self:_mergedDead(deadSlots)
    local anyDead, anyLowAlive = false, false
    local api = AA.PBApi
    for i = 1, #req do
        local slot = req[i]
        if merged[slot] then
            anyDead = true
        else
            local pct = api and api.SlotHealthPct and api.SlotHealthPct(slot)
            if pct ~= nil and pct <= 50 then anyLowAlive = true end
        end
    end
    return anyDead and anyLowAlive
end

-- Which heal source to use, or "none"/"wait". Performs NO action.
-- Order: stable_master (if enabled) -> bandage (if enabled and in bags) ->
-- revive (if enabled and off cooldown) -> "wait" if something is dead and
-- nothing usable -> "none" if nothing is dead.
--
-- `skip` is an optional internal escalation aid (NOT part of the documented
-- single-arg contract every offline test calls): the HEALING tick marks a
-- source skip[name]=true after it actually fails to execute this pass, so a
-- source that just failed doesn't get chosen again ahead of the next one in
-- line. Callers that omit it (every offline test) get the plain, order-only
-- decision described above.
-- FIND THE HEALER BY NPC ID FIRST (owner, 2026-08-19: "enable the healer NPC ID
-- similar to Tirren to be put into individual battle scripts, so then we know
-- who to go to, where they are via OM, and then this is automated").
--
-- The battle master has always been found by id (NearestById); the healer was
-- found by NAME, which is the weaker of the two for a reason that would only
-- have shown up on someone else's client: names are LOCALISED. "Beastmaster
-- Tirren" matches nothing on a German or French client, so the stable-master
-- heal would silently never be found and every farm would fall back to bandages
-- with no error to explain it.
--
-- Order: id (stable, locale-proof) -> name (works today, kept as the fallback
-- for a healer whose id has not been captured yet).
--
-- AUTO-DISCOVERY. When the name path succeeds we read the id off the object and
-- log it once, so filling in `npc =` for a newly added healer is a matter of
-- reading the log rather than hunting an id externally. It is only logged, never
-- written back -- the data file is source, and a bot that edits its own data is
-- how the position corruption happened.
function PetBattle:_findHealer(OM, H)
    if not (OM and H) then return nil end
    if H.npc and OM.NearestById then
        local byId = OM:NearestById("units", H.npc)
        if byId then return byId end
    end
    if H.name and OM.NearestByName then
        local byName = OM:NearestByName("units", H.name)
        if byName and not H.npc and not self._healerIdLogged then
            self._healerIdLogged = true
            local id = tonumber(rawget(byName, "id"))
            if id then
                log("Info", "healer '%s' found by name -- its npc id is %d;"
                    .. " add `npc = %d` to this encounter's healer to make the"
                    .. " lookup locale-proof.", tostring(H.name), id, id)
            end
        end
        return byName
    end
    return nil
end

-- Cache the healer's live position on the FSM, NOT in the data record.
--
-- This had the identical bug the encounter position had: `H.pos.x, H.pos.y,
-- H.pos.z = x, y, z` guarded only by `type(x) == "number"`, so one zeroed read
-- overwrote Tirren's measured position permanently. Same fix, same reasoning --
-- see _noteLivePos.
function PetBattle:_noteHealerPos(H, x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" then return end
    if math.abs(x) < LIVE_POS_MIN_SANE and math.abs(y) < LIVE_POS_MIN_SANE then
        log("Debug", "ignoring implausible live position (%.1f, %.1f) for healer %s",
            x, y, tostring(H and H.name))
        return
    end
    self._liveHealerPos = self._liveHealerPos or {}
    self._liveHealerPos.x, self._liveHealerPos.y, self._liveHealerPos.z =
        x, y, (type(z) == "number" and z or nil)
end

-- Where the healer is: the live sighting when we have one, else the seed.
function PetBattle:_healerPos(H)
    local lp = self._liveHealerPos
    if lp and type(lp.x) == "number" then return { x = lp.x, y = lp.y, z = lp.z } end
    if H and H.pos and type(H.pos.x) == "number" then
        return { x = H.pos.x, y = H.pos.y, z = H.pos.z }
    end
    return nil
end

-- The stable master for the CURRENT encounter, or nil when this master has none
-- (owner, 2026-08-19: "tirren is ONLY for bakhushek").
--
-- Tirren is a neighbour of Bakhushek's, not a facility the farm can reach from
-- anywhere -- so the healer is a property of the encounter. A master without one
-- heals with bandages and Revive Battle Pets, which work at any tamer.
--
-- Falls back to the legacy global for a hand-built encounter table that predates
-- the move; aa/data/petbattle.lua points that alias at Bakhushek's own healer so
-- the two cannot disagree.
function PetBattle:Healer()
    local enc = self._encounter
    if enc and type(enc.healer) == "table" then return enc.healer end
    if enc then return nil end
    return AA.PetBattleData and AA.PetBattleData.Healer
end

-- Is any carry hurt enough that the NEXT fight is worth pre-empting?
--
-- Checks the require_alive carries when the encounter names them, else all three
-- slots -- a strategy that declares no carries still has pets that can die.
-- Dead slots are skipped: those are already answered by anyDead below, and a
-- dead pet reads 0% which would otherwise double-count as "low".
--
-- An UNREADABLE hp (nil) is never treated as low. Same rule as CarryAtRisk: only
-- a confirmed low read trips this, so a failed read costs a heal we did not need
-- rather than a fight we could not win.
function PetBattle:_anyCarryLow(merged)
    local threshold = cfg("heal_below_pct")
    if type(threshold) ~= "number" or threshold <= 0 then return false end
    local api = AA.PBApi
    if not (api and api.SlotHealthPct) then return false end

    local enc = self._encounter
    local req = enc and enc.require_alive
    if type(req) ~= "table" or #req == 0 then req = { 1, 2, 3 } end

    for i = 1, #req do
        local slot = req[i]
        if not (merged and merged[slot]) then
            local pct = api.SlotHealthPct(slot)
            if pct ~= nil and pct <= threshold then return true end
        end
    end
    return false
end

function PetBattle:DecideHeal(deadSlots, skip)
    skip = skip or {}
    local merged, alive = self:_mergedDead(deadSlots)
    local anyDead = next(merged) ~= nil or (alive or 3) <= 0

    -- HEAL BEFORE THE DEATH, NOT AFTER IT (owner 2026-08-19).
    --
    -- This used to return "none" unless something was already DEAD, which meant
    -- a pet at 5% was treated exactly like a pet at 100% and the farm only ever
    -- healed after a fight had already gone badly.
    --
    -- The economics say otherwise now that heals are unlimited: Beastmaster
    -- Tirren stands ~11 yards from Bakhushek, so a heal round trip is on the
    -- order of 10-15s, while a lost or dragged-out battle costs a full ~45s
    -- cycle and its XP. Spending seconds to avoid losing a minute is the cheap
    -- trade, and at 10 silver the gold never enters into it -- which is exactly
    -- why the purchase cap defaults to unlimited (see max_heal_purchases).
    --
    -- Checked HERE rather than in the HEALING tick so it applies to every heal
    -- source, and so PREPARE decides it between battles -- standing next to the
    -- healer already, with no fight to interrupt.
    if not anyDead and not self:_anyCarryLow(merged) then return "none" end

    -- self._healStableMasterDisabled is the circuit breaker (part 3): once
    -- tripped it stays tripped for the rest of the SESSION, independent of
    -- `skip`, which is only per-HEALING-visit and gets reset every time
    -- PREPARE hands off to a fresh HEALING visit.
    -- ONLY when THIS master has a stable master beside it. Offering it otherwise
    -- would send the farm walking to another zone's healer.
    if cfg("use_stable_master") and self:Healer()
       and not skip.stable_master and not self._healStableMasterDisabled then
        return "stable_master"
    end

    local api = AA.PBApi
    if cfg("use_bandages") and not skip.bandage then
        local count = api and api.BandageCount and api.BandageCount() or 0
        if count > 0 then return "bandage" end
    end

    if cfg("use_revive_spell") and not skip.revive then
        local ready = api and api.ReviveReady and api.ReviveReady()
        if ready then return "revive" end
    end

    return "wait"
end

-- ---------------------------------------------------------------------------
-- Gossip helpers (stable master heal + battle start). Bare C_GossipInfo calls
-- -- matches the established precedent (aa/systems/wq_work.lua's
-- attemptGossipAccept), which is not routed through Unlock. The fee-popup
-- Button1:Click() is confirmed working from tainted context (Phase 0, Q6).
-- ---------------------------------------------------------------------------
function PetBattle:_healSelectGossip(H)
    local gi = C_GossipInfo
    if type(gi) ~= "table" or type(gi.GetOptions) ~= "function" then return false end
    local ok, opts = pcall(gi.GetOptions)
    if not ok or type(opts) ~= "table" or #opts == 0 then return false end

    if not self._healGossipLogged then
        self._healGossipLogged = true
        for i, o in ipairs(opts) do
            pcall(function()
                log("Info", "healing gossip option %d: id=%s text=%s",
                    i, tostring(o.gossipOptionID), tostring(o.name))
            end)
        end
    end

    local matches = (type(H.gossip_match) == "table") and H.gossip_match or {}
    local pick
    for _, o in ipairs(opts) do
        local nm = type(o) == "table" and o.name
        if type(nm) == "string" then
            local low = nm:lower()
            for _, m in ipairs(matches) do
                if type(m) == "string" and low:find(m:lower(), 1, true) then pick = o; break end
            end
        end
        if pick then break end
    end
    if not pick and H.gossip_index then pick = opts[H.gossip_index] end
    if not pick or pick.gossipOptionID == nil then return false end

    return pcall(gi.SelectOption, pick.gossipOptionID) and true or false
end

function PetBattle:_healAcceptPopup(H)
    local which = H.popup_which or "GOSSIP_CONFIRM"
    for i = 1, 4 do
        local pop = AA.Host["StaticPopup" .. i]
        if pop and pop.IsShown and pop:IsShown() then
            local ok, w = pcall(function() return pop.which end)
            if ok and w == which then
                local btn = AA.Host["StaticPopup" .. i .. "Button1"]
                if btn and btn.Click then
                    pcall(function() btn:Click() end)
                    return true
                end
            end
        end
    end
    return false
end

-- Drive one HEALING tick's worth of the stable-master flow: walk into range,
-- interact at most once per second, drive gossip, accept the fee popup.
-- Returns false only on a HARD failure (no Healer configured); nil while
-- still in progress (not a failure -- keep trying).
-- How long to wait for a purchase to actually clear the dead state before
-- concluding it did not take and falling back to the next heal source.
local HEAL_VERIFY_WINDOW = 5

function PetBattle:_healAtStableMaster()
    -- Circuit breaker (part 3): tripped permanently for the session once
    -- max_heal_purchases is reached -- see DecideHeal, which also refuses to
    -- choose "stable_master" once this is set, so this is belt and braces.
    if self._healStableMasterDisabled then return false end

    local H = self:Healer()
    if not H then
        log("Warn", "healing: no Healer configured in AA.PetBattleData")
        return false
    end

    -- Per-visit purchase latch (part 1): already bought for this HEALING
    -- visit -- do NOT select the gossip option or accept the popup again.
    -- Verify with a bounded window (part 2) instead of re-buying; re-
    -- purchasing is never the answer to a heal that did not take.
    if self._healPurchased then
        -- Fix round 8: verify against the JOURNAL directly (AnyPetDead --
        -- authoritative for CURRENT liveness), never the merged/observer
        -- view. The merged view is exactly the thing that was stale here --
        -- reading it back to decide "did the purchase work" is asking the
        -- question using the same data that is wrong. A "checked" flag
        -- distinguishes a real false-y answer from the API being
        -- unavailable, so an unreadable journal falls through to the timed
        -- wait below rather than being treated as verified-healthy.
        local api = AA.PBApi
        local checked, anyDead = false, true
        if api and api.AnyPetDead then
            anyDead = api.AnyPetDead()
            checked = true
        end
        if checked and not anyDead then
            self._healPurchased = false
            self._healVerifyDeadline = nil
            self._deadSlots = {}
            return true -- verified: the heal worked
        end

        local now = (GetTime and GetTime()) or 0
        if now >= (self._healVerifyDeadline or 0) then
            log("Warn", "healing: stable master purchase did not clear the dead state "
                .. "within %ds -- not re-buying, falling back to the next heal source",
                HEAL_VERIFY_WINDOW)
            self._healPurchased = false
            self._healVerifyDeadline = nil
            return false
        end
        return nil -- still inside the verify window
    end

    -- Belt and braces (part 4): re-confirm something actually needs healing
    -- right before spending, independent of DecideHeal's own check moments
    -- earlier in the same tick. Never buy on a stale/racy "dead" reading.
    local deadSlots = self._deadSlots or {}
    local merged, alive = self:_mergedDead(deadSlots)
    -- MUST ASK THE SAME QUESTION DecideHeal ASKED. This check is deliberately
    -- independent of DecideHeal, but independent means "re-derived", NOT
    -- "different" -- and for one session on 2026-08-19 it was different.
    --
    -- When heal_below_pct landed, DecideHeal learned to heal a LOW carry, and
    -- this re-check still only knew about DEAD ones (CarryAtRisk requires a
    -- death as well as a low pet, so with nothing dead it is false). The two
    -- disagreed and the FSM livelocked: DecideHeal returned "stable_master",
    -- this returned "nothing to spend on", HEALING never advanced and never
    -- exited. MEASURED: 7.5 minutes with a carry at 21.8% health, no movement,
    -- no log line -- the farm simply stopped between battles.
    --
    -- So _anyCarryLow is asked here too. Two guards that must agree should read
    -- from one shared predicate, not two hand-written approximations of it.
    local needsHeal = next(merged) ~= nil or (alive or 3) <= 0
        or self:CarryAtRisk(deadSlots) or self:_anyCarryLow(merged)
    if not needsHeal then
        return true -- nothing to spend on; the next tick's DecideHeal will
                     -- see "none" and leave HEALING
    end

    -- Circuit breaker check (part 3): counted and logged BEFORE the spend,
    -- with a running total, so the cost is visible in the log rather than in
    -- a gold total after the fact.
    local maxPurchases = cfg("max_heal_purchases")
    self._healPurchaseCount = self._healPurchaseCount or 0
    if type(maxPurchases) == "number" and maxPurchases > 0
       and self._healPurchaseCount >= maxPurchases then
        self._healStableMasterDisabled = true
        log("Warn", "healing: stable master purchase cap reached (%d of max %d this session) "
            .. "-- disabling this heal source for the rest of the session, "
            .. "falling back to bandages/Revive",
            self._healPurchaseCount, maxPurchases)
        return false
    end

    local OM = AA.ObjectManager
    local obj = self:_findHealer(OM, H)
    if obj then
        self:_noteHealerPos(H, _livePos(obj))
    end

    local range = cfg("engage_range")
    -- Live sighting first, then the seed -- never the data record itself, so a
    -- bad read cannot become permanent (see _healerPos / _noteHealerPos).
    local hpos = self:_healerPos(H)
    local dist = obj and _liveRange(obj) or (hpos and _distTo(hpos.x, hpos.y, hpos.z))

    local waitingOnNav = false
    if dist == nil or dist > range then
        -- The healer is typically a few yards from its tamer (Tirren is ~11yd
        -- from Bakhushek) -- see PetBattle:_closeGap for the movement policy
        -- _closeGap routes through AANav (owner rule: AANav does ALL pathing,
        -- same map included) -- see its header.
        if hpos then
            self._healGap = self._healGap or {}
            waitingOnNav = self:_closeGap(hpos, nil, self._healGap)
        end
    else
        if AA.Navigation and AA.Navigation:IsNavigating() then AA.Navigation:Stop() end
        self._healGap = nil
    end

    -- Backstop (round 1, kept): a leg was issued and is moving us -> wait;
    -- it could not be issued at all (no AA.Navigation, or the route
    -- failed) while still beyond the gate -> interact anyway (ObjectInteract
    -- has its own click-to-move for the last stretch). Never sit waiting on
    -- a mover that already gave up.
    if waitingOnNav then return nil end
    if not obj then return nil end -- nothing to interact with yet (no live handle)

    local now = (GetTime and GetTime()) or 0
    if not self._healLastInteractAt or (now - self._healLastInteractAt) >= 1.0 then
        self._healLastInteractAt = now
        pcall(function() AA.Host.Unlock(AA.Host.ObjectInteract, _pointerOf(obj)) end)
    end

    self:_healSelectGossip(H)
    local bought = self:_healAcceptPopup(H)
    if bought then
        -- Latch immediately (part 1) -- this is the only place money is
        -- spent, and no further select/accept happens for this visit no
        -- matter how many more ticks HEALING runs.
        self._healPurchased = true
        self._healPurchaseCount = self._healPurchaseCount + 1
        self._stats.revives = (self._stats.revives or 0) + 1
        self._healVerifyDeadline = ((GetTime and GetTime()) or 0) + HEAL_VERIFY_WINDOW
        -- "1 of max 0" read as a bug when the cap is off; say what 0 means.
        log("Info", "stable master heal purchased (%d this session, %s)",
            self._healPurchaseCount,
            (type(maxPurchases) == "number" and maxPurchases > 0)
                and ("max " .. maxPurchases) or "no cap")
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Battle-start gossip. Prefers the encounter's captured gossip_option_id
-- (Bakhushek: 107097, "Begin pet battle.", measured live 2026-08-18) and
-- falls back to a text match on "pet battle" -- same shape as
-- Healer.gossip_option_id / gossip_match in aa/data/petbattle.lua.
-- ---------------------------------------------------------------------------
local function _driveBattleGossip(enc)
    local gi = C_GossipInfo
    if type(gi) ~= "table" or type(gi.GetOptions) ~= "function" then return end
    local ok, opts = pcall(gi.GetOptions)
    if not ok or type(opts) ~= "table" then return end

    local wantId = enc and enc.gossip_option_id
    if wantId ~= nil then
        for _, o in ipairs(opts) do
            if type(o) == "table" and o.gossipOptionID == wantId then
                pcall(gi.SelectOption, wantId)
                return
            end
        end
    end

    for _, o in ipairs(opts) do
        local nm = type(o) == "table" and o.name
        if type(nm) == "string" and nm:lower():find("pet battle", 1, true) then
            if o.gossipOptionID ~= nil then pcall(gi.SelectOption, o.gossipOptionID) end
            return
        end
    end
end

-- ---------------------------------------------------------------------------
-- State transition logging.
-- ---------------------------------------------------------------------------
function PetBattle:_setState(s)
    local old = self._state
    self._state = s
    if old ~= s then log("Debug", "state %s -> %s", tostring(old), tostring(s)) end
end

-- ---------------------------------------------------------------------------
-- Battle-already-in-progress check -- MUST run at the top of every tick,
-- before dispatching to any state handler. MEASURED live: once a battle
-- starts, the character is DISPLACED to a battle position (10.01yd from the
-- encounter position -- just past the TRAVELING handoff radius) and the
-- tamer drops out of the object manager entirely (NearestById returns nil
-- mid-battle). So TRAVELING/ENGAGING are structurally unable to notice or
-- hand off on their own once a fight is running -- the bot just burns
-- arrive_timeout and stops. A battle can start from a gossip WE drove, or
-- because the player started one manually; either way, a bot that is
-- fighting must never be trying to walk somewhere.
--
-- Pure state dispatch (reads AA.PBApi, sets local fields) -- no protected
-- action -- so it is testable offline; see tools/test_petbattle.lua.
-- ---------------------------------------------------------------------------
function PetBattle:_beginBattleIfNeeded()
    local api = AA.PBApi
    if not (api and api.IsInBattle and api.IsInBattle()) then return false end
    if self._state == "BATTLING" then return false end

    local enc = self._encounter
    local prog
    if enc and AA.PBScript and enc.script then
        local ok, p = pcall(AA.PBScript.Compile, enc.script)
        if ok then prog = p end
    end
    self._prog = prog
    self._ctx = api.BuildCtx and api.BuildCtx() or nil
    if api.ResetBattle then api.ResetBattle() end
    -- Arm the turn latch from the live "is it our turn" signal. Adopting a
    -- battle that was already running (a /reload mid-fight, or starting the
    -- bot mid-fight) means PET_BATTLE_OPENING_START fired before our event
    -- frame existed -- the event latch never armed and never will (the
    -- battle is waiting on US, so no further event arrives). MEASURED: this
    -- was a permanent deadlock without the arm (SkipAvailable=true,
    -- CanAct=false, every event counter zero, HP unchanged for 78s).
    if api.ArmIfWaiting then
        local armed = api.ArmIfWaiting()
        if armed then log("Info", "adopted battle: turn latch armed from live input state") end
    end
    self._deadSlots = {}
    self._stats.battles = (self._stats.battles or 0) + 1
    -- RELEASE THE MOVER BEFORE THE FIGHT (owner-reported 2026-08-19: "how did we
    -- get stuck recovery? we are literally just walking forwards, pet battle,
    -- walk forwards").
    --
    -- ENGAGING closes the last yards with _closeGap -> AANav, and nothing here
    -- used to release that goal. A pet battle ROOTS the character,
    -- so the goal stayed live against a character that physically cannot move:
    -- Steering re-issued, saw the position unchanged, and escalated all the way
    -- to "stuck recovery exhausted (5 attempts) at (-679, 2121)" -- 7 yards from
    -- the tamer, i.e. just outside engage_range, which is exactly where the last
    -- MoveTo would have been aimed.
    --
    -- Nothing was actually stuck. The mover was right that it had not moved and
    -- wrong about why, and it cannot tell the difference on its own -- so the
    -- state that KNOWS a battle just started is the one that has to say stop.
    -- Cheap and idempotent, so calling it on a battle we merely adopted (a
    -- /reload mid-fight) is harmless.
    self:_stopMoving()
    log("Info", "battle already in progress (was %s) -- switching to BATTLING", tostring(self._state))
    self:_setState("BATTLING")
    return true
end

-- How long a single close-gap leg may sit "active" without Steering's own
-- onDone callback ever firing before we give up waiting and re-issue.
-- Steering already has its own in-leg stuck-recovery ladder (see
-- steering.lua's Follow/_tick); this is a belt-and-braces OUTER bound so
-- _closeGap itself can never wait forever even if that never resolves.
local CLOSE_GAP_STALL = 20

-- === THE LIVE POSITION IS FSM STATE, NOT DATA (fixed 2026-08-19) =========
--
-- This used to write the live NPC position straight back into the encounter
-- record: `enc.pos.x, enc.pos.y, enc.pos.z = x, y, z`, guarded only by
-- `type(x) == "number"`.
--
-- ZERO IS A NUMBER. One soft-failed read -- a despawn mid-tick, a stale pointer,
-- ObjectPosition returning zeros rather than nil -- wrote (0,0,0) over
-- Bakhushek's measured seed position, IN THE SHARED DATA TABLE
-- (AA.PetBattleData.Encounters[1] itself, confirmed live: `same_table=true`).
-- Nothing could restore it short of a /reload, and the next run would have
-- pathed 2,173 yards to the map origin. Found by the owner asking "where's it
-- going?" -- the bot was stopped, or it would have walked there.
--
-- Two separate mistakes, so two fixes:
--
-- 1. CACHE IN FSM STATE. The data record is the SEED and stays pristine; the
--    live refinement lives on self and dies with the run. A bad read can now
--    cost at most one attempt instead of the whole session.
-- 2. VALIDATE. A position at or near the origin is never a real NPC position on
--    these maps, and it is the exact shape a failed read takes. Reject it and
--    keep the last good answer.

function PetBattle:_noteLivePos(enc, x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" then return end
    -- Guard the ORIGIN specifically, not "any small number": these maps have
    -- legitimate small coordinates, but nothing legitimately sits on (0,0,0).
    if math.abs(x) < LIVE_POS_MIN_SANE and math.abs(y) < LIVE_POS_MIN_SANE then
        log("Debug", "ignoring implausible live position (%.1f, %.1f) for %s",
            x, y, tostring(enc and enc.name))
        return
    end
    self._liveTargetPos = self._liveTargetPos or {}
    self._liveTargetPos.x, self._liveTargetPos.y, self._liveTargetPos.z = x, y, (type(z) == "number" and z or nil)
end

-- Where to walk: the live sighting when we have a good one, else the seed from
-- the data file. Never returns the data table itself, so no caller can mutate
-- the seed by accident -- which is how this broke in the first place.
function PetBattle:_targetPos(enc)
    local lp = self._liveTargetPos
    if lp and type(lp.x) == "number" then return { x = lp.x, y = lp.y, z = lp.z } end
    if enc and enc.pos and type(enc.pos.x) == "number" then
        return { x = enc.pos.x, y = enc.pos.y, z = enc.pos.z }
    end
    return nil
end

-- Release BOTH movers and forget the gap trackers. Both halves matter: Steering
-- holds the key-steer goal that _closeGap issued, Navigation holds a route if the
-- approach crossed a map, and a stale _travelGap/_engageGap would make the next
-- _closeGap think it had already issued a move that is no longer running.
--
-- Every call is guarded -- this runs at the start of a battle, and a movement
-- module throwing there would take the fight with it.
function PetBattle:_stopMoving()
    -- Method-existence checked separately from the call, matching
    -- bot_move.lua:252's shape: `AA.Steering:IsActive()` on a host that does not
    -- define IsActive throws INSIDE the pcall, which would swallow the Stop with
    -- it and leave the goal running -- the exact bug this function exists to fix.
    pcall(function()
        local ST = AA.Steering
        if ST and ST.Stop and (not ST.IsActive or ST:IsActive()) then
            ST:Stop()
        end
    end)
    pcall(function()
        if AA.Navigation and AA.Navigation.IsNavigating and AA.Navigation:IsNavigating() then
            AA.Navigation:Stop()
        end
    end)
    self._travelGap, self._engageGap, self._healGap = nil, nil, nil
end

-- Close the gap to a fixed world destination `dest` ({x,y,z}).
--
-- === AANAV DOES THE PATHING. ALL OF IT. (owner, 2026-08-20) ==============
--
-- "aanav is used for all pathing, bot tells it where it is, where it wants to
-- go, then we follow the route it gives us. plain and simple. this is to ensure
-- we can avoid objects and know when to turn etc."
--
-- THIS FUNCTION USED TO GATE THAT ON A MAP CHANGE. AANav was asked only when
-- `crossMap` was true; on one map it fell through to AA.Steering:MoveTo. The pet
-- battler never changes map -- Bakhushek and Tirren are ~11 yards apart on 2444
-- -- so it NEVER used AANav, straight-lined every approach, and ground into the
-- building beside them for hours until stuck recovery gave up.
--
-- Why the old note here ("Steering:MoveTo already asks AA.Engine.path for a real
-- route first") did not hold: that is the engine's pathfinder, not AANav, and it
-- answers a failure with `{start, end}` -- two points, which IS the straight
-- line. Steering accepts anything with `#res >= 2`, so it cannot tell a real
-- corridor from a refusal and its "no path" warning never fires.
--
-- MEASURED 2026-08-20, same coordinates, both pathfinders:
--     LN.path (engine wrapper)  -> ok=true, pts=2            <- a straight line
--     AANav /session/start -> status=ok, partial=false, corridor=true,
--                             total_waypoints=4, total_distance=9.96
-- Four waypoints for a ten-yard move, i.e. it routes AROUND the obstacle. The
-- mesh was never the problem; nothing was asking it.
--
-- Nav:MoveTo is the same-map entry (routes through AA.Travel:Route -> AANav,
-- then follows the corridor); Nav:WorldMoveTo stays for the cross-map case,
-- which a single Steering leg cannot do anyway.
--
-- MUST NOT re-issue a move every tick: a mover restarted three times a second
-- (the 0.3s tick) never arrives -- that is what stalled fix rounds 4 and 6.
-- Issue once, then track in-flight state via Nav:IsNavigating() and the onDone
-- callback; only re-issue once the leg has genuinely ended without arriving, or
-- after CLOSE_GAP_STALL seconds of no progress.
function PetBattle:_closeGap(dest, mapId, state)
    if not dest then return false end

    local nav = AA.Navigation
    if not nav then return false end

    local curMap = AA.GetMapID and AA.GetMapID()
    local crossMap = mapId and curMap and mapId ~= curMap
    if crossMap then
        if not nav.WorldMoveTo then return false end
        if not nav:IsNavigating() then nav:WorldMoveTo(dest.x, dest.y, dest.z, mapId) end
        return nav:IsNavigating() and true or false
    end

    if not nav.MoveTo then return false end
    local now = (GetTime and GetTime()) or 0

    if state.active then
        local stalled = state.issuedAt and (now - state.issuedAt) > CLOSE_GAP_STALL
        if nav:IsNavigating() and not stalled then
            return true -- genuinely still working on it; do NOT re-issue
        end
        if nav:IsNavigating() then
            log("Warn", "close-gap route stalled for %ds -- cancelling and re-issuing", CLOSE_GAP_STALL)
            pcall(function() nav:Stop() end)
        end
        state.active = false
    end

    state.active = true
    state.issuedAt = now
    -- owner tags this move so anything reading movement ownership can see who
    -- asked for it, matching the convention navigation.lua's opts.owner uses.
    nav:MoveTo(dest.x, dest.y, dest.z, function(ok, why)
        state.active = false
        if not ok then
            log("Debug", "close-gap route ended without arriving (%s)", tostring(why))
        end
    end, nil, { owner = "petbattle" })
    return true
end

-- ---------------------------------------------------------------------------
-- RUNNABLE = has a battle script (owner 2026-08-19: "if no script, no team for
-- that person"). A master with position and npc id but no script would walk
-- there, open the gossip and then have nothing to submit on its first turn, so
-- it is listed in the panel greyed out and can never be selected or resolved to.
-- The team is beside the script in the same record, so "no script" and "no team"
-- are the same condition and one check covers both.
-- ---------------------------------------------------------------------------
function PetBattle.IsRunnable(enc)
    return type(enc) == "table"
        and type(enc.script) == "string" and enc.script ~= ""
        and type(enc.team) == "table" and #enc.team > 0
end

-- The encounter the panel's dropdown selected, by key. Exposed because both the
-- FSM and the panel need the same answer, and a second copy of this resolution
-- order would drift from this one.
--
-- FALLS BACK rather than failing: a key saved in a profile can outlive the data
-- entry it names (a master renamed or removed between builds), and the honest
-- response to that is to farm the first runnable master rather than sit IDLE
-- logging about a key the owner has no way to see.
function PetBattle:SelectedEncounter()
    local list = AA.PetBattleData and AA.PetBattleData.Encounters
    if type(list) ~= "table" then return nil end
    local want = cfg("encounter")
    if type(want) == "string" and want ~= "" then
        for i = 1, #list do
            if list[i].key == want and PetBattle.IsRunnable(list[i]) then return list[i] end
        end
    end
    for i = 1, #list do
        if PetBattle.IsRunnable(list[i]) then return list[i] end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- IDLE: pick the target. The registry is a LIST and the panel chooses from it
-- (`petbattle.encounter`); this used to take list[1] unconditionally, which is
-- why adding a second master would have changed nothing on screen.
-- ---------------------------------------------------------------------------
function PetBattle:_tickIdle()
    local enc = self:SelectedEncounter()
    if not enc then
        log("Debug", "no runnable encounter configured in AA.PetBattleData")
        return
    end
    self._encounter = enc
    self:_setState("PREPARE")
end

-- ---------------------------------------------------------------------------
-- PREPARE: heal first if anything needs it; otherwise load the team and move
-- on to TRAVELING. Never travels into a fight with a broken team.
-- ---------------------------------------------------------------------------
function PetBattle:_tickPrepare()
    local deadSlots = self._deadSlots or {}
    local heal = self:DecideHeal(deadSlots)
    if heal ~= "none" then
        self._healSkip = {}
        self._healPurchased = false
        self._healVerifyDeadline = nil
        self._healGap = nil
        self:_setState("HEALING")
        return
    end

    local enc = self._encounter
    if not enc then self:_setState("IDLE"); return end

    local Team = AA.PBTeam
    if not Team then
        log("Warn", "AA.PBTeam is not loaded; cannot load %s", tostring(enc.name))
        self:Stop("AA.PBTeam not loaded")
        return
    end

    local res = Team.Load(enc)
    if not res.ok then
        log("Warn", "team load failed for %s: %s", tostring(enc.name), tostring(res.reason))
        self:Stop("team load failed: " .. tostring(res.reason))
        return
    end
    if type(res.warnings) == "table" then
        for _, w in ipairs(res.warnings) do log("Warn", "team load: %s", tostring(w)) end
    end

    self._travelStart = (GetTime and GetTime()) or 0
    self._travelGap = nil
    self:_setState("TRAVELING")
end

-- ---------------------------------------------------------------------------
-- HEALING: execute whatever DecideHeal chose. Re-enters PREPARE once nothing
-- is dead any more. A failed source is skipped in favor of the next one in
-- the order (see DecideHeal's `skip` parameter); never throws a doomed fight.
-- ---------------------------------------------------------------------------
function PetBattle:_tickHealing()
    local deadSlots = self._deadSlots or {}
    self._healSkip = self._healSkip or {}
    local heal = self:DecideHeal(deadSlots, self._healSkip)

    if heal == "none" then
        -- Clear the latch only when HEALING is left (part 1).
        self._healSkip = {}
        self._healPurchased = false
        self._healVerifyDeadline = nil
        self._healGap = nil
        self._waitLogAt = nil
        self:_setState("PREPARE")
        return
    end

    if heal == "wait" then
        local now = (GetTime and GetTime()) or 0
        if not self._waitLogAt or (now - self._waitLogAt) >= 20 then
            self._waitLogAt = now
            local api = AA.PBApi
            local rem = (api and api.ReviveRemaining and api.ReviveRemaining()) or 0
            local reason = self:IsUnwinnable(deadSlots) and "unwinnable" or "at risk"
            log("Info", "healing: nothing available (%s) -- waiting %ds for Revive Battle Pets",
                reason, math.floor(rem + 0.5))
        end
        return
    end

    local api = AA.PBApi
    if heal == "bandage" then
        local ok = api and api.UseBandage and api.UseBandage()
        if ok then
            self._stats.bandagesUsed = (self._stats.bandagesUsed or 0) + 1
            log("Info", "healing: used a Battle Pet Bandage")
            -- Fix round 8, part 2: a bandage heals + revives instantly, so
            -- whatever the observer held is stale the moment this succeeds --
            -- clear it rather than let a union with a now-outdated entry
            -- block DecideHeal from ever seeing "none" again.
            self._deadSlots = {}
        else
            self._healSkip.bandage = true
        end
        return
    end

    if heal == "revive" then
        local ok = api and api.ReviveAll and api.ReviveAll()
        if ok then
            log("Info", "healing: cast Revive Battle Pets")
            self._deadSlots = {} -- fix round 8, part 2 -- see the bandage branch above
        else
            self._healSkip.revive = true
        end
        return
    end

    if heal == "stable_master" then
        local ok = self:_healAtStableMaster()
        if ok == false then self._healSkip.stable_master = true end
        return
    end
end

-- The client leaves the character ~10.01yd from the encounter position when
-- a battle ENDS (measured 10.012yd exactly), a hair past the 10yd ENGAGING
-- handoff radius, so this branch fires on every single loop. See
-- PetBattle:_closeGap above for the movement policy itself (key-steering,
-- corrected fix round 7).

-- ---------------------------------------------------------------------------
-- TRAVELING: arrival is by DISTANCE TO THE DESTINATION, never IsNavigating()
-- -- standing on the destination re-arms it, which looped V1 forever.
-- ---------------------------------------------------------------------------
function PetBattle:_tickTraveling()
    local enc = self._encounter
    if not enc then self:_setState("IDLE"); return end
    local nav = AA.Navigation
    -- The live sighting when there is one, else the seed -- see _targetPos.
    local tpos = self:_targetPos(enc)
    if not (tpos and nav) then self._engageGap = nil; self:_setState("ENGAGING"); return end

    local dist = _distTo(tpos.x, tpos.y, tpos.z)
    if dist ~= nil and dist <= 10 then
        pcall(function() nav:Stop() end)
        self._travelGap, self._engageGap = nil, nil
        self:_setState("ENGAGING")
        return
    end

    local timeout = cfg("arrive_timeout")
    local now = (GetTime and GetTime()) or 0
    if now - (self._travelStart or now) > timeout then
        log("Warn", "travel to %s timed out after %ds", tostring(enc.name), timeout)
        self:Stop("travel timeout")
        return
    end

    self._travelGap = self._travelGap or {}
    self:_closeGap(tpos, enc.map, self._travelGap)
end

-- ---------------------------------------------------------------------------
-- ENGAGING: resolve the live NPC, self-correct the seeded position, close
-- to engage_range, interact at most once per second, drive gossip until
-- IsInBattle(). Shares the TRAVELING arrival timer as an overall safety net
-- (mirrors V1: nothing here should be able to loop forever unattended).
-- ---------------------------------------------------------------------------
function PetBattle:_tickEngaging()
    local enc = self._encounter
    if not enc then self:_setState("IDLE"); return end

    -- The top-of-tick check in the dispatcher already catches a battle that
    -- started; this is a defensive second look in case _tickEngaging is ever
    -- invoked directly (e.g. a future direct call/test) rather than through
    -- the dispatcher.
    if self:_beginBattleIfNeeded() then return end

    local OM = AA.ObjectManager
    local obj = OM and enc.npc and OM:NearestById("units", enc.npc)
    if obj then
        self:_noteLivePos(enc, _livePos(obj))

        local range = cfg("engage_range")
        local dist = _liveRange(obj)
        local waitingOnNav = false
        if dist == nil or dist > range then
            -- See PetBattle:_closeGap for the movement policy (fix round 7):
            -- _closeGap routes through AANav -- see its header for why same-map
            -- moves must path rather than straight-line.
            self._engageGap = self._engageGap or {}
            waitingOnNav = self:_closeGap(self:_targetPos(enc), nil, self._engageGap)
        else
            if AA.Navigation and AA.Navigation:IsNavigating() then AA.Navigation:Stop() end
            self._engageGap = nil
        end

        -- Backstop (round 1, kept): either already in range, or a move
        -- could not be issued at all (no AA.Navigation, or the route
        -- failed) -- interact anyway. ObjectInteract has its own click-to-
        -- move and covers the last few yards; sitting and waiting on a mover
        -- that already gave up is the "parks near the NPC but never
        -- interacts" bug (V1 precedent, same fix).
        if not waitingOnNav then
            local now = (GetTime and GetTime()) or 0
            if not self._engageLastInteractAt or (now - self._engageLastInteractAt) >= 1.0 then
                self._engageLastInteractAt = now
                pcall(function() AA.Host.Unlock(AA.Host.ObjectInteract, _pointerOf(obj)) end)
            end
            _driveBattleGossip(enc)
        end
    end

    -- RETRY, DO NOT STOP THE RUN (owner 2026-08-19, after a real overnight loss).
    --
    -- This used to call Stop() the first time a re-engage took longer than
    -- arrive_timeout, which ends the ENTIRE farm. Measured: the loop chained five
    -- battles cleanly either side of one 60s stall, so the condition is normally
    -- transient -- the tamer briefly contested by another player, mid-respawn, or
    -- the gossip not offered yet. Answering a temporary block with a permanent
    -- halt is the difference between 500 battles overnight and 1.
    --
    -- So a timeout re-enters PREPARE, which re-heals if needed, re-loads the team
    -- and walks back -- the same path POSTBATTLE takes, and it resets _travelStart
    -- (:671) so the next attempt gets a full window rather than inheriting an
    -- expired one.
    --
    -- A genuinely unrecoverable fault still stops the run: team load failure has
    -- its own Stop() in _tickPrepare, and consecutive timeouts are counted below
    -- so a permanently broken encounter surfaces instead of spinning forever.
    local timeout = cfg("arrive_timeout")
    local now = (GetTime and GetTime()) or 0
    if now - (self._travelStart or now) > timeout then
        self._engageRetries = (self._engageRetries or 0) + 1
        local maxRetries = cfg("engage_max_retries")
        if type(maxRetries) ~= "number" or maxRetries < 1 then maxRetries = 5 end
        if self._engageRetries >= maxRetries then
            log("Warn", "could not start a battle with %s after %d attempts -- stopping",
                tostring(enc.name), self._engageRetries)
            self:Stop("could not start battle")
            return
        end
        log("Warn", "could not start a battle with %s in time -- retry %d/%d",
            tostring(enc.name), self._engageRetries, maxRetries)
        self._engageGap = nil
        self:_setState("PREPARE")
    end
end

-- ---------------------------------------------------------------------------
-- BATTLING: act exactly once per newly-ready turn. A nil descriptor means
-- "no script line matched this tick", NOT an error -- do not lock the turn,
-- or a real submit is never made and the battle jams.
-- ---------------------------------------------------------------------------
function PetBattle:_tickBattling()
    local api = AA.PBApi
    if not (api and api.IsInBattle and api.IsInBattle()) then
        self:_setState("POSTBATTLE")
        return
    end

    local ds = self._deadSlots
    if ds and api.NumPets and api.Exists and api.Health then
        local n = api.NumPets("self") or 0
        for i = 1, n do
            if not ds[i] and api.Exists("self", i) and (api.Health("self", i) or 1) <= 0 then
                ds[i] = true
                -- Counted HERE, at the transition, not from the size of ds:
                -- ds is cleared by every heal, so summing it later would lose
                -- every death that was healed between battles -- which is all
                -- of them.
                self._stats.petsDied = (self._stats.petsDied or 0) + 1
            end
        end
    end

    if not (api.CanAct and api.CanAct()) then return end

    if api.MarkActivePlayed then api.MarkActivePlayed() end
    local desc
    if self._prog and not self._prog:IsEmpty() then
        desc = self._prog:Run(self._ctx)
    end
    if desc then
        if api.Execute then api.Execute(desc) end
        if api.SetActed then api.SetActed() end
        log("Debug", "acted: %s", tostring(desc.src or desc.cmd))
    end
end

-- ---------------------------------------------------------------------------
-- POSTBATTLE: count it, stop at the configured level, else loop.
-- ---------------------------------------------------------------------------
-- Sample player XP and carry-pet levels once per battle. Both are CUMULATIVE
-- counters built from deltas rather than end-minus-start, because both readings
-- reset: player XP drops to ~0 on a level-up, and a pet that hits 25 stops
-- moving. Taking the difference at the end would under-report the first and miss
-- the second entirely.
--
-- Every read is laundered and guarded: UnitXP and the pet journal are prime
-- secret-value candidates under engine taint, and a stats counter is never worth
-- throwing inside the battle loop over.
function PetBattle:_sampleProgress()
    local S = self._stats
    local num = AA.UnwrapNum or function(v) return tonumber(v) end

    -- ---- player XP, accumulated across level-ups ----
    pcall(function()
        local xp  = num(UnitXP and UnitXP("player"))
        local max = num(UnitXPMax and UnitXPMax("player"))
        local lvl = num(UnitLevel and UnitLevel("player"))
        if not (xp and max and max > 0) then return end
        if S.lastXP and S.lastXPMax then
            if xp >= S.lastXP and lvl == S.lastLevel then
                S.xpGained = (S.xpGained or 0) + (xp - S.lastXP)
            else
                -- Levelled: the remainder of the old bar plus the new bar.
                S.xpGained = (S.xpGained or 0) + (S.lastXPMax - S.lastXP) + xp
                S.levelsGained = (S.levelsGained or 0) + 1
            end
        end
        S.lastXP, S.lastXPMax, S.lastLevel = xp, max, lvl
    end)

    -- ---- carry pets reaching 25 ----
    -- Read from the LIVE loadout rather than the encounter's species list: the
    -- species id says which pet was requested, the loadout says which owned copy
    -- is actually in the slot earning the XP.
    pcall(function()
        local J = C_PetJournal
        if not (J and J.GetPetLoadOutInfo and J.GetPetInfoByPetID) then return end
        S.petLevels = S.petLevels or {}
        for slot = 1, 3 do
            local petID = J.GetPetLoadOutInfo(slot)
            if petID then
                local _, _, level = J.GetPetInfoByPetID(petID)
                level = num(level)
                local key = tostring(petID)
                local was = S.petLevels[key]
                if level then
                    -- Count the CROSSING, so a pet already 25 when the run began
                    -- is never counted and one cannot be counted twice.
                    if was and was < 25 and level >= 25 then
                        S.pets25 = (S.pets25 or 0) + 1
                    end
                    S.petLevels[key] = level
                end
            end
        end
    end)
end

function PetBattle:_tickPostbattle()
    self._stats.battles = self._stats.battles or 0
    self._stats.wins = (self._stats.wins or 0) + 1
    self._prog, self._ctx = nil, nil
    self:_sampleProgress()
    -- A completed battle proves the encounter works, so the retry budget starts
    -- fresh. Without this a long farm would accumulate unrelated stalls hours
    -- apart and eventually stop itself for no present reason.
    self._engageRetries = 0

    local stopLevel = cfg("stop_at_level")
    if type(stopLevel) == "number" and stopLevel > 0 then
        local lvl = 0
        pcall(function()
            local raw = UnitLevel and UnitLevel("player")
            if AA.UnwrapNum then lvl = AA.UnwrapNum(raw) or 0 else lvl = tonumber(raw) or 0 end
        end)
        if lvl >= stopLevel then
            self:Stop(string.format("reached level %d (stop_at_level=%d)", lvl, stopLevel))
            return
        end
    end

    self:_setState("PREPARE")
end

-- ---------------------------------------------------------------------------
-- Lifecycle.
-- ---------------------------------------------------------------------------
function PetBattle:Start()
    if self._running then return end
    self._running = true
    self._encounter = nil
    self._prog, self._ctx = nil, nil
    self._deadSlots = {}
    self._healSkip = {}
    self._healPurchased = false
    self._healVerifyDeadline = nil
    self._healPurchaseCount = 0
    self._healStableMasterDisabled = false
    self._waitLogAt = nil
    self._travelStart = 0
    self._travelGap = nil
    self._engageGap = nil
    self._engageRetries = 0
    -- Drop any cached sighting: a new run must re-find the target rather than
    -- trust where it stood last time.
    self._liveTargetPos, self._liveHealerPos = nil, nil
    self._healerIdLogged = nil
    self._healGap = nil
    self._stats = { battles = 0, wins = 0, startTime = (GetTime and GetTime()) or 0 }
    self:_setState("IDLE")
    -- Seed the XP/pet-level baseline NOW, or the first battle's delta would be
    -- measured against nothing and its XP would be lost (and a pet already at 25
    -- would count as a fresh crossing the first time it was seen).
    self:_sampleProgress()

    local api = AA.PBApi
    if api and api.CaptureReviveCooldown then pcall(api.CaptureReviveCooldown) end
    log("Info", "started")
end

function PetBattle:Stop(reason)
    self._running = false
    self._state = "IDLE"
    self._encounter = nil
    self._liveTargetPos = nil
    self._prog, self._ctx = nil, nil
    if AA.Navigation then pcall(function() AA.Navigation:Stop() end) end
    log("Info", "stopped%s", reason and (": " .. tostring(reason)) or "")
end

function PetBattle:GetState() return self._state end

function PetBattle:GetStats()
    local s = self._stats or {}
    local elapsed = 0
    if s.startTime and s.startTime > 0 then
        elapsed = ((GetTime and GetTime()) or 0) - s.startTime
    end

    -- GOLD IS COUNT x PRICE, NOT A MONEY DELTA. I intended to measure
    -- GetMoney() before/after, and it does not work: money also goes UP from
    -- loot and quests while the farm runs, so the delta reports a mixture of
    -- spending and income and would happily show a NEGATIVE spend. The revive
    -- count is exact (it is latched at the one place money is spent), so the
    -- only estimate is the unit price -- which the owner supplied as 10 silver
    -- and which is a config key rather than a literal, so a price change is an
    -- edit and not a bug report.
    local revives = s.revives or 0
    local spent = revives * (cfg("revive_cost_copper") or 1000)

    local xpGained = s.xpGained or 0
    local hours = elapsed / 3600
    local xpPerHour = (hours > 0.0002) and (xpGained / hours) or 0
    -- Time to the next player level, PROJECTED at the current rate. nil when
    -- there is no rate yet -- the panel shows "--" rather than an infinity.
    local toLevel
    if s.lastXP and s.lastXPMax and xpPerHour > 0 then
        local remaining = s.lastXPMax - s.lastXP
        if remaining > 0 then toLevel = (remaining / xpPerHour) * 3600 end
    end

    return {
        battles      = s.battles or 0,
        wins         = s.wins or 0,
        elapsed      = elapsed,
        petsDied     = s.petsDied or 0,
        bandagesUsed = s.bandagesUsed or 0,
        revives      = revives,
        copperSpent  = spent,
        pets25       = s.pets25 or 0,
        xpGained     = xpGained,
        xpPerHour    = xpPerHour,
        levelsGained = s.levelsGained or 0,
        timeToLevel  = toLevel,
        battlesPerHour = (hours > 0.0002) and ((s.battles or 0) / hours) or 0,
    }
end

-- ---------------------------------------------------------------------------
-- Tick frame -- OnUpdate, plain CreateFrame("Frame"), matching V1. NOT an
-- event frame; pet-battle events themselves are handled entirely inside
-- aa/systems/pb_api.lua's Host.CreateEventFrame.
-- ---------------------------------------------------------------------------
PetBattle._state = "IDLE"
PetBattle._stats = { battles = 0, wins = 0, startTime = 0 }

local STATE_FN = {
    IDLE = "_tickIdle", PREPARE = "_tickPrepare", HEALING = "_tickHealing",
    TRAVELING = "_tickTraveling", ENGAGING = "_tickEngaging",
    BATTLING = "_tickBattling", POSTBATTLE = "_tickPostbattle",
}

local TICK_INTERVAL = 0.3
local _accum = 0
if type(CreateFrame) == "function" then
    local tickFrame = CreateFrame("Frame")
    tickFrame:SetScript("OnUpdate", function(_, elapsed)
        if not (PetBattle._running and AA.running and not AA.paused) then return end
        _accum = _accum + (elapsed or 0)
        if _accum < TICK_INTERVAL then return end
        _accum = 0

        -- MUST run before dispatching to any state handler -- a battle in
        -- progress (driven by us or started manually) overrides whatever
        -- state we were in; see PetBattle:_beginBattleIfNeeded.
        local okBegin, errBegin = pcall(PetBattle._beginBattleIfNeeded, PetBattle)
        if not okBegin then
            log("Warn", "begin-battle check error: %s", tostring(errBegin))
        end

        local fnName = STATE_FN[PetBattle._state]
        local fn = fnName and PetBattle[fnName]
        if fn then
            local ok, err = pcall(fn, PetBattle)
            if not ok then
                log("Warn", "tick %s error: %s", tostring(PetBattle._state), tostring(err))
            end
        end
    end)
end

AA.PetBattle = PetBattle
return PetBattle
