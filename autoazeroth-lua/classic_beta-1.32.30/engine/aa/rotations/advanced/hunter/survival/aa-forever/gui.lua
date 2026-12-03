-- Hunter Survival (Forever) -- gui.lua

-- LOADS SECOND (after talents.lua and spells.lua, before actor.lua).
-- Every var declared here is read by actor.lua exactly once (readCfg) and vice
-- versa: tools/check_bijection.py. The AA.UI:New name below keys the SAVED
-- SETTINGS, so it is unique to this bundle.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "HUNTER" then return end

local ui, settings, cmd = AA.UI:New("Hunter Survival (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "HUNTER", ns) end
local tabShots = ui:Tab("Shots")
local tabCooldowns = ui:Tab("Cooldowns")
local tabDefence = ui:Tab("Defence")
local tabPet = ui:Tab("Pet")
local tabAspects = ui:Tab("Aspects")
local tabTargeting = ui:Tab("Targeting")

-- === BUILD ===
tabBuild:Text({ text = "Build", header = true, size = 14 })
tabBuild:Dropdown({
    text = "Build",
    var = "sv_build", default = "weave",
    options = {
        { value = "weave", label = "Ranged / melee weaving" },
        { value = "full", label = "Full melee" },
    },
    tooltip = "WEAVING shoots and steps into melee for Raptor Strike / Mongoose Bite (more damage, harder). FULL MELEE adds Counterattack and Summon Hawk and never backs away (easier, a little less damage).",
})

-- === SHOTS ===
tabShots:Text({ text = "Shots", header = true, size = 14 })
tabShots:Checkbox({
    text = "Auto Shot",
    var = "sv_auto_shot", default = true,
    tooltip = "The backbone of every hunter spec in the guide: Auto Shot is a large share of damage and Deadly Aspects procs off it. It is a TOGGLE, so it sits last in the list and is only started when it is not already running.",
})
tabShots:Checkbox({
    text = "Put the best ammo on",
    var = "sv_ammo_equip", default = true,
    tooltip = "Out of combat, equips the best arrows or bullets in the bags that the level allows when the ammo slot is empty or worse. Restocking is configured in Settings.",
})
tabShots:Slider({
    text = "Mana floor for shots",
    var = "sv_mana_floor", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "Below this mana percentage the cheap shots and stings stop. The guide's skill check for every Forever hunter spec is not running out of mana: a dry hunter loses all of its damage and cannot Mend its pet.",
})
tabShots:Slider({
    text = "Mana floor for the big shots",
    var = "sv_big_shot_floor", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Aimed Shot, Sniper Shot and Multi-Shot cost several times an Arcane Shot. Below this mana percentage they are skipped and only the cheap shots and Auto Shot run.",
})
tabShots:Checkbox({
    text = "Hunter's Mark",
    var = "sv_mark", default = true,
    tooltip = "Applied once per target (never re-cast on the same target within 30 s, because a cast on a new target MOVES the mark). Every guide opens with it.",
})
tabShots:Slider({
    text = "Only mark targets living longer than",
    var = "sv_mark_min_ttd", min = 0, max = 60, step = 1, default = 8,
    percentage = false, valueType = "s",
    tooltip = "A mark on something that dies in three shots is a wasted global. A target whose time-to-die cannot be read IS marked (cheap, and a nil is a question).",
})
tabShots:Checkbox({
    text = "Arcane Shot",
    var = "sv_arcane_shot", default = true,
    tooltip = "Instant and cheap. Shares its cooldown with Summon Hawk where that is trained.",
})
tabShots:Checkbox({
    text = "Multi-Shot",
    var = "sv_multi_shot", default = true,
    tooltip = "Used on a real pack (see the count below) and, optionally, on a single target when mana is plentiful.",
})
tabShots:Slider({
    text = "Multi-Shot from this many enemies",
    var = "sv_aoe_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be nearby before Multi-Shot is worth its mana.",
})
tabShots:Slider({
    text = "Count enemies within",
    var = "sv_aoe_range", min = 5, max = 30, step = 1, default = 15,
    percentage = false, valueType = "yd",
    tooltip = "Radius of the pack count. An enemy whose distance cannot be read is NOT counted, so this can only under-count, never invent an add.",
})
tabShots:Checkbox({
    text = "Multi-Shot on a single target when mana is rich",
    var = "sv_multi_single", default = false,
    tooltip = "The guide lists Multi-Shot in the single-target opener. It is expensive, so it only goes on one target while mana is above the threshold below.",
})
tabShots:Slider({
    text = "...when mana is above",
    var = "sv_multi_single_mana", min = 30, max = 100, step = 5, default = 70,
    percentage = true,
    tooltip = "Mana percentage above which single-target Multi-Shot is allowed.",
})
tabShots:Checkbox({
    text = "Concussive Shot a mob that is running at me",
    var = "sv_conc_shot", default = true,
    tooltip = "Only when the mob is DEFINITELY on you (threat read), moving, and not already slowed. Gated on the debuff so it is one global, not a loop.",
})
tabShots:Dropdown({
    text = "Sting to apply",
    var = "sv_sting", default = "serpent",
    options = {
        { value = "serpent", label = "Serpent Sting - damage" },
        { value = "scorpid", label = "Scorpid Sting - weakens melee" },
        { value = "viper", label = "Viper Sting - drains mana" },
        { value = "none", label = "None - save the mana" },
    },
    tooltip = "ONE sting per target. The guide says not to spend mana on stings against ordinary mobs where the duration does not justify the cost, but to layer them on dungeon bosses -- so a sting is only applied to a target expected to live long enough (next slider).",
})
tabShots:Slider({
    text = "Only sting targets living longer than",
    var = "sv_sting_min_ttd", min = 0, max = 120, step = 5, default = 20,
    percentage = false, valueType = "s",
    tooltip = "Elite / boss targets always qualify. A target whose time-to-die cannot be read is NOT stung (an optional mana spend is the safe side of a nil).",
})
tabShots:Checkbox({
    text = "Fight in melee when something closes",
    var = "sv_melee", default = true,
    tooltip = "Shots cannot fire inside the dead zone (about 8 yd), so the choice there is swinging or standing still. Untick only if the driving script kites by itself.",
})
tabShots:Slider({
    text = "Melee starts within",
    var = "sv_melee_range", min = 5, max = 12, step = 1, default = 8,
    percentage = false, valueType = "yd",
    tooltip = "Distance at which the rotation stops shooting and starts swinging.",
})
tabShots:Checkbox({
    text = "Wing Clip",
    var = "sv_wing_clip", default = true,
    tooltip = "Slows a mob in melee reach so the kite can make range again. Gated on the debuff, so it is one global.",
})
tabShots:Checkbox({
    text = "Raptor Strike",
    var = "sv_raptor_strike", default = true,
    tooltip = "The melee filler (and, in Survival, a main-rotation ability).",
})
tabShots:Checkbox({
    text = "Mongoose Bite",
    var = "sv_mongoose_bite", default = true,
    tooltip = "Fired only when the client says it is usable (after a dodge or an Expose Prey proc).",
})
tabShots:Checkbox({
    text = "Aimed Shot to start the fight",
    var = "sv_aimed_opener", default = true,
    tooltip = "The guide starts combat with Aimed Shot. This client's class data carries no Aimed Shot entry, so ids come from the spell database; dark unless known.",
})
tabShots:Checkbox({
    text = "Summon Hawk",
    var = "sv_summon_hawk", default = true,
    tooltip = "In the full-melee build it has no minimum range and is damage while in melee; when weaving it is a ranged filler.",
})
tabShots:Checkbox({
    text = "Strider Kick on cooldown",
    var = "sv_strider_kick", default = true,
    tooltip = "Survival's level-30 ability, used on cooldown in melee next to Raptor Strike.",
})
tabShots:Checkbox({
    text = "Counterattack (full melee)",
    var = "sv_counterattack", default = true,
    tooltip = "Used whenever the client says it is usable (after a parry).",
})
tabShots:Checkbox({
    text = "Mongoose Bite first (Expose Prey)",
    var = "sv_expose_prey_asap", default = true,
    tooltip = "Expose Prey does not stack, so the guide says to spend its proc with Mongoose Bite as fast as possible. On: Mongoose Bite is tried before everything else in melee.",
})
tabShots:Checkbox({
    text = "Track the creature type (Improved Tracking)",
    var = "sv_tracking", default = true,
    tooltip = "Survival lives on Improved Tracking (+5% damage vs the tracked type). Casts the matching Track spell when the target type changes.",
})
tabShots:Slider({
    text = "Retrack no faster than",
    var = "sv_tracking_gap", min = 2, max = 30, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "Minimum seconds between tracking casts.",
})

-- === COOLDOWNS ===
tabCooldowns:Text({ text = "Cooldowns", header = true, size = 14 })
tabCooldowns:Checkbox({
    text = "Rapid Fire",
    var = "sv_rapid_fire", default = true,
    tooltip = "Every guide opens the pull with Rapid Fire (plus a racial, which this bundle does not drive: racial ids differ per race). Held for fights worth it, per the mode below.",
})
tabCooldowns:Dropdown({
    text = "Spend cooldowns on",
    var = "sv_cd_mode", default = "worthwhile",
    options = {
        { value = "worthwhile", label = "Worthwhile fights" },
        { value = "always", label = "Every fight" },
        { value = "elites", label = "Elites and bosses only" },
    },
    tooltip = "ALWAYS: every fight (a levelling character with nothing to save them for). WORTHWHILE: elite / boss / rare targets, or anything expected to live past the time below; an unreadable time-to-die passes. ELITES: elite / boss / rare only.",
})
tabCooldowns:Slider({
    text = "A normal mob must live longer than",
    var = "sv_cd_min_ttd", min = 0, max = 60, step = 1, default = 15,
    percentage = false, valueType = "s",
    tooltip = "Used by the WORTHWHILE mode. Rapid Fire has a long cooldown; this is the 'will this fight last' test.",
})

-- === DEFENCE ===
tabDefence:Text({ text = "Defence", header = true, size = 14 })
tabDefence:Checkbox({
    text = "Feign Death when the mob is on me and I am low",
    var = "sv_feign_death", default = true,
    tooltip = "The guide's threat reset. Needs a definite 'the mob is on me' threat read AND a readable health bar below the threshold.",
})
tabDefence:Slider({
    text = "Feign Death below health",
    var = "sv_feign_hp", min = 5, max = 70, step = 5, default = 25,
    percentage = true,
    tooltip = "Your health percentage at or below which Feign Death is cast.",
})
tabDefence:Checkbox({
    text = "Freezing Trap when low and something is on me",
    var = "sv_trap_escape", default = false,
    tooltip = "Freezing Trap at your feet to break contact. Off by default: a trap is a gamble, not a defence.",
})
tabDefence:Slider({
    text = "Escape below health",
    var = "sv_trap_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percentage at or below which the escape tools (Freezing Trap, Disengage) are allowed. Only with something inside melee range.",
})
tabDefence:Checkbox({
    text = "Disengage as an escape",
    var = "sv_escape_disengage", default = false,
    tooltip = "On this build Disengage is a threat dump rather than a leap, so it is off by default.",
})
tabDefence:Checkbox({
    text = "Damage traps in melee",
    var = "sv_traps", default = true,
    tooltip = "Explosive Trap on packs, Immolation Trap on one target (all traps share a cooldown, and can be used in combat in Forever).",
})
tabDefence:Slider({
    text = "Explosive Trap from this many enemies",
    var = "sv_explosive_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Below this count the single-target Immolation Trap is used.",
})
tabDefence:Slider({
    text = "Count enemies for traps within",
    var = "sv_trap_range", min = 3, max = 15, step = 1, default = 8,
    percentage = false, valueType = "yd",
    tooltip = "Radius for the trap pack count.",
})
tabDefence:Checkbox({
    text = "Hold damage traps when the mob is on me",
    var = "sv_trap_aggro_guard", default = true,
    tooltip = "The guide warns about pulling threat with Explosive / Immolation Trap. With a pet out they are held while the mob is DEFINITELY on you.",
})

-- === PET ===
tabPet:Text({ text = "Pet", header = true, size = 14 })
tabPet:Checkbox({
    text = "Keep the pet alive (call / revive / mend)",
    var = "sv_pet_keepalive", default = true,
    tooltip = "Master switch for calling, reviving and mending the pet.",
})
tabPet:Checkbox({
    text = "Call the pet out of combat",
    var = "sv_pet_summon", default = true,
    tooltip = "Calls your pet back when you have none and are not fighting.",
})
tabPet:Checkbox({
    text = "Revive the pet",
    var = "sv_pet_revive", default = true,
    tooltip = "A dead pet reads exactly like no pet on this client, so Revive and Call take turns after a failed cast.",
})
tabPet:Checkbox({
    text = "Feed the pet",
    var = "sv_pet_feed", default = true,
    tooltip = "Handled by the shared pet-care module. Every guide says feed the pet before the pull so it deals maximum damage.",
})
tabPet:Checkbox({
    text = "Train the pet (Beast Training)",
    var = "sv_pet_train", default = true,
    tooltip = "Spends the pet's training points at the Beast Training window.",
})
tabPet:Checkbox({
    text = "Send the pet at my target",
    var = "sv_pet_attack", default = true,
    tooltip = "PetAttack on the mob being shot, once per target.",
})
tabPet:Dropdown({
    text = "Pet attack mode",
    var = "sv_pet_attack_mode", default = "send",
    options = {
        { value = "send", label = "Send it at my target" },
        { value = "stance", label = "Leave it to the stance" },
    },
    tooltip = "Send: PetAttack on the mob being shot. Stance: leave it to the stance.",
})
tabPet:Dropdown({
    text = "Pet stance",
    var = "sv_pet_stance", default = "assist",
    options = {
        { value = "assist", label = "Assist" },
        { value = "defensive", label = "Defensive" },
        { value = "passive", label = "Passive" },
        { value = "aggressive", label = "Aggressive" },
        { value = "leave", label = "Leave it alone" },
    },
    tooltip = "Read from the pet bar and re-asserted when it differs.",
})
tabPet:Checkbox({
    text = "Growl when the enemy turns on me",
    var = "sv_pet_growl", default = true,
    tooltip = "Passed to the pet-care module: Growl when the mob has switched to you.",
})
tabPet:Checkbox({
    text = "Mend Pet",
    var = "sv_mend_pet", default = true,
    tooltip = "The pet's only heal, a channel. In Forever pets scale with your stats, so this is needed less than in classic.",
})
tabPet:Slider({
    text = "Mend Pet in combat below",
    var = "sv_mend_pet_hp", min = 10, max = 95, step = 5, default = 55,
    percentage = true,
    tooltip = "Pet health at or below which Mend Pet interrupts your damage.",
})
tabPet:Slider({
    text = "Top the pet up out of combat below",
    var = "sv_mend_pet_ooc_hp", min = 0, max = 100, step = 5, default = 95,
    percentage = true,
    tooltip = "Between pulls the channel is free.",
})

-- === ASPECTS ===
tabAspects:Text({ text = "Aspects", header = true, size = 14 })
tabAspects:Checkbox({
    text = "Keep an aspect up",
    var = "sv_aspect_keep", default = true,
    tooltip = "Re-applies the chosen aspect when missing (throttled to once per 3 s so a refused cast cannot loop). Deadly Aspects (10% Auto Shot proc: +30% attack speed 12 s) needs an aspect on.",
})
tabAspects:Dropdown({
    text = "Combat aspect",
    var = "sv_aspect", default = "hawk",
    options = {
        { value = "hawk", label = "Aspect of the Hawk - damage" },
        { value = "monkey", label = "Aspect of the Monkey - survival" },
        { value = "viper", label = "Aspect of the Viper - mana" },
    },
    tooltip = "Aspects share ONE slot, so this is a preference resolved against what is trained.",
})
tabAspects:Checkbox({
    text = "Swap to Viper when low on mana",
    var = "sv_viper_swap", default = true,
    tooltip = "The guide's #1 problem is mana. When the Viper rune is known, drop to Viper below the low mark and back to the chosen aspect above the high mark (hysteresis).",
})
tabAspects:Slider({
    text = "Viper below mana",
    var = "sv_viper_lo", min = 0, max = 50, step = 5, default = 15,
    percentage = true,
    tooltip = "Mana percentage at or below which Aspect of the Viper goes up.",
})
tabAspects:Slider({
    text = "Back to the combat aspect above mana",
    var = "sv_viper_hi", min = 30, max = 100, step = 5, default = 60,
    percentage = true,
    tooltip = "Mana percentage at or above which the chosen aspect returns.",
})
tabAspects:Checkbox({
    text = "Cheetah while travelling",
    var = "sv_travel_aspect", default = false,
    tooltip = "Aspect of the Cheetah while moving out of combat. Never in combat (it dazes when hit).",
})
tabAspects:Checkbox({
    text = "Keep Trueshot Aura up",
    var = "sv_trueshot_aura", default = true,
    tooltip = "The guide wants it up in every group. Dark unless the talent is known.",
})

-- === TARGETING ===
tabTargeting:Text({ text = "Targeting", header = true, size = 14 })
tabTargeting:Checkbox({
    text = "Engage what attacks me or my party",
    var = "sv_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you. Needs enemy nameplates on; when it cannot tell it does nothing.",
})
tabTargeting:Checkbox({
    text = "Defend party members too",
    var = "sv_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage.",
})
tabTargeting:Slider({
    text = "Respect my target clear for",
    var = "sv_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "After YOU clear your target the rotation does not re-acquire for this long.",
})
tabTargeting:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "sv_face_when_attacked", default = true,
    tooltip = "With this on the character is only turned while something is attacking it; an unreadable answer turns it anyway.",
})
tabTargeting:Checkbox({
    text = "Back away to keep shooting",
    var = "sv_backpedal", default = false,
    tooltip = "Published to the kiting module: when a mob closes inside the start distance the character steps back between shots. Needs the melee-kiting switch in Settings > Combat.",
})
tabTargeting:Slider({
    text = "Keep at least this far away",
    var = "sv_backpedal_yd", min = 8, max = 14, step = 1, default = 11,
    percentage = false, valueType = "yd",
    tooltip = "The closest you want a mob to get (8 yd minimum range plus margin).",
})
tabTargeting:Slider({
    text = "Start backing away at",
    var = "sv_backpedal_start", min = 9, max = 20, step = 1, default = 12,
    percentage = false, valueType = "yd",
    tooltip = "Keep shooting while the mob is farther than this.",
})

-- === TALENTS (display only: the build the guide recommends, in level order) ===
local tabTalents = ui:Tab("Talents")
local T = ns.talents
if type(T) == "table" and type(T.builds) == "table" then
    tabTalents:Text({ text = "Method WoW Forever guide, patch " .. tostring(T.patch) .. ", read " .. tostring(T.read), size = 12 })
    for _, b in ipairs(T.builds) do
        tabTalents:Sep()
        tabTalents:Text({ text = tostring(b.label) .. "  (" .. tostring(b.split) .. ")", header = true, size = 13 })
        for _, line in ipairs(b.summary or {}) do
            tabTalents:Text({ text = line, size = 11 })
        end
    end
else
    tabTalents:Text({ text = "No talent data was loaded for this bundle.", size = 12 })
end

return ui
