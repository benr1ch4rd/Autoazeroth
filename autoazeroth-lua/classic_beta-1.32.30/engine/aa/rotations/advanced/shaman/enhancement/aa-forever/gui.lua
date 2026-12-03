-- Enhancement Shaman (Forever) -- gui.lua
-- LOADS THIRD (spells, talents, gui, actor). The settings window.
--
-- EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA (tools/check_bijection.py).
-- A box wired to nothing is worse than a missing control: the user moves it,
-- nothing happens, and the rotation looks broken rather than unconfigured.
--
-- The var prefix enh_ and the window name below are unique to this bundle: the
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

local ui, settings, cmd = AA.UI:New("Enhancement Shaman (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === ROTATION ====================================================
local tab1 = ui:Tab("Rotation")

tab1:Text({ text = "The swing and Stormstrike", header = true, size = 13 })
tab1:Checkbox({
    text = "Start melee auto attacks",
    var = "enh_auto_attack", default = true,
    tooltip = "The weapon swing is most of this spec's damage. This only starts the swing (once "
        .. "every couple of seconds, only in melee range, only if it is not already running); it "
        .. "never casts.",
})
tab1:Checkbox({
    text = "Stormstrike",
    var = "enh_stormstrike", default = true,
    tooltip = "Cast on cooldown. A talent (id 17364, from the talent table); does nothing without "
        .. "it.",
})
tab1:Sep()
tab1:Text({ text = "Maelstrom Weapon", header = true, size = 13 })
tab1:Checkbox({
    text = "Instant Lightning Bolt at full stacks",
    var = "enh_maelstrom", default = true,
    tooltip = "The guide: cast Lightning Bolt if you have 5 stacks of Maelstrom Weapon. Stacks come "
        .. "from the combat-log aura tracker; a count that cannot be read counts as zero, so "
        .. "this stays quiet rather than guessing.",
})
tab1:Slider({
    text = "Stacks needed",
    var = "enh_maelstrom_stacks", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Five is the guide. Lower spends the proc earlier.",
})
tab1:Checkbox({
    text = "Chain Lightning instead on a pack",
    var = "enh_maelstrom_chain", default = true,
    tooltip = "With enough enemies near, the full-stack cast becomes Chain Lightning.",
})
tab1:Slider({
    text = "Chain Lightning from",
    var = "enh_maelstrom_chain_adds", min = 2, max = 6, step = 1, default = 3,
    percentage = false,
    tooltip = "Enemies near the target.",
})
tab1:Sep()
tab1:Text({ text = "Shocks", header = true, size = 13 })
tab1:Checkbox({
    text = "Flame Shock",
    var = "enh_flame_shock", default = true,
    tooltip = "Maintain it. A dot whose clock cannot be read counts as up and is left alone.",
})
tab1:Slider({
    text = "Refresh Flame Shock below",
    var = "enh_flame_shock_refresh", min = 0, max = 10, step = 0.5, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Seconds left on the dot.",
})
tab1:Slider({
    text = "Only dot targets that live longer than",
    var = "enh_flame_shock_min_ttd", min = 0, max = 30, step = 1, default = 8,
    percentage = false, valueType = "s",
    tooltip = "An unknown time-to-die does not skip the dot.",
})
tab1:Slider({
    text = "Do not dot targets below health",
    var = "enh_dot_min_hp", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "An unreadable health does not skip.",
})
tab1:Checkbox({
    text = "Earth Shock",
    var = "enh_earth_shock", default = true,
    tooltip = "The next button after Stormstrike and a full Maelstrom Weapon. All shocks share one "
        .. "cooldown.",
})
tab1:Sep()
tab1:Text({ text = "Fire Nova", header = true, size = 13 })
tab1:Checkbox({
    text = "Fire Nova",
    var = "enh_fire_nova", default = true,
    tooltip = "Makes your active fire totem erupt. The last button in the single-target list; it "
        .. "needs a fire totem on the bar (an unreadable bar still tries).",
})
tab1:Slider({
    text = "Fire Nova from",
    var = "enh_fire_nova_min_targets", min = 1, max = 8, step = 1, default = 1,
    percentage = false,
    tooltip = "Enemies near the target before it is used at all.",
})
tab1:Slider({
    text = "Fire Nova above Stormstrike from",
    var = "enh_fire_nova_first_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "The guide: against multiple targets Fire Nova outranks Stormstrike and is pressed on "
        .. "cooldown.",
})
tab1:Slider({
    text = "Count enemies within",
    var = "enh_aoe_range", min = 5, max = 30, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "Radius around the target used to count the pack.",
})
tab1:Sep()
tab1:Text({ text = "Rune abilities (not in the guide)", header = true, size = 13 })
tab1:Checkbox({
    text = "Lava Lash",
    var = "enh_lava_lash", default = false,
    tooltip = "A rune ability the guide does not list, so it ships OFF. Does nothing if you have "
        .. "not learned it.",
})
tab1:Checkbox({
    text = "Molten Blast",
    var = "enh_molten_blast", default = false,
    tooltip = "As above.",
})
tab1:Sep()
tab1:Text({ text = "Mana", header = true, size = 13 })
tab1:Slider({
    text = "Stop shocks and Fire Nova below mana",
    var = "enh_mana_floor", min = 0, max = 100, step = 5, default = 15,
    percentage = true,
    tooltip = "Stormstrike and the free Maelstrom Weapon cast are never held back. An unreadable "
        .. "mana bar counts as above the floor.",
})
tab1:Sep()
tab1:Text({ text = "Opening the fight", header = true, size = 13 })
tab1:Dropdown({
    text = "Pull with",
    var = "enh_pull", default = "flame_shock",
    options = {
        { value = "none", label = "Nothing - walk up and swing" },
        { value = "flame_shock", label = "Flame Shock - instant, dots on the way in" },
        { value = "lightning_bolt", label = "Lightning Bolt" },
        { value = "earth_shock", label = "Earth Shock" },
    },
    tooltip = "Used out of combat on a selected hostile target.",
})
tab1:Slider({
    text = "Only pull from beyond",
    var = "enh_pull_range", min = 8, max = 40, step = 1, default = 12,
    percentage = false, valueType = "yd",
    tooltip = "Nearer than this the mob arrives before the cast lands, so you just swing. A "
        .. "distance that cannot be read does not pull.",
})

-- === COOLDOWNS ===================================================
local tab2 = ui:Tab("Cooldowns")

tab2:Text({ text = "Rage of the Farseer", header = true, size = 13 })
tab2:Checkbox({
    text = "Rage of the Farseer",
    var = "enh_rage_farseer", default = true,
    tooltip = "The guide's offensive cooldown for key windows. A class spell here (id 425336). Only "
        .. "used while in melee range of the target.",
})
tab2:Slider({
    text = "Only when the target lives longer than",
    var = "enh_cd_min_ttd", min = 0, max = 60, step = 1, default = 15,
    percentage = false, valueType = "s",
    tooltip = "An unknown time-to-die lets the cooldown go.",
})
tab2:Slider({
    text = "Only with at least this many enemies",
    var = "enh_cd_min_targets", min = 1, max = 8, step = 1, default = 1,
    percentage = false,
    tooltip = "Raise it to hold the cooldown for packs.",
})
tab2:Checkbox({
    text = "Only on elites and bosses",
    var = "enh_cd_elite_only", default = false,
    tooltip = "A classification that cannot be read does not block it.",
})
tab2:Sep()
tab2:Text({ text = "Racial", header = true, size = 13 })
tab2:Checkbox({
    text = "Use the racial damage cooldown",
    var = "enh_racial", default = true,
    tooltip = "Blood Fury or Berserking, whichever your race has.",
})
tab2:Checkbox({
    text = "Only together with Rage of the Farseer",
    var = "enh_racial_with_rage", default = true,
    tooltip = "Ignored if you have not learned Rage of the Farseer.",
})

-- === TOTEMS AND IMBUE ============================================
local tab3 = ui:Tab("Totems and Imbue")

tab3:Text({ text = "Totems", header = true, size = 13 })
tab3:Checkbox({
    text = "Manage totems",
    var = "enh_totems", default = true,
    tooltip = "One totem per element; a second of the same element replaces the first, so the "
        .. "rotation drops exactly one wanted totem per slot and only when the totem bar says it "
        .. "is gone.",
})
tab3:Checkbox({
    text = "Place totems in advance",
    var = "enh_totem_precombat", default = true,
    tooltip = "Out of combat they are dropped only when a hostile is selected or you are in a "
        .. "group.",
})
tab3:Dropdown({
    text = "Fire",
    var = "enh_totem_fire", default = "auto",
    options = {
        { value = "auto", label = "Automatic - Searing, Magma on a pack" },
        { value = "searing", label = "Searing Totem" },
        { value = "magma", label = "Magma Totem" },
        { value = "flametongue", label = "Flametongue Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "The guide: maintain Searing Totem / Magma Totem. Automatic swaps on pack size with a "
        .. "deadband.",
})
tab3:Dropdown({
    text = "Earth",
    var = "enh_totem_earth", default = "strength",
    options = {
        { value = "strength", label = "Strength of Earth Totem" },
        { value = "stoneskin", label = "Stoneskin Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "The guide: usually Strength of Earth Totem.",
})
tab3:Dropdown({
    text = "Air",
    var = "enh_totem_air", default = "grace",
    options = {
        { value = "grace", label = "Grace of Air Totem" },
        { value = "windfury", label = "Windfury Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "The guide: usually Grace of Air Totem.",
})
tab3:Dropdown({
    text = "Water",
    var = "enh_totem_water", default = "none",
    options = {
        { value = "none", label = "None" },
        { value = "mana_spring", label = "Mana Spring Totem" },
        { value = "healing_stream", label = "Healing Stream Totem" },
    },
    tooltip = "The guide names no water totem, so none by default.",
})
tab3:Slider({
    text = "Automatic fire: Magma from",
    var = "enh_totem_magma_adds", min = 2, max = 10, step = 1, default = 3,
    percentage = false,
    tooltip = "It swaps back two below this.",
})
tab3:Slider({
    text = "Only drop totems above mana",
    var = "enh_totem_mana", min = 0, max = 80, step = 5, default = 20,
    percentage = true,
    tooltip = "An unreadable bar counts as above.",
})
tab3:Slider({
    text = "Re-drop after moving",
    var = "enh_totem_leash", min = 10, max = 80, step = 5, default = 35,
    percentage = false, valueType = "yd",
    tooltip = "After you walk this far from where a totem was placed it counts as gone.",
})
tab3:Slider({
    text = "Minimum seconds between drops of one totem",
    var = "enh_totem_redrop", min = 5, max = 60, step = 1, default = 12,
    percentage = false, valueType = "s",
    tooltip = "A brake against a misreading bar.",
})
tab3:Slider({
    text = "Re-drop when seconds left below",
    var = "enh_totem_refresh", min = 0, max = 30, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Only when the bar can report remaining time.",
})
tab3:Sep()
tab3:Text({ text = "Weapon imbue", header = true, size = 13 })
tab3:Dropdown({
    text = "Main hand",
    var = "enh_imbue", default = "windfury",
    options = {
        { value = "windfury", label = "Windfury Weapon" },
        { value = "flametongue", label = "Flametongue Weapon" },
        { value = "rockbiter", label = "Rockbiter Weapon" },
        { value = "frostbrand", label = "Frostbrand Weapon" },
        { value = "none", label = "None" },
    },
    tooltip = "The guide plays a two-handed weapon, so only the main hand is imbued. If the chosen "
        .. "imbue is not learned the best learned one stands in.",
})
tab3:Slider({
    text = "Re-apply when seconds left below",
    var = "enh_imbue_refresh", min = 0, max = 600, step = 10, default = 120,
    percentage = false, valueType = "s",
    tooltip = "The imbue timer; an unreadable timer does nothing.",
})
tab3:Checkbox({
    text = "Re-apply in combat",
    var = "enh_imbue_combat", default = true,
    tooltip = "Off keeps imbue work for out of combat.",
})

-- === DEFENSE =====================================================
local tab4 = ui:Tab("Defense")

tab4:Text({ text = "Shield", header = true, size = 13 })
tab4:Dropdown({
    text = "Shield",
    var = "enh_shield", default = "lightning",
    options = {
        { value = "lightning", label = "Lightning Shield" },
        { value = "water", label = "Water Shield" },
        { value = "none", label = "None" },
    },
    tooltip = "They share a slot. If the chosen shield is not learned the other stands in.",
})
tab4:Checkbox({
    text = "Refresh the shield in combat",
    var = "enh_shield_combat", default = true,
    tooltip = "Charges run out mid-fight.",
})
tab4:Sep()
tab4:Text({ text = "Interrupts and protection", header = true, size = 13 })
tab4:Checkbox({
    text = "Earth Shock to interrupt",
    var = "enh_interrupt", default = true,
    tooltip = "Fires at a target that is mid-cast and can be interrupted; it ignores the shock mana "
        .. "floor.",
})
tab4:Slider({
    text = "Interrupt mana floor",
    var = "enh_interrupt_mana", min = 0, max = 60, step = 5, default = 10,
    percentage = true,
    tooltip = "The hard floor even an interrupt will not cross.",
})
tab4:Checkbox({
    text = "Grounding Totem against casters",
    var = "enh_grounding", default = false,
    tooltip = "Holds the air slot for ten seconds before the wanted air totem returns.",
})
tab4:Checkbox({
    text = "Purge magic buffs",
    var = "enh_purge", default = false,
    tooltip = "Only when the recorded aura store shows one on the target.",
})
tab4:Slider({
    text = "Purge above mana",
    var = "enh_purge_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Purge is a spend.",
})
tab4:Sep()
tab4:Text({ text = "Healing yourself", header = true, size = 13 })
tab4:Checkbox({
    text = "Heal yourself when low",
    var = "enh_heal_self", default = true,
    tooltip = "Healing Wave, or Lesser Healing Wave when very low.",
})
tab4:Slider({
    text = "Heal below health",
    var = "enh_heal_self_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "An unreadable health does not heal.",
})
tab4:Slider({
    text = "Only heal above mana",
    var = "enh_heal_self_mana", min = 0, max = 100, step = 5, default = 15,
    percentage = true,
    tooltip = "Skip the heal when it cannot be paid for.",
})

-- === TARGETING ===================================================
local tab5 = ui:Tab("Targeting")

tab5:Text({ text = "Picking a fight", header = true, size = 13 })
tab5:Checkbox({
    text = "Target whatever is attacking me",
    var = "enh_auto_engage", default = true,
    tooltip = "When nothing hostile is selected and a mob is attacking you or a party member, it is "
        .. "targeted. Needs enemy nameplates on.",
})
tab5:Checkbox({
    text = "Include party members",
    var = "enh_engage_party", default = true,
    tooltip = "Also engage mobs attacking your party.",
})
tab5:Slider({
    text = "Respect a manual target clear for",
    var = "enh_engage_respect_clear", min = 0, max = 15, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "If you clear your target to run away, do not re-engage for this long. 0 turns the "
        .. "pause off.",
})
tab5:Checkbox({
    text = "Only turn the character when something is on me",
    var = "enh_face_when_attacked", default = false,
    tooltip = "Off keeps the framework default of facing the target to cast.",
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
    tabBuild:Text({ text = "Enhancement Shaman - talents", header = true, size = 14 })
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
