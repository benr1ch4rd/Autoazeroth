--[[ @module Herb & Miner route file format (world XYZ). ]]
local Host, AA = ...
if AA.HerbMinerRouteFile then return end
local M = {}
AA.HerbMinerRouteFile = M

-- Parse a route .lua's text into a normalized table. The body is a
-- `return { {x,y,z}, ... }` (points) with `-- @key value` header comments and
-- an optional `-- marks = { {kind,x,y,z}, ... }` line. Route files are
-- user-editable and paste-imported/shared, so the body is NEVER executed
-- (no loadstring/setfenv/pcall on it): a hostile file could otherwise hang
-- the client forever (an inline IIFE loop) or OOM it (a string-repeat bomb)
-- even under an empty env, since setfenv only blocks global lookups. Instead
-- we pull out numeric points/marks by pure pattern scan.
function M.ParseText(luaText)
    if type(luaText) ~= "string" or luaText == "" then return nil, "empty" end
    -- coord: "world" = points are world {x,y,z} (recorded routes); "map" =
    -- points are map-percent {x%,y%} (the built-in routes, converted to world
    -- at follow time via the plugin's mapPercentToWorld). Default world.
    local meta = { name = "Route", map = 0, version = "1", author = "", coord = "world",
                   expansion = "Other",
                   herb = true, ore = true, soil = true, loop = true, closed = true }
    for k, v in luaText:gmatch("%-%-%s*@(%w+)%s+([^\n\r]*)") do
        v = v:gsub("%s+$", "")
        if k == "name" then meta.name = v
        elseif k == "map" then meta.map = tonumber(v) or 0
        elseif k == "version" then meta.version = v
        elseif k == "author" then meta.author = v
        elseif k == "expansion" then meta.expansion = (v ~= "") and v or "Other"
        elseif k == "coord" then meta.coord = (v == "map") and "map" or "world"
        -- Written by AA.Routes (aa/systems/routes.lua, the Route Recorder):
        -- what the route is FOR. The registry uses it to list only routes
        -- that serve gathering.
        elseif k == "purpose" then meta.purpose = v
        elseif k == "description" then meta.description = v
        elseif k == "zone" then meta.zone = v
        elseif k == "herb" or k == "ore" or k == "soil" or k == "loop" or k == "closed" then
            meta[k] = (v == "true")
        end
    end
    -- Extract points by PATTERN SCAN (never execute the route body). A route
    -- file is user-editable / paste-imported, so running it (even under an
    -- empty env) is unsafe: an inline IIFE could hang the client, a string
    -- metatable call could OOM it. We only read numbers.
    local body = luaText:match("return%s*(%b{})")
    if not body then return nil, "no route table" end
    local points = {}
    for x, y, z in body:gmatch("{%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,?%s*(%-?[%d.]*)%s*}") do
        local nx, ny = tonumber(x), tonumber(y)
        if nx and ny then points[#points + 1] = { nx, ny, tonumber(z) or 0 } end
    end
    if #points == 0 then return nil, "no points" end
    -- Optional marks: a `-- marks = { {kind,x,y,z}, ... }` header line.
    local marks = {}
    local mbody = luaText:match("marks%s*=%s*(%b{})")
    if mbody then
        for kind, x, y, z in mbody:gmatch("{%s*[\"']([^\"']*)[\"']%s*,%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*}") do
            local nx, ny = tonumber(x), tonumber(y)
            if nx and ny then marks[#marks + 1] = { kind, nx, ny, tonumber(z) or 0 } end
        end
    end
    return { meta = meta, points = points, marks = marks }
end

-- Reads through AA.ReadSource, the engine's one reader (delivered first, then
-- disk). A raw ReadFile asked only the disk, so on a delivered install a route
-- that arrived over the wire -- a pack route included -- could not be read at
-- all. User recordings live on disk, and ReadSource finds those too.
function M.LoadFile(path)
    local text
    if AA.ReadSource then
        local ok, src = pcall(AA.ReadSource, path)
        if ok then text = src end
    else
        local ok, src = pcall(ReadFile, path)
        if ok then text = src end
    end
    if type(text) ~= "string" then return nil, "read failed" end
    return M.ParseText(text)
end

-- Emit ASCII Lua. Points as `{x, y, z},` one per line (2dp).
function M.Serialize(meta, points, marks)
    meta = meta or {}
    local function b(v) return v and "true" or "false" end
    local out = {}
    out[#out+1] = "-- @name " .. tostring(meta.name or "Route")
    out[#out+1] = "-- @map " .. tostring(meta.map or 0)
    out[#out+1] = "-- @version " .. tostring(meta.version or "1")
    out[#out+1] = "-- @author " .. tostring(meta.author or "")
    out[#out+1] = "-- @expansion " .. tostring(meta.expansion or "Other")
    out[#out+1] = "-- @coord " .. ((meta.coord == "map") and "map" or "world")
    out[#out+1] = "-- @herb " .. b(meta.herb ~= false)
    out[#out+1] = "-- @ore " .. b(meta.ore ~= false)
    out[#out+1] = "-- @soil " .. b(meta.soil ~= false)
    out[#out+1] = "-- @loop " .. b(meta.loop ~= false)
    out[#out+1] = "-- @closed " .. b(meta.closed ~= false)
    if marks and #marks > 0 then
        local mp = {}
        for _, m in ipairs(marks) do
            mp[#mp+1] = ("{%q,%.2f,%.2f,%.2f}"):format(tostring(m[1]), m[2], m[3] or 0, m[4] or 0)
        end
        out[#out+1] = "-- marks = { " .. table.concat(mp, ", ") .. " }"
    end
    out[#out+1] = "return {"
    for _, p in ipairs(points or {}) do
        out[#out+1] = ("  {%.2f, %.2f, %.2f},"):format(p[1], p[2], p[3] or 0)
    end
    out[#out+1] = "}"
    return table.concat(out, "\n") .. "\n"
end
