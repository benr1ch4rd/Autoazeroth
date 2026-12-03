-- PORTED TO AA -- aa/ported/utility/drawings/drawings_status.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_status.lua.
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
local format = string.format;
local font12 = AA.createFont(12, "OUTLINE");
local healer = AA.healer;
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_status_healer then
		return;
	end;
	if not AA.arena then
		return;
	end;
	if AA.player.healer then
		return;
	end;
	if not healer.exists then
		return;
	end;
	if healer.dead then
		return;
	end;
	local Z, P, a = AA.player.position();
	draw:SetColor(225, 50, 50, 245);
	if not healer.los then
		draw:Text("HEALER OUT OF LOS", font12, Z, P, a + 2);
	end;
	local W = 40;
	if healer.class3 == AA.id.class.PRIEST then
		W = 46;
	end;
	if healer.dist > W then
		draw:Text("HEALER OUT OF RANGE", font12, Z, P, a + 2);
	end;
	local ccRemains = healer.ccRemains;
	if ccRemains > 0 then
		local format = format("%.1f", ccRemains);
		draw:Text("HEALER IN CC - " .. format, font12, Z, P, a + 1);
	end;
end);