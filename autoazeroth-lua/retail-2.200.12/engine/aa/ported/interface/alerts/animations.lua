-- PORTED TO AA -- aa/ported/interface/alerts/animations.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/alerts/animations.lua.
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

local unlocker, AA = ...;
local v2 = function(v7, v8, v9)
	return v7 + ((v8 - v7) * v9);
end;
AA['lerp'] = v2;
AA.cubicBezier = function(v10, v11, v12, v13, v14)
	local v15;
	local v16;
	local v17;
	local v18;
	local v19;
	local v20;
v15 = v2(v11, v12, v10);
			v16 = v2(v12, v13, v10);
			
v17 = v2(v13, v14, v10);
			v18 = v2(v15, v16, v10);
			
v19 = v2(v16, v17, v10);
			v20 = v2(v18, v19, v10);
			
return v20

end;
AA['rgbColors'] = {blue={0.7058823529411765,0.7058823529411765,1},red={1,0.23529411764705882,0.23529411764705882},gray={0.29411764705882354,0.29411764705882354,0.29411764705882354},yellow={1,0.9215686274509803,0.09803921568627451},green={0.11764705882352941,0.9019607843137255,0.23529411764705882}};
AA.colored = function(v21, v22)
	return v22 .. v21 .. "|r";
end;
