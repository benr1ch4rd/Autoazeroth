-- Warlock Destruction (Forever) -- gui.lua
-- LOADS SECOND (tier 1), between spells.lua and actor.lua: the settings window.
--
-- EVERY var declared here is read exactly once by actor.lua and every setting
-- actor.lua reads is declared here (tools/check_bijection.py, both diffs empty).
-- The var prefix wlx_ and the UI name below are UNIQUE to this bundle: the name
-- keys the saved settings, so two bundles sharing one would trample each other.
--
-- A toggle and :Known() are separate gates on purpose. :Known() asks the
-- SPELLBOOK what the character can cast; the toggle asks what the user wants.
-- A talent spell (Wrack, Conflagrate, Soul Link ...) is simply inert until the
-- talent is learned, whatever the box says.
--
-- There is deliberately NO master enable box: loading the rotation is the enable.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "WARLOCK" then return end

local ui, settings, cmd = AA.UI:New("Warlock Destruction (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === DAMAGE ===
local tabDamage = ui:Tab("Damage")

tabDamage:Checkbox({
    text = "One spell at a time",
    var = "wlx_dot_serial", default = true,
    tooltip = "After a spell goes out, wait for its cast AND the global cooldown "
        .. "before the next. The client refuses a spell sent into the global, "
        .. "and that refusal reads as a stuck rotation. Turn off only if your "
        .. "latency is very low.",
})

tabDamage:Slider({
    text = "Pure dots need this much life left (s)",
    var = "wlx_dot_ttd", min = 0, max = 30, step = 1, default = 8,
    tooltip = "Corruption, Bane of Agony, Siphon Life and the curse are PURE "
        .. "damage-over-time: all of their damage arrives after the cast, so on "
        .. "a target about to die it lands after the corpse. Below this expected "
        .. "time-to-die they are skipped. An unreadable time-to-die never blocks "
        .. "a dot.",
})

tabDamage:Slider({
    text = "Re-apply margin (s)",
    var = "wlx_dot_refresh", min = 0, max = 3, step = 0.5, default = 0.5,
    tooltip = "A dot is re-applied when what is left would run out during the cast "
        .. "plus this many seconds. Method: there is NO pandemic refresh here, "
        .. "so let a dot run its full duration -- keep this low. Raise it only "
        .. "if you see gaps between applications.",
})

tabDamage:Slider({
    text = "Filler needs this much life left (s)",
    var = "wlx_nuke_ttd", min = 0, max = 10, step = 1, default = 2,
    tooltip = "A hard-cast filler lands now and is only wasted when the target dies "
        .. "before the cast ends. A shorter threshold than the dot one, on "
        .. "purpose. Below it the filler is skipped and the wand can finish the "
        .. "target.",
})

tabDamage:Slider({
    text = "Do not start spells below this mana",
    var = "wlx_mana_floor", min = 0, max = 60, step = 5, default = 10,
    percentage = true,
    tooltip = "A SPEND floor: below it the damage spells wait and Life Tap / the "
        .. "wand take over. An unreadable mana bar counts as above the floor, "
        .. "never as empty.",
})

tabDamage:Dropdown({
    text = "Assigned curse",
    var = "wlx_curse", default = "elements",
    options = {
        { value = "elements", label = "Curse of the Elements - more fire/shadow damage taken" },
        { value = "recklessness", label = "Curse of Recklessness - less armour, more attack power" },
        { value = "weakness", label = "Curse of Weakness - less melee damage dealt" },
        { value = "tongues", label = "Curse of Tongues - slower enemy casts" },
        { value = "exhaustion", label = "Curse of Exhaustion - slows movement (talent)" },
        { value = "none", label = "None - I apply my own" },
    },
    tooltip = "Only ONE curse fits on a target. Method: communicate which curse "
        .. "each warlock applies in a group. Banes (Agony, Doom) are a separate "
        .. "slot and run alongside it.",
})

tabDamage:Slider({
    text = "Curse needs this much mana",
    var = "wlx_curse_mana", min = 0, max = 60, step = 5, default = 15,
    percentage = true,
    tooltip = "A curse is worth less than having the mana to keep casting, so it "
        .. "waits for a healthy bar.",
})

tabDamage:Checkbox({
    text = "Eureka! on cooldown",
    var = "wlx_eureka", default = true,
    tooltip = "A Forever spell: your next three damage spells cost 50% less mana, "
        .. "120 second cooldown, instant. Cast at the start of a fight worth "
        .. "dotting. No effect until learned.",
})

tabDamage:Checkbox({
    text = "Bane of Doom",
    var = "wlx_bane_doom", default = true,
    tooltip = "Method: Bane of Doom if the fight will last the full duration. Level "
        .. "60.",
})

tabDamage:Slider({
    text = "...when the target will live this long (s)",
    var = "wlx_doom_ttd", min = 20, max = 120, step = 5, default = 60,
    tooltip = "An UNREADABLE time-to-die falls to Bane of Agony -- the cheaper "
        .. "miss.",
})

tabDamage:Checkbox({
    text = "Bane of Agony when Doom is not worth it",
    var = "wlx_bane_agony", default = true,
    tooltip = "Method: Bane of Agony with Amplify Curse when under a minute remains "
        .. "and Doom is not active.",
})

tabDamage:Checkbox({
    text = "Amplify Curse before Bane of Agony",
    var = "wlx_amplify_curse", default = true,
    tooltip = "Cast only when Agony is about to be applied.",
})

tabDamage:Checkbox({
    text = "Immolate",
    var = "wlx_immolate", default = true,
    tooltip = "Leads the list: Conflagrate and Incinerate both hang off it.",
})

tabDamage:Checkbox({
    text = "Corruption",
    var = "wlx_corruption", default = true,
    tooltip = "Instant with five points in Improved Corruption (the Method build).",
})

tabDamage:Checkbox({
    text = "Conflagrate",
    var = "wlx_conflagrate", default = true,
    tooltip = "Method: Conflagrate if Immolate is active. Consumes Immolate unless "
        .. "you took Shadow and Flame -- see the hold below.",
})

tabDamage:Slider({
    text = "Hold Conflagrate until Immolate has under (s)",
    var = "wlx_conflag_left", min = 0, max = 12, step = 1, default = 0,
    tooltip = "0 = cast whenever Immolate is up (the Method build, which takes "
        .. "Shadow and Flame). For a build WITHOUT that talent, set ~4 so "
        .. "Conflagrate eats the tail of Immolate, not a fresh one.",
})

tabDamage:Checkbox({
    text = "Shadowburn",
    var = "wlx_shadowburn", default = true,
    tooltip = "Instant, costs a soul shard. Method lists it unconditionally and "
        .. "notes it is best timed with something dying.",
})

tabDamage:Slider({
    text = "...when the target is below",
    var = "wlx_shadowburn_hp", min = 10, max = 100, step = 5, default = 100,
    percentage = true,
    tooltip = "Target health percent. 100 = on cooldown (the guide); lower it to "
        .. "keep it as a finisher and save shards.",
})

tabDamage:Checkbox({
    text = "Incinerate",
    var = "wlx_incinerate", default = true,
    tooltip = "The filler (level 40): 'mostly focused on being able to cast "
        .. "Incinerate as much as possible'.",
})

tabDamage:Checkbox({
    text = "Shadow Bolt below level 40 / as fallback",
    var = "wlx_shadow_bolt", default = true,
    tooltip = "Used only when Incinerate is unavailable or switched off.",
})

tabDamage:Checkbox({
    text = "Rain of Fire on a pack",
    var = "wlx_rain_of_fire", default = false,
    tooltip = "OFF: a channel on the ground that pulls what it hits. Needs enough "
        .. "enemies, and never starts over another channel.",
})

tabDamage:Slider({
    text = "...with at least this many enemies",
    var = "wlx_rof_count", min = 2, max = 10, step = 1, default = 4,
    tooltip = "Counted around you. The count can only under-count.",
})

tabDamage:Slider({
    text = "...within this range (yd)",
    var = "wlx_rof_range", min = 5, max = 30, step = 1, default = 10,
    tooltip = "Radius of the count.",
})

tabDamage:Slider({
    text = "...and this much mana",
    var = "wlx_rof_mana", min = 0, max = 80, step = 5, default = 30,
    percentage = true,
    tooltip = "Rain of Fire is expensive.",
})

-- === PET ===
local tabPet = ui:Tab("Pet")

tabPet:Checkbox({
    text = "Summon my demon out of combat",
    var = "wlx_summon_pet", default = true,
    tooltip = "Summons the demon below when none is out, with the feet held for the "
        .. "cast. Gives up for 45 seconds after 15 seconds of failing, so a "
        .. "missing shard or mana never freezes the character.",
})

tabPet:Dropdown({
    text = "Demon",
    var = "wlx_pet", default = "succubus",
    options = {
        { value = "succubus", label = "Succubus / Incubus (Method)" },
        { value = "imp", label = "Imp" },
    },
    tooltip = "Method: summon the Succubus / Incubus before an encounter. The Imp "
        .. "is the alternative.",
})

tabPet:Checkbox({
    text = "Send the pet at my target",
    var = "wlx_pet_attack", default = false,
    tooltip = "OFF: UNMEASURED. protected.PetAttack is Unlock('PetAttack') and "
        .. "nothing has verified it on this client; the aa-classic warlock "
        .. "bundle refuses to ship it for the same reason. The pet normally "
        .. "engages on its own.",
})

tabPet:Checkbox({
    text = "Health Funnel to keep the pet alive",
    var = "wlx_health_funnel", default = false,
    tooltip = "Pours YOUR health into the pet. Gated from both ends below so it can "
        .. "never be how a warlock and its pet die together. A channel: it holds "
        .. "the rotation while it runs.",
})

tabPet:Slider({
    text = "...when the pet is below",
    var = "wlx_funnel_pet_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Pet health percent at or below which Health Funnel starts.",
})

tabPet:Slider({
    text = "...and I am above",
    var = "wlx_funnel_my_hp", min = 20, max = 100, step = 5, default = 70,
    percentage = true,
    tooltip = "Your own health percent. Below this you cannot afford to pay for the "
        .. "pet.",
})

-- === SURVIVAL ===
local tabSurvival = ui:Tab("Survival")

tabSurvival:Checkbox({
    text = "Demon Armor",
    var = "wlx_demon_armor", default = true,
    tooltip = "Keeps Demon Armor up out of combat (Method: tanky with Demon Armor). "
        .. "Rank-aware: any rank on you counts, so a rank-up never re-casts over "
        .. "a live buff.",
})

tabSurvival:Checkbox({
    text = "Make a Healthstone when I have none",
    var = "wlx_healthstone", default = true,
    tooltip = "COSTS A SOUL SHARD. Made only when none is in the bags, and only "
        .. "above the shard reserve below. An unreadable bag reads as 'cannot "
        .. "tell', never as 'none'.",
})

tabSurvival:Checkbox({
    text = "Use the Healthstone in an emergency",
    var = "wlx_use_healthstone", default = true,
    tooltip = "Instant, off the global, repeatable only as stones last. Used inside "
        .. "the band below.",
})

tabSurvival:DoubleSlider({
    text = "Healthstone health band",
    varMin = "wlx_hs_min", varMax = "wlx_hs_max",
    min = 0, max = 100, step = 5,
    defaultMin = 10, defaultMax = 40,
    percentage = true,
    tooltip = "Used only while your health is INSIDE this band. The high thumb is "
        .. "the trigger; the low thumb is a floor below which a stone cannot "
        .. "out-heal the damage.",
})

tabSurvival:Checkbox({
    text = "Make a Soulstone when I have none",
    var = "wlx_soulstone", default = false,
    tooltip = "COSTS A SOUL SHARD. Off by default: Method puts the stone on a "
        .. "HEALER, and nothing here can target a friend with an item. This "
        .. "makes one for your own use.",
})

tabSurvival:Checkbox({
    text = "Use my Soulstone on myself (out of combat)",
    var = "wlx_soulstone_use", default = false,
    tooltip = "Solo only. Re-applied at most every 25 minutes. In a group, put it "
        .. "on a healer by hand.",
})

tabSurvival:Slider({
    text = "Keep this many soul shards in reserve",
    var = "wlx_shard_keep", min = 0, max = 10, step = 1, default = 2,
    tooltip = "Shadowburn, Soul Fire, Healthstones and Soulstones only spend shards "
        .. "ABOVE this. Unreadable bags fail closed: not knowing the count is a "
        .. "reason not to burn one.",
})

tabSurvival:Checkbox({
    text = "Death Coil in an emergency",
    var = "wlx_death_coil", default = true,
    tooltip = "Instant, fears the target for 3 seconds and heals you for the damage "
        .. "dealt (Method: tanky with Death Coil). Cast at the target.",
})

tabSurvival:Slider({
    text = "...when my health is below",
    var = "wlx_death_coil_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percent.",
})

tabSurvival:Checkbox({
    text = "Drain Life when hurt",
    var = "wlx_drain_life", default = true,
    tooltip = "The only repeatable self-heal: no shard and no health cost. Method: "
        .. "Drain Life if your health ever gets low. A channel -- it holds the "
        .. "rotation while it runs.",
})

tabSurvival:Slider({
    text = "...when my health is below",
    var = "wlx_drain_life_hp", min = 5, max = 80, step = 5, default = 40,
    percentage = true,
    tooltip = "Your health percent.",
})

tabSurvival:Checkbox({
    text = "Howl of Terror on a pack",
    var = "wlx_howl", default = false,
    tooltip = "OFF: an area fear scatters a dungeon pack onto the rest of the room. "
        .. "Opt in for open world or a deliberate escape.",
})

tabSurvival:Slider({
    text = "...when my health is below",
    var = "wlx_howl_hp", min = 5, max = 80, step = 5, default = 40,
    percentage = true,
    tooltip = "Your health percent.",
})

tabSurvival:Slider({
    text = "...and this many enemies are close",
    var = "wlx_howl_count", min = 1, max = 8, step = 1, default = 2,
    tooltip = "Enemies within 10 yards. The count can only under-count (an enemy "
        .. "whose distance cannot be read is not counted).",
})

tabSurvival:Checkbox({
    text = "Fear a target when swarmed",
    var = "wlx_fear", default = false,
    tooltip = "OFF: a Fear that runs into a pack pulls the room. Gated on the enemy "
        .. "count below.",
})

tabSurvival:Slider({
    text = "...when this many enemies are close",
    var = "wlx_fear_adds", min = 1, max = 8, step = 1, default = 2,
    tooltip = "Enemies within 10 yards.",
})

-- === MANA ===
local tabMana = ui:Tab("Mana")

tabMana:Checkbox({
    text = "Life Tap",
    var = "wlx_lifetap", default = true,
    tooltip = "Trades health for mana. Method: Life Tap below 30% mana; it is how "
        .. "Affliction, Demonology and Destruction all manage mana.",
})

tabMana:DoubleSlider({
    text = "Life Tap health band",
    varMin = "wlx_lt_min", varMax = "wlx_lt_max",
    min = 0, max = 100, step = 5,
    defaultMin = 50, defaultMax = 95,
    percentage = true,
    tooltip = "Tapped only while your health is INSIDE this band. The low thumb "
        .. "stops it killing you to pay for a spell; the high thumb stops a "
        .. "full-health top-up loop out of combat.",
})

tabMana:Slider({
    text = "Tap when mana is below",
    var = "wlx_lifetap_mana", min = 5, max = 80, step = 5, default = 30,
    percentage = true,
    tooltip = "Mana percent. Method's number is 30.",
})

tabMana:Slider({
    text = "...but not when the fight ends within (s)",
    var = "wlx_lifetap_ttd", min = 0, max = 90, step = 5, default = 30,
    tooltip = "Method: if less than a minute of fight remains, do not Life Tap -- "
        .. "end the fight on as little mana as possible. An unreadable "
        .. "time-to-die allows the tap.",
})

tabMana:Checkbox({
    text = "Wand when mana runs low",
    var = "wlx_wand", default = true,
    tooltip = "Shoot costs no mana and no health. Used only under the mana floor "
        .. "below, and only with a wand equipped. It is an auto-repeat, so it is "
        .. "started once, not re-issued.",
})

tabMana:Slider({
    text = "Wand when mana is below",
    var = "wlx_wand_mana", min = 0, max = 60, step = 5, default = 20,
    percentage = true,
    tooltip = "A SCARCITY test: an unreadable mana bar counts as not low.",
})

-- === BUILD ===
--
-- Talent builds from Method's WoW Forever guide, decoded from the strings in its
-- own calculator (see talents.lua). The Build tab is written here rather than
-- through AA.RotationBuild:Tab because that renders aa/systems/talent_builds.lua,
-- which is keyed by RETAIL spec id and has no Forever builds.
local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "WARLOCK", ns) end
local T = ns.talents
if type(T) ~= "table" or type(T.builds) ~= "table" then
    tabBuild:Text({ text = "No talent data was loaded for this rotation.", size = 11 })
    return ui
