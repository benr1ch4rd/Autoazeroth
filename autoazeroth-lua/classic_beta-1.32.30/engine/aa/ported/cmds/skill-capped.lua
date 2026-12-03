-- PORTED TO AA -- aa/ported/cmds/skill-capped.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/skill-capped.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local CopyToClipboard = AA.protected.CopyToClipboard

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "skillcapped" then
        return
    end

    local _, battleTag = BNGetInfo()
    if not battleTag or battleTag == "" then
        AA.print(AA.colors.red .. "Error: Could not retrieve Battle.net ID. Make sure you're logged in to Battle.net.")
        return
    end

    local configString = "rvtcediricvte"
    
    local concatenated = battleTag .. configString
    local encoded = AA.base64.encode(concatenated)
    
    if CopyToClipboard then
        CopyToClipboard(encoded)
        AA.alert({ message = AA.colors.green .. "Skill Capped import string copied to clipboard!" })
    end
    
    AA.print(AA.colors.blue .. "Skill Capped Import String for " .. AA.colors.red .. battleTag .. ":")
    AA.print(AA.colors.yellow .. encoded)
end)
