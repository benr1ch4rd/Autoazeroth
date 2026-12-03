-- PORTED TO AA -- aa/ported/utility/drawings/drawings_collapsing-void.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utility/drawings/drawings_collapsing-void.lua.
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
local collapsingVoid = AA.id.trigger.COLLAPSING_VOID or 447445;
local q_2 = { [AA.id.spell.VOID_BLAST] = true, [AA.id.spell.VOID_BLAST_2] = true };
local F = { [AA.id.spell.MIND_BLAST] = true };
local b = 8;
local p = 1;
local X = 3;
local L = 6;
local font8 = AA.createFont(8, "OUTLINE");
local min_3 = math.min;
local max_3 = math.max;
local format_2 = string.format;
local B = unpack;
local Q = select;
local j_2 = pairs;
local m_2 = GetTime;
local M = {};
local N = {};
local function r_2(trigger)
	local pointer = trigger.pointer;
	local s = M[pointer];
	if not s then
		s = { castCount = 0 };
		M[pointer] = s;
	end;
	s.castCount = s.castCount or 0;
	s.trigger = trigger;
	local guid = trigger.creator.guid;
	s.creatorGuid = guid;
	local F_2 = N[guid];
	if F_2 then
		s.startTime = F_2;
		s.castCount = 0;
		N[guid] = nil;
	end;
	if not s.startTime then
		s.startTime = m_2() - (trigger.uptime or 0);
	end;
	s.lastSeen = AA.time;
	return s;
end;
local function d(f)
	for S, s in j_2(M) do
		if not f[S] or AA.time - (s.lastSeen or 0) > 1 then
			M[S] = nil;
		end;
	end;
end;
AA.onEvent(function(f, S, unit, b_2)
	if S ~= "SPELL_CAST_SUCCESS" then
		return;
	end;
	local q = Q(12, B(f));
	if F[q] then
		local guid = unit.guid;
		local m2 = m_2();
		N[guid] = m2;
		for S_2, s in j_2(M) do
			if s.creatorGuid == guid then
				s.castCount = 0;
				s.startTime = m2;
			end;
		end;
	elseif q_2[q] then
		if unit.specID ~= AA.id.spec.DISCIPLINE then
			return;
		end;
		for f_2, Y in j_2(M) do
			if Y.creatorGuid == unit.guid then
				Y.castCount = (Y.castCount or 0) + 1;
			end;
		end;
	end;
end);
AA.Draw(function(draw)
	if not AA.enabled then
		return;
	end;
	if not ns.drawing_settings.draw_enabled then
		return;
	end;
	if not ns.drawing_settings.draw_collapsing_void then
		return;
	end;
	if AA.mop then
		return;
	end;
	local triggers = AA.triggers;
	local F_2 = {};
	triggers.loop(function(unit)
		if unit.id ~= collapsingVoid then
			return;
		end;
		if not AA.arena and unit.dist > 100 then
			return;
		end;
		local r2 = r_2(unit);
		local m2 = m_2();
		local max = max_3(0, m2 - (r2.startTime or m2));
		F_2[unit.pointer] = true;
		local j_3, M_2, N_2 = unit.position();
		local textureEscape = AA.textureEscape(collapsingVoid, 30);
		local T, o, k = AA.hexToRgb(AA.colors.priest);
		local min = min_3(r2.castCount or 0, X);
		local y = min * p;
		local W = b + y;
		local min_2 = min_3(max, W);
		local max_2 = max_3(W - max, 0);
		draw:SetColor(50, 50, 225, 55);
		if unit.creator and unit.creator.friend then
			draw:SetColor(50, 225, 50, 55);
		elseif unit.creator and unit.creator.enemy then
			draw:SetColor(225, 50, 50, 55);
		end;
		draw:FillingCircle(j_3, M_2, N_2, L, min_2, W);
		draw:SetColor(50, 50, 225, 245);
		if unit.creator and unit.creator.friend then
			draw:SetColor(50, 225, 50, 245);
		elseif unit.creator and unit.creator.enemy then
			draw:SetColor(225, 50, 50, 245);
		end;
		local format = format_2("%s Collapsing Void (%.1fs) VB:%d (+%ds)", textureEscape, max_2, r2.castCount or 0, y);
		draw:Text(format, font8, j_3, M_2, N_2);
		draw:SetColor(T, o, k, 245);
		draw:Outline(j_3, M_2, N_2, L);
	end);
	d(F_2);
end);