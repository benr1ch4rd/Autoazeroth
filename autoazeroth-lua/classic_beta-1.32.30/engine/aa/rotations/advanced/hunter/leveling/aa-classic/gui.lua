-- Hunter Levelling (Classic) -- gui.lua
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions by tools/check_bijection.py. A settings box wired
-- to nothing is worse than a missing control: the user moves it, nothing
-- happens, and the rotation looks broken rather than unconfigured.
--
-- === WHERE THE ONE-SLOT CHOICES ARE DROPDOWNS ============================
--
-- ASPECTS and STINGS are dropdowns, not toggles. A hunter has exactly one
-- aspect up at a time -- they replace each other -- and exactly one Sting on a
-- target at a time. Offering checkboxes would let you tick two and then watch
-- them overwrite each other for the rest of the session, which is the failure
-- the mage's armour dropdown and the warlock's curse dropdown exist to avoid.
--
-- === WHAT IS DELIBERATELY NOT HERE =======================================
--
--   * (2026-11-08) THE PET IS NOW CARED FOR by aa/systems/hunter_pet_care.lua:
--     the Pet tab's keep-alive, feed, train and attack boxes and the stance
--     dropdown are each read by actor.lua and drive that module (PetAttack,
--     Feed Pet, Beast Training are protected calls made THERE, not bound as
--     AA.Classic spells). The ammo check is AA.Buying's (hunter_ammo_equip).
--   * NO AIMED SHOT. The same guide leads its rotation with it as a baseline
--     ability; there is no "Aimed Shot" key in this client's own spell data, so
--     there is nothing to bind and nothing to switch on. See spells.lua.
--   * Grey-mob targeting. That is bot-wide policy in Settings -> Combat, read
--     by the framework through Classic.MayTarget, not a per-class preference.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "HUNTER" then return end

