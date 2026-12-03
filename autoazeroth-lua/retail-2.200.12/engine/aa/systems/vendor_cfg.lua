-- aa/systems/vendor_cfg.lua
-- ONE home for every setting about visiting a merchant: when to go, what to
-- sell, when to repair, what to restock.
--
-- === WHY THIS FILE EXISTS ================================================
--
-- Owner, 2026-10-15: "Settings -> Inventory & Questing -> Settings do not match,
-- nor does it make sense." They did not. The same decision lived under two keys
-- on two pages, and only one of each pair did anything:
--
--   bags-full threshold   inventory.sell_free_slots (default 4)  -> only the
--                         SELL status label read it
--                         quest.engine.bagsFullSlots (default 2) -> the real
--                         trip trigger
--   walk to sell          quest.engine.sellWhenFull (Questing page)
--   repair on/off         engine.auto_repair_enabled (Inventory, default OFF,
--                         the engine mount-repair) AND quest.engine.repairWhenLow
--                         (Questing, default ON, the trip + repair at any
--                         merchant)
--   repair percentage     engine.auto_repair_threshold (default 50) AND
--                         quest.engine.repairAtPct (default 35)
--
-- Food / drink / ammo to hold (buy.*) were reachable only from Questing.
--
-- Each pair now has ONE key, under inventory.vendor_*, shown on Settings >
-- Inventory > Vendoring and read by every consumer through this module.
--
-- === THE MIGRATION =======================================================
--
-- Only the keys that drove the BOT are legacy here (quest.engine.*); the old
-- Inventory label-only threshold and the engine.auto_repair_* pair never
-- changed what the bot did, and an engine switch left at false must not turn
-- the quest engine's repair off. Get() reads the new key, then those, then the default; so
-- a consumer is right even before Migrate() has run (a profile switch, a test).
-- Migrate() writes the first legacy value found into the new key once, so the
-- user keeps what they had. The legacy keys are left in place: harmless, and a
-- downgrade still finds them. Order of the legacy list = which one WON, and it
-- is the key that actually changed the bot's behaviour, not the one that merely
-- displayed.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local V = { name = "VendorCfg" }

-- name -> { key, kind, default, legacy = { keys... } }
V.SPEC = {
    -- Walk to a merchant when this few bag slots (or fewer) are free.
    -- `forever`: the default on WoW: Forever (3, owner 2026-11-22), see V._forever.
    free_slots = { key = "inventory.vendor_free_slots", kind = "number", default = 2, forever = 3,
        legacy = { "quest.engine.bagsFullSlots" } },
    -- Make that walk at all. Auto Sell (inventory.auto_sell) still decides
    -- whether anything is sold once there.
    sell_trip = { key = "inventory.vendor_sell_trip", kind = "bool", default = true,
        legacy = { "quest.engine.sellWhenFull" } },
    repair = { key = "inventory.vendor_repair", kind = "bool", default = true,
        legacy = { "quest.engine.repairWhenLow" } },
    repair_pct = { key = "inventory.vendor_repair_pct", kind = "number", default = 35,
        legacy = { "quest.engine.repairAtPct" } },
}

-- The restock keys already had one home (aa/systems/buying.lua reads them) and
-- were never duplicated, so they keep their keys; listed here so the page and
-- the tests name them from one place.
V.BUY = {
    enabled   = "buy.enabled",
    foodKeep  = "buy.foodKeep",
    drinkKeep = "buy.drinkKeep",
    ammoKeep  = "buy.ammoKeep",
    -- 2026-11-09: which food and drink to buy ("best" within the budget, the
    -- default, or "cheapest"), and the budget: a share of the money above the
    -- reserve, default 30 (aa/systems/buying.lua, Buying._bestFood).
    foodQuality = "buy.foodQuality",
    budgetPct   = "buy.budgetPct",
}

local raw   -- defined below (the config read)

