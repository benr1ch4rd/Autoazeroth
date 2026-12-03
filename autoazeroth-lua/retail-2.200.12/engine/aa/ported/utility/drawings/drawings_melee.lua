-- PORTED TO AA -- aa/ported/utility/drawings/drawings_melee.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_melee.lua.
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
local player = AA.player;
local function H()
	if AA.player.class3 == AA.id.class.MONK then
		return true;
	end;
	if not AA.player.melee and not AA.player.tank then
		return false;
	end;
	if AA.player.class3 == AA.id.class.DRUID then
		local druidForm = AA.player.druidForm;
		return druidForm == "cat" or druidForm == "bear";
	end;
	return true;
end;
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_melee_range then
		return;
	end;
	if not H() then
		return;
	end;
	local R, C, i = player.position();
	local A, s, F = AA.hexToRgb(AA.colors.dk);
	if not A or not s or not F then
		return;
	end;
	draw:SetColor(225, 50, 50, 55);
	draw:FilledCircle(R, C, i, 6);
	draw:SetColor(225, 50, 50, 245);
	draw:Outline(R, C, i, 6);
end);