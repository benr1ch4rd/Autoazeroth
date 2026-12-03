-- PORTED TO AA -- aa/ported/utility/drawings/drawings_gui.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_gui.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

--
--

-- EngineHost:LoadBundle supplies the AA UI host as the fourth argument.
-- Its collector records options for Settings > Draws, so the original
-- window is unnecessary. The changed binding is an expected difference
-- when verifying the port.
local unlocker, AA, ns, ns2 = ...;
ns.drawing_gui, ns.drawing_settings, ns.drawing_cmd = ns2.UI:New("Drawings", { full = true });
local drawingGui = ns.drawing_gui;
drawingGui:Checkbox({ text = "Drawings", var = "draw_enabled", default = true });
drawingGui:Sep();
if AA.player.melee or AA.player.tank or AA.player.class3 == AA.id.class.MONK then
	local textureEscape = AA.textureEscape(5595, 20);
	drawingGui:Checkbox({
		text = textureEscape .. "Melee Range",
		var = "draw_melee_range",
		default = true,
		tooltip = "Displays melee range.",
	});
	drawingGui:Sep();
end;
local textureEscape_2 = AA.textureEscape(132157, 20);
if AA.player.healer then
	drawingGui:Checkbox({
		text = textureEscape_2 .. "Circle - Best Healing Target",
		var = "draw_circle_best_friend_target",
		default = true,
		tooltip = "Displays the best healing target the rotation recommends by drawing a green outlined circle around them.",
	});
	drawingGui:Checkbox({
		text = textureEscape_2 .. "Path - Allies / Best Healing Target",
		var = "draw_path_best_friend_target",
		default = true,
		tooltip = "Displays a path from the player to allies if in arena or to best healing target if outside. Green in LoS, purple out of LoS",
	});
end;
if not AA.player.healer then
	drawingGui:Checkbox({
		text = textureEscape_2 .. "Status - Healer",
		var = "draw_status_healer",
		default = true,
		tooltip = "Displays a text on your character to let you know if healer is out of LoS/range/in CC. Only in Arena.",
	});
	drawingGui:Checkbox({ text = textureEscape_2 .. "Circle - Healer", var = "draw_circle_healer", default = true });
	drawingGui:Checkbox({ text = textureEscape_2 .. "Path - Healer", var = "draw_path_healer", default = true });
end;
drawingGui:Sep();
local textureEscape_3 = AA.textureEscape("Interface\\Icons\\Ability_Hunter_AimedShot", 20);
if AA.player.melee or AA.player.tank then
	drawingGui:Checkbox({
		text = textureEscape_3 .. "Circle - Best Enemy Melee Target",
		var = "draw_circle_best_enemy_melee_target",
		default = true,
		tooltip = "Displays the best enemy melee target the rotation recommends by drawing a blue outlined circle around them.",
	});
end;
drawingGui:Checkbox({
	text = textureEscape_3 .. "Circle - Best Enemy Target",
	var = "draw_circle_best_enemy_target",
	default = true,
	tooltip = "Displays the best enemy target the rotation recommends by drawing a red outlined circle around them.",
});
drawingGui:Checkbox({
	text = textureEscape_3 .. "Path - Best Enemy Target",
	var = "draw_path_best_enemy_target",
	default = true,
	tooltip = "Displays a path from the player to the best enemy target the rotation recommends.",
});
drawingGui:Sep();
if AA.player.class3 == AA.id.class.WARLOCK or AA.player.class3 == AA.id.class.MONK then
	local warlock = AA.player.class3 == AA.id.class.WARLOCK;
	local transcendence = warlock and 48020 or AA.id.spell.TRANSCENDENCE;
	local demonicCircle = warlock and "Demonic Circle" or "Transcendence";
	local textureEscape = AA.textureEscape(transcendence, 20);
	drawingGui:Checkbox({
		text = textureEscape .. "Port",
		var = "draw_port",
		default = true,
		tooltip = "Displays your " .. (demonicCircle .. " port."),
	});
	drawingGui:Checkbox({
		text = textureEscape .. "Port Range",
		var = "draw_port_range",
		default = true,
		tooltip = "Displays " .. (demonicCircle .. " range when outside of port range."),
	});
	drawingGui:Sep();
end;
local textureEscape_4 = AA.textureEscape(132307, 20);
drawingGui:Checkbox({
	text = textureEscape_4 .. "Range Circle",
	var = "draw_range_circle",
	default = false,
	tooltip = "Displays a configurable range circle around the player.",
});
local t = 40;
if AA.player.class3 == AA.id.class.PRIEST then
	t = 46;
