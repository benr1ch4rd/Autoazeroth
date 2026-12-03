-- Elemental Shaman (Forever) -- gui.lua
-- LOADS THIRD (spells, talents, gui, actor). The settings window.
--
-- EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA (tools/check_bijection.py).
-- A box wired to nothing is worse than a missing control: the user moves it,
-- nothing happens, and the rotation looks broken rather than unconfigured.
--
-- The var prefix ele_ and the window name below are unique to this bundle: the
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

local ui, settings, cmd = AA.UI:New("Elemental Shaman (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === ROTATION ====================================================
local tab1 = ui:Tab("Rotation")

tab1:Text({ text = "Single target", header = true, size = 13 })
tab1:Checkbox({
    text = "Lightning Bolt",
    var = "ele_lightning_bolt", default = true,
    tooltip = "The filler. The guide: most of your time is spent casting Lightning Bolt, with short "
        .. "breaks to re-apply Flame Shock. Switching this off leaves only the dot and the "
        .. "cooldowns.",
})
tab1:Checkbox({
    text = "Flame Shock",
    var = "ele_flame_shock", default = true,
    tooltip = "Cast Flame Shock and refresh it when it is about to fall off. Read through the "
        .. "recorded aura store; a dot whose clock cannot be read counts as up and is left alone "
        .. "rather than re-cast every tick.",
})
tab1:Slider({
    text = "Refresh Flame Shock below",
    var = "ele_flame_shock_refresh", min = 0, max = 10, step = 0.5, default = 2.5,
    percentage = false, valueType = "s",
    tooltip = "Re-apply when the dot has this many seconds left. Too high wastes the tail of the "
        .. "previous cast; too low lets it drop for a global.",
})
tab1:Slider({
    text = "Only dot targets that live longer than",
    var = "ele_flame_shock_min_ttd", min = 0, max = 30, step = 1, default = 8,
    percentage = false, valueType = "s",
    tooltip = "Skip the dot on a target the engine expects to die sooner than this. An unknown "
        .. "time-to-die does not skip it: a nil is a question, not a no.",
})
tab1:Slider({
    text = "Do not dot targets below health",
    var = "ele_dot_min_hp", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "A target about to die is not worth a dot. An unreadable health does not skip.",
})
tab1:Checkbox({
    text = "Lava Burst (not in the guide)",
    var = "ele_lava_burst", default = false,
    tooltip = "A rune ability on this client that the Method guide does not list, so it ships OFF. "
        .. "When on it is cast only while Flame Shock is on the target. Does nothing if you have "
        .. "not learned it.",
})
tab1:Sep()
tab1:Text({ text = "Area of effect", header = true, size = 13 })
tab1:Dropdown({
    text = "Rotation",
    var = "ele_aoe_mode", default = "auto",
    options = {
        { value = "auto", label = "Automatic - by number of enemies" },
        { value = "single", label = "Always single target" },
        { value = "aoe", label = "Always area of effect" },
    },
    tooltip = "Automatic switches to the AoE rotation when enough enemies stand within the radius "
        .. "below of your target.",
})
tab1:Slider({
    text = "Count enemies within",
    var = "ele_aoe_range", min = 5, max = 30, step = 1, default = 12,
    percentage = false, valueType = "yd",
    tooltip = "Radius around the target used to count the pack. Entries whose position cannot be "
        .. "read are not counted, so this can only under-count, never invent an enemy.",
})
tab1:Checkbox({
    text = "Chain Lightning",
    var = "ele_chain_lightning", default = true,
    tooltip = "The AoE button: cast on cooldown, and spammed while Lightning Mastery is up.",
})
tab1:Slider({
    text = "AoE rotation from",
    var = "ele_chain_min_targets", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Enemies needed before Automatic mode uses the AoE rotation. Also gates Lightning "
        .. "Mastery when it is set to AoE only.",
})
tab1:Checkbox({
    text = "Chain Lightning on a single target",
    var = "ele_chain_single", default = false,
    tooltip = "Off by default: on one target Lightning Bolt is the guide's filler.",
})
tab1:Checkbox({
    text = "Lightning Bolt while Chain Lightning is cooling down",
    var = "ele_aoe_filler", default = true,
    tooltip = "In the AoE rotation, fill the gaps instead of standing still.",
})
tab1:Checkbox({
    text = "Keep Flame Shock up in the AoE rotation",
    var = "ele_flame_shock_aoe", default = false,
    tooltip = "The guide's AoE list has no dot, so this ships OFF.",
})
tab1:Checkbox({
    text = "Fire Nova",
    var = "ele_fire_nova", default = true,
    tooltip = "The new spell this version adds: it makes your active fire totem erupt. In the AoE "
        .. "rotation it goes on cooldown. Needs a fire totem on the bar; with a bar that cannot "
        .. "be read it still tries.",
})
tab1:Slider({
    text = "Fire Nova from",
    var = "ele_fire_nova_min_targets", min = 1, max = 8, step = 1, default = 2,
    percentage = false,
    tooltip = "Enemies near the target before Fire Nova is used in the AoE rotation.",
})
tab1:Checkbox({
    text = "Fire Nova on a single target",
    var = "ele_fire_nova_single", default = false,
    tooltip = "Off by default: the guide's single-target list does not use it.",
})
tab1:Sep()
tab1:Text({ text = "Mana", header = true, size = 13 })
tab1:Slider({
    text = "Stop damage spells below mana",
    var = "ele_mana_floor", min = 0, max = 100, step = 5, default = 0,
    percentage = true,
    tooltip = "The guide warns about mana problems. At 0 the rotation casts until the bar is empty; "
        .. "raise it to pause damage and let mana return (interrupts, totems and heals keep "
        .. "their own floors). An unreadable mana bar counts as above the floor.",
})
tab1:Sep()
tab1:Text({ text = "Opening the fight", header = true, size = 13 })
tab1:Dropdown({
    text = "Pull with",
    var = "ele_pull", default = "lightning_bolt",
    options = {
        { value = "none", label = "Nothing - wait for the mob" },
        { value = "lightning_bolt", label = "Lightning Bolt" },
        { value = "flame_shock", label = "Flame Shock - instant, dots on the way in" },
        { value = "chain_lightning", label = "Chain Lightning" },
    },
    tooltip = "Used out of combat on a selected hostile target, once every second or two.",
})
tab1:Slider({
    text = "Only pull above mana",
    var = "ele_pull_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Below this the pull is skipped so the first fight does not start on an empty bar.",
})

-- === COOLDOWNS ===================================================
local tab2 = ui:Tab("Cooldowns")

tab2:Text({ text = "Lightning Mastery", header = true, size = 13 })
tab2:Checkbox({
    text = "Lightning Mastery",
    var = "ele_mastery", default = true,
    tooltip = "Your big cooldown (talent spell 16166; the client's own spell table calls it "
        .. "Elemental Mastery). Does nothing if the talent is not learned.",
})
tab2:Checkbox({
    text = "Only against a pack",
    var = "ele_mastery_aoe_only", default = false,
    tooltip = "Hold it until the AoE threshold is met, so it is spent on Chain Lightning spam.",
})
tab2:Slider({
    text = "Only when the target lives longer than",
    var = "ele_cd_min_ttd", min = 0, max = 60, step = 1, default = 12,
    percentage = false, valueType = "s",
    tooltip = "Skip cooldowns on a target that will be dead before they pay off. An unknown "
        .. "time-to-die lets the cooldown go.",
})
tab2:Checkbox({
    text = "Only on elites and bosses",
    var = "ele_cd_elite_only", default = false,
    tooltip = "Reads the unit classification; a classification that cannot be read does not block "
        .. "it.",
})
tab2:Sep()
tab2:Text({ text = "Racial", header = true, size = 13 })
tab2:Checkbox({
    text = "Use the racial damage cooldown",
    var = "ele_racial", default = true,
    tooltip = "Blood Fury or Berserking, whichever your race has. Inert for races without one.",
})
tab2:Checkbox({
    text = "Only together with Lightning Mastery",
    var = "ele_racial_with_mastery", default = true,
    tooltip = "The guide pairs them: cast Lightning Mastery and your racial ability. Ignored if you "
        .. "have not learned Mastery.",
})

-- === TOTEMS ======================================================
local tab3 = ui:Tab("Totems")

tab3:Text({ text = "Which totems", header = true, size = 13 })
tab3:Checkbox({
    text = "Manage totems",
    var = "ele_totems", default = true,
    tooltip = "One totem per element; a second of the same element replaces the first, so the "
        .. "rotation drops exactly one wanted totem per slot and only when the totem bar says it "
        .. "is gone.",
})
tab3:Checkbox({
    text = "Place totems in advance",
    var = "ele_totem_precombat", default = true,
    tooltip = "The guide: place totems in advance. Out of combat they are dropped only when a "
        .. "hostile is selected or you are in a group, so a solo walk does not spend mana on "
        .. "totems.",
})
tab3:Dropdown({
    text = "Fire",
    var = "ele_totem_fire", default = "auto",
    options = {
        { value = "auto", label = "Automatic - Searing, Magma on a pack" },
        { value = "searing", label = "Searing Totem" },
        { value = "magma", label = "Magma Totem" },
        { value = "flametongue", label = "Flametongue Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "Automatic follows the guide: Searing Totem for single target, Magma Totem for AoE, "
        .. "with a deadband so the two do not replace each other.",
})
tab3:Dropdown({
    text = "Earth",
    var = "ele_totem_earth", default = "strength",
    options = {
        { value = "strength", label = "Strength of Earth Totem" },
        { value = "stoneskin", label = "Stoneskin Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "A utility totem for the group.",
})
tab3:Dropdown({
    text = "Water",
    var = "ele_totem_water", default = "mana_spring",
    options = {
        { value = "mana_spring", label = "Mana Spring Totem" },
        { value = "healing_stream", label = "Healing Stream Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "Elemental is mana hungry, so Mana Spring is the default.",
})
tab3:Dropdown({
    text = "Air",
    var = "ele_totem_air", default = "windfury",
    options = {
        { value = "windfury", label = "Windfury Totem" },
        { value = "grace", label = "Grace of Air Totem" },
        { value = "none", label = "None" },
    },
    tooltip = "A utility totem for melee in the group.",
})
tab3:Sep()
tab3:Text({ text = "How they are placed", header = true, size = 13 })
tab3:Slider({
    text = "Automatic fire: Magma from",
    var = "ele_totem_magma_adds", min = 2, max = 10, step = 1, default = 3,
    percentage = false,
    tooltip = "Enemies near the target before Automatic fire swaps Searing for Magma. It swaps back "
        .. "two below this.",
})
tab3:Slider({
    text = "Only drop totems above mana",
    var = "ele_totem_mana", min = 0, max = 80, step = 5, default = 20,
    percentage = true,
    tooltip = "Totems are cheap, but not worth the last of the bar.",
})
tab3:Slider({
    text = "Re-drop after moving",
    var = "ele_totem_leash", min = 10, max = 80, step = 5, default = 35,
    percentage = false, valueType = "yd",
    tooltip = "A group totem has a radius. After you walk this far from where it was placed it "
        .. "counts as gone.",
})
tab3:Slider({
    text = "Minimum seconds between drops of one totem",
    var = "ele_totem_redrop", min = 5, max = 60, step = 1, default = 12,
    percentage = false, valueType = "s",
    tooltip = "A brake: whatever the bar says, the same totem is not dropped twice inside this "
        .. "window.",
})
tab3:Slider({
    text = "Re-drop when seconds left below",
    var = "ele_totem_refresh", min = 0, max = 30, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Only applies when the bar can report the remaining time.",
})

-- === DEFENSE =====================================================
local tab4 = ui:Tab("Defense")

tab4:Text({ text = "Shield", header = true, size = 13 })
tab4:Dropdown({
    text = "Shield",
    var = "ele_shield", default = "water",
    options = {
        { value = "water", label = "Water Shield" },
        { value = "lightning", label = "Lightning Shield" },
        { value = "none", label = "None" },
    },
    tooltip = "The guide counts Water Shield among the mana talents. If the chosen shield is not "
        .. "learned the other one stands in. They share a slot, so only one is ever kept up.",
})
tab4:Checkbox({
    text = "Refresh the shield in combat",
    var = "ele_shield_combat", default = true,
    tooltip = "Charges run out mid-fight; this puts it back.",
})
tab4:Sep()
tab4:Text({ text = "Interrupts and protection", header = true, size = 13 })
tab4:Checkbox({
    text = "Earth Shock to interrupt",
    var = "ele_interrupt", default = true,
    tooltip = "Fires at a target that is mid-cast or channelling and that can be interrupted; it "
        .. "ignores the damage mana floor.",
})
tab4:Slider({
    text = "Interrupt mana floor",
    var = "ele_interrupt_mana", min = 0, max = 60, step = 5, default = 10,
    percentage = true,
    tooltip = "The hard floor even an interrupt will not cross.",
})
tab4:Checkbox({
    text = "Grounding Totem against casters",
    var = "ele_grounding", default = false,
    tooltip = "Drops Grounding Totem when the target starts a cast. It holds the air slot for ten "
        .. "seconds before the wanted air totem comes back.",
})
tab4:Checkbox({
    text = "Purge magic buffs",
    var = "ele_purge", default = false,
    tooltip = "Purges when the recorded aura store shows a helpful magic aura on the target. No "
        .. "evidence means no cast.",
})
tab4:Slider({
    text = "Purge above mana",
    var = "ele_purge_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Purge is a spend, not a necessity.",
})
tab4:Sep()
tab4:Text({ text = "Healing yourself", header = true, size = 13 })
tab4:Checkbox({
    text = "Heal yourself when low",
    var = "ele_heal_self", default = true,
    tooltip = "Healing Wave, or Lesser Healing Wave when very low. Sits above the target check so "
        .. "it works with nothing selected.",
})
tab4:Slider({
    text = "Heal below health",
    var = "ele_heal_self_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your own health. An unreadable health does not heal.",
})
tab4:Slider({
    text = "Only heal above mana",
    var = "ele_heal_self_mana", min = 0, max = 100, step = 5, default = 15,
    percentage = true,
    tooltip = "Skip the heal when it cannot be paid for.",
})

-- === TARGETING ===================================================
local tab5 = ui:Tab("Targeting")

tab5:Text({ text = "Picking a fight", header = true, size = 13 })
tab5:Checkbox({
    text = "Target whatever is attacking me",
    var = "ele_auto_engage", default = true,
    tooltip = "When nothing hostile is selected and a mob is attacking you or a party member, it is "
        .. "targeted. Needs enemy nameplates on; with them off nothing is done.",
})
tab5:Checkbox({
    text = "Include party members",
    var = "ele_engage_party", default = true,
    tooltip = "Also engage mobs that are attacking someone in your party.",
})
tab5:Slider({
    text = "Respect a manual target clear for",
    var = "ele_engage_respect_clear", min = 0, max = 15, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "If you clear your own target to run away, do not re-engage for this long. 0 turns "
        .. "the pause off.",
})
tab5:Checkbox({
    text = "Only turn the character when something is on me",
    var = "ele_face_when_attacked", default = false,
    tooltip = "Off keeps the framework's default of facing the target to cast. On suppresses the "
        .. "turn unless a mob is attacking you, so a bot that is walking is not spun round.",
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
    tabBuild:Text({ text = "Elemental Shaman - talents", header = true, size = 14 })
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
