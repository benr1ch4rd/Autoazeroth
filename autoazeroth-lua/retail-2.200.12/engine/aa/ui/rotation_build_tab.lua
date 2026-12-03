-- aa/ui/rotation_build_tab.lua
-- AA.RotationBuild -- the standard "Build" tab every rotation gets.
--
-- === WHY THIS EXISTS =====================================================
--
-- Owner, 2026-08-22: "these questions you are asking me should be toggles in
-- the settings GUI for that rotation.... so let the user decide :) ... all
-- rotations should have a default 'Build' tab which includes import talent
-- string and bespoke pvp talents per build and any other specific informaiton
-- for THAT rotation."
--
-- Two things were wrong before this. Rotations that had a talent line at all
-- had ONE, hand-written into their own gui.lua, so it went stale independently
-- of aa/systems/talent_builds.lua -- which already holds 378 builds across all
-- 40 specs, keyed by Blizzard spec id. And PvP (honor) talents were named in
-- prose or not at all, even though a Blizzard loadout string CANNOT encode
-- them: it carries the class/spec/hero trees only. So the one part of a build
-- the import button can never deliver was the part nobody was told about.
--
-- This renders both from the single source of truth, so adding a build to
-- talent_builds.lua makes it appear in every rotation that calls this.
--
-- === WHY ONE ROW PER BUILD, NOT A DROPDOWN ===============================
--
-- The declarative element set (documented in aa/ui/rotation_settings.lua) gives
-- dropdowns `{ type, var, header, options, default }` and no onChange hook, so
-- a dropdown cannot tell talent_builds.lua which build was picked. A Text row
-- with OnClick can, and it is better anyway: every build is visible at once
-- with its PvP talents underneath, instead of hidden behind a collapsed menu.
--
-- === SAFE WHEN THE DATA IS ABSENT ========================================
--
-- A spec with no builds gets an honest line saying so rather than an empty tab.
-- Every lookup is pcall-wrapped: this is a settings page, and a missing talent
-- string is never worth breaking one over.
local Host, AA = ...

local RotationBuild = {}
AA.RotationBuild = RotationBuild

-- `AA` in this file is the HOST table. `colors`, `alert` and `textureEscape`
-- are published on the ENGINE table only, so all three read nil here and the
-- tab rendered uncoloured, iconless and silent. It went unnoticed because the
-- tab never rendered AT ALL until the engine seam was added (see
-- engine_host.lua) -- these were dead paths behind a dead guard.
--
-- Read at CALL time, not captured: the engine is up by the time anything here
-- renders, but was not when this file loaded.
local function colors()
    local LN = AA.Engine
    local c = (LN and LN.colors) or {}
    return c.white or "", c.gray or "", c.gold or c.white or ""
end

-- Clipboard, with the copy-box fallback the loader installs when the protected
-- primitive is unavailable (see aa/systems/copy_box.lua).
local function copy(text, label)
    if type(text) ~= "string" or text == "" then return end
    -- `AA` here is the HOST table (see the vararg at the top of this file), and
    -- the host has no `protected` -- that lives on the ENGINE table. This read
    -- was `AA.protected`, which is ALWAYS nil, so `done` stayed false, the
    -- native clipboard write was never attempted, and every click fell through
    -- to the box below while still reporting "copied". It is the identical
    -- defect copy_box.lua records as fixed on 2026-08-18; it was fixed there
    -- and left standing here.
    --
    -- Goes through Copy.ToClipboard now rather than reaching for `protected`
    -- again, so there is ONE implementation of "write the clipboard" and this
    -- call site cannot pick the wrong table a third time.
    local done = false
    pcall(function()
        local CB = AA.CopyBox
        if CB and CB.ToClipboard then done = CB.ToClipboard(text) and true or false end
    end)
    if not done then
        pcall(function()
            if AA.CopyBox and AA.CopyBox.Show then
                AA.CopyBox:Show(text, label)
                done = true
            end
        end)
    end
    -- CONFIRMATION MATTERS MORE THAN USUAL HERE. The copy-box fallback now only
    -- appears when the clipboard write FAILED, so without this toast a
    -- successful copy produces no on-screen change whatsoever -- which reads
    -- exactly like the bug this whole change set fixes.
    --
    -- alert lives on the ENGINE table (toasts.lua installs LN.alert), and it
    -- takes a STRING -- the shape proven at rotation_settings.lua:913.
    local LN = AA.Engine
    if done and LN and LN.alert then
        pcall(function()
            LN.alert((label or "Talents") .. " copied -- paste it into the talent import box!")
        end)
    end
    AA.Log:Debug("Talent Builds", "Copy %s: %s.", tostring(label or "talents"),
        done and "clipboard" or "fallback box")
