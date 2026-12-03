-- PORTED TO AA -- aa/ported/helpers/macros.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/macros.lua.
--
-- Macro key bindings call the in-process dispatcher directly.

local unlocker, AA = ...

local type = type
local tonumber = tonumber
local tostring = tostring
local ipairs = ipairs
local pairs = pairs
local next = next

local table = table

local tinsert = table.insert
local tsort = table.sort

local GetKeyState = GetKeyState or AA.GetKeyState
local GetTime = GetTime
local ChatEdit_GetActiveWindow = ChatEdit_GetActiveWindow
local GetCurrentKeyBoardFocus = GetCurrentKeyBoardFocus

local bor = bit.bor
local band = bit.band

local MOD_CTRL = 1
local MOD_SHIFT = 2
local MOD_ALT = 4
local MOD_CMD = 8

local modifierKeys = AA.keycodes.modifierKeys

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

local function normalizeCommand(command)
    if type(command) ~= "string" then
        command = command ~= nil and tostring(command) or ""
    end
    return trim(command)
end

local function isKeyDown(keyCode)
    local state = GetKeyState(keyCode)
    if type(state) == "number" then
        return band(state, 0x8000) ~= 0
    end
    return state
end

local function findKeyCode(label)
    for _, entry in ipairs(AA.keycodes.keys) do
        if entry.label == label then
            return entry.code
        end
    end
    return AA.keycodes.keys[1].code
end

local function ensureConfig()
    local macros = AA.getConfig("macros")
    macros.profiles = macros.profiles or {}
    macros.activeProfiles = macros.activeProfiles or {}
    macros.ui = macros.ui or {}

    -- Legacy migration: old configs stored bindings directly on macros.bindings.
    if macros.bindings and next(macros.profiles) == nil then
        macros.profiles.Default = { bindings = macros.bindings }
        if #macros.activeProfiles == 0 then
            tinsert(macros.activeProfiles, "Default")
        end
        macros.ui.selectedProfile = macros.ui.selectedProfile or "Default"
        macros.bindings = nil
    end

    if next(macros.profiles) == nil then
        macros.profiles.Default = { bindings = {} }
    end

    for _, profile in pairs(macros.profiles) do
        profile.bindings = profile.bindings or {}
    end

    do
        local active = {}
        local seen = {}
        for _, name in ipairs(macros.activeProfiles) do
            if macros.profiles[name] and not seen[name] then
                seen[name] = true
                tinsert(active, name)
            end
        end
        macros.activeProfiles = active
    end

    if macros.seeded ~= true then
        -- First-time defaults: keep behavior close to the old system by providing a
        -- Default profile, activating it, and seeding a single example binding.
        if #macros.activeProfiles == 0 then
            tinsert(macros.activeProfiles, "Default")
        end

        local defaultProfile = macros.profiles.Default
        if defaultProfile and #defaultProfile.bindings == 0 then
            tinsert(defaultProfile.bindings, {
                enabled = true,
                modMask = MOD_CTRL,
                key = findKeyCode("ESC"),
                command = "ui"
            })
        end

        macros.seeded = true
    end

    local selected = macros.ui.selectedProfile
    if not selected or not macros.profiles[selected] then
        local names = {}
        for name in pairs(macros.profiles) do
            tinsert(names, name)
        end
        tsort(names)
        macros.ui.selectedProfile = names[1] or "Default"
    end

    return macros
end

local runtimeBindings = {}
local keyPressStates = {}

local function rebuildRuntime()
    runtimeBindings = {}
    keyPressStates = {}
    local macros = ensureConfig()
    local idx = 1
    for _, profileName in ipairs(macros.activeProfiles) do
        local profile = macros.profiles[profileName]
        if profile and profile.bindings then
            for __2, binding in ipairs(profile.bindings) do
                runtimeBindings[idx] = { binding = binding, fired = false, profile = profileName }
                idx = idx + 1
            end
        end
    end
end
AA.macros = AA.macros or {}
AA.macros.refreshBindings = rebuildRuntime
AA.macros.ensureConfig = ensureConfig

