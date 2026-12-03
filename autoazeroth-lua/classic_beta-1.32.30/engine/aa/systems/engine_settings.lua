-- aa/systems/engine_settings.lua
-- Connect the AA Settings controls to the rotation
-- engine.
--
-- === WHY THIS FILE EXISTS =================================================
--
-- The engine keeps every workspace setting in ONE flat table. aa/interface/gui/gui.lua
-- :6359 establishes the binding below.
--
-- The engine's saved table points to the default workspace's settings.
--
-- and the engine reads THAT TABLE DIRECTLY at runtime -- there is no accessor
-- layer in between, no change notification, no setter. Verified consumers, each
-- read off the file rather than assumed:
--
--     AA.saved.auto_face_enabled            aa/utils/Spell.lua:1855, :3647
--     AA.saved.misc_auto_target             aa/utils/score.lua:821
--     AA.saved.misc_auto_focus              aa/utils/score.lua:825
--     AA.saved.pve_ttd_threshold            aa/helpers/auto-target.lua:64
--     AA.saved.auto_repair_enabled          aa/cmds/auto-repair.lua:329
--     AA.saved.auto_repair_threshold        aa/cmds/auto-repair.lua:362
--
-- So a control that writes only AA.Config changes NOTHING in the engine. It is
-- the silent no-op this project keeps shipping. Every control routed through
-- here writes BOTH: AA.Engine.saved so the engine obeys on its very next tick, and
-- AA.Config so the choice survives a /reload on this character.
--
-- === THE TWO ODD ONES OUT ================================================
--
-- trust_teammate_targeting is NOT read as a bare table read. aa/utils/score.lua
-- :390 calls `AA.Setting("trust_teammate_targeting", false)`. That accessor
-- is defined at aa/utils/config.lua:174 as
--
--     AA.Setting = AA.cch:new(10, getSettingRaw)
--
-- The reader caches settings for ten ticks and returns the first workspace
-- with a non-nil value for the requested key. The default workspace comes
-- first, so writing saved.trust_teammate_targeting reaches the same table.
-- A change may take up to ten ticks to appear.
--
-- Second gate on the same accessor: getSettingRaw returns the DEFAULT unless
-- `activeVars[name]` is set, and activeVars is built (config.lua:121
-- buildVarRegistry) by walking every GUI element that declares a `var`. Our name
-- is only in there because the engine's own aa/interface/gui/tabs/targeting.lua:57
-- still declares it. That is one reason the vendored tab must NOT be deleted
-- yet.
--
-- priority_enemies is a LIST, not a scalar -- aa/helpers/auto-target.lua:56 uses
-- AA.GetList("priority_enemies"), which reads AA.settings.global_lists
-- (aa/interface/gui/list.lua:3324) through its own profile/cache machinery. It
-- is NOT bridged here. See the Combat page for how that is said on screen.
--
-- === WHEN THE ENGINE IS NOT LOADED =======================================
--
-- The engine loads on demand (aa/core/engine_bridge.lua:_ensureEngine, triggered
-- by loading an ADVANCED rotation), so for most of a session AA.Engine.saved does
-- not exist at all. AA.Engine is non-nil from engine_host.lua:171 onward, but
-- `.saved` only appears once gui.lua's init has run inside Load(). Everything
-- here therefore tests for the TABLE, never for the module.
local Host, AA = ...

local LS = { _pushed = false }

