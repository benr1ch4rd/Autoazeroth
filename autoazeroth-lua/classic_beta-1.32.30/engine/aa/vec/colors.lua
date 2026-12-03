--[[
    aalib/colors.lua -- Predefined Colors for the host
    ================================================
    RGBA color constants and utility functions.
    Colors are stored as {r, g, b, a} with values 0-1 (WoW standard).
    Uses static functions only (no metatables) for compatibility with
    the host module loader.

    Usage:
        local Colors = Host:Require('/scripts/aalib/colors')

        -- Predefined
        Colors.Red               --> {1, 0, 0, 1}
        Colors.alpha(Colors.Red, 0.5)   --> {1, 0, 0, 0.5}
        Colors.brighten(Colors.Red, 0.3) --> lighter red

        -- Custom
        local c = Colors.new(1, 0, 0)           -- red at full alpha
        local c = Colors.fromHex("#FF0000")      -- red from hex
        local c = Colors.fromHex("#FF000080")    -- red at 50% alpha
]]

local Colors = {}

---------------------------------------------------------------------------
-- Constructor
---------------------------------------------------------------------------

function Colors.new(r, g, b, a)
    return { r = r or 1, g = g or 1, b = b or 1, a = a or 1 }
end

---------------------------------------------------------------------------
-- Instance methods (static, take color as first arg)
---------------------------------------------------------------------------

function Colors.clone(c)
    return Colors.new(c.r, c.g, c.b, c.a)
end

function Colors.alpha(c, a)
    return Colors.new(c.r, c.g, c.b, a)
end

function Colors.setR(c, val)
    return Colors.new(val, c.g, c.b, c.a)
end

function Colors.setG(c, val)
    return Colors.new(c.r, val, c.b, c.a)
end

function Colors.setB(c, val)
    return Colors.new(c.r, c.g, val, c.a)
end

function Colors.lerp(a, b, t)
    return Colors.new(
        a.r + (b.r - a.r) * t,
        a.g + (b.g - a.g) * t,
        a.b + (b.b - a.b) * t,
        a.a + (b.a - a.a) * t
    )
end

function Colors.brighten(c, amount)
    amount = amount or 0.3
    return Colors.new(
        math.min(1, c.r + amount),
        math.min(1, c.g + amount),
        math.min(1, c.b + amount),
        c.a
    )
end

function Colors.darken(c, amount)
    amount = amount or 0.3
    return Colors.new(
        math.max(0, c.r - amount),
        math.max(0, c.g - amount),
        math.max(0, c.b - amount),
        c.a
    )
end

function Colors.toStringRGB(c)
    return string.format("%.2f %.2f %.2f", c.r, c.g, c.b)
end

function Colors.toStringRGBA(c)
    return string.format("%.2f %.2f %.2f %.2f", c.r, c.g, c.b, c.a)
end

function Colors.toHex(c)
    return string.format("#%02X%02X%02X",
        math.floor(c.r * 255 + 0.5),
        math.floor(c.g * 255 + 0.5),
        math.floor(c.b * 255 + 0.5)
    )
end

---------------------------------------------------------------------------
-- Static utilities
---------------------------------------------------------------------------

function Colors.fromHex(hex)
    hex = hex:gsub("^#", "")
    local r = tonumber(hex:sub(1, 2), 16) / 255
    local g = tonumber(hex:sub(3, 4), 16) / 255
    local b = tonumber(hex:sub(5, 6), 16) / 255
    local a = 1
    if #hex >= 8 then
        a = tonumber(hex:sub(7, 8), 16) / 255
    end
    return Colors.new(r, g, b, a)
end

function Colors.fromString(str)
    local r, g, b, a = str:match("([%d.]+)%s+([%d.]+)%s+([%d.]+)%s+([%d.]+)")
    if r then return Colors.new(tonumber(r), tonumber(g), tonumber(b), tonumber(a)) end
    r, g, b = str:match("([%d.]+)%s+([%d.]+)%s+([%d.]+)")
    if r then return Colors.new(tonumber(r), tonumber(g), tonumber(b)) end
    return Colors.new(1, 1, 1, 1)
end

---------------------------------------------------------------------------
-- Predefined Colors
---------------------------------------------------------------------------

-- Basics
Colors.White        = Colors.new(1, 1, 1, 1)
Colors.Black        = Colors.new(0, 0, 0, 1)
Colors.Transparent  = Colors.new(0, 0, 0, 0)

-- Primaries
Colors.Red          = Colors.new(1, 0, 0, 1)
Colors.Green        = Colors.new(0, 1, 0, 1)
Colors.Blue         = Colors.new(0, 0, 1, 1)

-- Secondaries
Colors.Yellow       = Colors.new(1, 1, 0, 1)
Colors.Cyan         = Colors.new(0, 1, 1, 1)
Colors.Magenta      = Colors.new(1, 0, 1, 1)
Colors.Orange       = Colors.new(1, 0.5, 0, 1)

-- Grayscale
Colors.Gray         = Colors.new(0.5, 0.5, 0.5, 1)
Colors.LightGray    = Colors.new(0.75, 0.75, 0.75, 1)
Colors.DarkGray     = Colors.new(0.25, 0.25, 0.25, 1)

