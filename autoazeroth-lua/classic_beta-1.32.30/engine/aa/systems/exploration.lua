-- aa/systems/exploration.lua
-- AA.Exploration -- the five errands on the Questing script's Exploration tab.
--
-- Spec: docs/superpowers/specs/2026-10-09-exploration-tab-design.md
--
-- Owner, 2026-10-09: "Cook whilst questing, Make bandages whilst questing,
-- Pick herbs whilst questing, Mine nodes whilst questing" -- and, of a
-- campfire, "go to it as a priority, and use /sit to sit down and wait to get
-- the buff, then carry on? buffs are buffs".
--
-- === WHAT IS HERE =========================================================
--
-- THE RULES, PURE. What counts as a camp, which bandage is best, which raw
-- food has a recipe, which node may be detoured for -- each takes its world as
-- arguments and answers, so tools/test_exploration.lua runs them with no
-- client at all.
--
-- THE ERRANDS, BOUNDED. One at a time. An errand owns the engine's tick while
-- it runs, under a state label of its own (CRAFT for bandages and cooking,
-- CAMP for a campfire, GATHER for a herb or an ore node), and every wait in
-- it has an end. One Info line when it starts and one when it ends.
--
-- THE ENGINE'S PART IS ONE GATE AND THREE HOOKS (aa/systems/quest_engine.lua,
-- _exploreTick and _exploreStop). The gate sits below everything that
-- outranks looting -- dead/recover, a retreat, the dialog driver, a pull being
-- walked back, defending, rest-first, the loot stand-down, bags, REST, CLEAR
-- and a vendor run -- and above the route / quest-log dispatch. It hands over
-- `ctx`: what is in the way (sick, dialog, resting, taxi, busy) and the
-- engine's own mover (ctx.nav) and stop (ctx.stop), so a walk of ours is
-- ordinary quest travel: routed round aggro rings, throttled, and named on
-- the Quest Sequence window.
--
-- === ALL FIVE DEFAULT OFF =================================================
--
-- With all five off, Enabled() is the settings checks and nothing else: no
-- object scan, no bag read, no aura read. tools/test_exploration.lua and
-- tools/test_quest_engine.lua both pin that.
--
-- === A NIL IS A QUESTION ==================================================
--
-- Every client read is a seam (E._*) that answers a value, a definite "no",
-- or nil for "could not tell". Nil never starts an errand: it is logged once
-- at Debug and the engine quests on.
--
-- CLASSIC FLAVOURS ONLY for now (the spec's rule): the node lists, the
-- profession data and the camp objects are all this lineage's.
local Host, AA = ...

local E = { name = "Exploration" }
local LOG = "Exploration"

-- The settings, in the store the Exploration tab's controls already use
-- (quest.engine.*). NOT in quest_engine.lua's DEF: that table is in bijection
-- with the Settings page (tools/test_quest_panel_keys.lua), and these are
-- read here. The same test holds this table against the Exploration tab.
local CFG = "quest.engine."
local DEF = { explore_cook = false, explore_bandages = false,
              explore_herbs = false, explore_mine = false,
              explore_campfire = false,
              -- How far off its position the character goes for a herb or an
              -- ore node, in yards (2D). The slider runs 10 to 120.
              explore_radius = 50 }
E.DEF = DEF
local RADIUS_MIN, RADIUS_MAX = 10, 120

-- An errand that failed is not retried for this long (per node, per fire, per
-- craft kind). The spec's number.
E.RETRY_SECS = 120

-- A switch is ON only when the profile holds a real `true`. These are opt-in:
-- a string from an imported profile, or a setting that cannot be read, must
-- not send the character off its route.
local function on(key)
    local C = AA.Config
    if not (C and C.Get) then return false end
    local ok, v = pcall(C.Get, C, CFG .. key, DEF[key])
    return ok and v == true
end
E._on = on

function E:Enabled()
    return on("explore_campfire") or on("explore_bandages") or on("explore_cook")
        or on("explore_herbs") or on("explore_mine")
end

function E:Radius()
    local v
    local C = AA.Config
    if C and C.Get then
        local ok, raw = pcall(C.Get, C, CFG .. "explore_radius", DEF.explore_radius)
        if ok then v = tonumber(raw) end
    end
    if not v then v = DEF.explore_radius end
    if v < RADIUS_MIN then v = RADIUS_MIN end
    if v > RADIUS_MAX then v = RADIUS_MAX end
    return v
end

-- ================================================================== seams
--
-- Every client read and every client act, one function each, so a test can
-- stand in for the client and COUNT what was asked.

function E._now() return (GetTime and GetTime()) or 0 end

-- true on a classic-era flavour, false on retail, nil when it cannot be told.
function E._classic()
    local F = AA.Flavour
    if not (F and F.IsClassic) then return nil end
    local ok, c = pcall(F.IsClassic, F)
    if not ok or c == nil then return nil end
    return c and true or false
end

function E._playerPos()
    local fn = Host.ObjectPosition
    if type(fn) ~= "function" then return nil end
    local ok, x, y, z = pcall(fn, "player")
    if not ok or type(x) ~= "number" or type(y) ~= "number" then return nil end
    return x, y, z
end

-- true / false, or nil when the read itself failed.
function E._inCombat()
    local fn = UnitAffectingCombat
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, "player")
    if not ok then return nil end
    local okB, b = pcall(function() return v and true or false end)
    if not okB then return nil end
    return b
end

