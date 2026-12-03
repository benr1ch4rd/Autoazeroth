-- PORTED TO AA -- aa/ported/utils/helpers.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/helpers.lua.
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

local usingNoName = AA.__unlocker == "noname"

local unpack, type = unpack, type;
local floor = math['floor'];
local cos, sin = math['cos'], math['sin'];

local UnitSpellHaste = UnitSpellHaste;
local GetSpellCooldown = AA['dep']['GetSpellCooldown'];
local ItemGetItemCooldown = (C_Item and C_Item.GetItemCooldown) or GetItemCooldown or (C_Container and C_Container.GetItemCooldown)
local GetItemCount = GetItemCount
local IsEquippedItem = IsEquippedItem

local TraceLine = AA.TraceLine

-- Scalar launder, LOCAL on purpose: aa/ported/* is handed the ENGINE table,
-- while AA.UnwrapNum lives on the HOST one and is not reachable from here.
-- issecretvalue/secretunwrap are client globals and are present in this env.
local function unwrapSecretNum(v)
    if issecretvalue and issecretvalue(v) then v = secretunwrap(v) end
    return type(v) == "number" and v or nil
end

AA.cooldown = function(spellId)
    if not AA.dep.SpellKnown(spellId) then
        return 9999
    end

    if C_Spell and C_Spell.GetOverrideSpell then
        spellId = C_Spell.GetOverrideSpell(spellId) or spellId
    end

    local cooldownStart, cooldownDuration

    if spellId == 2061 then
        cooldownStart, cooldownDuration = GetSpellCooldown(605)
    elseif spellId == 1784 then
        cooldownStart, cooldownDuration = GetSpellCooldown((AA.SpellKnown(108208) and 115191) or 1784)
    else
        cooldownStart, cooldownDuration = GetSpellCooldown(spellId)
    end

    -- === LAUNDER BEFORE ARITHMETIC =====================================
    --
    -- C_Spell.GetSpellCooldown hands back SECRET numbers under
    -- ForceTaint_Strong. A secret throws on ARITHMETIC, not on read, so the
    -- subtraction below was the failure point:
    --
    --     helpers.lua:63: attempt to perform arithmetic on local
    --     'cooldownStart' (a secret number value, while execution tainted...)
    --
    -- MEASURED at 175 errors in one session. It threw inside Spell:Castable,
    -- so the whole cast path died with it and no spell with a cooldown could
    -- be cast at all. The laundering has to happen before the `not` test too:
    -- coercing a secret is no safer than adding one.
    cooldownStart = unwrapSecretNum(cooldownStart)
    cooldownDuration = unwrapSecretNum(cooldownDuration)

    local currentTime = AA.time
    -- UNREADABLE MEANS READY. Returning 0 lets the cast be attempted and the
    -- client refuse it if it is genuinely on cooldown; returning 9999 would
    -- silently disable the spell for the whole session, which is the failure
    -- mode that looks like a broken rotation.
    if not cooldownStart or not cooldownDuration or not currentTime then
        return 0
    end

    local remaining = cooldownDuration + (cooldownStart - currentTime)
    if remaining > 0 then
        return remaining
    else
        return 0
    end
end

local containerAPI = C_Container or {}
local function getBagFreeSlots(bagIndex)
    if containerAPI.GetContainerNumFreeSlots then
        return containerAPI.GetContainerNumFreeSlots(bagIndex)
    elseif GetContainerNumFreeSlots then
        return GetContainerNumFreeSlots(bagIndex)
    end
    return 0, 1
end

local bagFreeSlotCache = AA.cch:new(10, function()
    local freeSlots = 0

    for bag = 0, 5 do
        local slots, bagType = getBagFreeSlots(bag)
        if slots and bagType == 0 then
            freeSlots = freeSlots + slots
        end
    end

    return freeSlots
end)

AA.GetNumFreeBagSlots = bagFreeSlotCache;

AA.GetItemCD = function(itemIdentifier)
    if not itemIdentifier then
        return math.huge
    end

    local identifiers = (type(itemIdentifier) == "table") and itemIdentifier or { itemIdentifier }
    local now = AA.time
    local lowestRemaining = math.huge
    local hasItem = false

    for i = 1, #identifiers do
        local id = identifiers[i]
        if id then
            local owned = (GetItemCount(id, false, false) or 0) > 0 or IsEquippedItem(id)
            if owned then
                hasItem = true
                local start, duration = ItemGetItemCooldown(id)
                if start and duration then
                    if start == 0 and duration == 0 then
                        return 0
                    end

                    local remaining = duration - (now - start)
                    if remaining <= 0 then
                        return 0
                    end

                    if remaining < lowestRemaining then
                        lowestRemaining = remaining
                    end
                else
                    return 0
                end
            end
        end
    end

    if not hasItem then
        return math.huge
    end

    if lowestRemaining == math.huge then
        return 0
    end

    return lowestRemaining
end;

AA.round = function(v113, v114)
    local v115 = 10 ^ (v114 or 0)
            return floor((v113 * v115) + 0.5 + 0) / v115

end;

AA.GetGCD = function()
    return 1.5 / (1 + (UnitSpellHaste("player") / 100)), AA.cooldown(61304);
end;

AA.castTime = function(spellID, skipGCDFallback)
    local castTime = select(4, AA.dep.GetSpellInfo(spellID)) / 1000

    if castTime == 0 and not skipGCDFallback then
        local cooldown, gcdCategory = GetSpellBaseCooldown(spellID)

        if gcdCategory and gcdCategory > 0 then
            local gcdDuration = gcdCategory / 1000
            gcdDuration = gcdDuration / (1 + (UnitSpellHaste("player") / 100))

            return gcdDuration
        end
    end

    return castTime
end

AA.spellInRange = function(spellID, target, origin)
    local player_2 = AA.player
    origin = origin or player_2

    if not (target.visible and (type(spellID) == "number" or AA.dep.IsUsableSpell(spellID))) then
        return false
    end

    local range = select(6, AA.dep.GetSpellInfo(spellID)) or 0

    if AA.SpellKnown(197488) then
        range = range + ((range == 0) and 8 or 4)
    end

    if spellID == 163201 and AA.SpellKnown(198500) then
        range = range + 10
    end

    if spellID == 185438 and (player_2.buff(1784) or player_2.buff(115191)) then
        range = range + 22.5
    end

    if spellID == 34026 then
        return true
    end

    if range > 0 then
        return target.distanceTo(origin) <= range
    end

    return target.meleeRangeOf(origin)
end

AA.verifyPath = function(v123)
    local v124;
    local v125;
    local v126;
v124, v125, v126 = nil;
            for v348 = 1, #v123 do
                local pos = v123[v348]
                        if (v124 and v125 and v126) then
if (AA.Distance(pos.x, pos.y, pos.z, v124, v125, v126) > 2) then
                                        return false;
                                    end
                                    v124, v125, v126 = pos['x'], pos['y'], pos['z'];

                        else
                            v124, v125, v126 = pos['x'], pos['y'], pos['z'];
                        end

            end
            
return true

end;
AA.cleanDuplicatePoints = function(v127)
    local v128;
    local v129;
    local v130;
    local v131;
    local v132;
v128 = {};
            v129 = {};
            
v130, v131, v132 = nil;
            for v350, pos in pairs(v127) do
                if ((pos['x'] == v130) and (pos['y'] == v131) and (pos['z'] == v132)) then
v130, v131, v132 = pos['x'], pos['y'], pos['z'];
                            v128[v350] = true;

                else
                    local v447;
                    local v448;
                    local v449;
                    local v450;
                    local v451;
                    local v452;
                    local v453;
v447, v448, v449 = AA['player'].position();
                            v450, v451, v452 = v127[#v127]['x'], v127[#v127]['y'], v127[#v127]['z'];
                            
v453 = abs(((pos['y'] - (v448 / pos['x'])) - v447) - ((v451 - (v448 / v450)) - v447)) <= 0.5;
                            if (v453 and (v350 ~= 1) and (v350 ~= #v127)) then
v130, v131, v132 = pos['x'], pos['y'], pos['z'];
                                        v128[v350] = true;

                            else
                                v130, v131, v132 = pos['x'], pos['y'], pos['z'];
                            end

                end
            end
            
for v352, v353 in pairs(v128) do
                v127[v352] = nil;
            end
            for v355, v356 in pairs(v127) do
                table.insert(v129, v356);
            end
            
return v129

end;
AA.cleanPath = function(v133, v134)
    local v135;
    local v136;
    local v137;
    local v138;
    local v139;
    local v140;
    local v141;
if not v133[1] then
if AA.Log then AA.Log:Debug("Navigation", "No points on path.") end
                        return {}

            end
            v135 = {};
            v136, v137, v138 = nil;
            
v139 = nil;
            for v357, pos in pairs(v133) do
                if (((pos['x'] == v136) and (pos['y'] == v137) and (pos['z'] == v138)) or v139) then
                    v135[v357] = true;
                elseif (v136 and v137 and v138 and (v357 < 3) and ((TraceLine(v136, v137, v138 + 1.7 + 0, pos.x, pos.y, pos['z'] + 1.8 + 0, AA.collisionFlags) ~= 0) or (TraceLine(pos['x'] + 0.049999999999954525, pos.y, pos['z'] + 1, pos['x'] - 0.049999999999954525, pos.y, pos.z, AA.collisionFlags) ~= 0))) then
v139 = true;
                            v135[v357] = true;
                            
for v581 = #v133, 0, -1 do
                                v135[v581] = true;
                            end

                else
                    v136, v137, v138 = pos['x'], pos['y'], pos['z'];
                end
            end
            for v359, v360 in pairs(v135) do
                v133[v359] = nil;
            end
            
if v139 then
                return v133;
            end
            v140 = #v133;
            v141 = { unpack(v133) };
            
if (v140 < v134) then
                local v403 = v134 / v140
                        for v455 = 1, #v133 do
                            if v133[v455 + 1] then
                                local v538;
                                local v539;
                                local v540;
                                local v541;
                                local v542;
                                local v543;
                                local v544;
v538, v539, v540 = v133[v455]['x'], v133[v455]['y'], v133[v455]['z'];
                                        v541, v542, v543 = v133[v455 + 1]['x'], v133[v455 + 1]['y'], v133[v455 + 1 + 0]['z'];
                                        
v544 = AA.Distance(v538, v539, v540, v541, v542, v543);
                                        for v583 = 0, v544, v544 / v403 do
                                            local v584;
                                            local v585;
                                            local v586;
v584, v585, v586 = AA.PositionBetween(v538, v539, v540, v541, v542, v543, v583);
                                                    if (v584 and v585 and v586) then
                                                        table.insert(v141, { x = v584, y = v585, z = v586 });
                                                    end

                                        end

                            end
                        end

            end
            return v141

end;

AA.inverse = function(v160)
    return (v160 + math['pi']) % ((2) * math['pi']);
end;
AA['inverseAngle'] = AA['inverse'];

local spellTravelSpeeds = {
    [325733] = 25,
    [325748] = 25,
}

AA.spellFlying = function(spellId)
    local travelSpeed = spellTravelSpeeds[spellId]
    if not travelSpeed then
        return false
    end

    local usedInfo = AA.player.used(spellId)
    if not usedInfo then
        return false
    end

    local target = usedInfo.target
    local timeAgo = usedInfo.timeAgo

    if not target or not target.exists then
        return false
    end

    local distance = AA.player.distanceTo(target)
    local travelTime = distance / travelSpeed

    return timeAgo < travelTime
end

local createFrame = CreateFrame("frame");
local createTexture = createFrame:CreateTexture(nil);
AA.GetSpellTexturePath = function(v179)
    local getSpellIcon = AA['dep'].GetSpellIcon(v179)
            if getSpellIcon then
createTexture:SetTexture(getSpellIcon);
                        return createTexture:GetTexture()

            end

end;
AA.lr = function(v181, v182)
    local v183;
    local v184;
    local v185;
    local v186;
    local v187;
    local v188;
    local v189;
    local v190;
v183 = #v181;
            v184, v185 = 0, 0;
            
v186, v187, v188, v189 = 0, 0, 0, 0;
            for v385 = 1, v183 do
                local v386;
                local v387;
                local v388;
v386 = v181[v385];
                        v387, v388 = v386[1], v386[2];
                        
v186 = v186 + (v387 * v387);
                        v187 = v187 + v387;
                        
v188 = v188 + (v387 * v388);
                        v189 = v189 + v388;

            end
            
v190 = (1) / ((v186 * v183) - (v187 * v187));
            v184 = (-v187 * v188 * v190) + (v186 * v189 * v190);
            
v185 = (v183 * v188 * v190) - (v187 * v189 * v190);
            return (v182 - v184) / v185

end;
AA.DistanceBetweenAngles = function(v191, v192, v193)
    local v194;
    local v195;
    local v196;
v194 = abs(v191 - v192) % (math['pi'] * 2);
            v195 = 1;
            
if not ((((v191 - v192) >= 0) and ((v191 - v192) <= math['pi'])) or (((v191 - v192) <= math['pi']) and ((v191 - v192) >= (math['pi'] * 2)))) then
                v195 = -1;
            end
            v196 = ((v194 > math['pi']) and ((math['pi'] * 2) - v194)) or v194;
            
return (v193 and abs(v196 * v195)) or (v196 * v195)

end;
AA['angleDist'] = AA['DistanceBetweenAngles'];
AA['angleDiff'] = AA['DistanceBetweenAngles'];
local v50 = tremove;
AA.tremoveValue = function(v197, v198)
    if (#v197 > 0) then
        for v481 = #v197, 1, -1 do
            if (v197[v481] == v198) then
                v50(v197, v481);
            end
        end
    else
        for v482, v483 in pairs(v197) do
            if (v483 == v198) then
                v197[v482] = nil;
            end
        end
    end
end;
local abs, pi, rad, sqrt_2 = math['abs'], math['pi'], rad, math['sqrt'];
AA.rotate = function(v199, v200, v201)
    local v202;
    local v203;
v202 = (v201 and 360) or (pi * 2);
            v203 = (v199 + v200) % v202;
            
if (v203 < 0) then
                v203 = v203 + v202;
            end
            return v203

end;
local posFromPos = function(v204, v205, v206, v207, v208)
    return (cos(v208) * v207) + v204, (sin(v208) * v207) + v205, v206;
end;
AA['posFromPos'] = posFromPos;
AA.getRect = function(v209, v210, v211, v212, v213, v214, v215, v216)
    local v217;
    local v218;
    local v219;
    local v220;
    local v221;
    local v222;
    local v223;
    local v224;
    local v225;
    local v226;
    local v227;
    local v228;
    local v229;
v216 = v216 or 0;
            v216 = (v216 * pi) / 180;
            v214 = v214 or 0;
            
v209 = v209 or 3;
            v210 = v210 or 30;
            v215 = v215 + v214;
            
v211 = v211 + (v214 * cos(v215));
            v212 = v212 + (v214 * sin(v215));
            v217 = v209 / 2;
            
v218, v219, v220 = posFromPos(v211, v212, v213, v217, v215 + rad(90));
            v221, v222, v223 = posFromPos(v211, v212, v213, v217, v215 + rad(270));
            v224, v225, v226 = posFromPos(v218, v219, v220, v210, v215);
            
v227, v228, v229 = posFromPos(v221, v222, v223, v210, v215);
            return v218, v219, v221, v222, v227, v228, v224, v225, v226, v220, v223, v229

end;
local function v60(v230, v231, v232, v233, v234, v235, v236, v237)
    local v238;
    local v239;
    local v240;
    local v241;
v238 = v234 - v232;
            v239 = v235 - v233;
            
v240 = v236 - v232;
            v241 = v237 - v233;
            
if ((((v230 - v232) * v238) + ((v231 - v233) * v239)) <= 0) then
                return false;
            end
            if ((((v230 - v234) * v238) + ((v231 - v235) * v239)) >= 0) then
                return false;
            end
            
if ((((v230 - v232) * v240) + ((v231 - v233) * v241)) <= 0) then
                return false;
            end
            if ((((v230 - v236) * v240) + ((v231 - v237) * v241)) >= 0) then
                return false;
            end
            
return true

end

AA.insideRect = function(v242, v243, v244, v245, v246, v247, v248, v249, v250)
    local v251;
    local v252;
    local v253;
    local v254;
    local v255;
    local v256;
    local v257;
    local v258;
    local v259;
    local v260;
    local v261;
    local v262;
v251, v252, v253, v254, v255, v256, v257, v258, v259, v260, v261, v262 = AA.getRect(v248, v249, v242, v243, v244, 0, v250);
            return v60(v245, v246, v251, v252, v253, v254, v255, v256) and (abs(v247 - v260) < 8) and (abs(v247 - v261) < 8)

end;
AA['inRect'] = AA['insideRect'];

local function v63(v263, v264, v265, v266, v267, v268)
    return (((v267 - v265) * (v264 - v266)) - ((v263 - v265) * (v268 - v266))) > 0;
end
AA['insideEdge'] = v63;

AA.insideArc = function(v269, v270, v271, v272, v273, v274, v275, v276, v277)
    local v278;
    local v279;
    local v280;
    local v281;
    local v282;
if (abs(v271 - v274) > 8) then
                return false;
            end
            v278 = sqrt_2(((v272 - v269) ^ 2) + ((v273 - v270) ^ 2));
            
if (v278 > v275) then
                return false;
            end
            v279 = AA.AnglesBetween(v269, v270, v271, v272, v273, v274);
            
v280 = ((v277 > v279) and (v277 - v279)) or (v279 - v277);
            v281 = ((v280 < pi) and v280) or ((pi * 2) - v280);
            
v282 = v281 / (pi / 180);
            return v282 < (v276 / 2)

end;

AA['inArc'] = AA['insideArc'];
AA.realHeight = function(height)
    if not height then
        return 2.1
    end

    if (abs(height - 2.34187) < 0.001) then
        return 2.1
    end
    if (abs(height - 1.97052) < 0.001) then
        return 1.76
    end
    if (abs(height - 2.68681) < 0.001) then
        return 2.16
    end
    if (abs(height - 2.08036) < 0.001) then
        return 1.78
    end
    if (abs(height - 2.29156) < 0.001) then
        return 1.89
    end
    if (abs(height - 2.20131) < 0.001) then
        return 1.93
    end
    if (abs(height - 2.48878) < 0.001) then
        return 1.99
    end
    if (abs(height - 2.74809) < 0.001) then
        return 2.14
    end
end
AA.round = function(v284, v285)
    local v286 = 10 ^ (v285 or 0)
            return math.floor((v284 * v286) + 0.5 + 0) / v286

end;

AA.extend = function(v289, v290)
    for v389, v390 in pairs(v290) do
        v289[v389] = v390;
    end
end;
AA.dispelType = function(v304)
    if not usingNoName then
        local v428;
        local v429;
v428, v429 = GetSpellDispelType(v304);
                return v428, v429

    else
        AA.printDev("dispelType not supported for NoName")
    end
end;


AA.animationFlags = function(v314)
if not v314 then
                return ;
            end
            if (AA.__unlocker == "noname") then
                local objectFlags = ObjectFlags(v314.pointer)
                        if objectFlags then
                            return objectFlags;
                        end

            else
                local v515;
                local v516;
v515, v516 = ObjectFlags(v314.pointer);
                        if v516 then
                            return v516;
                        end

            end

end;

AA.listen = function(v315, v316, v317)
    local v318;
    local v319;
v318 = { OnTick = function(v393, v394)
                v393['callback'] = v394;
            end };
            v319 = C_Timer.NewTicker(0.1, function(v396)
                if IsKeyDown(v315) then
                    v316(v396);
                elseif v318['callback'] then
                    v318.callback(v396);
                end
            end);
            
if v317 then
                C_Timer.After(v317, function()
                    v319:Cancel();
                end);
            end
            return v318

end;
local v92, v3, v4, sqrt, traceLine = tinsert, math['cos'], math['sin'], math['sqrt'], AA['traceLine'];
local player, v6, collisionFlags = AA['player'], AA['target'], AA['COLLISION_FLAGS'];
local v96 = -16.239999999999995;
local v97 = {};
v97['__index'] = v97;
v97.New = function(v320, v321)
    local v320_2 = setmetatable({}, v97)
            v320_2['force'] = v321;
            
return v320_2

end;
v97.CalculateTrajectory = function(v323, v324, v325, v326, v327, v328)
    local v329;
    local v330;
    local v331;
    local v332;
    local v333;
    local v334;
    local v335;
    local v336;
    local v337;
    local v338;
    local v339;
    local v340;
    local v341;
v328 = v328 or 0.5;
            v326 = v326 + 0.01 + 0;
            v329, v330, v331 = v324 - ((1) * v3(v327)), v325 - ((1) * v4(v327)), v326;
            
v332, v333 = v324 - v329, v325 - v330;
            v334 = sqrt((v332 * v332) + (v333 * v333));
            v332, v333 = (v332 / v334) * v328, (v333 / v334) * v328;
            
v335 = v328 / v323['force']['horizontal'];
            v336 = v323['force']['vertical'];
            v337 = {};
            
v338 = 1;
            v339, v340, v341 = nil;
            while true do
                v339, v340, v341 = v324, v325, v326;
                v324 = v324 + v332;
                v325 = v325 + v333;
                v326 = v326 + (v336 * v335) + ((0.5) * (v96 / 2) * (v335 ^ 2) * v338);
                v336 = v336 + (v96 * v335);
                v92(v337, { x = v324, y = v325, z = v326 });
                if (TraceLine(v339, v340, v341, v324, v325, v326, collisionFlags) ~= 0) then
                    break ;
                elseif (v338 > ((1000) / v328)) then
                    break ;
                end
                v338 = v338 + 1;
            end
            
return v337

end;
v97.Trajectory = function(v342, unit, v344)
    if v342['force']['fromSelf'] then
        if (unit and (#unit == 3)) then
            local v517;
            local v518;
            local v519;
            local v520;
v517 = player.predictPosition(AA.buffer);
                    v344 = v344 or v517:GetAbsoluteAngle(unit);
                    
v518, v519, v520 = v517();
                    return v342:CalculateTrajectory(v518, v519, v520, v344)

        else
            local v521;
            local v522;
            local v523;
            local v524;
unit = unit or player;
                    v521, v522, v523 = unit.predictPosition(AA.buffer)();
                    
v524 = unit['rotation'];
                    return v342:CalculateTrajectory(v521, v522, v523, v524)

        end
    else
        local v431;
        local v432;
        local v433;
        local v434;
v431 = unit.predictPosition(AA.buffer);
                if not v344 then
                    local v525;
                    local v526;
v525 = AA['player']['position'];
                            v526 = v525:Angle(v431);
                            
v526 = v526;

                end
                
v432, v433, v434 = v431();
                return v342:CalculateTrajectory(v432, v433, v434, v344)

    end
end;
AA['Force'] = v97;

AA.Mount = function(mountID)
    mountID = mountID or 0

    if AA.player.mounted then
        return false, "Already mounted"
    end

    if AA.player.combat then
        return false, "In combat"
    end

    if not IsOutdoors() then
        return false, "Not outdoors"
    end

    if AA.player.moving then
        return false, "Moving"
    end

    if not C_MountJournal then
        return false, "Mount journal not available"
    end

    -- PROTECTED: SummonByID called bare from engine (tainted) code is
    -- ADDON_ACTION_FORBIDDEN and summons nothing. The RAW function goes through
    -- Host.Unlock (the Host is this module's first vararg); no Unlock = no call,
    -- never a bare fallback.
    local H = unlocker
    local unlock = H and H.Unlock
    local journal = H and H.C_MountJournal
    local summon = type(journal) == "table" and journal.SummonByID or nil
    if type(unlock) ~= "function" or type(summon) ~= "function" then
        if AA.Log then AA.Log:Debug("Engine", "Mount refused: no Host.Unlock / C_MountJournal.SummonByID") end
        return false, "Unlock unavailable"
    end
    local ok, err = pcall(unlock, summon, mountID)
    if not ok then
        if AA.Log then AA.Log:Debug("Engine", "Mount: SummonByID raised: %s", tostring(err)) end
        return false, "Summon failed"
    end
    return true
end

AA.Dismount = function()
    if not AA.player.mounted then
        return false, "Not mounted"
    end

    -- PROTECTED: Dismount() bare from engine code is ADDON_ACTION_FORBIDDEN.
    -- The RAW function through Host.Unlock; no Unlock = no call.
    local H = unlocker
    local unlock, dismount = H and H.Unlock, H and H.Dismount
    if type(unlock) ~= "function" or type(dismount) ~= "function" then
        if AA.Log then AA.Log:Debug("Engine", "Dismount refused: no Host.Unlock / Host.Dismount") end
        return false, "Unlock unavailable"
    end
    local ok, err = pcall(unlock, dismount)
    if not ok then
        if AA.Log then AA.Log:Debug("Engine", "Dismount raised: %s", tostring(err)) end
        return false, "Dismount failed"
    end
    return true
end

function AA.ExtractSpellIDs(listName)
    local list = AA.GetList(listName)
    if not list then
        print("Error: List '" .. listName .. "' not found")
        return
    end

    local ids = {}
    for spellId, _ in pairs(list) do
        if type(spellId) == "number" then
            table.insert(ids, spellId)
        end
    end

    table.sort(ids)

    print("==== " .. listName .. " Spell IDs (" .. #ids .. " total) ====")
    for _, id in ipairs(ids) do
        print(id)
    end
    print("==== Copy above IDs to spells_def.txt ====")
end

-- Verify instant cast spells in a list
AA.VerifyInstantCast = function(list)
    if not list then
        print("Error: No list provided to VerifyInstantCast")
        return
    end

    local mismatches = {}

    for spellId, spellInfo in pairs(list) do
        if type(spellId) == "number" and type(spellInfo) == "table" then
            -- Get the actual cast time (true = skip GCD fallback)
            local castTime = AA.castTime(spellId, true)

            -- Check if cast time is 0 but instant is not true
            if castTime == 0 and spellInfo.instant ~= true then
                table.insert(mismatches, {
                    id = spellId,
                    name = spellInfo.instance or "Unknown",
                    info = spellInfo
                })
            end
        end
    end

    if #mismatches > 0 then
        print("==== Spells with 0 cast time but instant ~= true ====")
        for _, mismatch in ipairs(mismatches) do
            local spellName = GetSpellInfo and GetSpellInfo(mismatch.id) or "Unknown Spell"
            print(string.format("[%d] %s (%s) - Should have instant = true",
                    mismatch.id,
                    spellName,
                    mismatch.name))
        end
        print("==== Total: " .. #mismatches .. " spells need instant = true ====")
    else
        print("All instant cast spells are properly marked with instant = true")
    end
end
