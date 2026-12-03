-- PORTED TO AA -- aa/ported/interface/gui/tabs/bg-bot.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/bg-bot.lua.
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

local info = AA.workspace:Tab(AA.t("bg_bot"))

local infoMessages = {
    AA.colors.white .. AA.t("enable_disable_bgbot") .. AA.colors.green .. "bgbot",
    "sep",
    AA.colors.red .. AA.t("bgbot_important") .. AA.colors.white .. AA.t("bgbot_maps_message"),
}

if not AA.tbc then
    infoMessages[#infoMessages + 1] = "spacer"
    infoMessages[#infoMessages + 1] = AA.colors.white .. AA.t("bgbot_disable_message") .. AA.colors.red .. AA.t("strand_of_the_ancients") .. AA.colors.white .. AA.t("bgbot_and") .. AA.colors.red .. AA.t("isle_of_conquest") .. AA.colors.white .. AA.t("bgbot_before_using")
end

for _, message in ipairs(infoMessages) do
    if message == "sep" then
        info:Sep()
    elseif message == "spacer" then
        info:Spacer()
    elseif message then
        info:Text({
            text = message
        })
    end
end

info:Sep()

if AA.tbc then
    return
end

info:Checkbox({
    text = AA.t("bgbot_auto_queue_join"),
    var = "bgbot_auto_queue",
    default = true,
    tooltip = AA.t("tooltip_bgbot_auto_queue")
})

info:Sep()

local bgOptions = {}

if AA.mop then
    bgOptions = {
        { label = AA.colors.green .. AA.t("random_battleground"), value = "32" },
        { label = AA.colors.purple .. AA.t("rated_battleground"), value = "ratedbg" },
        { label = AA.colors.blue .. AA.t("alterac_valley"), value = "1" },
        { label = AA.colors.blue .. AA.t("warsong_gulch"), value = "2" },
        { label = AA.colors.blue .. AA.t("arathi_basin"), value = "3" },
        { label = AA.colors.blue .. AA.t("eye_of_the_storm"), value = "7" },
        { label = AA.colors.blue .. AA.t("strand_of_the_ancients"), value = "9" },
        { label = AA.colors.blue .. AA.t("isle_of_conquest"), value = "30" },
        { label = AA.colors.blue .. AA.t("twin_peaks"), value = "108" },
        { label = AA.colors.blue .. AA.t("battle_for_gilneas"), value = "120" },
        { label = AA.colors.blue .. AA.t("temple_of_kotmogu"), value = "699" },
        { label = AA.colors.blue .. AA.t("silvershard_mines"), value = "708" },
        { label = AA.colors.blue .. AA.t("deepwind_gorge"), value = "754" },
        { label = AA.colors.blue .. AA.t("wintergrasp"), value = "1089" },
        { label = AA.colors.blue .. AA.t("battle_for_tol_barad"), value = "1116" },
    }
else
    bgOptions = {
        { label = AA.colors.green .. AA.t("random_battleground"), value = "32" },
        { label = AA.colors.purple .. AA.t("rated_battleground"), value = "ratedbg" },
        { label = AA.colors.orange .. AA.t("bg_blitz"), value = "blitz" },
        { label = AA.colors.yellow .. AA.t("random_epic_battleground"), value = "901" },
        { label = AA.colors.cyan .. AA.t("random_training_ground"), value = "randomtraining" },
        { label = AA.colors.blue .. AA.t("alterac_valley"), value = "1" },
        { label = AA.colors.blue .. AA.t("eye_of_the_storm"), value = "7" },
        { label = AA.colors.blue .. AA.t("isle_of_conquest"), value = "30" },
        { label = AA.colors.blue .. AA.t("twin_peaks"), value = "108" },
        { label = AA.colors.blue .. AA.t("battle_for_gilneas"), value = "120" },
        { label = AA.colors.blue .. AA.t("temple_of_kotmogu"), value = "699" },
        { label = AA.colors.blue .. AA.t("silvershard_mines"), value = "708" },
        { label = AA.colors.blue .. AA.t("seething_shore"), value = "894" },
        { label = AA.colors.blue .. AA.t("warsong_gulch"), value = "1014" },
        { label = AA.colors.blue .. AA.t("battle_for_wintergrasp"), value = "1017" },
        { label = AA.colors.blue .. AA.t("arathi_basin"), value = "1018" },
        { label = AA.colors.blue .. AA.t("ashran"), value = "1020" },
        { label = AA.colors.blue .. AA.t("deepwind_gorge"), value = "1037" },
        { label = AA.colors.blue .. AA.t("deephaul_ravine"), value = "1110" },
    }
end

info:Dropdown({
    var = "bgbot_queue_types",
    multi = true,
    tooltip = AA.t("tooltip_bgbot_queue_types"),
    options = bgOptions,
    default = {
        "32"
    },
    header = AA.colors.white .. AA.t("battleground_queue_types"),
    size = 16,
})
