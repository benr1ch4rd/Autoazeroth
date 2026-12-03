-- aa/systems/interact.lua
-- Go to a world object, interact with it, and PROVE it worked.
--
-- === WHY THIS IS ITS OWN SYSTEM ==========================================
--
-- "Walk to the mailbox and open it" is four separate things that each fail
-- differently, and the first live test failed at the seam between two of them:
-- steering delivered the character to 0.99 yd, but the arrival check re-read
-- the distance from a FROZEN object bucket, saw 33.7 yd, and skipped the
-- interact entirely. Movement worked, interact was never attempted, and the
-- log said "did not get within interact range" -- which was false.
--
-- So the four steps are made explicit here, each with its own evidence:
--
--   FIND     -> the object, by name, from the object manager
--   ARRIVE   -> steer to it, then RE-VERIFY range from a fresh position read
--   INTERACT -> ObjectInteract, only once genuinely stopped
--   CONFIRM  -> a caller-supplied predicate (usually "is the frame shown")
--
-- CONFIRM is the point of the whole file. Without it, "interact returned true"
-- means nothing -- ObjectInteract returns true for a call it silently dropped.
--
-- === TWO MEASURED CLIENT BEHAVIOURS THIS IS BUILT AROUND ==================
--
-- 1. A MOVING INTERACT IS SILENTLY DROPPED. Measured in V1 (wow-api-bible.md,
--    corpse looting): fire ObjectInteract while still moving and the client
--    discards it -- no error, no window. So we stop, then confirm stopped, then
--    interact.
-- 2. RANGE IS NOT WHAT THE BUCKET SAYS. Object distances come from a cached
--    list that only refreshes on a cadence, so the arrival check reads the
--    player's LIVE position against the object's coordinates rather than
--    trusting the cached .distance -- that is precisely the bug above.
local Host, AA = ...

local Interact = { name = "Interact", _busy = false }