-- Pastel
Colors.Pink         = Colors.new(1, 0.75, 0.8, 1)
Colors.LightBlue    = Colors.new(0.53, 0.81, 0.92, 1)
Colors.LightGreen   = Colors.new(0.56, 0.93, 0.56, 1)
Colors.LightYellow  = Colors.new(1, 1, 0.88, 1)
Colors.Lavender     = Colors.new(0.9, 0.9, 0.98, 1)
Colors.Peach        = Colors.new(1, 0.9, 0.7, 1)
Colors.Mint         = Colors.new(0.6, 1, 0.8, 1)

-- Deep / Rich
Colors.Crimson      = Colors.new(0.86, 0.08, 0.24, 1)
Colors.DarkRed      = Colors.new(0.55, 0, 0, 1)
Colors.DarkGreen    = Colors.new(0, 0.39, 0, 1)
Colors.DarkBlue     = Colors.new(0, 0, 0.55, 1)
Colors.Navy         = Colors.new(0, 0, 0.5, 1)
Colors.Teal         = Colors.new(0, 0.5, 0.5, 1)
Colors.Purple       = Colors.new(0.5, 0, 0.5, 1)
Colors.Indigo       = Colors.new(0.29, 0, 0.51, 1)
Colors.Maroon       = Colors.new(0.5, 0, 0, 1)
Colors.Olive        = Colors.new(0.5, 0.5, 0, 1)

-- WoW-inspired
Colors.Gold         = Colors.new(1, 0.84, 0, 1)
Colors.Bronze       = Colors.new(0.8, 0.5, 0.2, 1)
Colors.Silver       = Colors.new(0.75, 0.75, 0.75, 1)
Colors.Common       = Colors.new(1, 1, 1, 1)
Colors.Uncommon     = Colors.new(0.12, 1, 0, 1)
Colors.Rare         = Colors.new(0, 0.44, 0.87, 1)
Colors.Epic         = Colors.new(0.64, 0.21, 0.93, 1)
Colors.Legendary    = Colors.new(1, 0.68, 0, 1)
Colors.Artifact     = Colors.new(0.9, 0.8, 0.5, 1)
Colors.Heirloom     = Colors.new(0, 0.8, 1, 1)

-- WoW Class Colors
Colors.Warrior      = Colors.new(0.78, 0.61, 0.43, 1)
Colors.Paladin      = Colors.new(0.96, 0.55, 0.73, 1)
Colors.Hunter       = Colors.new(0.67, 0.83, 0.45, 1)
Colors.Rogue        = Colors.new(1, 0.96, 0.41, 1)
Colors.Priest       = Colors.new(1, 1, 1, 1)
Colors.DeathKnight  = Colors.new(0.77, 0.12, 0.23, 1)
Colors.Shaman       = Colors.new(0, 0.44, 0.87, 1)
Colors.Mage         = Colors.new(0.25, 0.78, 0.92, 1)
Colors.Warlock      = Colors.new(0.53, 0.53, 0.93, 1)
Colors.Monk         = Colors.new(0, 1, 0.59, 1)
Colors.Druid        = Colors.new(1, 0.49, 0.04, 1)
Colors.DemonHunter  = Colors.new(0.64, 0.19, 0.79, 1)
Colors.Evoker       = Colors.new(0.2, 0.58, 0.5, 1)

-- WoW Faction
Colors.Alliance     = Colors.new(0.1, 0.27, 0.69, 1)
Colors.Horde        = Colors.new(0.82, 0.09, 0.12, 1)

-- Status / Utility
Colors.Health       = Colors.new(0, 0.8, 0.2, 1)
Colors.Mana         = Colors.new(0.2, 0.4, 1, 1)
Colors.Energy       = Colors.new(1, 0.9, 0.3, 1)
Colors.Rage         = Colors.new(1, 0.2, 0.1, 1)
Colors.Warning      = Colors.new(1, 0.6, 0, 1)
Colors.Danger       = Colors.new(1, 0.2, 0.2, 1)
Colors.Success      = Colors.new(0.2, 0.8, 0.2, 1)
Colors.Info         = Colors.new(0.3, 0.5, 0.9, 1)
Colors.Highlight    = Colors.new(1, 1, 0.5, 1)

-- Transparent variants
Colors.White_a50    = Colors.new(1, 1, 1, 0.5)
Colors.White_a25    = Colors.new(1, 1, 1, 0.25)
Colors.Red_a50      = Colors.new(1, 0, 0, 0.5)
Colors.Green_a50    = Colors.new(0, 1, 0, 0.5)
Colors.Blue_a50     = Colors.new(0, 0, 1, 0.5)
Colors.Yellow_a50   = Colors.new(1, 1, 0, 0.5)
Colors.Orange_a50   = Colors.new(1, 0.5, 0, 0.5)
Colors.Purple_a50   = Colors.new(0.5, 0, 0.5, 0.5)
Colors.Gold_a50     = Colors.new(1, 0.84, 0, 0.5)

return Colors
