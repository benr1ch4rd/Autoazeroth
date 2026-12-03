-- PORTED TO AA -- aa/ported/dep/init.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/init.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local BLACK = "|cFF050505"
local WHITE = "|cFFFFFFFF"
local RESET = "|r"

AA.id = {}
AA.gcd = 1.5
AA.gcdRemains = 1.5
AA.spellCastBuffer = 0.3
AA.time = GetTime()

AA.retail = WOW_PROJECT_ID == 1
AA.classic_era = WOW_PROJECT_ID == 2
AA.tbc = WOW_PROJECT_ID == 5
AA.mop = WOW_PROJECT_ID == 19

local loc = GetLocale()
AA.locale = (loc == "zhCN" or loc == "zhTW") and "cn" or "en"

local logoTxtPath = "Textures\\lg"
AA.logoTexturePath = logoTxtPath

if AA.TextureExists(logoTxtPath) then
    AA.logoTxt = "|T" .. logoTxtPath .. ":14:14:1:0|t"
    AA.ENGINE_LABEL = BLACK .. "[" .. AA.logoTxt .. BLACK .. "]" .. RESET

    AA.GetLogo = function(width, height, xOffset, yOffset)
        width = width or 16
        height = height or 16
        xOffset = xOffset or 0
        yOffset = yOffset or 0
        return string.format("|T%s:%d:%d:%d:%d|t",
                logoTxtPath, width, height, xOffset, yOffset)
    end
else
    AA.ENGINE_LABEL = WHITE .. "[" .. BLACK .. "ENGINE" .. WHITE .. "]" .. RESET
end
