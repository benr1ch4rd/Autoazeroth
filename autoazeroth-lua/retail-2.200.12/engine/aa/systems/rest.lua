-- aa/systems/rest.lua -- AA.Rest: regen health (and mana where the class has it).
--
-- Owner, 2026-09-30: "after we die, we run to grave and ressurect yes... after
-- that, we need to regen health and mana where applicable. not all classes have
-- mana". Spec: docs/superpowers/specs/2026-09-30-consumables-rest-design.md (C5).
--
-- Rests after a resurrect and whenever out of combat below the thresholds; eats
-- and drinks from bags (bandages optional), else sits. Stops the moment anything
-- is on us or the PET. Never uses potions -- they are combat resources.
-- Movement: Navigation:MoveTo HOLDS requests while resting (ShouldHold/HoldMove
-- below) and they are replayed when the rest ends (C6).
local Host, AA = ...
local LOG = "Rest"

local Rest = { _resting = false, _since = nil, _reason = nil, _justRes = false,
               _sat = false }

local BANDAGED = 11196        -- "Recently Bandaged"
local GIVE_UP_COOLDOWN = 30   -- s: after a max-time stop, do not restart this soon
local GIVE_UP_COOLDOWN_MAX = 300 -- s: repeated give-ups double the cooldown up to this

-- A rest ended by one of THESE replays the move a caller asked for meanwhile.
-- Anything else (attacked, a flee, the bot stopped, mounted/moved) drops it: the
-- caller has moved on, and replaying into a fight walks the bot away mid-combat
-- or overrides the flee that ended the rest (final review, 2026-09-30).
local REPLAY_ON = { ["topping up"] = true, fine = true, ["max rest time"] = true, disabled = true,
                    ["movement keys held"] = true }
local REUSE_GAP = 2.0         -- s: server lag before the eat/drink aura shows
local LOOT_FIRST_SECS = 20    -- s: how long a rest waits for looting to finish first
local TICK = 0.25
local GAIN_PCT = 1            -- a bar this many points over its best is "still gaining"

local function cfgGet(k, d) return AA.Config and AA.Config:Get("rest." .. k, d) end

-- Defaults, in order: the new key; else the OLD questing key it replaces
-- (aa/systems/resting.lua, merged into this file 2026-09-30 -- owner: one
-- resting system); else the retired auto-drink key; else a constant.
function Rest._defaults()
    local d = { drink = true, hp_below = 50, mana_below = 40, ["until"] = 90, max_secs = 45 }
    pcall(function()
        local G = function(k) return AA.Config:Get(k, nil) end
        local md = G("modes.drink")
        if md ~= nil then d.drink = md and true or false end
        d.mana_below = tonumber(G("rest.manaPct")) or tonumber(G("modes.drinkMana")) or d.mana_below
        d.hp_below = tonumber(G("rest.healthPct")) or d.hp_below
        d["until"] = tonumber(G("rest.targetPct")) or d["until"]
        d.max_secs = tonumber(G("rest.maxSecs")) or d.max_secs
    end)
    return d
end

function Rest._cfg()
    local d = Rest._defaults()
    local c = {
        enabled = cfgGet("enabled", true), after_res = cfgGet("after_res", true),
        eat = cfgGet("eat", true), drink = cfgGet("drink", d.drink),
        bandage = cfgGet("bandage", false),
        -- Owner, 2026-11-10 (aa/systems/rest_heal.lua): heal with spells before eating or
        -- drinking, default OFF; the mana floor under which it stops; the troll racial.
        heal_spells = cfgGet("heal_spells", false) and true or false,
        heal_floor = tonumber(cfgGet("heal_floor", 40)) or 40,
        racial = cfgGet("racial", true) ~= false,
        -- Undead Cannibalize instead of resting (aa/systems/rest_heal.lua), default OFF.
        cannibalize = cfgGet("cannibalize", false) == true,
        potions = cfgGet("potions", true),
        -- WoW: Forever, 2026-11-23: keep an XP Well Fed aura up (Rest:_wellFedWant), default OFF.
        well_fed = cfgGet("well_fed", false) == true,
        leave_rings = cfgGet("leave_rings", true),
        hp_below = tonumber(cfgGet("hp_below", d.hp_below)) or d.hp_below,
        mana_below = tonumber(cfgGet("mana_below", d.mana_below)) or d.mana_below,
        ["until"] = tonumber(cfgGet("until", d["until"])) or d["until"],
        -- 2026-11-21: the MANA bar's own rest target. A caster's next pull began at
        -- 96-100 % mana in 38 of 39 pulls (the walk to the mob regenerates the
        -- rest), so a lower mana target costs nothing. Unset: the same as until.
        mana_until = tonumber(cfgGet("mana_until", nil)),
        max_secs = tonumber(cfgGet("max_secs", d.max_secs)) or d.max_secs,
    }
    c.mana_until = c.mana_until or c["until"]
    return c
end
-- The mana bar's rest target: rest.mana_until, else rest.until (today's).
local function manaTarget(c)
    return tonumber(c.mana_until) or c["until"]
end
Rest._manaTarget = manaTarget

-- PURE. `resting` = already resting (continue-until-target rules apply).
function Rest.decide(s, c, resting)
    if not c.enabled then return false, false, false, "disabled" end
    if s.dead or s.combat or (s.engaged or 0) > 0 or (s.onPet or 0) > 0 then
        return false, false, false, "threatened" end
    if s.mounted or s.flying or s.swimming then return false, false, false, "moving state" end
    -- Before the health read, and whether or not a rest is under way: a hand on
    -- the keys ends a rest as surely as it prevents one. See Rest._keysHeld.
    if s.keys then return false, false, false, "movement keys held" end
    if type(s.hp) ~= "number" then return false, false, false, "health unreadable" end
    local target = c["until"]
    local manaReadable = s.hasMana and type(s.mana) == "number"
    local needHp = s.hp < target
    local needMana = manaReadable and s.mana < manaTarget(c) or false
    if resting then
        -- s.wellFedMeal: an XP-food meal is still running (Rest:_wellFedWant); stay sat for it.
        -- s.mealOn: food or drink WE used this rest is still running (Rest:_mealOn). Issue #114,
        -- owner: "if we are eating or drinking, dont stand up". Standing at 90 % cancelled a
        -- half-drunk water, and the next mob needed a fresh one. The item is paid for: sit it out.
        -- Threat, keys, mounting etc. above still end the rest at once.
        -- s.mealHold: food or drink used under MEAL_HOLD s ago. Owner, 2026-11-29: "we use the
        -- food/drink, then we wait for 20 seconds before doing ANYTHING. unless we go into
        -- combat." Threat (and the player's own keys) above still end it at once.
        return (needHp or needMana or s.wellFedMeal == true or s.mealOn == true or s.mealHold == true),
            needHp, needMana, "topping up"
    end
    -- === LOOT FIRST, THEN EAT ===========================================
    --
    -- Owner, 2026-10-01: "loting and resting fight for their turn.. so i start
    -- to eat, loot, then eat, so each rest takes 2 food item". In the log, one
    -- second apart: `[Rest] using Darnassian Bleu (food)` then `[Looting]
    -- Looting Murloc`. Looting a corpse stands the character up and ends the
    -- meal; the next tick sees no food buff and eats another.
    --
    -- A corpse takes a second and a meal takes twenty, so the corpse goes
    -- first: a rest does not START while looting has work. s.loot is cleared by
    -- _tick once the wait has run LOOT_FIRST_SECS, so a corpse that looting
    -- never manages to take cannot hold the meal off for good. A rest already
    -- under way is untouched -- looting.lua holds off for that one.
    --
    -- ...UNLESS THE ASKER SAID "REST FIRST" (s.first, Rest:RequestFirst): a
    -- hurt character whose corpse lies in a hostile's ring. See RequestFirst.
    if s.loot and not s.first and (needHp or needMana or s.wellFed) then
        return false, false, false, "looting first"
    end
    -- A CORPSE ALREADY BEING OPENED goes first even under "rest first"
    -- (2026-10-15): the same chat log shows `Looting Giant Grizzled Bear`, the
    -- rest starting and eating in that second, and "You loot 6 Copper" mid-
    -- meal. Rest-first holds the WALK to a corpse; an interact at 0 yd is a
    -- second's work (looting's ACT_TIMEOUT bounds it, and _tick's loot-first
    -- clock bounds this wait too).
    if s.lootActing and (needHp or needMana or s.wellFed) then
        return false, false, false, "looting first"
    end
    if s.justRes and c.after_res and (needHp or needMana) then
        return true, needHp, needMana, "after resurrect" end
    -- SOMEBODY ASKED (Rest:Request). Owner, 2026-10-06: four fights back to
    -- back with no [Rest] line between them, then a death -- a character at
    -- 55 % is above rest-below, so nothing rested it and the next pull killed
    -- it. The asker (the quest engine, holding a pull) knows the health is too
    -- low for what comes NEXT; that starts a rest up to the same target, after
    -- the same loot-first wait above.
    if s.requested and (needHp or needMana) then
        return true, needHp, needMana, tostring(s.requested) end
    -- AND below the until-target too: a rest-below above rest-until would start
    -- here and stop on the very next tick ("topping up" already met), at 4 Hz.
    local lowHp = s.hp < c.hp_below and needHp
    local lowMana = manaReadable and s.mana < c.mana_below and needMana or false
    if lowHp or lowMana then return true, needHp, needMana, lowHp and "low health" or "low mana" end
    -- No XP Well Fed aura (READ absent, never a nil) and an XP food in the bags.
    if s.wellFed then return true, needHp, needMana, "well fed" end
    return false, false, false, "fine"