-- Every var this bridge owns, with the default taken from the engine tab that
-- declares it (targeting.lua / misc.lua) -- not invented here. `store` is the
-- AA.Config path; keeping them all under one "engine." namespace means the var
-- name is the single source of truth and the two can never drift apart.
LS.VARS = {
    -- STAGE 3 OF THE DE-MERGE: stop the engine's window auto-opening.
    --
    -- aa/ported/interface/gui/gui.lua:890-893 shows its frame UNLESS this var is
    -- set, and :6357 calls AA.gui:Render() unconditionally from init(). The
    -- var is declared only in interface/gui/tabs/misc.lua:112 and was NOT in
    -- this list -- so nothing ever set it and the window always appeared,
    -- duplicating AA's own.
    --
    -- Declaring it here routes it through the existing dual-write bridge below,
    -- so it is one config flip to reverse. Nothing is deleted and no vendored
    -- line is touched -- which is why this is the correct FIRST move on the GUI
    -- whether or not the rest of it is ever removed.
    -- applyDefault, because nobody has ever stored this var: LS:Push only
    -- applies settings with a stored value, so declaring it alone changed
    -- nothing (measured: Setting() still false, window still shown).
    { var = "misc_disable_ui_auto_open",       default = true,   kind = "bool",
      applyDefault = true },

    -- Targeting (aa/interface/gui/tabs/targeting.lua)
    { var = "misc_auto_target",                default = false,  kind = "bool" },
    { var = "misc_auto_focus",                 default = false,  kind = "bool" },
    { var = "misc_auto_target_pause_friendly", default = false,  kind = "bool" },
    -- Owner 2026-11-07: no control any more; always off. applyDefault pushes false.
    { var = "targeting_status_frame",          default = false,  kind = "bool",
      applyDefault = true },
    { var = "trust_teammate_targeting",        default = true,   kind = "bool" },
    { var = "arena_target_priority",           default = "none", kind = "string" },
    { var = "pve_ttd_threshold",               default = 8,      kind = "number" },
    -- Auto Face (aa/interface/gui/tabs/misc.lua:47-66)
    { var = "auto_face_enabled",               default = true,   kind = "bool" },
    { var = "auto_face_end_enabled",           default = true,   kind = "bool" },
    { var = "auto_face_back_enabled",          default = true,   kind = "bool" },
    -- Auto Repair (aa/interface/gui/tabs/misc.lua:128-144)
    { var = "auto_repair_enabled",             default = false,  kind = "bool" },
    -- 0-100, NOT 0-1: auto-repair.lua:362 divides by 100 itself. Storing a
    -- fraction here would move the threshold by a factor of a hundred.
    { var = "auto_repair_threshold",           default = 50,     kind = "number" },

    -- Engine debug toggles (aa/ported/interface/gui/tabs/admin.lua). These live
    -- in the engine's own Admin tab, which V2 suppresses along with the rest of the
    -- vendored GUI, so until now they had NO control in AA -- and debug_drawings
    -- (the filled disc + class outline under every friend/enemy,
    -- drawings.lua:1877, objects.lua:5356+) was stuck ON for anyone whose engine
    -- config carried it true. Surfaced in the Developer tab (owner, 2026-08-10:
    -- "move all toggles from admin.lua to developer tab").
    --
    -- applyDefault forces each OFF unless the user has stored a choice -- debug
    -- output should be off by default, and it is what actually turns
    -- debug_drawings off for the reporting user. Same mechanism as
    -- misc_disable_ui_auto_open above.
    { var = "arena_auto_mana_track",           default = false,  kind = "bool", applyDefault = true },
    { var = "debug_alerts",                    default = false,  kind = "bool", applyDefault = true },
    { var = "debug_prints",                    default = false,  kind = "bool", applyDefault = true },
    { var = "debug_drawings",                  default = false,  kind = "bool", applyDefault = true },
    { var = "debug_stack",                     default = false,  kind = "bool", applyDefault = true },

    -- AA's own, read by aa/ported/helpers/kick-timing.lua. No engine tab declares
    -- it, and it is read as a bare table read, so buildVarRegistry does not apply.
    { var = "kick_timing_reroll",              default = false,  kind = "bool", applyDefault = true },
}

local BY_VAR = {}
for i = 1, #LS.VARS do
    local e = LS.VARS[i]
    e.store = "engine." .. e.var
    BY_VAR[e.var] = e
end

function LS:Spec(var) return BY_VAR[var] end

