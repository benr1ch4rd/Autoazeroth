-- aa/systems/hunter_pet.lua
-- AA.HunterPet: the Hunter's guide steps that move pets -- stable / withdraw
-- (RXP-31) and tame-to-learn pet abilities (RXP-32).
-- RXP fix backlog Wave 4 package P4-B (2026-10-22).
--
-- === THE INTERFACE (called by AA.QuestArms:Dispatch -- see quest_arms.lua) ==
--
--   HunterPet:Handle(act, ctx) -> "running" | "done" | "pass", why
--
--   ctx.key == "stable"   (ACTION; RXP-31) act = { action = "stable", names
--       (the stable master), npcId, withdraw = true | false, wx, wy }. Has
--       no owner switch (always on, owner 2026-10-22). "done" marks
--       the step's "stable" errand finished (world.serviceDone("stable")), as
--       RXP completes it on PET_STABLE_CLOSED -- so the window is CLOSED here.
--   ctx.key == "petlearn" (ACTION; RXP-32) act = { action = "petlearn",
--       spellId, beast, beasts = { mob names } }. Has no owner switch: pet-
--       ability learning always runs (owner, 2026-10-22, replacing O-3's
--       default-OFF quest.hunter_pet_learning, which is no longer read).
--   ctx = { idx, key, engine = QuestEngine, memo (per step+key episode),
--           first, since, now }
--
-- === OWNER RULES (O-3) ======================================================
--   * stable / withdraw only with a FREE slot. This file never buys a slot
--     (no BuyStableSlot), never calls PetAbandon, and only ever moves a pet
--     into a slot it has just read as EMPTY.
--   * a pet that cannot be put anywhere safe is left where it is: the step is
--     PASSED with the reason, never forced.
--   * the pet-ability cycle has no switch (owner, 2026-10-22), but it never
--     tames over a pet that is out: the guide's stable step must put the
--     main pet away first, or the step is passed.
--
-- === A NIL IS A QUESTION ====================================================
-- Every read is pcall'd. An unreadable list, slot count or slot number is
-- never "no pet" / "no free slot" / "slot 1": it passes the step with the
-- reason, and nothing is moved. Every move is judged by a LATER read of the
-- lists (the call's own return says nothing), bounded by MAX_MOVES.
--
-- === WHAT IS NOT MEASURED (live probes -- see the hand-off) =================
-- classic_beta has the C_StableInfo table (api-capture.md: BuyStableSlot,
-- ClosePetStables, GetActivePetList, GetNumActivePets, GetNumStablePets,
-- GetNumStableSlots, GetStabledPetList, GetStablePetInfo, IsAtStableMaster,
-- PickupStablePet, SetPetSlot ...) but NO signature, entry shape or slot
-- numbering has been measured. The module assumes the retail shape and says so:
--   * lists are arrays of tables with a name and a slot number (slotID / slot /
--     petSlot);
--   * SetPetSlot(fromSlot, toSlot) moves a pet to an EMPTY slot;
--   * stable slots start at SLOT_BASE (6), active slots are 1..;
--   * IsAtStableMaster() is true while the stable window is up.
-- Any of those read wrongly -> a pass with a reason, not a wrong move.
local Host, AA = ...

local HunterPet = { name = "HunterPet" }

HunterPet.SLOT_BASE     = 6      -- GUESS: first stable slot number (retail)
HunterPet.ACTIVE_SLOT   = 1      -- GUESS: the active pet's slot number
HunterPet.MAX_MOVES     = 4      -- SetPetSlot calls per episode, then pass
HunterPet.MOVE_WAIT     = 3      -- seconds to let a move show in the lists
HunterPet.OPEN_WAIT     = 4      -- seconds to let the stable window open
HunterPet.OPEN_TRIES    = 4
HunterPet.FIND_SECS     = 20     -- master not in the object manager and not at wx,wy
HunterPet.CLOSE_WAIT    = 3
HunterPet.TAME_SECS     = 150    -- tame phase budget
HunterPet.TAME_CASTS    = 6
HunterPet.LEARN_SECS    = 180    -- learn phase budget
HunterPet.TAME_RANGE    = 25
HunterPet.TAME_BEAST    = 1515
HunterPet.LEARN_FIGHT_SECS = 20  -- s the new pet must fight when its book showed the ability at the tame

-- What outlives a step: the pet the guide stabled, the temporary tame.
--   stabled = { name, slot }   the pet we put in the stable (or are to fetch)
--   temp    = { name }         the pet we tamed to learn an ability
HunterPet.state = {}

-- ---------------------------------------------------------------- helpers --

local function log(level, fmt, ...)
    local args = { ... }
    pcall(function()
        local L = AA and AA.Log
        if L and L[level] then L[level](L, "HunterPet", fmt, unpack(args)) end
    end)
end

local function unwrap(v)
    if AA and AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
    end
    return v
end

-- Run fn; (true, results) or (false). A throw is a question, never an answer.
local function rd(fn, ...)
    local r = { pcall(fn, ...) }
    if not r[1] then return false end
    return true, r[2], r[3], r[4]
end

-- A protected call: through Unlock (PetAttack and the stable moves are
-- protected; a bare call is blocked), refused when Unlock is absent.
-- (true, results) / false.
local function prot(fn, ...)
    if type(fn) ~= "function" then return false end
    local H = AA.Host
    if not (H and type(H.Unlock) == "function") then
        AA.Log:Debug("HunterPet", "Unlock is unavailable; refusing a protected call.")
        return false
    end
    return rd(H.Unlock, fn, ...)
end

local function clock(ctx)
    if ctx and tonumber(ctx.now) then return ctx.now end
    local ok, t = rd(function() return GetTime() end)
    return ok and tonumber(t) or 0
end

local function stableApi() return type(C_StableInfo) == "table" and C_StableInfo or nil end

local function engineOf(ctx) return (ctx and ctx.engine) or AA.QuestEngine end

local function lower(s) return type(s) == "string" and s:lower() or "" end

local function firstName(v)
    if type(v) == "string" then return v ~= "" and v or nil end
    if type(v) == "table" then
        for i = 1, #v do if type(v[i]) == "string" and v[i] ~= "" then return v[i] end end
    end
    return nil
end

local function inCombat()
    local ok, v = rd(function() return UnitAffectingCombat and UnitAffectingCombat("player") end)
    return ok and v == true
end

-- ------------------------------------------------------------ stable reads --

-- A list of pets from a C_StableInfo getter: table (maybe empty) or nil.
local function petList(fname)
    local S = stableApi()
    if not (S and type(S[fname]) == "function") then return nil end
    local ok, l = rd(S[fname])
    if not ok or type(l) ~= "table" then return nil end
    return l
end

local function entName(e)
    if type(e) ~= "table" then return nil end
    local ok, n = rd(function() return unwrap(e.name) end)
    if ok and type(n) == "string" and n ~= "" then return n end
    return nil
end

local function entSlot(e)
    if type(e) ~= "table" then return nil end
    local ok, n = rd(function() return tonumber(unwrap(e.slotID or e.slot or e.petSlot)) end)
    if ok and type(n) == "number" then return n end
    return nil
end

-- Named pets of a list: array of { name, slot (maybe nil) }. Entries with no
-- name are not pets (an empty slot's placeholder).
local function pets(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, #list do
        local n = entName(list[i])
        if n then out[#out + 1] = { name = n, slot = entSlot(list[i]) } end
    end
    return out
end

local function numSlots()
    local S = stableApi()
    if not (S and type(S.GetNumStableSlots) == "function") then return nil end
    local ok, n = rd(S.GetNumStableSlots)
    n = ok and tonumber(unwrap(n)) or nil
    if n and n >= 0 then return n end
    return nil
end

-- true / false / nil
local function atStable()
    local S = stableApi()
    if S and type(S.IsAtStableMaster) == "function" then
        local ok, v = rd(S.IsAtStableMaster)
        if ok and type(v) == "boolean" then return v end
    end
    local ok, shown = rd(function()
        local f = StableFrame
        if f and f.IsShown then return f:IsShown() and true or false end
        return nil
    end)
    if ok and type(shown) == "boolean" then return shown end
    return nil
end

local function closeStable()
    local S = stableApi()
    if S and type(S.ClosePetStables) == "function" then rd(S.ClosePetStables) end
    -- HideUIPanel through Unlock (refused when absent), never bare: it drives
    -- Blizzard's UIPanel layout and a tainted call taints it.
    local ok, f = rd(function()
        local sf = StableFrame
        if sf and sf.IsShown and sf:IsShown() then return sf end
        return nil
    end)
    if ok and f and AA.Host then prot(AA.Host.HideUIPanel, f) end
end

-- One read of the whole picture: active pets, stabled pets, free stable slots.
-- Returns a table, or nil + a reason when any part is unreadable.
local function snapshot()
    local a = pets(petList("GetActivePetList"))
    if not a then return nil, "the stable's active-pet list cannot be read" end
    local s = pets(petList("GetStabledPetList"))
    if not s then return nil, "the stable's pet list cannot be read" end
    local total = numSlots()
    if not total then return nil, "the number of stable slots cannot be read" end
    local used = {}
    for i = 1, #s do
        if s[i].slot then used[s[i].slot] = true end
    end
    return { active = a, stabled = s, total = total, free = total - #s, used = used }
end

-- The first stable slot number that is certainly empty, or nil + reason.
local function freeSlot(snap)
    if snap.free < 1 then
        return nil, "no free stable slot -- not buying one (owner O-3)"
    end
    for i = 1, #snap.stabled do
        local sl = snap.stabled[i].slot
        if sl == nil then return nil, "the stable's slot numbers cannot be read" end
        if sl < HunterPet.SLOT_BASE then
            return nil, ("stabled pet '%s' reads slot %d, below the expected first stable slot %d"):format(
                snap.stabled[i].name, sl, HunterPet.SLOT_BASE)
        end
    end
    for k = HunterPet.SLOT_BASE, HunterPet.SLOT_BASE + snap.total - 1 do
        if not snap.used[k] then return k end
    end
    return nil, "every stable slot number is taken"
end

local function findPet(list, name)
    for i = 1, #list do
        if list[i].name == name then return list[i] end
    end
    return nil
end

-- What move, if any, gets the stable to the wanted state?
--   goal "stable":   no pet out.                -> move the active pet in
--   goal "withdraw": the wanted pet out.         -> (stable the temp pet,) move it out
-- Returns "done", why | "move", from, to, why | "pass", why
local function plan(goal, snap, want)
    local a = snap.active
    if goal == "stable" then
        if #a == 0 then return "done", "no pet is out" end
        if #a > 1 then return "pass", "more than one pet is out; the guide's single-pet step is left alone" end
        local from = a[1].slot
        if from == nil then return "pass", "the active pet's slot number cannot be read" end
        local to, why = freeSlot(snap)
        if not to then return "pass", why end
        return "move", from, to, ("stabling %s"):format(a[1].name)
    end
    -- withdraw
    if #a > 0 and want and findPet(a, want) then return "done", ("%s is already out"):format(want) end
    local target = want and findPet(snap.stabled, want) or nil
    if not want then
        if #snap.stabled == 1 and #a == 0 then target = snap.stabled[1]; want = target.name end
    end
    if not target then
        if #a > 0 then return "pass", "a different pet is out and the wanted pet is not in the stable" end
        return "pass", want and ("%s is not in the stable"):format(want)
            or "the guide does not say which pet and the stable holds several or none"
    end
    if #a > 0 then
        -- Someone else is out. Only the pet WE tamed is put away, and only
        -- into a free slot -- never swapped, never abandoned.
        local tmp = HunterPet.state.temp
        if not (tmp and findPet(a, tmp.name) and #a == 1) then
            return "pass", "another pet is out; it is not swapped for the stabled one"
        end
        local from = a[1].slot
        if from == nil then return "pass", "the temporary pet's slot number cannot be read" end
        local to, why = freeSlot(snap)
        if not to then return "pass", why .. " (the temporary pet stays out; none is abandoned)" end
        return "move", from, to, ("stabling the temporary pet %s"):format(a[1].name)
    end
    if target.slot == nil then return "pass", "the stabled pet's slot number cannot be read" end
    local st = HunterPet.state.stabled
    local toActive = (st and st.name == want and st.slot) or HunterPet.ACTIVE_SLOT
    return "move", target.slot, toActive, ("withdrawing %s"):format(want)
end

-- ------------------------------------------------------- reach & open -----

-- Gossip in front of the stable ("I'd like to stable my pet"): the first
-- option that names stabling -> opts, i; nil when there is none.
local function stableGossipOption(E)
    local shown, opts
    if E and type(E._gossipOpen) == "function" then
        local ok, s, o = rd(E._gossipOpen)
        if ok then shown, opts = s, o end
    end
    if shown ~= true or type(opts) ~= "table" then return nil end
    if type(E._gossipPress) ~= "function" then return nil end
    for i = 1, #opts do
        local nm
        rd(function() nm = lower(unwrap(opts[i].name)) end)
        if nm and nm:find("stable", 1, true) and not nm:find("buy", 1, true) then
            return opts, i
        end
    end
    return nil
end

-- Press it: an OPEN ATTEMPT, rate-limited (OPEN_WAIT) and bounded
-- (OPEN_TRIES). Only a press whose call answered true counts as pressed; a
-- refused press is still an attempt, so a gossip that never opens the window
-- cannot be pressed every tick for the whole episode.
-- "running", why | "pass", why | nil (no option, or the press was refused).
local function pressStableGossip(E, m, t)
    local opts, i = stableGossipOption(E)
    if not opts then return nil end
    m.gossips = m.gossips or 0
    if m.gossipAt and (t - m.gossipAt) < HunterPet.OPEN_WAIT then
        return "running", "waiting for the stable window"
    end
    if m.gossips >= HunterPet.OPEN_TRIES then
        return "pass", "the stable gossip option did not open the stable window"
    end
    m.gossips, m.gossipAt = m.gossips + 1, t
    local ok, r = rd(E._gossipPress, opts, i)
    if ok and r == true then return "running", "choosing the stable option" end
    return nil
end

-- Walk to the master and open the stable. "open" | "running" | "pass", why
local function reachAndOpen(act, ctx, m)
    local E = engineOf(ctx)
    local t = clock(ctx)
    m.reachAt = m.reachAt or t
    if atStable() == true then return "open" end

    local who = firstName(act.names)
    local unit
    if who and E and type(E._nearestUnit) == "function" then
        local ok, u = rd(E._nearestUnit, who, nil, false, false)
        if ok then unit = u end
    end
    if not unit and not who then
        local OM = AA.ObjectManager
        if OM and OM.NearestService then
            local ok, u = rd(function() return OM:NearestService("stablemaster", 120) end)
            if ok then unit = u end
        end
    end

    if not unit then
        if tonumber(act.wx) and tonumber(act.wy) and E and type(E._routeWalkTo) == "function" then
            local ok, walking = rd(function()
                return E:_routeWalkTo(act.wx, act.wy, 6, "walking to the stable master", who)
            end)
            if ok and walking == true then return "running", "walking to the stable master" end
        end
        m.lostAt = m.lostAt or t
        if (t - m.lostAt) >= HunterPet.FIND_SECS then
            return "pass", ("the stable master%s is not where the guide puts them"):format(
                who and (" " .. who) or "")
        end
        return "running", "looking for the stable master"
    end
    m.lostAt = nil

    local ok, ux, uy, uz = rd(function() return unit.position() end)
    local okD, d = rd(function() return unit.distance end)
    d = okD and tonumber(d) or nil
    local range = 3
    if ok and ux and (d == nil or d > range) and AA.QuestEngine and AA.QuestEngine._walk then
        local okW, walking, over = rd(AA.QuestEngine._walk, ux, uy, uz, range, nil, who or "stable master")
        if okW and walking == false and over == "struck" then
            return "pass", "the stable master cannot be reached"
        end
        if okW and walking then return "running", "walking to the stable master" end
    end

    local gv, gwhy = pressStableGossip(E, m, t)
    if gv then return gv, gwhy end

    m.opens = m.opens or 0
    if m.openAt and (t - m.openAt) < HunterPet.OPEN_WAIT then
        return "running", "waiting for the stable window"
    end
    if m.opens >= HunterPet.OPEN_TRIES then
        return "pass", "the stable window did not open"
    end
    local QI = AA.QuestInteraction
    local fired, why
    if QI and QI.SoftInteract then
        local okI, f, w = rd(function() return QI:SoftInteract(unit) end)
        if okI then fired, why = f, w end
    end
    if fired then
        m.opens = m.opens + 1
        m.openAt = t
    elseif why == "toofar" and ok and ux and AA.QuestEngine and AA.QuestEngine._walk then
        rd(AA.QuestEngine._walk, ux, uy, uz, range, nil, who or "stable master")
    end
    return "running", "opening the stable"
end

-- ------------------------------------------------------------ stable work --

-- The stable / withdraw errand. m is the per-episode memo.
local function doStable(act, ctx, m)
    if inCombat() then return "running", "in combat -- holding the stable errand" end
    local t = clock(ctx)
    local goal = act.withdraw == true and "withdraw" or "stable"
    m.goal = goal

    -- A step already finished and closing.
    if m.closing then
        local at = atStable()
        if at == false or (t - m.closing) >= HunterPet.CLOSE_WAIT then
            return "done", m.doneWhy or "stable errand finished"
        end
        return "running", "closing the stable"
    end

    local r, why = reachAndOpen(act, ctx, m)
    if r == "pass" then closeStable(); return "pass", why end
    if r ~= "open" then return r, why end

    local snap, bad = snapshot()
    if not snap then closeStable(); return "pass", bad end

    -- Who to withdraw: the pet we put away, if we know it.
    local want = goal == "withdraw" and HunterPet.state.stabled and HunterPet.state.stabled.name or nil
    -- ...or the only pet in the stable, once chosen, stays the one wanted.
    want = want or m.wantName

    -- A move in flight: wait for the lists to show it before judging it.
    if m.sentAt and (t - m.sentAt) < HunterPet.MOVE_WAIT then
        return "running", m.sentWhy or "moving the pet"
    end

    local verdict, a1, a2, a3 = plan(goal, snap, want)
    if verdict == "done" then
        m.doneWhy = a1
        if goal == "stable" and m.rememberedName then
            -- confirmed: the pet we meant to stable is in the stable now
            if findPet(snap.stabled, m.rememberedName) then
                HunterPet.state.stabled = { name = m.rememberedName, slot = m.rememberedSlot }
            end
        end
        if goal == "withdraw" then
            local keep = HunterPet.state.stabled
            if keep and want == keep.name then HunterPet.state.stabled = nil end
        end
        log("Info", "route step %s: stable errand (%s) finished: %s", tostring(ctx and ctx.idx), goal, a1)
        closeStable()
        m.closing = t
        return "running", "closing the stable"
    elseif verdict == "pass" then
        closeStable()
        return "pass", a1
    end

    -- verdict == "move"
    local from, to, mvWhy = a1, a2, a3
    if goal == "withdraw" and not want and #snap.stabled == 1 then m.wantName = snap.stabled[1].name end
    m.moves = (m.moves or 0) + 1
    if m.moves > HunterPet.MAX_MOVES then
        closeStable()
        return "pass", "the pet did not move after several tries -- left where it is"
    end
    if goal == "stable" and not m.rememberedName and #snap.active == 1 then
        m.rememberedName, m.rememberedSlot = snap.active[1].name, snap.active[1].slot
    end
    -- Only into a slot that was just read as empty (plan() guarantees it for a
    -- stable move; a withdraw goes to the active slot, which holds no pet).
    local S = stableApi()
    if not (S and type(S.SetPetSlot) == "function") then
        closeStable()
        return "pass", "this client has no SetPetSlot to move a pet with"
    end
    local okC = prot(S.SetPetSlot, from, to)
    if not okC then
        closeStable()
        return "pass", "the client refused the pet move"
    end
    log("Info", "route step %s: %s (slot %s -> %s).", tostring(ctx and ctx.idx), mvWhy, tostring(from), tostring(to))
    m.sentAt, m.sentWhy = t, mvWhy
    return "running", mvWhy
end

-- -------------------------------------------------------------- petlearn --

local function knowsPetSpell(id)
    if not tonumber(id) then return nil end
    local ok, v = rd(function() return IsSpellKnown(id, true) end)
    if ok and type(v) == "boolean" then return v end
    return nil
end

local function knowsTame()
    for _, fname in ipairs({ "IsPlayerSpell", "IsSpellKnown" }) do
        local f = AA.Host[fname]
        if type(f) == "function" then
            local ok, v = rd(f, HunterPet.TAME_BEAST)
            if ok and v == true then return true end
        end
    end
    return false
end

-- The pet that is out, by name: string | false (definitely none) | nil.
local function petOut()
    local a = pets(petList("GetActivePetList"))
    local exists
    local ok, v = rd(function() return UnitExists and UnitExists("pet") end)
    if ok and type(v) == "boolean" then exists = v end
    if a then
        if #a > 0 then return a[1].name end
        if exists == true then return nil end   -- the lists say none, the unit says one
        return false
    end
    if exists == true then
        local okN, n = rd(function() return unwrap(UnitName("pet")) end)
        if okN and type(n) == "string" then return n end
        return nil
    end
    return nil
end

-- Tame one of the listed beasts. true while it can act.
local function tameStep(act, ctx, m)
    local E = engineOf(ctx)
    local casting, channeling = false, false
    rd(function() casting = UnitCastingInfo("player") ~= nil end)
    rd(function() channeling = UnitChannelInfo("player") ~= nil end)
    if casting or channeling then return true end

    local beasts = type(act.beasts) == "table" and act.beasts or {}
    if #beasts == 0 and type(act.beast) == "string" then beasts = { act.beast } end
    if #beasts == 0 then
        -- The guide names no beast: the engine's own "any wildlife beast".
        if E and type(E._doTame) == "function" then
            local ok = rd(function() return E:_doTame() end)
            return ok
        end
        return false
    end

    local best, bd
    for i = 1, #beasts do
        if E and type(E._nearestUnit) == "function" then
            local ok, u, d = rd(E._nearestUnit, beasts[i], nil, true, true)
            if ok and u and (not bd or (d or 1e9) < bd) then best, bd = u, d or 1e9 end
        end
    end
    if not best then
        if tonumber(act.wx) and tonumber(act.wy) and E and type(E._routeWalkTo) == "function" then
            rd(function() return E:_routeWalkTo(act.wx, act.wy, 10, "looking for a beast to tame") end)
        end
        return true
    end
    local ok, bx, by, bz = rd(function() return best.position() end)
    if bd > HunterPet.TAME_RANGE and ok and bx and AA.QuestEngine and AA.QuestEngine._walk then
        rd(AA.QuestEngine._walk, bx, by, bz, HunterPet.TAME_RANGE - 5, nil, beasts[1])
        return true
    end
    -- Target it and verify it is a beast before the cast (a cast on a
    -- non-beast wastes the channel).
    local ptr
    if AA.QuestEngine and AA.QuestEngine._ptrOf then
        local okP, p = rd(AA.QuestEngine._ptrOf, best)
        if okP then ptr = p end
    end
    if ptr == nil then return true end
    prot(AA.Host and AA.Host.TargetUnit, ptr)
    local isBeast = false
    local readOk = rd(function()
        local ct = UnitCreatureType("target")
        if AA.CanonCreatureType then ct = AA.CanonCreatureType(ct) end   -- localised (#92)
        isBeast = ct == "Beast"
            and UnitCanAttack("player", "target")
            and not UnitIsDead("target")
            and not UnitPlayerControlled("target")
    end)
    if not (readOk and isBeast) then return true end
    if (m.casts or 0) >= HunterPet.TAME_CASTS then return true end
    m.casts = (m.casts or 0) + 1
    rd(function() if AA.Engine and AA.Engine.CastByID then AA.Engine.CastByID(HunterPet.TAME_BEAST) end end)
    return true
end

-- Let the new pet fight so it can show the ability.
local function petFight(act, ctx, m)
    local t = clock(ctx)
    if m.fightAt and (t - m.fightAt) < 3 then return end
    m.fightAt = t
    local hasTarget = false
    rd(function()
        hasTarget = UnitExists("target") and UnitCanAttack("player", "target")
            and not UnitIsDead("target") and true or false
    end)
    if not hasTarget then
        local E = engineOf(ctx)
        local beasts = type(act.beasts) == "table" and act.beasts or {}
        for i = 1, #beasts do
            if E and type(E._nearestUnit) == "function" then
                local ok, u, d = rd(E._nearestUnit, beasts[i], nil, true, true)
                if ok and u and (d or 1e9) <= 40 then
                    local okP, ptr = rd(AA.QuestEngine._ptrOf, u)
                    if okP and ptr ~= nil then
                        prot(AA.Host and AA.Host.TargetUnit, ptr)
                        hasTarget = true
                    end
                    break
                end
            end
        end
    end
    if hasTarget then prot(AA.Host and AA.Host.PetAttack) end
end

-- Is the pet fighting? true / false / nil.
local function petInCombat()
    local ok, v = rd(function() return unwrap(UnitAffectingCombat("pet")) end)
    if ok and type(v) == "boolean" then return v end
    return nil
end

-- Find a stable master near enough to restore the original pet at.
local function nearbyStableAct()
    local OM = AA.ObjectManager
    if not (OM and OM.NearestService) then return nil end
    local ok, u = rd(function() return OM:NearestService("stablemaster", 150) end)
    if not (ok and u) then return nil end
    local okN, n = rd(function() return unwrap(u.name) end)
    local okP, x, y = rd(function() return u.position() end)
    return { action = "stable", withdraw = true,
             names = okN and type(n) == "string" and { n } or nil,
             wx = okP and x or nil, wy = okP and y or nil }
end

local function doPetLearn(act, ctx, m)
    local id = tonumber(act.spellId)
    if not id then return "pass", "the guide names no pet ability" end
    local t = clock(ctx)
    m.phase = m.phase or "check"
    local st = HunterPet.state

    local known = knowsPetSpell(id)
    if known == nil then return "pass", "the pet spellbook cannot be read" end

    -- Known before anything was tamed: RXP counts it done too. With OUR
    -- temporary pet out, the book showing the ability is not proof it was
    -- learned (a tamed beast's book holds its own abilities from the start):
    -- restore only once the lesson was confirmed (st.temp.learned).
    if known == true and m.phase == "check" then
        if st.temp and st.stabled then
            if st.temp.learned then m.phase, m.restoreAt = "restore", t
            else m.phase, m.phaseAt = "learn", t end
        elseif not st.temp then
            return "done", "the pet ability is already known"
        end
    end
    if inCombat() and m.phase ~= "learn" then return "running", "in combat -- holding" end

    if m.phase == "check" then
        if not knowsTame() then return "pass", "Tame Beast is not known" end
        local out = petOut()
        if out == nil then return "pass", "whether a pet is out cannot be read" end
        if out and not (st.temp and st.temp.name == out) then
            return "pass", ("%s is out; the guide's stable step must put it away first -- no pet is abandoned"):format(out)
        end
        if out and st.temp then m.phase = "learn" else m.phase = "tame" end
        m.phaseAt = t
    end

    if m.phase == "tame" then
        if (t - m.phaseAt) > HunterPet.TAME_SECS then return "pass", "no beast was tamed in time" end
        local out = petOut()
        if type(out) == "string" then
            st.temp = { name = out, knownAtTame = known }
            log("Info", "route step %s: tamed %s to learn pet ability %d.", tostring(ctx and ctx.idx), out, id)
            m.phase, m.phaseAt = "learn", t
        else
            if not tameStep(act, ctx, m) then return "pass", "nothing here can tame a beast" end
            return "running", "taming a beast to learn a pet ability"
        end
    end

    if m.phase == "learn" then
        -- Time the new pet has spent fighting (the ability is learned by its use).
        local pc = petInCombat()
        if pc == true then
            if m.fightT then m.fightSecs = (m.fightSecs or 0) + math.max(0, t - m.fightT) end
            m.fightT = t
        else
            m.fightT = nil
        end
        -- Confirmed only when the book turned true AFTER the tame, or -- when
        -- the book already showed it at the tame (or that read was a nil) --
        -- after the pet has fought long enough to have used it.
        local tmp = st.temp
        local confirmed = known == true and (
            (tmp and (tmp.learned or tmp.knownAtTame == false))
            or (m.fightSecs or 0) >= HunterPet.LEARN_FIGHT_SECS)
        if confirmed then
            if tmp then tmp.learned = true end
            m.phase, m.restoreAt = "restore", t
        else
            if (t - m.phaseAt) > HunterPet.LEARN_SECS then
                return "pass", "the pet did not learn the ability in time -- the pet stays out"
            end
            local out = petOut()
            if out == false then return "pass", "the tamed pet is gone" end
            petFight(act, ctx, m)
            return "running", "fighting with the new pet to learn the ability"
        end
    end

    if m.phase == "restore" then
        if not (st.stabled or st.temp) then return "done", "learned" end
        m.stab = m.stab or {}
        local inner = m.restoreAct
        if not inner then
            inner = nearbyStableAct()
            if not inner then
                return "done", "learned; no stable master is near -- the guide's withdraw step restores the pet"
            end
            m.restoreAct = inner
        end
        local v, why = doStable(inner, ctx, m.stab)
        if v == "done" then
            -- The temporary pet is in the stable now (kept there, never
            -- abandoned); it is no longer "the pet that is out".
            if st.temp and petOut() ~= st.temp.name then st.temp = nil end
            return "done", "learned the ability and restored the original pet"
        end
        if v == "pass" then
            return "done", "learned; " .. tostring(why) .. " -- the guide's withdraw step retries"
        end
        return "running", why
    end
    return "pass", "unexpected pet-learning state"
end

-- --------------------------------------------------------------- entry ----

function HunterPet:Handle(act, ctx)
    if type(act) ~= "table" then return "pass", "no action" end
    local key = (ctx and ctx.key) or act.action
    local m = (ctx and ctx.memo) or {}
    if ctx then ctx.memo = m end
    local ok, v, why = pcall(function()
        if key == "petlearn" then return doPetLearn(act, ctx, m) end
        if key == "stable" then return doStable(act, ctx, m) end
        return "pass", ("HunterPet does not handle '%s'"):format(tostring(key))
    end)
    if not ok then
        pcall(closeStable)
        return "pass", "the pet errand failed: " .. tostring(v)
    end
    if v ~= "running" and v ~= "done" and v ~= "pass" then
        return "pass", "the pet errand gave no answer"
    end
    return v, why
end

AA.HunterPet = HunterPet
return HunterPet