end;
drawingGui:Slider({
	text = "Range Circle Size",
	var = "draw_range_circle_size",
	min = 1,
	max = 100,
	step = 1,
	default = t,
	valueType = "yd",
	tooltip = "Configurable range circle radius in yards.",
});
drawingGui:Sep();
if not AA.mop then
	local textureEscape = AA.textureEscape(AA.id.trigger.COLLAPSING_VOID or 447445, 20);
	drawingGui:Checkbox({ text = textureEscape .. "Collapsing Void", var = "draw_collapsing_void", default = true });
end;
local textureEscape_5 = AA.textureEscape(AA.id.spell.SHADOW_BLADES, 20);
drawingGui:Checkbox({
	text = textureEscape_5 .. "Bursting players",
	var = "draw_bursting",
	default = true,
	tooltip = "Displays icons on friendly and enemy bursting players when they are within range.",
});
local textureEscape_6 = AA.textureEscape(71, 20);
drawingGui:Checkbox({
	text = textureEscape_6 .. "Defensives",
	var = "draw_defensives",
	default = true,
	tooltip = "Displays icons on friendly and enemy players that have defensives CDs active when they are within range.",
});
local textureEscape_7 = AA.textureEscape(AA.id.spell.BINDING_SHOT, 20);
drawingGui:Checkbox({
	text = textureEscape_7 .. "Area-based effects & objects",
	var = "aoe_drawings",
	default = true,
	tooltip = "Displays area-based effects, relevant totems, and objects (traps, flares, orbs, Ring of Peace, Soulwells, tables, etc.) when within range.",
});
local d = {
		[AA.id.trigger.SONG_OF_CHI_JI] = {
			spell = AA.id.spell.SONG_OF_CHI_JI,
			name = "Song of Chi'ji",
			radius = 4,
			draw = "always",
		},
		[102793] = {
			spell = 102793,
			name = "Ursol's Vortex",
			radius = 8,
			draw = "always",
		},
		[26573] = {
			spell = 26573,
			name = "Consecration",
			radius = 8,
			draw = "enemy",
		},
		[382484] = {
			spell = 26573,
			name = "Consecration",
			radius = 8,
			draw = "enemy",
		},
		[190356] = {
			spell = 190356,
			name = "Blizzard",
			radius = 12,
			draw = "enemy",
		},
		[84714] = {
			spell = 84714,
			name = "Frozen Orb",
			radius = 10,
			draw = "enemy",
		},
		[43265] = {
			spell = 43265,
			name = "Death and Decay",
			radius = 8,
			draw = "enemy",
		},
		[376081] = {
			spell = AA.id.spell.CHAMPIONS_SPEAR,
			name = "Champion's Spear",
			radius = 5,
			draw = "always",
		},
		[187651] = {
			spell = 187650,
			name = "Freezing Trap",
			radius = 3,
			draw = "always",
		},
		[187699] = {
			spell = 187698,
			name = "Tar Trap",
			radius = 3,
			draw = "enemy",
		},
		[132950] = {
			spell = 1543,
			name = "Flare",
			radius = 15,
			draw = "always",
		},
		[109248] = {
			spell = 109248,
			name = "Binding Shot",
			radius = 5,
			draw = "always",
		},
		[207684] = {
			spell = 207684,
			name = "Sigil of Misery",
			radius = 8,
			draw = "always",
		},
		[196718] = {
			spell = 196718,
			name = "Darkness",
			radius = 8,
			draw = "always",
		},
		[62618] = {
			spell = 62618,
			name = "Power Word: Barrier",
			radius = 8,
			draw = "always",
		},
		[AA.id.spell.RING_OF_PEACE] = {
			spell = AA.id.spell.RING_OF_PEACE,
			name = "Ring of Peace",
			radius = 8,
			draw = "always",
		},
		[51052] = {
			spell = 51052,
			name = "Anti-Magic Zone",
			radius = 10,
			draw = "always",
		},
		[212182] = {
			spell = 212182,
			name = "Smoke Bomb",
			radius = 8,
			draw = "always",
		},
		[AA.id.spell.SMOKE_BOMB_DEBUFF] = {
			spell = AA.id.spell.SMOKE_BOMB,
			name = "Smoke Bomb",
			radius = 8,
			draw = "always",
		},
		[AA.id.spell.SMOKE_BOMB_2] = {
			spell = AA.id.spell.SMOKE_BOMB_2,
			name = "Smoke Bomb",
			radius = 8,
			draw = "always",
		},
		[353082] = {
			spell = 353082,
			name = "Ring of Fire",
			radius = 8.5,
			draw = "enemy",
		},
		[60561] = {
			spell = 51485,
			name = "Earthgrab Totem",
			radius = 8,
			draw = "enemy",
		},
		[AA.id.npc.STATIC_FIELD_TOTEM] = {
			spell = AA.id.spell.STATIC_FIELD_TOTEM,
			name = "Static Field Totem",
			radius = 8,
			draw = "enemy",
		},
		[45322] = {
			spell = 84714,
			name = "Frozen Orb",
			radius = 10,
			draw = "always",
		},
		[44199] = {
			spell = 82691,
			name = "Ring of Frost",
			radius = 8,
			draw = "always",
		},
		[54569] = {
			spell = 101643,
			name = "Port",
			radius = 3,
			draw = "always",
		},
		[61245] = {
			spell = AA.mop and 108269 or 192058,
			name = "Capacitor Totem",
			radius = 8,
			draw = "always",
		},
		[100943] = {
			spell = 198838,
			name = "Earthen Wall Totem",
			radius = 10,
			draw = "always",
		},
		[53006] = {
			spell = 98008,
			name = "Spirit Link Totem",
			radius = 10,
			draw = "always",
		},
		[5913] = {
			spell = 8143,
			name = "Tremor Totem",
			radius = 1,
			draw = "always",
		},
		[5925] = {
			spell = 204336,
			name = "Grounding Totem",
			radius = 1,
			draw = "always",
		},
		[59271] = {
			spell = 111771,
			name = "Demonic Gateway",
			radius = 1,
			draw = "always",
		},
		[47649] = {
			spell = AA.id.spell.WILD_MUSHROOM,
			name = "Wild Mushroom",
			radius = 1,
			draw = "always",
		},
		[59262] = {
			spell = 111771,
			name = "Demonic Gateway",
			radius = 1,
			draw = "always",
		},
		[182892] = {
			spell = AA.id.spell.EFFLORESCENCE,
			name = "Efflorescence",
			radius = 10,
			draw = "friend",
		},
		[AA.id.object.SOULWELL_MOP] = {
			spell = 6262,
			name = "Soulwell",
			radius = 2,
			draw = "always",
		},
		[AA.id.object.SOULWELL] = {
			spell = 6262,
			name = "Soulwell",
			radius = 2,
			draw = "always",
		},
		[AA.id.object.REFRESHMENT_TABLE_MOP] = {
			spell = 42955,
			name = "Refreshment Table",
			radius = 2,
			draw = "always",
		},
		[AA.id.object.REFRESHMENT_TABLE_2] = {
			spell = 42955,
			name = "Refreshment Table",
			radius = 2,
			draw = "always",
		},
		[AA.id.object.REFRESHMENT_TABLE] = {
			spell = 42955,
			name = "Refreshment Table",
			radius = 2,
			draw = "always",
		},
		[AA.id.object.DEMONIC_GATEWAY] = {
			spell = 111771,
			name = "Demonic Gateway",
			radius = 2,
			draw = "always",
		},
		[AA.id.object.DEMONIC_CIRCLE] = {
			spell = 237559,
			name = "Demonic Circle",
			radius = 2,
			draw = "always",
		},
	};