-- The live settings table, or nil. Tested on the TABLE because AA.Engine exists
-- long before the engine is loaded (engine_host.lua:171) -- asking "is AA.Engine
-- there?" would answer yes and then index a nil `saved`.
function LS:Saved()
    local LN = AA.Engine
    if LN and type(LN.saved) == "table" then return LN.saved end
    return nil
end

function LS:EngineReady()
    return self:Saved() ~= nil
end

function LS:Default(var)
    local e = BY_VAR[var]
    return e and e.default or nil
end

-- Coerce to the shape the engine expects. A checkbox handing back a Lua boolean
-- is fine, but a number arriving as a string (or vice versa) would make
-- comparisons like `targetTTD > ttdThreshold` throw inside the engine, in a
-- vendored file we must not patch.
local function coerce(e, v)
    if v == nil then return nil end
    if e.kind == "bool" then return v and true or false end
    if e.kind == "number" then return tonumber(v) end
    if e.kind == "string" then return tostring(v) end
    return v
end

-- Read order: the LIVE engine table first (it is the truth, and the user may
-- have changed it in the engine's own GUI), then what AA stored for this character,
-- then the engine's declared default. Never returns nil for a known var.
function LS:Get(var)
    local e = BY_VAR[var]
    if not e then return nil end
    local saved = self:Saved()
    if saved then
        local v = saved[var]
        if v ~= nil then return coerce(e, v) end
    end
    if AA.Config then
        local v = AA.Config:Get(e.store)
        if v ~= nil then return coerce(e, v) end
    end
    return e.default
end

-- Engine only, immediate, no disk write. Used by dragging controls, where
-- AA.Config:Set's write-the-whole-profile-per-call would be ~20 file writes per
-- drag (same reason the Interface opacity slider coalesces).
function LS:Apply(var, value)
    local e = BY_VAR[var]
    if not e then return false end
    local saved = self:Saved()
    if not saved then return false end
    saved[var] = coerce(e, value)
    -- Deliberately NOT calling AA.Engine.SaveConfig(): it re-encodes and re-encrypts
    -- the entire engine config (aa/utils/config.lua:34), and the engine already
    -- auto-saves out of combat on its own ticker (config.lua:197). AA.Config is
    -- our authoritative persistence anyway -- the value is pushed back in on the
    -- next engine load.
    return true
end

-- AA.Config only. Survives a reload; does nothing to a running engine.
function LS:Store(var, value)
    local e = BY_VAR[var]
    if not e or not AA.Config then return false end
    AA.Config:Set(e.store, coerce(e, value))
    return true
end

-- The normal path for a click: obey now, remember for next time.
function LS:Set(var, value)
    local applied = self:Apply(var, value)
    self:Store(var, value)
    -- Store() first: ApplyTargetingStatusFrame reads the STORED value, so the
    -- click would otherwise act on the previous one.
    if var == "targeting_status_frame" then self:ApplyTargetingStatusFrame() end
    return applied
end

-- === COMBAT-ONLY AUTO FACE ===============================================
--
-- Owner, live 2026-09-20: "if its being attacked, can we then turn on the auto
-- face and turn it back off once out of combat? i dont want this setting
-- accidently saved forever [...] this is because the char cant attack mobs
-- behind it".
--
-- Measured on the owner's mage as the report came in: auto_face_enabled was
-- FALSE, so nothing ever turned the character toward whatever was hitting it
-- from behind, and every cast needing a facing target simply failed.
--
-- === WHY THIS CANNOT LEAK INTO THE SAVED SETTING =========================
--
-- It goes through Apply(), which writes ONLY the engine's live table, and
-- NEVER through Store(), which is the half that writes AA.Config. AA.Config is
-- this project's authoritative persistence (see Apply's own note), and LS:Push
-- re-pushes the STORED value on the next engine load. So the owner's setting
-- survives everything, including a crash or a disconnect mid-combat -- there is
-- no code path here that can write a saved value.
--
-- The engine's own config ticker auto-saves OUT of combat (aa/utils/config.lua:197).
-- The override only exists DURING combat and is released on
-- PLAYER_REGEN_ENABLED, the earliest signal there is, so it is not in the table
-- when that ticker runs. Even if it were, AA.Config is untouched and Push wins
-- on the next load.
--
-- === SCOPE ===============================================================
--
-- Gated on AA.running, which is every script the owner listed -- fishing,
-- gathering, questing, arena, dailies, delves, mount farms, world quests -- so
-- none of them needs to know this exists. Manual play is untouched: bot not
-- running means no override, ever.
--
-- Only auto_face_enabled, the one labelled "Auto Face" in Settings, is forced.
-- auto_face_back_enabled ("face back after cast") is a movement-feel setting
-- and is deliberately left alone.
local COMBAT_FACE_VAR = "auto_face_enabled"

