-- Restoration Shaman (Forever) -- gui.lua
-- LOADS THIRD (spells, talents, gui, actor). The settings window.
--
-- EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA (tools/check_bijection.py).
-- A box wired to nothing is worse than a missing control: the user moves it,
-- nothing happens, and the rotation looks broken rather than unconfigured.
--
-- The var prefix rst_ and the window name below are unique to this bundle: the
-- name keys the saved settings, so it must never collide with the levelling
-- bundle ("Shaman Levelling (Classic)") or either sibling spec.
--
-- Grey-mob targeting is bot-wide policy (Settings > Combat) and is read by the
-- framework through Classic.MayTarget, so it has no control here.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "SHAMAN" then return end

local ui, settings, cmd = AA.UI:New("Restoration Shaman (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === HEALING =====================================================
local tab1 = ui:Tab("Healing")

tab1:Text({ text = "Who gets healed", header = true, size = 13 })
tab1:Checkbox({
    text = "Heal the group",
    var = "rst_heal", default = true,
    tooltip = "Master switch for every heal below. Off leaves only totems, shields, cures and "
        .. "resurrection.",
})
tab1:Checkbox({
    text = "Include raid members",
    var = "rst_raid", default = true,
    tooltip = "In a group of more than five the roster is raid1..raidN. Off keeps to your own "
        .. "subgroup.",
})
tab1:Slider({
    text = "Ignore members further than",
    var = "rst_max_range", min = 20, max = 45, step = 1, default = 38,
    percentage = false, valueType = "yd",
    tooltip = "Members beyond this are not considered. A distance that cannot be read does not "
        .. "exclude anybody.",
})
tab1:Dropdown({
    text = "Who is first",
    var = "rst_priority", default = "lowest_pct",
    options = {
        { value = "lowest_pct", label = "Lowest health percentage" },
        { value = "lowest_deficit", label = "Largest health deficit" },
    },
    tooltip = "How the hurt members are ordered. A member whose health cannot be read is left out, "
        .. "not guessed at.",
})
tab1:Dropdown({
    text = "Main tank",
    var = "rst_tank_mode", default = "auto",
    options = {
        { value = "auto", label = "Automatic - group role, focus, then a Warrior" },
        { value = "focus", label = "My focus target" },
        { value = "none", label = "No tank" },
    },
    tooltip = "Decides who gets a standing Riptide, Earth Shield and the tank-first rule. A wrong "
        .. "guess only changes who is kept topped up first; it never stops anyone being healed.",
})
tab1:Slider({
    text = "Tank goes first below health",
    var = "rst_tank_hp", min = 10, max = 95, step = 5, default = 60,
    percentage = true,
    tooltip = "A tank under this health moves to the front of the direct-heal line.",
})
tab1:Slider({
    text = "Emergency below health",
    var = "rst_emergency_hp", min = 5, max = 60, step = 5, default = 30,
    percentage = true,
    tooltip = "Anyone under this gets the emergency sequence: Nature's Swiftness then Healing Wave, "
        .. "else Lesser Healing Wave, else Healing Wave.",
})
tab1:Sep()
tab1:Text({ text = "Direct heals", header = true, size = 13 })
tab1:Checkbox({
    text = "Healing Wave",
    var = "rst_hw", default = true,
    tooltip = "The big heal for sustained damage.",
})
tab1:Slider({
    text = "Healing Wave below health",
    var = "rst_hw_hp", min = 10, max = 95, step = 5, default = 55,
    percentage = true,
    tooltip = "Highest rank known is used.",
})
tab1:Checkbox({
    text = "Lesser Healing Wave",
    var = "rst_lhw", default = true,
    tooltip = "The fast heal for targets taking heavy damage: used below its own threshold, and in "
        .. "an emergency.",
})
tab1:Slider({
    text = "Lesser Healing Wave below health",
    var = "rst_lhw_hp", min = 10, max = 95, step = 5, default = 40,
    percentage = true,
    tooltip = "Below this the fast heal is preferred.",
})
tab1:Sep()
tab1:Text({ text = "Riptide", header = true, size = 13 })
tab1:Checkbox({
    text = "Riptide",
    var = "rst_riptide", default = true,
    tooltip = "The capstone HoT. Kept on the tank in combat, and put on members under the threshold "
        .. "below who lack it.",
})
tab1:Slider({
    text = "Riptide members below health",
    var = "rst_riptide_hp", min = 10, max = 100, step = 5, default = 85,
    percentage = true,
    tooltip = "Anyone hurt this much and without Riptide gets one.",
})
tab1:Checkbox({
    text = "Keep Riptide on the tank in combat",
    var = "rst_riptide_tank", default = true,
    tooltip = "Re-applied when absent or about to expire. A remaining time that cannot be read is "
        .. "left alone.",
})
tab1:Slider({
    text = "Refresh the tank's Riptide below",
    var = "rst_riptide_refresh", min = 0, max = 6, step = 0.5, default = 2,
    percentage = false, valueType = "s",
    tooltip = "Seconds left.",
})
tab1:Sep()
tab1:Text({ text = "Chain Heal", header = true, size = 13 })
tab1:Checkbox({
    text = "Chain Heal",
    var = "rst_chain_heal", default = true,
    tooltip = "The group heal.",
})
tab1:Slider({
    text = "Count members below health",
    var = "rst_chain_hp", min = 10, max = 100, step = 5, default = 75,
    percentage = true,
    tooltip = "Only members this hurt count toward the minimum.",
})
tab1:Slider({
    text = "Minimum hurt members",
    var = "rst_chain_min", min = 2, max = 6, step = 1, default = 3,
    percentage = false,
    tooltip = "They must also stand close together.",
})
tab1:Slider({
    text = "Cluster radius",
    var = "rst_chain_radius", min = 5, max = 25, step = 1, default = 12,
    percentage = false, valueType = "yd",
    tooltip = "Members must be within this of the primary target. A distance that cannot be read "
        .. "does not count as close.",
})
tab1:Checkbox({
    text = "Prefer a target with Riptide",
    var = "rst_chain_prefer_riptide", default = true,
    tooltip = "The guide: Chain Heal targets that have Riptide active for maximum area healing.",
})
tab1:Sep()
tab1:Text({ text = "Nature's Swiftness", header = true, size = 13 })
tab1:Checkbox({
    text = "Nature's Swiftness in emergencies",
    var = "rst_nature_swiftness", default = true,
    tooltip = "The guide's uh-oh button: Nature's Swiftness, then an instant max-rank Healing Wave. "
        .. "Talent spell 16188. Does nothing without the talent.",
})
tab1:Slider({
    text = "Use below health",
    var = "rst_ns_hp", min = 5, max = 50, step = 5, default = 20,
    percentage = true,
    tooltip = "Must also be under the emergency threshold.",
})
tab1:Sep()
tab1:Text({ text = "Out of combat", header = true, size = 13 })
tab1:Checkbox({
    text = "Top off the group between fights",
    var = "rst_heal_ooc", default = true,
    tooltip = "One Healing Wave at a time on the most hurt member.",
})
tab1:Slider({
    text = "Top off below health",
    var = "rst_ooc_hp", min = 20, max = 100, step = 5, default = 80,
    percentage = true,
    tooltip = "Resting restores your own mana for free.",
})
tab1:Slider({
    text = "Only above mana",
    var = "rst_ooc_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Keeps the bar for the next pull.",
})
tab1:Checkbox({
    text = "Resurrect dead members",
    var = "rst_resurrect", default = true,
    tooltip = "Ancestral Spirit on a dead group member out of combat, once per member per 30 "
        .. "seconds.",
})

-- === MAINTENANCE =================================================
local tab2 = ui:Tab("Maintenance")

tab2:Text({ text = "Shields", header = true, size = 13 })
tab2:Dropdown({
    text = "Your shield",
    var = "rst_shield", default = "water",
    options = {
        { value = "water", label = "Water Shield" },
        { value = "lightning", label = "Lightning Shield" },
        { value = "none", label = "None" },
    },
    tooltip = "The guide: Water Shield is the biggest quality-of-life upgrade for mana. If the "
        .. "chosen shield is not learned the other stands in.",
})
tab2:Checkbox({
    text = "Refresh the shield in combat",
    var = "rst_shield_combat", default = true,
    tooltip = "Charges run out mid-fight.",
})
tab2:Checkbox({
    text = "Earth Shield on the tank",
    var = "rst_earth_shield", default = true,
    tooltip = "A rune ability here. Cast on the tank only; does nothing if not learned or there is "
        .. "no tank.",
})
tab2:Sep()
tab2:Text({ text = "Mana Tide Totem", header = true, size = 13 })
tab2:Checkbox({
    text = "Mana Tide Totem",
    var = "rst_mana_tide", default = true,
    tooltip = "In combat, in a group. It owns the water slot for its twelve seconds, so no other "
        .. "water totem is dropped over it.",
})
tab2:Slider({
    text = "Use below mana",
    var = "rst_mana_tide_mana", min = 5, max = 80, step = 5, default = 40,
    percentage = true,
    tooltip = "Your mana. An unreadable bar does not cast it.",
})
tab2:Sep()
tab2:Text({ text = "Cures", header = true, size = 13 })
tab2:Checkbox({
    text = "Cure Poison",
    var = "rst_cure_poison", default = true,
    tooltip = "From the recorded debuffs and their dispel type. No evidence means no cast.",
})
tab2:Checkbox({
    text = "Cure Disease",
    var = "rst_cure_disease", default = true,
    tooltip = "As above.",
})
tab2:Checkbox({
    text = "Cure in combat",
    var = "rst_cure_combat", default = true,
    tooltip = "Off keeps cures for between fights.",
})
tab2:Slider({
    text = "Cure above mana",
    var = "rst_cure_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Healing comes first.",
})
tab2:Sep()
tab2:Text({ text = "Ancestral Healing primer", header = true, size = 13 })
tab2:Checkbox({
    text = "Prime Ancestral Healing on the tank",
    var = "rst_ancestral_prime", default = false,
    tooltip = "The guide: the proc is worth casting downranked healing on the tank until it lands. "
        .. "Rank 1 Healing Wave on a hurt tank that lacks the buff, only while nobody needs a "
        .. "real heal. Off by default.",
})
tab2:Slider({
    text = "Casts per 25 seconds",
    var = "rst_ancestral_tries", min = 1, max = 6, step = 1, default = 3,
    percentage = false,
    tooltip = "A cap, so a proc that never lands does not drain the bar.",
})

-- === TOTEMS ======================================================
local tab3 = ui:Tab("Totems")

tab3:Text({ text = "Which totems", header = true, size = 13 })
tab3:Checkbox({
    text = "Manage totems",
    var = "rst_totems", default = true,
    tooltip = "One totem per element; a second of the same element replaces the first, so the "
        .. "rotation drops exactly one wanted totem per slot and only when the totem bar says it "
        .. "is gone.",
})
tab3:Checkbox({
    text = "Place totems in advance",
    var = "rst_totem_precombat", default = true,
    tooltip = "Out of combat they are dropped only when you are in a group or a hostile is "
        .. "selected.",
})
tab3:Dropdown({
    text = "Earth",
    var = "rst_totem_earth", default = "strength",
    options = {
        { value = "strength", label = "Strength of Earth Totem" },
        { value = "stoneskin", label = "Stoneskin Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "The guide names Strength of Earth Totem.",
})
tab3:Dropdown({
    text = "Air",
    var = "rst_totem_air", default = "windfury",
    options = {
        { value = "windfury", label = "Windfury Totem" },
        { value = "grace", label = "Grace of Air Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "The guide names Windfury Totem.",
})
tab3:Dropdown({
    text = "Water",
    var = "rst_totem_water", default = "mana_spring",
    options = {
        { value = "mana_spring", label = "Mana Spring Totem" },
        { value = "healing_stream", label = "Healing Stream Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "Both are strengthened by the Restoration totem talents.",
})
tab3:Dropdown({
    text = "Fire",
    var = "rst_totem_fire", default = "none",
    options = {
        { value = "none", label = "None" },
        { value = "flametongue", label = "Flametongue Totem" },
    },
    tooltip = "The guide names no fire totem for healers.",
})
tab3:Sep()
tab3:Text({ text = "How they are placed", header = true, size = 13 })
tab3:Slider({
    text = "Only drop totems above mana",
    var = "rst_totem_mana", min = 0, max = 80, step = 5, default = 20,
    percentage = true,
    tooltip = "An unreadable bar counts as above.",
})
tab3:Slider({
    text = "Re-drop after moving",
    var = "rst_totem_leash", min = 10, max = 80, step = 5, default = 35,
    percentage = false, valueType = "yd",
    tooltip = "After you walk this far from where a totem was placed it counts as gone.",
})
tab3:Slider({
    text = "Minimum seconds between drops of one totem",
    var = "rst_totem_redrop", min = 5, max = 60, step = 1, default = 12,
    percentage = false, valueType = "s",
    tooltip = "A brake against a misreading bar.",
})
tab3:Slider({
    text = "Re-drop when seconds left below",
    var = "rst_totem_refresh", min = 0, max = 30, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Only when the bar can report remaining time.",
})

-- === BUILD ===================================================================
--
-- The recommended talent builds, from talents.lua (Method WoW Forever guide,
-- decoded and checked against the client trait tables). Nothing here applies
-- talents: it tells you what to take, and in which order.
local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "SHAMAN", ns) end

local function nodeNames()
    local CT = AA.ClassicTalentBuilds and AA.ClassicTalentBuilds.SHAMAN
    return CT and CT.nodes or {}, CT and CT.specs or {}
end

local function summary(build)
    local nodes, specs = nodeNames()
    local order, rank, treeOf = {}, {}, {}
    for _, p in ipairs(build.picks or {}) do
        local id = p[1]
        if not rank[id] then order[#order + 1] = id end
        rank[id] = p[2]
    end
    local lines = {}
    for tree = 1, 3 do
        local parts = {}
        for _, id in ipairs(order) do
            local node = nodes[id]
            if node and node.spec == tree then
                parts[#parts + 1] = tostring(node.name) .. " " .. rank[id]
            end
        end
        if #parts > 0 then
            lines[#lines + 1] = tostring(specs[tree] or tree) .. ": " .. table.concat(parts, ", ")
        end
    end
    return lines
end

local TB = ns.talents
if type(TB) == "table" and type(TB.builds) == "table" then
    tabBuild:Text({ text = "Restoration Shaman - talents", header = true, size = 14 })
    tabBuild:Text({ text = "One point per level from 10; 51 points at the level 60 cap. Source: the Method WoW Forever guide, talents page." })
    for _, b in ipairs(TB.builds) do
        tabBuild:Sep()
        tabBuild:Text({ text = tostring(b.title) .. "   (" .. tostring(b.split) .. ")", header = true, size = 13 })
        if b.note then tabBuild:Text({ text = b.note }) end
        for _, line in ipairs(summary(b)) do tabBuild:Text({ text = line }) end
    end
else
    tabBuild:Text({ text = "No talent build data was loaded." })
end
