-- Feral Druid Tank (AA Forever) -- gui.lua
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

local ui, settings, cmd = AA.UI:New("Feral Druid Tank (AA Forever)")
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
tabBuild:Text({ text = "Feral Druid Tank (AA Forever) - talent build", header = true, size = 14 })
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
tab0:Text({ text = "Method Feral Tank: Primal Bite on cooldown, Lacerate stack upkeep, Maul above 35 rage", header = true, size = 14 })
tab0:Checkbox({
    text = "Lacerate",
    var = "dgf_lacerate", default = true,
    tooltip = "Method: the filler on a single target, and the bleed on the primary target when "
        .. "cleaving.",
})
tab0:Slider({
    text = "Stack count to protect",
    var = "dgf_lacerate_stacks", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Method: if there are already 5 stacks and Lacerate has 3 s or less left, refresh it "
        .. "first.",
})
tab0:Slider({
    text = "Refresh a full stack with this long left",
    var = "dgf_lacerate_refresh", min = 0, max = 8, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Seconds.",
})
tab0:Slider({
    text = "Lacerate only if the target lives this long",
    var = "dgf_lacerate_min_ttd", min = 0, max = 20, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Unreadable counts as long enough.",
})
tab0:Checkbox({
    text = "Lacerate the primary when cleaving",
    var = "dgf_lacerate_cleave", default = true,
    tooltip = "Method cleave list: if a bleed is not on your primary target, cast Lacerate.",
})
tab0:Checkbox({
    text = "Primal Bite on cooldown",
    var = "dgf_primal_bite", default = true,
    tooltip = "Method: never miss a Primal Bite cooldown, it is your highest priority most of the "
        .. "time. (Primal Bite replaced Mangle on Forever.)",
})
tab0:Checkbox({
    text = "Maintain Faerie Fire",
    var = "dgf_faerie_fire", default = true,
    tooltip = "Method: if a minor armour reduction is not applied, cast Faerie Fire. Only Faerie "
        .. "Fire is checked; another class's reduction is not visible to the rotation.",
})
tab0:Slider({
    text = "Re-apply Faerie Fire with this long left",
    var = "dgf_ff_refresh", min = 0, max = 10, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Seconds.",
})
tab0:Checkbox({
    text = "Faerie Fire to pull",
    var = "dgf_pull_faerie_fire", default = true,
    tooltip = "Method: on the pull, cast Faerie Fire. Works at range in Bear Form on Forever.",
})
tab0:Checkbox({
    text = "Demoralizing Roar",
    var = "dgf_demo_roar", default = true,
    tooltip = "Method: if an attack-power reduction is not applied, cast Demoralizing Roar. Only "
        .. "your own is checked.",
})
tab0:Slider({
    text = "Re-apply the Roar with this long left",
    var = "dgf_demo_refresh", min = 0, max = 10, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Seconds.",
})
tab0:Slider({
    text = "Roar only with this many enemies close",
    var = "dgf_demo_min_foes", min = 1, max = 6, step = 1, default = 1,
    percentage = false,
    tooltip = "Enemies within the count range below.",
})
tab0:Checkbox({
    text = "Maul",
    var = "dgf_maul", default = true,
    tooltip = "Method: if your current rage is greater than 35, Maul. An unreadable rage bar counts "
        .. "as enough.",
})
tab0:Slider({
    text = "Maul above this rage",
    var = "dgf_maul_rage", min = 10, max = 100, step = 5, default = 35,
    percentage = false,
    tooltip = "Method: 35.",
})
tab0:Checkbox({
    text = "Enrage",
    var = "dgf_enrage", default = true,
    tooltip = "Method: Enrage before the pull. It costs armour, so here it is spent only on an "
        .. "empty rage bar.",
})
tab0:Slider({
    text = "Enrage at or below this rage",
    var = "dgf_enrage_rage", min = 0, max = 40, step = 5, default = 10,
    percentage = false,
    tooltip = "Rage.",
})

-- === MULTI-TARGET ==========================================================
local tab1 = ui:Tab("Multi-target")
tab1:Text({ text = "Method's 2-target cleave and 3+ lists", header = true, size = 14 })
tab1:Checkbox({
    text = "Swipe",
    var = "dgf_swipe", default = true,
    tooltip = "The filler on cleave and pack lists.",
})
tab1:Slider({
    text = "Cleave list from",
    var = "dgf_cleave_min", min = 2, max = 5, step = 1, default = 2,
    percentage = false,
    tooltip = "Enemies within the count range.",
})
tab1:Slider({
    text = "Pack list (Swipe filler) from",
    var = "dgf_swipe_min", min = 3, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Method's 3+ list. Primal Bite is left out of it.",
})
tab1:Slider({
    text = "Count enemies within",
    var = "dgf_aoe_range", min = 5, max = 15, step = 1, default = 8,
    percentage = false,
    tooltip = "Yards around you. An unreadable count never invents an enemy.",
})

