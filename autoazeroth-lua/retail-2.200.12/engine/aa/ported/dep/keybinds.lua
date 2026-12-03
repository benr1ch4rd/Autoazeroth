-- PORTED TO AA -- aa/ported/dep/keybinds.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/keybinds.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local MULTI_BAR_SLOTS = {}
for i = 1, 12 do
    MULTI_BAR_SLOTS[60 + i] = "MULTIACTIONBAR1BUTTON" .. i
end
for i = 1, 12 do
    MULTI_BAR_SLOTS[48 + i] = "MULTIACTIONBAR2BUTTON" .. i
end
for i = 1, 12 do
    MULTI_BAR_SLOTS[24 + i] = "MULTIACTIONBAR3BUTTON" .. i
end
for i = 1, 12 do
    MULTI_BAR_SLOTS[36 + i] = "MULTIACTIONBAR4BUTTON" .. i
end
for i = 1, 12 do
    MULTI_BAR_SLOTS[144 + i] = "MULTIACTIONBAR5BUTTON" .. i
end
for i = 1, 12 do
    MULTI_BAR_SLOTS[156 + i] = "MULTIACTIONBAR6BUTTON" .. i
end
for i = 1, 12 do
    MULTI_BAR_SLOTS[168 + i] = "MULTIACTIONBAR7BUTTON" .. i
end
for i = 1, 12 do
    MULTI_BAR_SLOTS[180 + i] = "MULTIACTIONBAR8BUTTON" .. i
end

local MAC_KEYCODES = {
    ["1"] = 18, ["2"] = 19, ["3"] = 20, ["4"] = 21, ["5"] = 23, ["6"] = 22,
    ["7"] = 26, ["8"] = 28, ["9"] = 25, ["0"] = 29, ["-"] = 27, ["="] = 24,
    A = 0, B = 11, C = 8, D = 2, E = 14, F = 3, G = 5, H = 4, I = 34, J = 38,
    K = 40, L = 37, M = 46, N = 45, O = 31, P = 35, Q = 12, R = 15, S = 1, T = 17,
    U = 32, V = 9, W = 13, X = 7, Y = 16, Z = 6,
    F1 = 122, F2 = 120, F3 = 99, F4 = 118, F5 = 96, F6 = 97,
    F7 = 98, F8 = 100, F9 = 101, F10 = 109, F11 = 103, F12 = 111,
    SPACE = 49, TAB = 48, ESCAPE = 53, ENTER = 36,
    ["`"] = 50, ["["] = 33, ["]"] = 30, ["\\"] = 42, [";"] = 41, ["'"] = 39,
    [","] = 43, ["."] = 47, ["/"] = 44,
    NUMPAD0 = 82, NUMPAD1 = 83, NUMPAD2 = 84, NUMPAD3 = 85, NUMPAD4 = 86,
    NUMPAD5 = 87, NUMPAD6 = 88, NUMPAD7 = 89, NUMPAD8 = 91, NUMPAD9 = 92,
    NUMPADDECIMAL = 65, NUMPADPLUS = 69, NUMPADMINUS = 78,
    NUMPADMULTIPLY = 67, NUMPADDIVIDE = 75,
}

local function baseKey(binding)
    return binding:match("[^%-]+$")
end

local keybindMap = {}

local function addSlot(map, slot, cmd)
    if not HasAction(slot) then
        return 0
    end
    local actionType, id = GetActionInfo(slot)
    if actionType ~= "spell" or not id or map[id] then
        return 0
    end
    local key = GetBindingKey(cmd)
    if not key then
        return 0
    end
    map[id] = { cmd = cmd, keyCode = MAC_KEYCODES[baseKey(key)] }
    return 1
end

local function rebuildKeybindMap()
    local map = {}
    local count = 0

    for i = 1, 12 do
        local button = getfenv(1)["ActionButton" .. i]
        if button and button.action then
            count = count + addSlot(map, button.action, "ACTIONBUTTON" .. i)
        end
    end

    for slot, cmd in pairs(MULTI_BAR_SLOTS) do
        count = count + addSlot(map, slot, cmd)
    end

    keybindMap = map
    AA.debug.spell("Rebuilt " .. count .. " bindings")
end

AA.GetKeybind = function(spellID)
    return keybindMap[spellID]
end

local function deferRebuild()
    AA.After(5, rebuildKeybindMap)
end

rebuildKeybindMap()
AA.onEvent(deferRebuild, "PLAYER_ENTERING_WORLD")
AA.onEvent(deferRebuild, "UPDATE_BINDINGS")
AA.onEvent(deferRebuild, "ACTIVE_TALENT_GROUP_CHANGED")