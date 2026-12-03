-- Balance Druid (AA Forever) -- gui.lua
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

local ui, settings, cmd = AA.UI:New("Balance Druid (AA Forever)")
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
tabBuild:Text({ text = "Balance Druid (AA Forever) - talent build", header = true, size = 14 })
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
tab0:Text({ text = "Method's Balance priority: dots, then Starfire on Eclipse, then Wrath", header = true, size = 14 })
tab0:Checkbox({
    text = "Moonfire",
    var = "dbf_moonfire", default = true,
    tooltip = "Method step: cast Moonfire if the target does not have it. Instant, so it is also "
        .. "the one nuke you have while moving.",
})
tab0:Checkbox({
    text = "Insect Swarm",
    var = "dbf_insect_swarm", default = true,
    tooltip = "Method step: cast Insect Swarm if the target does not have it. Needs the Insect "
        .. "Swarm talent (it is in the recommended build).",
})
tab0:Checkbox({
    text = "Starfire",
    var = "dbf_starfire", default = true,
    tooltip = "The big hit. Whether it is cast is decided by the two switches below; this one turns "
        .. "it off entirely.",
})
tab0:Checkbox({
    text = "Starfire only while Eclipse is active",
    var = "dbf_eclipse_starfire", default = true,
    tooltip = "Method: cast Starfire if you have Eclipse active, otherwise Wrath (Wrath is what "
        .. "keeps Eclipse rolling). Untick to use Starfire as a general nuke. The Eclipse proc "
        .. "is read as aura 408255 (client spell data); if it cannot be seen the rotation falls "
        .. "back to Wrath, never to a stall.",
})
tab0:Checkbox({
    text = "Wrath",
    var = "dbf_wrath", default = true,
    tooltip = "The filler, and what maintains Eclipse. Method: cast Wrath.",
})
tab0:Checkbox({
    text = "Mana-positive rotation",
    var = "dbf_mana_positive", default = false,
    tooltip = "Method's alternative: do not cast Starfire without an Omen of Clarity (Clearcasting) "
        .. "proc. About 10% less damage, much better mana for long fights or when Rebirth will "
        .. "eat a big share of the pool.",
})
tab0:Slider({
    text = "Dots only if the target lives this long",
    var = "dbf_dot_min_ttd", min = 0, max = 30, step = 1, default = 8,
    percentage = false, valueType = "s",
    tooltip = "Skip Moonfire / Insect Swarm on something that dies before the dot pays back. An "
        .. "unreadable time-to-die counts as long enough.",
})
tab0:Slider({
    text = "Re-apply a dot with this long left",
    var = "dbf_dot_refresh", min = 0, max = 6, step = 0.5, default = 2,
    percentage = false, valueType = "s",
    tooltip = "Re-applying with most of a dot left throws the remainder away; this is the window "
        .. "below which it is refreshed. 2 s is about one Wrath cast.",
})
tab0:Checkbox({
    text = "Moonfire while moving, ignoring time-to-die",
    var = "dbf_moonfire_moving", default = true,
    tooltip = "While running nothing else can be cast, so a Moonfire on a short-lived target still "
        .. "beats nothing. It still waits for the dot to be confirmed gone.",
})
tab0:Slider({
    text = "Stop nuking below this mana",
    var = "dbf_mana_floor", min = 0, max = 60, step = 5, default = 5,
    percentage = true,
    tooltip = "Below it the rotation swings in melee instead (Omen of Clarity procs still cast for "
        .. "free). Balance wants to spend its mana, so the default is low.",
})
tab0:Slider({
    text = "Starfire only if the target lives this long",
    var = "dbf_starfire_min_ttd", min = 0, max = 10, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Starfire is a 3.5 s cast; do not start one on something that will be dead before it "
        .. "lands.",
})
tab0:Slider({
    text = "Open on a target within",
    var = "dbf_open_range", min = 20, max = 45, step = 1, default = 30,
    percentage = false,
    tooltip = "Out of combat, start casting at a hostile target once it is this close (yards). "
        .. "Wrath's range is 30 yd before Nature's Reach.",
})