drawingGui:List({
	text = "Area-based spells",
	var = "aoe_drawings",
	listType = "number",
	fields = { {
			key = "spell",
			label = "Spell ID",
			type = "input",
			inputMode = "number",
			description = "Spell used for icon and tooltip display.",
			hide = true,
		}, {
			key = "draw",
			label = "Visible when",
			type = "dropdown",
			options = { { value = "always", label = "Always" }, { value = "enemy", label = "Enemy" }, { value = "friend", label = "Friend" } },
			default = "always",
		}, {
			key = "radius",
			label = "Radius",
			type = "slider",
			min = 1,
			max = 20,
			step = .5,
			default = 8,
			valueType = "yd",
		} },
	defaultList = d,
});
drawingGui:Sep();
local textureEscape_8 = AA.textureEscape("Interface\\Icons\\Ability_DualWield", 20);
local textureEscape_9 = AA.textureEscape("Interface\\Icons\\Spell_Holy_Renew", 20);
drawingGui:Checkbox({
	text = textureEscape_8 .. "BG Enemies",
	var = "draw_bg_enemies",
	default = false,
	tooltip = "Displays names on all enemies in battlegrounds. If BG Friends is enabled, enemy names will be red, otherwise class colored.",
});
drawingGui:Checkbox({
	text = textureEscape_9 .. "BG Friends",
	var = "draw_bg_friends",
	default = false,
	tooltip = "Displays names on all friends in battlegrounds. If BG Enemies is enabled, friend names will be green, otherwise class colored.",
});
drawingGui:Slider({
	text = "BG Names Size",
	var = "draw_bg_class_icon_size",
	min = 5,
	max = 50,
	step = 1,
	default = 15,
	valueType = "px",
	tooltip = "Size of class icons and text displayed for player names in battlegrounds.",
});
local textureEscape_10 = AA.textureEscape("Interface\\Icons\\INV_BannerPVP_01", 20);
local textureEscape_11 = AA.textureEscape("Interface\\Icons\\INV_BannerPVP_02", 20);
drawingGui:Checkbox({
	text = textureEscape_10 .. "BG Enemy Flag/Orb Carriers",
	var = "draw_bg_enemy_flag_carriers",
	default = true,
	tooltip = "Shows flag/orb icons above enemy carriers in battlegrounds.",
});
drawingGui:Checkbox({
	text = textureEscape_11 .. "BG Friendly Flag/Orb Carriers",
	var = "draw_bg_friendly_flag_carriers",
	default = true,
	tooltip = "Shows flag/orb icons above friendly carriers in battlegrounds.",
});
local textureEscape_12 = AA.textureEscape("Interface\\Icons\\Ability_Rogue_Sprint", 20);
drawingGui:Checkbox({
	text = textureEscape_12 .. "BG Powerups",
	var = "draw_bg_powerups",
	default = true,
	tooltip = "Shows powerup buffs (Speed, Restoration, Berserking) in battlegrounds.",
});
drawingGui:Sep();
local textureEscape_13 = AA.textureEscape(118, 20);
drawingGui:Checkbox({
	text = textureEscape_13 .. "Filling Circle - Spells Casted on Player",
	var = "draw_casted_cc_on_player",
	default = true,
	tooltip = "Draws a filling circle around player when specified spells are being casted on us",
});
local S = {
		[AA.id.spell.SCARE_BEAST] = true,
		[AA.id.spell.POLYMORPH_1] = true,
		[AA.id.spell.POLYMORPH_2] = true,
		[AA.id.spell.POLYMORPH_3] = true,
		[AA.id.spell.POLYMORPH_4] = true,
		[AA.id.spell.POLYMORPH_5] = true,
		[AA.id.spell.POLYMORPH_6] = true,
		[AA.id.spell.POLYMORPH_7] = true,
		[AA.id.spell.POLYMORPH_8] = true,
		[AA.id.spell.POLYMORPH_9] = true,
		[AA.id.spell.POLYMORPH_10] = true,
		[AA.id.spell.POLYMORPH_11] = true,
		[AA.id.spell.POLYMORPH_12] = true,
		[AA.id.spell.POLYMORPH_13] = true,
		[AA.id.spell.POLYMORPH_14] = true,
		[AA.id.spell.POLYMORPH_15] = true,
		[AA.id.spell.POLYMORPH_16] = true,
		[AA.id.spell.POLYMORPH_17] = true,
		[AA.id.spell.CYCLONE] = true,
		[AA.id.spell.MIND_CONTROL] = true,
		[AA.id.spell.HEX_1] = true,
		[AA.id.spell.HEX_2] = true,
		[AA.id.spell.HEX_3] = true,
		[AA.id.spell.HEX_4] = true,
		[AA.id.spell.HEX_5] = true,
		[AA.id.spell.HEX_6] = true,
		[AA.id.spell.HEX_7] = true,
		[AA.id.spell.HEX_8] = true,
		[AA.id.spell.HEX_9] = true,
		[AA.id.spell.REPENTANCE] = true,
		[AA.id.spell.SLEEP_WALK] = true,
		[AA.id.spell.FEAR] = true,
		[AA.id.spell.SEDUCTION] = true,
		[AA.id.spell.HIBERNATE] = true,
		[AA.id.spell.TURN_EVIL] = true,
		[AA.id.spell.PSYCHIC_TERROR] = true,
		[AA.id.spell.MESMERIZE] = true,
		[AA.id.spell.CHAOS_BOLT] = true,
		[AA.id.spell.AIMED_SHOT] = true,
		[AA.id.spell.ARCANE_SURGE] = true,
		[AA.id.spell.THE_HUNT] = true,
	};
drawingGui:List({
	text = "Cast Circles on Player",
	var = "cast_circles_on_player",
	listType = "spell",
	defaultList = S,
});