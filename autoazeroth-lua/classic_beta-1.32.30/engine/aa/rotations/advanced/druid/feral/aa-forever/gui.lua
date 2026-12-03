-- Feral Druid DPS (AA Forever) -- gui.lua
-- LOADS AFTER spells.lua and talents.lua, BEFORE actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA ====================
-- Checked in both directions by tools/check_bijection.py. A box wired to nothing is worse than a missing one: the
-- user moves it, nothing happens, and the rotation looks broken rather than unconfigured.
--
-- Defaults here and the fallbacks written at each read in actor.lua are the same number: a rotation that behaves
-- differently from the box the user is looking at is the worst of both.
--
-- Bot-wide switches (grey-mob targeting, debug) are NOT here: they live in Settings > Combat.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "DRUID" then return end

local ui, settings, cmd = AA.UI:New("Feral Druid DPS (AA Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === BUILD ================================================================
-- Rendered from talents.lua. There is no Blizzard spec id on this client, so
-- AA.RotationBuild (keyed by spec id) has nothing to show; this tab does the
-- same job from the bundle's own data.
local function copyString(text, label)
    if type(text) ~= "string" or text == "" then return end
    local done = false
    pcall(function()
        local CB = AA.CopyBox
        if CB and CB.ToClipboard then done = CB.ToClipboard(text) and true or false end
    end)
    if not done then
        pcall(function()
            local CB = AA.CopyBox
            if CB and CB.Show then CB:Show(text, label); done = true end
        end)
    end
end

local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "DRUID", ns) end
tabBuild:Text({ text = "Feral Druid DPS (AA Forever) - talent build", header = true, size = 14 })
local T = ns.talents
if type(T) ~= "table" or type(T.builds) ~= "table" then
    tabBuild:Text({ text = "No talent build data is loaded for this rotation.", size = 11 })