-- What to put BACK. Re-read at restore time rather than remembered at override
-- time, so if the owner changes the setting mid-combat their choice wins.
function LS:_combatFaceRestoreValue()
    local e = BY_VAR[COMBAT_FACE_VAR]
    if not e then return nil end
    local v = AA.Config and AA.Config:Get(e.store)
    if v == nil then v = e.default end
    return v
end

function LS:CombatFaceHeld() return self._combatFaceHeld == true end

function LS:HoldCombatFace()
    if self._combatFaceHeld then return false end
    -- Opt-out, not a new UI control. Stored under engine.* like its siblings.
    if AA.Config and AA.Config:Get("engine.combat_auto_face", true) == false then return false end
    local saved = self:Saved()
    if not saved then return false end                 -- engine not loaded yet
    -- THE LIVE VALUE decides "already on", not the stored one (2026-11-21): with nothing stored the
    -- stored read fell back to the declared default (true), so the override never engaged while the
    -- live engine value was false on all 8 questing clients -- a warrior stood 77 s with a mob behind
    -- it ("You are facing the wrong way") and died. tools/test_combat_face.lua.
    if saved[COMBAT_FACE_VAR] == true then return false end   -- already on
    self._combatFacePrev = saved[COMBAT_FACE_VAR]
    self._combatFaceHeld = true
    self:Apply(COMBAT_FACE_VAR, true)
    AA.Log:Debug("EngineSettings", "Auto Face forced on for combat (runtime only, never saved).")
    return true
end

function LS:ReleaseCombatFace()
    if not self._combatFaceHeld then return false end
    self._combatFaceHeld = false
    -- A stored choice wins; with nothing stored, the live value it had before combat.
    local back
    local e = BY_VAR[COMBAT_FACE_VAR]
    if e and AA.Config then back = AA.Config:Get(e.store) end
    if back == nil then back = self._combatFacePrev end
    if back == nil then back = self:_combatFaceRestoreValue() end
    self._combatFacePrev = nil
    self:Apply(COMBAT_FACE_VAR, back)
    AA.Log:Debug("EngineSettings", "Auto Face restored to the saved value after combat.")
    return true
end

-- Event for the IMMEDIATE release, plus a slow reconciler for the cases an
-- event cannot cover: the bot being stopped mid-fight, and the engine finishing
-- its on-demand load after combat had already started.
local combatFace = CreateFrame("Frame")
combatFace:RegisterEvent("PLAYER_REGEN_ENABLED")
combatFace:RegisterEvent("PLAYER_ENTERING_WORLD")
combatFace:SetScript("OnEvent", function() LS:ReleaseCombatFace() end)

local cfAcc = 0
combatFace:SetScript("OnUpdate", function(_, e)
    cfAcc = cfAcc + (e or 0)
    if cfAcc < 0.25 then return end
    cfAcc = 0
    local want = AA.running == true
        and AA.SafeBool(false, UnitAffectingCombat, "player")
    if want then LS:HoldCombatFace() else LS:ReleaseCombatFace() end
end)

