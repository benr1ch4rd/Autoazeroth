-- PORTED TO AA -- aa/ported/interface/gui/tabs/targeting.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/targeting.lua.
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

local targeting = AA.workspace:Tab(AA.t("targeting"))

targeting:Text({
    text = AA.t("general"),
    size = 12,
    paddingBottom = 5
})

local autoTargetIcon = [[Interface\Icons\Ability_Hunter_AimedShot]]
local autoFocusIcon = [[Interface\Icons\Spell_Holy_MindVision]]
local autoTargetIconTxt = AA.textureEscape(autoTargetIcon, 20)
local autoFocusIconTxt = AA.textureEscape(autoFocusIcon, 20)

targeting:Row(function(row)
    row:Checkbox({
        text = autoTargetIconTxt .. AA.t("auto_target"),
        var = "misc_auto_target",
        default = false,
        tooltip = AA.t("tooltip_auto_target"),
    })

    row:Checkbox({
        text = autoFocusIconTxt .. AA.t("auto_focus"),
        var = "misc_auto_focus",
        default = false,
        tooltip = AA.t("tooltip_auto_focus"),
    })
end)

local pauseIconTxt = AA.textureEscape(16572, 20)
targeting:Checkbox({
    text = pauseIconTxt .. AA.t("pause_auto_target"),
    var = "misc_auto_target_pause_friendly",
    default = false,
    tooltip = AA.t("tooltip_pause_auto_target")
})

targeting:Checkbox({
    text = AA.t("show_targeting_status"),
    var = "targeting_status_frame",
    default = false,
    tooltip = AA.t("tooltip_targeting_status")
})

targeting:Sep()

targeting:Text({
    text = AA.t("pvp"),
    size = 12,
    paddingBottom = 5
})

targeting:Checkbox({
    text = AA.t("trust_teammates"),
    var = "trust_teammate_targeting",
    default = true,
    tooltip = AA.t("tooltip_trust_teammates"),
})

targeting:Dropdown({
    var = "arena_target_priority",
    tooltip = AA.t("tooltip_arena_priority"),
    options = {
        { label = AA.colors.gray .. AA.t("none"), value = "none" },
        { label = AA.colors.red .. AA.t("arena1"), value = "arena1" },
        { label = AA.colors.yellow .. AA.t("arena2"), value = "arena2" },
        { label = AA.colors.blue .. AA.t("arena3"), value = "arena3" },
        { label = AA.colors.purple .. AA.t("arena4"), value = "arena4" },
        { label = AA.colors.orange .. AA.t("arena5"), value = "arena5" }
    },
    default = "none",
    header = AA.t("arena_target_priority"),
})

targeting:Sep()

targeting:Text({
    text = AA.t("pve"),
    size = 12,
    paddingBottom = 5
})

targeting:Slider({
    text = AA.t("pve_ttd_threshold"),
    var = "pve_ttd_threshold",
    min = 1,
    max = 30,
    step = 1,
    default = 8,
    valueType = "s",
    tooltip = AA.t("tooltip_ttd_threshold")
})

local prioEnemiesList = {
    [AA.id.npc.VOID_EMISSARY] = { name = "Void Emissary" },
    [AA.id.npc.OPPRESIVE_BANNER] = { name = "Oppressive Banner" },
    [220368] = { name = "Failed Batch" },
    [219301] = { name = "Brew Drop" },
    [179733] = { name = "Invigorating Fish Stick" },
    [164185] = { name = "Echelon" },
    [236190] = { name = "Frenzied Mite" },
}

targeting:List({
    text = AA.t("priority_enemies"),
    var = "priority_enemies",
    listType = "number",
    lastUpdated = "22 Sep",
    fields = {
        {
            key = "name",
            label = AA.t("field_name"),
            type = "input",
            inputMode = "text",
            description = AA.t("desc_priority_enemy"),
            default = AA.t("default_priority_enemy")
        }
    },
    defaultList = prioEnemiesList
})

local targetingStatusFrame = AA.workspace:StatusFrame({
    fontSize = 10,
    maxWidth = 120,
    colors = {
        background = { 21, 21, 21, 0.45 },
    },
    column = true,
})

local arenaTargetColors = {
    none = AA.colors.gray .. AA.t("none") .. "|r",
    arena1 = AA.colors.red .. AA.t("arena1") .. "|r",
    arena2 = AA.colors.yellow .. AA.t("arena2") .. "|r",
    arena3 = AA.colors.blue .. AA.t("arena3") .. "|r",
    arena4 = AA.colors.purple .. AA.t("arena4") .. "|r",
    arena5 = AA.colors.orange .. AA.t("arena5") .. "|r"
}

local arenaTargetOrder = { "none", "arena1", "arena2", "arena3", "arena4", "arena5" }

targetingStatusFrame:Button({
    var = "misc_auto_target",
    text = {
        enabled = AA.colors.green .. AA.t("auto_target_on") .. "|r",
        disabled = AA.colors.red .. AA.t("auto_target_off") .. "|r",
    },
    texture = autoTargetIcon,
    size = 25,
    textSize = 8,
})

targetingStatusFrame:Button({
    var = "misc_auto_focus",
    text = {
        enabled = AA.colors.green .. AA.t("auto_focus_on") .. "|r",
        disabled = AA.colors.red .. AA.t("auto_focus_off") .. "|r",
    },
    texture = autoFocusIcon,
    size = 25,
    textSize = 8,
})

targetingStatusFrame:String({
    var = "targetingStatusFrame_spacer1",
})

targetingStatusFrame:String({
    var = "targetingStatusFrame_spacer2",
})

targetingStatusFrame:Toggle({
    var = "arena_target_priority",
    label = AA.t("prio"),
    valueText = function(value)
        return arenaTargetColors[value] or arenaTargetColors.none
    end,
    onClick = function()
        local saved = targetingStatusFrame.saved or AA.saved
        local currentTarget = saved.arena_target_priority or "none"
        local currentIndex = 1

        for i, target in ipairs(arenaTargetOrder) do
            if target == currentTarget then
                currentIndex = i
                break
            end
        end

        local nextIndex = (currentIndex % #arenaTargetOrder) + 1
        saved.arena_target_priority = arenaTargetOrder[nextIndex]
    end
})

AA.onTick(function()
    if AA.saved.targeting_status_frame then
        if targetingStatusFrame and not targetingStatusFrame:IsShown() then
            targetingStatusFrame:Show()
        end
    else
        if targetingStatusFrame and targetingStatusFrame:IsShown() then
            targetingStatusFrame:Hide()
        end
    end
end)