end

local function num(v) return AA.UnwrapNum and AA.UnwrapNum(v) or tonumber(v) end
-- NOT `AA.SafeBool and AA.SafeBool(...) or d`: a correct FALSE would fall through
-- to `d` -- the fail-safe TRUE for combat -- and the bot would never rest.
local function sb(d, fn, ...)
    if AA.SafeBool then return AA.SafeBool(d, fn, ...) end
    return d
end

-- /sit and /stand. DoEmote is PROTECTED on retail 12.x: a bare
-- _G.DoEmote("STAND") reaches PerformEmote() and is ADDON_ACTION_BLOCKED
-- (BugGrabber, 2026-10-31, rest.lua Stop). Same order as exploration.lua
-- E._emote, which measured it live: the macro line first (the protected
-- RunMacroText -- what the player types), then the function object through
-- Unlock, never the bare call.
local EMOTE_SLASH = { SIT = "/sit", STAND = "/stand" }
local function emote(token)
    local slash = EMOTE_SLASH[token]
    local rm, macroUnlock = Host.RunMacroText, Host.Unlock
    if slash and type(rm) == "function" and type(macroUnlock) == "function" then
        if pcall(macroUnlock, rm, slash, "LeftButton") then return true end
    end
    local fn, unlock = Host.DoEmote, AA.Host and AA.Host.Unlock
    if type(fn) ~= "function" or type(unlock) ~= "function" then return false end
    return (pcall(unlock, fn, token))
end
Rest._emote = emote

-- === A HAND ON THE MOVEMENT KEYS =======================================
--
-- Owner, 2026-10-02: "resting module is using everyones food/drink when theyre
-- trying to move.. so if any movement keys are being held do not try to rest".
--
-- Somebody steering by hand stands the character up, which ends the meal; the
-- next tick saw no food buff and ate ANOTHER one, for as long as they kept
-- walking. So a held movement key means no rest starts and a rest under way
-- stops -- and no item is used, because decide() says no before _tick uses one.
--
-- PHYSICAL KEYS, NOT "IS THE CHARACTER MOVING". The bot's own movement goes
-- through MoveForwardStart and friends (aa/systems/steering.lua), which press no
-- key, so this stays false while the BOT walks -- as it must, because a rest is
-- what holds the bot's next move (ShouldHold), and a test on movement would
-- have the two waiting on each other. Both mouse buttons together is the other
-- way to run by hand and counts.
--
-- UNREADABLE IS "NOT HELD". These three functions are in the client API capture
-- for this build but have not been measured under taint; if one is missing or
-- refuses, resting behaves exactly as it did before this was added rather than
-- never resting again with nothing in the log.
local MOVE_BINDINGS = { "MOVEFORWARD", "MOVEBACKWARD", "STRAFELEFT", "STRAFERIGHT",
                        "TURNLEFT", "TURNRIGHT", "JUMP" }

local function keyDown(down, key)
    if type(key) ~= "string" then return false end
    -- The comparison stays INSIDE the pcall: a refused or secret answer must
    -- not throw out here.
    local ok, held = pcall(function() return down(key) == true end)
    return ok and held or false
end

function Rest._keysHeld()
    local down, keyFor, mouse = IsKeyDown, GetBindingKey, IsMouseButtonDown
    if type(down) == "function" and type(keyFor) == "function" then
        for i = 1, #MOVE_BINDINGS do
            local ok, k1, k2 = pcall(keyFor, MOVE_BINDINGS[i])
            if ok and (keyDown(down, k1) or keyDown(down, k2)) then return true end
        end
    end
    if type(mouse) == "function"
        and keyDown(mouse, "LeftButton") and keyDown(mouse, "RightButton") then
        return true
    end
    return false
end

-- Mana percent from the CLIENT (UnitPower / UnitPowerMax), or nil when it does
-- not read: a nil is a question, never 0 (the engine's cached manaPct can be a
-- stale 0 after a death or a load).
function Rest.ClientManaPct()
    local cur, max
    pcall(function()
        cur, max = num(UnitPower("player", 0)), num(UnitPowerMax("player", 0))
    end)
    if type(cur) == "number" and type(max) == "number" and max > 0 then return cur * 100 / max end
    return nil
end

function Rest._snapshot()
    local s = {}
    s.combat = sb(true, UnitAffectingCombat, "player")
    s.dead = sb(true, UnitIsDeadOrGhost, "player")
    s.mounted = sb(false, IsMounted)
    s.flying = sb(false, IsFlying)
    s.swimming = sb(false, IsSwimming)
    s.keys = Rest._keysHeld()
    -- STILL? (2026-10-14; see STILL_SECS.) Speed or a fall is moving; a speed
    -- that cannot be read is a question and counts as still -- refusing on it
    -- would never rest. Fleeing counts whatever the speed reads this instant.
    s.falling = sb(false, IsFalling)
    pcall(function()
        local sp = num(GetUnitSpeed("player"))
        s.moving = type(sp) == "number" and sp > 0
    end)
    pcall(function() s.fleeing = (AA.Fleeing and AA.Fleeing:IsFleeing()) and true or false end)
    pcall(function() s.engaged = AA.Threat:GetEngagedCount() end)
    pcall(function() s.onPet = AA.Threat:GetPetAttackerCount() end)
    -- === HEALTH FROM THE CLIENT, NOT FROM THE ENGINE'S CACHE ===============
    --
    -- Tester's log, 2026-10-13: `resting: low health` five times running, 45 s
    -- each, on a character the tester saw at FULL health. AA.Engine.player.hp
    -- is a cached value that only the engine's own tick clears, and it takes
    -- heal absorbs off; this ticker is not that tick. So the client is asked
    -- directly (AA.HpPct: UnitHealth / UnitHealthMax, laundered), and the
    -- engine's value is only what is used when that read gives nothing.
    pcall(function()
        if AA.HpPct then s.hp = num(AA.HpPct("player")) end
    end)
    pcall(function()
        local p = AA.Engine and AA.Engine.player
        if not p then return end
        if s.hp == nil then s.hp = num(p.hp) end
        local mm = num(p.manamax) or 0
        s.hasMana = mm > 0
        if s.hasMana then
            -- The client first (issue #60: the engine's cache read 0 % while the
            -- session read 44 %); the cache only when the client gives nothing.
            s.mana = Rest.ClientManaPct() or num(p.manaPct)
        end
    end)
    -- What is MISSING, in hit points and mana points -- a potion's amount is
    -- in those. nil when it does not read (PickFit then takes the smallest).
    pcall(function()
        local cur, max = num(UnitHealth("player")), num(UnitHealthMax("player"))
        if type(cur) == "number" and type(max) == "number" and max > 0 then s.hpGap = max - cur end
    end)
    pcall(function()
        local cur, max = num(UnitPower("player", 0)), num(UnitPowerMax("player", 0))
        if type(cur) == "number" and type(max) == "number" and max > 0 then s.manaGap = max - cur end
    end)
    -- Is there a corpse looting will act on? HasWork applies looting's own
    -- filters (range, backoff, bags), so a corpse it has given up on does not
    -- count. A throw or a missing module is "no" -- it must never stop a rest.
    pcall(function()
        s.loot = (AA.Looting and AA.Looting.HasWork and AA.Looting:HasWork()) and true or false
    end)
    pcall(function()
        s.lootActing = (AA.Looting and AA.Looting.IsActing and AA.Looting:IsActing()) and true or false
    end)
    return s
end

-- === ONE MEAL, IN ORDER: BANDAGE, THEN FOOD AND DRINK (2026-10-15) =======
--
-- Owner's chat log, one rest, classic_beta:
--
--   13:02:13 [Rest] using Red-speckled Mushroom (food)
--   13:02:13 [Rest] using Linen Bandage (bandage)       <- the NEXT tick
--   13:02:15 [Rest] using Red-speckled Mushroom (food)
--
-- Two mushrooms and a bandage. The old order was food, then "bandage if no
-- food was used". On the tick after the meal began, Consumables:Best found NO
-- usable mushroom -- the slot is locked (isLocked) or on cooldown while the
-- use is in flight -- so "no food" read as "not eating" and the bandage went
-- on. A bandage is an 8 s CHANNEL and starting it cancels the Food buff; 2 s
-- later (REUSE_GAP) the Food aura was gone, so the rest ate again -- which in
-- turn cut the bandage's channel. (A rest a minute later ate ONE mushroom and
-- no bandage: Recently Bandaged, 60 s, was still up.)
--
-- Now a rest remembers what IT started, instead of re-deriving it from the
-- bags each tick:
--   * the bandage goes FIRST -- only when it pays (BANDAGE_PAYS points under
--     rest-until), Recently Bandaged readably absent, and no meal under way --
--     and owns the character for its whole channel (BANDAGE_SECS);
--   * then food and drink. A bandage never starts while a meal is on;
--   * a meal is ON while its aura reads up, for REUSE_GAP after the use (the
--     aura lags), and -- a nil is a question -- for UNREAD_GRACE while the
--     aura cannot be read;
--   * a second item of the same half only once the first is over AND at least
--     MEAL_MIN_SECS after it: a meal that ran out with health still low gets
--     another; a meal cut short does not turn into an item every 2 s.
local BANDAGE_SECS  = 8.5    -- s: the 8 s channel, plus server slack
local BANDAGE_PAYS  = 20     -- points under rest-until before a bandage is worth its channel
local MEAL_MIN_SECS = 15     -- s: no second food (drink) item sooner than this after the first
local UNREAD_GRACE  = 18     -- s: an unreadable meal aura counts as ON this long (the shortest meal)
local MEAL_KEEP     = 30     -- s: a meal record survives a Stop this long
local MEAL_HOLD     = 20     -- s: after food or drink is used, the rest holds this long whatever the bars read
local SERIAL_GAP    = 1.5    -- s: food and drink are started this far apart
-- A bar this many points short of its target when a meal ENDS regenerates the rest
-- sitting down; no SECOND item for it. Issue #113 (2026-11-29): a muffin used at 89 of
-- 90 % and "done resting: topping up" the same second, a water drunk for 5 s.
local TOPUP_MARGIN  = 5
local FOOD_KINDS    = { food = true, ["food+drink"] = true }
local DRINK_KINDS   = { drink = true, ["food+drink"] = true }
local BANDAGE_KINDS = { bandage = true }

