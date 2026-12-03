-- PORTED TO AA -- aa/ported/utility/drawings/drawings_port.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_port.lua.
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
local z = tostring;
local font8 = AA.createFont(8, "OUTLINE");
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_port then
		return;
	end;
	local class3 = AA.player.class3;
	local warlock = class3 == AA.id.class.WARLOCK;
	if class3 ~= AA.id.class.WARLOCK and class3 ~= AA.id.class.MONK then
		return;
	end;
	local units = warlock and AA.objects or AA.units;
	local demonicCircle = warlock and AA.id.object.DEMONIC_CIRCLE or 54569;
	local transcendence = warlock and 48020 or AA.id.spell.TRANSCENDENCE;
	local monk = warlock and AA.colors.warlock or AA.colors.monk;
	units.loop(function(unit)
		if unit.id ~= demonicCircle then
			return;
		end;
		local isUnit = unit.creator and unit.creator.isUnit(AA.player);
		if not isUnit then
			return;
		end;
		if not AA.arena and unit.dist > 100 then
			return;
		end;
		local j = unit.distLiteral > 40;
		local P, g, w = unit.position();
		local textureEscape = AA.textureEscape(transcendence, 30);
		local M, O, m = AA.hexToRgb(monk);
		if not M or not O or not m then
			return;
		end;
		if j then
			draw:SetColor(100, 100, 100, 55);
		else
			draw:SetColor(M, O, m, 55);
		end;
		draw:FilledCircle(P, g, w, 2);
		if j then
			draw:SetColor(100, 100, 100, 245);
		else
			draw:SetColor(M, O, m, 245);
		end;
		draw:Text(textureEscape .. (" " .. z(unit.name)), font8, P, g, w);
		if j and ns.drawing_settings.draw_port_range then
			draw:SetColor(M, O, m, 245);
			draw:Circle(P, g, w, 40);
		else
			draw:SetColor(M, O, m, 245);
		end;
		draw:Outline(P, g, w, 2);
	end);
end);