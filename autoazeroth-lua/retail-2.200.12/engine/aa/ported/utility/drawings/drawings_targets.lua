-- PORTED TO AA -- aa/ported/utility/drawings/drawings_targets.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_targets.lua.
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
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_circle_best_enemy_melee_target then
		return;
	end;
	if not AA.player.melee and not AA.player.tank then
		return;
	end;
	if not AA.bestEnemyMeleeTarget then
		return;
	end;
	if not AA.bestEnemyMeleeTarget.class2 then
		return;
	end;
	local q, w, u = AA.bestEnemyMeleeTarget.position();
	local classColor = AA.bestEnemyMeleeTarget.classColor;
	if not classColor then
		return;
	end;
	local G, g, a = classColor[1], classColor[2], classColor[3];
	draw:SetColor(0, 0, 225, 55);
	draw:FilledCircle(q, w, u, 2);
	draw:SetColor(G, g, a, 245);
	draw:Outline(q, w, u, 2);
end);
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_circle_best_enemy_target then
		return;
	end;
	if not AA.bestEnemyTarget then
		return;
	end;
	if not AA.bestEnemyTarget.class2 then
		return;
	end;
	local q, w, u = AA.bestEnemyTarget.position();
	local classColor = AA.bestEnemyTarget.classColor;
	if not classColor then
		return;
	end;
	local G, g, a = classColor[1], classColor[2], classColor[3];
	draw:SetColor(225, 50, 50, 55);
	draw:FilledCircle(q, w, u, 2);
	draw:SetColor(G, g, a, 245);
	draw:Outline(q, w, u, 2);
end);
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_path_best_enemy_target then
		return;
	end;
	if not AA.bestEnemyTarget then
		return;
	end;
	if not AA.player then
		return;
	end;
	local q, w, u = AA.player.position();
	local c, G, g = AA.bestEnemyTarget.position();
	draw:SetColor(225, 50, 50, 245);
	draw:SetWidth(3);
	draw:Line(q, w, u, c, G, g, AA.player.range());
end);
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_circle_best_friend_target then
		return;
	end;
	if not AA.player.healer then
		return;
	end;
	if not AA.bestHealingTarget then
		return;
	end;
	if not AA.bestHealingTarget.class2 then
		return;
	end;
	local q, w, u = AA.bestHealingTarget.position();
	local classColor = AA.bestHealingTarget.classColor;
	if not classColor then
		return;
	end;
	local G, g, a = classColor[1], classColor[2], classColor[3];
	draw:SetColor(50, 225, 50, 55);
	draw:FilledCircle(q, w, u, 2);
	draw:SetColor(G, g, a, 245);
	draw:Outline(q, w, u, 2);
end);
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_path_best_friend_target then
		return;
	end;
	if not AA.player.healer then
		return;
	end;
	if AA.arena then
		AA.fgroup.loop(function(unit)
			if unit.guid == AA.player.guid then
				return;
			end;
			local q, w, u = AA.player.position();
			local c, G, g = unit.position();
			if not unit.class2 then
				return;
			end;
			local classColor = unit.classColor;
			local m, z, C;
			if classColor then
				m, z, C = classColor[1], classColor[2], classColor[3];
			else
				m, z, C = 50, 225, 50;
			end;
			if not unit.los then
				m, z, C = m * .5, z * .5, C * .5;
			end;
			draw:SetColor(m, z, C, 245);
			draw:SetWidth(3);
			draw:Line(q, w, u, c, G, g, AA.player.range());
		end);
	end;
	if not AA.arena then
		local bht = AA.bht;
		if not bht or not bht.exists then
			return;
		end;
		if AA.player.isUnit(bht) then
			return;
		end;
		if not bht.class2 then
			return;
		end;
		local q, w, u = AA.player.position();
		local c, G, g = bht.position();
		local classColor = bht.classColor;
		local m, z, C;
		if classColor then
			m, z, C = classColor[1], classColor[2], classColor[3];
		else
			m, z, C = 50, 225, 50;
		end;
		if not bht.los then
			m, z, C = m * .5, z * .5, C * .5;
		end;
		draw:SetColor(m, z, C, 245);
		draw:SetWidth(3);
		draw:Line(q, w, u, c, G, g, AA.player.range());
	end;
end);
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_circle_healer then
		return;
	end;
	if AA.player.healer then
		return;
	end;
	if not AA.healer then
		return;
	end;
	if not AA.healer.class2 then
		return;
	end;
	if AA.player.healer then
		return;
	end;
	local q, w, u = AA.healer.position();
	local classColor = AA.healer.classColor;
	if not classColor then
		return;
	end;
	local G, g, a = classColor[1], classColor[2], classColor[3];
	draw:SetColor(50, 225, 50, 55);
	draw:FilledCircle(q, w, u, 2);
	draw:SetColor(G, g, a, 245);
	draw:Outline(q, w, u, 2);
end);
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_path_healer then
		return;
	end;
	if not AA.healer then
		return;
	end;
	if not AA.healer.class2 then
		return;
	end;
	local q, w, u = AA.player.position();
	local c, G, g = AA.healer.position();
	local classColor = AA.healer.classColor;
	local m, z, C;
	if classColor then
		m, z, C = classColor[1], classColor[2], classColor[3];
	else
		m, z, C = 50, 225, 50;
	end;
	if not AA.healer.los then
		m, z, C = m * .5, z * .5, C * .5;
	end;
	draw:SetColor(m, z, C, 245);
	draw:SetWidth(3);
	draw:Line(q, w, u, c, G, g, AA.player.range());
end);