-- PORTED TO AA -- aa/ported/utility/drawings/drawings_bg-enemies.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_bg-enemies.lua.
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

local unlocker, AA, ns = ...;
local x = tostring;
local floor = math.floor;
local function D()
	local drawBgClassIconSize = ns.drawing_settings.draw_bg_class_icon_size or 15;
	local floor_2 = math.floor((drawBgClassIconSize * 8) / 15);
	return AA.createFont(floor_2, "OUTLINE");
end;
local function m_2(O, l, x_2)
	l = l or 20;
	x_2 = x_2 or "0:15";
	local i = AA.specToIcon[O];
	if not i then
		return "";
	end;
	return AA.textureEscape(i, l, x_2);
end;
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if AA.arena then
		return;
	end;
	if AA.instanceType2 ~= "pvp" then
		return;
	end;
	if ns.drawing_settings.draw_bg_enemies then
		AA.enemies.loop(function(unit)
			if unit.dead then
				return;
			end;
			if not unit.class2 then
				return;
			end;
			local m2 = m_2(unit.specID, ns.drawing_settings.draw_bg_class_icon_size or 15, "0:0");
			local c, W, w;
			if ns.drawing_settings.draw_bg_friends then
				c, W, w = 255, 50, 50;
			else
				local classColor = unit.classColor;
				if not classColor then
					return;
				end;
				c, W, w = classColor[1], classColor[2], classColor[3];
			end;
			local k, b, T = unit.position();
			if not k or not b or not T then
				return;
			end;
			draw:SetColor(c, W, w, 245);
			draw:Text(m2 .. (" " .. (x(unit.name) .. (" - " .. (floor(unit.dist) .. "m")))), D(), k, b, T);
		end);
	end;
	if ns.drawing_settings.draw_bg_friends then
		AA.group.loop(function(unit)
			if unit.dead then
				return;
			end;
			if not unit.class2 then
				return;
			end;
			local m2 = m_2(unit.specID, ns.drawing_settings.draw_bg_class_icon_size or 15, "0:0");
			local c, W, w;
			if ns.drawing_settings.draw_bg_enemies then
				c, W, w = 50, 255, 50;
			else
				local classColor = unit.classColor;
				if not classColor then
					return;
				end;
				c, W, w = classColor[1], classColor[2], classColor[3];
			end;
			local k, b, T = unit.position();
			if not k or not b or not T then
				return;
			end;
			draw:SetColor(c, W, w, 245);
			draw:Text(m2 .. (" " .. (x(unit.name) .. (" - " .. (floor(unit.dist) .. "m")))), D(), k, b, T);
		end);
	end;
	if ns.drawing_settings.draw_bg_enemy_flag_carriers and #AA.fgroup <= 15 then
		AA.enemies.loop(function(unit)
			if unit.dead then
				return;
			end;
			local carryingFlag = unit.carryingFlag;
			if not carryingFlag then
				return;
			end;
			local i, m, I = unit.position();
			if not i or not m or not I then
				return;
			end;
			local textureEscape = AA.textureEscape(carryingFlag, 40, "0:90");
			draw:Text(textureEscape, D(), i, m, I);
		end);
	end;
	if ns.drawing_settings.draw_bg_friendly_flag_carriers and #AA.fgroup <= 15 then
		AA.group.loop(function(unit)
			if unit.dead then
				return;
			end;
			local carryingFlag = unit.carryingFlag;
			if not carryingFlag then
				return;
			end;
			local i, m, I = unit.position();
			if not i or not m or not I then
				return;
			end;
			local textureEscape = AA.textureEscape(carryingFlag, 40, "0:90");
			draw:Text(textureEscape, D(), i, m, I);
		end);
	end;
end);