-- Push everything AA has stored into the live engine table.
--
-- ONLY vars AA actually has a stored value for. A var AA has never been told
-- about is left exactly as the engine left it -- otherwise a fresh install would
-- silently stamp our defaults over settings the user made in the engine's own GUI
-- last session.
--
-- TIMING TRAP: the engine's element constructors seed a var with its default when the
-- saved value is nil (gui.lua:1281 checkbox, :1332 slider, :1366 dropdown), and
-- that happens while the tab files load INSIDE Load(). So this must run AFTER
-- Load() returns, or the defaults land on top of us. That is precisely why the
-- hook below wraps Load rather than firing before it.
function LS:Push(reason)
    local saved = self:Saved()
    if not saved then return 0 end
    if not AA.Config then return 0 end
    local n = 0
    for i = 1, #self.VARS do
        local e = self.VARS[i]
        local v = AA.Config:Get(e.store)
        -- The repair pair has ONE user-facing key (Settings > Inventory >
        -- Vendoring, aa/systems/vendor_cfg.lua). Once the user has chosen there
        -- it wins over the legacy engine.* copy.
        if (e.var == "auto_repair_enabled" or e.var == "auto_repair_threshold")
            and AA.VendorCfg then
            local u = AA.VendorCfg:Chosen(e.var == "auto_repair_enabled" and "repair" or "repair_pct")
            if u ~= nil then v = u end
        end
        -- applyDefault: push the DECLARED DEFAULT when the user has stored
        -- nothing. Off for every other var on purpose -- pushing all defaults
        -- would override the engine's own for settings nobody has touched, which
        -- could change rotation behaviour. Opt-in, one var at a time.
        if v == nil and e.applyDefault then v = e.default end
        if v ~= nil then
            saved[e.var] = coerce(e, v)
            n = n + 1
        end
    end
    self._pushed = true
    -- The vendored frame is created shown and its own tick has not run yet --
    -- see the block above ApplyTargetingStatusFrame.
    self:ApplyTargetingStatusFrame()
    AA.Log:Debug("EngineSettings", "pushed %d stored setting(s) into the engine (%s).",
        n, tostring(reason or "on demand"))
    if AA.Events then AA.Events:Fire("ENGINE_SETTINGS_PUSHED", n) end
    return n
end

-- === THE TARGETING STATUS FRAME IS NOT A PLAIN SAVED VAR =================
--
-- `targeting_status_frame` defaults FALSE (VARS below) and pushing that false
-- into AA.Engine.saved is not enough: the vendored frame is CREATED SHOWN
-- (aa/ported/interface/gui/tabs/targeting.lua:146) and the only thing that ever
-- hides it is that file's own `AA.onTick` at :219, which reads the saved var
-- every tick. MEASURED 2026-09-18: after a /reload with the var already false,
-- the frame reads `shown=true` while the bot is stopped -- the tick that would
-- hide it is not running -- so the green Auto Target / Auto Focus / Prio box
-- sits over the game until the user presses START.
--
-- So the visibility is enforced here as well, at load and on every Set. The
-- vendored tick still owns it while the bot runs and agrees with us; this only
-- closes the window before the first tick.
--
-- Identified by ELEMENT VAR, not by list position or `sf_var`: the list also
-- holds pve-tracer's frames (pve-tracer.lua:512, :556), and `sf_var` is derived
-- from a debugstack path walk that produced the useless "sf0" here.
local TARGETING_ELEMENT_VARS = {
    arena_target_priority = true,
    targetingStatusFrame_spacer1 = true,
}

function LS:_targetingStatusFrame()
    local E = AA.Engine
    local list = E and E.gui and rawget(E.gui, "StatusFramesList")
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        local sf = list[i]
        local match = false
        pcall(function()
            for _, el in ipairs((type(sf) == "table" and sf.elements) or {}) do
                if type(el) == "table" and el.var and TARGETING_ELEMENT_VARS[el.var] then
                    match = true
                    break
                end
            end
        end)
        if match then return sf end
    end
    return nil
end