end

local function spellName(id)
    local n
    pcall(function()
        n = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(id)
    end)
    if type(n) ~= "string" or n == "" then return tostring(id) end
    return n
end

local function icon(id, sz)
    local out
    pcall(function()
        local LN = AA.Engine
        out = LN and LN.textureEscape and LN.textureEscape(id, sz or 16, "0:0")
    end)
    return out or ""
end

-- Builds for a spec, straight from aa/systems/talent_builds.lua.
local function buildsFor(specId)
    local list
    pcall(function()
        local T = AA.TalentBuilds or AA.Talents
        if T and T.BUILDS and specId then list = T.BUILDS[specId] end
    end)
    if type(list) ~= "table" or #list == 0 then return nil end
    return list
end

-- === THE TAB =============================================================
--
--   AA.RotationBuild:Tab(ui, {
--       specId = 62,                       -- Blizzard spec id
--       title  = "Arcane Mage",
--       notes  = { "line", "line" },       -- anything specific to THIS rotation
--       pvpTalents = { 235711, 1220739 },  -- fallback when a build has no honor list
--   })
--
-- Returns the tab so the caller can append more of its own.
function RotationBuild:Tab(ui, opts)
    opts = opts or {}
    if not ui or type(ui.Tab) ~= "function" then return nil end

    local white, gray = colors()
    local tab = ui:Tab("Build")
    if not tab then return nil end

    if opts.title then
        tab:Text({ text = opts.title, header = true, size = 14 })
        tab:Sep()
    end

    -- --- talent builds ----------------------------------------------------
    local list = buildsFor(opts.specId)
    if not list then
        tab:Text({
            text = gray .. "No talent builds are published for this spec yet. "
                .. "Add them to aa/systems/talent_builds.lua and they appear here automatically.",
            size = 11,
        })
    else
        tab:Text({ text = "Talent Builds", header = true, size = 12 })
        tab:Text({
            text = gray .. "Click a build to copy its import string, then paste it into "
                .. "Blizzard's talent import box.",
            size = 10,
        })

        for i = 1, #list do
            local b = list[i]
            local label = tostring(b.label or ("Build " .. i))
            tab:Text({
                text = "   " .. white .. label .. "  |cFF69CCF0[Click to copy]|r",
                size = 11, paddingLeft = 5, paddingTop = 3,
                OnClick = function() copy(b.value, label) end,
            })

            -- A loadout string encodes the class/spec/hero trees ONLY. Honor
            -- talents are chosen in the PvP UI and cannot travel in it, so the
            -- build is incomplete without naming them here.
            local honor = b.honor
            if type(honor) == "table" and #honor > 0 then
                local parts = {}
                for h = 1, #honor do
                    parts[#parts + 1] = icon(honor[h], 14) .. " " .. spellName(honor[h])
                end
                tab:Text({
                    text = "      " .. gray .. "PvP talents: " .. table.concat(parts, "   "),
                    size = 10,
                })
            end

            if type(b.also) == "table" and #b.also > 0 then
                tab:Text({
                    text = "      " .. gray .. "Also used for: " .. table.concat(b.also, ", "),
                    size = 10,
                })
            end
        end
    end

    -- --- fallback PvP talents, when no build carries an honor list --------
    if type(opts.pvpTalents) == "table" and #opts.pvpTalents > 0 then
        tab:Sep()
        tab:Text({ text = "Recommended PvP Talents", header = true, size = 12 })
        tab:Text({
            text = gray .. "Set these in the PvP talent UI -- a Blizzard import string "
                .. "cannot carry them.",
            size = 10,
        })
        for _, id in ipairs(opts.pvpTalents) do
            tab:Text({ text = "   " .. icon(id, 16) .. " " .. white .. spellName(id), size = 11 })
        end
    end

    -- --- anything specific to this rotation -------------------------------
    if type(opts.notes) == "table" and #opts.notes > 0 then
        tab:Sep()
        tab:Text({ text = "About This Rotation", header = true, size = 12 })
        for _, line in ipairs(opts.notes) do
            tab:Text({ text = "   " .. gray .. tostring(line), size = 10 })
        end
    end

    return tab
end

return RotationBuild
