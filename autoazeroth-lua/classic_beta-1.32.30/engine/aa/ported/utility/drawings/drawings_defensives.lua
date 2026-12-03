-- PORTED TO AA -- aa/ported/utility/drawings/drawings_defensives.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_defensives.lua.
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
local font8 = AA.createFont(8, "OUTLINE");
AA.Draw(function(w)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_defensives then
		return;
	end;
	AA.enemies.loop(function(unit)
		if not unit.player then
			return;
		end;
		if not AA.arena and unit.dist > AA.player.range() then
			return;
		end;
		if not unit.combat then
			return;
		end;
		local defensives = unit.defensives();
		if defensives.total == 0 then
			return;
		end;
		local B = defensives.bestSpellIds[1] or defensives.spellIds[1];
		if not B then
			return;
		end;
		local J, h, C = unit.position();
		local textureEscape = AA.textureEscape(B, 40, "0:50");
		if not textureEscape then
			return;
		end;
		w:Text(textureEscape, font8, J, h, C);
	end);
	AA.group.loop(function(unit)
		if not AA.arena and unit.dist > AA.player.range() then
			return;
		end;
		if not unit.combat then
			return;
		end;
		local defensives = unit.defensives();
		if defensives.total == 0 then
			return;
		end;
		local B = defensives.bestSpellIds[1] or defensives.spellIds[1];
		if not B then
			return;
		end;
		local J, h, C = unit.position();
		local textureEscape = AA.textureEscape(B, 40, "0:50");
		if not textureEscape then
			return;
		end;
		w:Text(textureEscape, font8, J, h, C);
	end);
end);