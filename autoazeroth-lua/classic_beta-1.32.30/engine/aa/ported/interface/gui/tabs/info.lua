-- PORTED TO AA -- aa/ported/interface/gui/tabs/info.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/info.lua.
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

local intro = AA.workspace:Tab(AA.t("intro"))

local infoMessages = {
    AA.colors.white .. AA.t("to_open_ui") .. AA.colors.green .. "ui",
    AA.colors.white .. AA.t("toggle_rotation") .. AA.colors.green .. "toggle",
    AA.colors.white .. AA.t("help") .. AA.colors.green .. "help",
    AA.colors.white .. AA.t("macros") .. AA.colors.green .. "macros",
    "sep",
    AA.colors.white .. AA.t("feedback_message"),
    AA.colors.white .. AA.t("reach_out_discord"),
}

for _, message in ipairs(infoMessages) do
    if message == "sep" then
        intro:Sep()
    else
        intro:Text({
            text = message
        })
    end
end

intro:Sep()

intro:Dropdown({
    var = "language",
    multi = false,
    tooltip = AA.t("language_tooltip"),
    options = {
        { label = "English", value = "en" },
        { label = "Chinese (Simplified)", value = "cn" },
    },
    default = AA.locale,
    header = AA.t("language"),
    size = 12,
})

intro:Text({
    text = AA.colors.gray .. AA.t("language_reload_note"),
    size = 9,
    paddingTop = 2,
    paddingBottom = 2
})
