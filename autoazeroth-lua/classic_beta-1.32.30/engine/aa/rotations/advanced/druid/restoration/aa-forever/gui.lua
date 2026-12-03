-- Restoration Druid (AA Forever) -- gui.lua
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

local ui, settings, cmd = AA.UI:New("Restoration Druid (AA Forever)")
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
tabBuild:Text({ text = "Restoration Druid (AA Forever) - talent build", header = true, size = 14 })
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


-- === HEALING ===============================================================
local tab0 = ui:Tab("Healing")
tab0:Text({ text = "Method: no fixed rotation -- anticipate damage and choose the right spell", header = true, size = 14 })
tab0:Checkbox({
    text = "Healing Touch",
    var = "drf_healing_touch", default = true,
    tooltip = "Method: substantial single-target healing, your go-to to sustain a tank.",
})
tab0:Slider({
    text = "Healing Touch below",
    var = "drf_ht_hp", min = 10, max = 100, step = 5, default = 60,
    percentage = true,
    tooltip = "Health percent of the lowest member.",
})
tab0:Checkbox({
    text = "Regrowth",
    var = "drf_regrowth", default = true,
    tooltip = "Method: immediate healing on someone who needs it. Not re-applied over a live one.",
})
tab0:Slider({
    text = "Regrowth below",
    var = "drf_regrowth_hp", min = 10, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "Health percent.",
})
tab0:Slider({
    text = "Re-apply Regrowth with this long left",
    var = "drf_regrowth_refresh", min = 0, max = 8, step = 1, default = 2,
    percentage = false, valueType = "s",
    tooltip = "Seconds.",
})
tab0:Checkbox({
    text = "Rejuvenation",
    var = "drf_rejuvenation", default = true,
    tooltip = "Method: blanket HoT before incoming damage. Instant, so it works while moving.",
})
tab0:Slider({
    text = "Rejuvenation below",
    var = "drf_rejuv_hp", min = 20, max = 100, step = 1, default = 88,
    percentage = true,
    tooltip = "Health percent.",
})
tab0:Slider({
    text = "Re-apply Rejuvenation with this long left",
    var = "drf_rejuv_refresh", min = 0, max = 8, step = 1, default = 2,
    percentage = false, valueType = "s",
    tooltip = "Seconds.",
})
tab0:Checkbox({
    text = "Keep Rejuvenation on my focus",
    var = "drf_rejuv_focus", default = true,
    tooltip = "Set your focus to the tank; Rejuvenation is kept on it before damage lands.",
})
tab0:Checkbox({
    text = "Swiftmend",
    var = "drf_swiftmend", default = true,
    tooltip = "Method: emergency instant heal on a target that has your Rejuvenation or Regrowth "
        .. "(it consumes one).",
})
tab0:Slider({
    text = "Swiftmend below",
    var = "drf_swiftmend_hp", min = 10, max = 90, step = 5, default = 45,
    percentage = true,
    tooltip = "Health percent.",
})
tab0:Checkbox({
    text = "Nature's Swiftness + Healing Touch",
    var = "drf_natures_swiftness", default = true,
    tooltip = "Method: makes Healing Touch instant for a big emergency heal. Arms first, then the "
        .. "heal goes out on the next tick.",
})
tab0:Slider({
    text = "Nature's Swiftness below",
    var = "drf_ns_hp", min = 5, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "Health percent of the lowest member.",
})
tab0:Checkbox({
    text = "Only instant heals while moving",
    var = "drf_moving_instants", default = true,
    tooltip = "While you move, cast only Rejuvenation, Swiftmend and the Nature's Swiftness heal. "
        .. "Untick to attempt casts anyway.",
})

-- === GROUP HEALS ===========================================================
local tab1 = ui:Tab("Group heals")
tab1:Text({ text = "Tranquility and Wild Growth", header = true, size = 14 })
tab1:Checkbox({
    text = "Tranquility",
    var = "drf_tranquility", default = true,
    tooltip = "Method: the group-heal cooldown to stabilise a heavy-damage window. A channel, so it "
        .. "waits until you stand still.",
})
tab1:Slider({
    text = "Count members below",
    var = "drf_tranq_hp", min = 10, max = 90, step = 5, default = 45,
    percentage = true,
    tooltip = "Health percent that counts as hurt for Tranquility.",
})
tab1:Slider({
    text = "Tranquility when this many are hurt",
    var = "drf_tranq_min", min = 2, max = 10, step = 1, default = 3,
    percentage = false,
    tooltip = "Members.",
})
tab1:Checkbox({
    text = "Wild Growth",
    var = "drf_wild_growth", default = true,
    tooltip = "Method: AoE heal, relatively high mana cost, best on Omen of Clarity procs.",
})
tab1:Slider({
    text = "Count members below",
    var = "drf_wg_hp", min = 20, max = 100, step = 5, default = 75,
    percentage = true,
    tooltip = "Health percent that counts as hurt for Wild Growth.",
})
tab1:Slider({
    text = "Wild Growth when this many are hurt",
    var = "drf_wg_min", min = 2, max = 10, step = 1, default = 3,
    percentage = false,
    tooltip = "Members.",
})
tab1:Checkbox({
    text = "Wild Growth only on an Omen of Clarity proc",
    var = "drf_wg_clearcast_only", default = true,
    tooltip = "Method: use it alongside Omen procs whenever possible. Untick to cast it on mana "
        .. "alone.",
})
tab1:Slider({
    text = "Free-cast threshold (Omen of Clarity)",
    var = "drf_clearcast_hp", min = 50, max = 100, step = 5, default = 90,
    percentage = true,
    tooltip = "While Clearcasting is up, Healing Touch and Regrowth are used on anyone below this, "
        .. "since the cast costs nothing.",
})

