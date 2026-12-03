-- aa/systems/trinket_assist.lua
-- PvP trinket on CC while someone is dying -- for ALL healer specs.
--
-- Owner 2026-08-17: "if i am stunned / cc'd and a team member OR MYSELF is at
-- 40% HP, we use our trinket (ItemID: 255616)".
--
-- === WHY THIS IS A HOST SYSTEM AND NOT A ROTATION EDIT ===================
--
-- The owner asked for it across ALL healer rotations. There are five healer
-- specs and each rotation is a separate vendored bundle that tools/
-- vendor_rotation.py regenerates wholesale -- so doing this per rotation means
-- five copies, five chances to drift, and all five silently deleted by the next
-- capture. One host system in aa/systems/ covers every spec and survives.
--
-- === THE TRINKET LOGIC ALREADY EXISTS -- THIS IS ONLY A TRIGGER ===========
--
-- AA.SafeTrinket (aa/ported/cmds/trinket.lua) already does the hard part: it
-- holds when there is no CC, prefers the Human/Undead racial where that is the
-- better answer, and walks a list of 30+ medallions -- including the owner's
-- 255616 Galactic Gladiator's Medallion -- gated on IsEquippedItem and
-- IsUsableItem, so equipped-ness and cooldown are handled. It was only ever
-- called from the BG bot (bg-bot.lua:652), never in arena.
--
-- So this file adds NO trinket logic. It decides WHEN to ask.
--
-- === WHY THE HP GATE MATTERS ==============================================
--
-- Trinketing the first stun of a match wastes a 2-minute cooldown on a stun that
-- was not going to kill anyone -- and leaves you with nothing for the stun that
-- is. The owner's condition is the right one: break CC when someone is actually
-- dying. Self OR ally, because a healer stunned while at 35% is the case where
-- trinketing saves their own life.
local Host, AA = ...

local Trinket = { name = "TrinketAssist" }

-- Key namespace is the FEATURE, not the panel. Owner moved this control from
-- Safety to Combat on 2026-08-17; keys named "safety.trinket_*" would have made
-- that a rename, and a stale key means a setting the user changes that the bot
-- never reads. "trinket.*" survives any future reshuffle.
local CFG = "trinket."
local TICK_SECONDS = 0.25   -- CC windows are short; 4Hz is responsive enough

-- Healer specs only, per the owner's scope. Read through BotMove's archetype
-- classifier so it agrees with the movement brains rather than keeping a second
-- opinion (and so a spec added there is picked up here for free).
local function isHealer()
    local a
    pcall(function() a = AA.BotMove and AA.BotMove:Archetype() end)
    return a == "HEALER"
end

local function enabled()
    if not (AA.Config and AA.Config:Get(CFG .. "enabled", true)) then return false end
    return true
end

local function hpFloor()
    local v = tonumber(AA.Config and AA.Config:Get(CFG .. "hp", 40))
    if not v or v <= 0 then return 40 end
    return v
end

-- Are WE in a state the trinket would actually clear? SafeTrinket holds on its
-- own when there is no CC, but asking it 4x a second regardless would spam its
-- alert path, so the cheap check happens here first.
local function selfControlled()
    local LN = AA.Engine
    local p = LN and LN.player
    if not p then return true end
    local bad = false
    -- Engine unit fields can be SECRET under taint, so the truthiness test goes
    -- INSIDE the pcall -- reading one out is not enough (see the
    -- midnight-secret-value rule).
    pcall(function()
        bad = (p.cc or p.stunned or p.silenced or p.disarm
               or (p.hasControl == false)) and true or false
    end)
    return not bad
end

-- === THE WHITELIST FALLBACK ==============================================
--
-- Measured live 2026-08-25, owner in a Solo Shuffle, trinket never firing while
-- the log said "trinket requested" 20 times in one match:
--
--   slot 13  270556  Venomous Aspirant's Medallion         use 336126
--   slot 14  270559  Venomous Aspirant's Badge of Ferocity use 345228
--
-- SafeTrinket walks a HARDCODED list of 33 item IDs gated on IsEquippedItem.
-- 270556 is not one of them, so the loop matched nothing and returned false --
-- correctly, for what it was written to do. That list ends at the Galactic
-- season; every season since has been invisible to it, and every season after
-- this one will be too.
--
-- So we do NOT extend the list -- a list is what broke. The medallion is
-- identified by its USE SPELL instead: every PvP medallion since Shadowlands
-- casts 336126 "Gladiator's Medallion" regardless of season, item ID or rank.
-- That is one number that stays true instead of ~4 new item IDs per season.
--
-- It also gets the discrimination right for free. The Badge in slot 14 is a
-- damage cooldown (345228 "Gladiator's Badge"), NOT a CC break -- an item-ID
-- list has to know to leave it out; matching the use spell simply never sees
-- it. Burning the Badge to break a stun would be worse than doing nothing.
--
-- 336126 is MEASURED off the owner's equipped item, not looked up. No legacy
-- id is guessed alongside it: SafeTrinket still runs FIRST and keeps its 33
-- older medallions and both racials working, so this is purely additive.
local MEDALLION_USE_SPELL = 336126   -- "Gladiator's Medallion"
local TRINKET_SLOTS = { 13, 14 }