-- === PER-CLASS RESTOCK DEFAULTS ==========================================
--
-- Tester (rogue), 2026-10-15: "getting this one alot.. where it will go vendor
-- alot." A rogue has no use for drink or arrows, but the one global default
-- (20 / 20 / 500) made it shop for them. A buy.* value the player NEVER set now
-- reads the suggestion for the class; a stored value is the player's and is
-- never overwritten (the button on the page writes the suggestion on request).
-- WHY NO MIGRATION OF OLD STORED VALUES: the page used to write the number it
-- showed on every focus loss, so a stored 20 is indistinguishable from a chosen
-- 20. Those stay as saved; the button resets them in one click.
V.GLOBAL_KEEP = { foodKeep = 20, drinkKeep = 20, ammoKeep = 500 }
-- Classes WITHOUT a mana bar want no drink; only a hunter shoots ammo. Food is
-- the global default for everyone. A class not listed here gets the global
-- defaults (monk and evoker on retail: mana by spec, left as today).
V.NO_MANA = { WARRIOR = true, ROGUE = true, DEATHKNIGHT = true, DEMONHUNTER = true }
V.AMMO_CLASS = { HUNTER = true }
local CLASS_KNOWN = {
    WARRIOR = true, ROGUE = true, MAGE = true, PRIEST = true, WARLOCK = true,
    DRUID = true, SHAMAN = true, PALADIN = true, HUNTER = true,
    DEATHKNIGHT = true, DEMONHUNTER = true, MONK = true, EVOKER = true,
}

-- The class suggestion { foodKeep, drinkKeep, ammoKeep } for a class token, or
-- nil for an unknown / unreadable class (a nil is a question: the caller then
-- uses the global defaults).
function V.ClassSuggestion(token)
    if type(token) ~= "string" then return nil end
    token = token:upper():gsub("[ _]", "")
    if not CLASS_KNOWN[token] then return nil end
    local g = V.GLOBAL_KEEP
    return {
        foodKeep  = g.foodKeep,
        drinkKeep = V.NO_MANA[token] and 0 or g.drinkKeep,
        ammoKeep  = V.AMMO_CLASS[token] and g.ammoKeep or 0,
    }
end

-- The player's class token ("ROGUE"), or nil when it cannot be read.
function V:ClassToken()
    local f = UnitClass
    if type(f) ~= "function" then return nil end
    local okc, _, token = pcall(f, "player")
    if not okc or type(token) ~= "string" or token == "" then return nil end
    local iss = issecretvalue
    if type(iss) == "function" then
        local oks, s = pcall(iss, token)
        if oks and s then return nil end
    end
    return token
end

function V:ClassName()
    local f = UnitClass
    if type(f) ~= "function" then return nil end
    local okc, name = pcall(f, "player")
    if okc and type(name) == "string" and name ~= "" then return name end
    return nil
end

-- What to keep of food / drink / ammo when the player has not chosen: the class
-- suggestion, else the global default.
function V:SuggestedKeep(name)
    local d = V.GLOBAL_KEEP[name]
    if d == nil then return nil end
    local s = V.ClassSuggestion(self:ClassToken())
    if s and s[name] ~= nil then return s[name] end
    return d
end

