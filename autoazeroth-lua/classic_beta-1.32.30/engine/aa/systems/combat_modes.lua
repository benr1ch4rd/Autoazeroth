-- aa/systems/combat_modes.lua
-- Burst / Bloom / Flee / Drink as GUI toggles (Settings -> Combat).
-- (Drink: the auto-drink TICK was RETIRED 2026-09-30 -- AA.Rest, aa/systems/rest.lua,
-- drinks as part of resting. The notes below describe the removed tryDrink.)
--
-- Expose Burst, Bloom, Flee and Drink as GUI toggles.
--
-- === THE WHOLE MECHANISM IS FOUR BOOLEANS =================================
--
-- aa/ported/cmds/{burst,bloom,flee,drink}.lua each register a slash callback
-- whose ENTIRE body is setting one flag on the engine table. Nothing else reads
-- the slash layer. So a GUI toggle does not need the slash plumbing at all --
-- it needs to own those four booleans, which is what this file does.
--
--   AA.Engine.burst   read by 13 damage specs, gating cooldown usage
--   AA.Engine.bloom   read ONLY by aa/ported/pve/party-damage.lua (PvE healing)
--   AA.Engine.flee    read by demon_hunter/havoc, druid/balance, druid/restoration
--   AA.Engine.drink   read by aa/ported/utils/Spell.lua:1571
--
-- *** AA.Engine.*, NOT AA.*. *** The vendored files open
-- `local unlocker, AA = ...` where that AA is the ENGINE table, so their
-- `AA.burst = true` defines AA.Engine.burst. From host code AA is the HOST
-- table and AA.burst is nil forever. This is the same trap that made trinket
-- assist inert for a full session (see trinket_assist.lua:127).
--
-- === WHY TWO OF THEM MUST BE RE-ARMED EVERY TICK ==========================
--
-- Burst and Bloom are MOMENTARY in the engine, not modes. burst.lua sets the
-- flag then clears it from a C_Timer after 5 * gcd; bloom.lua clears after 3s.
-- They were built for a human mashing a key before a kill attempt. A persistent
-- GUI toggle therefore cannot just write the flag once -- the engine's own timer
-- would silently switch it back off a few seconds later, and the checkbox would
-- read ON while the bot behaved as OFF. So while the toggle is on we re-assert
-- the flag every tick and let the engine's timers lose the race.
--
-- Flee has no timer and only needs writing when it changes.
--
-- === WHY DRINK NEVER SETS AA.Engine.drink =================================
--
-- Because setting it BLOCKS THE ENTIRE ROTATION. Spell.lua:1571 is
--
--     if AA.drink then return false, "Drink macro active" end
--
-- sitting in the shared castability gate, so every spell in the game is refused
-- while that flag is up. In the engine that is correct and deliberate: the flag
-- means "I have asked to drink and I am waiting to leave combat", and drink.lua's
-- own onTick clears it once combat drops or damage is taken. It is a latch for a
-- human pressing a key, and it is armed for seconds.
--
-- A checkbox is not seconds. A persistent "auto drink" that held that flag would
-- stop the bot casting for as long as it stayed ticked -- which, in an arena,
-- is a character standing still doing nothing while it dies. So auto-drink here
-- calls AA.Engine.Drink() DIRECTLY, and only once already out of combat. The
-- blocking latch is never touched.
local Host, AA = ...

local Modes = { name = "CombatModes" }

-- Keys name the FEATURE, not the panel they currently live in -- the trinket
-- controls had to move from Safety to Combat and keys named after the tab would
-- have made that a rename with a stale key left behind (trinket_assist.lua:38).
local CFG = "modes."
local TICK_SECONDS = 0.5

-- Everything defaults OFF. These change how the rotation spends cooldowns and
-- whether it runs away; none of it should switch on because someone updated.
local DEFAULTS = {
    burst     = false,
    bloom     = false,
    flee      = false,
    drink     = false,
    drinkMana = 60,     -- percent; auto-drink below this, out of combat
}

local function cfg(key)
    local d = DEFAULTS[key]
    if AA.Config then
        local v = AA.Config:Get(CFG .. key, d)
        if v ~= nil then return v end
    end
    return d
end

local function on(key)
    return cfg(key) and true or false
end

