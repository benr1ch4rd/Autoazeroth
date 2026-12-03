-- PORTED TO AA -- aa/ported/dep/keycodes.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/keycodes.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local type = type

-- The packaged adapters accept Windows virtual-key codes on every client.
local platform = "win"
if AA.__unlocker ~= "noname" and type(IsMacClient) == "function" and IsMacClient() then
    platform = "mac"
end

if platform == "win" then
    AA.keycodes = {
        platform = "win",
        modifiers = {
            { label = "None", bit = 0 },
            { label = "CTRL", bit = 1 },
            { label = "SHIFT", bit = 2 },
            { label = "ALT", bit = 4 },
            { label = "WIN", bit = 8 }
        },
        modifierKeys = {
            ctrl = { left = 0xA2, right = 0xA3 },
            shift = { left = 0xA0, right = 0xA1 },
            alt = { left = 0xA4, right = 0xA5 },
            cmd = { left = 0x5B, right = 0x5C }
        },
        keys = {
            { label = "A", code = 0x41 },
            { label = "B", code = 0x42 },
            { label = "C", code = 0x43 },
            { label = "D", code = 0x44 },
            { label = "E", code = 0x45 },
            { label = "F", code = 0x46 },
            { label = "G", code = 0x47 },
            { label = "H", code = 0x48 },
            { label = "I", code = 0x49 },
            { label = "J", code = 0x4A },
            { label = "K", code = 0x4B },
            { label = "L", code = 0x4C },
            { label = "M", code = 0x4D },
            { label = "N", code = 0x4E },
            { label = "O", code = 0x4F },
            { label = "P", code = 0x50 },
            { label = "Q", code = 0x51 },
            { label = "R", code = 0x52 },
            { label = "S", code = 0x53 },
            { label = "T", code = 0x54 },
            { label = "U", code = 0x55 },
            { label = "V", code = 0x56 },
            { label = "W", code = 0x57 },
            { label = "X", code = 0x58 },
            { label = "Y", code = 0x59 },
            { label = "Z", code = 0x5A },

            { label = "0", code = 0x30 },
            { label = "1", code = 0x31 },
            { label = "2", code = 0x32 },
            { label = "3", code = 0x33 },
            { label = "4", code = 0x34 },
            { label = "5", code = 0x35 },
            { label = "6", code = 0x36 },
            { label = "7", code = 0x37 },
            { label = "8", code = 0x38 },
            { label = "9", code = 0x39 },

            { label = "NUM0", code = 0x60 },
            { label = "NUM1", code = 0x61 },
            { label = "NUM2", code = 0x62 },
            { label = "NUM3", code = 0x63 },
            { label = "NUM4", code = 0x64 },
            { label = "NUM5", code = 0x65 },
            { label = "NUM6", code = 0x66 },
            { label = "NUM7", code = 0x67 },
            { label = "NUM8", code = 0x68 },
            { label = "NUM9", code = 0x69 },
            { label = "NUM+", code = 0x6B },
            { label = "NUM-", code = 0x6D },

            { label = ";", code = 0xBA },
            { label = "'", code = 0xDE },
            { label = ",", code = 0xBC },
            { label = ".", code = 0xBE },
            { label = "/", code = 0xBF },
            { label = "[", code = 0xDB },
            { label = "]", code = 0xDD },
            { label = "\\", code = 0xDC },
            { label = "-", code = 0xBD },
            { label = "=", code = 0xBB },
            { label = "`", code = 0xC0 },

            { label = "F1", code = 0x70 },
            { label = "F2", code = 0x71 },
            { label = "F3", code = 0x72 },
            { label = "F4", code = 0x73 },
            { label = "F5", code = 0x74 },
            { label = "F6", code = 0x75 },
            { label = "F7", code = 0x76 },
            { label = "F8", code = 0x77 },
            { label = "F9", code = 0x78 },
            { label = "F10", code = 0x79 },
            { label = "F11", code = 0x7A },
            { label = "F12", code = 0x7B },

            -- Mouse side buttons (XBUTTON1/2). Avoid exposing MOUSE1/2 because they
            -- are used constantly for UI interaction and would be easy to misbind.
            { label = "MOUSE3", code = 0x04 },
            { label = "MOUSE4", code = 0x05 },
            { label = "MOUSE5", code = 0x06 },

            { label = "SPACE", code = 0x20 },
            { label = "TAB", code = 0x09 },
            { label = "ENTER", code = 0x0D },
            { label = "ESC", code = 0x1B },
            { label = "BACKSPACE", code = 0x08 },

            { label = "LEFT", code = 0x25 },
            { label = "RIGHT", code = 0x27 },
            { label = "DOWN", code = 0x28 },
            { label = "UP", code = 0x26 }
        }
    }
