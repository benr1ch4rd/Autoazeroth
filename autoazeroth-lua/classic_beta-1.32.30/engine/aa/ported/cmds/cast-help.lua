-- PORTED TO AA -- aa/ported/cmds/cast-help.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/cast-help.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "cast" then
        return
    end

    local lines = {
        "",
        "-------------",
        "",
        AA.colors.white .. "Standard casting",
        AA.colors.red .. "cast spellName/spellID",
        "",
        AA.colors.white .. "Specific target casting",
        AA.colors.red .. "cast [@unit] spellName/spellID",
        "",
        AA.colors.white .. "WoW units",
        AA.colors.green .. "@arena1/2/3/4/5",
        AA.colors.green .. "@party1/2/3",
        AA.colors.green .. "@target",
        AA.colors.green .. "@focus",
        AA.colors.green .. "@player",
        AA.colors.green .. "@cursor",
        AA.colors.green .. "@mouseover",
        "",
        AA.colors.white .. "Special units",
        AA.colors.green .. "@friendlyhealer" .. AA.colors.white .. " - friendly healer",
        AA.colors.green .. "@enemyhealer" .. AA.colors.white .. " - enemy healer",
        AA.colors.green .. "@tank" .. AA.colors.white .. " - friendly tank",
        AA.colors.green .. "@fdps" .. AA.colors.white .. " - first friendly dps found in party",
        AA.colors.green .. "@offdps" .. AA.colors.white .. " - enemy off dps",
        AA.colors.green .. "@partylowest" .. AA.colors.white .. " - lowest HP party member",
        AA.colors.green .. "@enemylowest" .. AA.colors.white .. " - lowest HP enemy",
        AA.colors.green .. "@bht" .. AA.colors.white .. " - best healing target",
        AA.colors.green .. "@CQ" .. AA.colors.white .. " - any party member name",
        "",
        AA.colors.white .. "Examples",
        AA.colors.red .. "cast [@partylowest] Void Shift",
        AA.colors.red .. "cast [@offdps] Mind Control",
        AA.colors.red .. "cast [@CQ] Power Infusion",
        "",
        "-------------",
        "",
    }

    for _, line in ipairs(lines) do
        AA.print(line)
    end
end)