-- === WHICH SPECS ACTUALLY READ WHICH FLAG =================================
--
-- Derived by grepping aa/rotations/advanced/ for each flag on 2026-08-17, not
-- from the vendor's documentation. The engine's own help text says "if rotation
-- supports it" without ever saying which -- so the honest answer had to be
-- measured, and the UI can now tell the owner instead of leaving them to guess
-- why a ticked box changes nothing.
--
-- Keyed by NON-LOCALISED class token (UnitClassBase) plus GetSpecialization's
-- index, because both are stable across locales, whereas spec NAMES are not and
-- spec IDs for the new Midnight specs are not something I can verify from here.
local SUPPORT = {
    burst = {
        DEATHKNIGHT = { [2] = true, [3] = true },   -- frost, unholy
        DEMONHUNTER = { [1] = true },               -- havoc
        DRUID       = { [1] = true },               -- balance
        EVOKER      = { [1] = true },               -- devastation
        HUNTER      = { [2] = true },               -- marksmanship
        MAGE        = { [2] = true },               -- fire
        PALADIN     = { [3] = true },               -- retribution
        SHAMAN      = { [1] = true, [2] = true },   -- elemental, enhancement
        WARRIOR     = { [1] = true, [2] = true },   -- arms, fury
    },
    flee = {
        DEMONHUNTER = { [1] = true },               -- havoc
        DRUID       = { [1] = true, [4] = true },   -- balance, restoration
    },
    -- bloom and drink are deliberately absent -- see Supports().
}

-- Returns true (supported), false (definitely not read by this spec), or nil
-- (cannot tell). FAILS OPEN: anything unrecognised returns supported, so a spec
-- this table has not caught up with -- demon_hunter/devourer is a Midnight
-- addition whose spec index I have not verified in game -- never gets told its
-- working toggle is dead. A wrong "not supported" is worse than a missing one.
function Modes:Supports(flag)
    if flag == "drink" then return true end          -- global, gates all casting
    if flag == "bloom" then return "pve" end         -- engine PvE healing only
    local tbl = SUPPORT[flag]
    if not tbl then return nil end

    local cls, idx
    pcall(function()
        cls = UnitClassBase and UnitClassBase("player")
        idx = GetSpecialization and GetSpecialization()
    end)
    cls = (AA.Unwrap and AA.Unwrap(cls)) or cls
    idx = (AA.UnwrapNum and AA.UnwrapNum(idx)) or idx
    if type(cls) ~= "string" then return nil end
    local byClass = tbl[cls:upper()]
    if not byClass then return false end              -- class reads it nowhere
    if type(idx) ~= "number" then return nil end
    return byClass[idx] and true or false
end

function Modes:_tick()
    local LN = AA.Engine
    if not LN then return end

    -- Flee is the one flag that persists on its own, so it tracks the checkbox
    -- directly -- including writing false, which is what turns it back off.
    local wantFlee = AA.running and on("flee")
    if wantFlee ~= self._flee then
        self._flee = wantFlee
        pcall(function() LN.flee = wantFlee end)
        AA.Log:Info("CombatModes", "Flee mode %s", wantFlee and "ON" or "OFF")
    end

    if not AA.running then
        -- Stopping the bot must drop the momentary flags too, or the last value
        -- we wrote sits latched on the engine table until something clears it.
        if self._heldBurst then
            self._heldBurst = false
            pcall(function() LN.burst = false end)
        end
        if self._heldBloom then
            self._heldBloom = false
            pcall(function() LN.bloom = false end)
        end
        return
    end

    -- Burst and Bloom: re-assert while on, because the engine's own C_Timer is
    -- continuously trying to clear them (see the header). Only held IN COMBAT --
    -- holding burst out of combat would have the rotation fire cooldowns at the
    -- first thing it saw, which is the opposite of what a burst window is for.
    local combat = false
    pcall(function()
        local p = LN.player
        combat = (p and p.combat) and true or false
    end)

    local wantBurst = combat and on("burst")
    if wantBurst then
        pcall(function() LN.burst = true end)
        if not self._heldBurst then
            self._heldBurst = true
            AA.Log:Debug("CombatModes", "burst held ON for this fight")
        end
    elseif self._heldBurst then
        self._heldBurst = false
        pcall(function() LN.burst = false end)
    end

    local wantBloom = combat and on("bloom")
    if wantBloom then
        pcall(function() LN.bloom = true end)
        self._heldBloom = true
    elseif self._heldBloom then
        self._heldBloom = false
        pcall(function() LN.bloom = false end)
    end

    -- Auto-drink RETIRED 2026-09-30: AA.Rest (aa/systems/rest.lua) drinks as
    -- part of resting, from any flavour's bags; two systems drinking would race.
    -- The old keys seed rest.drink / rest.mana_below.
end

function Modes:Init()
    if self._init then return end
    self._init = true
    self._ticker = C_Timer.NewTicker(TICK_SECONDS, function()
        pcall(function() Modes:_tick() end)
    end)
    AA.Log:Debug("CombatModes", "armed (burst/bloom/flee/drink, all default OFF)")
end

AA.CombatModes = Modes
return Modes