-- Show or hide it to match the stored setting. Returns true when it acted.
function LS:ApplyTargetingStatusFrame()
    local sf = self:_targetingStatusFrame()
    if not sf then return false end

    local want = AA.Config and AA.Config:Get("engine.targeting_status_frame")
    if want == nil then want = false end

    local acted = false
    pcall(function()
        if want then
            if not sf:IsShown() then sf:Show() acted = true end
        else
            if sf:IsShown() then sf:Hide() acted = true end
        end
    end)
    if acted then
        AA.Log:Debug("EngineSettings", "targeting status frame -> %s",
            want and "shown" or "hidden")
    end
    return acted
end

-- Push once, the first time the engine is seen up. Cheap enough to call from
-- any UI path that wants to be sure the engine is in sync.
function LS:EnsurePushed(reason)
    if self._pushed then return false end
    if not self:EngineReady() then return false end
    self:Push(reason)
    return true
end

-- === HOW WE LEARN THE ENGINE CAME UP =====================================
--
-- There is no engine-loaded event in this codebase -- grepping AA.Events:Fire
-- across aa/ turns up CONFIG_*, ACTIONS_*, MOUNT_*, SCRIPT_*, LOGIN_* and
-- nothing for the host. Rather than add a poll, we wrap AA.EngineHost:Load,
-- which is the single funnel every load goes through
-- (engine_bridge.lua:_ensureEngine:213 is its only caller), and fire a real
-- AA_ENGINE_LOADED event from it so the next feature that needs this does
-- not have to hook anything.
--
-- Errors are allowed to propagate: Bridge:_ensureEngine already pcalls this
-- call, and swallowing the error here would turn "the engine failed to load"
-- into "the engine loaded and did nothing".
function LS:Init()
    if self._inited then return end
    self._inited = true

    local host = AA.EngineHost
    if not host then
        -- This file must be req'd AFTER aa/core/engine_host.lua. If it is not,
        -- fail LOUD and try once more a second later rather than leaving a set
        -- of controls that quietly persist and never apply -- the exact silent
        -- no-op this module exists to prevent.
        AA.Log:Warn("EngineSettings",
            "AA.EngineHost missing at init (req this file after aa/core/engine_host.lua). Retrying once.")
        self._inited = false
        self._initTries = (self._initTries or 0) + 1
        if self._initTries <= 3 and C_Timer and C_Timer.After then
            C_Timer.After(1, function() LS:Init() end)
        else
            AA.Log:Error("EngineSettings",
                "Gave up waiting for AA.EngineHost. Combat and Inventory settings will save but will not reach the engine.")
        end
        return
    end

    if host:IsLoaded() then self:Push("engine already loaded") end

    -- A character switch or a profile Copy replaces the whole stored config,
    -- so the engine is now holding the PREVIOUS character's settings. Re-push.
    -- aa/core/config.lua fires this from both BindCharacter (:215) and
    -- CopyProfileFrom (:177), and it fires before the Settings panel refreshes,
    -- so the panel reads back the corrected values rather than the stale ones.
    if AA.Events then
        AA.Events:On("CONFIG_PROFILE_CHANGED", function()
            if LS:EngineReady() then LS:Push("profile changed") end
        end)
    end

    if not host._aaSettingsHooked then
        host._aaSettingsHooked = true
        local originalLoad = host.Load
        host.Load = function(h, ...)
            local a, b, cRet = originalLoad(h, ...)
            LS:Push("engine load")
            if AA.Events then AA.Events:Fire("AA_ENGINE_LOADED") end
            return a, b, cRet
        end
    end
end

AA.EngineSettings = LS

-- Inside aa/ported `AA` is the engine table and the vararg before it is the
-- unlocker Host, so neither reaches our config. This is the engine's one way to
-- read a setting. It lives here rather than in engine_host.lua because that file
-- is in LOADER_SET, and an engine ship would not deliver it.
function AA.Engine.HostConfig(key, default)
    if not AA.Config then return default end
    return AA.Config:Get(key, default)
end
LS:Init()
return LS