else
    AA.keycodes = {
        platform = "mac",
        modifiers = {
            { label = "None", bit = 0 },
            { label = "CTRL", bit = 1 },
            { label = "SHIFT", bit = 2 },
            { label = "ALT/OPT", bit = 4 },
            { label = "CMD", bit = 8 }
        },
        modifierKeys = {
            ctrl = { left = 59, right = 62 },
            shift = { left = 56, right = 60 },
            alt = { left = 58, right = 61 },
            cmd = { left = 55, right = 54 }
        },
        keys = {
            { label = "A", code = 0 },
            { label = "B", code = 11 },
            { label = "C", code = 8 },
            { label = "D", code = 2 },
            { label = "E", code = 14 },
            { label = "F", code = 3 },
            { label = "G", code = 5 },
            { label = "H", code = 4 },
            { label = "I", code = 34 },
            { label = "J", code = 38 },
            { label = "K", code = 40 },
            { label = "L", code = 37 },
            { label = "M", code = 46 },
            { label = "N", code = 45 },
            { label = "O", code = 31 },
            { label = "P", code = 35 },
            { label = "Q", code = 12 },
            { label = "R", code = 15 },
            { label = "S", code = 1 },
            { label = "T", code = 17 },
            { label = "U", code = 32 },
            { label = "V", code = 9 },
            { label = "W", code = 13 },
            { label = "X", code = 7 },
            { label = "Y", code = 16 },
            { label = "Z", code = 6 },

            { label = "0", code = 29 },
            { label = "1", code = 18 },
            { label = "2", code = 19 },
            { label = "3", code = 20 },
            { label = "4", code = 21 },
            { label = "5", code = 23 },
            { label = "6", code = 22 },
            { label = "7", code = 26 },
            { label = "8", code = 28 },
            { label = "9", code = 25 },

            { label = "NUM0", code = 82 },
            { label = "NUM1", code = 83 },
            { label = "NUM2", code = 84 },
            { label = "NUM3", code = 85 },
            { label = "NUM4", code = 86 },
            { label = "NUM5", code = 87 },
            { label = "NUM6", code = 88 },
            { label = "NUM7", code = 89 },
            { label = "NUM8", code = 91 },
            { label = "NUM9", code = 92 },
            { label = "NUM+", code = 69 },
            { label = "NUM-", code = 78 },

            { label = ";", code = 41 },
            { label = "'", code = 39 },
            { label = ",", code = 43 },
            { label = ".", code = 47 },
            { label = "/", code = 44 },
            { label = "[", code = 33 },
            { label = "]", code = 30 },
            { label = "\\", code = 42 },
            { label = "-", code = 27 },
            { label = "=", code = 24 },
            { label = "`", code = 50 },

            { label = "F1", code = 122 },
            { label = "F2", code = 120 },
            { label = "F3", code = 99 },
            { label = "F4", code = 118 },
            { label = "F5", code = 96 },
            { label = "F6", code = 97 },
            { label = "F7", code = 98 },
            { label = "F8", code = 100 },
            { label = "F9", code = 101 },
            { label = "F10", code = 109 },
            { label = "F11", code = 103 },
            { label = "F12", code = 111 },

            -- Mouse side buttons (encoded; see src/api/input/key_state.c).
            { label = "MOUSE3", code = 10002 },
            { label = "MOUSE4", code = 10003 },
            { label = "MOUSE5", code = 10004 },

            { label = "SPACE", code = 49 },
            { label = "TAB", code = 48 },
            { label = "ENTER", code = 36 },
            { label = "ESC", code = 53 },
            { label = "BACKSPACE", code = 51 },

            { label = "LEFT", code = 123 },
            { label = "RIGHT", code = 124 },
            { label = "DOWN", code = 125 },
            { label = "UP", code = 126 }
        }
    }
end