-- Is this aura on the player? TRUE / FALSE / NIL -- nil when it cannot be read.
-- The bare call first (out of combat it answers, MD/classic_beta/client-api.md
-- CBAPI-1); a THROW is not "absent" -- it is retried through Unlock, and if that
-- also refuses, the answer is nil. pcall must not turn a refusal into a no.
function Rest._aura(spell)
    if type(spell) ~= "number" then return nil end
    local C = C_UnitAuras
    local fn = C and C.GetPlayerAuraBySpellID
    if type(fn) ~= "function" then return nil end
    local ok, a = pcall(fn, spell)
    local H = AA.Host
    if not ok and H and type(H.Unlock) == "function" then ok, a = pcall(H.Unlock, fn, spell) end
    if not ok then return nil end
    return type(a) == "table"
end

-- The meal's buff: its spell, or on WoW: Forever the WRAPPER the item itself casts
-- (bug #91: Rockscale Cod casts "Nutritious Food" 1249511, which triggers Food 1127;
-- which of the two shows on the player is unmeasured, so either counts). TRUE when
-- either reads up, NIL when neither is up and one did not read, else FALSE.
function Rest._mealAura(m)
    if type(m) ~= "table" then return nil end
    local a = Rest._aura(m.spell)
    if a == true or m.wrapper == nil then return a end
    local b = Rest._aura(m.wrapper)
    if b == true then return true end
    if a == nil or b == nil then return nil end
    return false
end

-- === KEEP THE XP FOOD BUFF UP (WoW: Forever, 2026-11-23, rest.well_fed) ===
--
-- Forever's "Nutritious Food" (the catalogue's `wrapper` spell) is a 10 s aura
-- whose aura-227 trigger applies a 15-minute Well Fed when it runs out; with the
-- hidden aura 1243969 up that Well Fed also adds XP from kills (client DB2,
-- build 70532: wrapper duration 10000, period 10000, Well Fed 900000). Any of
-- the generated ids (AA.ConsumablesData.wellFed) is the buff. So: when none
-- READS up, a rest starts ("well fed"), eats the least restoring wrapper food,
-- and stays sat until Well Fed reads up or WF_HOLD has passed.
-- A nil read is a question, never "missing": nothing is eaten on it.
local WF_CHECK   = 5      -- s: between aura reads while nothing is wanted
local WF_HOLD    = 14     -- s: the 10 s wrapper, plus server slack
local WF_RETRY   = 60     -- s: after a meal that did not leave Well Fed up
local WF_GIVE_UP = 3      -- meals in a row with no Well Fed after -> pause
local WF_PAUSE   = 600    -- s: that pause

-- TRUE when an XP Well Fed reads up, FALSE when every id reads absent, NIL else.
function Rest._wellFedUp()
    local ids = AA.Consumables and AA.Consumables.WellFedIds and AA.Consumables:WellFedIds()
    if not ids then return nil end
    local unread = false
    for i = 1, #ids do
        local a = Rest._aura(ids[i])
        if a == true then return true end
        if a == nil then unread = true end
    end
    if unread then return nil end
    return false
end

-- Sets s.wellFed (start a rest to eat) and s.wellFedMeal (one is running).
function Rest:_wellFedWant(s, c, now)
    s.wellFed, s.wellFedMeal = false, false
    if not c.well_fed then return end
    local F = AA.Flavour
    if not (F and F.IsClassic and F:IsClassic() == true) then return end
    local w = self._wf
    if not w then w = { fails = 0 }; self._wf = w end
    if w.mealAt then
        local up = (now - w.mealAt) >= 1 and Rest._wellFedUp() or nil
        if up == true then
            w.mealAt, w.fails, w.nextAt = nil, 0, now + WF_CHECK
            AA.Log:Info(LOG, "well fed: the XP food buff is up")
            return
        end
        if (now - w.mealAt) < WF_HOLD then s.wellFedMeal = true; return end
        w.mealAt = nil
        w.fails = (w.fails or 0) + 1
        if w.fails >= WF_GIVE_UP then
            w.fails, w.nextAt = 0, now + WF_PAUSE
            AA.Log:Info(LOG, "well fed: %d XP meals in a row left no Well Fed buff that reads; "
                .. "not trying again for %d minutes", WF_GIVE_UP, WF_PAUSE / 60)
        else
            w.nextAt = now + WF_RETRY
        end
        return
    end
    if w.nextAt and now < w.nextAt then return end
    w.nextAt = now + WF_CHECK
    -- Cheap world checks first: no aura read while it could not eat anyway.
    if s.dead or s.combat or s.mounted or s.flying or s.swimming or (s.engaged or 0) > 0 then return end
    if Rest._wellFedUp() ~= false then return end
    local bag = AA.Consumables and AA.Consumables.WellFedFood and AA.Consumables:WellFedFood()
    if not bag then
        if not w.noFoodSaid then
            w.noFoodSaid = true
            AA.Log:Info(LOG, "well fed: no XP food (Nutritious Food) in the bags to keep the buff up")
        end
        return
    end
    w.noFoodSaid = nil
    s.wellFed = true
end

-- Eat the XP food. TRUE when it was used.
function Rest:_eatWellFed(now)
    local C = AA.Consumables
    if not (C and C.WellFedFood) then return false end
    local bag, slot, id, row = C:WellFedFood()
    if not bag or not C:Use(bag, slot) then
        if self._wf then self._wf.nextAt = now + WF_RETRY end
        return false
    end
    AA.Log:Info(LOG, "well fed: eating %s for the XP food buff", tostring(row and row.name or id))
    if self._wf then self._wf.mealAt = now end
    return true, row
end

-- Is this half of the meal (food or drink) still going?
function Rest:_mealOn(m, now)
    if not m then return false end
    if (now - m.at) < REUSE_GAP then return true end
    local up = Rest._mealAura(m)
    if up == true then m.seen = true return true end
    if up == nil then return (now - m.at) < UNREAD_GRACE end
    return false
end