-- The effective keep amount: the stored buy.<name> if the player set one, else
-- the class suggestion.
-- ONE-TIME CLEAN-UP of what the old page saved. It wrote the displayed number on
-- every focus loss, so a profile that merely visited Vendoring holds the old
-- global default (drink 20, ammo 500) whatever its class. For a class whose
-- suggestion has no drink (or no ammo), a saved value EXACTLY equal to the old
-- global default is cleared to unset, so the class default applies; anything
-- else is left alone. Guarded by a flag in the profile so it runs once, and
-- only once the class is readable. Cost, accepted by the owner: a rogue who
-- really wanted 20 drinks loses it once. Returns how many keys were cleared.
V.KEEP_MIGRATED = "inventory.vendor_keep_migrated"
function V:MigrateKeeps()
    if self._keepMigDone then return 0 end
    if not (AA and AA.Config and AA.Config.Set) then return 0 end
    if raw(V.KEEP_MIGRATED) == true then self._keepMigDone = true; return 0 end
    local s = V.ClassSuggestion(self:ClassToken())
    if not s then return 0 end          -- class unreadable: try again later
    local n = 0
    for _, k in ipairs({ "drinkKeep", "ammoKeep" }) do
        local stored = tonumber(raw("buy." .. k))
        if s[k] == 0 and stored ~= nil and stored == V.GLOBAL_KEEP[k] then
            AA.Config:Set("buy." .. k, nil)
            n = n + 1
        end
    end
    AA.Config:Set(V.KEEP_MIGRATED, true)
    self._keepMigDone = true
    if n > 0 and AA.Log then
        AA.Log:Info(V.name, "cleared %d saved keep amount(s) that equalled the old default; "
            .. "this class now uses its suggestion", n)
    end
    return n
end

function V:Keep(name)
    if V.GLOBAL_KEEP[name] == nil then return nil end
    if not self._keepMigDone then pcall(function() self:MigrateKeeps() end) end
    local v = tonumber(raw("buy." .. name))
    if v ~= nil then return v end
    return self:SuggestedKeep(name)
end

-- The button: write the class suggestions. Returns the class token and the
-- table written, or false when the class cannot be read (then nothing changes).
function V:UseSuggested()
    local token = self:ClassToken()
    local s = V.ClassSuggestion(token)
    if not s or not (AA and AA.Config and AA.Config.Set) then return false end
    for k, v in pairs(s) do AA.Config:Set("buy." .. k, v) end
    if AA.Config.Save then pcall(function() AA.Config:Save() end) end
    return token, s
end

-- === REPAIR BY THE LOWEST ITEM ============================================
--
-- Owner, 2026-10-20: "repair is set below 35% durability (avg across all
-- items), think we should change to the lowest item again rather than
-- average". Reverses the 2026-10-15 average rule: the trip is due when the
-- WORST worn item is below the Vendoring percentage. reads = list of
-- { cur, max } (plain numbers, already unwrapped; nil halves are an unreadable
-- slot). A slot with no durability (max <= 0) or an unreadable half is
-- skipped. Returns
--   low    the lowest cur/max over the readable slots, 0..1, nil if none readable
--   broken true when a readable item is at 0 (broken: repair regardless)
--   seen   how many slots counted
--   avg    the mean, for reports only -- nothing decides on it
function V.Durability(reads)
    local sum, seen, broken, low = 0, 0, false, nil
    if type(reads) == "table" then
        for i = 1, #reads do
            local r = reads[i]
            local c, m = r and tonumber(r[1]), r and tonumber(r[2])
            if c and m and m > 0 then
                seen = seen + 1
                local p = c / m
                sum = sum + p
                if not low or p < low then low = p end
                if c <= 0 then broken = true end
            end
        end
    end
    if seen == 0 then return nil, false, 0, nil end
    return low, broken, seen, sum / seen
end

