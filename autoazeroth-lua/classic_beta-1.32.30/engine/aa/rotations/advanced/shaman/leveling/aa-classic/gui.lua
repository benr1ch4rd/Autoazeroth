-- Shaman Levelling (Classic) -- gui.lua
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions with python tools/check_bijection.py. A settings
-- box wired to nothing is worse than a missing control: the user moves it,
-- nothing happens, and the rotation looks broken rather than unconfigured.
--
-- === WHY SO MANY DROPDOWNS FOR A CLASS WITH SO FEW BUTTONS ===============
--
-- Because the shaman is the class where the exclusivity is the mechanic. There
-- is ONE totem per element on the field at a time, ONE weapon imbue per hand,
-- and ONE self-shield. Four elements, one imbue slot and one shield slot is six
-- places where a set of checkboxes would let the user tick two and then watch
-- them silently cancel each other -- drop Magma on top of a live Searing and you
-- have one totem and one wasted global, not two totems. A dropdown makes that
-- exclusivity visible in the panel instead of surprising in the field.
--
-- Everything that is genuinely additive -- the shocks, Fire Nova, the heals --
-- stays a checkbox, and anything that costs mana gets a THRESHOLD as well as a
-- toggle, because on this spec mana is the resource that decides how long you
-- can keep swinging.
--
-- === WHAT IS DELIBERATELY NOT HERE =======================================
--
-- Grey-mob targeting. That lives in Settings -> Combat ("Never target grey
-- (tapped) mobs") because it is bot-wide policy, not a per-class preference.
-- aa/classic/framework.lua reads it through Classic.MayTarget, so this rotation
-- honours it without owning a control for it.
--
-- Cure Poison and Cure Disease. They are bound in spells.lua but have no
-- control, because this client cannot tell us whether a debuff IS a poison:
-- UnitAura is absent from the 1.60 global table (checked against
-- MD/classic_beta/captures/api-capture.md) and the framework's own aura list
-- carries id, stacks and name but no dispel type. A cure that cannot see poison
-- either never fires or fires blind at every debuff, and a control for that
-- would be a lie about what the rotation can do.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "SHAMAN" then return end

local ui, settings, cmd = AA.UI:New("Shaman Levelling (Classic)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- A tooltip paragraph break, built with string.char rather than written as an
-- escape. House rule, and it is not theoretical: the mage bundle's tooltips
-- carry a literal backslash-n to this day because an escape was pushed through
-- a shell heredoc. string.char(10) cannot be damaged in transit.
local NL = string.char(10) .. string.char(10)

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

tabDmg:Text({ text = "The swing is the rotation", header = true, size = 14 })

tabDmg:Checkbox({
    text = "Start melee auto attacks",
    var = "sha_auto_attack", default = true,
    tooltip = "THE MOST IMPORTANT BOX ON THIS PAGE, which is a strange thing to "
        .. "say about auto attack until you read what the level-20 guide says: "
        .. "Enhancement is \"mostly reliant on their auto attacks\" and base "
        .. "spell damage has been cut hard, so the weapon swing is the damage "
        .. "and every spell below it is a garnish." .. NL .. "Only fires when "
        .. "the target is already in melee range, and only once every couple of "
        .. "seconds -- it starts the swing, it does not restart it.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Opening the fight", header = true, size = 13 })

tabDmg:Dropdown({
    text = "Pull with",
    var = "sha_pull", default = "lightningBolt",
    options = {
        { value = "none",          label = "Nothing - walk up and swing" },
        { value = "lightningBolt", label = "Lightning Bolt - most damage" },
        { value = "flameShock",    label = "Flame Shock - instant, dots on the way in" },
        { value = "earthShock",    label = "Earth Shock - instant, cheapest pull" },
    },
    tooltip = "Guide: \"You can easily use shocks or Lightning Bolt to pull in "
        .. "targets from far away during solo leveling and then just utilize "
        .. "your strong auto attacks.\"" .. NL .. "ONLY OUT OF COMBAT AND ONLY "
        .. "AT RANGE. A pull is a pull: once the mob is on you there is nothing "
        .. "left for the cast to buy, so this does nothing and the mana stays in "
        .. "the bar." .. NL .. "Flame Shock "
        .. "starts the dot ticking while the mob closes, which is the better "
        .. "pull for anything that takes more than a few seconds to kill.",
})
tabDmg:Slider({
    text = "Only pull from beyond",
    var = "sha_pull_range", min = 8, max = 40, step = 1, default = 25,
    percentage = false, valueType = "yd",
    tooltip = "Below this distance the mob reaches you before the cast lands "
        .. "anyway, so the pull is skipped and you just swing." .. NL .. "A "
        .. "distance that cannot be read counts as TOO CLOSE and skips the "
        .. "pull -- guessing long and casting into nothing wastes the mana that "
        .. "is the actual constraint on this spec.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Spending mana in melee", header = true, size = 13 })

tabDmg:Slider({
    text = "Mana floor for damage spells",
    var = "sha_mana_floor", min = 0, max = 100, step = 5, default = 35,
    percentage = true,
    tooltip = "THE SINGLE SETTING THAT DECIDES HOW THIS ROTATION PLAYS. Above "
        .. "this the shocks and Fire Nova fire; below it the rotation shuts up "
        .. "and lets you swing while mana comes back." .. NL .. "The guide "
        .. "calls this out as the skill of the spec -- \"pooling Mana at the end "
        .. "of kills or between enemies using the 5 Second Rule\". Set it HIGH "
        .. "(50+) if you chain-pull and keep running dry; set it low (15) only "
        .. "if something else is feeding you mana." .. NL .. "Healing has its "
        .. "own, much lower floor, because dying with mana in the bar is the "
        .. "worst outcome available.",
})
tabDmg:Checkbox({
    text = "Stormstrike",
    var = "sha_stormstrike", default = true,
    tooltip = "Enhancement talent: two instant weapon strikes that also make the "
        .. "target take more nature damage. Used whenever it is off cooldown and "
        .. "you have learned it; it does nothing for a shaman without the talent.",
})
tabDmg:Checkbox({
    text = "Earth Shock",
    var = "sha_earth_shock", default = true,
    tooltip = "Instant, so it never pins you in place -- which is what makes any "
        .. "shock worth casting on a melee spec at all. This is the plain damage use; "
        .. "the interrupt below is separate and deliberately cheaper to reach."
        .. NL .. "All three shocks share ONE cooldown in vanilla, so the "
        .. "rotation picks between them rather than casting them in sequence.",
})
tabDmg:Checkbox({
    text = "Earth Shock to interrupt",
    var = "sha_earth_shock_interrupt", default = true,
    tooltip = "Fires at a target that is mid-cast, and ignores the damage mana "
        .. "floor above -- an interrupt is worth mana the rotation was saving, "
        .. "which a damage shock is not." .. NL .. "It still respects the much "
        .. "lower interrupt floor below, so it cannot take the last of your bar.",
})
tabDmg:Slider({
    text = "Interrupt mana floor",
    var = "sha_interrupt_mana", min = 0, max = 60, step = 5, default = 10,
    percentage = true,
    tooltip = "The hard floor even an interrupt will not cross. Set to 0 to let "
        .. "an interrupt spend your last drop of mana.",
})
tabDmg:Checkbox({
    text = "Flame Shock",
    var = "sha_flame_shock", default = true,
    tooltip = "The only dot the class has, and the only shock that pays for "
        .. "itself over time rather than up front." .. NL .. "Refreshed by "
        .. "rank-aware debuff check, so a re-rank mid-levelling does not make "
        .. "the rotation think the dot fell off.",
})
tabDmg:Slider({
    text = "Flame Shock only above target health",
    var = "sha_flame_shock_hp", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "A dot on something that dies in three seconds is mana thrown "
        .. "away -- most of the ticks never happen. This is the cheapest honest "
        .. "proxy for \"will it live long enough\": target health." .. NL .. "A "
        .. "health value that cannot be read counts as HIGH, so the dot still "
        .. "goes out. Refusing on unknown would silently stop dotting in exactly "
        .. "the fights where auras are hardest to read.",
})
tabDmg:Checkbox({
    text = "Frost Shock on a runner",
    var = "sha_frost_shock", default = true,
    tooltip = "Classic mobs FLEE at low health, and a fleeing mob pulls its "
        .. "friends on the way out -- which is the single most common way a "
        .. "levelling pull turns into a death. Frost Shock slows it instead of "
        .. "chasing it." .. NL .. "Level 20, so it is dark before then and this "
        .. "box does nothing until it is trained.",
})
tabDmg:Slider({
    text = "Runner threshold",
    var = "sha_frost_shock_hp", min = 5, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "Target health at or below which Frost Shock is used instead of "
        .. "the other shocks. Classic flee behaviour starts around 20 percent, "
        .. "so 25 fires just before the mob turns.",
})
tabDmg:Checkbox({
    text = "Lightning Bolt as filler in melee",
    var = "sha_lightning_filler", default = false,
    tooltip = "OFF BY DEFAULT, and this is the one setting the guide argues "
        .. "against most directly: it pins you in place for the cast and drains "
        .. "the mana you need for the next pull, and it buys you less than the "
        .. "swings you are already getting for free." .. NL .. "Tick it only if "
        .. "you are fighting something you "
        .. "cannot reach -- kiting, or a mob you are waiting on.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Rune abilities", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Lava Lash",
    var = "sha_lava_lash", default = true,
    tooltip = "Instant off-hand strike, so it never pins you in place. Strongest "
        .. "with Flametongue on the OFF HAND, which is why the imbue page has an "
        .. "off-hand box at all." .. NL .. "A rune, so it is only live once the "
        .. "rune is engraved; until then this box does nothing.",
})
tabDmg:Checkbox({
    text = "Molten Blast",
    var = "sha_molten_blast", default = true,
    tooltip = "Instant nuke on a short cooldown -- the rare spell that does not "
        .. "stop you moving, so it is worth mana in a way Lightning Bolt is not. "
        .. "Respects the damage mana floor.",
})
tabDmg:Checkbox({
    text = "Lava Burst",
    var = "sha_lava_burst", default = true,
    tooltip = "Big single hit, but it is a HARD CAST -- so it pins you in place "
        .. "while you cast it, and it sits below the instants for that reason." .. NL
        .. "Level 40 rune ability. On a level-20 character this box is simply "
        .. "dark, which is the honest state rather than a hidden one.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Area damage", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Use AoE",
    var = "sha_aoe", default = true,
    tooltip = "Turns on the multi-target rungs: the fire totem swap to Magma, "
        .. "Chain Lightning and Earthbind if you enabled it." .. NL .. "Only "
        .. "above the add count below. AoE into two mobs is worse than shocking "
        .. "one, and it pulls everything that hears it.",
})
tabDmg:Slider({
    text = "AoE from this many enemies",
    var = "sha_aoe_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be close before the AoE rungs are worth a "
        .. "global.",
})
tabDmg:Slider({
    text = "Count enemies within",
    var = "sha_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "The radius used for every add count on this page -- AoE, Fire "
        .. "Nova and Earthbind. 10 yards is Fire Nova's own radius, which is why "
        .. "it is the default." .. NL .. "An enemy whose distance cannot be read "
        .. "is NOT counted. That can only ever under-count, never invent an "
        .. "enemy and trigger AoE into thin air.",
})
tabDmg:Checkbox({
    text = "Fire Nova",
    var = "sha_fire_nova", default = true,
    tooltip = "The guide's headline damage line: \"Drop a Fire Totem and use "
        .. "Fire Nova on cooldown ... This should yield your highest possible "
        .. "damage output in group dungeons.\"" .. NL .. "IT NEEDS A FIRE TOTEM "
        .. "ON THE FIELD -- on this build Fire Nova is a spell that detonates "
        .. "your fire totem, not a totem of its own. So it is gated on Searing "
        .. "or Magma actually being down, and if the totem bar cannot be read it "
        .. "tries anyway and lets the client refuse.",
})
tabDmg:Slider({
    text = "Fire Nova from this many enemies",
    var = "sha_fire_nova_min_adds", min = 1, max = 8, step = 1, default = 2,
    percentage = false,
    tooltip = "Separate from the AoE count, and lower, because Fire Nova is the "
        .. "cheapest AoE the class has and hits everything in 10 yards. Set it "
        .. "to 1 to nova single targets as well -- the guide does exactly that "
        .. "in dungeons, \"until you either risk pulling threat or run out of "
        .. "mana\".",
})
tabDmg:Checkbox({
    text = "Chain Lightning",
    var = "sha_chain_lightning", default = true,
    tooltip = "Level 32. A hard cast, so it pins you in place in the middle of a "
        .. "pack -- but it is the only real ranged AoE the class gets while "
        .. "levelling." .. NL .. "Gated on "
        .. "the AoE count and the damage mana floor both.",
})

-- === TOTEMS ==============================================================

local tabTotem = ui:Tab("Totems")

tabTotem:Text({ text = "One totem per element", header = true, size = 14 })
tabTotem:Text({
    text = "Four slots, and a second totem of the same element REPLACES the "
        .. "first. These are dropdowns for that reason, not preference.",
    size = 11,
})

tabTotem:Dropdown({
    text = "Earth totem",
    var = "sha_totem_earth", default = "strength",
    options = {
        { value = "none",      label = "None" },
        { value = "strength",  label = "Strength of Earth - attack power" },
        { value = "stoneskin", label = "Stoneskin - less melee damage taken" },
        { value = "stoneclaw", label = "Stoneclaw - a body for one mob to hit" },
    },
    tooltip = "Strength of Earth (level 10) is the damage choice and feeds the "
        .. "swing, which is where all your damage comes from." .. NL
        .. "Stoneskin is the survival choice: flat melee damage reduction, worth "
        .. "more than attack power the moment you are pulling more than one mob."
        .. NL .. "Stoneclaw parks a totem that takes a few hits for you -- niche "
        .. "while solo, genuinely useful on a bad pull. Note that Earthbind and "
        .. "Grounding also use slots, so enabling those will REPLACE whatever you "
        .. "choose here for their duration.",
})
tabTotem:Dropdown({
    text = "Fire totem",
    var = "sha_totem_fire", default = "auto",
    options = {
        { value = "none",    label = "None" },
        { value = "auto",    label = "Auto - Searing alone, Magma on a pack" },
        { value = "searing", label = "Searing - single target" },
        { value = "magma",   label = "Magma - pulses AoE" },
    },
    tooltip = "THE FIRE TOTEM IS NOT OPTIONAL IF YOU WANT FIRE NOVA -- Nova "
        .. "detonates it, and with no fire totem down the Nova branch never "
        .. "fires." .. NL .. "Auto drops Searing normally and swaps to Magma "
        .. "once the add count on the Damage page is met, which is the shape the "
        .. "guide describes for dungeons. Magma is level 26, so Auto is just "
        .. "Searing until then." .. NL .. "Searing Totem attacks on its own and "
        .. "WILL pull things you did not mean to pull. That is the cost, and it "
        .. "is why the whole totem block is combat-only by default.",
})
tabTotem:Dropdown({
    text = "Water totem",
    var = "sha_totem_water", default = "manaspring",
    options = {
        { value = "none",          label = "None" },
        { value = "manaspring",    label = "Mana Spring - mana back" },
        { value = "healingstream", label = "Healing Stream - health back" },
    },
    tooltip = "Mana Spring (level 26) attacks the resource that actually limits "
        .. "this spec, so it is the default the moment it exists." .. NL
        .. "Healing Stream (level 20) is the earlier one and the right pick while "
        .. "you are taking chip damage on every pull -- health you do not have to "
        .. "spend mana healing is mana saved twice over.",
})
tabTotem:Dropdown({
    text = "Air totem",
    var = "sha_totem_air", default = "windfury",
    options = {
        { value = "none",     label = "None" },
        { value = "windfury", label = "Windfury - extra attacks" },
        { value = "grace",    label = "Grace of Air - agility" },
        { value = "windwall", label = "Windwall - less ranged damage taken" },
    },
    tooltip = "Windfury Totem is level 32 and is the biggest single damage totem "
        .. "the class has for a melee shaman -- it buffs the swing." .. NL
        .. "Grace of Air is 42 and Windwall 36, so on a level-20 character every "
        .. "option here is dark and the air slot simply stays empty. That is the "
        .. "honest state: there is no air totem to drop yet.",
})

tabTotem:Sep()
tabTotem:Text({ text = "When a totem is worth a global", header = true, size = 13 })

tabTotem:Slider({
    text = "Totem mana floor",
    var = "sha_totem_mana_floor", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Totems are not cheap and a totem you drop with your last mana is "
        .. "a totem you cannot replace when it expires. Held separate from the "
        .. "damage floor so you can keep totems up while refusing to shock.",
})
tabTotem:Slider({
    text = "Only drop above target health",
    var = "sha_totem_min_target_hp", min = 0, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "A totem dropped on a mob that is about to die contributes almost "
        .. "nothing and cost you a global you could have swung with." .. NL
        .. "Set to 0 to always drop totems regardless of how the fight is going. "
        .. "An unreadable health value counts as HIGH, so the totem still goes "
        .. "down rather than the block silently switching itself off.",
})
tabTotem:Slider({
    text = "Re-drop when less than this is left",
    var = "sha_totem_refresh", min = 0, max = 60, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "Read off the totem bar, which is the only source that knows how "
        .. "long a totem has left. Re-dropping with six seconds to go throws a "
        .. "global away; waiting for zero throws uptime away." .. NL .. "IF THE "
        .. "TOTEM BAR CANNOT BE READ the rotation falls back to its own memory of "
        .. "when it last dropped each totem and waits 30 seconds -- the shortest "
        .. "real totem duration at low level -- so the worst case is one wasted "
        .. "global per half minute rather than a re-drop every tick.",
})
tabTotem:Checkbox({
    text = "Only drop totems in combat",
    var = "sha_totem_combat_only", default = true,
    tooltip = "ON BY DEFAULT because Searing Totem attacks by itself: a fire "
        .. "totem planted while you are walking around will start a fight you "
        .. "did not choose, and the totem does not move with you." .. NL
        .. "Untick it if you pull deliberately from a fixed spot -- pre-dropping "
        .. "buff totems is better play, it is just worse robot behaviour.",
})

tabTotem:Sep()
tabTotem:Text({ text = "Reactive totems", header = true, size = 13 })

tabTotem:Checkbox({
    text = "Grounding Totem against casters",
    var = "sha_grounding", default = false,
    tooltip = "Eats one harmful spell aimed at you. Level 30." .. NL .. "OFF BY "
        .. "DEFAULT because it USES YOUR AIR SLOT, so every time it fires it "
        .. "replaces Windfury Totem and you pay the damage loss until it expires "
        .. "or is consumed. Against a caster that is a good trade; against the "
        .. "one caster in a pack of five melee it is not.",
})
tabTotem:Checkbox({
    text = "Earthbind Totem on a pack",
    var = "sha_earthbind", default = false,
    tooltip = "Slows everything near it, which is how you survive pulling three "
        .. "things at once. Level 6, so it is available almost immediately."
        .. NL .. "OFF BY DEFAULT because it USES YOUR EARTH SLOT and replaces "
        .. "Strength of Earth. Turn it on if you are dying to adds rather than "
        .. "killing single mobs too slowly.",
})
tabTotem:Slider({
    text = "Earthbind from this many enemies",
    var = "sha_earthbind_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Counted with the same radius as the AoE settings on the Damage "
        .. "page.",
})

-- === WEAPON AND SHIELDS ==================================================

local tabWeapon = ui:Tab("Weapon")

tabWeapon:Text({ text = "Weapon imbue", header = true, size = 14 })

tabWeapon:Dropdown({
    text = "Imbue",
    var = "sha_imbue", default = "auto",
    options = {
        { value = "auto",        label = "Auto - Rockbiter, Windfury once known" },
        { value = "rockbiter",   label = "Rockbiter - flat attack power" },
        { value = "flametongue", label = "Flametongue - fire damage per hit" },
        { value = "frostbrand",  label = "Frostbrand - slows on hit" },
        { value = "windfury",    label = "Windfury - extra attacks" },
    },
    tooltip = "Guide: \"Use Rockbiter Weapon (slow 2-Handed Weapons) or "
        .. "Flametongue Weapon (fast 1-Handed Weapons)\", and it credits "
        .. "Rockbiter's free attack power for making the early levels easy."
        .. NL .. "AUTO PICKS ROCKBITER, then Windfury the moment you learn it at "
        .. "30. It does NOT try to guess your weapon speed -- that would be a "
        .. "silent decision you cannot see; if you are dual-wielding fast "
        .. "one-handers, pick Flametongue here yourself." .. NL .. "Frostbrand "
        .. "is the kiting imbue and a real damage loss; pick it on purpose only.",
})
tabWeapon:Slider({
    text = "Re-imbue when less than this is left",
    var = "sha_imbue_refresh", min = 0, max = 300, step = 15, default = 60,
    percentage = false, valueType = "s",
    tooltip = "Read from the weapon's own tooltip line (\"Rockbiter 1 (58 min)\") "
        .. "-- this client's GetWeaponEnchantInfo always answers \"no enchant\". "
        .. "A minute of headroom means "
        .. "the imbue never actually lapses mid-fight, which matters because an "
        .. "unimbued weapon on this spec is most of your damage gone." .. NL
        .. "CHANGING THE DROPDOWN ALSO FORCES ONE RE-IMBUE, because the client "
        .. "tells us an enchant is present but not WHICH enchant -- so the only "
        .. "honest way to act on your new choice is to apply it once. The "
        .. "rotation remembers what it last applied; if you imbued by hand it "
        .. "cannot know, and you should change the dropdown to make it act.",
})
tabWeapon:Slider({
    text = "Wait before retrying an imbue",
    var = "sha_imbue_retry", min = 5, max = 60, step = 5, default = 10,
    percentage = false, valueType = "s",
    tooltip = "After every imbue cast the rotation waits this long before it "
        .. "will try that hand again, doubling each time the imbue still is "
        .. "not seen afterwards (capped at 5 minutes), and resetting once it "
        .. "is. A cast the server refuses, or a weapon that cannot hold an "
        .. "imbue, therefore costs one global now and then -- never every "
        .. "global, which is what starved Earth Shock of mana before.",
})
tabWeapon:Checkbox({
    text = "Keep the off hand imbued too",
    var = "sha_imbue_offhand", default = true,
    tooltip = "Shamans can dual wield on this build, and an unimbued off hand is "
        .. "half your imbue missing -- it is also what Lava Lash wants "
        .. "Flametongue on." .. NL .. "Skipped entirely unless a WEAPON is "
        .. "equipped in the off hand, so a two-hander or a shield does not make "
        .. "this loop. The client "
        .. "decides which hand a cast lands on, so this only controls whether "
        .. "the off hand is INSPECTED at all.",
})

tabWeapon:Sep()
tabWeapon:Text({ text = "Self shield", header = true, size = 14 })

tabWeapon:Dropdown({
    text = "Shield",
    var = "sha_shield", default = "auto",
    options = {
        { value = "none",      label = "None" },
        { value = "auto",      label = "Auto - Lightning Shield" },
        { value = "lightning", label = "Lightning Shield - damage on melee hits" },
        { value = "water",     label = "Water Shield - mana back when hit" },
        { value = "earth",     label = "Earth Shield - healing when hit" },
    },
    tooltip = "ALL THREE SHARE ONE SLOT, so this is a choice and not three "
        .. "toggles that would overwrite each other." .. NL .. "Auto follows the "
        .. "guide, which is explicit: \"You should keep your Lightning Shield up "
        .. "between pulls, just to optimize your passive damage while also still "
        .. "using some leftover mana.\"" .. NL .. "Pick Water Shield instead if "
        .. "you are running dry every pull -- it turns the damage you were going "
        .. "to take anyway back into mana, which on this spec is the same thing "
        .. "as more damage. Both are rank-aware, so a shield somebody else put "
        .. "on you is not stomped.",
})
tabWeapon:Slider({
    text = "Only refresh the shield above mana",
    var = "sha_shield_mana", min = 0, max = 100, step = 5, default = 25,
    percentage = true,
    tooltip = "The shield is the classic thing to spend LEFTOVER mana on, not "
        .. "mana you need. Below this it is skipped and you go into the pull "
        .. "without it.",
})
tabWeapon:Checkbox({
    text = "Refresh the shield in combat too",
    var = "sha_shield_combat", default = false,
    tooltip = "OFF BY DEFAULT. Re-shielding mid-fight spends mana and a global on "
        .. "a buff whose charges are usually gone by the time it mattered." .. NL
        .. "Tick it if you are "
        .. "running Water Shield primarily as a mana battery, where the refresh "
        .. "pays for itself.",
})

-- === HEALING =============================================================

local tabHeal = ui:Tab("Healing")

tabHeal:Text({ text = "Turning mana into health", header = true, size = 14 })
tabHeal:Text({
    text = "Guide: \"you can always utilize your healing spells to either "
        .. "support your healer in a dungeon or to quickly convert mana into "
        .. "health during a tough solo adventure.\"",
    size = 11,
})

tabHeal:Checkbox({
    text = "Heal myself",
    var = "sha_heal_self", default = true,
    tooltip = "The reason a DPS shaman rarely dies to a pull going wrong. Sits "
        .. "ABOVE every damage rung in the priority order and above the target "
        .. "guard, so it works while you are being beaten on with nothing "
        .. "selected.",
})
tabHeal:Slider({
    text = "Heal myself below",
    var = "sha_heal_self_hp", min = 5, max = 95, step = 5, default = 50,
    percentage = true,
    tooltip = "Half health is the right trigger for a class whose heal is a "
        .. "2.5 second cast: start at 30 percent and the cast finishes after you "
        .. "are dead." .. NL .. "Raise it if you are taking spike damage, lower "
        .. "it if you keep interrupting kills to top off.",
})
tabHeal:Slider({
    text = "Healing mana floor",
    var = "sha_heal_mana", min = 0, max = 50, step = 5, default = 5,
    percentage = true,
    tooltip = "DELIBERATELY ALMOST ZERO, unlike every other floor on this page. "
        .. "Mana you die holding was wasted; there is no worse use of the last "
        .. "five percent of the bar than saving it.",
})
tabHeal:Dropdown({
    text = "Which heal",
    var = "sha_heal_pick", default = "auto",
    options = {
        { value = "auto",   label = "Auto - fast in combat, efficient out" },
        { value = "lesser", label = "Lesser Healing Wave - fast, expensive" },
        { value = "big",    label = "Healing Wave - slow, efficient" },
    },
    tooltip = "Auto uses Lesser Healing Wave in combat, because a 1.5 second "
        .. "cast that lands beats a 2.5 second cast that gets you killed, and "
        .. "the big Healing Wave out of combat, where the only thing that "
        .. "matters is mana per point of health." .. NL .. "Lesser Healing Wave "
        .. "is level 20; before that Auto is just Healing Wave, and a specific "
        .. "pick falls back to whatever you have rather than casting nothing.",
})

tabHeal:Sep()
tabHeal:Text({ text = "The group", header = true, size = 13 })

tabHeal:Checkbox({
    text = "Heal party members",
    var = "sha_heal_party", default = true,
    tooltip = "Picks the lowest party member under the threshold below. Ranked "
        .. "under your own health on purpose -- a dead shaman heals nobody."
        .. NL .. "Costs you damage every time it fires, which is the trade the "
        .. "guide describes as supporting your healer.",
})
tabHeal:Slider({
    text = "Heal party below",
    var = "sha_heal_party_hp", min = 5, max = 95, step = 5, default = 45,
    percentage = true,
    tooltip = "Lower than your own threshold by default, because you can see "
        .. "your own incoming damage and cannot see theirs -- and because you "
        .. "are not their healer.",
})
tabHeal:Checkbox({
    text = "Riptide first",
    var = "sha_riptide", default = true,
    tooltip = "INSTANT, which makes it the only heal on this page that does not "
        .. "pin you in place while something is hitting you, so it goes out before "
        .. "the hard casts whenever it is off cooldown." .. NL .. "Level 40 rune "
        .. "ability; dark until then.",
})
tabHeal:Checkbox({
    text = "Chain Heal on a hurt group",
    var = "sha_chain_heal", default = true,
    tooltip = "Level 40. Only worth its mana when several people are hurt at "
        .. "once, so it is gated on the count below rather than on one low "
        .. "target.",
})
tabHeal:Slider({
    text = "Chain Heal from this many hurt",
    var = "sha_chain_heal_injured", min = 2, max = 5, step = 1, default = 3,
    percentage = false,
    tooltip = "How many group members must be under the party threshold before "
        .. "Chain Heal is used instead of a single-target heal.",
})
tabHeal:Checkbox({
    text = "Resurrect dead party members",
    var = "sha_rez", default = true,
    tooltip = "Ancestral Spirit, out of combat only -- it is a ten second cast "
        .. "and cannot be used in a fight anyway." .. NL .. "Only fires on a "
        .. "party member the client positively reports as DEAD. An unreadable "
        .. "unit is left alone rather than spammed at.",
})

-- === UTILITY =============================================================

local tabUtil = ui:Tab("Utility")

tabUtil:Text({ text = "Odds and ends", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Purge enemy buffs",
    var = "sha_purge", default = false,
    tooltip = "OFF BY DEFAULT and restricted to enemy PLAYERS when on. Against "
        .. "mobs it is mana spent on a buff that was probably not worth "
        .. "removing, and this client will not tell us whether a buff is "
        .. "magic -- so a general-purpose Purge would fire blind at anything "
        .. "with an aura." .. NL .. "Against a player it is one of the strongest "
        .. "buttons the class owns.",
})
tabUtil:Checkbox({
    text = "Ghost Wolf while travelling",
    var = "sha_ghost_wolf", default = false,
    tooltip = "Casts Ghost Wolf out of combat while you are actually moving, and "
        .. "never in combat." .. NL .. "OFF BY DEFAULT because the form drops "
        .. "the moment anything attacks you and re-casting it costs mana you "
        .. "wanted for the pull -- and because the bot's own movement may "
        .. "already be handling travel. Turn it on for long runs on foot.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Targeting and facing", header = true, size = 13 })

tabUtil:Checkbox({
    text = "Engage what attacks me or my party",
    var = "sha_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, then runs the normal priority "
        .. "on it." .. NL .. "Checked BEFORE the combat gate on purpose: when a "
        .. "party member pulls you are not in combat yet, and that is exactly "
        .. "when a target should be picked." .. NL .. "Grey (tapped) mobs are "
        .. "skipped according to Settings -> Combat, not this panel.",
})
tabUtil:Checkbox({
    text = "Defend party members too",
    var = "sha_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage. Untick to "
        .. "only respond to things attacking you personally.",
})
tabUtil:Slider({
    text = "Respect my target clear for",
    var = "sha_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "When YOU clear your target, the rotation stops re-acquiring for "
        .. "this long so you can run away. Without it, engaging puts the target "
        .. "straight back a tenth of a second after you press Escape." .. NL
        .. "A target that vanishes because the mob DIED does not count -- a "
        .. "corpse stays selected, so the two are told apart.",
})
tabUtil:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "sha_face_when_attacked", default = true,
    tooltip = "The rotation normally turns your character to face a target "
        .. "before casting, because a cast at something behind you fails. With "
        .. "this on it only does that while something is actually attacking you."
        .. NL .. "IF IT CANNOT TELL -- nameplates switched off, for instance -- "
        .. "it turns you anyway. Refusing on \"cannot tell\" would stall the "
        .. "rotation with nothing on screen to explain why.",
})

return ui