-- === STUNNED: NO MEAL (owner's log, 2026-11-29) ===========================
--
--   23:07:12 [Rotation] client refused a cast (Can't do that while stunned)
--   23:07:14 [Rest] using Bristle Whisker Catfish (food)
--   23:07:16 [Rest] health is low; the last food was used 2s ago and has ended; the next
--            item waits until 15s after it
--   23:07:29 [Rest] using Bristle Whisker Catfish (food)
--
-- The fight ended under a mob's stun; the rest used the food, the client refused it, and
-- MEAL_MIN_SECS then held the next try for 15 s as if it had been eaten. Now no item is
-- used while Classic reads a stun / fear / charm (Classic.CcHeld), and a use the client
-- refused for one (Classic._ccRefusedAt at or after the use, its buff never seen up) does
-- not count as a meal. TRUE only on a positive read; no Classic (retail) = not held.
function Rest._ccHeld()
    local C = AA.Classic
    if not (C and type(C.CcHeld) == "function") then return false end
    local ok, held = pcall(C.CcHeld)
    return ok and held == true
end
function Rest._ccRefused(m)
    local C = AA.Classic
    local at = C and C._ccRefusedAt
    return type(m) == "table" and not m.seen and type(at) == "number" and at >= m.at - 0.1
        and at <= m.at + REUSE_GAP
end

-- May a NEW item for this half be used now?
function Rest:_mayUse(m, now)
    if not m then return true end
    if Rest._ccRefused(m) and not Rest._ccHeld() and Rest._mealAura(m) == false then return true end
    if self:_mealOn(m, now) then return false end
    return (now - m.at) >= MEAL_MIN_SECS
end

-- PURE: is a bandage worth its 8 s channel at this health?
function Rest._bandagePays(hp, c)
    return type(hp) == "number" and hp <= (c["until"] - BANDAGE_PAYS)
end

-- Uses the best item of these kinds. Returns its row when one was used, else nil.
function Rest:_use(kinds, now)
    -- NOT `AA.Consumables and AA.Consumables:Best(kinds)`: `and` truncates a
    -- multiple return to its FIRST value, which dropped id and row.
    if not AA.Consumables then return nil end
    local bag, slot, id, row = AA.Consumables:Best(kinds)
    if not bag then return nil end
    -- ALREADY ON (review, 2026-10-15): a rest stopped and restarted mid-meal
    -- has no record of the meal it started if that record is older than
    -- MEAL_KEEP; the buff itself is the record. A buff that reads up is that
    -- meal still going: note it and use nothing.
    if type(row) == "table" and row.kind ~= "bandage" and Rest._mealAura(row) == true then
        return nil, row
    end
    if not AA.Consumables:Use(bag, slot) then return nil end
    AA.Log:Debug(LOG, "using %s (%s)", tostring(row and row.name or id), tostring(row and row.kind))
    return type(row) == "table" and row or {}
end

-- === POTION -> BANDAGE -> FOOD/DRINK -> SIT (owner, 2026-10-15) ===========
--
-- "for healing.. we should go Potion -> bandage -> food -> afk to heal..
-- obviously if no potion, bandage, if no bandage, food, etc". Each step is
-- taken only when the one before it cannot be: no potion ready (none in the
-- bags, or the shared potion cooldown is running or unreadable), then a
-- bandage, then food. Potions only when the bar is LOW (under rest-below),
-- never conjured ones (Healthstones and mana gems are kept for fights), and
-- the SMALLEST that covers what is missing -- the big ones are for big holes.
local POTION_GAP = 2         -- s: the potion cooldown takes a moment to show on the slot
local HEAL_POTION = { heal_potion = true }
local MANA_POTION = { mana_potion = true }

function Rest:_potion(kinds, gap, now)
    local C = AA.Consumables
    if not (C and C.Candidates and C.PickFit) then return nil end
    local okL, list = pcall(C.Candidates, C, kinds, { conjured = false })
    if not okL then return nil end
    local pick = C.PickFit(list, gap)
    if not pick then return nil end
    if not C:Use(pick.bag, pick.slot) then return nil end
    AA.Log:Debug(LOG, "using %s (%s)", tostring(pick.row and pick.row.name or pick.itemID),
        tostring(pick.row and pick.row.kind))
    self._potionAt = now
    return pick.row or {}
end

-- === A DRUID IN A FORM CANNOT EAT, DRINK OR BANDAGE (2026-11-29) ===========
--
-- Tester report: "stuck in shapeshift form as a druid". Cat, Bear, Travel and
-- Moonkin block food, drink, bandages and heals, and NOTHING left the form during
-- a rest: the druid bundles leave a form by re-casting the form spell, and
-- Spell:Cast refuses every out-of-combat cast while Rest is sitting
-- (aa/classic/framework.lua "WHEN EATING, DON'T CAST", issue 41). A feral or tank
-- druid stays in its form between pulls by design, so it sat down in Cat or Bear,
-- used nothing (or an item the client refused), sat out the 20 s meal hold and the
-- nothing-gained cap, stood up, and did it again.
--
-- So the rest leaves the form itself, through the unlocker's protected
-- CancelShapeshiftForm (aa/ported/lock/n.lua, the same AA.Engine.protected table
-- Spell:Cast casts through). DRUID only -- a warrior's stance is a shapeshift
-- index too and never blocks a meal; classic flavours only (retail not measured);
-- only on a READ form index above 0 -- an unreadable one is a question and keeps
-- the old behaviour; never while the flagged-player response holds Cat Form and
-- Prowl. Bounded: FORM_TRIES per rest, then it says so once and carries on as
-- before. Swimming never gets here (decide refuses a rest in water).
local FORM_RETRY = 1.5       -- s: the form takes a moment to drop
local FORM_TRIES = 3         -- cancels per rest before giving up on it

Rest.formIo = {
    classic = function()
        local ok, v = pcall(function() return AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
        return ok and v == true
    end,
    class = function()
        local tok
        pcall(function()
            local _, t = UnitClass("player")
            tok = AA.Unwrap and AA.Unwrap(t) or t
        end)
        return type(tok) == "string" and tok:upper() or nil
    end,
    -- The shapeshift bar index: 0 none, > 0 in a form, nil unreadable.
    form = function()
        local f
        pcall(function() f = num(GetShapeshiftForm()) end)
        return type(f) == "number" and f or nil
    end,
    held = function()
        local held = false
        pcall(function()
            local FR = AA.FlaggedResponse
            held = (FR and FR.HoldsStealth and FR:HoldsStealth() == true) and true or false
        end)
        return held
    end,
    cancel = function()
        local P = AA.Engine and AA.Engine.protected
        if not (P and type(P.CancelShapeshiftForm) == "function") then return false end
        return (pcall(P.CancelShapeshiftForm))
    end,
}

-- TRUE when this tick was spent leaving (or waiting out leaving) a druid form.
function Rest:_leaveForm(now)
    local io = Rest.formIo
    if not io.classic() or io.class() ~= "DRUID" then return false end
    local f = io.form()
    if type(f) ~= "number" or f <= 0 then return false end
    if io.held() then return false end
    local st = self._form
    if not st then st = { tries = 0, at = -math.huge }; self._form = st end
    if (now - st.at) < FORM_RETRY then return true end
    if st.tries >= FORM_TRIES then
        if not st.said then
            st.said = true
            AA.Log:Info(LOG, "still in a druid form after %d tries to leave it: resting in it", FORM_TRIES)
        end
        return false
    end
    st.tries, st.at = st.tries + 1, now
    if not io.cancel() then
        st.tries = FORM_TRIES               -- no protected cancel at all: nothing to retry
        return false
    end
    AA.Log:Info(LOG, "leaving the druid form (index %d) to eat and drink", f)
    return true
end

-- One tick of potions, bandages, eating and drinking inside a rest. TRUE when
-- the character is busy with something (so it does not need the sit emote).
function Rest:_consume(s, c, needHp, needMana, now)
    if self._bandageUntil then
        if now < self._bandageUntil then return true end
        self._bandageUntil = nil
    end
    -- Out of a druid form first: nothing below can be used in one (see above).
    if (needHp or needMana or s.wellFed) and self:_leaveForm(now) then return true end
    -- Stunned (see STUNNED: NO MEAL): wait it out, sat or not, using nothing.
    if (needHp or needMana or s.wellFed) and Rest._ccHeld() then
        self:_say("cc_wait", "stunned or out of control: waiting for it to end before eating or drinking")
        return true
    end
    local meal = self._meal
    if not meal then meal = {}; self._meal = meal end
    local eating = self:_mealOn(meal.food, now)
    local drinking = self:_mealOn(meal.drink, now)
    local manaReadable = s.hasMana and type(s.mana) == "number"
    -- === SPELLS FIRST, THEN THE MEAL (owner, 2026-11-10) ====================
    --
    -- "A setting to BURN MANA TO HEAL up to the 'rest until HP%' value, THEN drink -- it saves
    -- gold on food", and the troll racial Rapid Regeneration. AA.RestHeal casts them (never over
    -- a meal or a bandage, never with an unreadable bar) and answers TRUE when it spent the
    -- tick; FALSE falls through to the potion/bandage/food/drink order below, unchanged. With
    -- both settings off it answers FALSE without touching anything.
    if (c.heal_spells or c.racial or c.cannibalize) and AA.RestHeal and AA.RestHeal.Step then
        local okH, busy = pcall(AA.RestHeal.Step, self, s, c, needHp, eating or drinking, now, needMana)
        if okH and busy then return true end
    end
    -- A potion just drunk: let it land (and its cooldown show) before the next step.
    if self._potionAt and (now - self._potionAt) >= 0 and (now - self._potionAt) < POTION_GAP then
        return true
    end
    -- 0. THE XP FOOD (rest.well_fed, Forever): no XP Well Fed reads up. It is food,
    -- so it is the meal's food half; the normal food below then waits on it.
    if s.wellFed and not eating and not drinking then
        local okW, used, row = pcall(self._eatWellFed, self, now)
        if okW and used then
            meal.food = { at = now, spell = row and row.spell, wrapper = row and row.wrapper }
            if row and row.kind == "food+drink" then meal.drink = meal.food end
            return true
        end
    end
    -- 1. A POTION, when the bar is low. Never on top of a meal.
    if c.potions and not eating and not drinking then
        if needHp and type(s.hp) == "number" and s.hp < c.hp_below
            and self:_potion(HEAL_POTION, s.hpGap, now) then
            return true
        end
        if needMana and manaReadable and s.mana < c.mana_below
            and self:_potion(MANA_POTION, s.manaGap, now) then
            return true
        end
    end
    -- 2. A BANDAGE, and never on top of a meal: its channel cancels the buff.
    if needHp and c.bandage and not eating and not drinking and Rest._bandagePays(s.hp, c)
        and Rest._aura(BANDAGED) == false then
        if self:_use(BANDAGE_KINDS, now) then
            self._bandageUntil = now + BANDAGE_SECS
            return true
        end
    end
    -- 3. FOOD, then DRINK -- not in the same breath. Eating and drinking at once
    -- is allowed on classic, but a second use landing before the first buff
    -- shows is the pattern that wasted items before; the drink waits until the
    -- Food buff reads up or SERIAL_GAP has passed (and the other way round).
    local busy = eating or drinking
    local function took(row, half, fresh)
        local m = { at = fresh and now or (now - REUSE_GAP), spell = row.spell, wrapper = row.wrapper }
        meal[half] = m
        if row.kind == "food+drink" then meal.food, meal.drink = m, m end
    end
    local function settled(m)
        if not m then return true end
        if (now - m.at) >= SERIAL_GAP then return true end
        return Rest._mealAura(m) == true
    end
    local usedNow = false
    -- Close to the target with a meal already had this rest: sit and regenerate, no
    -- second item (TOPUP_MARGIN). A first item is never held back; an unreadable bar
    -- is not "close".
    local hpClose = meal.food ~= nil and type(s.hp) == "number" and s.hp >= (c["until"] - TOPUP_MARGIN)
    local manaClose = meal.drink ~= nil and manaReadable and s.mana >= (manaTarget(c) - TOPUP_MARGIN)
    if needHp and not c.eat then
        self:_say("eat_off", "health is low but not eating: 'Eat' is off in Settings > Combat > Resting")
    elseif needHp and hpClose and not eating then
        self:_say("food_close", ("health %d%% is within %d of %d%%: regenerating, no second food item")
            :format(s.hp, TOPUP_MARGIN, c["until"]))
    elseif needHp and self:_mayUse(meal.food, now) and settled(meal.drink) then
        local row, on = self:_use(FOOD_KINDS, now)
        if row then took(row, "food", true); busy, usedNow = true, true
        elseif on then took(on, "food", false); busy = true
        else self:_say("food_none", "health is low, nothing to eat: " .. Rest._why(FOOD_KINDS, "food")) end
    elseif needHp and meal.food and not eating then
        self:_say("food_wait", ("health is low; the last food was used %.0fs ago and has ended; the next "
            .. "item waits until %ds after it"):format(now - meal.food.at, MEAL_MIN_SECS))
    end
    if needMana and not c.drink then
        -- said below by _noteNoDrink
    elseif needMana and manaClose and not drinking then
        self:_say("drink_close", ("mana %d%% is within %d of %d%%: regenerating, no second drink")
            :format(s.mana, TOPUP_MARGIN, manaTarget(c)))
    elseif needMana and not usedNow and self:_mayUse(meal.drink, now) and settled(meal.food) then
        local row, on = self:_use(DRINK_KINDS, now)
        if row then took(row, "drink", true); busy = true
        elseif on then took(on, "drink", false); busy = true
        else
            self:_say("drink_none", "mana is low, nothing to drink: " .. Rest._why(DRINK_KINDS, "drink"))
            self:_noteNoDrink("no usable drink found in the bags")
        end
    elseif needMana and not usedNow and meal.drink and not drinking then
        self:_say("drink_wait", ("mana is low; the last drink was used %.0fs ago and has ended; the next "
            .. "item waits until %ds after it"):format(now - meal.drink.at, MEAL_MIN_SECS))
    end
    -- === "LOW MANA", THEN FOOD (owner's log, 2026-10-20) ==================
    --
    --   23:27:53 [Rest] resting: low mana
    --   23:27:53 [Rest] using Tough Hunk of Bread (food)
    --   23:28:37 [Rest] done resting: topping up
    --
    -- A level 9 druid with Ice Cold Milk x10 in the bags. The code was right:
    -- the profile had rest.drink = false ("Drink (mana classes)" unticked --
    -- the profile is per character NAME, and an earlier warrior or rogue of
    -- that name had no use for it). Health under rest-until took the bread;
    -- mana, with drinking off, had nothing to take. Nothing in the log said
    -- so, and it read as "ate for mana". One line per rest now says why not.
    if needMana and not c.drink then self:_noteNoDrink("'Drink (mana classes)' is off in Settings > Combat > Resting") end
    return busy
end

-- One line per rest per reason (and again when the words change), so a
-- tester's log says what Rest decided NOT to use and why. Issue #41: the
-- character sat to rest and the log had nothing to say about it.
function Rest:_say(key, text)
    self._said = self._said or {}
    if self._said[key] == text then return end
    self._said[key] = text
    AA.Log:Info(LOG, "%s", text)
end

function Rest._why(kinds, label)
    local C = AA.Consumables
    if C and C.Why then
        local ok, t = pcall(C.Why, C, kinds, label)
        if ok and t then return t end
    end
    return "no " .. label .. " found"
end

-- Once per rest: mana is wanted and nothing will be drunk for it.
function Rest:_noteNoDrink(why)
    if self._noDrinkNoted then return end
    self._noDrinkNoted = true
    AA.Log:Info(LOG, "mana low but not drinking: %s", why)
end

-- Is a meal (food or drink) under way? For AA.CombatPotions: a potion is not
-- drunk over the top of one.
function Rest:MealOn(now)
    now = now or ((AA.Host.GetTime and AA.Host.GetTime()) or 0)
    self:_pruneMeal(now)
    local meal = self._meal
    if not meal then return false end
    return self:_mealOn(meal.food, now) or self:_mealOn(meal.drink, now)
end

-- Does a meal buff READ up right now? TRUE only on a positive read -- for
-- AA.CombatPotions, where a health line crossed is no time to wait on a
-- question (an unreadable or merely recent meal is not a block there). Old
-- records are pruned first, so this does not read an aura for ever.
function Rest:MealAuraUp(now)
    now = now or ((AA.Host.GetTime and AA.Host.GetTime()) or 0)
    self:_pruneMeal(now)
    local meal = self._meal
    if not meal then return false end
    for _, k in ipairs({ "food", "drink" }) do
        local m = meal[k]
        if m and Rest._mealAura(m) == true then return true end
    end
    return false
end

-- A meal record outlives a Stop by this long: a rest restarted mid-meal must
-- not eat a second item over the first (review, 2026-10-15).
function Rest:_pruneMeal(now)
    local meal = self._meal
    if not meal then return end
    for _, k in ipairs({ "food", "drink" }) do
        if meal[k] and (now - meal[k].at) > MEAL_KEEP then meal[k] = nil end
    end
end

function Rest:_start(why, now)
    self._resting, self._since, self._reason, self._sat = true, now, why, false
    self._gain = nil
    self._bandageUntil = nil
    self._noDrinkNoted = nil
    self._heal = nil                      -- AA.RestHeal's episode state
    -- ...and Cannibalize's: only the hold and the said-lines go; its failure count persists (decays in
    -- RestHeal.Cannibalize) so refusals stay bounded across rest episodes.
    if self._cann then self._cann.holdUntil, self._cann.said = nil, {} end
    self._said = nil
    self._form = nil                      -- _leaveForm's tries are per rest
    self:_pruneMeal(now)
    -- THE MOVERS ONLY -- never AA.HaltMovement. That list also stops
    -- QuestEngine (its ticker is only restarted when the script starts), BotMove
    -- and Interact, so a rest while questing killed questing for the session
    -- (final review, 2026-09-30, critical). Brains keep running; their moves
    -- are held by Navigation:MoveTo meanwhile.
    for _, m in ipairs({ AA.Navigation, AA.Steering, AA.ClickToMove }) do
        if m and m.Stop then pcall(m.Stop, m) end
    end
    AA.Log:Info(LOG, "resting: %s", tostring(why))
end

function Rest:Stop(why)
    if not self._resting then return end
    self._resting, self._since, self._reason, self._sat = false, nil, nil, false
    self._gain = nil
    self._justRes = false
    self._walk = nil
    -- The meal record is KEPT (see _pruneMeal); a bandage channel is not --
    -- whatever stopped the rest (an attack, a move) has broken it.
    self._bandageUntil = nil
    emote("STAND")
    AA.Log:Info(LOG, "done resting: %s", tostring(why))
    -- Replay the newest move a caller asked for while we rested -- unless the bot
    -- itself stopped, in which case nobody is waiting on it.
    local held = self._held
    self._held = nil
    if held and AA.running == true and REPLAY_ON[why] then
        C_Timer.After(0, function()
            -- Re-checked HERE: a frame later the bot may have stopped or been
            -- pulled into a fight.
            if AA.running ~= true or sb(true, UnitAffectingCombat, "player") then return end
            pcall(held.nav.MoveTo, held.nav, held.x, held.y, held.z, held.cb, held.it, held.opts)
        end)
    end
end

-- === HOLDING MOVES (called from Navigation:MoveTo) =======================
-- NOT a refusal: a refused MoveTo fires its callback synchronously and callers
-- penalise it (gatherer burns its node strikes, looting backs off corpses,
-- fishing abandons chests, vendor runs start a 300 s cooldown -- see the plan's
-- MoveTo caller audit). A held move is "accepted" and simply starts later.
function Rest:ShouldHold(opts)
    -- WALKING OUT OF AGGRO RANGE BEFORE A REST (see _walkOut) holds other
    -- travel exactly as the rest it leads to does -- or whoever asked for the
    -- next quest step would re-route over the top of it. Our own walk carries
    -- opts.rest; a combat move ends the walk and goes straight through.
    --
    -- THE HOLD EXPIRES ON ITS OWN EVIDENCE (review, 2026-10-08, CRITICAL). It
    -- used to last until somebody marked the walk done, and the only somebodies
    -- were _walkOut's next call and a combat move. LeaveRings is called by the
    -- quest engine while health is under its pull gate; when regeneration
    -- crossed the gate mid-walk nobody called again, the walk was never marked,
    -- and every later MoveTo was swallowed here for good. So: a walk whose
    -- route is no longer running, or that is past WALK_MAX, holds nothing.
    local w = self._walk
    if w and not w.done and not self._resting then
        if type(opts) == "table" and opts.rest then return false end
        if type(opts) == "table" and opts.owner == "combat" then
            w.done = true
            return false
        end
        if self:_walkOver(w) then
            w.done = true
            -- THIS move goes through, and it is NEWER than anything we were
            -- holding (review R1, 2026-10-07): the held one must not be
            -- replayed over the top of it a tick later.
            self._held = nil
            return false
        end
        return true
    end
    if not self._resting then
        -- REST FIRST (see RequestFirst): the asker wants the rest BEFORE
        -- anything else walks the character anywhere. Not a combat move, not
        -- our own walk out of the rings, and never with a fight on.
        if self._firstAt then
            if type(opts) == "table" and opts.rest then return false end
            if type(opts) == "table" and opts.owner == "combat" then
                self._firstAt = nil
                return false
            end
            return self:_firstLive()
        end
        return false
    end
    if type(opts) == "table" and opts.owner == "combat" then
        self:Stop("combat move")
        return false
    end
    return true
end

function Rest:HoldMove(nav, x, y, z, cb, it, opts)
    self._held = { nav = nav, x = x, y = y, z = z, cb = cb, it = it, opts = opts }
end

function Rest:IsResting() return self._resting end
function Rest:Reason() return self._reason end
function Rest:AfterResurrect()
    self._justRes = true
    -- The pull floor, kept apart from _justRes: Stop() clears _justRes, so a
    -- rest ended by a passing mob used to be the end of it (see PullFloor).
    self._resGate, self._resGateAt, self._gateWhy = true, nil, "res"
end

-- The same floor, raised by something other than a death -- a retreat that got
-- away at a quarter health (aa/systems/fleeing.lua). Not subject to the "rest
-- after resurrect" setting: that box is about deaths.
function Rest:RaisePullFloor(why)
    self._resGate, self._resGateAt, self._gateWhy = true, nil, why or "asked"
end

-- === A REST SOMEBODY ELSE WANTS ==========================================
--
-- "Rest now, if you can": makes decide() start a rest whenever health or mana
-- is under rest-until, although above rest-below. A request is a statement
-- about NOW -- the asker renews it every tick it still means it, and one that
-- is not renewed for REQUEST_TTL starts nothing. Every other rule of a rest
-- still applies (never in combat, loot first, the max-time cap and cooldown).
local REQUEST_TTL = 3
local function clock() return (AA.Host.GetTime and AA.Host.GetTime()) or 0 end
function Rest:Request(reason)
    self._request = { why = reason or "requested", at = clock() }
end

-- === REST FIRST: BEFORE LOOTING, BEFORE ANYTHING WALKS US ANYWHERE ========
--
-- Owner's log, 2026-10-09 00:18, a level 18 warrior, and "im also seeing the
-- bot not rest after dying and re-spawning":
--
--   00:18:27 [Recovery]    Alive again -- recovery complete.     (50 % health)
--   00:18:28 [QuestEngine] loot: Looting:HasWork() -- standing down for it
--   00:18:28 [Navigation]  route crosses 1 aggro ring(s) -- no way round
--   00:18:31 defend: Stormscale Sorceress at 5yd (hp 49%) -> dead 00:18:56
--
-- "Loot first, then eat" (decide) is right for a healthy character. For a hurt
-- one it walked a half-health warrior to a corpse inside a hostile's ring a
-- second after it stood up. AA.Looting drives ITSELF -- its own 10 Hz ticker
-- and its own Navigation:MoveTo -- so the quest engine "not standing down"
-- for it stops nothing; what stops it is the one gate every walk goes
-- through, ShouldHold.
--
-- So this is Request plus two things, for as long as the asker keeps asking:
--   * decide() does not wait for looting before the rest starts;
--   * ShouldHold holds every move that is not a combat move or our own walk
--     out of the rings -- held, not refused, exactly as during a rest. Looting
--     sees its route never start, lets the corpse go WITHOUT a backoff
--     (looting.lua, "DID SOMETHING ELSE TAKE THE ROUTE?") and looks again; once
--     the rest is under way it holds new corpses itself.
--
-- NEVER IN A FIGHT: an attacker counted, or the combat flag with the count
-- unknown, holds nothing -- the same reading the quest engine's pull gate and
-- looting use. The flag alone, with nobody counted, is the few seconds after a
-- kill and IS held.
--
-- BOUNDED BY THE ASKER. FIRST_TTL after the last call it holds nothing, and a
-- move held meanwhile is replayed by _tick like any other. The quest engine
-- renews it every tick (0.4 s) and gives up after 45 s without a rest.
local FIRST_TTL = 1.5
function Rest:RequestFirst(reason)
    self:Request(reason)
    self._request.first = true
    self._firstAt = clock()
end

function Rest:_firstLive()
    local at = self._firstAt
    if not at then return false end
    if (clock() - at) > FIRST_TTL then
        self._firstAt = nil
        return false
    end
    local n
    pcall(function()
        if AA.Threat and AA.Threat.AttackerCount then n = AA.Threat:AttackerCount() end
    end)
    if type(n) == "number" then return n <= 0 end
    -- Count unknown: the flag decides, and an unreadable flag is a fight.
    return not sb(true, UnitAffectingCombat, "player")
end

-- === AFTER A DEATH: NO NEW PULL UNTIL THE REST TARGET ====================
--
-- Owner's log, 2026-10-06 21:36: `resting: after resurrect`, two seconds later
-- `done resting: threatened`, and in the same second the quest engine opened
-- on a mob at half health -- dead again 70 s later. The after-resurrect rest
-- is one attempt; this is the standing rule behind it. It answers rest-until
-- from a resurrect until a tick reads health (and mana, where there is a bar)
-- at that target, and nil otherwise. RES_GATE_MAX bounds it: a character that
-- cannot get there must not be held for ever.
local RES_GATE_MAX = 300
function Rest:PullFloor()
    if not self._resGate then return nil end
    local c = Rest._cfg()
    if not c.enabled then return nil end
    if self._gateWhy == "res" and not c.after_res then return nil end
    return c["until"]
end
-- === REST OUTSIDE THE RINGS ==============================================
--
-- Owner, 2026-10-06 (keep-the-bot-alive work). The rest that follows a fight
-- happens where the fight ended, and in a camp that is inside the aggro range
-- of whatever wanders by next -- the log of death 2 that night: `resting:
-- after resurrect`, `done resting: threatened` two seconds later.
--
-- So BEFORE A REST STARTS, if we stand inside the ring of a mob that is not
-- already in the fight, walk to the nearest clear spot within WALK_REACH yd
-- first: back along the ground we came in over (AA.Recovery's trail), else a
-- ring of candidates round us. AA.Aggro.ClearSpot chooses -- the same function
-- the ghost stands up by and a retreat runs by. No clear spot: rest here, which
-- is what happened before.
--
-- IT LIVES HERE, NOT IN THE QUEST ENGINE'S PULL GATE, because under rest-below
-- this module starts the rest itself, a quarter of a second after the fight
-- ends -- before the gate is ever reached. Every rest start goes through it.
--
-- ONE WALK PER REST EPISODE, bounded at WALK_MAX seconds: a route that never
-- arrives must not hold the meal off. A rest already under way is never walked
-- out of (standing up throws the food away). Classic-era flavours only -- the
-- ring radii are classic's rules. rest.leave_rings (default on) turns it off.
--
-- Returns true while the walk owns the tick.
-- How long the character must have stood still before a rest may start.
local STILL_SECS  = 0.5
local WALK_REACH  = 40
local WALK_MAX    = 15
local WALK_PAD    = 3     -- yd past a ring's edge
local WALK_ARRIVE = 3

-- === GRIND BLACKLIST ZONES (2026-11-11) ==================================
--
-- docs/superpowers/specs/2026-11-11-grind-blacklist-zones-design.md: resting is
-- done after leaving a blacklist circle, never inside one. _walkOut treats the
-- running grind's circles (AA.GrindMode:BlacklistCircles, nil outside a grind)
-- like aggro rings to leave -- whatever rest.leave_rings says, that switch is
-- about mobs -- and _blackHold keeps a rest from STARTING inside one for at
-- most BLACK_WAIT s (the quest engine's break-off rung walks us out), then rests
-- anyway with a line: a circle with no way out must not wedge a hurt character.
-- No grind / no circles: both answer nil / false and nothing changes.
Rest.BLACK_WAIT = 20

-- The circle the player stands in (pad 0, 2D + height gate) or nil. An
-- unreadable position is nil: no hold on a question.
function Rest._inBlack()
    local GM = AA.GrindMode
    if not (type(GM) == "table" and GM.CircleAt) then return nil end
    local px, py, pz
    pcall(function() px, py, pz = Host.ObjectPosition("player") end)
    if not (type(px) == "number" and type(py) == "number") then return nil end
    local okC, c = pcall(GM.CircleAt, GM, px, py, tonumber(pz))
    return (okC and type(c) == "table") and c or nil
end

-- The circles at our height as ClearSpot rings { x, y, z, r + WALK_ARRIVE + 1 }, or
-- nil. Grown by more than the walk's arrive radius: a walk that stops anywhere
-- within WALK_ARRIVE of the spot is strictly outside the circle.
function Rest._blackRings(pz)
    local GM = AA.GrindMode
    if not (type(GM) == "table" and GM.BlacklistCircles) then return nil end
    local okC, circles = pcall(GM.BlacklistCircles, GM)
    if not (okC and type(circles) == "table") then return nil end
    local gate = (AA.GrindLogic and tonumber(AA.GrindLogic.CIRCLE_Z)) or 15
    local out = {}
    for i = 1, #circles do
        local c = circles[i]
        local x, y, r = c and tonumber(c.x), c and tonumber(c.y), c and tonumber(c.r)
        if x and y and r then
            local cz = tonumber(c.z)
            if not (cz and type(pz) == "number") or math.abs(pz - cz) <= gate then
                out[#out + 1] = { x = x, y = y, z = cz, r = r + WALK_ARRIVE + 1 }
            end
        end
    end
    return (#out > 0) and out or nil
end

-- TRUE = do not start the rest yet (inside a circle, under BLACK_WAIT).
function Rest:_blackHold(now)
    if not Rest._inBlack() then self._blackSince = nil; return false end
    self._blackSince = self._blackSince or now
    if (now - self._blackSince) <= Rest.BLACK_WAIT then return true end
    if not self._blackSaid then
        self._blackSaid = true
        AA.Log:Info(LOG, "still inside a grind blacklist zone after %ds with no way out -- resting here.",
            Rest.BLACK_WAIT)
    end
    return false
end

-- Has this walk ended, whoever is or is not watching it?
function Rest:_walkOver(w)
    if (clock() - (w.at or 0)) > WALK_MAX then return true end
    local Nav = AA.Navigation
    local moving = false
    pcall(function() moving = Nav and Nav.IsNavigating and Nav:IsNavigating() and true or false end)
    return not moving
end

-- Start the newest move that was held, a frame later -- unless the bot has
-- stopped or a fight has begun meanwhile. (Stop's own replay, for a hold that
-- ended WITHOUT a rest: a walk out of the rings after which no rest was wanted.)
function Rest:_replayHeld()
    local held = self._held
    self._held = nil
    if not held or AA.running ~= true then return end
    C_Timer.After(0, function()
        if AA.running ~= true or sb(true, UnitAffectingCombat, "player") then return end
        pcall(held.nav.MoveTo, held.nav, held.x, held.y, held.z, held.cb, held.it, held.opts)
    end)
end

function Rest:_walkOut(now, c)
    local Nav = AA.Navigation
    local w = self._walk
    if w then
        if w.done then return false end
        local px, py
        pcall(function() px, py = Host.ObjectPosition("player") end)
        local arrived = false
        if type(px) == "number" and type(py) == "number" then
            local dx, dy = px - w.x, py - w.y
            arrived = (dx * dx + dy * dy) <= WALK_ARRIVE * WALK_ARRIVE
        end
        local moving = false
        pcall(function() moving = Nav and Nav.IsNavigating and Nav:IsNavigating() and true or false end)
        if arrived or not moving or (now - w.at) > WALK_MAX then
            w.done = true
            if moving and not arrived and Nav and Nav.Stop then pcall(Nav.Stop, Nav) end
            return false
        end
        return true
    end

    -- Decided once per episode, whatever the answer.
    w = { done = true, at = now }
    self._walk = w
    -- rest.leave_rings is about mobs' rings; a grind blacklist zone is left either way.
    local ringsOn = not (c and c.leave_rings == false)
    local inBlack = Rest._inBlack()
    if not ringsOn and not inBlack then return false end
    local Fl = AA.Flavour
    if Fl and Fl.IsClassic then
        local okC, classic = pcall(Fl.IsClassic, Fl)
        if not (okC and classic) then return false end
    end
    local Aggro = AA.Aggro
    if not (Aggro and Aggro.Rings and Aggro.Overlaps and Aggro.ClearSpot and Nav and Nav.MoveTo) then
        return false
    end
    local px, py, pz
    pcall(function() px, py, pz = Host.ObjectPosition("player") end)
    if not (type(px) == "number" and type(py) == "number") then return false end
    local rings = {}
    if ringsOn then
        local okR, rr = pcall(Aggro.Rings, Aggro, WALK_REACH + 50)
        if okR and type(rr) == "table" then rings = rr
        elseif not inBlack then return false end
    end
    local set
    pcall(function() set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet() or nil end)
    local foreign = {}
    for i = 1, #rings do
        local g = rings[i]
        if type(g.x) == "number" and type(g.y) == "number" and type(g.r) == "number"
            and not (type(set) == "table" and g.guid ~= nil and set[g.guid]) then
            foreign[#foreign + 1] = { x = g.x, y = g.y, r = g.r + WALK_PAD }
        end
    end
    if #Aggro.Overlaps(px, py, foreign) == 0 and not inBlack then return false end
    -- The spot is clear of the grind's blacklist circles too (at our height).
    local blackR = Rest._blackRings(pz)
    if blackR then
        for i = 1, #blackR do foreign[#foreign + 1] = blackR[i] end
    end
    local trail
    pcall(function() if AA.Recovery and AA.Recovery.Trail then trail = AA.Recovery:Trail() end end)
    local spot = Aggro.ClearSpot({
        cx = px, cy = py, z = pz, reach = WALK_REACH, rings = foreign, trail = trail,
        accept = function(x, y)
            if AA.MapTravel and AA.MapTravel.GroundZNear and pz then
                local z = AA.MapTravel.GroundZNear(x, y, pz)
                if type(z) == "number" then return z end
            end
            return true
        end,
    })
    -- Deep inside a big blacklist circle (no clear spot within WALK_REACH): the
    -- nearest ground outside it, by the same strictly-outside margin.
    if not spot and inBlack and blackR and AA.GrindLogic and AA.GrindLogic.NearestOutside then
        local okN, ox, oy = pcall(AA.GrindLogic.NearestOutside, blackR, px, py, pz)
        if okN and type(ox) == "number" and type(oy) == "number" and (ox ~= px or oy ~= py) then
            local oz = pz
            pcall(function()
                if AA.MapTravel and AA.MapTravel.GroundZNear and pz then
                    local z = AA.MapTravel.GroundZNear(ox, oy, pz)
                    if type(z) == "number" then oz = z end
                end
            end)
            spot = { x = ox, y = oy, z = oz, from = "edge" }
        end
    end
    if not spot then
        AA.Log:Debug(LOG, "inside %s and no clear spot within %dyd, resting here.",
            inBlack and "a grind blacklist zone" or "a mob's aggro range", WALK_REACH)
        return false
    end
    w.done, w.x, w.y, w.z = false, spot.x, spot.y, spot.z
    AA.Log:Debug(LOG, "moving %.0fyd out of %s before resting (%s).",
        ((px - spot.x) ^ 2 + (py - spot.y) ^ 2) ^ 0.5,
        inBlack and "a grind blacklist zone" or "aggro range",
        spot.from == "trail" and "back the way we came" or "nearest clear ground")
    Nav:MoveTo(spot.x, spot.y, spot.z, function() end, nil, { owner = "travel", rest = true })
    return true
end

-- Walk out of aggro range NOW, without waiting for a rest to be able to start.
-- Owner, 2026-10-07: "its killed something and went down to 30%HP, then attacked
-- something else close by" -- a rest cannot start while the combat flag lingers
-- after a kill, and for those seconds the character stood hurt inside the next
-- mob's ring. The quest engine calls this straight after loot when health is
-- under its pull gate and nobody is on us. Same walk, same state as _walkOut:
-- the rest that follows finds the walk done and starts where we arrived.
-- TRUE while walking. Never out of a rest under way.
function Rest:LeaveRings()
    if self._resting then return false end
    local okW, walking = pcall(self._walkOut, self, clock(), Rest._cfg())
    return (okW and walking) and true or false
end

function Rest:_tick(now)
    -- Arena and BGs included: sitting down stops every mover, and a combat drop
    -- mid-round is not time to eat.
    local inPvp = AA.InPvpInstance and AA.InPvpInstance()
    if AA.running ~= true or inPvp then
        if self._resting then self:Stop(inPvp and "pvp" or "bot stopped") end
        -- A walk out of the rings is not a rest, so Stop above did not see it.
        -- A stopped bot walks nowhere and holds nothing; a move held for it is
        -- DROPPED, as Stop drops one -- nobody is waiting on it.
        self._walk, self._held = nil, nil
        return
    end
    -- A Feign Death hold (AA.Feign): combat dropped but the mob lives on the pet.
    -- No meal, no sit, no walk until it is over. Unset = no effect.
    do
        local Fg = AA.Feign
        if type(Fg) == "table" and Fg.Active then
            local okG, fz = pcall(Fg.Active, Fg)
            if okG and fz then return end
        end
    end
    local c = Rest._cfg()
    local s = Rest._snapshot()
    -- Rest's own state, not the world's: set here so a swapped snapshot seam
    -- cannot lose it.
    s.justRes = self._justRes
    -- XP food buff (rest.well_fed, Forever only): s.wellFed / s.wellFedMeal.
    do
        local okW, errW = pcall(self._wellFedWant, self, s, c, now)
        if not okW then s.wellFed, s.wellFedMeal = false, false
            AA.Log:Debug(LOG, "well fed check failed: %s", tostring(errW)) end
    end
    do
        local rq = self._request
        if rq and (now - (rq.at or now)) > REQUEST_TTL then rq = nil; self._request = nil end
        s.requested = rq and rq.why or nil
        s.first = (rq and rq.first) and true or false
    end
    -- A move held for a rest-first request waits for the asker, not for us:
    -- replaying it below would start the very walk the request is holding.
    local firstLive = self:_firstLive()
    -- The pull floor comes down on what the world reads, not on what decide()
    -- chooses: it must clear with resting disabled or cooling down too.
    if self._resGate then
        self._resGateAt = self._resGateAt or now
        local target = c["until"]
        local hpOk = type(s.hp) == "number" and s.hp >= target
        local manaOk = not (s.hasMana and type(s.mana) == "number") or s.mana >= manaTarget(c)
        if (hpOk and manaOk) or (now - self._resGateAt) > RES_GATE_MAX then
            self._resGate, self._resGateAt = nil, nil
        end
    end
    -- === NO CAP ON A REST THAT IS WORKING ==================================
    --
    -- Owner, 2026-10-13: "can we not cap rest time.. just do it till we are at
    -- minimum of 90% health". rest.max_secs used to end every rest 45 s after
    -- it began, however it was going -- a character with no food sat for 45 s,
    -- stood up short of the target, and was sat down again half a minute later.
    --
    -- So a rest now runs until rest-until. rest.max_secs is how long it may go
    -- WITHOUT EITHER BAR RISING (by GAIN_PCT over the best it has read): the
    -- one rest that must still end by itself is the one that is not working --
    -- a bar that cannot be read right, a debuff that stops regeneration.
    if self._resting then
        local g = self._gain
        if not g then g = { at = self._since or now }; self._gain = g end
        local bars = { hp = s.hp, mana = s.hasMana and s.mana or nil }
        for k, v in pairs(bars) do
            if type(v) == "number" then
                if g[k] == nil then g[k] = v
                elseif v >= g[k] + GAIN_PCT then g[k], g.at = v, now end
            end
        end
    end
    if self._resting and not s.wellFedMeal
        and (now - ((self._gain and self._gain.at) or self._since or now)) >= c.max_secs then
        -- Issue #60: the line said "health 100%" for a rest that was for MANA.
        -- Name the bars that were under the target (the ones the rest was for).
        local tgt, bars = c["until"], {}
        if type(s.hp) == "number" and s.hp < tgt then bars[#bars + 1] = ("health %d%%"):format(s.hp) end
        if s.hasMana and type(s.mana) == "number" and s.mana < manaTarget(c) then bars[#bars + 1] = ("mana %d%%"):format(s.mana) end
        if #bars == 0 then bars[1] = type(s.hp) == "number" and ("health %d%%"):format(s.hp) or "health ?" end
        -- Each give-up in a row doubles the cooldown (30, 60, 120, ... to 300 s):
        -- a mana rest that cannot gain (Drink off, nothing to drink) came straight
        -- back every 30 s. Reset when a rest is no longer wanted ("fine").
        self._giveUps = (self._giveUps or 0) + 1
        local cool = math.min(GIVE_UP_COOLDOWN * 2 ^ (self._giveUps - 1), GIVE_UP_COOLDOWN_MAX)
        AA.Log:Info(LOG, "nothing gained in %ds of resting (%s), standing up for %ds.",
            c.max_secs, table.concat(bars, ", "), cool)
        self:Stop("max rest time") ; self._justRes = false
        -- The cap is a cap: without this the next tick, 0.25 s later, restarts
        -- the rest whenever we are still low (a slow-regen caster rests forever).
        self._coolUntil = now + cool
        return
    end
    if not self._resting and self._coolUntil and now < self._coolUntil then
        -- NO REST CAN START, BUT A WALK CAN STILL END (review R2, 2026-10-07).
        -- This return used to sit above everything that notices a finished
        -- walk, so a move held for a walk out of the rings (LeaveRings works
        -- under the cooldown too) waited for the cooldown to run out and was
        -- replayed up to 30 s stale. Same rule as the no-rest branch below: a
        -- walk that is over holds nothing, its move is replayed -- not into a
        -- fight. The walk record itself is kept: one walk per episode.
        local wk = self._walk
        if wk and not wk.done and self:_walkOver(wk) then wk.done = true end
        if (wk == nil or wk.done) and self._held and not firstLive then
            if s.dead or (s.engaged or 0) > 0 or (s.onPet or 0) > 0 then
                self._held = nil
            else
                self:_replayHeld()
            end
        end
        return
    end
    -- The loot-first wait is BOUNDED (see decide). Timed from the first tick
    -- loot was seen while we were not resting; once it has run its course the
    -- flag is dropped for this decision, and the clock resets when the loot is
    -- gone or a rest starts, so the next pile gets a fresh wait.
    if (s.loot or s.lootActing) and not self._resting then
        self._lootWaitAt = self._lootWaitAt or now
        if (now - self._lootWaitAt) >= LOOT_FIRST_SECS then s.loot, s.lootActing = false, false end
    else
        self._lootWaitAt = nil
    end
    -- A meal of ours still running keeps a rest under way sat (see decide, issue #114).
    if self._resting and self._meal then
        s.mealOn = (self:_mealOn(self._meal.food, now) or self:_mealOn(self._meal.drink, now)) and true or false
        -- ...and for MEAL_HOLD s after either was used, however full the bars are (see decide).
        local f, d = self._meal.food, self._meal.drink
        s.mealHold = ((f and (now - f.at) < MEAL_HOLD) or (d and (now - d.at) < MEAL_HOLD)) and true or false
    end
    local want, needHp, needMana, why = Rest.decide(s, c, self._resting)
    if not want then
        -- A rest that reached its target (or nothing is low) ends the back-off.
        if why == "fine" or (self._resting and why == "topping up") then self._giveUps = nil end
        if self._resting then self:Stop(why) end
        if why == "fine" then self._justRes = false end
        self._blackSince, self._blackSaid = nil, nil   -- _blackHold's bound is per episode
        -- No rest is wanted, so no rest episode: the next one looks again at
        -- where it is standing. EXCEPT a walk still in flight with nothing on
        -- us: that is the lingering combat flag (decide() calls it
        -- "threatened" on s.combat alone), and LeaveRings may be walking us
        -- out under it. Forgetting that walk here would re-decide and re-issue
        -- the route on every tick. A real fight -- something counted on us or
        -- the pet -- does end the episode.
        local wk = self._walk
        local fight = s.dead or (s.engaged or 0) > 0 or (s.onPet or 0) > 0
        -- ...and a walk whose route has ended, or that is past its bound, is
        -- over whether or not anyone called _walkOut to notice (review,
        -- 2026-10-08: the quest engine stops asking once health is back).
        if wk and not wk.done and self:_walkOver(wk) then wk.done = true end
        if not (wk and not wk.done and not fight) then self._walk = nil end
        -- The hold is over and no rest followed it: whatever was held is
        -- REPLAYED (not into a fight). Holding is a promise to start the move
        -- later; a rest keeps that promise in Stop, this keeps it here.
        if self._walk == nil and self._held and not firstLive then
            if fight then self._held = nil else self:_replayHeld() end
        end
        return
    end
    if not self._resting then
        if self:_walkOut(now, c) then return end
        -- Never inside a grind blacklist zone (bounded: see _blackHold).
        if self:_blackHold(now) then return end
        -- === NO MEAL UNTIL WE ARE STANDING STILL (2026-10-14) =============
        --
        -- Owner: "ive seen it twice now.. a jump before we rest, wasting food".
        -- Measured in the log the same evening: combat dropped at 22:50:04
        -- while Fleeing was still running the character to an innkeeper; the
        -- rest started that tick and ate a Red-speckled Mushroom, the flee's
        -- next route moved us a second later ("done resting: combat move"),
        -- and the rest ate another, and a third -- Fleeing only declared
        -- itself over at 22:50:06. A rest now STARTS only once there is no
        -- speed, no fall and no flee, and -- when one WAS seen -- not for
        -- STILL_SECS after it; until then it waits, eating nothing. A character
        -- that was standing still all along rests at once, as before.
        if s.moving or s.falling or s.fleeing then
            self._movedAt = now
            return
        end
        if self._movedAt and (now - self._movedAt) < STILL_SECS then return end
        self._movedAt = nil
        self:_start(why, now)
        -- What the bars read as the rest begins: the gain clock's first mark.
        self._gain = { at = now, hp = type(s.hp) == "number" and s.hp or nil,
                       mana = (s.hasMana and type(s.mana) == "number") and s.mana or nil }
    end
    -- Bandage first, then food and drink -- see "ONE MEAL, IN ORDER" above.
    local acted = self:_consume(s, c, needHp, needMana, now)
    if not acted and not self._sat then
        self._sat = true
        emote("SIT")
    end
end

function Rest:Init()
    if self._ticker then return end
    if AA.Events and AA.Events.On then
        AA.Events:On("RECOVERY_COMPLETE", function() Rest:AfterResurrect() end)
    end
    self._ticker = C_Timer.NewTicker(TICK, function()
        local ok, err = pcall(function() Rest:_tick(GetTime()) end)
        if not ok then AA.Log:Error(LOG, "tick error: %s", tostring(err)) end
    end)
end

AA.Rest = Rest

-- === THE MAIN WINDOW'S STATUS WORD ======================================
--
-- aa/systems/state.lua (AA.State) had no provider for a rest, so a character
-- eating after a resurrect read IDLE in the main window's status bar while
-- the Quest Sequence window said REST (audit, 2026-10-09). Registered HERE --
-- state.lua's own convention, and state.lua ships in the loader, which an
-- engine ship does not deliver.
--
-- 75: under FIGHT (80) -- attacked mid-meal is a fight, and the rest ends on
-- the next tick anyway -- and over LOOT (70), GATHER, SELL, TRAVEL and MOVE,
-- each of which can still be "true" of a system that is merely waiting for
-- the meal to end. READ-ONLY: the detail is the reason the rest started with.
if AA.State and AA.State.Register then
    AA.State:Register("REST", 75, function()
        if not Rest:IsResting() then return nil end
        local why = Rest:Reason()
        return (type(why) == "string" and why ~= "") and why or true
    end)
end

return Rest