end

tabBuild:Text({ text = "Warlock Destruction (Forever) - talents", header = true, size = 14 })
tabBuild:Text({
    text = "Level cap 60, 51 talent points, the first at level 10. Order below is the order to spend them.",
    size = 10,
})

-- One run per talent: consecutive picks of the same node are folded, so a
-- five-point talent is one line.
local function describePicks(build)
    local lines = {}
    local runStart, runNode, runCount = nil, nil, 0
    local function flush(lastLevel)
        if not runNode then return end
        local info = T.nodes[runNode]
        local nm = (info and info.name) or tostring(runNode)
        local span = (runStart == lastLevel) and tostring(runStart) or (runStart .. "-" .. lastLevel)
        lines[#lines + 1] = "L" .. span .. "  " .. nm .. " x" .. runCount
    end
    for i = 1, #build.picks do
        local level = (T.firstLevel or 10) + i - 1
        local node = build.picks[i][1]
        if node ~= runNode then
            flush(level - 1)
            runStart, runNode, runCount = level, node, 0
        end
        runCount = runCount + 1
    end
    flush((T.firstLevel or 10) + #build.picks - 1)
    return lines
end

for _, build in ipairs(T.builds) do
    local star = (build.key == T.default) and "  (recommended)" or ""
    tabBuild:Text({
        text = build.name .. "  " .. build.split .. star,
        header = true, size = 12,
    })
    if build.note then tabBuild:Text({ text = build.note, size = 10 }) end
    if build.repaired then
        tabBuild:Text({ text = "Method's string for this build is one point short of a legal tree; see talents.lua. The order below is the repaired one.", size = 10 })
    end
    tabBuild:Text({ text = "Method calculator string: " .. build.methodString, size = 9 })
    local lines = describePicks(build)
    for _, line in ipairs(lines) do
        tabBuild:Text({ text = "   " .. line, size = 10 })
    end
end

return ui