local ui, settings, cmd = AA.UI:New("Hunter Levelling (Classic)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === SHOTS ===============================================================

local tabShots = ui:Tab("Shots")

tabShots:Text({ text = "Ranged", header = true, size = 13 })

tabShots:Checkbox({
    text = "Auto Shot",
    var = "hunter_auto_shot", default = true,
    tooltip = "The whole class is built on it, and on this build it has no cast "
        .. "time at all, so it is free damage between everything else. It sits "
        .. "LAST in the priority on purpose: it is a toggle rather than a cast, "
        .. "and re-issuing a running toggle turns it off, so everything with "
        .. "real value gets first refusal on the tick.",
})
tabShots:Checkbox({
    text = "Put the best ammo on",
    var = "hunter_ammo_equip", default = true,
    tooltip = "Out of combat, equips the best arrows or bullets in your bags "
        .. "that your level allows (Sharp Arrow from level 10, Razor Arrow from "
        .. "25...) for the bow, crossbow or gun you hold, when the ammo slot is "
        .. "empty or holds something worse. Ammo is recognised by its item class "
        .. "from the client, not by name. Restocking is set in Settings.",
})
tabShots:Slider({
    text = "Mana floor for shots",
    var = "hunter_mana_floor", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "Mana kept back below which the rotation stops spending on shots "
        .. "and stings. The reserve is FOR MEND PET: running dry and then "
        .. "watching the pet die costs more than the shots you saved, because "
        .. "without a pet a mail-wearing hunter is a bad melee class.",
})
tabShots:Checkbox({
    text = "Hunter's Mark",
    var = "hunter_mark", default = true,
    tooltip = "One cast, whole fight, more ranged damage on everything after "
        .. "it. Costs a global and some mana up front, so on a mob that dies in "
        .. "three shots it is close to break-even -- the guide's own wording is "
        .. "to apply it 'if you have the time for it'. Untick if you are killing "
        .. "grey mobs fast and want the global back.",
})
tabShots:Checkbox({
    text = "Summon Hawk",
    var = "hunter_summon_hawk", default = true,
    tooltip = "The Forever level-20 ability the guide builds its whole rotation "
        .. "loop around, used on cooldown. This client's spell data dates it at "
        .. "25 rather than the guide's 20 (the legacy talent system moves it), so "
        .. "the branch simply stays dark until your spellbook says otherwise.",
})
tabShots:Checkbox({
    text = "Arcane Shot",
    var = "hunter_arcane_shot", default = true,
    tooltip = "Instant, cheap, on cooldown, and it does not clip Auto Shot. The "
        .. "only reason to untick it is mana: it is the biggest drain in the "
        .. "list over a long grind, which is what the mana floor above is for.",
})

tabShots:Sep()
tabShots:Text({ text = "Sting", header = true, size = 13 })

-- A DROPDOWN, NOT THREE TOGGLES: one Sting per hunter per target.
tabShots:Dropdown({
    text = "Sting to apply",
    var = "hunter_sting", default = "serpent",
    options = {
        { value = "serpent", label = "Serpent Sting - damage" },
        { value = "scorpid", label = "Scorpid Sting - weakens melee" },
        { value = "viper",   label = "Viper Sting - drains mana" },
        { value = "none",    label = "None - save the mana" },
    },
    tooltip = "ONLY ONE STING CAN SIT ON A TARGET, so this is a choice rather "
        .. "than three toggles that would cancel each other every few seconds. "
        .. "Serpent is the damage default. Scorpid (22) trades that damage for "
        .. "less melee landing on you or your pet, which is the better deal on "
        .. "anything that hits hard. Viper (36) is for caster mobs and drinks "
        .. "your mana to take theirs. A pick you have not trained falls back to "
        .. "Serpent rather than casting nothing.",
})
tabShots:Slider({
    text = "Only sting above target health",
    var = "hunter_sting_min_hp", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "A dot on something that dies in four seconds is mana spent on "
        .. "ticks that never happen. Below this the sting is skipped and the "
        .. "mana goes into Arcane Shot instead. Set to 0 to always sting. A "
        .. "target whose health CANNOT BE READ is stung anyway -- an unreadable "
        .. "number is a question, and refusing on it would quietly disable the "
        .. "sting for the whole session.",
})

tabShots:Sep()
tabShots:Text({ text = "Packs", header = true, size = 13 })

tabShots:Checkbox({
    text = "Multi-Shot",
    var = "hunter_multi_shot", default = true,
    tooltip = "Three targets for one shot's cost, and the guide's answer for "
        .. "multi-target. It costs several times an Arcane Shot in mana and it "
        .. "hits things you have not tagged, so it is gated on a real count "
        .. "below rather than fired at every second add.",
})
tabShots:Slider({
    text = "Multi-Shot from this many enemies",
    var = "hunter_aoe_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be nearby before Multi-Shot is worth the "
        .. "mana. Two is usually still a loss; three is the break-even the "
        .. "existing classic bundles all settled on.",
})
tabShots:Slider({
    text = "Count enemies within",
    var = "hunter_aoe_range", min = 5, max = 30, step = 1, default = 15,
    percentage = false, valueType = "yd",
    tooltip = "The radius used for the pack count. An enemy whose distance "
        .. "cannot be read is NOT counted, so this can only ever under-count -- "
        .. "it will never invent an add and fire Multi-Shot into thin air.",
})
tabShots:Checkbox({
    text = "Rapid Fire",
    var = "hunter_rapid_fire", default = true,
    tooltip = "LEVEL 26, so a level-20 hunter does not have it yet and this box "
        .. "does nothing until then -- the branch is Known()-gated, which is why "
        .. "the level is stated here rather than the box being hidden. "
        .. "SPENT, NOT HOARDED. While levelling every fight is the same size, "
        .. "so a five-minute cooldown saved for a special occasion that never "
        .. "comes is simply damage you did not do. Untick it if you are saving it "
        .. "for a named elite you are walking towards.",
})

tabShots:Sep()
tabShots:Text({ text = "Rune abilities", header = true, size = 13 })

tabShots:Checkbox({
    text = "Kill Command",
    var = "hunter_kill_command", default = true,
    tooltip = "Only exists once the rune is engraved, which is why it has no "
        .. "level: the branch is dark until your spellbook carries it, and wakes "
        .. "up by itself the moment it does. On cooldown, and it is your pet "
        .. "doing the hitting, so it costs you nothing but a global.",
})
tabShots:Checkbox({
    text = "Chimera Shot",
    var = "hunter_chimera_shot", default = true,
    tooltip = "Rune again, so same story -- dark until engraved. Fired AFTER the "
        .. "sting on purpose: the whole point of the shot is what it does to a "
        .. "sting that is already on the target, so casting it first wastes half "
        .. "of it.",
})

tabShots:Checkbox({
    text = "Pull from range",
    var = "hunter_pull_ranged", default = true,
    tooltip = "While questing, a mob standing with others is pulled with a shot "
        .. "from as far off as it reaches -- from a spot outside every other "
        .. "mob's aggro range -- instead of walking up to the edge of its aggro "
        .. "range and letting it come. Auto Shot first, then Serpent Sting or "
        .. "Arcane Shot. Off = the old walk-up pull.",
})

tabShots:Sep()
tabShots:Text({ text = "The dead zone", header = true, size = 13 })

tabShots:Checkbox({
    text = "Back away to keep shooting",
    var = "hunter_backpedal", default = true,
    tooltip = "Until you have a pet you kite: shoot from range and, when a mob "
        .. "that is attacking you gets closer than the start distance below, "
        .. "backpedal in short steps (facing it) between shots. Concussive Shot "
        .. "or Wing Clip comes first when it is ready, because a slowed mob can "
        .. "be out-walked. If two steps in a row do not open the distance (the "
        .. "mob keeps up) you fight that mob in melee instead. With several mobs "
        .. "on you it only kites when all of them are slowed. Never steps into "
        .. "another mob's aggro, off a ledge, into water, or while casting. "
        .. "Needs the melee-kiting switch in Settings > Combat to stay on.",
})
tabShots:Slider({
    text = "Keep at least this far away",
    var = "hunter_backpedal_yd", min = 8, max = 14, step = 1, default = 11,
    percentage = false, valueType = "yd",
    tooltip = "The closest you want a mob to get. 11 is the 8 yd minimum range "
        .. "plus margin; backing away starts proactively below the start distance. A distance that cannot be read is never "
        .. "treated as too close.",
})
tabShots:Slider({
    text = "Start backing away at",
    var = "hunter_backpedal_start", min = 9, max = 20, step = 1, default = 12,
    percentage = false, valueType = "yd",
    tooltip = "Keep shooting while the mob is farther than this; once it is "
        .. "closer, take a short step back between shots. Higher starts the "
        .. "backing away earlier. Never lower than the distance above.",
})
tabShots:Checkbox({
    text = "Fight in melee when something closes",
    var = "hunter_melee", default = true,
    tooltip = "SHOTS DO NOT WORK IN MELEE. Inside the dead zone the choice is "
        .. "swinging or standing still failing to shoot, and nothing in this "
        .. "bundle moves your character -- distance belongs to the script "
        .. "driving it. Untick this only if that script handles kiting itself "
        .. "and you would rather the rotation did nothing while it repositions.",
})
tabShots:Slider({
    text = "Melee starts within",
    var = "hunter_melee_range", min = 5, max = 12, step = 1, default = 8,
    percentage = false, valueType = "yd",
    tooltip = "Where the rotation stops shooting and starts swinging. 8 is the "
        .. "practical edge of the dead zone. Raise it if you see failed shots at "
        .. "the boundary, lower it if you would rather keep trying to shoot.",
})
tabShots:Checkbox({
    text = "Wing Clip to make range again",
    var = "hunter_wing_clip", default = true,
    tooltip = "The only tool a hunter has for turning a melee fight back into a "
        .. "ranged one, and it does nothing on its own -- it slows the mob, and "
        .. "then YOU still have to walk. Applied once and gated on the debuff, so "
        .. "it costs a single global rather than being re-applied every tick.",
})
tabShots:Checkbox({
    text = "Counterattack",
    var = "hunter_counterattack", default = true,
    tooltip = "LEVEL 30 -- until then the branch stays dark and this box does "
        .. "nothing. After that: free damage and a root, but only usable in the "
        .. "few seconds after you PARRY, which nothing can predict. The client "
        .. "refuses it the rest of the time, so it costs one usability check per "
        .. "tick and nothing else.",
})
tabShots:Checkbox({
    text = "Carve on packs",
    var = "hunter_carve", default = true,
    tooltip = "Rune melee sweep, dark until engraved. It shares the Multi-Shot "
        .. "COUNT above, but measures it at the MELEE boundary set on this tab, "
        .. "not at the ranged 'Count enemies within' radius -- it is a sweep in "
        .. "front of you, so widening the ranged count radius does not make it "
        .. "any more eager. Gated at all so it does not fire on a single mob that "
        .. "wandered into melee.",
})
tabShots:Checkbox({
    text = "Flanking Strike",
    var = "hunter_flanking_strike", default = true,
    tooltip = "Rune strike that needs a LIVE PET to land its second half, so it "
        .. "is skipped while the pet is dead or dismissed instead of being thrown "
        .. "away at half value.",
})
tabShots:Checkbox({
    text = "Mongoose Bite",
    var = "hunter_mongoose_bite", default = true,
    tooltip = "The melee baseline, above Raptor Strike in the order. Level 16, so "
        .. "a level-20 hunter has it. It used to fire with no control at all, "
        .. "which is a box that should have existed rather than an omission worth "
        .. "defending -- untick it and Raptor Strike carries the dead zone alone.",
})
tabShots:Checkbox({
    text = "Raptor Strike",
    var = "hunter_raptor_strike", default = true,
    tooltip = "The last thing in the whole priority list while in melee: the "
        .. "filler swing when nothing better is up. Untick this AND Mongoose Bite "
        .. "and the rotation deliberately does nothing inside the dead zone, "
        .. "which is only sensible if the script driving it is kiting you out.",
})

-- === PET =================================================================

local tabPet = ui:Tab("Pet")

tabPet:Text({ text = "Keeping the pet alive", header = true, size = 14 })
tabPet:Text({
    text = "The pet is the spec. Everything here is about it surviving, "
        .. "because a hunter without one is a mail-wearing melee class.",
})

tabPet:Checkbox({
    text = "Summon the pet out of combat",
    var = "hunter_pet_summon", default = true,
    tooltip = "Calls your pet back when you have none out and are not fighting. "
        .. "Does nothing at all if you have never tamed one -- the client simply "
        .. "refuses the cast, which is cheaper than this rotation trying to "
        .. "guess whether a stable slot is filled. Taming is not automated: it is "
        .. "a multi-step channel a ten-times-a-second priority list would break.",
})
tabPet:Checkbox({
    text = "Revive the pet",
    var = "hunter_pet_revive", default = true,
    tooltip = "A dead pet is the biggest single levelling problem this class "
        .. "has, so this runs before anything else out of combat. Revive is a "
        .. "long cast and cannot be used in combat, which is exactly why the "
        .. "rotation would rather heal the pet than replace it.",
})

tabPet:Checkbox({
    text = "Keep the pet alive (call / revive / mend)",
    var = "hunter_pet_keepalive", default = true,
    tooltip = "Master switch for the three boxes above and Mend Pet below: off, "
        .. "the rotation never calls, revives or heals the pet. Nothing here "
        .. "ever dismisses or abandons it.",
})
tabPet:Checkbox({
    text = "Feed the pet",
    var = "hunter_pet_feed", default = true,
    tooltip = "A newly tamed pet is very unhappy and RUNS AWAY if it is not fed. "
        .. "Out of combat, standing still, when the pet is content or worse, "
        .. "casts Feed Pet and gives it a food its diet allows (asked of the "
        .. "client, never guessed) until it is happy. With nothing it can eat "
        .. "in the bags it asks for a shopping trip. An unreadable mood or "
        .. "diet does nothing.",
})
tabPet:Checkbox({
    text = "Train the pet (Beast Training)",
    var = "hunter_pet_train", default = true,
    tooltip = "When the pet has unspent training points, opens Beast Training "
        .. "and teaches the best affordable skill: Growl first (free), then "
        .. "Great Stamina, Natural Armor and the family attack ranks, within "
        .. "the four-active-ability limit. Each state is looked at once and "
        .. "never retrained in a loop; with nothing left to teach it, one "
        .. "visit to the class trainer a level.",
})
tabPet:Checkbox({
    text = "Send the pet at my target",
    var = "hunter_pet_attack", default = true,
    tooltip = "PetAttack on the mob being shot, once per target every few "
        .. "seconds, and not when the pet is already on it.",
})
tabPet:Dropdown({
    text = "Pet attack mode",
    var = "hunter_pet_attack_mode", default = "send",
    options = {
        { value = "send",   label = "Send it at my target" },
        { value = "stance", label = "Leave it to the stance" },
    },
    tooltip = "Send: PetAttack on the mob being shot (needs the box above). "
        .. "Leave it to the stance: the bot never orders the attack; Assist "
        .. "stance has the pet join whatever you attack, Defensive only "
        .. "fights what hits you or it.",
})
tabPet:Dropdown({
    text = "Pet stance",
    var = "hunter_pet_stance", default = "assist",
    options = {
        { value = "assist",     label = "Assist - attacks what I attack" },
        { value = "defensive",  label = "Defensive - fights what hits you" },
        { value = "passive",    label = "Passive - never attacks by itself" },
        { value = "aggressive", label = "Aggressive - fights anything near" },
        { value = "leave",      label = "Leave it alone" },
    },
    tooltip = "Read from the pet bar and set again whenever it differs "
        .. "(after a call or a revive too). Assist is the default: the pet "
        .. "joins the fight on your target and does not wander off. "
        .. "Aggressive pulls extra mobs while questing.",
})
tabPet:Checkbox({
    text = "Growl when the enemy turns on me",
    var = "hunter_pet_growl", default = true,
    tooltip = "In a fight, when the mob has switched from the pet to you "
        .. "(threat situation, or you are losing health while the pet is "
        .. "engaged), the pet casts Growl from its action bar, at most every "
        .. "5 seconds. If the client cannot tell, it does nothing.",
})

tabPet:Sep()

tabPet:Checkbox({
    text = "Mend Pet",
    var = "hunter_mend_pet", default = true,
    tooltip = "The pet's only heal, and a CHANNEL -- while it runs you are not "
        .. "shooting, which is the real cost rather than the mana. Gated on the "
        .. "mana floor on the Shots tab so it cannot be the thing that empties "
        .. "the bar it is supposed to be protected by.",
})
tabPet:Slider({
    text = "Mend Pet in combat below",
    var = "hunter_mend_pet_hp", min = 10, max = 95, step = 5, default = 60,
    percentage = true,
    tooltip = "Pet health at or below which the heal interrupts your damage. "
        .. "Higher means a safer pet and slower kills; lower means more shots "
        .. "and the occasional dead pet. 60 leaves room for the channel to "
        .. "actually finish before a caster mob bursts through it.",
})
tabPet:Slider({
    text = "Top the pet up out of combat below",
    var = "hunter_mend_pet_ooc_hp", min = 0, max = 100, step = 5, default = 95,
    percentage = true,
    tooltip = "Between pulls the channel is free -- nothing is being shot at "
        .. "anyway -- so this can sit far higher than the in-combat number. Set "
        .. "to 0 to leave the pet to regenerate on its own and save the mana for "
        .. "the next fight.",
})

-- === ASPECTS =============================================================

local tabAspect = ui:Tab("Aspects")

tabAspect:Text({ text = "One slot, one aspect", header = true, size = 14 })

tabAspect:Checkbox({
    text = "Keep an aspect up",
    var = "hunter_aspect_keep", default = true,
    tooltip = "Re-applies your chosen aspect when it is missing, out of combat "
        .. "and again at the start of a fight if travel swapped it away. An "
        .. "UNREADABLE aura counts as 'cannot tell' and is left alone: treating "
        .. "unknown as missing would re-cast every tick and starve everything "
        .. "below it. Any rank counts, so another hunter's higher rank on you "
        .. "does not cause a loop.",
})
tabAspect:Dropdown({
    text = "Combat aspect",
    var = "hunter_aspect", default = "auto",
    options = {
        { value = "auto",    label = "Auto - best you know" },
        { value = "hawk",    label = "Aspect of the Hawk - damage" },
        { value = "monkey",  label = "Aspect of the Monkey - dodge" },
        { value = "viper",   label = "Aspect of the Viper - mana" },
    },
    tooltip = "ASPECTS REPLACE EACH OTHER, so this is one choice rather than "
        .. "four toggles fighting over a single buff slot. Hawk is the damage "
        .. "aspect from 10 and what Auto picks. Monkey is the level-4 stopgap "
        .. "and, after that, a deliberate survival choice for when the pet keeps "
        .. "losing the mob to you. Viper is a rune and trades damage for mana "
        .. "regeneration, which on a long grind is sometimes the faster clear. A "
        .. "pick you have not trained falls back down the chain rather than "
        .. "leaving you with no aspect at all.",
})
tabAspect:Checkbox({
    text = "Aspect of the Cheetah while travelling",
    var = "hunter_travel_aspect", default = false,
    tooltip = "OFF BY DEFAULT, and not because the speed is not worth it. "
        .. "Cheetah DAZES YOU whenever you are hit, and the swap costs mana and "
        .. "a global at both ends, so a bot that stops and starts pays for it "
        .. "repeatedly and then gets rooted by the first thing that shoots at "
        .. "it. Only ever used out of combat and while actually moving; the "
        .. "combat aspect goes back up as soon as a fight starts. Aspect of the "
        .. "Pack, if you have it, counts as satisfying this so a group buff is "
        .. "not fought over.",
})
tabAspect:Checkbox({
    text = "Keep Trueshot Aura up",
    var = "hunter_trueshot_aura", default = true,
    tooltip = "Trueshot Aura is a Marksmanship TALENT: a 30-minute attack power "
        .. "aura on you and your party. Re-cast out of combat whenever it is "
        .. "missing. A character without the talent never casts it, so this box "
        .. "does nothing until you take it.",
})

-- === CONTROL AND ESCAPE ==================================================

local tabCtl = ui:Tab("Control")

tabCtl:Text({ text = "Keeping things off you", header = true, size = 14 })

tabCtl:Checkbox({
    text = "Concussive Shot on a closing target",
    var = "hunter_conc_shot", default = true,
    tooltip = "Slows whatever is running at you so the pet keeps it and you "
        .. "keep shooting. Gated on the DEBUFF, not a timer, which is what stops "
        .. "it being re-applied at a mob that is merely walking. HONEST LIMIT: "
        .. "this client says whether a unit is moving, not which way, so it also "
        .. "fires at something walking AWAY. The debuff gate makes that cost one "
        .. "shot rather than a loop.",
})

tabCtl:Sep()

tabCtl:Checkbox({
    text = "Freezing Trap to break contact",
    var = "hunter_trap_escape", default = false,
    tooltip = "OFF BY DEFAULT because it is a gamble, not a defence. The trap "
        .. "drops AT YOUR FEET, takes a moment to arm, and catches the next "
        .. "thing to walk over it -- which may be the mob already swinging at "
        .. "you, or may be nothing at all. When it works you get twenty seconds "
        .. "to heal the pet or run; when it does not you have spent a global "
        .. "while on low health. Nothing here moves you afterwards, so turn it "
        .. "on only if the script driving this will actually walk away.",
})
tabCtl:Slider({
    text = "Trap below health",
    var = "hunter_trap_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health at or below which the escape trap is worth a global. "
        .. "Only ever fires with something already inside melee range -- a trap "
        .. "laid while everything is still at range catches nothing.",
})

tabCtl:Sep()

tabCtl:Checkbox({
    text = "Feign Death to hand the mob to the pet",
    var = "hunter_feign_death", default = false,
    tooltip = "OFF BY DEFAULT. With a mob hitting YOU, your health at or below "
        .. "the slider and your pet alive, Feign Death drops the mob's aggro so "
        .. "the pet takes it. While you lie there the bot does not loot, rest, "
        .. "pull or move; once the mob is on the pet you stand up and shoot "
        .. "again. If it is resisted (the mob stays on you) the normal rotation "
        .. "carries on at once. Learned at level 30; one try per 30 seconds.",
})
tabCtl:Slider({
    text = "Feign Death below health",
    var = "hunter_feign_hp", min = 10, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "Your health at or below which Feign Death is used while a mob is "
        .. "on you. 100 means: whenever something turns on you, give it back "
        .. "to the pet.",
})
tabCtl:Slider({
    text = "Lie still for at most",
    var = "hunter_feign_max_hold", min = 2, max = 10, step = 1, default = 6,
    percentage = false, valueType = "s",
    tooltip = "The longest you stay down waiting for the mob to turn to the pet. "
        .. "You stand up earlier as soon as it does.",
})

-- === TARGETING AND FACING ================================================

local tabTgt = ui:Tab("Targeting")

tabTgt:Text({ text = "What to shoot", header = true, size = 14 })

tabTgt:Checkbox({
    text = "Engage what attacks me or my party",
    var = "hunter_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, then runs the normal priority "
        .. "on it. Checked BEFORE the combat gate on purpose: when a party "
        .. "member pulls you are not in combat yet, and that is exactly when a "
        .. "target should be picked. Needs enemy nameplates on -- they are the "
        .. "only source of a unit token for an arbitrary nearby mob on this "
        .. "client -- and when it cannot tell, it does nothing rather than "
        .. "guessing. Grey (tapped) mobs are skipped per Settings -> Combat.",
})
tabTgt:Checkbox({
    text = "Defend party members too",
    var = "hunter_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage. Untick to "
        .. "only respond to things attacking you personally -- which for a "
        .. "hunter also means your pet keeps whatever it already has instead of "
        .. "you pulling a second mob off a party member.",
})
tabTgt:Slider({
    text = "Respect my target clear for",
    var = "hunter_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "When YOU clear your target, the rotation stops re-acquiring for "
        .. "this long so you can run away. Without it, engaging puts the target "
        .. "straight back a tenth of a second after you press Escape. A target "
        .. "that vanishes because the mob DIED does not count -- a corpse stays "
        .. "selected, so the two are told apart.",
})
tabTgt:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "hunter_face_when_attacked", default = true,
    tooltip = "The rotation normally turns your character to face a target "
        .. "before casting, because a shot at something behind you fails. With "
        .. "this on it only does that while something is actually attacking you. "
        .. "IF IT CANNOT TELL -- nameplates switched off, for instance -- it "
        .. "turns you anyway: refusing on 'cannot tell' would stall the rotation "
        .. "with nothing on screen to explain why.",
})

return ui