local cfg = {
    -- Interact range. The client's own is ~5yd for most gameobjects; V1
    -- MEASURED that a live gather node needs <=3yd, so this is deliberately
    -- tighter than the 5 the run-engine used.
    -- 4.0 -> 10.0 (owner, 2026-08-05: "can we interact from here, if yes, stop
    -- moving, if no, move closer").
    --
    -- This is the "can we interact from HERE" threshold, and 4.0 answered a
    -- different question -- "are we standing on it". Anything further tried to
    -- STEER closer, which is how a banker behind a counter produced an endless
    -- walk into the desk: the coordinates are unreachable, so no amount of
    -- steering ever satisfies 4.0.
    --
    -- 10.0 means we ATTEMPT from where we are and let the confirm frame judge,
    -- which is exactly the owner's rule. WoW measures interaction between model
    -- extents rather than centres, so an NPC whose centre is 8yd away across a
    -- desk is routinely interactable. A too-far attempt costs one failed
    -- ObjectInteract and is retried ATTEMPTS times; the old behaviour cost an
    -- unbounded walk into furniture.
    RANGE = 10.0,
    -- How long to keep steering before giving up.
    TRAVEL_TIMEOUT = 45,
    -- After interacting, how long to wait for the confirm predicate.
    CONFIRM_WAIT = 2.0,
    -- Interacts to attempt before declaring failure. The client drops these
    -- more often than it errors on them.
    ATTEMPTS = 3,
    -- Gap between attempts.
    RETRY_GAP = 1.2,
    -- === AN NPC IS WALKED TO, NOT SHOUTED AT FROM 10 YARDS (2026-10-19) ===
    --
    -- Owner, classic_beta: "tried to talk Duokna vendor on step 27 too far
    -- away". RANGE above is "can we interact from HERE" and it let a UNIT be
    -- clicked from 10 yd; the client drops a unit interact past ~3 yd of the
    -- centres (QuestInteraction.SoftInteract's measured gate, 2.5 + 1.0), so
    -- all three attempts were thrown away and the step failed.
    --
    -- A unit (a `service` or `unitName` target) is walked to UNIT_WALK (the
    -- quest engine's own 1.5 yd interact target, the tightest Steering
    -- delivers) and interacted with inside UNIT_RANGE, measured LIVE. Arriving
    -- outside it re-reads the NPC's position and walks again, up to APPROACHES
    -- walks; only then does the owner's 10 yd rule (a banker behind a desk)
    -- let it try from where it stands. Gameobjects keep RANGE as before.
    UNIT_RANGE = 3.5,
    UNIT_WALK = 1.5,
    APPROACHES = 3,
}
Interact._cfg = cfg

-- Known targets: how to find them, and how to PROVE the interact landed.
-- The confirm predicate is the difference between "we think it worked" and
-- "it worked". Every frame here is a stock Blizzard global.
-- `service` targets are UNITS found by OM:NearestService (NPC flag on retail,
-- then title; title on classic); `name` targets are
-- GAMEOBJECTS found by name.
--
-- The split matters and was got wrong first time: bank, vendor, repair and
-- auction are all NPCs, and their names are localised, so searching
-- gameobjects for "bank" found nothing with a bank plainly in the city. Only a
-- mailbox is genuinely a clickable world object.
Interact.TARGETS = {
    mailbox = {
        name = "mailbox",
        confirm = function() return MailFrame and MailFrame:IsShown() end,
        label = "MailFrame",
    },
    bank = {
        service = "banker",
        confirm = function() return BankFrame and BankFrame:IsShown() end,
        label = "BankFrame",
    },
    vendor = {
        service = "vendor",
        confirm = function() return MerchantFrame and MerchantFrame:IsShown() end,
        label = "MerchantFrame",
    },
    repair = {
        service = "repair",
        confirm = function() return MerchantFrame and MerchantFrame:IsShown() end,
        label = "MerchantFrame",
    },
    -- A merchant whose own subname says it sells what we are short of --
    -- <Food & Drink Vendor>. Same frame as any other merchant; the difference
    -- is entirely in WHICH NPC is walked to, which is the whole point: the
    -- nearest merchant is often a poison or reagent seller.
    foodvendor = {
        service = "foodvendor",
        confirm = function() return MerchantFrame and MerchantFrame:IsShown() end,
        label = "MerchantFrame",
    },
    -- <Bowyer>, <Gunsmith>, <Bow & Arrow Merchant>. Same frame again, same
    -- point: a hunter out of arrows walking to a reagent seller buys nothing.
    -- The title vocabulary is measured from the client's creature cache --
    -- see OM.SERVICE_TITLES.ammovendor for the phrases and their counts.
    ammovendor = {
        service = "ammovendor",
        confirm = function() return MerchantFrame and MerchantFrame:IsShown() end,
        label = "MerchantFrame",
    },
    -- THE CARAVAN MAILBOX IS A PERSON, not a mailbox.
    --
    -- `mailbox` above resolves a GAMEOBJECT by name, which is right for the one
    -- bolted to an inn wall and useless for Melanie Morten, who reads
    -- <Mail Courier> and rides the Trader's Gilded Brutosaur. Same confirm
    -- frame, different way of finding the thing -- so it is its own preset
    -- rather than a branch inside the other one.
    mail_courier = {
        service = "mailbox",
        confirm = function() return MailFrame and MailFrame:IsShown() end,
        label = "MailFrame",
    },
    auction = {
        service = "auctioneer",
        confirm = function() return AuctionHouseFrame and AuctionHouseFrame:IsShown() end,
        label = "AuctionHouseFrame",
    },
    innkeeper = {
        service = "innkeeper",
        confirm = function() return GossipFrame and GossipFrame:IsShown() end,
        label = "GossipFrame",
    },
    flightmaster = {
        service = "flightmaster",
        confirm = function() return TaxiFrame and TaxiFrame:IsShown() end,
        label = "TaxiFrame",
    },
    -- No frame opens for these; arrival + a clean interact is all we can prove.
    forge  = { name = "forge",  confirm = nil, label = "(no frame)" },
    anvil  = { name = "anvil",  confirm = nil, label = "(no frame)" },
}

local function playerPos()
    local f = AA.Host.ObjectPosition
    if type(f) ~= "function" then return nil end
    local ok, x, y, z = pcall(f, "player")
    if not ok or type(x) ~= "number" then return nil end
    return x, y, z
end

-- NEVER HAND A LUA TABLE TO A NATIVE. The `or obj` fallback this used to end
-- with crashed the client from quest_interaction.lua on 2026-09-24 -- a memory
-- access violation, not a Lua error, so the pcall at the call site caught
-- nothing. rawget MISSES on an engine object (traits arrive through __index:
-- [CBGATH-4.9], [CBAPI-17] "Index, never rawget"), so both reads returned nil
-- and ObjectInteract was handed the table.
--
-- It has not bitten HERE yet only because this system is usually pointed at
-- GAMEOBJECTS, which do carry a raw pointer. The service-NPC paths (vendor,
-- repair, banker) point it at UNITS, which do not -- so this was a crash
-- waiting for the first automated repair trip.
--
-- Index, and return nil rather than the table. _attempt refuses on nil.
local function pointerOf(obj)
    if type(obj) ~= "table" then return obj end
    local p
    pcall(function() p = obj.truePointer or obj.pointer end)
    if p == nil or type(p) == "table" then return nil end
    return p
end

-- LIVE range, not the cached bucket distance. This is the check whose absence
-- caused the first failed test.
local function livePos(obj)
    local ox, oy, oz
    -- An engine object exposes position(); a long-range FindFar record is plain
    -- x/y/z. Re-read through the pointer when we can so the range is CURRENT
    -- rather than whatever the sweep captured -- that freshness is the whole
    -- point of this check.
    local ptr = rawget(obj, "truePointer") or rawget(obj, "pointer")
    if ptr and type(AA.Host.ObjectPosition) == "function" then
        local ok, a, b, c2 = pcall(AA.Host.ObjectPosition, ptr)
        if ok and type(a) == "number" then ox, oy, oz = a, b, c2 end
    end
    if type(ox) ~= "number" then
        pcall(function() ox, oy, oz = obj.position() end)
    end
    if type(ox) ~= "number" then
        ox, oy, oz = obj.x, obj.y, obj.z
    end
    if type(ox) ~= "number" then return nil end
    return ox, oy, oz
end

local function liveRange(obj)
    local px, py, pz = playerPos()
    if not px then return nil end
    local ox, oy, oz = livePos(obj)
    if type(ox) ~= "number" then return nil end
    local dx, dy, dz = ox - px, oy - py, (oz or pz) - pz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- === A TRAINER'S WINDOW =================================================
-- A trainer spec ({ service = "trainer" }) has no preset and used to carry no
-- confirm at all, so the errand reported "interacted (unconfirmable)" the moment
-- ObjectInteract returned -- with nothing open but the NPC's gossip menu, and
-- the quest engine then waited 12 s for a list nobody asked for (Shikrik,
-- 2026-10-19). The list is up when the client lists services or shows
-- ClassTrainerFrame ([CBAPI] "ClassTrainerFrame exists").
local function trainerUp()
    -- The frame's word first: the service count outlives the window (see
    -- AA.Trainer.WindowUp), so a gossip menu alone must not read "trainer up".
    local T = AA.Trainer
    if T and T.WindowUp then
        local up
        local okW = pcall(function() up = T.WindowUp() end)
        if okW and type(up) == "boolean" then return up end
    end
    local n = 0
    pcall(function()
        if GetNumTrainerServices then
            n = tonumber((AA.Unwrap and AA.Unwrap(GetNumTrainerServices())) or GetNumTrainerServices()) or 0
        end
    end)
    if n > 0 then return true end
    local shown = false
    pcall(function()
        local f = ClassTrainerFrame
        shown = (f and f.IsShown and f:IsShown()) and true or false
    end)
    return shown
end
Interact._trainerUp = trainerUp

local function frameUp(name)
    local shown = false
    pcall(function()
        local f = AA.Host[name]
        shown = (f and f.IsShown and f:IsShown()) and true or false
    end)
    return shown
end

-- Is the NPC the open dialog belongs to the one this errand is for? true /
-- false, or nil when it cannot be read -- a nil is a question, and the caller
-- then closes and re-opens rather than pressing on a guess.
local function dialogIsWith(name)
    if type(name) ~= "string" then return nil end
    local who
    pcall(function()
        local v = UnitName and UnitName("npc")
        if AA.Unwrap then v = AA.Unwrap(v) end
        if type(v) == "string" and v ~= "" then who = v end
    end)
    if who == nil then return nil end
    return who == name
end

local function isMoving()
    local LN = AA.Engine
    if LN and LN.player then
        local ok, m = pcall(function() return LN.player.moving end)
        if ok and m ~= nil then return m and true or false end
    end
    return false
end

-- === THE OPTION OF A GOSSIP MENU THAT OPENS A SERVICE ===================
--
-- WHAT THE OPTION LOOKS LIKE IS RXP'S, NOT REMEMBERED -- the same source as
-- the quest engine's binder and trainer presses. RXPGuides/functions.lua,
-- addon.SelectGossipType: an option is the one when option.type == the kind
-- ("vendor", "trainer", "taxi", "binder"), and on a build whose options carry
-- NO type it falls back to the option's icon (taxi 132057, trainer 132058).
--
-- THE VENDOR ICON IS THE ONE THING HERE RXP DOES NOT STATE. 132060 is
-- Interface/GossipFrame/VendorGossipIcon in the client's file list, the same
-- run of ids as the two above (Taxi 132057, Trainer 132058, Unlearn 132059,
-- Vendor 132060). NOT MEASURED on build 70338: the first menu met is written
-- to the log, every option's type, icon and name, so it can be.
--
-- A NIL TYPE IS A QUESTION (the icon decides); a type that is something else
-- is an answer. Nothing is pressed on a guess. Returns pressed, what/why.
Interact.GOSSIP_ICON = { vendor = 132060, trainer = 132058, taxi = 132057 }

function Interact.PressGossip(kind)
    local G = C_GossipInfo
    if not (G and G.GetOptions) then return false, "this client has no C_GossipInfo" end
    local opts
    if not (pcall(function() opts = G.GetOptions() end) and type(opts) == "table") then
        return false, "its options could not be read"
    end
    local function plain(v)
        if AA.Unwrap then
            local ok, u = pcall(AA.Unwrap, v)
            if ok then return u end
            return nil
        end
        return v
    end
    if not Interact._gossipShapeLogged then
        Interact._gossipShapeLogged = true
        local shape = {}
        for i = 1, #opts do
            pcall(function()
                shape[#shape + 1] = ("[%d] type=%s icon=%s name=%q"):format(i,
                    tostring(plain(opts[i].type)), tostring(plain(opts[i].icon)),
                    tostring(plain(opts[i].name)))
            end)
        end
        AA.Log:Debug("Interact", "gossip option shape: %s", table.concat(shape, " "))
    end
    local chosen, chosenIdx
    for i = 1, #opts do
        local hit = false
        -- Every read unwrapped inside a pcall: a field can be SECRET on this
        -- build and comparing one throws.
        pcall(function()
            local ty = plain(opts[i].type)
            if ty == kind then hit = true return end
            if ty ~= nil then return end
            hit = tonumber(plain(opts[i].icon)) == Interact.GOSSIP_ICON[kind]
        end)
        if hit then chosen, chosenIdx = opts[i], i break end
    end
    if not chosen then
        return false, ("none of its %d option(s) is a %s option"):format(#opts, tostring(kind))
    end
    local id = chosen.gossipOptionID
    if id ~= nil and G.SelectOption then
        pcall(function() G.SelectOption(id) end)
    elseif G.SelectOptionByIndex then
        pcall(function() G.SelectOptionByIndex(chosenIdx) end)
    elseif SelectGossipOption then
        pcall(function() SelectGossipOption(chosenIdx) end)
    else
        return false, "there is no way to select a gossip option"
    end
    return true, ("option %d"):format(chosenIdx)
end

function Interact:Run(spec, done)
    -- Did this run meet a gossip menu? Travel asks before calling an NPC that
    -- opened no merchant window "not a merchant".
    if not self._busy then self._sawGossip = false end
    if self._busy then
        AA.Log:Debug("Interact", "already running, ignoring.")
        if done then done(false, "busy") end
        return false
    end

    local OM = AA.ObjectManager
    if not OM then if done then done(false, "no object manager") end return false end

    local preset = (type(spec) == "string") and self.TARGETS[spec] or spec
    if type(preset) ~= "table" or not (preset.name or preset.service) then
        AA.Log:Warn("Interact", "unknown target %s", tostring(spec))
        if done then done(false, "bad target") end
        return false
    end
    local what = preset.service or preset.name
    -- WHAT PROVES THE ERRAND, and which gossip option opens it. A trainer spec
    -- is built by the caller with no confirm; its window is the proof (see
    -- trainerUp), and its menu's training option is pressed like a merchant's.
    local isTrainer = (preset.service == "trainer")
    local confirmFn = preset.confirm or (isTrainer and trainerUp) or nil
    -- Published so AA.State can say WHICH interact is running. _busy alone is a
    -- bare boolean, and "we are interacting with something" is not a state worth
    -- putting on the status bar.
    self._what = what

    -- === A MERCHANT ERRAND IS A VISIT, NOT A DOORBELL ====================
    --
    -- Tester, 2026-10-09: "Repair not being clicked" / "Close vendors after
    -- task complete". Every caller that reaches a merchant comes through here
    -- (the quest engine's vendor run, a guide's vendor step, Travel's Vendor
    -- and Repair trips), so this is where the visit is started: once the
    -- merchant frame is confirmed, AA.MerchantVisit sells, repairs, buys and
    -- closes the window. See aa/systems/merchant_visit.lua.
    --
    -- `gossipBefore` is read NOW, before anything is found or clicked: a gossip
    -- menu that is up afterwards and was not up here is one this errand opened,
    -- and the visit closes it with the merchant frame. Prepare() is here too,
    -- above FIND, so an errand that finds nobody does not report the PREVIOUS
    -- visit's sales as its own.
    local isMerchant = (preset.label == "MerchantFrame")
    local gossipBefore = false
    if isMerchant then
        pcall(function()
            gossipBefore = GossipFrame and GossipFrame:IsShown() and true or false
        end)
        pcall(function()
            if AA.MerchantVisit and AA.MerchantVisit.Prepare then AA.MerchantVisit:Prepare() end
        end)
    end

    -- FIND. Nearby bucket first; if that comes up empty, sweep long range.
    --
    -- The bucket is capped at the engine's pve_object_distance (100 yd by default),
    -- and MEASURED: raising that to 250 takes gameobjects from 22 to 170. A
    -- bank or vendor is very often outside 100 yards, so falling back to the
    -- raw sweep is what makes those targets reachable -- without making every
    -- combat object sweep 9x heavier by raising the global filter.
    local obj, cached
    local viaFar = false

    -- A NAMED NPC FIRST, when the caller has one (preset.unitName). A RestedXP
    -- step names the NPC it means -- "Talk to Lyria Du Lac / Train your class
    -- spells" -- and the nearest NPC of the right KIND is not necessarily that
    -- one: measured 2026-10-01, NearestService("trainer") answered a different
    -- trainer 76 yd away once the character had walked on. The name comes from
    -- the guide running in this client, so it is in this client's language.
    -- Not found by name falls through to the kind, exactly as before.
    if preset.unitName then
        obj, cached = OM:NearestByName("units", preset.unitName)
        if not obj then
            AA.Log:Debug("Interact", "%s: no unit named %q nearby, falling back to the nearest by kind.", what, tostring(preset.unitName))
        end
    end

    if obj then
        -- found by name above
    elseif preset.service then
        -- Service NPCs: by FLAG on retail (NPCFlags, 2026-10-31), by title where
        -- no flag answers. Not by plain name search: names are localised.
        obj, cached = OM:NearestService(preset.service, 500)
    else
        obj, cached = OM:NearestByName("gameobjects", preset.name)
        if not obj then
            local far, farD = OM:FindFar(preset.name, 500)
            if far then
                obj, cached, viaFar = far, farD, true
                AA.Log:Debug("Interact", "%s: not in the %d yd bucket, found at %.0f yd "
                    .. "via long-range sweep.", what, OM:ScanDistance() or 100, farD)
            end
        end
    end

    if not obj then
        AA.Log:Debug("Interact", "%s: none found nearby.", what)
        if done then done(false, "not found") end
        return false
    end
    -- A long-range hit is already a plain record; a bucket hit needs describing.
    local d = viaFar and obj or OM:Describe(obj)
    AA.Log:Debug("Interact", "%s found: %s at %.1f yd -> travelling",
        what, tostring(d.name), cached or -1)

    self._busy = true
    -- Generation stamp, so an in-flight retry belonging to a run that has since
    -- been stopped can tell that it is stale. A boolean would not survive
    -- Stop() followed immediately by a new Run(): the new run would clear the
    -- flag and the OLD run's pending C_Timer closure would sail through.
    self._gen = (self._gen or 0) + 1
    local myGen = self._gen
    local state = { obj = obj, preset = preset, desc = d, attempts = 0, gen = myGen }
    self._state = state

    local function fail(why)
        self._busy, self._what = false, nil
        AA.Log:Warn("Interact", "%s failed: %s", what, tostring(why))
        if done then done(false, why) end
    end

    local function succeed()
        self._busy, self._what = false, nil
        AA.Log:Debug("Interact", "%s confirmed (%s shown)", what,
            tostring(preset.label))
        -- BEFORE the callback, so a caller that asks AA.MerchantVisit:Hold()
        -- from inside it already sees the visit.
        if isMerchant then
            pcall(function()
                if AA.MerchantVisit and AA.MerchantVisit.Begin then
                    AA.MerchantVisit:Begin({ service = what, who = d.name,
                                             gossipBefore = gossipBefore })
                end
            end)
        end
        if done then done(true, "confirmed") end
    end

    -- === A MERCHANT BEHIND A GOSSIP MENU ================================
    --
    -- Owner, 2026-10-13: "for some merchants / trainers we have optional
    -- dialog to open too... so we need to bare that in mind". An innkeeper, or
    -- a merchant who also gives a quest, answers the interact with a GOSSIP
    -- menu and the merchant window is one option of it. Nothing here pressed
    -- it, so such a merchant read as "MerchantFrame never opened" -- and was
    -- re-clicked three times, each click only re-opening the menu.
    --
    -- Once per attempt, as soon as the menu is up. See Interact.PressGossip
    -- for what counts as the merchant option.
    -- A TRAINER BEHIND A GOSSIP MENU is the same shape (Shikrik, 2026-10-19:
    -- the menu opened and nothing pressed "I seek training" before the quest
    -- engine walked away). Its option kind is "trainer".
    -- A FLIGHT MASTER IS THE SAME SHAPE (tester #19, 2026-11-10, Undercity: the
    -- menu opened, nothing pressed "I'd like to fly", three clicks only re-opened
    -- it: "TaxiFrame never opened"). Its option kind is "taxi" (icon 132057).
    local gossipKind = (isMerchant and "vendor") or (isTrainer and "trainer")
        or (preset.service == "flightmaster" and "taxi") or nil
    state.gossipKind = gossipKind
    state.confirmFn = confirmFn
    state.pressGossip = function()
        if Interact._gen ~= state.gen or not gossipKind then return false end
        if state.gossipTry == state.attempts then return false end
        local up, opened = false, false
        pcall(function()
            up = GossipFrame and GossipFrame:IsShown() and true or false
        end)
        pcall(function() opened = confirmFn and confirmFn() and true or false end)
        if opened or not up then return false end
        Interact._sawGossip = true
        state.gossipTry = state.attempts
        -- HUMAN TIMING (classic_beta; hd is 0 elsewhere): the option is chosen after
        -- a person-sized pause, and the confirm waits for it (see hd in _attempt).
        local hd = state.hd or 0
        if hd > 0 then
            C_Timer.After(hd, function()
                if Interact._gen ~= state.gen then return end
                pcall(Interact.PressGossip, gossipKind)
            end)
            AA.Log:Debug("Interact", "%s: a gossip menu is up, choosing the %s option in %.1fs.", what, tostring(gossipKind), hd)
            return true
        end
        local pressed, why = Interact.PressGossip(gossipKind)
        if pressed then
            AA.Log:Debug("Interact", "%s: a gossip menu is up, asked it for the %s window (%s).", what, gossipKind == "taxi" and "flight" or (isTrainer and "trainer" or "merchant"), tostring(why))
        else
            AA.Log:Debug("Interact", "%s: a gossip menu is up, but %s, so not choosing an option on a guess.", what, tostring(why))
        end
        return pressed
    end

    -- A UNIT is walked right up to (cfg.UNIT_RANGE); a gameobject is not.
    local isUnit = (preset.service ~= nil) or (preset.unitName ~= nil)
    state.approaches = 0

    -- CONFIRM
    local function confirm()
        -- A run that was stopped (or replaced) does nothing more: its timers
        -- outlive it, and a stale confirm would clear the NEW run's _busy.
        if Interact._gen ~= state.gen then return end
        if not confirmFn then
            -- Nothing to check. Report honestly rather than claiming success.
            self._busy, self._what = false, nil
            AA.Log:Debug("Interact", "%s: interacted, but this target opens no frame, so it cannot be confirmed.", what)
            if done then done(true, "interacted (unconfirmable)") end
            return
        end
        local shown = false
        pcall(function() shown = confirmFn() and true or false end)
        if shown then return succeed() end

        -- The menu came up late (or the early look in _attempt missed it):
        -- press now and look again, without clicking the NPC a second time.
        if state.pressGossip() then
            C_Timer.After(cfg.CONFIRM_WAIT + (state.hd or 0), function()
                if Interact._gen ~= state.gen then return end
                confirm()
            end)
            return
        end

        if state.attempts < cfg.ATTEMPTS then
            AA.Log:Debug("Interact", "%s: no frame yet, retry %d/%d",
                what, state.attempts, cfg.ATTEMPTS)
            C_Timer.After(cfg.RETRY_GAP, function()
                -- A pending retry outlives a Stop. Without this the bot keeps
                -- calling ObjectInteract up to ATTEMPTS times AFTER you pressed
                -- STOP or the anti-AFK kill switch fired -- taking an action
                -- with an AFK flag up is the exact thing that switch exists to
                -- prevent. Not movement, so halting Steering never covered it.
                if Interact._gen ~= state.gen then
                    AA.Log:Debug("Interact", "%s: retry dropped, run was stopped", what)
                    return
                end
                Interact:_attempt(state, confirm, fail)
            end)
        else
            fail("interacted but " .. tostring(preset.label) .. " never opened")
        end
    end

    -- ARRIVE
    local approach
    local function onArrive(ok, why)
        -- A walk that belongs to a run since stopped must not interact.
        if Interact._gen ~= state.gen then return end
        if not ok and not isUnit then return fail("travel: " .. tostring(why)) end

        -- RE-VERIFY from a LIVE position read. Never the cached distance.
        local range = liveRange(state.obj)
        if not range then return fail("position unreadable on arrival") end
        AA.Log:Debug("Interact", "%s: arrived, live range %.2f yd", what, range)
        if isUnit and range > cfg.UNIT_RANGE then
            if state.approaches < cfg.APPROACHES then
                AA.Log:Debug("Interact", "%s: %.1f yd from %s, closing in (walk %d/%d).",
                    what, range, tostring(d.name), state.approaches + 1, cfg.APPROACHES)
                return approach()
            end
            if range > cfg.RANGE then
                return fail(("stopped %.1f yd short (need <= %.1f)"):format(range, cfg.UNIT_RANGE))
            end
            AA.Log:Warn("Interact", "%s: could not get closer than %.1f yd to %s in %d walks, trying from here.", what, range, tostring(d.name), cfg.APPROACHES)
        elseif range > cfg.RANGE then
            return fail(("stopped %.1f yd short (need <= %.1f)"):format(range, cfg.RANGE))
        end
        Interact:_attempt(state, confirm, fail)
    end

    -- ALREADY THERE? Then do not travel at all.
    --
    -- MEASURED: standing 0.3 yd from a banker, Run() still handed the trip to
    -- steering, which had nowhere to go, held forward into the NPC, moved
    -- nothing and tripped the stuck watchdog -- "banker FAILED: travel: stuck"
    -- while literally touching the target. Walking to something you are already
    -- standing on cannot succeed, so the only correct amount of travel is none.
    local already = liveRange(obj)
    if already and already <= (isUnit and cfg.UNIT_RANGE or cfg.RANGE) then
        AA.Log:Debug("Interact", "%s: already in range (%.2f yd), interacting.",
            what, already)
        Interact:_attempt(state, confirm, fail)
        return true
    end

    -- ROUTE THERE VIA AANAV (changed 2026-08-21). This used to call
    -- AA.Steering:MoveTo, which is not a pathfinder: it asks the engine's
    -- AA.Engine.path and invents a straight line when that answers nothing.
    -- Every mailbox, bank and vendor trip was therefore un-routed, and the
    -- long-standing "travel: stuck" reports are the visible symptom.
    --
    -- AA.Navigation:MoveTo asks AANav for a real corridor, hands it to
    -- Steering:Follow (still the mover -- only the waypoint SOURCE changed) and
    -- installs a replanner, so hitting a wall re-routes from where we actually
    -- are instead of shuffling along a route already proven wrong.
    --
    -- The Steering:Mode() save/restore is gone with it: that dance existed to
    -- claim ownership of key-steering directly. Navigation owns the leg now.
    local NAV = AA.Navigation
    if not (NAV and NAV.MoveTo) then return fail("no navigation system") end
    -- Each walk goes to where the target IS NOW (an NPC that paces, a record
    -- whose cached coordinates are stale), never the position read at FIND.
    approach = function()
        state.approaches = state.approaches + 1
        local x, y, z = livePos(state.obj)
        if type(x) ~= "number" then x, y, z = d.x, d.y, d.z end
        NAV:MoveTo(x, y, z, function(ok, why)
            onArrive(ok, why)
        end, nil, { owner = "interact", arriveWithin = isUnit and cfg.UNIT_WALK or nil })
        return true
    end
    return approach()
end

-- === A SECOND ERRAND AT AN NPC WE ARE ALREADY TALKING TO (2026-10-19) ====
--
-- Owner: "we have a quest from an NPC and we also have to learn spells from
-- this NPC; the bot always fails to do a second action with an NPC it is
-- already interacting with" (RXP 01-06 Durotar step 5: Shikrik, accept then
-- train; Norzsh, accept then buy). A quest page or a gossip menu left up by
-- the first errand is in the way of the second: clicking an NPC that is mid
-- conversation gives no fresh menu to press.
--
-- Once per run, before the FIRST click:
--
--   our window is already up              -> "use": confirm, no click
--   a gossip menu of THIS NPC (UnitName    -> "use": press its trainer /
--     "npc" reads the name we walked to)      vendor option, no click
--   any other quest page or gossip menu    -> close it (CloseQuest /
--     (another NPC's, or the name could       C_GossipInfo.CloseGossip), wait
--     not be read -- a nil is a question)     SETTLE, then click afresh
--   a quest press still awaiting the       -> wait SETTLE first (bounded) --
--     server (QuestInteraction._pending)      closing under it loses nothing,
--                                             but the wait is cheap
--   nothing open                           -> nil: click as before
cfg.SETTLE = 0.5
cfg.SETTLE_WAITS = 4

function Interact:_openDialog(state)
    if state.preChecked then return nil end
    local confirmFn, kind = state.confirmFn, state.gossipKind
    -- Only a service errand with a window to prove (trainer / merchant / any
    -- preset with a confirm) is touched; a gameobject errand clicks as before.
    if not confirmFn then state.preChecked = true; return nil end
    local mine = false
    pcall(function() mine = confirmFn() and true or false end)
    if mine then
        state.preChecked = true
        AA.Log:Debug("Interact", "%s: its window is already open, using it.",
            tostring(state.preset.service or state.preset.name))
        return "use"
    end
    local gossip = frameUp("GossipFrame")
    local quest = frameUp("QuestFrame")
    if not (gossip or quest) then state.preChecked = true; return nil end
    local QI = AA.QuestInteraction
    if QI and QI._pending and (state.settleWaits or 0) < cfg.SETTLE_WAITS then
        state.settleWaits = (state.settleWaits or 0) + 1
        return "settle"
    end
    state.preChecked = true
    local name = state.preset.unitName or (state.desc and state.desc.name)
    local what = tostring(state.preset.service or state.preset.name)
    if gossip and not quest and kind and dialogIsWith(name) == true then
        Interact._sawGossip = true
        state.gossipTry = state.attempts
        local pressed, why = Interact.PressGossip(kind)
        if pressed then
            AA.Log:Debug("Interact", "%s: already talking to %s, used the open menu (%s) instead of clicking again.", what, tostring(name), tostring(why))
            return "use"
        end
        AA.Log:Debug("Interact", "%s: %s's open menu has no %s option (%s), closing it and asking afresh.", what, tostring(name), kind, tostring(why))
    else
        AA.Log:Debug("Interact", "%s: a %s is already open (%s), closing it before talking to %s.", what, quest and "quest page" or "gossip menu",
            dialogIsWith(name) == false and "another NPC's" or "whose, unread", tostring(name))
    end
    if quest then pcall(function() if CloseQuest then CloseQuest() end end) end
    if gossip or frameUp("GossipFrame") then
        pcall(function()
            local G = C_GossipInfo
            if G and G.CloseGossip then G.CloseGossip()
            elseif CloseGossip then CloseGossip() end
        end)
    end
    return "settle"
end

-- INTERACT. Stop first -- a moving interact is silently dropped.
function Interact:_attempt(state, confirm, fail)
    state.attempts = state.attempts + 1

    if AA.Steering then AA.Steering:ReleaseAll() end

    local function fire()
        if Interact._gen ~= state.gen then return end
        -- A CAST IN FLIGHT (Forever) is let finish first: an interact must not
        -- break it. AA.CastHold is bounded by the cast's own end time.
        local hold = false
        pcall(function() hold = type(AA.CastHold) == "function" and AA.CastHold() == true end)
        if hold then return C_Timer.After(cfg.SETTLE, fire) end
        -- A DIALOG ALREADY OPEN, met before the first click. See _openDialog.
        local pre = Interact:_openDialog(state)
        if pre == "use" then return C_Timer.After(cfg.CONFIRM_WAIT, confirm) end
        if pre == "settle" then return C_Timer.After(cfg.SETTLE, fire) end
        local H = AA.Host
        if not (H and type(H.Unlock) == "function" and type(H.ObjectInteract) == "function") then
            return fail("ObjectInteract unavailable")
        end
        local ptr = pointerOf(state.obj)
        if ptr == nil then return fail("no usable pointer for this object") end
        local ok = pcall(H.Unlock, H.ObjectInteract, ptr)
        AA.Log:Debug("Interact", "%s: ObjectInteract attempt %d (call ok=%s)",
            tostring(state.preset.service or state.preset.name),
            state.attempts, tostring(ok))
        -- An early look for a gossip menu, ahead of the confirm: the quest
        -- engine's own dialog handling closes a menu that has nothing for a
        -- quest within a few ticks (QuestInteraction.GOSSIP_GIVEUP_TICKS).
        state.hd = 0
        pcall(function()
            if AA.Humanise and AA.Humanise.InteractDelay and state.gossipKind then
                state.hd = AA.Humanise:InteractDelay(true)
            end
        end)
        if state.pressGossip then
            C_Timer.After(0.7, function() pcall(state.pressGossip) end)
        end
        C_Timer.After(cfg.CONFIRM_WAIT + state.hd, confirm)
    end

    -- Give the stop a beat to land, and only fire once genuinely stationary.
    if isMoving() then
        C_Timer.After(0.4, fire)
    else
        fire()
    end
end

-- Convenience wrappers -- these are the ones worth calling by hand.
function Interact:Mailbox(done) return self:Run("mailbox", done) end
function Interact:Bank(done)    return self:Run("bank", done) end
function Interact:Vendor(done)  return self:Run("vendor", done) end

-- Abandon whatever is in flight. Safe to call when idle and repeatedly.
--
-- Bumping the generation is what actually stops it: every pending retry closure
-- captured the generation it belongs to and drops itself on the next tick when
-- the two disagree. There is nothing to cancel directly -- C_Timer.After has no
-- handle -- so the closure has to be the thing that decides not to act.
--
-- Interact reaches ObjectInteract, not the movement primitives, which is why
-- halting Steering never covered this and why aa/core/halt.lua used to exclude
-- it. That exclusion was right about MOVEMENT and wrong about ACTION.
function Interact:Stop(reason)
    -- A merchant visit this system started outlives the errand that opened the
    -- window (_busy is already false by then), and it ACTS -- repair, purchase,
    -- close. Same rule as the pending retry below: nothing after a Stop.
    pcall(function()
        if AA.MerchantVisit and AA.MerchantVisit.Abort then AA.MerchantVisit:Abort(reason) end
    end)
    if not self._busy then
        self._gen = (self._gen or 0) + 1   -- still invalidate: a retry can be pending past a fail()
        return false
    end
    self._gen = (self._gen or 0) + 1
    self._busy, self._what = false, nil
    self._state = nil
    -- THE WALK THIS ERRAND STARTED STOPS WITH IT. Left running it delivered
    -- the character to the abandoned NPC in the middle of whatever came next.
    pcall(function()
        local NAV = AA.Navigation
        if NAV and NAV._owner == "interact" and NAV.Stop then NAV:Stop() end
    end)
    AA.Log:Debug("Interact", "stopped (%s)", tostring(reason or "manual"))
    return true
end

function Interact:Init()
    AA.Log:Debug("Interact", "ready (%d presets)",
        (function() local n = 0 for _ in pairs(Interact.TARGETS) do n = n + 1 end return n end)())
end

AA.Interact = Interact
table.insert(AA.systems, Interact)
return Interact
