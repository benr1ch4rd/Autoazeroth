-- PORTED TO AA -- aa/ported/utility/drawings/drawings_cast-circles.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_cast-circles.lua.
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
local font12 = AA.createFont(12, "OUTLINE");
local getSpellInfo = AA.dep.GetSpellInfo;
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_casted_cc_on_player then
		return;
	end;
	local getList = AA.GetList("cast_circles_on_player");
	AA.enemies.loop(function(unit)
		local castID = unit.castID;
		if not castID then
			return;
		end;
		local s = getList and getList[castID];
		if not s then
			return;
		end;
		local castTarget = unit.castTarget;
		if not castTarget or not castTarget.isUnit(AA.player) then
			return;
		end;
		local castRemains = unit.castTimeComplete + unit.castRemains;
		local castTimeComplete = unit.castTimeComplete;
		local p, d, W = castTarget.position();
		local classColor = unit.classColor or { 255, 255, 255 };
		local M, a, J = classColor[1], classColor[2], classColor[3];
		local textureEscape = AA.textureEscape(castID, 40, "0:40");
		draw:SetColor(M, a, J, 200);
		draw:FillingCircle(p, d, W, 5, castTimeComplete, castRemains);
		draw:Text(textureEscape, font8, p, d, W - 5);
	end);
end);