-- The equipped item whose on-use is the medallion effect, or nil.
local function findMedallion()
    for _, slot in ipairs(TRINKET_SLOTS) do
        local id, name, spellId, usable
        pcall(function()
            id = GetInventoryItemID and GetInventoryItemID("player", slot)
            id = (AA.Unwrap and AA.Unwrap(id)) or id
            if type(id) ~= "number" then id = nil return end

            local getSpell = C_Item and C_Item.GetItemSpell
            if getSpell then
                local n, s = getSpell(id)
                name, spellId = n, s
            end
            -- Some builds hand back (name, id); others (id) alone. Take
            -- whichever of the two is the number.
            if type(name) == "number" and type(spellId) ~= "number" then
                spellId = name
            end

            local isUsable = (AA.Engine and AA.Engine.dep and AA.Engine.dep.IsUsableItem)
                             or (C_Item and C_Item.IsUsableItem)
            usable = isUsable and isUsable(id) and true or false
        end)

        if spellId == MEDALLION_USE_SPELL then
            -- Resolve the NAME separately: UseItemByName wants it, and a nil
            -- from an uncached item is a "try again next tick", not a failure.
            local itemName
            pcall(function()
                local gi = C_Item and C_Item.GetItemInfo
                itemName = gi and gi(id)
            end)
            return id, itemName, usable
        end
    end
    return nil
end

-- Fire the equipped medallion. Returns true only if the use was actually issued.
local function useMedallion()
    local id, itemName, usable = findMedallion()
    if not id then return false, "no medallion equipped" end
    if not usable then return false, "medallion on cooldown or unusable" end
    if type(itemName) ~= "string" or itemName == "" then
        return false, "item name not cached yet"
    end

    -- *** PROTECTED. *** UseItemByName off the engine's protected table, the
    -- same call the vendored SafeTrinket makes. A bare global here is an
    -- ADDON_ACTION_FORBIDDEN, not a trinket.
    local P = AA.Engine and AA.Engine.protected
    if not (P and type(P.UseItemByName) == "function") then
        return false, "AA.Engine.protected.UseItemByName absent"
    end

    -- IsUsableItem ignores cooldowns, so `usable` above is true for the whole
    -- 2-minute lockout. Measured 2026-10-26: one real use at 01:28:17, then
    -- "trinket USED" logged every second at 01:28:36/38/39 against a medallion
    -- that was on cooldown. Ask the cooldown itself (laundered -- it can be
    -- secret), and only claim USED when the call actually started one.
    local function onCooldown()
        local busy = false
        pcall(function()
            local gc = C_Item and C_Item.GetItemCooldown
            if not gc then return end
            local start, dur = gc(id)
            start = AA.UnwrapNum and AA.UnwrapNum(start) or start
            dur = AA.UnwrapNum and AA.UnwrapNum(dur) or dur
            -- > 1.5 s so the shared GCD does not read as the medallion's own.
            busy = (start or 0) > 0 and (dur or 0) > 1.5
        end)
        return busy
    end
    if onCooldown() then return false, "medallion on cooldown" end

    local ok = pcall(function() P.UseItemByName(tostring(itemName)) end)
    if not ok then return false, "UseItemByName threw" end
    -- A refused protected call still pcalls ok=true (engine_host.lua), so the
    -- cooldown starting is the only proof the use went off. Checked half a
    -- second later: the cooldown can land a frame or a server round trip after
    -- the request, so an immediate read would call a real use a failure.
    if C_Timer and C_Timer.After then
        C_Timer.After(0.5, function()
            if onCooldown() then
                AA.Log:Debug("TrinketAssist", "medallion confirmed: cooldown started")
            else
                AA.Log:Warn("TrinketAssist",
                    "medallion use issued but its cooldown never started, so it did not go off")
            end
        end)
    end
    return true, itemName .. ", verifying"
end

-- Lowest health across the player and living party members, as a percentage.
local function lowestHp()
    local low = 100
    local function consider(tok)
        local ok, hp = pcall(function()
            if not (UnitExists and UnitExists(tok)) then return nil end
            if UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok) then return nil end
            local cur = AA.UnwrapNum and AA.UnwrapNum(UnitHealth(tok))
            local max = AA.UnwrapNum and AA.UnwrapNum(UnitHealthMax(tok))
            if not cur or not max or max <= 0 then return nil end
            return (cur / max) * 100
        end)
        if ok and hp and hp < low then low = hp end
    end
    consider("player")
    for i = 1, 4 do consider("party" .. i) end
    return low
