-- PORTED TO AA -- aa/ported/cmds/help.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/help.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "help" and arg ~= "" then
        return
    end

    local lines = {
        "",
        "-------------",
        "",
        AA.colors.white .. AA.t("help_possible_commands"),
    }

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
        table.insert(lines, AA.colors.red .. command.cmd .. AA.colors.white .. " - " .. AA.t(command.desc))
    end

    table.insert(lines, "")

    if AA.__dev then
        table.insert(lines, AA.colors.white .. AA.t("help_possible_dev_commands"))

        local devCommands = {
            { cmd = "inspector", desc = "cmd_dev_inspector" },
            { cmd = "profiler", desc = "cmd_dev_profiler" },
            { cmd = "profiler stacks", desc = "cmd_dev_profiler_stacks" },
            { cmd = "tickprofiler", desc = "cmd_dev_tick_profiler" },
            { cmd = "drawprofiler", desc = "cmd_dev_draw_profiler" },
            { cmd = "spellprofiler", desc = "cmd_dev_spell_profiler" },
            { cmd = "eventprofiler", desc = "cmd_dev_event_profiler" },
            { cmd = "track mana", desc = "cmd_dev_track_mana" },
        }

        for _, command in ipairs(devCommands) do
            table.insert(lines, AA.colors.red .. command.cmd .. AA.colors.white .. " - " .. AA.t(command.desc))
        end

        table.insert(lines, "")
    end

    table.insert(lines, "-------------")
    table.insert(lines, "")

    for _, line in ipairs(lines) do
        AA.print(line)
    end
end)