-- Is a repair trip due? `low` is V.Durability's first answer (the worst item,
-- 0..1); pct is the Vendoring percentage (1-99). A nil is a question, not
-- "fine": not due. Broken is due whatever the percentage.
function V.RepairDue(low, broken, pct)
    if broken == true then return true end
    low = tonumber(low)
    if not low then return false end
    if low <= 0 then return true end
    -- AT OR BELOW the setting (owner, 2026-11-16: a slot at exactly 35% with the
    -- setting at 35 showed the low-durability warning and was not repaired; "should
    -- be 35% or lower"). The epsilon is for the division: 7/20 * 100 is not
    -- guaranteed to be exactly 35.
    return (low * 100) <= (tonumber(pct) or V.SPEC.repair_pct.default) + 1e-6
end

local function coerce(kind, v)
    if v == nil then return nil end
    if kind == "bool" then return v and true or false end
    return tonumber(v)
end

function raw(key)
    if not (AA and AA.Config and AA.Config.Get) then return nil end
    local okc, v = pcall(function() return AA.Config:Get(key, nil) end)
    if okc then return v end
    return nil
end

-- The value stored under the NEW key, or nil. No fallback: lets a caller tell
-- "the user chose this" from "this is the default".
function V:Stored(name)
    local s = V.SPEC[name]
    if not s then return nil end
    return coerce(s.kind, raw(s.key))
end

-- The value only if the USER chose it (V:Set was called, i.e. the Inventory
-- page). A value written by Migrate is the bot's old behaviour, not a choice,
-- and must not be pushed into the engine.
function V:Chosen(name)
    local s = V.SPEC[name]
    if not s or raw("inventory.vendor_chosen." .. name) ~= true then return nil end
    return coerce(s.kind, raw(s.key))
end

function V:Default(name)
    local s = V.SPEC[name]
    return s and s.default or nil
end

-- The effective value. Never nil for a known name.
-- WoW: Forever (any flavour but retail) reads some defaults of its own (owner, 2026-11-22,
-- "make tonight's settings the defaults"). An unreadable flavour is a question: the retail
-- default stands. tools/test_forever_defaults.lua.
function V._forever()
    local ok, retail = pcall(function() return AA.Flavour:IsRetail() end)
    return ok and retail == false
end

function V:Get(name)
    local s = V.SPEC[name]
    if not s then return nil end
    local v = coerce(s.kind, raw(s.key))
    if v ~= nil then return v end
    for i = 1, #s.legacy do
        v = coerce(s.kind, raw(s.legacy[i]))
        if v ~= nil then return v end
    end
    if s.forever ~= nil and V._forever() then return s.forever end
    return s.default
end

-- Write the new key. The repair pair is also handed to the engine, whose
-- own mount-repair reads AA.saved.auto_repair_* and has no idea this module
-- exists (aa/ported/cmds/auto-repair.lua:351,384).
function V:Set(name, value)
    local s = V.SPEC[name]
    if not s or not (AA and AA.Config) then return false end
    local v = coerce(s.kind, value)
    if v == nil then return false end
    AA.Config:Set(s.key, v)
    AA.Config:Set("inventory.vendor_chosen." .. name, true)
    local LS = AA.EngineSettings
    if LS and LS.Set then
        if name == "repair" then pcall(function() LS:Set("auto_repair_enabled", v) end)
        elseif name == "repair_pct" then pcall(function() LS:Set("auto_repair_threshold", v) end)
        end
    end
    return true
end

-- Copy each legacy value into its new key, once. Returns how many it moved.
function V:Migrate()
    if not (AA and AA.Config and AA.Config.Set) then return 0 end
    local n = 0
    for name, s in pairs(V.SPEC) do
        if raw(s.key) == nil then
            for i = 1, #s.legacy do
                local v = coerce(s.kind, raw(s.legacy[i]))
                if v ~= nil then
                    AA.Config:Set(s.key, v)
                    n = n + 1
                    if AA.Log then
                        AA.Log:Debug(V.name, "moved %s -> %s (%s)", s.legacy[i], s.key, tostring(v))
                    end
                    break
                end
            end
        end
    end
    return n
end

function V:Init()
    if self._inited then return end
    self._inited = true
    pcall(function() self:Migrate() end)
    -- A character switch or a profile copy swaps the whole stored config.
    if AA and AA.Events and AA.Events.On then
        AA.Events:On("CONFIG_PROFILE_CHANGED", function()
            -- The keep migration's flag lives in the profile; a new profile
            -- must be looked at afresh, not answered from the old one's cache.
            V._keepMigDone = nil
            pcall(function() V:Migrate() end)
        end)
    end
end

AA.VendorCfg = V
return V
