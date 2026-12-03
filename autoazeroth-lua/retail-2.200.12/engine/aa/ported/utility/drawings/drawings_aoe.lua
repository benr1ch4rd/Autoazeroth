-- PORTED TO AA -- aa/ported/utility/drawings/drawings_aoe.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_aoe.lua.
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
local D = tostring;
local font8 = AA.createFont(8, "OUTLINE");
local item = AA.Item({ AA.id.item.HEALTHSTONE, AA.id.item.DEMONIC_HEALTHSTONE, AA.id.item.BLOODSTONE });
local item_2 = AA.Item({ AA.id.item.CONJURED_MANA_BUN, AA.id.item.CONJURED_MANA_CAKE, AA.id.item.CONJURED_MANA_BUNS });
local b = {
		[AA.id.object.SOULWELL_MOP] = function()
			return item.count == 0;
		end,
		[AA.id.object.SOULWELL] = function()
			return item.count == 0;
		end,
		[AA.id.object.REFRESHMENT_TABLE_MOP] = function()
			return item_2.count == 0;
		end,
		[AA.id.object.REFRESHMENT_TABLE_2] = function()
			return item_2.count == 0;
		end,
		[AA.id.object.REFRESHMENT_TABLE] = function()
			return item_2.count == 0;
		end,
	};
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.aoe_drawings then
		return;
	end;
	local getList = AA.GetList("aoe_drawings");
	if not getList then
		return;
	end;
	local api = ((AA.triggers.plus(AA.dynamicObjects)).plus(AA.units)).plus(AA.objects);
	api.loop(function(unit)
		if unit.id == (AA.id.trigger.COLLAPSING_VOID or 447445) then
			return;
		end;
		local T_2 = getList[unit.id];
		if not T_2 then
			return;
		end;
		local f = b[unit.id];
		if f and not f() then
			return;
		end;
		local creator = unit.creator;
		local S;
		if creator then
			if creator.friend or AA.player.isUnit(creator) then
				S = true;
			elseif creator.enemy then
				S = false;
			end;
		end;
		if S == nil then
			S = unit.friend;
		end;
		if S == nil and unit.enemy == nil then
			S = false;
		else
			S = not (not S);
		end;
		if T_2.draw == "friend" and not S then
			return;
		end;
		if T_2.draw == "enemy" and S then
			return;
		end;
		if unit.id == 54569 then
			if not creator then
				creator = unit.creator;
			end;
			if AA.player.isUnit(creator) then
				return;
			end;
		end;
		if unit.id == AA.id.object.DEMONIC_CIRCLE then
			if not creator then
				creator = unit.creator;
			end;
			if AA.player.isUnit(creator) then
				return;
			end;
		end;
		if not AA.arena and unit.dist > 100 then
			return;
		end;
		local q, V, U = unit.position();
		local id = T_2.spell or T_2.id or unit.id;
		local textureEscape = AA.textureEscape(id, 30);
		if S then
			draw:SetColor(50, 225, 50, 55);
		else
			draw:SetColor(225, 50, 50, 55);
		end;
		local radius = T_2.radius or 8;
		draw:FilledCircle(q, V, U, radius);
		if S then
			draw:SetColor(50, 225, 50, 245);
		else
			draw:SetColor(225, 50, 50, 245);
		end;
		local d = T_2.name or D(unit.name or "");
		if d ~= "" then
			draw:Text(textureEscape .. (" " .. d), font8, q, V, U);
		else
			draw:Text(textureEscape, font8, q, V, U);
		end;
		if not creator then
			creator = unit.creator;
		end;
		local k, d_2, I;
		local classColor = creator and creator.classColor or unit.classColor;
		if classColor then
			k, d_2, I = classColor[1], classColor[2], classColor[3];
		else
			k, d_2, I = 255, 255, 255;
		end;
		draw:SetColor(k, d_2, I, 245);
		draw:Outline(q, V, U, radius);
	end);
end);