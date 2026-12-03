-- PORTED TO AA -- aa/ported/dep/font.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/font.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...;

local FileExists = AA.FileExists
local ReadFile = AA.ReadFile

local uppercaseLetters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
local lowercaseLetters = "abcdefghijklmnopqrstuvwxyz"
local digits = "0123456789"
local allChars = uppercaseLetters .. lowercaseLetters .. digits
local lettersOnly = uppercaseLetters .. lowercaseLetters

string.random = function(length, lettersOnlyFlag)
    local result = {}
    local charset = (lettersOnlyFlag and lettersOnly) or allChars

    for i = 1, length do
        local randomIndex = math.random(#charset)
        result[i] = string.sub(charset, randomIndex, randomIndex)
    end

    return table.concat(result)
end

local localeFontFallbacks = {
    zhCN = "Fonts\\ARKai_T.TTF",
    zhTW = "Fonts\\bHEI00M.ttf",
    koKR = "Fonts\\2002B.TTF",
    ruRU = "Fonts\\FRIZQT__.TTF",
}

-- The same per-flavour name as aa/ported/utils/config.lua.
local function engineConfigName()
    local major = tonumber(tostring(GetBuildInfo and (GetBuildInfo()) or ""):match("^(%d+)"))
    if major and major < 9 then
        return "autoazeroth-engine-classic.json"
    end
    return "autoazeroth-engine.json"
end

local function getSavedLanguage()
    local configDir = AA.__unlocker == "noname" and "/configs" or "configs"
    local configPath = configDir .. "/" .. engineConfigName()
    if not FileExists(configPath) then
        return nil
    end
    local raw = ReadFile(configPath)
    if not raw or #raw == 0 then
        return nil
    end
    local dec = AA.decrypt2(raw)
    if not dec then
        return nil
    end
    local cfg = AA.decode(dec)
    if not cfg then
        return nil
    end
    local gui = cfg.gui
    local workspace = gui and gui.workspace_engine
    return workspace and workspace.language
end

local savedLanguage = getSavedLanguage()

local function fontPathLoads(path)
    local font = CreateFont(string.random(10))
    if not pcall(font.SetFont, font, path, 12, "") then
        return false
    end

    local fontPath, fontSize = font:GetFont()
    return fontPath and fontSize and fontSize > 0
end

local function getAvailableFont()
    if savedLanguage == "cn" then
        return localeFontFallbacks.zhCN
    end

    local localeFont = localeFontFallbacks[GetLocale()]
    if localeFont then
        return localeFont
    end

    local montserratMedium = "Fonts\\Montserrat-Medium.ttf"
    if fontPathLoads(montserratMedium) then
        return montserratMedium
    end

    local lsm = LibStub and LibStub("LibSharedMedia-3.0", true)
    if lsm then
        local fontList = lsm:List("font")
        for i = 1, #fontList do
            local fontName = fontList[i]
            if fontName:lower():find("montserrat") then
                return lsm:Fetch("font", fontName)
            end
        end

        for i = 1, #fontList do
            local fontName = fontList[i]
            if fontName:lower():find("prototype") then
                return lsm:Fetch("font", fontName)
            end
        end
    end

    return "Fonts\\FRIZQT__.TTF"
end
AA._font = getAvailableFont()

local function getAvailableBoldFont()
    if savedLanguage == "cn" then
        return localeFontFallbacks.zhCN
    end

    local localeFont = localeFontFallbacks[GetLocale()]
    if localeFont then
        return localeFont
    end

    local montserratBold = "Fonts\\Montserrat-ExtraBold.ttf"
    if fontPathLoads(montserratBold) then
        return montserratBold
    end

    local lsm = LibStub and LibStub("LibSharedMedia-3.0", true)
    if lsm then
        local fontList = lsm:List("font")
        for i = 1, #fontList do
            local fontName = fontList[i]
            if fontName:lower():find("prototype") then
                local lsmFontPath = lsm:Fetch("font", fontName)
                if lsmFontPath and fontPathLoads(lsmFontPath) then
                    return lsmFontPath
                end
            end
        end
    end

    local openSansBold = "Fonts\\OpenSans-Bold.ttf"
    if fontPathLoads(openSansBold) then
        return openSansBold
    end

    return "Fonts\\FRIZQT__.TTF"
end
AA._font_bold = getAvailableBoldFont()

local fontCache = {}
AA.createFont = function(size, flags)
    size = size or 12
    flags = flags or ""
    
    local cacheKey = tostring(size) .. "|" .. flags
    if fontCache[cacheKey] then
        return fontCache[cacheKey]
    end
    
    local font = CreateFont(string.random(10))
    font:SetFont(AA._font_bold, size, flags)

    local fontPath, fontSize = font:GetFont()
    if not fontPath or fontSize == 0 then
        font:SetFont("Fonts\\FRIZQT__.TTF", size, flags)
    end

	fontCache[cacheKey] = font
    
	return font
end
