-- PORTED TO AA -- aa/ported/utility/drawings/drawings_bg-powerups.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_bg-powerups.lua.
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
local o = tostring;
local floor = math.floor;
local font10 = AA.createFont(10, "OUTLINE");
local g = 132958;
local e = 2825;
local j = 2983;
local b = {
		[179871] = j,
		[180146] = j,
		[180147] = j,
		[180384] = j,
		[179904] = g,
		[179906] = g,
		[206566] = g,
		[21067] = g,
		[2090] = g,
		[181044] = g,
		[21076] = g,
		[20901] = g,
		[179905] = e,
		[179907] = e,
		[206565] = e,
		[21077] = e,
		[22687] = e,
	};
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_bg_powerups then
		return;
	end;
	if AA.arena then
		return;
	end;
	if AA.instanceType2 ~= "pvp" then
		return;
	end;
	AA.objects.loop(function(unit)
		local g_2 = b[unit.id];
		if not g_2 then
			return;
		end;
		local e_2, j_2, s = unit.position();
		if not e_2 or not j_2 or not s then
			return;
		end;
		draw:SetColor(255, 255, 255, 200);
		draw:Text(AA.textureEscape(g_2, 20, "0:0") .. (" " .. (o(unit.name) .. (" - " .. (floor(unit.dist) .. "m")))), font10, e_2, j_2, s);
	end);
end);