-- === MULTI-TARGET ==========================================================
local tab1 = ui:Tab("Multi-target")
tab1:Text({ text = "Method's 2-3 / 4-5 / 6+ target adjustments", header = true, size = 14 })
tab1:Checkbox({
    text = "Use the multi-target rules",
    var = "dbf_aoe", default = true,
    tooltip = "Master switch for spreading dots and Hurricane. Off = single-target priority on the "
        .. "selected target only.",
})
tab1:Checkbox({
    text = "Keep the dots on other targets",
    var = "dbf_dot_others", default = true,
    tooltip = "Method (2-5 targets): maintain Insect Swarm and Moonfire on all targets. Cast by "
        .. "unit token, so your selection never changes. Needs enemy nameplates switched on.",
})
tab1:Slider({
    text = "Other targets to keep dotted",
    var = "dbf_dot_others_max", min = 1, max = 8, step = 1, default = 4,
    percentage = false,
    tooltip = "How many OTHER targets get the dots (4 + the selected one = 5 targets).",
})
tab1:Slider({
    text = "Dot targets within",
    var = "dbf_dot_others_range", min = 10, max = 40, step = 1, default = 30,
    percentage = false,
    tooltip = "Yards from you. Moonfire is a 30 yd spell.",
})
tab1:Checkbox({
    text = "Hurricane",
    var = "dbf_hurricane", default = true,
    tooltip = "Method: 4-5 targets Hurricane after the dots, 6+ targets Hurricane only. "
        .. "Ground-targeted channel; never re-issued while it runs.",
})
tab1:Slider({
    text = "Hurricane from this many targets",
    var = "dbf_hurricane_min", min = 3, max = 10, step = 1, default = 4,
    percentage = false,
    tooltip = "Method's 4-5 target tier.",
})
tab1:Slider({
    text = "Hurricane ONLY from this many targets",
    var = "dbf_hurricane_only", min = 4, max = 15, step = 1, default = 6,
    percentage = false,
    tooltip = "Method's 6+ tier: nothing but Hurricane.",
})
tab1:Slider({
    text = "Count targets within",
    var = "dbf_aoe_range", min = 5, max = 25, step = 1, default = 12,
    percentage = false,
    tooltip = "Yards around you used to count how many enemies there are. An unreadable count never "
        .. "invents an enemy.",
})
tab1:Slider({
    text = "Hurricane only above this mana",
    var = "dbf_hurricane_mana", min = 0, max = 100, step = 5, default = 25,
    percentage = true,
    tooltip = "Hurricane is expensive. An Omen of Clarity proc ignores the floor.",
})

-- === MANA & RACIALS ========================================================
local tab2 = ui:Tab("Mana & Racials")
tab2:Checkbox({
    text = "Innervate yourself",
    var = "dbf_innervate", default = true,
    tooltip = "Method resto/balance guides lean on Innervate for mana. Needs Innervate to be known "
        .. "on your character (Known()-gated: an absent spell is simply skipped).",
})
tab2:Slider({
    text = "Innervate below",
    var = "dbf_innervate_mana", min = 5, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "Mana percent at which Innervate is used in combat.",
})
tab2:Checkbox({
    text = "Elune's Light (Night Elf)",
    var = "dbf_elunes_light", default = true,
    tooltip = "Method step one for Night Elves. Single-sourced spell id 1259799 from the client's "
        .. "spell data, Known()-gated, so on any other race it does nothing.",
})

-- === FORM ==================================================================
local tab3 = ui:Tab("Form")
tab3:Text({ text = "Moonkin Form and the shift rules", header = true, size = 14 })
tab3:Checkbox({
    text = "Fight in Moonkin Form",
    var = "dbf_moonkin", default = true,
    tooltip = "The recommended build spends a point on Moonkin Form. It blocks healing, so the "
        .. "rotation shifts out for emergencies. Out of combat buffs are still cast in it.",
})
tab3:Checkbox({
    text = "Shift into Moonkin in combat",
    var = "dbf_shift_in_combat", default = true,
    tooltip = "If you are a caster mid-fight (after an emergency heal, say) go back into Moonkin.",
})
tab3:Slider({
    text = "Minimum gap between shifts",
    var = "dbf_shift_gap", min = 0, max = 10, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "A hard floor on how often the rotation shapeshifts. Casting the form you are in "
        .. "cancels it, so this turns a misread form into one wasted global instead of a loop. "
        .. "The panic shift ignores it.",
})
tab3:Checkbox({
    text = "Leave Moonkin to heal in an emergency",
    var = "dbf_shift_to_heal", default = true,
    tooltip = "Moonkin cannot heal. Below the emergency health the rotation leaves it so Regrowth / "
        .. "Rejuvenation can be cast.",
})
tab3:Slider({
    text = "Emergency health",
    var = "dbf_emergency_hp", min = 10, max = 60, step = 5, default = 30,
    percentage = true,
    tooltip = "Below this the rotation leaves Moonkin, and will not shift back in until you are "
        .. "above it.",
})