-- === TARGETS ===============================================================
local tab2 = ui:Tab("Targets")
tab2:Text({ text = "Who gets healed", header = true, size = 14 })
tab2:Checkbox({
    text = "Heal my focus first when hurt",
    var = "drf_focus_priority", default = true,
    tooltip = "Set your focus to the tank; it jumps the queue while below the focus threshold.",
})
tab2:Slider({
    text = "Focus counts as hurt below",
    var = "drf_focus_hp", min = 30, max = 100, step = 5, default = 80,
    percentage = true,
    tooltip = "Health percent.",
})
tab2:Slider({
    text = "Heal members within",
    var = "drf_heal_range", min = 20, max = 45, step = 1, default = 40,
    percentage = false,
    tooltip = "Yards. A distance that cannot be read does not exclude anyone.",
})
tab2:Slider({
    text = "Do nothing while everyone is above",
    var = "drf_skip_above_hp", min = 80, max = 100, step = 1, default = 98,
    percentage = true,
    tooltip = "Health percent. Stops overhealing and spending mana on scratches.",
})
tab2:Checkbox({
    text = "Heal myself",
    var = "drf_include_self", default = true,
    tooltip = "Include yourself among the people to heal.",
})
tab2:Checkbox({
    text = "Heal party pets",
    var = "drf_heal_pets", default = false,
    tooltip = "Include your pet and party pets (party only). Off by default.",
})
tab2:Dropdown({
    text = "Wild Growth centres on",
    var = "drf_wg_target", default = "lowest",
    options = {
        { value = "lowest", label = "Lowest health" },
        { value = "focus", label = "My focus" },
    },
    tooltip = "Wild Growth heals the target and those around it: the LOWEST member, or your FOCUS "
        .. "(the tank).",
})
tab2:Slider({
    text = "Rank myself this much lower",
    var = "drf_self_bias", min = 0, max = 20, step = 1, default = 0,
    percentage = false,
    tooltip = "Health percent subtracted from your own health when choosing who is lowest.",
})

-- === MANA & DAMAGE =========================================================
local tab3 = ui:Tab("Mana & Damage")
tab3:Text({ text = "Innervate, Omen fishing, Rebirth", header = true, size = 14 })
tab3:Checkbox({
    text = "Innervate yourself",
    var = "drf_innervate", default = true,
    tooltip = "Method: use Innervate strategically to sustain mana. Known()-gated.",
})
tab3:Slider({
    text = "Innervate below",
    var = "drf_innervate_mana", min = 5, max = 70, step = 5, default = 30,
    percentage = true,
    tooltip = "Mana percent, in combat.",
})
tab3:Checkbox({
    text = "Wrath when nobody needs healing",
    var = "drf_wrath", default = true,
    tooltip = "Method: DPS with Wrath in downtime to fish for Omen of Clarity procs. Always the "
        .. "highest rank, because a downranked spell may not trigger the proc.",
})
tab3:Slider({
    text = "Wrath only if everyone is above",
    var = "drf_wrath_min_hp", min = 60, max = 100, step = 5, default = 90,
    percentage = true,
    tooltip = "Health percent.",
})
tab3:Slider({
    text = "Wrath only above this mana",
    var = "drf_wrath_min_mana", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "Mana percent.",
})
tab3:Checkbox({
    text = "Rebirth dead party members in combat",
    var = "drf_rebirth", default = false,
    tooltip = "Off by default: it uses a reagent unless you have Reagent Economy.",
})
tab3:Slider({
    text = "Rebirth needs this much mana",
    var = "drf_rebirth_min_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Rebirth is expensive.",
})

-- === OUT OF COMBAT =========================================================
local tab4 = ui:Tab("Out of combat")
tab4:Text({ text = "Top-ups and buffs", header = true, size = 14 })
tab4:Checkbox({
    text = "Top up the group before a pull",
    var = "drf_ooc_heal", default = true,
    tooltip = "One direct heal on the lowest member out of combat.",
})
tab4:Slider({
    text = "Top up below",
    var = "drf_ooc_heal_hp", min = 30, max = 100, step = 5, default = 80,
    percentage = true,
    tooltip = "Health percent.",
})
tab4:Checkbox({
    text = "Mark of the Wild",
    var = "drf_motw", default = true,
    tooltip = "On yourself, any rank, Gift of the Wild counts.",
})
tab4:Checkbox({
    text = "Buff the party too",
    var = "drf_motw_party", default = true,
    tooltip = "Casts on group members missing it, within the buff range.",
})
tab4:Slider({
    text = "Buff members within",
    var = "drf_buff_range", min = 10, max = 40, step = 1, default = 30,
    percentage = false,
    tooltip = "Yards.",
})
tab4:Checkbox({
    text = "Prefer Gift of the Wild",
    var = "drf_gift", default = false,
    tooltip = "Use the group version when known. Off by default.",
})
tab4:Checkbox({
    text = "Thorns",
    var = "drf_thorns", default = false,
    tooltip = "On yourself. Off by default.",
})
tab4:Checkbox({
    text = "Leave any form to heal",
    var = "drf_leave_form", default = true,
    tooltip = "A healer in Cat, Bear, Moonkin or Travel Form cannot heal; leave it.",
})
tab4:Slider({
    text = "Minimum gap between shifts",
    var = "drf_shift_gap", min = 0, max = 10, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "A hard floor on how often the rotation shapeshifts.",
})

return ui