-- === THREAT ================================================================
local tab2 = ui:Tab("Threat")
tab2:Text({ text = "Taunts, charge and interrupts", header = true, size = 14 })
tab2:Checkbox({
    text = "Growl what is not on me",
    var = "dgf_growl", default = true,
    tooltip = "Only on a CONFIRMED loss of aggro (a real threat read), and only in a group.",
})
tab2:Slider({
    text = "Taunt only in a group of at least",
    var = "dgf_taunt_min_group", min = 2, max = 5, step = 1, default = 2,
    percentage = false,
    tooltip = "Solo, nothing is taunted.",
})
tab2:Checkbox({
    text = "Growl loose adds by token",
    var = "dgf_taunt_others", default = true,
    tooltip = "Tauntable adds that are not on you, found through nameplates. Needs enemy nameplates "
        .. "on.",
})
tab2:Slider({
    text = "Loose-add taunt range",
    var = "dgf_growl_range", min = 5, max = 30, step = 1, default = 10,
    percentage = false,
    tooltip = "Yards.",
})
tab2:Checkbox({
    text = "Challenging Roar",
    var = "dgf_challenging_roar", default = false,
    tooltip = "Group taunt, 10 minute cooldown. Off by default.",
})
tab2:Slider({
    text = "Challenging Roar when this many are loose",
    var = "dgf_challenging_roar_min", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Enemies not on you.",
})
tab2:Checkbox({
    text = "Feral Charge",
    var = "dgf_feral_charge", default = true,
    tooltip = "Method: on the pull, charge the target.",
})
tab2:Slider({
    text = "Charge from at least",
    var = "dgf_charge_min", min = 5, max = 20, step = 1, default = 8,
    percentage = false,
    tooltip = "Yards.",
})
tab2:Slider({
    text = "Charge up to",
    var = "dgf_charge_max", min = 10, max = 30, step = 1, default = 25,
    percentage = false,
    tooltip = "Yards.",
})
tab2:Checkbox({
    text = "Bash to stop casts",
    var = "dgf_bash_interrupt", default = false,
    tooltip = "Interrupts a caster with a stun. Not in Method's priority so off.",
})

-- === DEFENSIVES ============================================================
local tab3 = ui:Tab("Defensives")
tab3:Checkbox({
    text = "Barkskin",
    var = "dgf_barkskin", default = true,
    tooltip = "Method: usable in forms now and your only damage-reduction cooldown. Use it early "
        .. "and often.",
})
tab3:Slider({
    text = "Barkskin below",
    var = "dgf_barkskin_hp", min = 20, max = 100, step = 5, default = 95,
    percentage = true,
    tooltip = "Health percent. 95 means 'as soon as I am hurt'.",
})
tab3:Checkbox({
    text = "Frenzied Regeneration",
    var = "dgf_frenzied_regen", default = true,
    tooltip = "Now a percentage heal, for dungeons and solo.",
})
tab3:Slider({
    text = "Frenzied Regeneration below",
    var = "dgf_frenzied_hp", min = 10, max = 80, step = 5, default = 40,
    percentage = true,
    tooltip = "Health percent.",
})
tab3:Slider({
    text = "Frenzied Regeneration needs rage",
    var = "dgf_frenzied_min_rage", min = 0, max = 60, step = 5, default = 10,
    percentage = false,
    tooltip = "It spends the bar.",
})

-- === FORM & BUFFS ==========================================================
local tab4 = ui:Tab("Form & Buffs")
tab4:Checkbox({
    text = "Keep Bear Form",
    var = "dgf_bear_form", default = true,
    tooltip = "Shifts into Dire Bear (or Bear) from any form.",
})
tab4:Slider({
    text = "Minimum gap between shifts",
    var = "dgf_shift_gap", min = 0, max = 10, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "A hard floor on how often the rotation shapeshifts.",
})
tab4:Checkbox({
    text = "Mark of the Wild",
    var = "dgf_motw", default = true,
    tooltip = "Out of combat while you can still cast; buffs run BEFORE the shift into Bear.",
})
tab4:Checkbox({
    text = "Prefer Gift of the Wild",
    var = "dgf_gift", default = false,
    tooltip = "Use the group version when known. Off by default.",
})
tab4:Checkbox({
    text = "Thorns",
    var = "dgf_thorns", default = true,
    tooltip = "Out of combat; adds threat while you are hit.",
})

-- === UTILITY ===============================================================
local tab5 = ui:Tab("Utility")
tab5:Text({ text = "Targeting and facing", header = true, size = 14 })
tab5:Checkbox({
    text = "Engage what attacks me or my party",
    var = "dgf_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you.",
})
tab5:Checkbox({
    text = "Defend party members too",
    var = "dgf_engage_party", default = true,
    tooltip = "Include party1-4.",
})
tab5:Slider({
    text = "Respect my target clear for",
    var = "dgf_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "After YOU clear your target, do not re-acquire for this long.",
})
tab5:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "dgf_face_when_attacked", default = true,
    tooltip = "Unreadable = turn anyway.",
})
tab5:Checkbox({
    text = "Start auto-attack",
    var = "dgf_auto_attack", default = true,
    tooltip = "Rage comes from the swing.",
})
tab5:Slider({
    text = "Open on a target within",
    var = "dgf_open_range", min = 8, max = 35, step = 1, default = 25,
    percentage = false,
    tooltip = "Yards.",
})

return ui