-- === DEFENSIVES ============================================================
local tab4 = ui:Tab("Defensives")
tab4:Checkbox({
    text = "Barkskin",
    var = "dbf_barkskin", default = true,
    tooltip = "Usable in every form on Forever. Instant, no form change.",
})
tab4:Slider({
    text = "Barkskin below",
    var = "dbf_barkskin_hp", min = 10, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "Health percent at which Barkskin is used in combat.",
})
tab4:Checkbox({
    text = "Regrowth yourself",
    var = "dbf_regrowth", default = true,
    tooltip = "A direct heal plus a HoT; needs a form that can cast and standing still.",
})
tab4:Slider({
    text = "Regrowth below",
    var = "dbf_regrowth_hp", min = 10, max = 90, step = 5, default = 45,
    percentage = true,
    tooltip = "Health percent.",
})
tab4:Checkbox({
    text = "Rejuvenation yourself",
    var = "dbf_rejuv", default = true,
    tooltip = "Instant, so it is also cast on the move.",
})
tab4:Slider({
    text = "Rejuvenation below",
    var = "dbf_rejuv_hp", min = 10, max = 95, step = 5, default = 65,
    percentage = true,
    tooltip = "Health percent.",
})
tab4:Checkbox({
    text = "Nature's Grasp when something is on me",
    var = "dbf_natures_grasp", default = false,
    tooltip = "Baseline on Forever, instant, roots the next melee attacker. Off by default: Balance "
        .. "stands and casts.",
})
tab4:Checkbox({
    text = "Entangling Roots a target in my face",
    var = "dbf_roots", default = false,
    tooltip = "A kite tool. Off by default; the next nuke breaks the root.",
})
tab4:Slider({
    text = "Root targets closer than",
    var = "dbf_roots_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false,
    tooltip = "Yards.",
})

-- === BUFFS =================================================================
local tab5 = ui:Tab("Buffs")
tab5:Checkbox({
    text = "Mark of the Wild",
    var = "dbf_motw", default = true,
    tooltip = "Out of combat, in any form that can cast (Moonkin included). Counts any rank and "
        .. "Gift of the Wild as satisfying it.",
})
tab5:Checkbox({
    text = "Prefer Gift of the Wild",
    var = "dbf_gift", default = false,
    tooltip = "Use the group version when you know it. Off by default: it may need a reagent.",
})
tab5:Checkbox({
    text = "Thorns",
    var = "dbf_thorns", default = false,
    tooltip = "Out of combat. Off by default.",
})
tab5:Checkbox({
    text = "Faerie Fire",
    var = "dbf_faerie_fire", default = false,
    tooltip = "Armour reduction for melee in the group. Not in Method's Balance priority, so off by "
        .. "default.",
})

-- === UTILITY ===============================================================
local tab6 = ui:Tab("Utility")
tab6:Text({ text = "Targeting and facing", header = true, size = 14 })
tab6:Checkbox({
    text = "Engage what attacks me or my party",
    var = "dbf_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, before the combat gate, so a party pull picks a "
        .. "target. Grey (tapped) mobs follow Settings > Combat.",
})
tab6:Checkbox({
    text = "Defend party members too",
    var = "dbf_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage.",
})
tab6:Slider({
    text = "Respect my target clear for",
    var = "dbf_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "After YOU clear your target, do not re-acquire for this long. A mob that dies does "
        .. "not count.",
})
tab6:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "dbf_face_when_attacked", default = true,
    tooltip = "If it cannot tell (nameplates off) it turns you anyway; refusing on 'cannot tell' "
        .. "would stall the rotation.",
})
tab6:Checkbox({
    text = "Swing when out of mana",
    var = "dbf_auto_attack", default = true,
    tooltip = "Starts auto-attack while below the mana floor; the swing is free.",
})

return ui
