-- PORTED TO AA -- aa/ported/interface/gui/tabs/help.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/help.lua.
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

local help = AA.workspace:Tab(AA.t("help_tab"))

help:Text({
    text = AA.t("commands_title"),
    size = 12,
    paddingBottom = 5
})

local commands = {
    { cmd = "ui", desc = "cmd_open_ui" },
    { cmd = "resetui", desc = "cmd_reset_ui_position" },
    { cmd = "macros", desc = "cmd_open_macros" },
    { cmd = "clearconfig", desc = "cmd_reset_config" },
    { cmd = "burst", desc = "cmd_toggle_burst" },
    { cmd = "bloom", desc = "cmd_toggle_bloom" },
    { cmd = "flee", desc = "cmd_toggle_flee" },
    { cmd = "follow", desc = "cmd_toggle_follow" },
}

if C_Map and C_Map.HasUserWaypoint and C_Map.GetUserWaypoint then
    table.insert(commands, { cmd = "follow pin", desc = "cmd_follow_pin" })
end

if C_SuperTrack then
    table.insert(commands, { cmd = "follow track", desc = "cmd_follow_track" })
end

local remainingCommands = {
    { cmd = "om", desc = "cmd_open_object_manager" },
    { cmd = "toggle/on/off", desc = "cmd_enable_disable_rotation" },
    { cmd = "afk", desc = "cmd_toggle_afk" },
    { cmd = "cast", desc = "cmd_manual_cast_help" },
    { cmd = "bgbot", desc = "cmd_toggle_bgbot" },
    { cmd = "trinket", desc = "cmd_safe_trinket" },
    { cmd = "drink", desc = "cmd_toggle_drink" },
    { cmd = "skillcapped", desc = "cmd_generate_skillcapped" },
}

if not AA.tbc then
    table.insert(remainingCommands, 6, { cmd = "autoqueue", desc = "cmd_toggle_autoqueue" })
end

for _, command in ipairs(remainingCommands) do
    table.insert(commands, command)
end

for _, command in ipairs(commands) do
    help:Text({
        text = AA.colors.green .. command.cmd
    })

    help:Text({
        text = AA.colors.gray .. AA.t(command.desc),
        size = 8,
        paddingBottom = 5
    })
end

help:Sep()

help:Text({
    text = AA.t("manual_cast_title"),
    size = 12,
    paddingBottom = 5
})

help:Text({
    text = AA.t("manual_cast_standard"),
    paddingBottom = 3
})

help:Text({
    text = AA.colors.green .. "cast spellName/spellID",
    size = 8,
    paddingBottom = 10,
    paddingLeft = 10
})

help:Text({
    text = AA.t("manual_cast_specific"),
    paddingBottom = 3
})

help:Text({
    text = AA.colors.green .. "cast [@unit] spellName/spellID",
    size = 8,
    paddingBottom = 10,
    paddingLeft = 10
})

help:Text({
    text = AA.t("manual_cast_wow_units"),
    paddingBottom = 3
})

local wowUnits = {
    "@arena1/2/3/4/5",
    "@party1/2/3",
    "@target",
    "@focus",
    "@player",
    "@cursor",
    "@mouseover",
}

for _, unit in ipairs(wowUnits) do
    help:Text({
        text = AA.colors.green .. unit,
        size = 8,
        paddingLeft = 10
    })
end

help:Text({
    text = "",
    paddingBottom = 5
})

help:Text({
    text = AA.t("manual_cast_special_units"),
    paddingBottom = 3
})

local specialUnits = {
    { unit = "@friendlyhealer", desc = "manual_cast_friendly_healer" },
    { unit = "@enemyhealer", desc = "manual_cast_enemy_healer" },
    { unit = "@tank", desc = "manual_cast_tank" },
    { unit = "@fdps", desc = "manual_cast_fdps" },
    { unit = "@offdps", desc = "manual_cast_offdps" },
    { unit = "@partylowest", desc = "manual_cast_partylowest" },
    { unit = "@enemylowest", desc = "manual_cast_enemylowest" },
    { unit = "@bht", desc = "manual_cast_bht" },
    { unit = "@CQ", desc = "manual_cast_anyname" },
}

for _, unitInfo in ipairs(specialUnits) do
    help:Text({
        text = AA.colors.green .. unitInfo.unit .. AA.colors.gray .. " - " .. AA.t(unitInfo.desc),
        size = 8,
        paddingLeft = 10
    })
end

help:Text({
    text = "",
    paddingBottom = 5
})

help:Text({
    text = AA.t("manual_cast_examples"),
    paddingBottom = 3
})

local examples = {
    "cast [@partylowest] Void Shift",
    "cast [@offdps] Mind Control",
    "cast [@CQ] Power Infusion",
}

for _, example in ipairs(examples) do
    help:Text({
        text = AA.colors.green .. example,
        size = 8,
        paddingLeft = 10
    })
end
