-- adapters/daemonic/autoload-AutoAzerothV2.lua
-- Daemonic entry point (DEV, plaintext). Daemonic runs autoload-*.lua from its
-- exe directory with the `dmc` handle as vararg #1.
--
-- Deploy: this file beside Daemonic's exe, and the bot tree at
--     <exe dir>\AutoAzerothV2\<flavour>\{boot.lua, aa\, adapters\}
-- Paths are exe-relative (no leading slash), per the measured Daemonic rules.
--
-- Injection can land before the world exists, so poll dmc.IsInWorld() first
-- (C_Timer is not ready until then either, so the poll is OnUpdate-free: we
-- retry from a frame OnUpdate until the world is up).
local dmc = ...
if (not dmc) or (not dmc.IsInWorld) then return end

local FLAVOUR = "classic_beta"                      -- WoW: Forever
local ROOT = "AutoAzerothV2/" .. FLAVOUR .. "/"

local function say(msg) pcall(print, "|cffFFD100[AA daemonic]|r " .. tostring(msg)) end

local function boot()
    local src = dmc.ReadFile(ROOT .. "adapters/daemonic/payload.lua")
    if type(src) ~= "string" or src == "" then
        say("|cffFF4545cannot read|r " .. ROOT .. "adapters/daemonic/payload.lua")
        return
    end
    local chunk, err = loadstring(src, "@daemonic-payload")
    if not chunk then say("|cffFF4545payload compile failed:|r " .. tostring(err)); return end
    local ok, perr = pcall(chunk, dmc, ROOT)
    if not ok then say("|cffFF4545boot failed:|r " .. tostring(perr)) end
end

local function waitForWorld()
    if dmc.IsInWorld() and C_Timer and C_Timer.After then
        boot()
        return
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0.25, waitForWorld)
    else
        -- no timer yet: a frame ticker is the only thing guaranteed to exist
        local f = CreateFrame and CreateFrame("Frame")
        if f then
            f:SetScript("OnUpdate", function(self)
                if dmc.IsInWorld() and C_Timer and C_Timer.After then
                    self:SetScript("OnUpdate", nil)
                    boot()
                end
            end)
        end
    end
end

waitForWorld()