-- A cast or a channel is on the bar. Unreadable reads "not casting": it only
-- ever costs a wait, never a false success.
-- Still moving? true / false. The client's own speed read; an unreadable speed
-- reads "not moving" (AA.IsMoving's default), which only ever costs the bounded
-- wait below, never a sit that does not happen.
function E._moving()
    if type(AA.IsMoving) == "function" then
        local ok, v = pcall(AA.IsMoving, "player")
        if ok then return v and true or false end
    end
    return false
end

function E._casting()
    local sb = AA.SafeBool
    if not sb then return false end
    if sb(false, UnitCastingInfo, "player") then return true end
    if sb(false, UnitChannelInfo, "player") then return true end
    return false
end

local function unwrap(v) return AA.Unwrap and AA.Unwrap(v) or v end
local function unwrapNum(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end

-- The game objects the object manager holds, as plain rows:
--   { name, x, y, z, guid, id, obj }
-- nil when the list itself cannot be had. An object whose POSITION cannot be
-- read is left out (nothing can be decided about it); one whose NAME cannot
-- be read stays in with name = nil, and matches nothing.
--
-- "objects" with List, not "gameobjects" ([CBAPI-30.8]: List does not convert
-- the bucket name). Traits arrive through __index ([CBGATH-4.9]), each read
-- is pcall'd, and every value is unwrapped before it is used.
-- WAS THIS OBJECT PLACED BY SOMEONE, or is it part of the world?
--   true   it has a creator (a player put it down)
--   false  it has none (a world spawn: an inn's hearth, a camp's own fire)
--   nil    cannot tell
-- Owner, 2026-10-10, at a world campfire the bot had walked to: "should we be
-- checking campfire GUID to see who owns it ... if its a player then we go
-- sit, otherwise we ignore". MEASURED that night on classic_beta, on five
-- world "Campfire" / "Bonfire" objects in Darkshore: ObjectCreator(pointer)
-- answers a plain boolean FALSE for every one of them (and for "player"). A
-- player-placed fire was not there to measure, so "anything that is not false
-- or nil" is read as "has a creator" -- except a creator we can SEE is not a
-- player. Reads go by the pointer; a throw is "cannot tell".
function E._madeBySomeone(ob)
    local fn = Host.ObjectCreator
    if type(fn) ~= "function" or type(ob) ~= "table" then return nil end
    local okP, ptr = pcall(function() return ob.pointer end)
    if not okP or ptr == nil then return nil end
    local ok, who = pcall(fn, ptr)
    if not ok then return nil end
    who = unwrap(who)
    if who == false or who == nil then return false end
    if type(who) == "string" then
        if who == "" then return false end
        -- A guid we can read names its kind; only a player's counts.
        if who:find("^Creature%-") or who:find("^GameObject%-") or who:find("^Vehicle%-") then return false end
    end
    return true
end

function E._objects()
    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil end
    local ok, list = pcall(OM.List, OM, "objects")
    if not ok or type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, #list do
        local ob = list[i]
        if type(ob) == "table" then
            local row = { obj = ob }
            pcall(function()
                local x, y, z = ob.position()
                if type(x) == "number" and type(y) == "number" then row.x, row.y, row.z = x, y, z end
            end)
            if row.x then
                pcall(function()
                    local n = unwrap(ob.name)
                    if type(n) == "string" and n ~= "" then row.name = n end
                end)
                pcall(function()
                    local g = unwrap(ob.guid)
                    if type(g) == "string" and g ~= "" then row.guid = g end
                end)
                pcall(function()
                    local id = unwrapNum(ob.id)
                    if type(id) == "number" then row.id = id end
                end)
                row.made = E._madeBySomeone(ob)
                out[#out + 1] = row
            end
        end
    end
    return out
end

-- The player's buffs as { { name, id }, ... }, or nil when they cannot be
-- read. THROUGH Unlock ([CBAPI-1]): a bare C_UnitAuras call throws on this
-- client. The same walk as QuestEngine._resSickRead, over HELPFUL. Each field
-- is a secret until unwrapped; a read that throws anywhere is "cannot tell".
function E._auras()
    local C, U = C_UnitAuras, Host.Unlock
    if type(C) ~= "table" or type(U) ~= "function" or not C.GetAuraDataByIndex then return nil end
    local out = {}
    local ok = pcall(function()
        for i = 1, 40 do
            local d = U(C.GetAuraDataByIndex, "player", i, "HELPFUL")
            if type(d) ~= "table" then break end
            local name, id = unwrap(d.name), unwrapNum(d.spellId)
            out[#out + 1] = { name = (type(name) == "string") and name or nil,
                              id = (type(id) == "number") and id or nil }
        end
    end)
    if not ok then return nil end
    return out
end

-- /sit and /stand. The function object through Unlock, never the name
-- ([CBAPI-30.4]: Unlock(DoEmote, "SIT") is accepted; whether the character is
-- seated CANNOT be read back on this client, so the errand never asks).
-- SIT AND STAND ARE SLASH COMMANDS, NOT DoEmote. MEASURED live, 2026-10-10,
-- standing 5.6 yd from a player's Basic Campfire with the errand in its sit
-- phase: Unlock(DoEmote, "SIT") returns without error and the character does
-- NOT sit (the owner: "it doesnt actually sit ... in game i would have to type
-- /sit"). AA.Engine.protected.RunMacroText("/sit") -- the very thing the
-- player types -- sat it down, and 25 s later the buff landed. So the macro
-- line goes first; DoEmote stays as the fallback for a client without it.
E.EMOTE_SLASH = { SIT = "/sit", STAND = "/stand" }
function E._emote(token)
    local slash = E.EMOTE_SLASH[token]
    -- The native handed to Unlock. AA.Engine.protected.RunMacroText made the bare call from
    -- tainted code: ADDON_ACTION_FORBIDDEN on every sit, pcall still ok, so it claimed a
    -- sit that never happened. No ban-risk fallback to a bare call if either is missing.
    local rm, unlock = Host.RunMacroText, Host.Unlock
    if slash and type(rm) == "function" and type(unlock) == "function" then
        if pcall(unlock, rm, slash, "LeftButton") then return true end
    end
    local fn = Host.DoEmote
    if type(fn) ~= "function" then return false end
    return (pcall(function()
        if type(Host.Unlock) ~= "function" then error("Host.Unlock unavailable", 0) end
        Host.Unlock(fn, token)
    end))
end

-- === PROFESSIONS, BAGS AND CRAFTING =======================================
--
-- MEASURED on classic_beta 1.16.2, 2026-10-09, through the agent bridge
-- (MARKER=EXPLORE-PROBE-1; a level 19 warrior with First Aid 86, Cooking 52,
-- Mining 3 and no Herbalism):
--
--   C_SkillInfo.GetSkillLineInfoByID(129)  First Aid  rank=86 max=150
--   C_SkillInfo.GetSkillLineInfoByID(185)  Cooking    rank=52 max=75
--   C_SkillInfo.GetSkillLineInfoByID(186)  Mining     rank=3  max=75
--   C_SkillInfo.GetSkillLineInfoByID(182)  nil        (no Herbalism)
--   _G.GetNumSkillLines / GetSkillLineInfo / DoTradeSkill   nil -- gone
--
--   IsPlayerSpell(3275 Linen / 3276 Heavy Linen / 3277 Wool Bandage)  true
--   IsPlayerSpell(3278 Heavy Wool, 7928 Silk ...)                     false
--   IsSpellKnown(<any recipe>)                                        false
--   C_TradeSkillUI.GetRecipeInfo(3275).learned    false  <- with no window
--   C_TradeSkillUI.GetCraftableCount(3275)        0      <- with 24 linen
--   C_TradeSkillUI.GetAllRecipeIDs()              {}     <- with no window
--
-- So: skill is C_SkillInfo by line id; a recipe is KNOWN when IsPlayerSpell
-- says so; and nothing C_TradeSkillUI answers with the profession window shut
-- can be believed. The recipes, their reagents and what they make come from
-- the game-file packs (AA.ProfessionPack -- skilllineability), never from a
-- retail table.
E.SKILL = { firstAid = 129, cooking = 185, herbalism = 182, mining = 186 }

-- A profession's rank: a number; false when the character does not have it;
-- nil when it cannot be told. "Not known" is a nil from GetSkillLineInfoByID,
-- and that is only believed while the skill list itself is readable (it has
-- been seen to read 0 lines -- [CBGATH] section 2).
function E._skill(lineId)
    local C = C_SkillInfo
    if type(C) ~= "table" or type(C.GetSkillLineInfoByID) ~= "function" then return nil end
    local ok, info = pcall(C.GetSkillLineInfoByID, lineId)
    if not ok then return nil end
    if info == nil then
        local n
        pcall(function() n = unwrapNum(C.GetNumSkillLines()) end)
        if type(n) == "number" and n > 0 then return false end
        return nil
    end
    if type(info) ~= "table" then return nil end
    local rank
    pcall(function() rank = unwrapNum(info.rank) end)
    if type(rank) ~= "number" then return nil end
    return rank
end

-- item id -> how many, across the backpack and the four bags; nil when the
-- bags cannot be read (no container API, a throw, or a backpack of 0 slots).
function E._bagCounts()
    local C = C_Container
    if type(C) ~= "table" or not C.GetContainerNumSlots or not C.GetContainerItemInfo then return nil end
    local out, slots = {}, 0
    local ok = pcall(function()
        for bag = 0, 4 do
            local n = unwrapNum(C.GetContainerNumSlots(bag)) or 0
            slots = slots + n
            for slot = 1, n do
                local info = C.GetContainerItemInfo(bag, slot)
                if type(info) == "table" then
                    local id = unwrapNum(info.itemID)
                    if type(id) == "number" then
                        out[id] = (out[id] or 0) + (unwrapNum(info.stackCount) or 1)
                    end
                end
            end
        end
    end)
    if not ok or slots == 0 then return nil end
    return out
end

-- Free bag slots, as Looting counts them (99 when it cannot tell -- its own
-- sentinel, and "cannot tell" is not "full").
function E._freeSlots()
    local L = AA.Looting
    if not (L and L.FreeBagSlots) then return nil end
    local ok, n = pcall(L.FreeBagSlots, L)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

-- The game-file recipe pack for a profession: spell id -> { name, reagents =
-- { { item, n }, ... }, creates = { item, min, max }, category }.
function E._recipes(slug)
    local P = AA.ProfessionPack
    if not (P and P.Load) then return nil end
    local ok, data = pcall(P.Load, P, slug)
    if not ok or type(data) ~= "table" or type(data.recipes) ~= "table" then return nil end
    return data.recipes
end

-- Does the character know this recipe? true / false, nil when unreadable.
function E._known(spellId)
    local fn = IsPlayerSpell
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, spellId)
    if not ok or v == nil then return nil end
    local okB, b = pcall(function() return v and true or false end)
    if not okB then return nil end
    return b
end

-- What a bandage heals for (the consumables catalogue's `amount`), or nil for
-- an item that is not a bandage. This is what "best" is measured by.
function E._bandageAmount(itemId)
    local Cn = AA.Consumables
    if not (Cn and Cn.Entry) then return nil end
    local ok, row = pcall(Cn.Entry, Cn, itemId)
    if not ok or type(row) ~= "table" or row.kind ~= "bandage" then return nil end
    return tonumber(row.amount) or 0
end

-- Is this item a bandage of any kind? The same classification Rest uses.
function E._isBandage(itemId)
    local Cn = AA.Consumables
    if not (Cn and Cn.Kind) then return false end
    local ok, kind = pcall(Cn.Kind, Cn, itemId)
    return ok and kind == "bandage"
end

-- The text of every UNFINISHED item objective in the quest log, lower case
-- ("chunk of boar meat: 2/5"); nil when the log cannot be asked. Crafting
-- consumes reagents, and a reagent a quest is collecting is not ours to use.
function E._questWants()
    local QS = AA.QuestState
    if not (QS and QS.Log and QS.Objectives) then return nil end
    local out = {}
    local ok = pcall(function()
        local log = QS:Log()
        for i = 1, #(log or {}) do
            local objs = QS:Objectives(log[i].questID)
            for k = 1, #(objs or {}) do
                local ob = objs[k]
                if type(ob) == "table" and ob.type == "item" and not ob.finished
                    and type(ob.text) == "string" then
                    out[#out + 1] = ob.text:lower()
                end
            end
        end
    end)
    if not ok then return nil end
    return out
end

-- item id -> name for a profession's reagents and products, from the same
-- game-file pack as its recipes.
function E._itemNames(slug)
    local P = AA.ProfessionPack
    if not (P and P.Load) then return nil end
    local ok, data = pcall(P.Load, P, slug)
    if not ok or type(data) ~= "table" or type(data.itemName) ~= "table" then return nil end
    return data.itemName
end

-- === HOW A CRAFT IS ISSUED IS NOT MEASURED ================================
--
-- Nothing may be cast from the agent bridge, so which call actually crafts on
-- this client is an OWED LIVE CHECK. Two are possible, and each is judged by
-- its OUTCOME (a cast on the bar, the item in the bags), never by its return
-- -- a refused protected call still pcalls as ok on this build:
--
--   "cast"        the recipe's own spell, through the unlocker's protected
--                 CastSpellByID (as aa/systems/fishing_classic.lua casts).
--                 One item per call. No window.
--   "tradeskill"  C_TradeSkillUI.OpenTradeSkill(skillLine), then
--                 C_TradeSkillUI.CraftRecipe(recipe, n) once
--                 IsTradeSkillReady() -- the modern surface, which is the
--                 only tradeskill API this client has ([CBGATH] section 3).
--                 Opens the profession window; E._tradeClose shuts it.
--
-- The errand tries them in this order, gives a method three issues to produce
-- anything, and remembers the one that worked for the rest of the session.
E.CRAFT_METHODS = { "cast", "tradeskill" }

-- Returns fired, how. `how` is "opened" when the call opened the profession
-- window rather than crafting (the craft follows on the next issue).
function E._craft(method, spellId, n, skillLine)
    if method == "cast" then
        local prot = AA.Engine and AA.Engine.protected
        local fn = prot and prot.CastSpellByID
        if type(fn) == "function" then return (pcall(fn, spellId)) end
        if type(Host.Unlock) == "function" and type(Host.CastSpellByID) == "function" then
            return (pcall(Host.Unlock, Host.CastSpellByID, spellId))
        end
        return false
    end
    if method == "tradeskill" then
        local C, U = Host.C_TradeSkillUI, Host.Unlock
        if type(C) ~= "table" or type(U) ~= "function" then return false end
        local ready = false
        pcall(function() ready = C.IsTradeSkillReady() and true or false end)
        if not ready then
            if type(C.OpenTradeSkill) ~= "function" then return false end
            return (pcall(U, C.OpenTradeSkill, skillLine)), "opened"
        end
        if type(C.CraftRecipe) ~= "function" then return false end
        return (pcall(U, C.CraftRecipe, spellId, n))
    end
    return false
end

function E._tradeClose()
    local C, U = Host.C_TradeSkillUI, Host.Unlock
    if type(C) ~= "table" or type(C.CloseTradeSkill) ~= "function" then return end
    pcall(function()
        if type(U) == "function" then U(C.CloseTradeSkill) end
    end)
end

-- === NODES ================================================================
--
-- What is a herb or an ore node is AA.GatherNodes' answer (the helper shared
-- with the Gatherer script): entry id first, name second, and -- on
-- classic_beta, where it was measured -- a GameObjectType that was READ and is
-- not 3 vetoes the match. Returns kind ("herb" / "ore"), species name, skill
-- requirement (nil = unknown); or nil; or nil, "nolists" when there are no
-- node lists to ask.
function E._identify(row)
    local GN = AA.GatherNodes
    if not (GN and GN.Identify) then return nil, "nolists" end
    local ok, kind, species, skill = pcall(GN.Identify, GN, row.id, row.name, function()
        return E._goType(row.obj)
    end)
    if not ok then return nil end
    return kind, species, skill
end

-- An object-manager entry's POINTER, or nil. Never the table and never a
-- boolean: handing either to a native is a memory access violation no pcall
-- catches (it killed the client on 2026-09-24 -- see quest_engine.lua's
-- ptrOf, which this mirrors). Traits arrive through __index, so the read is
-- pcall'd.
local function ptrOf(ob)
    if type(ob) ~= "table" then return nil end
    local p
    pcall(function() p = ob.truePointer or ob.pointer end)
    if p == nil or type(p) == "table" or type(p) == "boolean" then return nil end
    return p
end

-- A game object's GameObjectType, or nil. Only called for an object that
-- already matched as a node.
function E._goType(ob)
    local fn = GameObjectType
    local p = ptrOf(ob)
    if type(fn) ~= "function" or p == nil then return nil end
    local ok, sub = pcall(fn, p)
    if ok and type(sub) == "number" then return sub end
    return nil
end

-- A node's bounding radius when the native answers with a believable number
-- (more than 0, under 3 yd), else nil. Compared inside the pcall: a value that
-- cannot be compared is no answer, not an error.
function E._nodeRadius(ob)
    local fn = (AA.Native and AA.Native.ObjectBoundingRadius) or Host.ObjectBoundingRadius
    local p = ptrOf(ob)
    if type(fn) ~= "function" or p == nil then return nil end
    local r
    pcall(function()
        local v = fn(p)
        if type(v) == "number" and v > 0 and v < 3 then r = v end
    end)
    return r
end

-- === STAND BESIDE THE NODE, NOT ON IT (owner, 2026-11-20, issue #81) =======
--
-- "bot tries to stand ON TOP of the node, it should stand like 1.5yd away".
-- A vein is solid, so its centre is inside the rock: off the mesh, or reached
-- only by the far side or the top. The walk aims at a point STAND_OFF_YD out
-- from the node's edge (its bounding radius when believable) on the side we
-- are walking from, capped at STAND_OFF_MAX_YD so the stand point is always
-- inside NODE.reachYd. The same rules as the Gatherer's Gather.standOffPoint
-- (aa/scripts/gatherer/script.lua); kept as a pure function here so the
-- module stays loadable on its own and the rule is testable without a client.
-- Returns sx, sy, sz, and the stand distance used. Already that close (or no
-- usable player position): the player's own spot / the node's, unchanged.
E.STAND_OFF_YD = 1.5
E.STAND_OFF_MAX_YD = 3.5
function E.StandOffPoint(px, py, pz, x, y, z, radius)
    if type(x) ~= "number" or type(y) ~= "number" then return x, y, z, 0 end
    if type(px) ~= "number" or type(py) ~= "number" then return x, y, z, 0 end
    local r = tonumber(radius)
    if not (r and r > 0 and r < 3) then r = 0 end
    local want = math.min(E.STAND_OFF_MAX_YD, r + E.STAND_OFF_YD)
    local dx, dy = px - x, py - y
    local d = (dx * dx + dy * dy) ^ 0.5
    if d <= want then return px, py, (type(pz) == "number" and pz) or z, want end
    return x + dx / d * want, y + dy / d * want, z, want
end

-- The OTHER players the object manager holds, as { { x, y }, ... }; nil when
-- the list cannot be had. The player's own entry (if the bucket carries one)
-- is left out by position.
function E._players()
    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil end
    local host = AA.EngineHost
    if host and host.IsLoaded then
        local okL, loaded = pcall(host.IsLoaded, host)
        if not (okL and loaded) then return nil end
    end
    local ok, list = pcall(OM.List, OM, "players")
    if not ok or type(list) ~= "table" then return nil end
    local px, py = E._playerPos()
    local out = {}
    for i = 1, #list do
        local u = list[i]
        if type(u) == "table" then
            pcall(function()
                local x, y = u.position()
                if type(x) == "number" and type(y) == "number" then
                    local self_ = px and ((x - px) ^ 2 + (y - py) ^ 2) < 0.25
                    if not self_ then out[#out + 1] = { x = x, y = y } end
                end
            end)
        end
    end
    return out
end

-- The hostile mobs not in a fight, with their aggro rings, as AA.PullControl
-- gives them ({ guid, x, y, r, elite, grey }); nil when they cannot be had.
function E._mobs(range)
    local PC = AA.PullControl
    if not (PC and PC.Mobs) then return nil end
    local ok, mobs = pcall(PC.Mobs, PC, range)
    if not ok or type(mobs) ~= "table" then return nil end
    return mobs
end

-- Max Pull, the operator's own slider (combat.max_pull).
function E._maxPull()
    local PC = AA.PullControl
    if not (PC and PC.MaxPull) then return 2 end
    local ok, v = pcall(PC.MaxPull, PC)
    if ok and type(v) == "number" then return v end
    return 2
end

-- Item ids in the two hand slots, as a set (empty when unreadable).
function E._equipped()
    local out = {}
    local fn = GetInventoryItemID
    if type(fn) ~= "function" then return out end
    for slot = 16, 17 do
        pcall(function()
            local id = unwrapNum(fn("player", slot))
            if type(id) == "number" then out[id] = true end
        end)
    end
    return out
end

-- Click a node: ObjectInteract on the object's own pointer -- the call the
-- engine's click objectives (_doClickObject, _questObject) and the Gatherer
-- both make. NOT QuestInteraction:SoftInteract: that targets first, and a
-- gameobject is not a thing to target.
--
-- RANGE IS CHECKED HERE, IN 3D: a call fired past the client's interact
-- window is silently dropped and still answers true (quest_engine.lua's
-- interactRange note), so a node 2 yd away on the flat and 5 yd up would be
-- "clicked" for ever. Returns fired, why -- why is "toofar" for that case,
-- "noptr" when no usable pointer could be resolved.
local INTERACT_3D_YD = 4.5
function E._interact(row)
    local fn = Host.ObjectInteract
    if type(row) ~= "table" or type(fn) ~= "function" or type(Host.Unlock) ~= "function" then return false, "nointeract" end
    local px, py, pz = E._playerPos()
    if px and type(pz) == "number" and type(row.z) == "number" and type(row.x) == "number" then
        local dx, dy, dz = px - row.x, py - row.y, pz - row.z
        if (dx * dx + dy * dy + dz * dz) ^ 0.5 > INTERACT_3D_YD then return false, "toofar" end
    end
    local p = ptrOf(row.obj)
    if p == nil then return false, "noptr" end
    local S = AA.Steering
    if S then
        pcall(function() if S.FacePoint then S:FacePoint(row.x, row.y) end end)
        pcall(function() if S.ReleaseAll then S:ReleaseAll() end end)
    end
    return (pcall(Host.Unlock, fn, p))
end

-- ================================================================== common
--
-- The spec's common rules, as one pure answer: the reason no errand may start
-- or carry on this tick, or nil. `ctx` is what the engine's gate hands over.
-- Dead/recovering, a retreat, defending and the dialog driver never reach the
-- gate at all -- they return above it.
--
-- Resurrection Sickness (ctx.sick) is NOT here: crafting, cooking and a
-- campfire are chores and are fine under it; only the herb/ore detour refuses.
function E.Blocked(ctx, inCombat, classic)
    ctx = ctx or {}
    if classic ~= true then return "not a classic flavour" end
    if inCombat == nil then return "combat state unreadable" end
    if inCombat then return "in combat" end
    if ctx.deathSkip then return "a death skip is in progress" end
    if ctx.taxi then return "on a flight" end
    if ctx.dialog then return "a dialog is open" end
    if ctx.resting then return "a rest is needed" end
    return nil
end

-- Said ONCE per key at Debug: an unreadable skill, bag, aura or object name.
function E:_once(key, fmt, ...)
    self._said = self._said or {}
    if self._said[key] then return end
    self._said[key] = true
    AA.Log:Debug(LOG, fmt, ...)
end

-- ================================================================== errands

-- Flat distance. Every range in the spec is 2D.
local function d2(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return (dx * dx + dy * dy) ^ 0.5
end

-- One object, as a key that survives an unreadable guid: the guid when there
-- is one, where it stands (to the yard) when there is not.
function E.Key(row)
    if type(row) ~= "table" then return nil end
    if type(row.guid) == "string" and row.guid ~= "" then return row.guid end
    if type(row.x) == "number" and type(row.y) == "number" then
        return ("%d:%d"):format(math.floor(row.x), math.floor(row.y))
    end
    return nil
end

-- Is an errand in hand?
function E:Busy() return self._job ~= nil end

-- "Leave this alone until": per node, per fire, per craft kind.
function E:_skip(key, untilAt)
    if key == nil then return end
    self._skipUntil = self._skipUntil or {}
    self._skipUntil[key] = untilAt
end
function E:_skipped(key, t)
    local s = self._skipUntil
    local u = s and key ~= nil and s[key] or nil
    if not u then return false end
    if t >= u then s[key] = nil; return false end
    return true
end

-- === A SPECIES TOO HARD FOR THE SKILL WE HAVE (issue #75) ==================
--
-- Tester, Stonetalon at 30: "Bot attempted to farm an herb node that was out of
-- my level range ... expected: ignore the node completely". The lists carry no
-- requirement for 43 of 54 classic rows (Kingsblood reads skillLevel = 1, "not
-- recorded"), so such a node is only ruled out by trying it: three clicks that
-- start no cast, then 120 s off -- and then the next Kingsblood, and the next.
--
-- So the trying is remembered. When every failed attempt at a node was a click
-- that started no cast at all (the shape of "requires Herbalism N"), that is a
-- strike against the SPECIES at the current skill rank. HARD_STRIKES strikes on
-- different nodes and the species is left alone until the skill rank rises
-- (a skill-up is the only thing that can change the answer). Two nodes, not
-- one, because one no-cast node can also be a node someone else is on, out of
-- sight, or despawning. Session memory only: nothing is saved.
E.HARD_STRIKES = 2
function E:_hardKey(kind, species)
    if kind == nil or species == nil then return nil end
    return tostring(kind) .. "|" .. tostring(species):lower()
end
-- -> true when `species` of `kind` is held too hard at skill `rank`.
function E:_tooHard(kind, species, rank)
    local k = self:_hardKey(kind, species)
    local h = k and self._hard and self._hard[k] or nil
    if not (h and h.held) then return false end
    rank = tonumber(rank)
    if rank == nil then return false end      -- an unread rank is a question, not a no
    if rank > h.rank then self._hard[k] = nil; return false end  -- skilled up: try again
    return true
end
-- One no-cast node of `species` at `rank`. Returns true when it is now held.
function E:_strikeHard(kind, species, rank, nodeKey)
    local k = self:_hardKey(kind, species)
    rank = tonumber(rank)
    if not (k and rank) then return false end
    self._hard = self._hard or {}
    local h = self._hard[k]
    if not h or h.rank ~= rank then
        h = { rank = rank, nodes = {}, n = 0 }
        self._hard[k] = h
    end
    if nodeKey ~= nil and not h.nodes[nodeKey] then
        h.nodes[nodeKey] = true
        h.n = h.n + 1
    end
    if h.n >= E.HARD_STRIKES then h.held = true end
    return h.held == true
end

-- The ONE Info line an errand ends on.
function E:_finish(sentence)
    local job = self._job
    if not job then return end
    self._job = nil
    -- A WALK OF OURS STILL ON THE BOOKS GOES NOWHERE NOW. Left running it
    -- would carry the character on to the fire it gave up on -- or into the
    -- pack it turned back from -- until something else asked for a route.
    -- (Not when the common rules ended it: in a fight the route on the books
    -- is the engine's chase, not ours -- see Tick.)
    local ctx = self._ctx
    if job.phase == "walk" and not job.blocked and ctx and ctx.stop then pcall(ctx.stop) end
    AA.Log:Info(LOG, "%s: %s", job.tag or job.kind, sentence)
end

-- ================================================================ campfire
--
-- Spec section 4. Owner: "if we see one anywhere.. with players sat there...
-- can we go to it as a priority, and use /sit to sit down and wait to get the
-- buff, then carry on?" / "100yd is fine, but the campfire... can we only go
-- to campfires that have those items next to it? not all? but at least one".
--
-- === THE NAMES ARE A FIRST GUESS =========================================
--
-- THIS TABLE IS THE ONE PLACE THEY LIVE. `fires` and `items` are the names
-- of the ITEMS and blueprints in the game data (aa/data/classic_beta/
-- item_names.lua: Camp Tent 279978, Cozy Sleeping Bag 211527, the
-- "Blueprint: ..." placeables 273085-273141; spell_data.lua: Basic Campfire
-- 1229737 / 1307227, Camp Tent 1229432). The PLACED OBJECT'S name -- what the
-- object manager reports -- may differ from the item's, and gameobject names
-- are server-side on this client, so they cannot be read from the game files.
-- Only "Basic Campfire" has been seen as an object ([CBAPI-30.8], Goldshire).
-- Correct this table from a live reading at a real camp; nothing else needs
-- to change. Matching is on the whole name, case-insensitive: several of the
-- placeables share a name with ordinary town furniture (Anvil, Loom), and a
-- substring match would make every smithy a camp.
--
-- `boostedIds` are the "Boosted ..." auras in spell_data.lua; a buff whose
-- NAME starts with `boostedPrefix` counts as well, so a new one needs no edit.
E.CAMP = {
    rangeYd = 100,          -- a campfire this near is gone to
    itemYd = 15,            -- ...when a camp item stands this near to it
    -- WHERE WE SIT. Tester, 2026-10-09: "it goes top of the fire, sends /sit
    -- and takes dmg from fire and stands up and idles ... lets say 5yds from
    -- centre of campfire". The walk is to a point standYd from the fire's
    -- CENTRE (on the side we arrive from), never to the fire itself; sitting is
    -- allowed anywhere between nearYd and farYd of the centre and NEVER nearer.
    standYd = 7,            -- how far from the fire's centre we sit (owner, 2026-10-09: "not 5, lets do 7")
    nearYd = 5,             -- never sit nearer than this: the fire burns
    farYd = 9,              -- ...nor further: the buff has a reach
    waitSecs = 75,          -- how long we sit for the buff: quest 95998 notes "a minute seated"
    walkSecs = 60,          -- how long the walk may take
    nothingSecs = 600,      -- a fire that gave nothing is left this long
    fires = { "Basic Campfire", "Journeyman Campfire", "Expert Campfire", "Campfire" },
    items = { "Camp Tent", "Cozy Sleeping Bag", "Fur Rug", "Meat Rack",
              -- the blueprint placeables
              "Cookie's Feast", "Baker's Oven", "Fermenter", "Repair Bot", "Field Guide",
              "Anvil", "Arcane Forge", "Master Forge", "Molten Foundry", "Loom",
              "Sewing Machine", "Spinning Wheel", "Tanning Rack", "Trapper's Workbench",
              "Anarchist's Workbench", "Arcane Salvager", "Alchemy Laboratory",
              "Plague Doctor's Laboratory", "Toxin Study", "Greenhouse", "Seed Hybridizer",
              "Rock Garden", "Fishing Hut", "Fishing Rack" },
    boostedPrefix = "Boosted ",
    boostedIds = { 1229451, 1229513, 1229519, 1229718, 1230098, 1230124, 1230164,
                   1230552, 1230587, 1230653, 1283701,
                   -- "Camp Benefits" (3600 s): what sitting at a player's camp
                   -- ACTUALLY gave, measured live 2026-10-10. Its name does not
                   -- start "Boosted", so it is named here and below.
                   1229741 },
    boostedNames = { "Camp Benefits" },
}
local CAMP = E.CAMP

-- name (lower case) -> true, built once from a list in the table above.
local function nameSet(list)
    local set = {}
    for i = 1, #list do set[list[i]:lower()] = true end
    return set
end
local function idSet(list)
    local set = {}
    for i = 1, #list do set[list[i]] = true end
    return set
end
local function inSet(set, name)
    if type(name) ~= "string" then return false end
    return set[name:lower()] == true
end

-- Has the player a "Boosted ..." buff? `auras` is E._auras()'s list.
-- true / false, or nil when it cannot be told: no list, or an aura on it with
-- neither a readable name nor a readable id (it might be the one).
function E.Boosted(auras)
    if type(auras) ~= "table" then return nil end
    local ids = E._boostedIds
    if not ids then ids = idSet(CAMP.boostedIds); E._boostedIds = ids end
    local prefix = CAMP.boostedPrefix
    local unread = false
    for i = 1, #auras do
        local a = auras[i]
        if type(a) == "table" then
            if type(a.id) == "number" and ids[a.id] then return true end
            if type(a.name) == "string" then
                if a.name:sub(1, #prefix) == prefix then return true end
                for n = 1, #(CAMP.boostedNames or {}) do
                    if a.name == CAMP.boostedNames[n] then return true end
                end
            elseif type(a.id) ~= "number" then
                unread = true
            end
        end
    end
    if unread then return nil end
    return false
end

-- The nearest campfire within CAMP.rangeYd of (px, py) that SOMEONE PLACED
-- (row.made == true -- a world campfire gives no buff and is ignored, and so is
-- one whose maker cannot be read: a nil is a question) and that has at least
-- one camp item within CAMP.itemYd of IT. A bare campfire is ignored; players
-- standing at it are not required. `skip(key)` is true for a fire being left alone.
-- Returns the fire's row, its distance, and the name of the item beside it.
function E.PickCamp(objects, px, py, skip)
    if type(objects) ~= "table" or type(px) ~= "number" or type(py) ~= "number" then return nil end
    local fires, items = E._campFires, E._campItems
    if not fires then
        fires, items = nameSet(CAMP.fires), nameSet(CAMP.items)
        E._campFires, E._campItems = fires, items
    end
    local best, bestD, bestItem
    for i = 1, #objects do
        local f = objects[i]
        if type(f) == "table" and inSet(fires, f.name) and type(f.x) == "number"
            and f.made == true then
            local d = d2(px, py, f.x, f.y)
            if d <= CAMP.rangeYd and (not best or d < bestD)
                and not (skip and skip(E.Key(f))) then
                local beside
                for k = 1, #objects do
                    local it = objects[k]
                    if type(it) == "table" and inSet(items, it.name) and type(it.x) == "number"
                        and d2(f.x, f.y, it.x, it.y) <= CAMP.itemYd then
                        beside = it.name
                        break
                    end
                end
                if beside then best, bestD, bestItem = f, d, beside end
            end
        end
    end
    return best, bestD, bestItem
end

local SCAN_EVERY = 1.0        -- s between object scans while looking for an errand
local BOOSTED_RECHECK = 30    -- s before looking again once a Boosted buff is up
local MOVED_YD = 1.5          -- further than this from where we sat = moved
local WALK_BACK_SECS = 20     -- a walk back to the fire after being pushed off it

-- Look for a camp worth going to. Starts the errand and runs its first tick,
-- or answers nil. THE CHEAP READ FIRST: the object list (once a second); the
-- auras only when a camp is actually in sight.
function E:_campStart(ctx, t)
    if t < (self._campNext or 0) then return nil end
    self._campNext = t + SCAN_EVERY
    local px, py = E._playerPos()
    if not px then
        self:_once("camp.pos", "campfire: the player's position could not be read, not looking")
        return nil
    end
    local objects = E._objects()
    if not objects then
        self:_once("camp.objects", "campfire: the object list could not be read, not looking")
        return nil
    end
    local fire, dist, item = E.PickCamp(objects, px, py, function(key)
        return self:_skipped("fire:" .. tostring(key), t)
    end)
    if not fire then return nil end
    local boosted = E.Boosted(E._auras())
    if boosted == nil then
        self:_once("camp.auras", "campfire: the player's auras could not be read, not going to %s",
            tostring(fire.name))
        return nil
    end
    if boosted then
        self._campNext = t + BOOSTED_RECHECK
        return nil
    end
    self._job = {
        kind = "campfire", setting = "explore_campfire", label = "CAMP",
        key = "fire:" .. tostring(E.Key(fire)), name = fire.name,
        x = fire.x, y = fire.y, z = fire.z,
        phase = "walk", startAt = t,
        walkUntil = t + CAMP.walkSecs,
    }
    AA.Log:Info(LOG, "campfire: %s %.0f yd away with a %s beside it, going to sit at it for a buff",
        tostring(fire.name), dist, tostring(item))
    return self:_campRun(self._job, ctx, t)
end

-- Give the fire up for `secs` and say why.
function E:_campFail(job, t, why, secs)
    self:_skip(job.key, t + secs)
    self:_finish(("gave up on %s (%s), not trying it again for %d s"):format(
        tostring(job.name), why, secs))
end

-- The spot to sit at: CAMP.standYd from the fire's centre, on the bearing we
-- arrived from. Chosen once per job, so the walk has ONE destination.
local function campSpot(job, px, py)
    if job.sx then return job.sx, job.sy end
    local dx, dy = px - job.x, py - job.y
    local d = (dx * dx + dy * dy) ^ 0.5
    if d < 0.5 then dx, dy, d = 1, 0, 1 end      -- standing on it: any way out
    local stand = job.standYd or CAMP.standYd
    job.sx, job.sy = job.x + dx / d * stand, job.y + dy / d * stand
    return job.sx, job.sy
end

-- A quest-driven job (E:RunQuestCamp) carries its own band: the quest says "near
-- the campfire", and the buff's reach is not the question.
local function campInZone(d, job)
    return d >= ((job and job.nearYd) or CAMP.nearYd) and d <= ((job and job.farYd) or CAMP.farYd)
end

function E:_campRun(job, ctx, t)
    local px, py = E._playerPos()
    if not px then
        if job.phase == "sit" then E._emote("STAND") end
        self:_campFail(job, t, "the player's position could not be read", E.RETRY_SECS)
        return nil
    end
    local d = d2(px, py, job.x, job.y)

    if job.phase == "walk" then
        if campInZone(d, job) then
            -- Stand still FIRST: a route still running walks straight out of it.
            -- AND WAIT FOR IT (owner, 2026-11-10: "we are still moving when it
            -- tries to sit so it never works"): /sit sent while the character is
            -- still running is dropped. Stop, and sit only once the speed reads 0,
            -- for at most SIT_STOP_SECS (a stuck read must not hold the errand).
            ctx.stop()
            if E._moving() and (t - (job.stopAt or t)) < E.SIT_STOP_SECS then
                job.stopAt = job.stopAt or t
                return job.label, ("stopping to sit at %s"):format(tostring(job.name)), job.kind
            end
            E._emote("SIT")
            job.phase = "sit"
            job.sitX, job.sitY = px, py
            if not job.sitAt then
                job.sitAt = t
                job.waitUntil = t + (job.waitSecs or CAMP.waitSecs)
            end
        elseif t >= job.walkUntil then
            self:_campFail(job, t, ("could not reach it in %d s"):format(CAMP.walkSecs), E.RETRY_SECS)
            return nil
        else
            local sx, sy = campSpot(job, px, py)
            ctx.nav(sx, sy, job.z or 0, 1, nil, job.name)
            return job.label, ("walking to %s for a buff (%.0f yd)"):format(tostring(job.name), d), job.kind
        end
    end

    -- A QUEST'S SIT ends the moment the quest stops wanting it (the objective
    -- done, the quest handed in or abandoned), whatever the aura list says.
    if job.quest and job.wanted and job.wanted() == false then
        E._emote("STAND")
        self:_finish(("the quest no longer wants the sit at %s, carrying on"):format(tostring(job.name)))
        return nil
    end
    -- Seated. Read the buff once a second.
    if t >= (job.auraNext or 0) then
        job.auraNext = t + 1
        job.boosted = E.Boosted(E._auras())
    end
    if job.boosted == true then
        E._emote("STAND")
        self._campNext = t + BOOSTED_RECHECK
        self:_finish(("got a Boosted buff at %s after %d s seated, carrying on"):format(
            tostring(job.name), math.floor(t - job.sitAt + 0.5)))
        return nil
    end
    if t >= job.waitUntil then
        E._emote("STAND")
        local again = job.retrySecs or CAMP.nothingSecs
        self:_skip(job.key, t + again)
        if job.quest then
            self:_finish(("%s gave no buff in %d s seated, not trying it again for %d s"):format(
                tostring(job.name), math.floor(job.waitUntil - job.sitAt + 0.5), again))
        else
            self:_finish(("%s gave no buff in %d s seated, not trying it again for %d minutes"):format(
                tostring(job.name), CAMP.waitSecs, math.floor(CAMP.nothingSecs / 60)))
        end
        return nil
    end
    -- Moved off the spot (a push, a knock-back)? Sit again where we are, or
    -- walk back if that is no longer at the fire. BOUNDED: the seated clock
    -- (job.waitUntil) never restarts, and a walk back has WALK_BACK_SECS.
    if d2(px, py, job.sitX, job.sitY) > MOVED_YD then
        if campInZone(d, job) then
            E._emote("SIT")
            job.sitX, job.sitY = px, py
        else
            job.phase = "walk"
            job.walkUntil = t + WALK_BACK_SECS
            local sx, sy = campSpot(job, px, py)
            ctx.nav(sx, sy, job.z or 0, 1, nil, job.name)
            return job.label, ("walking back to %s"):format(tostring(job.name)), job.kind
        end
    end
    return job.label, ("sitting at %s for a buff (%d s left)"):format(tostring(job.name),
        math.max(0, math.floor(job.waitUntil - t + 0.5))), job.kind
end

-- === A QUEST THAT ASKS FOR THE CAMPFIRE (2026-11-10) =======================
--
-- Dun Morogh, "The Great Outdoors" (96608): "Sit near the campfire (Optional)"
-- and "Gain the Boosted Rest buff". The bot "searched" for the objects for ever.
-- Owner: all you do is /sit near the campfire (do not get burned) and wait for
-- the buff. The campfire errand above does exactly that, but it is opt-in and
-- only goes to a camp somebody placed, with a camp item beside it. This is the
-- SAME errand (the same walk, the same seat, the same bounds) started by a
-- quest instead of by the switch: any fire by name, no maker and no item rule.
-- It sits further out than the fire's edge (QUEST_STAND_YD) and never nearer
-- than CAMP.nearYd.
--
--   wanted()  true while the quest still wants it, false when it does not,
--             nil when it cannot be told (a nil keeps an errand already begun).
--
-- -> label, sentence, kind while it owns the tick, nil otherwise.
E.SIT_STOP_SECS = 3
E.QUEST_STAND_YD = 5.5
E.QUEST_FAR_YD = 8
E.QUEST_WAIT_SECS = 150
E.QUEST_RANGE_YD = 120
function E:RunQuestCamp(ctx, wanted)
    if type(ctx) ~= "table" or type(ctx.stop) ~= "function" or type(wanted) ~= "function" then return nil end
    if E._classic() ~= true then return nil end
    local t = E._now()
    local job = self._job
    if job and not job.quest then return nil end          -- another errand is in hand
    local w = wanted()
    if job and w == false then
        if job.phase == "sit" then E._emote("STAND") end
        self:_finish("the quest no longer wants the campfire, carrying on")
        return nil
    end
    if w ~= true and not job then return nil end
    local block = E.Blocked(ctx, E._inCombat(), true)
    if job then
        if block then
            job.blocked = true
            self:_campAbort(job, t, block, false)
            job.blocked = nil
            return nil
        end
        return self:_campRun(job, ctx, t)
    end
    if block or ctx.busy or E._casting() then return nil end
    if t < (self._campNext or 0) then return nil end
    self._campNext = t + SCAN_EVERY
    local px, py = E._playerPos()
    if not px then return nil end
    local objects = E._objects()
    if not objects then return nil end
    local fires = E._campFires
    if not fires then
        fires = nameSet(CAMP.fires)
        E._campFires = fires
    end
    local best, bestD
    for i = 1, #objects do
        local f = objects[i]
        if type(f) == "table" and inSet(fires, f.name) and type(f.x) == "number" then
            local d = d2(px, py, f.x, f.y)
            if d <= E.QUEST_RANGE_YD and (not best or d < bestD) and not self:_skipped("fire:" .. tostring(E.Key(f)), t) then
                best, bestD = f, d
            end
        end
    end
    if not best then
        self:_once("camp.quest.none", "campfire: a quest asks for one and none is in sight (%d yd), not looking further", E.QUEST_RANGE_YD)
        return nil
    end
    self._job = {
        kind = "campfire", setting = nil, label = "CAMP", quest = true, wanted = wanted,
        key = "fire:" .. tostring(E.Key(best)), name = best.name,
        x = best.x, y = best.y, z = best.z, phase = "walk", startAt = t,
        walkUntil = t + CAMP.walkSecs,
        standYd = E.QUEST_STAND_YD, nearYd = CAMP.nearYd, farYd = E.QUEST_FAR_YD,
        waitSecs = E.QUEST_WAIT_SECS, retrySecs = E.RETRY_SECS,
    }
    self._job.waitUntil = nil
    AA.Log:Info(LOG, "campfire: a quest asks for it -- %s %.0f yd away, going to sit near it", tostring(best.name), bestD)
    return self:_campRun(self._job, ctx, t)
end

-- An errand that may not carry on this tick (the common rules), or that is
-- being ended from outside (`off`: its switch went off, or questing was
-- stopped -- `why` says which). The campfire errand is dropped; a fight stands
-- the character up by itself, anything else is told to stand.
function E:_campAbort(job, t, why, off)
    if job.phase == "sit" and why ~= "in combat" then E._emote("STAND") end
    if off then
        self:_finish("stopped: " .. tostring(why))
    else
        self:_campFail(job, t, why, E.RETRY_SECS)
    end
end

-- ================================================================ crafting
--
-- One driver for both crafting errands (bandages now, cooking with it). A job
-- carries a QUEUE of { spell, name, item, n, reagents }; the driver issues
-- the head of it, watches the bags for what arrives, and moves on.
--
-- PROGRESS IS THE BAGS. An entry has made `have - base` of its item, where
-- `base` is what was there when it was first looked at. A cast on the bar is
-- waited out; an issue that produced neither a cast nor an item is a failed
-- try, and three of them in a row end that METHOD (see E._craft) -- or, once
-- a method is proven, that RECIPE.
--
-- BOUNDED: job.deadline (60 s for bandages, 90 s for cooking), and it stops
-- the moment the character is moved, the bags fill, or the common rules say
-- no (combat). Standing still is its own business: it never walks.
local ISSUE_TRIES = 3        -- issues with nothing to show before giving up on a method
local ISSUE_GAP = 1.5        -- s between two issues with nothing in between
local CAST_GRACE = 1.0       -- s after a cast was last seen before issuing again

-- Have the bags the reagents for one more of this entry?
function E.CanMake(entry, counts)
    if type(entry) ~= "table" or type(counts) ~= "table" then return false end
    local rs = entry.reagents
    if type(rs) ~= "table" or #rs == 0 then return false end
    for i = 1, #rs do
        local item, need = rs[i][1], tonumber(rs[i][2]) or 1
        if (counts[item] or 0) < need then return false end
    end
    return true
end

-- IS THIS RECIPE'S REAGENT SOMETHING A QUEST IS COLLECTING? Not in the spec,
-- and not optional: "Goretusk Liver Pie" is a Cooking recipe AND a quest that
-- collects the livers, and a bot that cooks its own quest items never hands
-- the quest in. `wants` is E._questWants(); `names` maps item id -> name.
-- true = leave it; false = free to use; nil = the quest log cannot be asked.
-- A reagent whose NAME is not known cannot be told from what a quest wants,
-- so with anything wanted at all it is treated as wanted.
function E.Reserved(entry, names, wants)
    if type(wants) ~= "table" then return nil end
    if #wants == 0 then return false end
    local rs = type(entry) == "table" and entry.reagents or nil
    if type(rs) ~= "table" then return false end
    for i = 1, #rs do
        local nm = type(names) == "table" and names[rs[i][1]] or nil
        if type(nm) ~= "string" or nm == "" then return true end
        local lower = nm:lower()
        for k = 1, #wants do
            if type(wants[k]) == "string" and wants[k]:find(lower, 1, true) then return true end
        end
    end
    return false
end

-- How many of this recipe the bags allow (0 when a reagent is missing).
local function craftable(recipe, counts)
    local rs = recipe.reagents
    if type(rs) ~= "table" or #rs == 0 then return 0 end
    local n
    for i = 1, #rs do
        local item, need = rs[i][1], tonumber(rs[i][2]) or 1
        if need < 1 then need = 1 end
        local can = math.floor((counts[item] or 0) / need)
        if not n or can < n then n = can end
    end
    return n or 0
end

-- "3 Wool Bandage", or "5 items (Roasted Boar Meat x3, Charred Wolf Meat x2)".
local function madeWords(job)
    local total, parts = 0, {}
    for i = 1, #job.queue do
        local e = job.queue[i]
        local m = e.made or 0
        if m > 0 then
            total = total + m
            parts[#parts + 1] = ("%s x%d"):format(tostring(e.name), m)
        end
    end
    if #job.queue == 1 then return ("%d %s"):format(total, tostring(job.queue[1].name)), total end
    if total == 0 then return "nothing", 0 end
    return ("%d (%s)"):format(total, table.concat(parts, ", ")), total
end

-- End a crafting errand. `why` nil = it finished its queue.
function E:_craftEnd(job, t, why, failed)
    if job.opened then E._tradeClose() end
    local words, total = madeWords(job)
    local secs = math.floor(t - job.startAt + 0.5)
    if failed then
        self:_skip(job.key, t + E.RETRY_SECS)
        self:_finish(("could not craft %s (neither casting the recipe nor the profession window "
            .. "made anything), not trying again for %d s"):format(
            tostring(job.queue[job.qi] and job.queue[job.qi].name or job.queue[1].name), E.RETRY_SECS))
    elseif why then
        self:_finish(("stopped after %s: %s"):format(words, why))
    elseif total == 0 then
        self:_finish("made nothing, carrying on")
    else
        self:_finish(("made %s in %d s, carrying on"):format(words, secs))
    end
    return nil
end

function E:_craftAbort(job, t, why)
    self:_craftEnd(job, t, why)
end

function E:_craftRun(job, ctx, t)
    local px, py = E._playerPos()
    if not px then return self:_craftEnd(job, t, "the player's position could not be read") end
    -- THE FEW YARDS TO THE FIRE (cooking only). Bounded by job.walkUntil; the
    -- place it then stands is where "moved" is measured from.
    if job.phase == "walk" then
        if d2(px, py, job.fx, job.fy) <= job.standYd then
            ctx.stop()
            job.phase = nil
            job.ax, job.ay = px, py
        elseif t >= job.walkUntil then
            self:_skip(job.key, t + E.RETRY_SECS)
            return self:_craftEnd(job, t, ("could not reach %s"):format(tostring(job.fname)))
        else
            ctx.nav(job.fx, job.fy, job.fz or 0, job.standYd - 0.5, nil, job.fname)
            return job.label, ("stepping over to %s to cook"):format(tostring(job.fname)), job.kind
        end
    end
    if d2(px, py, job.ax, job.ay) > job.moveYd then
        -- Somebody else moved the character. For cooking the fire is left
        -- alone as well, or the errand would walk straight back to it.
        if job.fname then self:_skip(job.key, t + E.RETRY_SECS) end
        return self:_craftEnd(job, t, "the character was moved")
    end
    if t >= job.deadline then return self:_craftEnd(job, t, ("%d s is up"):format(job.boundSecs)) end
    local counts = E._bagCounts()
    if not counts then return self:_craftEnd(job, t, "the bags could not be read") end
    if E._freeSlots() == 0 then return self:_craftEnd(job, t, "the bags are full") end

    -- What has arrived, and is the head of the queue finished?
    local entry = job.queue[job.qi]
    while entry do
        local have = counts[entry.item] or 0
        if entry.base == nil then entry.base = have end
        local made = have - entry.base
        if made > (entry.made or 0) then
            entry.made = made
            entry.tries = 0
            job.castAt, job.nextIssue = nil, t
            job.proven = true
            self._craftMethod = job.method
        end
        if (entry.made or 0) >= entry.n or not E.CanMake(entry, counts) then
            job.qi = job.qi + 1
            entry = job.queue[job.qi]
            job.nextIssue = t
        else
            break
        end
    end
    if not entry then return self:_craftEnd(job, t, nil) end

    local label = job.label
    local words = ("making %s (%d of %d)"):format(tostring(entry.name), entry.made or 0, entry.n)
    if E._casting() then
        job.castAt = t
        return label, words, job.kind
    end
    if job.castAt and (t - job.castAt) < CAST_GRACE then return label, words, job.kind end
    if t < (job.nextIssue or 0) then return label, words, job.kind end

    if (entry.tries or 0) >= ISSUE_TRIES then
        if job.proven then
            -- The method works; this recipe does not (a tool, a station it
            -- needs). Pass it over.
            job.qi = job.qi + 1
            job.nextIssue = t
            return label, words, job.kind
        end
        if job.method < #E.CRAFT_METHODS then
            job.method = job.method + 1
            entry.tries = 0
        else
            return self:_craftEnd(job, t, nil, true)
        end
    end
    local fired, how = E._craft(E.CRAFT_METHODS[job.method], entry.spell,
        entry.n - (entry.made or 0), job.skillLine)
    if how == "opened" then job.opened = true end
    -- A call that could not even be made spends the method at once.
    entry.tries = fired and ((entry.tries or 0) + 1) or ISSUE_TRIES
    job.nextIssue = t + ISSUE_GAP
    return label, words, job.kind
end

-- A crafting job, standing where the character is now.
local function craftJob(self, t, px, py, spec)
    local job = {
        kind = spec.kind, tag = spec.tag, setting = spec.setting, label = "CRAFT",
        key = spec.key, skillLine = spec.skillLine, queue = spec.queue, qi = 1,
        startAt = t, deadline = t + spec.boundSecs, boundSecs = spec.boundSecs,
        moveYd = spec.moveYd, ax = px, ay = py,
        method = self._craftMethod or 1,
    }
    self._job = job
    return job
end

-- ================================================================ bandages
--
-- Spec section 2. Owner: "bandages, craft best bandages we can, when 0
-- bandages in bag, make 20 at a time.... can craft at vendors, quest givers,
-- quest turn ins".
--
-- A STOPPING POINT IS A MOMENT. The engine says when one happens (NoteStop);
-- the first tick the gate is free after it, inside STOP_FRESH seconds and
-- within STOP_NEAR yards of where it was noted, is when the bags are looked
-- at -- ONCE. Nothing is read between stops.
local BANDAGE_MAX = 20
local BANDAGE_SECS = 60
local STOP_FRESH = 15
local STOP_NEAR = 5
local STOP_WORDS = { turnin = "a hand-in", accept = "a quest picked up",
                     vendor = "the vendor run", service = "an NPC visit" }

-- How many bandages of ANY kind are in the bags; nil when they are unreadable.
function E.BandageCount(counts, isBandage)
    if type(counts) ~= "table" then return nil end
    local n = 0
    for item, c in pairs(counts) do
        if isBandage(item) then n = n + (tonumber(c) or 0) end
    end
    return n
end

-- The BEST bandage the character knows that the cloth in the bags allows, and
-- how many (up to `max`). "Best" is what it heals for (amountOf, the
-- consumables catalogue). A recipe is only a candidate when known(spell) says
-- TRUE -- unreadable is not known -- and when its product IS a bandage, which
-- is what keeps Anti-Venom and the camp furniture out of it.
-- `reserved(recipe)` (optional) is true for a recipe whose reagents are not
-- ours to use -- see E.Reserved.
-- Returns { spell, name, item, n, reagents, amount } or nil.
function E.PickBandage(recipes, known, counts, amountOf, max, reserved)
    if type(recipes) ~= "table" or type(counts) ~= "table" then return nil end
    local best
    for spell, r in pairs(recipes) do
        if type(r) == "table" and type(r.creates) == "table" and type(r.reagents) == "table"
            and not (reserved and reserved(r)) then
            local item = r.creates[1]
            local amount = item and amountOf(item) or nil
            if amount and known(spell) == true then
                local n = craftable(r, counts)
                if n >= 1 and (not best or amount > best.amount
                               or (amount == best.amount and spell < best.spell)) then
                    best = { spell = spell, name = r.name, item = item, amount = amount,
                             n = math.min(n, max or BANDAGE_MAX), reagents = r.reagents }
                end
            end
        end
    end
    return best
end

-- A stopping point: a hand-in or an accept being pressed, a vendor run or a
-- guide's NPC visit finishing. Bandages are made at one. Nothing is read here
-- unless that errand is switched on.
function E:NoteStop(kind)
    if not on("explore_bandages") then
        self._stop = nil
        return
    end
    local px, py = E._playerPos()
    self._stop = { kind = kind, at = E._now(), x = px, y = py }
end

-- A profession rank, remembered for SKILL_TTL seconds (it changes by a point
-- at a time, and what matters here is having it at all).
local SKILL_TTL = 30
function E:_rank(lineId, t)
    self._ranks = self._ranks or {}
    local c = self._ranks[lineId]
    if c and (t - c.at) < SKILL_TTL then return c.rank end
    local rank = E._skill(lineId)
    if rank ~= nil then self._ranks[lineId] = { at = t, rank = rank } end
    return rank
end

function E:_bandStart(ctx, t)
    local stop = self._stop
    if not stop then return nil end
    self._stop = nil                                   -- judged once
    if (t - stop.at) > STOP_FRESH then return nil end
    if self:_skipped("craft:bandages", t) then return nil end
    local px, py = E._playerPos()
    if not px then return nil end
    if stop.x and d2(px, py, stop.x, stop.y) > STOP_NEAR then return nil end
    local rank = self:_rank(E.SKILL.firstAid, t)
    if rank == nil then
        self:_once("band.skill", "bandages: the First Aid skill could not be read, not crafting")
        return nil
    end
    if rank == false or rank < 1 then return nil end
    local counts = E._bagCounts()
    if not counts then
        self:_once("band.bags", "bandages: the bags could not be read, not crafting")
        return nil
    end
    if E.BandageCount(counts, E._isBandage) ~= 0 then return nil end
    local recipes = E._recipes("first_aid")
    if not recipes then
        self:_once("band.recipes", "bandages: no First Aid recipe data for this flavour, not crafting")
        return nil
    end
    local pick = E.PickBandage(recipes, E._known, counts, E._bandageAmount, BANDAGE_MAX)
    if not pick then return nil end
    -- Cloth a quest is collecting is left alone (the next best is made).
    local wants = E._questWants()
    if wants == nil then
        self:_once("band.quests", "bandages: the quest log could not be read (is this cloth for a quest?), not crafting")
        return nil
    end
    if #wants > 0 then
        local names = E._itemNames("first_aid")
        pick = E.PickBandage(recipes, E._known, counts, E._bandageAmount, BANDAGE_MAX, function(r)
            return E.Reserved(r, names, wants) ~= false
        end)
        if not pick then return nil end
    end
    if E._freeSlots() == 0 then return nil end
    ctx.stop()
    local job = craftJob(self, t, px, py, {
        kind = "bandages", setting = "explore_bandages", key = "craft:bandages",
        skillLine = E.SKILL.firstAid, queue = { pick }, boundSecs = BANDAGE_SECS, moveYd = MOVED_YD,
    })
    AA.Log:Info(LOG, "bandages: none in the bags, making %d %s at this stop (%s)",
        pick.n, tostring(pick.name), STOP_WORDS[stop.kind] or tostring(stop.kind))
    return self:_craftRun(job, ctx, t)
end

-- ================================================================== cooking
--
-- Spec section 3. Owner: "cooking, only if we pass a campfire".
--
-- === WHAT A COOKING FIRE IS, AND HOW MUCH OF THAT IS KNOWN ================
--
-- FROM THE GAME FILES (build 70124): every food recipe carries
-- RequiresSpellFocus = 4 in spellcastingrequirements.csv (2538 Charred Wolf
-- Meat, 2540 Roasted Boar Meat ...), and spellfocusobject.csv names focus 4
-- "Cooking Fire". So the CLIENT gates cooking on standing near one: away from
-- a fire a cast simply fails. This errand therefore never tries a cast
-- without a fire object in hand -- it gates on the object, as the spec asks.
--
-- WHICH OBJECTS CARRY FOCUS 4 IS SERVER-SIDE. Gameobject templates are not in
-- the client data on this lineage ([CBGATH-4.9]), so the list below is NAMES:
--   seen as objects   Basic Campfire, Cozy Fire        ([CBAPI-30.8], Goldshire)
--   the camp tiers    Campfire, Journeyman Campfire, Expert Campfire
--   the focus's own   Cooking Fire
--   stoves            Stove, Potbelly Stove            (the vanilla names)
-- Only the first row is measured, and none has been cooked at by this code.
-- Deliberately NOT here: Brazier, Bonfire, Cauldron -- mostly decoration, and
-- a wrong name costs a walk and a handful of failed casts every two minutes.
-- No GameObjectType test either: nobody has read a cooking fire's type on
-- this client (8, SPELL_FOCUS, is the vanilla value and the Anvil's here), and
-- a veto built on an unmeasured number would reject every real fire.
-- Correct the list from a live reading; nothing else needs to change.
E.COOK = {
    fireYd = 10,           -- it never detours further than this
    standYd = 4,           -- how close to the fire it stands to cook
    walkSecs = 15,         -- how long the step over may take
    boundSecs = 90,        -- the whole errand
    moveYd = 2,            -- further than this from where it cooked = moved
    fires = { "Basic Campfire", "Cozy Fire", "Campfire", "Journeyman Campfire",
              "Expert Campfire", "Cooking Fire", "Stove", "Potbelly Stove" },
    -- Cooking recipes that are NOT food: the camp kits (Basic Campfire Kit,
    -- Cookie's Feast, Iron Oven ...). It never lights a fire.
    notFood = { Camping = true },
}
local COOK = E.COOK

-- The nearest cooking fire within COOK.fireYd of (px, py), and its distance.
function E.PickFire(objects, px, py, skip)
    if type(objects) ~= "table" or type(px) ~= "number" or type(py) ~= "number" then return nil end
    local fires = E._cookFires
    if not fires then fires = nameSet(COOK.fires); E._cookFires = fires end
    local best, bestD
    for i = 1, #objects do
        local f = objects[i]
        if type(f) == "table" and inSet(fires, f.name) and type(f.x) == "number" then
            local d = d2(px, py, f.x, f.y)
            if d <= COOK.fireYd and (not best or d < bestD) and not (skip and skip(E.Key(f))) then
                best, bestD = f, d
            end
        end
    end
    return best, bestD
end

-- Everything the bags can be cooked into: one queue entry per KNOWN food
-- recipe whose reagents are all there, in spell-id order (so two recipes that
-- want the same meat are settled the same way every time; the driver's own
-- CanMake check passes over the second when the first has used it up).
-- Unreadable "known" is not known. Returns a list, possibly empty.
function E.PickCook(recipes, known, counts)
    local out = {}
    if type(recipes) ~= "table" or type(counts) ~= "table" then return out end
    for spell, r in pairs(recipes) do
        if type(r) == "table" and type(r.creates) == "table" and type(r.reagents) == "table"
            and not COOK.notFood[r.category or ""] then
            local n = craftable(r, counts)
            if n >= 1 and known(spell) == true then
                out[#out + 1] = { spell = spell, name = r.name, item = r.creates[1], n = n,
                                  reagents = r.reagents }
            end
        end
    end
    table.sort(out, function(a, b) return a.spell < b.spell end)
    return out
end

local COOK_IDLE = 5          -- s before looking again when there is nothing to cook

-- THE CHEAP READS FIRST: the skill (remembered), then the bags; the object
-- list is only read when there is something to cook.
function E:_cookStart(ctx, t)
    if t < (self._cookNext or 0) then return nil end
    self._cookNext = t + SCAN_EVERY
    local rank = self:_rank(E.SKILL.cooking, t)
    if rank == nil then
        self:_once("cook.skill", "cooking: the Cooking skill could not be read, not cooking")
        return nil
    end
    if rank == false or rank < 1 then return nil end      -- (remembered: see _rank)
    local counts = E._bagCounts()
    if not counts then
        self:_once("cook.bags", "cooking: the bags could not be read, not cooking")
        return nil
    end
    local recipes = E._recipes("cooking")
    if not recipes then
        self:_once("cook.recipes", "cooking: no Cooking recipe data for this flavour, not cooking")
        return nil
    end
    local queue = E.PickCook(recipes, E._known, counts)
    if #queue == 0 then
        self._cookNext = t + COOK_IDLE
        return nil
    end
    local px, py = E._playerPos()
    if not px then return nil end
    local objects = E._objects()
    if not objects then
        self:_once("cook.objects", "cooking: the object list could not be read, not cooking")
        return nil
    end
    local fire, dist = E.PickFire(objects, px, py, function(key)
        return self:_skipped("cook:" .. tostring(key), t)
    end)
    if not fire then return nil end
    -- Raw food a quest is collecting stays raw.
    local wants = E._questWants()
    if wants == nil then
        self:_once("cook.quests", "cooking: the quest log could not be read (is this food for a quest?), not cooking")
        return nil
    end
    if #wants > 0 then
        local names = E._itemNames("cooking")
        local kept = {}
        for i = 1, #queue do
            if E.Reserved(queue[i], names, wants) == false then kept[#kept + 1] = queue[i] end
        end
        queue = kept
        if #queue == 0 then
            self._cookNext = t + COOK_IDLE
            return nil
        end
    end
    if E._freeSlots() == 0 then return nil end
    local total = 0
    for i = 1, #queue do total = total + queue[i].n end
    local job = craftJob(self, t, px, py, {
        kind = "cook", tag = "cooking", setting = "explore_cook",
        key = "cook:" .. tostring(E.Key(fire)), skillLine = E.SKILL.cooking, queue = queue,
        boundSecs = COOK.boundSecs, moveYd = COOK.moveYd,
    })
    job.fname, job.fx, job.fy, job.fz = fire.name, fire.x, fire.y, fire.z
    job.standYd = COOK.standYd
    if dist > COOK.standYd then
        job.phase = "walk"
        job.walkUntil = t + COOK.walkSecs
    else
        ctx.stop()
    end
    AA.Log:Info(LOG, "cooking: %s %.0f yd away and raw food for %d recipe(s) in the bags (%d to cook), cooking it",
        tostring(fire.name), dist, #queue, total)
    return self:_craftRun(job, ctx, t)
end

-- ============================================================ herbs and ore
--
-- Spec section 1. Owner: "Pick herbs whilst questing, Mine nodes whilst
-- questing".
--
-- === WHAT IS REUSED, AND WHAT IS NOT ======================================
--
-- NOT a second gatherer. Which object is a node is AA.GatherNodes (shared with
-- the Gatherer script, which takes its rows from it). The click is
-- ObjectInteract on the node's pointer, as the Gatherer and the engine's click
-- objectives make it (E._interact). The loot window is the client's
-- auto-loot, the same path Looting relies on (it has no LootSlot of its own).
-- What is here is only the decision -- is THIS node worth a detour, now --
-- and a bounded walk / click / wait.
--
-- === WHAT IS KNOWN ABOUT THE NODES ========================================
--
-- * SKILL. A node needs the profession, and enough skill for THAT node when
--   the requirement is known. The node lists carry one for 11 of their 54
--   rows (Arthas' Tears 220, Mageroyal 50 ...); the other 43 read
--   skillLevel = 1, which is "not recorded", not "needs 1" ([CBGATH-4.11]),
--   and node templates are server-side on this lineage. So GatherNodes
--   answers a number for the 11 and "unknown" for the rest; an unknown node
--   only asks for the profession, and one that turns out too hard fails its
--   cast -- three failed attempts leave it alone for 120 s. The numbers are
--   the lists' own (an inherited vanilla harvest), not read from this client.
-- * A MINING PICK IS REQUIRED. From the game files (build 70124):
--   spelltotems.csv gives Mining (2575, the cast that harvests a vein)
--   RequiredTotemCategoryID 165 "Mining Pick", and itemsparse.csv puts three
--   items in that category -- Mining Pick 2901, Rock Chipper 6206, Vindael's
--   Spectral Pickaxe 259229.
-- * A HERB IS ONE USE; A VEIN IS 1-4 ([CBGATH-4.12]). The object exposes no
--   use count; a spent node simply leaves the object manager. So the errand
--   counts nothing: it clicks, waits out the cast, and clicks again while the
--   node is still there -- at most NODE.maxCasts times.
-- * SOMEONE STANDING ON IT. Mob and player targets are unreadable on this
--   client ([CBAPI-27]), so "already being gathered" is another player within
--   NODE.takenYd of the node.
E.NODE = {
    takenYd = 4,            -- another player this close to it is on it
    interactYd = 3,         -- how close we walk before clicking (no stand point: see reachYd)
    reachYd = 4,            -- on the flat, near enough to click: the walk ends here wherever it
                            -- has got to. Under _interact's 4.5 yd 3D gate, so a click from the
                            -- edge of it is not answered "toofar" on flat ground.
    walkSecs = 20,          -- the walk may take this ...
    walkPerYd = 0.5,        -- ... plus this per yard of the detour
    castStartSecs = 2.5,    -- a click that has started no cast by now did nothing
    castSecs = 10,          -- one attempt, click to cast end
    attempts = 3,           -- failed attempts before the node is left alone
    maxCasts = 4,           -- swings at one node (a vein is 1-4 uses)
    settleSecs = 1.5,       -- after a cast, before clicking again (the loot window)
    holdSecs = 45,          -- how long a detour waits for a fight before it is dropped
    ringPadYd = 40,         -- aggro rings are read this far past the detour distance
    climbYd = 10,           -- a node this much higher or lower than us is not a detour
    goneSecs = 600,         -- a node that vanished before we reached it: left alone this long
    goneNearYd = 30,        -- ...unless it vanished with us this close (then it was taken)
    picks = { 2901, 6206, 259229 },
}
local NODE = E.NODE

-- Is a mining pick to hand? true / false; nil when the bags cannot be read
-- and none is in the hands.
function E.HasPick(counts, equipped)
    for i = 1, #NODE.picks do
        if type(equipped) == "table" and equipped[NODE.picks[i]] then return true end
    end
    if type(counts) ~= "table" then return nil end
    for i = 1, #NODE.picks do
        if (counts[NODE.picks[i]] or 0) > 0 then return true end
    end
    return false
end

-- THE COMPANY A NODE KEEPS, sized exactly like a kill target's: every mob
-- whose aggro ring covers the node, each with its pack (AA.PullControl's own
-- PullSize, fought at the node). Returns size, elite -- 0 when nothing would
-- come -- or nil when it cannot be told (no rings, no pull control): never
-- "clear".
function E.NodePull(nx, ny, mobs, PC)
    if type(mobs) ~= "table" or type(PC) ~= "table" or not PC.PullSize then return nil end
    local spot = { x = nx, y = ny }
    local size, elite = 0, false
    for i = 1, #mobs do
        local m = mobs[i]
        if type(m) == "table" and type(m.x) == "number" and type(m.y) == "number"
            and type(m.r) == "number" and m.grey ~= true
            and d2(nx, ny, m.x, m.y) < m.r then
            local n, el = PC.PullSize(m, mobs, spot)
            if n == nil then return nil end
            if n > size then size = n end
            if el or m.elite == true then elite = true end
        end
    end
    return size, elite
end

-- A table, or a function that fetches one (so a read is only made when there
-- is a node to ask it about).
local function lazy(v)
    if type(v) == "function" then return v() end
    return v
end

-- Which node, if any, is worth the detour. `nodes` are object rows already
-- identified (kind, name, x, y, skill). opts:
--   radius   the detour distance, 2D, from (px, py)
--   kinds    { herb = true, ore = true } -- the kinds switched on
--   ranks    { herb = n, ore = n } -- only consulted for a node whose
--            requirement is KNOWN
--   skip     function(key) -> true for a node being left alone
--   held     function(node) -> true for a node the shared unreachable list
--            holds (E._unreachable): passed over for the next, never waited on
--   players  other players { { x, y } } (or a function returning them)
--   mobs     AA.PullControl:Mobs() (or a function returning it)
--   PC, maxPull
-- Returns node, distance, why, over:
--   why   "players" / "rings" when there WAS a candidate and that read could
--         not be had (so nothing was chosen -- a nil is a question)
--   over  { { key, name, size, elite }, ... } -- candidates with more company
--         than Max Pull allows (or an elite): to be left alone, not fought for
function E.PickNode(nodes, px, py, opts)
    if type(nodes) ~= "table" or type(px) ~= "number" or type(py) ~= "number" then return nil end
    opts = opts or {}
    local kinds, ranks = opts.kinds or {}, opts.ranks or {}
    local radius = tonumber(opts.radius) or DEF.explore_radius
    local cands = {}
    for i = 1, #nodes do
        local n = nodes[i]
        if type(n) == "table" and kinds[n.kind] and type(n.x) == "number" then
            local d = d2(px, py, n.x, n.y)
            local req, rank = tonumber(n.skill), tonumber(ranks[n.kind])
            -- UP OR DOWN A CLIFF IS NOT A DETOUR (owner, 2026-10-14, a valley
            -- in Durotar: a vein 50 yd off on the rim, every walk to it went
            -- the long way round and back -- "can we NOT do that lol"). Only
            -- when both heights read: a nil is a question, not a cliff.
            local climb = type(opts.pz) == "number" and type(n.z) == "number"
                and math.abs(n.z - opts.pz) > NODE.climbYd
            if d <= radius and not climb and not (opts.skip and opts.skip(E.Key(n)))
                and not (opts.held and opts.held(n))
                and not (req and rank and rank < req)
                and not (opts.hard and opts.hard(n, rank)) then
                cands[#cands + 1] = { node = n, d = d }
            end
        end
    end
    if #cands == 0 then return nil end
    local players = lazy(opts.players)
    if type(players) ~= "table" then return nil, nil, "players" end
    local mobs = lazy(opts.mobs)
    if type(mobs) ~= "table" then return nil, nil, "rings" end
    local maxPull = tonumber(opts.maxPull) or 2
    table.sort(cands, function(a, b) return a.d < b.d end)
    local over = {}
    for i = 1, #cands do
        local c = cands[i]
        local n = c.node
        local taken = false
        for k = 1, #players do
            local p = players[k]
            if type(p) == "table" and type(p.x) == "number"
                and d2(n.x, n.y, p.x, p.y) <= NODE.takenYd then
                taken = true
                break
            end
        end
        if not taken then
            local size, elite = E.NodePull(n.x, n.y, mobs, opts.PC)
            if size == nil then return nil, nil, "rings", over end
            if elite or size > maxPull then
                over[#over + 1] = { key = E.Key(n), name = n.name, size = size, elite = elite }
            else
                return n, c.d, nil, over
            end
        end
    end
    return nil, nil, nil, over
end

-- Does AA.Unreachable hold this node -- a walk to it, or to the spot it is on,
-- ended "stuck" / "blocked: ..." / "same route from the same spot" and has not
-- lapsed? The errand's own _skip is about what happened AT the node (a cast
-- that failed, company round it); this is about getting there, and it is
-- Steering's evidence, shared with every other picker. No list, or one that
-- cannot be read, is "not held": the node is picked as it always was.
function E._unreachable(node)
    local held = false
    pcall(function()
        local U = AA.Unreachable
        if not (U and U.Check) or type(node) ~= "table" then return end
        held = U:Check(nil, node.x, node.y, node.z, node.guid) ~= nil
    end)
    return held
end

local PICK_TTL = 30          -- s a "have we a pick" answer is remembered
local VERB = { herb = "pick", ore = "mine" }
local VERBED = { herb = "picked", ore = "mined" }
local VERBING = { herb = "picking", ore = "mining" }

function E:_hasPick(t)
    local c = self._pickC
    if c and (t - c.at) < PICK_TTL then return c.v end
    local v = E.HasPick(E._bagCounts(), E._equipped())
    if v ~= nil then self._pickC = { at = t, v = v } end
    return v
end

-- THE CHEAP READS FIRST: the two skills (remembered), the pick (remembered);
-- then the object list, once a second; and the players and the aggro rings
-- only when a node is actually in reach.
function E:_nodeStart(ctx, t)
    -- Resurrection Sickness holds fights; a detour is how one starts.
    if ctx.sick then return nil end
    if t < (self._nodeNext or 0) then return nil end
    self._nodeNext = t + SCAN_EVERY
    local kinds, ranks, any = {}, {}, false
    -- nodesOnly counts both switches as on; the skill and pick checks stay.
    local nodesOnly = ctx.nodesOnly == true
    if nodesOnly or on("explore_herbs") then
        local r = self:_rank(E.SKILL.herbalism, t)
        if r == nil then
            self:_once("node.herb.skill", "herb: the Herbalism skill could not be read, not picking herbs")
        elseif r ~= false and r >= 1 then
            kinds.herb, ranks.herb, any = true, r, true
        end
    end
    if nodesOnly or on("explore_mine") then
        local r = self:_rank(E.SKILL.mining, t)
        if r == nil then
            self:_once("node.ore.skill", "ore: the Mining skill could not be read, not mining")
        elseif r ~= false and r >= 1 then
            local pick = self:_hasPick(t)
            if pick == nil then
                self:_once("node.ore.bags", "ore: the bags could not be read (is a pick there?), not mining")
            elseif pick == false then
                self:_once("node.ore.pick", "ore: no Mining Pick to hand, not mining")
            else
                kinds.ore, ranks.ore, any = true, r, true
            end
        end
    end
    if not any then return nil end
    local px, py, pz = E._playerPos()
    if not px then return nil end
    local objects = E._objects()
    if not objects then
        self:_once("node.objects", "herb/ore: the object list could not be read, not looking for nodes")
        return nil
    end
    local radius = (type(ctx.radius) == "number" and ctx.radius > 0 and ctx.radius) or self:Radius()
    local nodes = {}
    for i = 1, #objects do
        local ob = objects[i]
        if d2(px, py, ob.x, ob.y) <= radius then
            local kind, species, skill = E._identify(ob)
            if kind == nil and species == "nolists" then
                self:_once("node.lists", "herb/ore: the node lists are not loaded, not looking for nodes")
                return nil
            end
            if kind then
                ob.kind, ob.skill = kind, skill
                if type(species) == "string" then ob.species = species end
                nodes[#nodes + 1] = ob
            end
        end
    end
    if #nodes == 0 then return nil end
    local maxPull = E._maxPull()
    local node, dist, why, over = E.PickNode(nodes, px, py, {
        radius = radius, kinds = kinds, ranks = ranks, pz = pz,
        skip = function(key) return self:_skipped("node:" .. tostring(key), t) end,
        held = function(n) return E._unreachable(n) end,
        hard = function(n, rank) return self:_tooHard(n.kind, n.species or n.name, rank) end,
        players = function() return E._players() end,
        mobs = function() return E._mobs(radius + NODE.ringPadYd) end,
        PC = AA.PullControl, maxPull = maxPull,
    })
    -- OVER THE LIMIT: left alone for RETRY_SECS, not fought for.
    for i = 1, #(over or {}) do
        local ov = over[i]
        self:_skip("node:" .. tostring(ov.key), t + E.RETRY_SECS)
        AA.Log:Debug(LOG, "node: %s has %d hostile mob(s) round it%s (max pull %d), leaving it for %d s",
            tostring(ov.name), ov.size, ov.elite and ", an elite among them" or "", maxPull, E.RETRY_SECS)
    end
    if not node then
        if why == "players" then
            self:_once("node.players", "herb/ore: the players nearby could not be read, not going to a node")
        elseif why == "rings" then
            self:_once("node.rings", "herb/ore: the aggro rings could not be read, not going to a node")
        end
        return nil
    end
    local kind = node.kind
    local name = node.species or node.name
    local job = {
        kind = kind, tag = kind, setting = (kind == "herb") and "explore_herbs" or "explore_mine",
        label = "GATHER", key = "node:" .. tostring(E.Key(node)), nkey = E.Key(node),
        name = name, obj = node, x = node.x, y = node.y, z = node.z,
        phase = "walk", startAt = t, lastAt = t, checkAt = t + 1,
        walkUntil = t + NODE.walkSecs + dist * NODE.walkPerYd,
        fails = 0, casts = 0, far = 0, maxPull = maxPull, radius = radius,
        nodesOnly = nodesOnly or nil,
        rank = ranks[kind], noCast = 0,   -- #75: see E:_strikeHard
    }
    self._job = job
    AA.Log:Info(LOG, "%s: %s %.0f yd away, going to %s it", kind, tostring(name), dist, VERB[kind])
    return self:_nodeRun(job, ctx, t)
end

-- What came of it, in one sentence.
local function nodeDone(job)
    if job.casts > 1 then
        return ("%s %s (%d swings), back to the quest"):format(VERBED[job.kind], tostring(job.name), job.casts)
    end
    return ("%s %s, back to the quest"):format(VERBED[job.kind], tostring(job.name))
end

function E:_nodeRun(job, ctx, t)
    -- TIME THAT WAS NOT OURS (a fight, a loot stand-down: the gate was not
    -- reached) does not count against the errand's clocks -- but a long
    -- enough absence means the character is somewhere else now.
    local gap = t - job.lastAt
    job.lastAt, job.heldAt = t, nil
    if gap > NODE.holdSecs then
        self:_finish(("left %s: the engine was busy elsewhere for %d s"):format(
            tostring(job.name), math.floor(gap)))
        return nil
    end
    if gap > 1.5 then
        job.walkUntil = job.walkUntil + gap
        if job.attemptAt then job.attemptAt = job.attemptAt + gap end
        if job.waitUntil then job.waitUntil = job.waitUntil + gap end
    end
    if ctx.sick then
        self:_finish(("left %s: Resurrection Sickness (no detours into mobs)"):format(tostring(job.name)))
        return nil
    end
    local px, py, pz = E._playerPos()
    if not px then
        self:_skip(job.key, t + E.RETRY_SECS)
        self:_finish(("left %s: the player's position could not be read"):format(tostring(job.name)))
        return nil
    end
    local d = d2(px, py, job.x, job.y)
    local label, kind = job.label, job.kind

    -- ONCE A SECOND: is it still there, and (on the walk) is it still ours
    -- and still quiet?
    if t >= job.checkAt then
        job.checkAt = t + 1
        local objects = E._objects()
        if objects then
            local found
            for i = 1, #objects do
                if E.Key(objects[i]) == job.nkey then found = objects[i]; break end
            end
            if not found then
                if job.casts > 0 then
                    self:_finish(nodeDone(job))
                elseif d > NODE.goneNearYd then
                    -- Vanished while we were still far off: the list showed it
                    -- from the valley floor and lost it on the long walk round
                    -- (2026-10-14: picked, "gone", picked again, seven times).
                    -- Not somebody else's -- simply not ours to reach.
                    self:_skip(job.key, t + NODE.goneSecs)
                    self:_finish(("%s dropped out of sight %.0f yd off, leaving it for %d minutes"):format(
                        tostring(job.name), d, NODE.goneSecs / 60))
                else
                    self:_skip(job.key, t + E.RETRY_SECS)
                    self:_finish(("%s is gone (somebody else had it), back to the quest"):format(
                        tostring(job.name)))
                end
                return nil
            end
            job.obj = found
        end
        if job.phase == "walk" then
            local players = E._players()
            for i = 1, #(type(players) == "table" and players or {}) do
                local p = players[i]
                if d2(job.x, job.y, p.x, p.y) <= NODE.takenYd then
                    -- (No "leave it alone" needed: PickNode passes it over
                    -- for as long as they stand there.)
                    self:_finish(("left %s: another player got to it first"):format(tostring(job.name)))
                    return nil
                end
            end
            local size, elite = E.NodePull(job.x, job.y, E._mobs(job.radius + NODE.ringPadYd), AA.PullControl)
            if size ~= nil and (elite or size > job.maxPull) then
                self:_skip(job.key, t + E.RETRY_SECS)
                self:_finish(("left %s: %d hostile mob(s) round it now (max pull %d), not fighting for it"):format(
                    tostring(job.name), size, job.maxPull))
                return nil
            end
        end
    end

    if job.phase == "walk" then
        if d <= (job.near or NODE.reachYd) then
            ctx.stop()
            job.phase = "cast"
            job.waitUntil = t
        elseif t >= job.walkUntil then
            self:_skip(job.key, t + E.RETRY_SECS)
            self:_finish(("could not reach %s, leaving it for %d s"):format(tostring(job.name), E.RETRY_SECS))
            return nil
        else
            -- The stand point is fixed once per walk, from where the walk
            -- starts: re-deriving it every tick would move the goal as we
            -- move and have nav replan a fresh route each time.
            if not job.stand then
                local sx, sy, sz = E.StandOffPoint(px, py, pz, job.x, job.y, job.z,
                    job.standR == nil and E._nodeRadius(job.obj) or job.standR)
                job.stand = { x = sx, y = sy, z = sz }
            end
            ctx.nav(job.stand.x, job.stand.y, job.stand.z or job.z or 0, 1, nil, job.name)
            return label, ("going to %s %s (%.0f yd)"):format(VERB[kind], tostring(job.name), d), kind
        end
    end

    -- AT THE NODE. One attempt is a click, a cast seen on the bar, and that
    -- cast ending -- inside NODE.castSecs.
    local words = ("%s %s"):format(VERBING[kind], tostring(job.name))
    local casting = E._casting()
    if job.attempting then
        if casting then job.castSeen = true end
        if (t - job.attemptAt) >= NODE.castSecs then
            -- Still going after ten seconds: not a gather. Click again over it.
            job.attempting, job.castSeen = false, false
            job.fails = job.fails + 1
            job.waitUntil, job.force = t, true
        elseif job.castSeen and not casting then
            job.attempting, job.castSeen = false, false
            job.casts = job.casts + 1
            job.waitUntil = t + NODE.settleSecs
        elseif not job.castSeen and (t - job.attemptAt) >= NODE.castStartSecs then
            job.attempting = false
            job.fails = job.fails + 1
            job.noCast = (job.noCast or 0) + 1
            job.waitUntil = t
        else
            return label, words, kind
        end
    end
    if job.fails >= NODE.attempts then
        self:_skip(job.key, t + E.RETRY_SECS)
        -- Every failure a click that started no cast, and not one cast on this
        -- node: a strike against the species at this rank (#75).
        if job.casts == 0 and (job.noCast or 0) >= job.fails
           and self:_strikeHard(kind, job.name, job.rank, job.nkey) then
            self:_finish(("could not %s %s in %d attempts, and %d nodes of it started no cast: too hard at skill %s, leaving every %s alone until the skill rises"):format(
                VERB[kind], tostring(job.name), NODE.attempts, E.HARD_STRIKES, tostring(job.rank), tostring(job.name)))
            return nil
        end
        self:_finish(("could not %s %s in %d attempts, leaving it for %d s"):format(
            VERB[kind], tostring(job.name), NODE.attempts, E.RETRY_SECS))
        return nil
    end
    if job.casts >= NODE.maxCasts then
        self:_skip(job.key, t + E.RETRY_SECS)
        self:_finish(nodeDone(job))
        return nil
    end
    if casting and not job.force then return label, words, kind end
    if t < (job.waitUntil or 0) then return label, words, kind end
    job.force = nil
    local fired, whyNot = E._interact(job.obj)
    if fired then
        job.attempting, job.attemptAt, job.castSeen = true, t, false
    elseif whyNot == "toofar" then
        -- In range on the flat and not in 3D (a ledge, a slope): closer.
        job.far = job.far + 1
        if job.far > NODE.attempts then
            self:_skip(job.key, t + E.RETRY_SECS)
            self:_finish(("could not get close enough to %s, leaving it for %d s"):format(
                tostring(job.name), E.RETRY_SECS))
            return nil
        end
        -- Closer, but still beside it: a fresh stand point at the bare
        -- STAND_OFF_YD (no radius), never the node's centre (#81).
        job.phase, job.near = "walk", E.STAND_OFF_YD + 0.5
        job.walkUntil = t + 8
        local ppx, ppy, ppz = E._playerPos()
        local sx, sy, sz = E.StandOffPoint(ppx, ppy, ppz, job.x, job.y, job.z, 0)
        job.stand, job.standR = { x = sx, y = sy, z = sz }, 0
        ctx.nav(sx, sy, sz or job.z or 0, 1, nil, job.name)
    else
        job.fails = job.fails + 1
        job.waitUntil = t + 1
    end
    return label, words, kind
end

-- A detour that may not carry on this tick. A FIGHT ON THE WAY IS THE
-- ENGINE'S: the detour is kept, not ended, and waits -- for NODE.holdSecs at
-- the most. Switched off, it ends.
function E:_nodeAbort(job, t, why, off)
    if off then
        self:_finish("stopped: " .. tostring(why))
        return
    end
    job.heldAt = job.heldAt or t
    if (t - job.heldAt) > NODE.holdSecs then
        self:_skip(job.key, t + E.RETRY_SECS)
        self:_finish(("left %s: held up for more than %d s (%s)"):format(
            tostring(job.name), NODE.holdSecs, tostring(why)))
    end
end

-- ================================================================== driving

local RUN = { campfire = "_campRun", bandages = "_craftRun", cook = "_craftRun",
              herb = "_nodeRun", ore = "_nodeRun" }
local ABORT = { campfire = "_campAbort", bandages = "_craftAbort", cook = "_craftAbort",
                herb = "_nodeAbort", ore = "_nodeAbort" }

-- QUESTING WAS STOPPED (QuestEngine:Stop). Nothing of ours may outlive it: a
-- character left seated at a fire, a profession window left open, a route
-- still walking to a node. Whatever is in hand ends now, and a stopping point
-- noted before the stop is forgotten -- the next Start begins from nothing.
function E:Stop(why)
    self._stop = nil
    local job = self._job
    if job then self[ABORT[job.kind]](self, job, E._now(), why or "stopped", true) end
end

-- One tick. Returns label, sentence, kind while an errand owns the tick --
-- label is the engine state ("CRAFT" / "CAMP" / "GATHER") -- and nil
-- otherwise.
--
-- ONE ERRAND AT A TIME, and the order they are offered the tick in is the
-- spec's: the campfire is the priority errand.
function E:Tick(ctx)
    local job = self._job
    -- SLAVE GATHERING (2026-10-15): a caller asking for nodes only runs without
    -- the Exploration tab's switches; everyone else is gated as before.
    local nodesOnly = type(ctx) == "table" and ctx.nodesOnly == true
    if not nodesOnly and not self:Enabled() then
        -- The last switch went off with an errand in hand: end it cleanly.
        if job then self[ABORT[job.kind]](self, job, E._now(), "switched off", true) end
        return nil
    end
    ctx = ctx or {}
    self._ctx = ctx
    local t = E._now()
    local block = E.Blocked(ctx, E._inCombat(), E._classic())
    if job then
        -- A nodesOnly job lives while its caller keeps asking for nodesOnly.
        if not (job.nodesOnly and nodesOnly) and not on(job.setting) then
            self[ABORT[job.kind]](self, job, t, "switched off", true)
        elseif block then
            job.blocked = true
            self[ABORT[job.kind]](self, job, t, block, false)
            job.blocked = nil
            return nil
        else
            return self[RUN[job.kind]](self, job, ctx, t)
        end
    end
    if block then return nil end
    -- NOTHING NEW STARTS over a guide's NPC visit, or over a cast already on
    -- the bar (a hearthstone, Looting's skinning).
    if ctx.busy or E._casting() then return nil end

    -- SLAVE GATHERING (2026-10-15): the Slave script asks for nodes only, at its
    -- own reach, whatever the Exploration tab's switches say.
    if nodesOnly then
        local label, why, kind = self:_nodeStart(ctx, t)
        return label, why, kind
    end

    if on("explore_campfire") then
        local label, why, kind = self:_campStart(ctx, t)
        if label then return label, why, kind end
    end
    if self._stop and on("explore_bandages") then
        local label, why, kind = self:_bandStart(ctx, t)
        if label then return label, why, kind end
    end
    if on("explore_cook") then
        local label, why, kind = self:_cookStart(ctx, t)
        if label then return label, why, kind end
    end
    if on("explore_herbs") or on("explore_mine") then
        local label, why, kind = self:_nodeStart(ctx, t)
        if label then return label, why, kind end
    end
    return nil
end

-- ================================================================ on demand
--
-- RESURRECTION SICKNESS CHORES (owner, 2026-11-07). The quest engine's sickness
-- hold asks for the crafting errands NOW instead of waiting for a trigger:
-- bandages (First Aid, from cloth in the bags) first, then cooking at a fire
-- already in reach. It is the SAME errands, started by the same code and run
-- by the same bounded _craftRun -- only the triggers differ: the Exploration
-- tab's switches are not asked (the hold's own "Do crafts" switch is the
-- permission), and a bandage run does not need a fresh stopping point. Every
-- other condition stands: the skill, the recipe known, the materials, a fire
-- for cooking, free bag slots, a quest's cloth / food left alone, and the
-- common refusals (E.Blocked). The campfire buff and the herb / ore detours
-- are NOT offered. Normal triggers (E:Tick) are untouched.
--
-- -> label, sentence, kind while a craft owns the tick, nil when none is left
-- (call again each tick until it answers nil). `ctx` is the engine's, with
-- ctx.stop.
function E:RunChoresNow(ctx)
    if type(ctx) ~= "table" or type(ctx.stop) ~= "function" then return nil end
    local t = E._now()
    local job = self._job
    if job and job.kind ~= "bandages" and job.kind ~= "cook" then
        -- Not a craft (a node walk begun before the hold): ended, not continued.
        self[ABORT[job.kind]](self, job, t, "resurrection sickness", true)
        job = nil
    end
    local block = E.Blocked(ctx, E._inCombat(), E._classic())
    if job then
        if block then
            job.blocked = true
            self[ABORT[job.kind]](self, job, t, block, false)
            job.blocked = nil
            return nil
        end
        return self[RUN[job.kind]](self, job, ctx, t)
    end
    if block then return nil end
    if ctx.busy or E._casting() then return nil end
    local px, py = E._playerPos()
    if not px then return nil end
    self._stop = { kind = "chore", at = t, x = px, y = py }
    local label, why, kind = self:_bandStart(ctx, t)
    self._stop = nil
    if label then return label, why, kind end
    self._cookNext = nil
    return self:_cookStart(ctx, t)
end

-- ================================================================== the page
--
-- THE EXPLORATION TAB, ONE PAGE FOR TWO PANELS. Built here, beside the DEF
-- table it writes, and called by BOTH the Questing script's Exploration tab
-- and the Grinding script's (owner, 2026-10-21: "add another tab 'Exploration'
-- which will be the exact same settings as questing exploration"). Same
-- controls, same keys (quest.engine.explore_*), one source of truth: a change
-- on either panel is a change on both. Grinding runs on the quest engine
-- (QuestEngine:Start{ grind = GrindMode }), whose errand gate (_exploreTick)
-- sits above the grind's own rung -- so the errands act while grinding too.
--
-- `opts.activity` is the word the labels use ("questing" / "grinding"); it
-- changes no key. The helpers take the same arguments as Questing's own, so
-- tools/test_quest_panel_keys.lua reads this page the way it read the old one.
-- Moved here from aa/scripts/questing.lua on 2026-10-21; built at call time,
-- so AA.UI need only exist when a panel is opened.

local function pageGetNum(key, default)
    local C = AA.Config
    if not (C and C.Get) then return default end
    local ok, v = pcall(C.Get, C, CFG .. key, default)
    return (ok and tonumber(v)) or default
end

local function pageGetBool(key, default)
    local C = AA.Config
    if not (C and C.Get) then return default end
    local ok, v = pcall(C.Get, C, CFG .. key, default)
    if not ok then return default end
    return v and true or false
end

-- Value first, handler second (Theme's slider fires OnValueChanged from
-- SetValue). `disabled` greys the control and writes nothing: a control for a
-- key nothing reads yet must not save a value that would quietly take effect
-- once the behaviour lands.
local function slider(parent, y, key, label, min, max, step, def, fmt, tip, disabled)
    local UI = AA.UI
    local sl = UI.Slider(parent, {
        label = label, min = min, max = max, step = step,
        value = pageGetNum(key, def), width = 300,
        onChange = (not disabled) and function(v)
            if AA.Config then AA.Config:Set(CFG .. key, tonumber(v) or 0) end
        end or nil,
        tooltip = tip,
    })
    if disabled and sl.SetEnabled then pcall(function() sl:SetEnabled(false) end) end
    sl:SetPoint("TOPLEFT", parent, "TOPLEFT", 18, y)
    return sl, y - 44
end

local function checkbox(parent, y, key, label, def, tip, disabled)
    local UI = AA.UI
    local cb = UI.Checkbox(parent, {
        label = label, value = pageGetBool(key, def),
        onChange = (not disabled) and function(on)
            if AA.Config then AA.Config:Set(CFG .. key, on and true or false) end
        end or nil,
        tooltip = tip,
        disabled = disabled or nil,
    })
    cb:SetPoint("TOPLEFT", parent, "TOPLEFT", 18, y)
    return cb, y - 26
end

-- SKINNING IS LOOTING'S SWITCH, NOT A NEW ONE (owner, 2026-11-08: "add
-- skinning as profession"). Corpse skinning already lives in looting.lua:
-- `looting.skinning` (default ON) plus its own gate -- Skinning (skill line
-- 393) known AND a Skinning Knife held -- and buying.lua buys the knife off
-- the same key. A second exploration key would be two switches for one
-- behaviour, so this box reads and writes `looting.skinning` itself and this
-- module never acts on it. Classic only: on retail the same key also covers
-- corpse herbing and mining, and that page stays as it was.
E.SKIN_KEY = "looting.skinning"
local function skinCheckbox(parent, y, label, tip)
    local UI = AA.UI
    local v = true
    local C = AA.Config
    if C and C.Get then
        local ok, raw = pcall(C.Get, C, E.SKIN_KEY, true)
        if ok then v = raw ~= false end
    end
    local cb = UI.Checkbox(parent, {
        label = label, value = v,
        onChange = function(on)
            if AA.Config then AA.Config:Set(E.SKIN_KEY, on and true or false) end
        end,
        tooltip = tip,
    })
    cb:SetPoint("TOPLEFT", parent, "TOPLEFT", 18, y)
    return cb, y - 26
end

-- Build the page into `f`. -> its content height.
function E.BuildPage(f, opts)
    local UI = AA.UI
    opts = type(opts) == "table" and opts or {}
    local act = type(opts.activity) == "string" and opts.activity or "questing"
    local y = -8

    local hint = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Things worth doing while " .. act .. " that are not the work itself. "
        .. "These are OFF by default: each one costs time and takes the bot off "
        .. "its objective, which is the right trade for a levelling run and the "
        .. "wrong one when you are clearing a zone to a deadline.\n\n"
        .. "Shared by Questing and Grinding: these are the same settings on both "
        .. "panels, so a change on either one changes both." })
    hint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    hint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 80

    -- === THE FIVE LIVE ONES (owner, 2026-10-09) ==========================
    --
    -- Spec: docs/superpowers/specs/2026-10-09-exploration-tab-design.md. Read
    -- by this file (its DEF table), at call time, so each box applies on the
    -- next tick, whichever panel set it. tools/test_quest_panel_keys.lua holds
    -- this page against that table in both directions: a live box nothing reads, or a
    -- setting with no box, fails it. Classic flavours only for now -- on
    -- retail the module refuses to act and every tooltip's "does NOT" applies.
    UI.Label(f, { label = "Professions", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 22

    local _, ny = checkbox(f, y, "explore_bandages", "Make bandages whilst " .. act, false,
        "Needs First Aid.\n\nACTS when there are ZERO bandages of any kind in "
        .. "your bags and the bot has just stopped at an NPC anyway: a quest "
        .. "accepted or handed in, a vendor run finished. It makes the best "
        .. "bandage you know that the cloth in your bags allows, up to 20 in one "
        .. "go, then walks on.\n\nDoes NOT act while you still hold even one "
        .. "bandage, in combat, or without the cloth for at least one. It never "
        .. "buys cloth, never walks anywhere to craft, and never uses cloth a "
        .. "quest in your log is collecting. It stops if the character is "
        .. "moved, attacked, out of bag space, or after 60 seconds.")
    y = ny
    _, y = checkbox(f, y, "explore_cook", "Cook whilst " .. act, false,
        "Needs Cooking.\n\nACTS when the bot passes within 10 yards of a "
        .. "cooking fire (a campfire, a cozy fire, a stove) while it is carrying "
        .. "raw food it knows a recipe for: it steps over, cooks everything it "
        .. "can, and walks on.\n\nDoes NOT detour more than 10 yards, does NOT "
        .. "light a fire of its own, does NOT buy spices or anything else, and "
        .. "does NOT cook food a quest in your log is collecting. It stops on "
        .. "combat, if the character is moved, or after 90 seconds.")
    _, y = checkbox(f, y, "explore_herbs", "Pick herbs whilst " .. act, false,
        "Needs Herbalism.\n\nACTS when a herb is within the detour distance "
        .. "below: it walks over, picks it and comes back to the quest.\n\nDoes "
        .. "NOT go for a herb another player is standing on, or one with more "
        .. "hostile mobs round it than your max pull allows -- it leaves that "
        .. "one alone for two minutes and does not fight for it. Not while "
        .. "Resurrection Sickness is up, in combat, or when a rest is needed. "
        .. "Three failed attempts at one herb and it is left alone too.")
    _, y = checkbox(f, y, "explore_mine", "Mine nodes whilst " .. act, false,
        "Needs Mining and a Mining Pick in your bags.\n\nACTS when an ore "
        .. "vein is within the detour distance below: it walks over, mines it "
        .. "(a vein can take several swings) and comes back to the quest.\n\n"
        .. "Does NOT go for a vein another player is standing on, or one with "
        .. "more hostile mobs round it than your max pull allows -- it leaves "
        .. "that one alone for two minutes and does not fight for it. Not while "
        .. "Resurrection Sickness is up, in combat, or when a rest is needed.")
    if E._classic() == true then
        _, y = skinCheckbox(f, y, "Skin corpses whilst " .. act,
            "Needs Skinning and a Skinning Knife (in your bags or worn).\n\n"
            .. "ACTS after a fight: once a beast you killed is looted, the bot "
            .. "skins it before walking on. With Skinning known and no knife, "
            .. "the next vendor visit buys one when that vendor sells it.\n\n"
            .. "Does NOT skin without the profession or a knife, does NOT (by "
            .. "default) touch a corpse that is not your kill, and does NOT walk "
            .. "further for a corpse than Looting does. This is the same switch as Looting's "
            .. "skinning, and unlike the boxes around it it is ON by default.")
    end
    -- This slider was a disabled placeholder ("Only detour this far for one")
    -- for flight masters and treasure. It is LIVE now and means exactly one
    -- thing: the herb / ore detour distance.
    _, y = slider(f, y, "explore_radius", "Only detour this far for a herb or ore node (yd)", 10, 120, 5, 50,
        nil, "How far from where the character is the bot will go for a herb "
        .. "or an ore vein, in yards, measured flat.\n\nSmall values mean it "
        .. "only takes what is practically on the way. The walk is ordinary "
        .. "travel, routed round aggro ranges like any other.\n\nDoes NOT "
        .. "apply to the campfire (always 100 yards) or to cooking (always 10), "
        .. "and does nothing unless Pick herbs or Mine nodes is ticked.")

    y = y - 8
    UI.Label(f, { label = "Camps", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 22

    _, y = checkbox(f, y, "explore_campfire", "Sit at campfires for buffs", false,
        "ACTS when a campfire a PLAYER PLACED is within 100 yards AND at least one camp item "
        .. "stands within 15 yards of it (a tent, a sleeping bag, a rug, a meat "
        .. "rack, a crafting station...): the bot walks there first, sits down "
        .. "beside it, waits up to 75 seconds for the camp buff (Camp Benefits), then stands "
        .. "up and carries on. Other players do not need to be there.\n\nDoes "
        .. "NOT go to a campfire that is part of the world, nor to a bare one, nor while you already have a "
        .. "camp buff, in combat, or when a rest is needed. A fire that gave "
        .. "nothing is not tried again for 10 minutes.")

    y = y - 8
    UI.Label(f, { label = "Travel network", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 22

    -- DISABLED, NOT MERELY LABELLED. `grep -rn` for these two keys across aa/
    -- and tools/ returns only their declaration sites here: nothing reads them.
    -- The note below says so loudly, but a control that still WROTE would make
    -- a value ticked today silently active on the first start after the
    -- behaviour is built, months later. A disabled control writes nothing.
    -- (There were three; explore_radius is live now -- see above.)
    _, y = checkbox(f, y, "learn_flightmasters", "Learn flight masters we pass", false,
        "NOT BUILT YET -- this control is disabled.\n\nInteract with a flight "
        .. "master seen near the route so its node is "
        .. "discovered and usable later.\n\nWorth having: the world travel "
        .. "graph can only route you through nodes this character has actually "
        .. "learned, so an unlearned one is a leg the bot cannot fly.", true)

    y = y - 8
    UI.Label(f, { label = "Treasure", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 22

    _, y = checkbox(f, y, "loot_treasures", "Loot chests and treasures", false,
        "NOT BUILT YET -- this control is disabled.\n\nInteract with lootable "
        .. "world containers passed on the way.\n\nUses the "
        .. "same object path the quest 'click' objectives use, so it inherits "
        .. "the interact range and the in-combat hold.", true)

    local note = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Learn flight masters and Loot chests are NOT BUILT YET, so those two "
        .. "controls are DISABLED and save nothing -- the behaviour behind them "
        .. "does not exist in the engine, and a value saved today would quietly "
        .. "take effect the first time you started questing after it landed. "
        .. "Everything else on this tab is live." })
    note:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 14)
    note:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 70

    return math.abs(y) + 30
end


function E:Init()
    AA.Log:Debug(LOG, "ready")
end

AA.Exploration = E
return E