end

function Trinket:_tick()
    if not AA.running then return end
    if not enabled() then return end
    if not isHealer() then return end
    -- Arena/BG only. Breaking CC out in the world is a wasted cooldown, and the
    -- BG bot already has its own SafeTrinket call.
    local inPvP = false
    pcall(function()
        local _, t = IsInInstance()
        t = (AA.Unwrap and AA.Unwrap(t)) or t
        inPvP = (t == "arena" or t == "pvp")
    end)
    if not inPvP then
        -- Outside a PvP instance is the only "new match" boundary this ticker
        -- gets, so the once-per-match warn latch resets here.
        self._warnedNoTrinket = false
        return
    end

    if selfControlled() then return end          -- not CC'd: nothing to break

    local low = lowestHp()
    if low > hpFloor() then return end            -- nobody dying yet: hold it

    -- Rate-limit the ASK. SafeTrinket is cheap when it declines, but it can fire
    -- an alert, and at 4Hz a long CC would repeat it. One attempt per second is
    -- plenty -- the item either goes off or is genuinely unavailable.
    local now = (GetTime and GetTime()) or 0
    if (now - (self._lastAsk or 0)) < 1 then return end
    self._lastAsk = now

    -- *** AA.Engine.SafeTrinket, NOT AA.SafeTrinket. ***
    --
    -- The vendored file opens `local unlocker, AA = ...` where that AA is the
    -- ENGINE table -- so its `AA.SafeTrinket = function(...)` defines
    -- AA.Engine.SafeTrinket. From host code, `AA` is the HOST table and
    -- AA.SafeTrinket is nil forever.
    --
    -- My first version read the host table and logged "absent (engine not
    -- loaded)" at 15:50:54 in a live match whose own log said
    -- "engine loaded: 179/179 modules, 0 failed" four minutes earlier. The
    -- diagnostic was right that it could not find the function and wrong about
    -- why -- so the message now names the table it actually checked.
    local LN = AA.Engine
    if not (LN and type(LN.SafeTrinket) == "function") then
        if not self._warnedMissing then
            self._warnedMissing = true
            AA.Log:Warn("TrinketAssist",
                "AA.Engine.SafeTrinket not found (engine gate off?), trinket assist inert")
        end
        return
    end
    -- *** TAKE THE RETURN VALUE. ***
    --
    -- This used to be `pcall(function() LN.SafeTrinket(true) end)` and then log
    -- "trinket requested" whenever ok was true -- but ok only means the call
    -- did not THROW. SafeTrinket returning false, having matched nothing in its
    -- item list, logged exactly the same line as a trinket that fired. That is
    -- how 20 "trinket requested" lines in one match sat above a trinket that
    -- never once went off. The log now reports what happened, not that we asked.
    --
    -- SafeTrinket's three answers are distinct and only ONE of them is ours:
    --   true  -- it used a listed medallion. Done.
    --   nil   -- it held (no CC), or a racial fired. Both are a real decision;
    --            falling through would override it. Done.
    --   false -- it walked its whole list and found nothing equipped. ONLY here
    --            do we try the season's medallion ourselves.
    local ok, used = pcall(function() return LN.SafeTrinket(true) end)
    if not ok then
        AA.Log:Debug("TrinketAssist", "SafeTrinket threw, skipping this tick")
        return
    end

    if used == true then
        AA.Log:Info("TrinketAssist",
                    "CC while lowest ally at %.0f%%: trinket used (engine list)", low)
        return
    end

    if used == nil then
        AA.Log:Debug("TrinketAssist", "SafeTrinket held or used a racial")
        return
    end

    local fired, detail = useMedallion()
    if fired then
        AA.Log:Info("TrinketAssist",
                    "CC while lowest ally at %.0f%%: trinket used (%s)", low, tostring(detail))
        return
    end

    -- Not fired, and the engine did not fire either. Warned ONCE per match so a
    -- genuine gap is visible without 4Hz spam; the per-tick detail stays at
    -- Debug.
    AA.Log:Debug("TrinketAssist", "no trinket fired: %s", tostring(detail))
    if not self._warnedNoTrinket then
        self._warnedNoTrinket = true
        AA.Log:Warn("TrinketAssist",
                    "CC while lowest ally at %.0f%% but no trinket fired (%s)",
                    low, tostring(detail))
    end
end

function Trinket:Init()
    if self._init then return end
    self._init = true
    self._ticker = C_Timer.NewTicker(TICK_SECONDS, function()
        pcall(function() Trinket:_tick() end)
    end)
    AA.Log:Debug("TrinketAssist", "armed (healer specs, arena/bg, default ON)")
end

AA.TrinketAssist = Trinket
return Trinket
