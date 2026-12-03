-- aa/systems/classic_towns.lua -- AA.ClassicTowns
--
-- THE TOWNS & CITIES LIST OF Travel, FOR classic_beta.
--
-- Owner, 2026-10-15: "Re-add towns & cities to Travel To."
--
-- WHY THEY WERE GONE. Travel:Cities() (aa/systems/travel.lua) is a fixed list of
-- fifteen retail hubs, each resolved by looking a retail BANKER npc id up in the
-- flavour's service table. classic_beta's own service table
-- (aa/data/classic_beta/service_npcs.lua) has no banker category at all, so every
-- one of those rows came back "(no data)" and was greyed out -- and the six that
-- name places the 1.60 client does not contain were dropped by the continent cut.
-- Stormwind, Ironforge and Orgrimmar sat there disabled. The retail ids are not
-- data for this client and must not be (MD/classic_beta/client-api.md CBAPI-23).
--
-- WHAT IT IS NOW. aa/data/classic_beta/towns.lua (tools/gen_classic_towns.py):
-- the client's own world-map town markers (AreaPOI) for Eastern Kingdoms and
-- Kalimdor, each with its zone and side from AreaTable and the .map area grid, a
-- ground height from the .map height grid, and a walk-to point at the town's inn
-- (else its flight master, else its centre). This module turns those rows into
-- the list the Travel panel's dropdown shows, for the character in front of it.
--
-- HOSTILE TOWNS ARE HIDDEN, NOT MARKED. A Horde character is not offered
-- Stormwind: the row would be a one-click walk into a city full of guards, and a
-- greyed row only invites the question of why. Neutral towns (Booty Bay,
-- Gadgetzan, Everlook, ...) are offered to both sides. An UNREADABLE faction
-- hides nothing -- a nil is a question, not a "no".
--
-- Pure builder (Build) + a thin cached List(); runs offline:
-- tools/test_classic_towns.lua.
local Host, AA = ...

local CT = { name = "ClassicTowns" }
AA.ClassicTowns = CT

CT.FLAVOUR = "classic_beta"

-- The sides a row is allowed to carry; anything else is read as neutral.
local SIDES = { alliance = true, horde = true, neutral = true }

-- Within a kind: cities first, then towns, then villages.
local KIND_ORDER = { city = 1, town = 2, village = 3 }

local function num(v)
    v = tonumber(v)
    if v and v == v and v > -1e9 and v < 1e9 then return v end
    return nil
end

-- The character's side as "alliance" | "horde", or nil when it cannot be read.
-- Takes the raw UnitFactionGroup answer ("Alliance" / "Horde" / anything else).
function CT.SideFromGroup(group)
    if group == "Alliance" then return "alliance" end
    if group == "Horde" then return "horde" end
    return nil
end

-- rows : AA.ClassicTownsData (an array)
-- side : "alliance" | "horde" | nil (unknown -> nothing is hidden)
-- Returns the list the Travel panel shows, each entry shaped like a Travel:Cities()
-- entry: { key, label, faction, kind, zone, x, y, z, m, anchor, zsrc, available }.
function CT.Build(rows, side)
    local out = {}
    if type(rows) ~= "table" then return out end
    for i = 1, #rows do
        local r = rows[i]
        if type(r) == "table" and type(r.name) == "string" and r.name ~= "" then
            -- z is OPTIONAL: it is present only where a flight master supplies a
            -- true height (zsrc "taxi"); otherwise it is resolved at Go time (ResolveZ).
            local x, y, z, m = num(r.x), num(r.y), num(r.z), num(r.m)
            -- A row without an x, y and map is not a destination.
            if x and y and m then
                local f = SIDES[r.faction] and r.faction or "neutral"
                local hostile = side and f ~= "neutral" and f ~= side
                if not hostile then
                    out[#out + 1] = {
                        key = "town" .. tostring(r.id or i),
                        label = r.name,
                        faction = f,
                        kind = r.kind,
                        zone = (type(r.zone) == "string" and r.zone ~= "") and r.zone or nil,
                        x = x, y = y, z = z, m = m,
                        anchor = r.anchor,
                        zsrc = r.zsrc,
                        available = true,
                    }
                end
            end
        end
    end
    table.sort(out, function(a, b)
        local ka, kb = KIND_ORDER[a.kind] or 9, KIND_ORDER[b.kind] or 9
        if ka ~= kb then return ka < kb end
        if a.m ~= b.m then return a.m < b.m end
        return a.label < b.label
    end)
    return out
end

-- The height to hand the router for an entry.
--   entry.z present (a flight master's own height)  -> that, "table"
--   same map as the character: the ground probe nearest the character's own
--     height (groundFn(x, y, refZ), e.g. MapTravel.GroundZNear)  -> "ground"
--   otherwise the character's own height, "player" -- the router has to snap
--     the target onto its mesh. For a town on ANOTHER continent that value is a
--     height on the wrong map and is only a placeholder.
-- nil, "none" when nothing is readable (then the caller refuses to start).
function CT.ResolveZ(entry, playerZ, playerMap, groundFn)
    if type(entry) ~= "table" then return nil, "none" end
    local z = num(entry.z)
    if z then return z, "table" end
    local pz = num(playerZ)
    if playerMap ~= nil and tonumber(playerMap) == entry.m and type(groundFn) == "function" then
        local okG, g = pcall(groundFn, entry.x, entry.y, pz)
        g = okG and num(g) or nil
        if g then return g, "ground" end
    end
    if pz then return pz, "player" end
    return nil, "none"
end

function CT:Wanted()
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    return flavour == CT.FLAVOUR
end

-- On, once the generated table is loaded and has rows.
function CT:Enabled()
    return self:Wanted() and type(AA.ClassicTownsData) == "table"
        and #AA.ClassicTownsData > 0
end

-- The character's side now, or nil.
function CT:PlayerSide()
    local g
    pcall(function()
        if type(UnitFactionGroup) ~= "function" then return end
        local v = UnitFactionGroup("player")
        v = (AA.Unwrap and AA.Unwrap(v)) or v
        if type(v) == "string" then g = v end
    end)
    return CT.SideFromGroup(g)
end

-- Cached per side: the data is static for the session and the side does not
-- change, but an unreadable side must not pin the "show everything" list once
-- it becomes readable.
function CT:List()
    if not self:Enabled() then return {} end
    local side = self:PlayerSide()
    local key = side or "?"
    self._cache = self._cache or {}
    if not self._cache[key] then
        self._cache[key] = CT.Build(AA.ClassicTownsData, side)
    end
    return self._cache[key]
end

return CT
