-- Warlock Demonology (Forever) -- gui.lua
-- LOADS SECOND (tier 1), between spells.lua and actor.lua: the settings window.
--
-- EVERY var declared here is read exactly once by actor.lua and every setting
-- actor.lua reads is declared here (tools/check_bijection.py, both diffs empty).
-- The var prefix wlm_ and the UI name below are UNIQUE to this bundle: the name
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

local ui, settings, cmd = AA.UI:New("Warlock Demonology (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === DAMAGE ===
local tabDamage = ui:Tab("Damage")

tabDamage:Checkbox({
    text = "One spell at a time",
    var = "wlm_dot_serial", default = true,
    tooltip = "After a spell goes out, wait for its cast AND the global cooldown "
        .. "before the next. The client refuses a spell sent into the global, "
        .. "and that refusal reads as a stuck rotation. Turn off only if your "
        .. "latency is very low.",
})

tabDamage:Slider({
    text = "Pure dots need this much life left (s)",
    var = "wlm_dot_ttd", min = 0, max = 30, step = 1, default = 8,
    tooltip = "Corruption, Bane of Agony, Siphon Life and the curse are PURE "
        .. "damage-over-time: all of their damage arrives after the cast, so on "
        .. "a target about to die it lands after the corpse. Below this expected "
        .. "time-to-die they are skipped. An unreadable time-to-die never blocks "
        .. "a dot.",
})

tabDamage:Slider({
    text = "Re-apply margin (s)",
    var = "wlm_dot_refresh", min = 0, max = 3, step = 0.5, default = 0.5,
    tooltip = "A dot is re-applied when what is left would run out during the cast "
        .. "plus this many seconds. Method: there is NO pandemic refresh here, "
        .. "so let a dot run its full duration -- keep this low. Raise it only "
        .. "if you see gaps between applications.",
})

tabDamage:Slider({
    text = "Filler needs this much life left (s)",
    var = "wlm_nuke_ttd", min = 0, max = 10, step = 1, default = 2,
    tooltip = "A hard-cast filler lands now and is only wasted when the target dies "
        .. "before the cast ends. A shorter threshold than the dot one, on "
        .. "purpose. Below it the filler is skipped and the wand can finish the "
        .. "target.",
})

tabDamage:Slider({
    text = "Do not start spells below this mana",
    var = "wlm_mana_floor", min = 0, max = 60, step = 5, default = 10,
    percentage = true,
    tooltip = "A SPEND floor: below it the damage spells wait and Life Tap / the "
        .. "wand take over. An unreadable mana bar counts as above the floor, "
        .. "never as empty.",
})

tabDamage:Dropdown({
    text = "Assigned curse",
    var = "wlm_curse", default = "elements",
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
    var = "wlm_curse_mana", min = 0, max = 60, step = 5, default = 15,
    percentage = true,
    tooltip = "A curse is worth less than having the mana to keep casting, so it "
        .. "waits for a healthy bar.",
})

tabDamage:Checkbox({
    text = "Eureka! on cooldown",
    var = "wlm_eureka", default = true,
    tooltip = "A Forever spell: your next three damage spells cost 50% less mana, "
        .. "120 second cooldown, instant. Cast at the start of a fight worth "
        .. "dotting. No effect until learned.",
})

tabDamage:Dropdown({
    text = "Build",
    var = "wlm_build", default = "fire",
    options = {
        { value = "fire", label = "Fire Brand - Imp, Searing Pain filler" },
        { value = "shadow", label = "Shadow Brand - Succubus, Shadow Bolt filler" },
        { value = "execute", label = "Execute - Shadow Brand, swap to Imp under the execute line" },
    },
    tooltip = "Method's three builds. They change the kept demon, which demon is "
        .. "sacrificed first, and the filler. The talent build for each is on "
        .. "the Build tab.",
})

tabDamage:Checkbox({
    text = "Bane of Doom",
    var = "wlm_bane_doom", default = true,
    tooltip = "Method: apply Bane of Doom if it will last the full duration. Level "
        .. "60.",
})

tabDamage:Slider({
    text = "...when the target will live this long (s)",
    var = "wlm_doom_ttd", min = 20, max = 120, step = 5, default = 60,
    tooltip = "Bane of Doom is a 60 second delayed hit. An UNREADABLE time-to-die "
        .. "falls to Bane of Agony instead -- the cheaper miss.",
})

tabDamage:Checkbox({
    text = "Bane of Agony when Doom is not worth it",
    var = "wlm_bane_agony", default = true,
    tooltip = "Banes are one slot per target, so this yields while a Doom is "
        .. "running or wanted.",
})

tabDamage:Checkbox({
    text = "Corruption",
    var = "wlm_corruption", default = true,
    tooltip = "Pure dot, gated on time-to-die.",
})

tabDamage:Checkbox({
    text = "Immolate",
    var = "wlm_immolate", default = true,
    tooltip = "Direct damage plus the dot.",
})

tabDamage:Checkbox({
    text = "Soul Fire on a Decimation proc",
    var = "wlm_soul_fire", default = true,
    tooltip = "Decimation makes Soul Fire cheap and shard-free. Read from aura "
        .. "440873, a single source (the client's spell data, no live "
        .. "measurement) and read STRICTLY: if the id is wrong this never fires, "
        .. "it never fires wrongly.",
})

tabDamage:Checkbox({
    text = "Searing Pain",
    var = "wlm_searing_pain", default = true,
    tooltip = "The Fire Brand filler; in the Shadow builds it applies Demonic Brand "
        .. "and takes over from Shadow Bolt under the execute line.",
})

tabDamage:Checkbox({
    text = "Keep Demonic Brand up with Searing Pain",
    var = "wlm_brand", default = true,
    tooltip = "Shadow builds: Searing Pain whenever the Demonic Brand debuff "
        .. "(1293696, single source) is positively missing.",
})

tabDamage:Slider({
    text = "Execute line",
    var = "wlm_execute_hp", min = 10, max = 50, step = 5, default = 35,
    percentage = true,
    tooltip = "Target health percent. Below it Searing Pain replaces Shadow Bolt "
        .. "(Decimation triggers there), and the Execute build swaps its demon.",
})

tabDamage:Checkbox({
    text = "Shadow Bolt",
    var = "wlm_shadow_bolt", default = true,
    tooltip = "The Shadow Brand / Execute filler.",
})

tabDamage:Checkbox({
    text = "Pre-pull Soul Fire",
    var = "wlm_precast", default = false,
    tooltip = "Method: precast Soul Fire before the pull, it has a travel time. "
        .. "OFF: it spends a shard and a six second cast on a target the bot may "
        .. "not mean to fight yet.",
})

-- === PET ===
local tabPet = ui:Tab("Pet")

tabPet:Checkbox({
    text = "Sacrifice the other demon first",
    var = "wlm_sac_first", default = true,
    tooltip = "Method: summon the Succubus/Incubus or Imp as your pet and sacrifice "
        .. "the other one. Starts only from NO pet at all (a pet that exists at "
        .. "reload is left alone), and needs the Demonic Sacrifice talent.",
})

tabPet:Checkbox({
    text = "Fel Domination before the summon",
    var = "wlm_fel_domination", default = true,
    tooltip = "Makes the long summon instant. 15 minute cooldown; skipped if not "
        .. "ready.",
})

tabPet:Checkbox({
    text = "Soul Link",
    var = "wlm_soul_link", default = true,
    tooltip = "Method: apply Soul Link before an encounter. Cast once per pet; the "
        .. "aura id is not attested, so a 20 second throttle stops a blind read "
        .. "becoming a cast every tick.",
})

tabPet:Checkbox({
    text = "Execute swap: sacrifice, Fel Domination, Imp",
    var = "wlm_exec_swap", default = true,
    tooltip = "Execute build only. At the execute line: Demonic Sacrifice the "
        .. "Succubus, Fel Domination, Summon Imp. Refused unless Fel Domination "
        .. "is ready, because mid-fight is no time for a long summon.",
})

tabPet:Checkbox({
    text = "Summon my demon out of combat",
    var = "wlm_summon_pet", default = true,
    tooltip = "Summons the demon below when none is out, with the feet held for the "
        .. "cast. Gives up for 45 seconds after 15 seconds of failing, so a "
        .. "missing shard or mana never freezes the character.",
})

tabPet:Checkbox({
    text = "Send the pet at my target",
    var = "wlm_pet_attack", default = false,
    tooltip = "OFF: UNMEASURED. protected.PetAttack is Unlock('PetAttack') and "
        .. "nothing has verified it on this client; the aa-classic warlock "
        .. "bundle refuses to ship it for the same reason. The pet normally "
        .. "engages on its own.",
})

tabPet:Checkbox({
    text = "Health Funnel to keep the pet alive",
    var = "wlm_health_funnel", default = false,
    tooltip = "Pours YOUR health into the pet. Gated from both ends below so it can "
        .. "never be how a warlock and its pet die together. A channel: it holds "
        .. "the rotation while it runs.",
})

tabPet:Slider({
    text = "...when the pet is below",
    var = "wlm_funnel_pet_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Pet health percent at or below which Health Funnel starts.",
})

tabPet:Slider({
    text = "...and I am above",
    var = "wlm_funnel_my_hp", min = 20, max = 100, step = 5, default = 70,
    percentage = true,
    tooltip = "Your own health percent. Below this you cannot afford to pay for the "
        .. "pet.",
})

-- === SURVIVAL ===
local tabSurvival = ui:Tab("Survival")

tabSurvival:Checkbox({
    text = "Demon Armor",
    var = "wlm_demon_armor", default = true,
    tooltip = "Keeps Demon Armor up out of combat (Method: tanky with Demon Armor). "
        .. "Rank-aware: any rank on you counts, so a rank-up never re-casts over "
        .. "a live buff.",
})

tabSurvival:Checkbox({
    text = "Make a Healthstone when I have none",
    var = "wlm_healthstone", default = true,
    tooltip = "COSTS A SOUL SHARD. Made only when none is in the bags, and only "
        .. "above the shard reserve below. An unreadable bag reads as 'cannot "
        .. "tell', never as 'none'.",
})

tabSurvival:Checkbox({
    text = "Use the Healthstone in an emergency",
    var = "wlm_use_healthstone", default = true,
    tooltip = "Instant, off the global, repeatable only as stones last. Used inside "
        .. "the band below.",
})

tabSurvival:DoubleSlider({
    text = "Healthstone health band",
    varMin = "wlm_hs_min", varMax = "wlm_hs_max",
    min = 0, max = 100, step = 5,
    defaultMin = 10, defaultMax = 40,
    percentage = true,
    tooltip = "Used only while your health is INSIDE this band. The high thumb is "
        .. "the trigger; the low thumb is a floor below which a stone cannot "
        .. "out-heal the damage.",
})

tabSurvival:Checkbox({
    text = "Make a Soulstone when I have none",
    var = "wlm_soulstone", default = false,
    tooltip = "COSTS A SOUL SHARD. Off by default: Method puts the stone on a "
        .. "HEALER, and nothing here can target a friend with an item. This "
        .. "makes one for your own use.",
})

tabSurvival:Checkbox({
    text = "Use my Soulstone on myself (out of combat)",
    var = "wlm_soulstone_use", default = false,
    tooltip = "Solo only. Re-applied at most every 25 minutes. In a group, put it "
        .. "on a healer by hand.",
})

tabSurvival:Slider({
    text = "Keep this many soul shards in reserve",
    var = "wlm_shard_keep", min = 0, max = 10, step = 1, default = 2,
    tooltip = "Shadowburn, Soul Fire, Healthstones and Soulstones only spend shards "
        .. "ABOVE this. Unreadable bags fail closed: not knowing the count is a "
        .. "reason not to burn one.",
})

tabSurvival:Checkbox({
    text = "Death Coil in an emergency",
    var = "wlm_death_coil", default = true,
    tooltip = "Instant, fears the target for 3 seconds and heals you for the damage "
        .. "dealt (Method: tanky with Death Coil). Cast at the target.",
})

tabSurvival:Slider({
    text = "...when my health is below",
    var = "wlm_death_coil_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percent.",
})

tabSurvival:Checkbox({
    text = "Drain Life when hurt",
    var = "wlm_drain_life", default = true,
    tooltip = "The only repeatable self-heal: no shard and no health cost. Method: "
        .. "Drain Life if your health ever gets low. A channel -- it holds the "
        .. "rotation while it runs.",
})

tabSurvival:Slider({
    text = "...when my health is below",
    var = "wlm_drain_life_hp", min = 5, max = 80, step = 5, default = 40,
    percentage = true,
    tooltip = "Your health percent.",
})

tabSurvival:Checkbox({
    text = "Howl of Terror on a pack",
    var = "wlm_howl", default = false,
    tooltip = "OFF: an area fear scatters a dungeon pack onto the rest of the room. "
        .. "Opt in for open world or a deliberate escape.",
})

tabSurvival:Slider({
    text = "...when my health is below",
    var = "wlm_howl_hp", min = 5, max = 80, step = 5, default = 40,
    percentage = true,
    tooltip = "Your health percent.",
})

tabSurvival:Slider({
    text = "...and this many enemies are close",
    var = "wlm_howl_count", min = 1, max = 8, step = 1, default = 2,
    tooltip = "Enemies within 10 yards. The count can only under-count (an enemy "
        .. "whose distance cannot be read is not counted).",
})

tabSurvival:Checkbox({
    text = "Fear a target when swarmed",
    var = "wlm_fear", default = false,
    tooltip = "OFF: a Fear that runs into a pack pulls the room. Gated on the enemy "
        .. "count below.",
})

tabSurvival:Slider({
    text = "...when this many enemies are close",
    var = "wlm_fear_adds", min = 1, max = 8, step = 1, default = 2,
    tooltip = "Enemies within 10 yards.",
})

-- === MANA ===
local tabMana = ui:Tab("Mana")

tabMana:Checkbox({
    text = "Life Tap",
    var = "wlm_lifetap", default = true,
    tooltip = "Trades health for mana. Method: Life Tap below 30% mana; it is how "
        .. "Affliction, Demonology and Destruction all manage mana.",
})

tabMana:DoubleSlider({
    text = "Life Tap health band",
    varMin = "wlm_lt_min", varMax = "wlm_lt_max",
    min = 0, max = 100, step = 5,
    defaultMin = 50, defaultMax = 95,
    percentage = true,
    tooltip = "Tapped only while your health is INSIDE this band. The low thumb "
        .. "stops it killing you to pay for a spell; the high thumb stops a "
        .. "full-health top-up loop out of combat.",
})

tabMana:Slider({
    text = "Tap when mana is below",
    var = "wlm_lifetap_mana", min = 5, max = 80, step = 5, default = 30,
    percentage = true,
    tooltip = "Mana percent. Method's number is 30.",
})

tabMana:Slider({
    text = "...but not when the fight ends within (s)",
    var = "wlm_lifetap_ttd", min = 0, max = 90, step = 5, default = 30,
    tooltip = "Method: if less than a minute of fight remains, do not Life Tap -- "
        .. "end the fight on as little mana as possible. An unreadable "
        .. "time-to-die allows the tap.",
})

tabMana:Checkbox({
    text = "Wand when mana runs low",
    var = "wlm_wand", default = true,
    tooltip = "Shoot costs no mana and no health. Used only under the mana floor "
        .. "below, and only with a wand equipped. It is an auto-repeat, so it is "
        .. "started once, not re-issued.",
})

tabMana:Slider({
    text = "Wand when mana is below",
    var = "wlm_wand_mana", min = 0, max = 60, step = 5, default = 20,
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

tabBuild:Text({ text = "Warlock Demonology (Forever) - talents", header = true, size = 14 })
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