else
    tabBuild:Text({ text = "Source: " .. tostring(T.source) .. ". " .. tostring(T.points)
        .. " points (level " .. tostring(T.level) .. ").", size = 10 })
    tabBuild:Text({ text = "Click a build's import line to copy Method's loadout string. Whether Forever's "
        .. "talent import box accepts it is not verified; the lists below are the build in full.", size = 10 })
    local treeNames = { "Balance", "Feral Combat", "Restoration" }
    for _, key in ipairs(T.order or {}) do
        local b = T.builds[key]
        if b then
            tabBuild:Sep()
            tabBuild:Text({ text = tostring(b.label) .. "   (" .. tostring(b.split) .. ")", header = true, size = 12 })
            tabBuild:Text({ text = "   " .. tostring(b.note), size = 10 })
            for tree = 1, 3 do
                local parts = {}
                for _, p in ipairs(b.picks) do
                    if p[4] == tree then parts[#parts + 1] = p[3] .. " " .. p[2] end
                end
                if #parts > 0 then
                    tabBuild:Text({ text = "   " .. treeNames[tree] .. ": " .. table.concat(parts, ", "), size = 10 })
                end
            end
            tabBuild:Text({
                text = "   |cFF69CCF0[Click to copy import string]|r",
                size = 10, paddingLeft = 5, paddingTop = 3,
                OnClick = function() copyString(b.importString, tostring(b.label)) end,
            })
        end
    end
end


-- === ROTATION ==============================================================
local tab0 = ui:Tab("Rotation")
tab0:Text({ text = "Method Feral DPS: pooled Ferocious Bite, Rip and Rake upkeep, Shred or Claw", header = true, size = 14 })
tab0:Dropdown({
    text = "Build",
    var = "dff_style", default = "mono",
    options = {
        { value = "mono", label = "Mono Cat - Shred" },
        { value = "hybrid", label = "Hybrid Cat/Bear - Claw" },
    },
    tooltip = "MONO CAT uses Shred as the filler and the Mono numbers on the Thresholds tab. HYBRID "
        .. "(cat/bear) uses Claw as the filler, Shred only on Omen procs, and the Hybrid "
        .. "numbers. Match it to your talent build (see the Build tab).",
})
tab0:Dropdown({
    text = "Combo point builder",
    var = "dff_filler", default = "auto",
    options = {
        { value = "auto", label = "Auto" },
        { value = "shred", label = "Always Shred if behind" },
        { value = "claw", label = "Always Claw" },
    },
    tooltip = "AUTO follows the build (Shred for Mono, Claw for Hybrid). Shred needs you BEHIND the "
        .. "target; if it cannot be used the rotation falls back to Claw.",
})
tab0:Checkbox({
    text = "Try Shred when my position is unreadable",
    var = "dff_shred_unknown_position", default = false,
    tooltip = "If the behind-the-target test cannot be read, default is Claw (always legal). Tick "
        .. "to try Shred anyway.",
})
tab0:Checkbox({
    text = "Maintain Faerie Fire",
    var = "dff_faerie_fire", default = true,
    tooltip = "Method priority one. Baseline and usable in every form on Forever.",
})
tab0:Slider({
    text = "Re-apply Faerie Fire with this long left",
    var = "dff_ff_refresh", min = 0, max = 8, step = 1, default = 2,
    percentage = false, valueType = "s",
    tooltip = "Seconds.",
})
tab0:Checkbox({
    text = "Ferocious Bite",
    var = "dff_ferocious_bite", default = true,
    tooltip = "Method priority two: 4-5 combo points with Rip healthy and the energy pool met. In "
        .. "Forever, extra energy above the cost adds damage WITHOUT being spent (Predatory "
        .. "Discipline).",
})
tab0:Checkbox({
    text = "Shifting Power",
    var = "dff_shifting_power", default = true,
    tooltip = "Method priority three: on cooldown whenever it cannot overcap energy. It converts "
        .. "mana into energy and replaced powershifting.",
})
tab0:Checkbox({
    text = "Shred on an Omen of Clarity proc",
    var = "dff_shred_omen", default = true,
    tooltip = "Method priority four. The proc is Clearcasting (client spell 16870). With no way to "
        .. "get behind, Claw is used.",
})
tab0:Checkbox({
    text = "Maintain Rip",
    var = "dff_rip", default = true,
    tooltip = "Method priority five.",
})
tab0:Slider({
    text = "Minimum combo points for Rip",
    var = "dff_rip_min_cp", min = 1, max = 5, step = 1, default = 4,
    percentage = false,
    tooltip = "Method: ideally 5, but a 4-point Rip has the same attack-power scaling, so use 4 "
        .. "rather than lose uptime.",
})
tab0:Slider({
    text = "Re-apply Rip with this long left",
    var = "dff_rip_refresh", min = 0, max = 5, step = 0.5, default = 1.5,
    percentage = false, valueType = "s",
    tooltip = "Seconds.",
})
tab0:Slider({
    text = "Rip only if the target lives this long",
    var = "dff_rip_min_ttd", min = 0, max = 30, step = 1, default = 8,
    percentage = false, valueType = "s",
    tooltip = "A finisher on something about to die is wasted. Unreadable counts as long enough.",
})
tab0:Checkbox({
    text = "Maintain Rake",
    var = "dff_rake", default = true,
    tooltip = "Method priority six. NEVER overwritten: only cast when the previous one is gone.",
})
tab0:Slider({
    text = "Rake only if the target lives this long",
    var = "dff_rake_min_ttd", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "Seconds.",
})
tab0:Checkbox({
    text = "Tiger's Fury",
    var = "dff_tigers_fury", default = false,
    tooltip = "Not in Method's Forever priority, so off. Its Forever effect is unverified.",
})

-- === THRESHOLDS ============================================================
local tab1 = ui:Tab("Thresholds")
tab1:Text({ text = "The numbers in Method's two tables", header = true, size = 14 })
tab1:Slider({
    text = "MONO: 4-point Bite energy",
    var = "dff_mono_bite4_energy", min = 30, max = 100, step = 5, default = 75,
    percentage = false,
    tooltip = "Method: Mono Cat, 4 combo point Ferocious Bite at 75 energy.",
})
tab1:Slider({
    text = "MONO: 5-point Bite energy",
    var = "dff_mono_bite5_energy", min = 30, max = 100, step = 5, default = 70,
    percentage = false,
    tooltip = "Method: 70 energy.",
})
tab1:Slider({
    text = "MONO: 4-point Bite energy with Clearcasting",
    var = "dff_mono_bite4_clearcast", min = 0, max = 100, step = 5, default = 45,
    percentage = false,
    tooltip = "Method: 45.",
})
tab1:Slider({
    text = "MONO: 5-point Bite energy with Clearcasting",
    var = "dff_mono_bite5_clearcast", min = 0, max = 100, step = 5, default = 40,
    percentage = false,
    tooltip = "Method: 40.",
})
tab1:Slider({
    text = "MONO: Shifting Power at or below",
    var = "dff_mono_sp_energy", min = 20, max = 100, step = 1, default = 55,
    percentage = false,
    tooltip = "Method: 55 energy.",
})
tab1:Slider({
    text = "MONO: Rip must have this long left to Bite",
    var = "dff_mono_rip_window", min = 0, max = 12, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Method: 3 seconds.",
})
tab1:Slider({
    text = "HYBRID: 4-point Bite energy",
    var = "dff_hybrid_bite4_energy", min = 30, max = 100, step = 5, default = 90,
    percentage = false,
    tooltip = "Method: OT Hybrid, 90 energy.",
})
tab1:Slider({
    text = "HYBRID: 5-point Bite energy",
    var = "dff_hybrid_bite5_energy", min = 30, max = 100, step = 5, default = 70,
    percentage = false,
    tooltip = "Method: 70 energy.",
})
tab1:Slider({
    text = "HYBRID: 5-point Bite energy with Clearcasting",
    var = "dff_hybrid_bite5_clearcast", min = 0, max = 100, step = 5, default = 35,
    percentage = false,
    tooltip = "Method: 35.",
})
tab1:Slider({
    text = "HYBRID: Shifting Power at or below",
    var = "dff_hybrid_sp_energy", min = 20, max = 100, step = 1, default = 53,
    percentage = false,
    tooltip = "Method's table says 53 (the unit there is a typo for energy).",
})
tab1:Slider({
    text = "HYBRID: Rip must have this long left to Bite",
    var = "dff_hybrid_rip_window", min = 0, max = 12, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Method: 4 seconds.",
})

-- === MULTI-TARGET ==========================================================
local tab2 = ui:Tab("Multi-target")
tab2:Text({ text = "Method's General AoE rotation", header = true, size = 14 })
tab2:Checkbox({
    text = "Use the multi-target rules",
    var = "dff_aoe", default = true,
    tooltip = "Master switch for spreading Rake.",
})
tab2:Slider({
    text = "Treat as multi-target from",
    var = "dff_aoe_min_targets", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Enemies within the range below.",
})
tab2:Slider({
    text = "Count targets within",
    var = "dff_aoe_range", min = 5, max = 15, step = 1, default = 8,
    percentage = false,
    tooltip = "Yards.",
})
tab2:Checkbox({
    text = "Rake as many targets as possible",
    var = "dff_rake_others", default = true,
    tooltip = "Method: cast Rake on as many targets as possible, never overwriting. Cast by unit "
        .. "token; needs enemy nameplates on.",
})
tab2:Slider({
    text = "Other targets to Rake",
    var = "dff_rake_others_max", min = 1, max = 8, step = 1, default = 4,
    percentage = false,
    tooltip = "Cap on additional targets.",
})

-- === OPENER ================================================================
local tab3 = ui:Tab("Opener")
tab3:Text({ text = "Gap closing and stealth", header = true, size = 14 })
tab3:Checkbox({
    text = "Feral Charge",
    var = "dff_feral_charge", default = true,
    tooltip = "On Forever this is a Cat Form leap that lands behind the target.",
})
tab3:Slider({
    text = "Charge from at least",
    var = "dff_charge_min", min = 5, max = 20, step = 1, default = 8,
    percentage = false,
    tooltip = "Yards.",
})
tab3:Slider({
    text = "Charge up to",
    var = "dff_charge_max", min = 10, max = 30, step = 1, default = 25,
    percentage = false,
    tooltip = "Yards.",
})
tab3:Checkbox({
    text = "Prowl out of combat",
    var = "dff_prowl", default = false,
    tooltip = "Off by default; it toggles stealth between pulls.",
})
tab3:Checkbox({
    text = "Pounce from stealth",
    var = "dff_pounce", default = false,
    tooltip = "Opens with Pounce while stealthed. Off by default.",
})
tab3:Slider({
    text = "Open on a target within",
    var = "dff_open_range", min = 8, max = 35, step = 1, default = 25,
    percentage = false,
    tooltip = "Yards: out of combat, start the rotation at a hostile target this close.",
})

-- === FORM & DEFENSE ========================================================
local tab4 = ui:Tab("Form & Defense")
tab4:Checkbox({
    text = "Keep Cat Form",
    var = "dff_cat_form", default = true,
    tooltip = "Shifts into Cat Form (from any form) when not in it.",
})
tab4:Slider({
    text = "Minimum gap between shifts",
    var = "dff_shift_gap", min = 0, max = 10, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "A hard floor on how often the rotation shapeshifts. The panic shift ignores it.",
})
tab4:Checkbox({
    text = "Barkskin",
    var = "dff_barkskin", default = true,
    tooltip = "Usable in forms on Forever.",
})
tab4:Slider({
    text = "Barkskin below",
    var = "dff_barkskin_hp", min = 10, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "Health percent.",
})
tab4:Checkbox({
    text = "Cower when I hold aggro in a group",
    var = "dff_cower", default = false,
    tooltip = "Threat dump. Only on a CONFIRMED aggro read, group play only.",
})
tab4:Checkbox({
    text = "Leave Cat Form to heal in an emergency",
    var = "dff_shift_to_heal", default = false,
    tooltip = "Off by default (the guide never leaves cat). When on: leave below the emergency "
        .. "health, heal as a caster, re-enter above the recovery health.",
})
tab4:Slider({
    text = "Emergency health",
    var = "dff_emergency_hp", min = 10, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "Leave Cat Form below this.",
})
tab4:Slider({
    text = "Recovery health",
    var = "dff_recover_hp", min = 30, max = 100, step = 5, default = 60,
    percentage = true,
    tooltip = "Stay a caster until above this.",
})
tab4:Checkbox({
    text = "Regrowth while healing",
    var = "dff_regrowth", default = true,
    tooltip = "Used only inside the emergency shift.",
})
tab4:Checkbox({
    text = "Rejuvenation while healing",
    var = "dff_rejuv", default = true,
    tooltip = "Used only inside the emergency shift.",
})

-- === BUFFS =================================================================
local tab5 = ui:Tab("Buffs")
tab5:Checkbox({
    text = "Mark of the Wild",
    var = "dff_motw", default = true,
    tooltip = "Out of combat, only while in a form that can cast (the cat will not shift out for "
        .. "it).",
})
tab5:Checkbox({
    text = "Thorns",
    var = "dff_thorns", default = false,
    tooltip = "Out of combat. Off by default.",
})

-- === UTILITY ===============================================================
local tab6 = ui:Tab("Utility")
tab6:Text({ text = "Targeting and facing", header = true, size = 14 })
tab6:Checkbox({
    text = "Engage what attacks me or my party",
    var = "dff_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, before the combat gate.",
})
tab6:Checkbox({
    text = "Defend party members too",
    var = "dff_engage_party", default = true,
    tooltip = "Include party1-4.",
})
tab6:Slider({
    text = "Respect my target clear for",
    var = "dff_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "After YOU clear your target, do not re-acquire for this long.",
})
tab6:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "dff_face_when_attacked", default = true,
    tooltip = "Unreadable = turn anyway.",
})
tab6:Checkbox({
    text = "Start auto-attack",
    var = "dff_auto_attack", default = true,
    tooltip = "Starts the swing; costs no global.",
})

return ui