-- Check text focus before firing a macro key binding.
--
-- MEASURED LIVE, 204 occurrences in one session:
--
--   macros.lua:178: calling 'IsShown' on bad self (Attempt to access forbidden
--   object from code tainted by an AddOn)
--   focus = TradePlayerInputMoneyFrameGold
--
-- GetCurrentKeyBoardFocus (and ChatEdit_GetActiveWindow) can hand back a
-- PROTECTED Blizzard frame -- a trade window's money input, in the measured
-- case. Calling any method on one from code tainted by an addon is forbidden,
-- and this function runs on a poll, so a single open trade window produces a
-- steady error stream.
--
-- WHY THIS IS STILL BEHAVIOUR-IDENTICAL where the vendor's code works: the
-- pcall only changes the outcome when the call would have THROWN. Wherever
-- IsShown succeeds, this returns exactly what the original returned.
--
-- POLARITY, chosen deliberately: an UNREADABLE frame counts as ACTIVE. This
-- function gates whether macro keybindings fire, so "I could not tell" has to
-- mean "do not fire" -- pushing a bound key into a text field the user is typing
-- in is far worse than missing one keypress. Returning false on an unreadable
-- frame would do exactly that, every poll, while a trade window is open.
local function isTextInputActive()
    local chat = ChatEdit_GetActiveWindow()
    if chat then
        local ok, shown = pcall(chat.IsShown, chat)
        if not ok or shown then
            return true
        end
    end

    local focus = GetCurrentKeyBoardFocus()
    if focus then
        local ok, shown = pcall(focus.IsShown, focus)
        if not ok or shown then
            return true
        end
    end

    return false
end

local function getModMask()
    local mask = 0
    if isKeyDown(modifierKeys.ctrl.left) or isKeyDown(modifierKeys.ctrl.right) then
        mask = bor(mask, MOD_CTRL)
    end
    if isKeyDown(modifierKeys.shift.left) or isKeyDown(modifierKeys.shift.right) then
        mask = bor(mask, MOD_SHIFT)
    end
    if isKeyDown(modifierKeys.alt.left) or isKeyDown(modifierKeys.alt.right) then
        mask = bor(mask, MOD_ALT)
    end
    if isKeyDown(modifierKeys.cmd.left) or isKeyDown(modifierKeys.cmd.right) then
        mask = bor(mask, MOD_CMD)
    end
    return mask
end

local function getKeyPressState(key, currentModMask)
    local state = keyPressStates[key]
    if not state then
        state = { down = false, modMask = 0 }
        keyPressStates[key] = state
    end

    local down = isKeyDown(key)
    if down and not state.down then
        state.modMask = currentModMask
    elseif not down then
        state.modMask = 0
    end
    state.down = down
    return state
end

rebuildRuntime()

local POLL_INTERVAL = 0.016666666666666666
local lastPoll = 0

AA.onUpdate(function()
    local now = GetTime()
    if (now - lastPoll) < POLL_INTERVAL then
        return
    end
    lastPoll = now

    if isTextInputActive() then
        for _, entry in ipairs(runtimeBindings) do
            entry.fired = false
        end
        return
    end

    local currentModMask = getModMask()

    for _, entry in ipairs(runtimeBindings) do
        local binding = entry.binding
        if binding.enabled ~= false then
            local modMask = tonumber(binding.modMask) or 0
            local key = tonumber(binding.key)
            if key then
                local keyState = getKeyPressState(key, currentModMask)
                if keyState.modMask == modMask and keyState.down then
                    if not entry.fired then
                        entry.fired = true
                        local command = normalizeCommand(binding.command)
                        if command ~= "" then
                            AA.DispatchCommand(command)
                            if AA.saved.macro_alert_on_press == true then
                                AA.alert(command, nil, { spam = true })
                            end
                        end
                    end
                else
                    entry.fired = false
                end
            else
                entry.fired = false
            end
        else
            entry.fired = false
        end
    end
end)
