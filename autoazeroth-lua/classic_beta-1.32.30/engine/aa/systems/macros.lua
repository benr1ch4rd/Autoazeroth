-- aa/systems/macros.lua
-- Ships three ready-made bot-control macros so a customer has /aa start|stop|pause
-- one click away without writing a macro. Global (account-wide) so one set covers
-- every character, and created ONCE (a config flag) so a user who deletes them is
-- not overruled next login.
local Host, AA = ...

local Macros = { name = "Macros" }

-- name -> body + icon. Icons are stock texture names (no path); if one is ever
-- missing the macro is still created with a default icon.
local WANT = {
    { name = "AA Start", body = "/aa start", icon = "Ability_Warrior_Charge" },
    { name = "AA Stop",  body = "/aa stop",  icon = "Spell_Frost_Stun" },
    { name = "AA Pause", body = "/aa pause", icon = "Spell_Nature_TimeStop" },
}

-- Create any missing macro. Returns true only when the macro API was actually
-- usable (so the caller knows whether to mark the one-time create done). Every
-- call is guarded: CreateMacro is protected in combat, and a full macro tab just
-- means we skip rather than error.
local function ensure()
    if not (CreateMacro and GetMacroIndexByName) then return false end
    if InCombatLockdown and InCombatLockdown() then return false end
    for _, m in ipairs(WANT) do
        local ok, idx = pcall(GetMacroIndexByName, m.name)
        if ok and (not idx or idx == 0) then
            -- perCharacter = false (last arg): global account-wide macro, one set
            -- for every character. Guarded above -- a full 120-slot tab just skips.
            pcall(function() CreateMacro(m.name, m.icon, m.body, false) end)
        end
    end
    return true
end

function Macros:Init()
    if AA.Config and AA.Config:Get("macros.autocreated", false) then return end
    local function attempt()
        -- Only mark done once the API was ready and we actually ran -- otherwise
        -- an early call (macro frame not up yet at login) would set the flag and
        -- the retry below would never create anything.
        if ensure() and AA.Config then AA.Config:Set("macros.autocreated", true) end
    end
    pcall(attempt)
    -- The macro frame can be slow to be usable right at login; one retry covers it.
    if C_Timer and C_Timer.After then
        pcall(function() C_Timer.After(3, function() pcall(attempt) end) end)
    end
    AA.Log:Debug("Macros", "ready")
end

AA.Macros = Macros
return Macros
