-- PORTED TO AA -- aa/ported/interface/gui/tabs/auto-queue.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/auto-queue.lua.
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

if AA.tbc then
    return
end

local queue = AA.workspace:Tab(AA.t("auto_queue"))

queue:Text({
    text = AA.colors.white .. AA.t("enable_disable_auto_queue") .. AA.colors.green .. "autoqueue"
})

queue:Checkbox({
    text = AA.t("auto_accept_queue"),
    var = "auto_queue_accept",
    default = true,
    tooltip = AA.t("tooltip_auto_accept_queue")
})

queue:Sep()

local queueOptions = {}

if AA.mop then
    queueOptions = {
        { label = AA.colors.purple .. AA.t("rated_arena"), value = "arena" },
        { label = AA.colors.orange .. AA.t("rated_battleground"), value = "ratedbg" },
        { label = AA.colors.green .. AA.t("random_battleground"), value = "32" },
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
    queueOptions = {
        { label = AA.colors.purple .. AA.t("rated_arena"), value = "arena" },
        { label = AA.colors.purple .. AA.t("skirmish"), value = "skirmish" },
        { label = AA.colors.red .. AA.t("solo_shuffle"), value = "shuffle" },
        { label = AA.colors.orange .. AA.t("rated_battleground"), value = "ratedbg" },
        { label = AA.colors.orange .. AA.t("bg_blitz"), value = "blitz" },
        { label = AA.colors.green .. AA.t("random_battleground"), value = "32" },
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

queue:Dropdown({
    var = "auto_queue_types",
    multi = true,
    tooltip = AA.t("tooltip_queue_types"),
    options = queueOptions,
    default = AA.mop and { "32" } or { "shuffle" },
    header = AA.colors.white .. AA.t("queue_types"),
    size = 16,
})
