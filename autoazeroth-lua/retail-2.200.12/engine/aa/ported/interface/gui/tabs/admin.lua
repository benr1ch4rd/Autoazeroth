-- PORTED TO AA -- aa/ported/interface/gui/tabs/admin.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/admin.lua.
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

local inited = false
local function init()
    local developer = AA.workspace:Tab(AA.t("developer"))

    developer:Text({
        text = AA.colors.gray .. "Version: 2026.06.25.1",
        size = 9,
        paddingBottom = 5
    })

    developer:Checkbox({
        text = AA.t("enable_auto_mana_track"),
        var = "arena_auto_mana_track",
        default = false
    })

    developer:Sep()

    developer:Checkbox({
        text = AA.t("enable_debug_alerts"),
        var = "debug_alerts",
        default = false
    })

    developer:Checkbox({
        text = AA.t("enable_debug_prints"),
        var = "debug_prints",
        default = false
    })

    developer:Checkbox({
        text = AA.t("enable_debug_drawings"),
        var = "debug_drawings",
        default = false
    })

    developer:Checkbox({
        text = AA.t("show_debug_stack"),
        var = "debug_stack",
        default = false,
    })

    developer:Sep()

    developer:Dropdown({
        var = "debug_category_spell",
        multi = true,
        tooltip = AA.t("debug_spell_tooltip"),
        options = {
            { label = AA.colors.white .. "default", value = "default" },
            { label = AA.colors.red .. "attack", value = "attack" },
            { label = AA.colors.green .. "heal", value = "heal" },
            { label = AA.colors.yellow .. "beneficial", value = "beneficial" },
            { label = AA.colors.evoker .. "defensive", value = "defensive" },
            { label = AA.colors.druid .. "offensive", value = "offensive" },
            { label = AA.colors.dh .. "evade", value = "evade" },
            { label = AA.colors.blue .. "dispel", value = "dispel" },
            { label = AA.colors.pink .. "cc", value = "cc" },
            { label = AA.colors.rogue .. "item", value = "item" },
        },
        default = {
            "default",
            "attack",
            "heal",
            "beneficial",
            "defensive",
            "offensive",
            "evade",
            "dispel",
            "cc",
            "item",
        },
        placeholder = AA.t("debug_spell_placeholder"),
        header = AA.t("debug_spell_header"),
    })

    developer:Dropdown({
        var = "debug_category_framework",
        multi = true,
        tooltip = AA.t("debug_framework_tooltip"),
        options = {
            { label = AA.colors.blue .. "pve", value = "pve" },
            { label = AA.colors.orange .. "interrupt", value = "interrupt" },
            { label = AA.colors.monk .. "cooldown", value = "cooldown" },
            { label = AA.colors.rogue .. "fake", value = "fake" },
            { label = AA.colors.white .. "immunity", value = "immunity" },
            { label = AA.colors.white .. "analytics", value = "analytics" },
            { label = AA.colors.white .. "config", value = "config" },
            { label = AA.colors.white .. "spell", value = "spell" },
            { label = AA.colors.white .. "unit", value = "unit" },
            { label = AA.colors.white .. "object", value = "object" },
            { label = AA.colors.white .. "combatlog", value = "combatlog" },
            { label = AA.colors.white .. "dep", value = "dep" },
            { label = AA.colors.white .. "actor", value = "actor" },
            { label = AA.colors.white .. "inspect", value = "inspect" },
            { label = AA.colors.white .. "control", value = "control" },
            { label = AA.colors.white .. "aura", value = "aura" },
            { label = AA.colors.shaman .. "bgbot", value = "bgbot" },
        },
        default = {
            "pve",
            "interrupt",
            "combatlog",
            "fake",
            "unit",
            "spell",
            "object",
            "aura",
            "bgbot",
        },
        placeholder = AA.t("debug_framework_placeholder"),
        header = AA.t("debug_framework_header"),
    })
    
    developer:Sep()
    
    developer:Dropdown({
        var = "profiler_sort_mode",
        default = "total_time",
        tooltip = AA.t("tooltip_profiler_sort"),
        options = {
            { label = AA.colors.green .. AA.t("total_time"), value = "total_time", tooltip = AA.t("profiler_tooltip_total") },
            { label = AA.colors.yellow .. AA.t("avg_time_per_call"), value = "avg_per_call", tooltip = AA.t("profiler_tooltip_avg") },
            { label = AA.colors.cyan .. AA.t("call_count"), value = "call_count", tooltip = AA.t("profiler_tooltip_count") },
            { label = AA.colors.red .. AA.t("max_single_call"), value = "max_call", tooltip = AA.t("profiler_tooltip_max") },
        },
        placeholder = AA.colors.white .. AA.t("profiler_placeholder"),
        header = AA.colors.white .. AA.t("profiler_sort_mode"),
        size = 16,
    })
end

AA.onTick(function()
    if not AA.workspace then
        return
    end

    if not AA.__dev then
        return
    end

    if inited then
        return
    end

    init()
    inited = true
end)
