-- aa/systems/grind_overrides.lua -- AA.GrindOverrides, the Grinding profile's
-- Safety overrides of the global combat settings. WoW: Forever only.
--
-- Owner, 2026-11-07: "in grinding profile, can we have some settings that will
-- overwrite the current settings? max pull before flee ... and another setting
-- overwrite for avoidance ... the grinding essentially will kill everything on
-- the route (unless specific mobs specified), or everything around the radius
-- of grindfromcentre".
--
-- === ONE RESOLVER =======================================================
--
--   AA.GrindOverrides:Get("combat.max_pull", globalValue) -> number
--   AA.GrindOverrides:PackLimit(maxPull)                  -> number
--   AA.GrindOverrides:AvoidMode()                         -> "off" | nil
--
-- Each answers the OVERRIDE only while (a) the client is WoW: Forever
-- (AA.Flavour:IsClassic() == true; unknown or retail is NOT), (b) the grinder
-- is running (AA.GrindMode:Active(), or AA.Grind:IsRunning() for the
-- grind-from-centre API) and (c) the profile has one set. Otherwise they hand
-- back exactly what they were given (nil for AvoidMode), so a reader that
-- calls through is byte-for-byte what it was with no grinder running and on
-- retail. NOTHING here ever writes a global key: stopping the grinder
-- "restores" the global only because it was never touched.
--
-- Stored with the grinding profile (AA.Config, the same store as grinding.*):
--   grinding.safety.max_pull   whole number 1..MAX_PULL_CAP; absent / 0 = use global
--   grinding.safety.avoid      "global" (absent) | "fight_all"
--
-- Read by:
--   combat.max_pull      PullControl:MaxPull (aa/systems/pull_control.lua), which the
--                        quest engine's pack sizing and the flee overpull / adds
--                        rule (aa/systems/fleeing.lua) both read
--   PackLimit            QuestEngine:_pullChoice (the "too big a pack" refusal)
--   AvoidMode            Nav._avoidMode, wrapped for the length of a grind
--                        (Install / Uninstall) -- navigation.lua is not edited
--
-- "fight_all" RELAXES three things and nothing else: walking round aggro rings
-- (ring mode off; a RETREAT still goes round every ring, that is Nav's own
-- rule), the "this pack is bigger than the pull limit" refusal, and the
-- (long gone) "too dangerous, leave this camp" give-up. It does NOT
-- touch, and the tab's tooltip says so: the level band, grey / neutral /
-- critter rules and the creature-type filter (AA.GrindLogic.Accept), never
-- pulling elites (GrindLogic refuses elites with skip-elites on), the Resurrection Sickness hold, the
-- health-floor flee (quest.flee_hp) and the flee overpull / adds counts, the
-- rest-before-pull gate and every "cannot reach" rule.
--
-- A NIL IS A QUESTION: an unreadable flavour, an unreadable mode or a bad
-- stored value is "no override", never a guess.
local Host, AA = ...

local O = { name = "GrindOverrides" }
AA.GrindOverrides = O

O.KEY_MAX_PULL = "grinding.safety.max_pull"
O.KEY_AVOID = "grinding.safety.avoid"
O.MAX_PULL_CAP = 5            -- the global slider's own top (Settings > Combat)
O.FIGHT_ALL_PACK = 99         -- the pack size "fight_all" will take on

-- (The "another player nearby" keys and their NearbyGet / NearbySet went
-- 2026-11-10: AA.FlaggedResponse, safety.flagged.*, Settings > Combat.)

local function cfgGet(key)
    local v
    pcall(function() v = AA.Config:Get(key, nil) end)
    return v
end

-- WoW: Forever / classic family, and nothing else. nil (cannot classify) = no.
function O.IsForever()
    local ok, v = pcall(function()
        local F = AA.Flavour
        return F and F.IsClassic and F:IsClassic()
    end)
    return ok and v == true
end

-- Is the grinder (the Grinding script, or grindfromcentre) running?
function O:Active()
    if not O.IsForever() then return false end
    local on = false
    pcall(function()
        if AA.GrindMode and AA.GrindMode.Active and AA.GrindMode:Active() then on = true end
    end)
    if on then return true end
    pcall(function()
        if AA.Grind and AA.Grind.IsRunning and AA.Grind:IsRunning() then on = true end
    end)
    return on
end

-- The profile's max-pull override: a whole number 1..cap, or nil.
function O.MaxPullSetting()
    local v = tonumber(cfgGet(O.KEY_MAX_PULL))
    if not v or v < 1 then return nil end
    v = math.floor(v)
    if v > O.MAX_PULL_CAP then v = O.MAX_PULL_CAP end
    return v
end

function O.AvoidSetting()
    local v = cfgGet(O.KEY_AVOID)
    if v == "fight_all" then return v end
    return "global"
end

-- The one resolver. `key` is the GLOBAL key being read; only the ones with an
-- override answer differently.
function O:Get(key, globalValue)
    if key == "combat.max_pull" then
        if self:Active() then
            local v = O.MaxPullSetting()
            if v then return v end
        end
    end
    return globalValue
end

-- The pack size the pull choice will accept.
function O:PackLimit(maxPull)
    if self:Active() and O.AvoidSetting() == "fight_all" then return O.FIGHT_ALL_PACK end
    return maxPull
end

-- "off" while the grinder is fighting everything, else nil (= the global mode).
function O:AvoidMode()
    if self:Active() and O.AvoidSetting() == "fight_all" then return "off" end
    return nil
end

-- ---------------------------------------------------------------- ring mode
-- Nav._avoidMode is wrapped for the length of a grind and put back after.
-- The wrapper is a pass-through whenever AvoidMode() answers nil.

function O:Install()
    if not O.IsForever() then return false end
    local N = AA.Navigation
    if not (N and type(N._avoidMode) == "function") then return false end
    if O._wrapped then return true end
    local orig = N._avoidMode
    local function wrapped(...)
        local o = O:AvoidMode()
        if o then return o end
        return orig(...)
    end
    N._avoidMode = wrapped
    O._wrapped, O._orig, O._nav = wrapped, orig, N
    return true
end

function O:Uninstall()
    local N, w, orig = O._nav, O._wrapped, O._orig
    O._wrapped, O._orig, O._nav = nil, nil, nil
    -- Only if it is still ours: something else may have wrapped it since.
    if N and w and N._avoidMode == w then N._avoidMode = orig end
end

return O
