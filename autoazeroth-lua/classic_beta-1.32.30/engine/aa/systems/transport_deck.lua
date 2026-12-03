-- aa/systems/transport_deck.lua
-- Paths across a transport's deck, in its own frame, over the walk grids in
-- aa/data/classic_beta/transport_decks.lua (built by tools/transport_decks/build_decks.py
-- from the game's collision models: the zeppelin's stairwell, rails and hatch are in them).
-- A* over 0.5 yd cells, then line-of-sight smoothing. Pure Lua 5.1, no globals; returned
-- to AA.Transport, which turns the waypoints into the world (2026-12-01: the 285 zeppelin's
-- stern and side gap are on opposite sides of its stairwell, and every hand-walked guess
-- ran into it).
local DP = {}

local function model(data, fid)
  local m = data.models[fid]
  if type(m) == "number" then m = data.models[m] end
  return m
end

local function zat(data, m, ix, iy)
  if ix < 0 or iy < 0 or ix >= m.w or iy >= m.h then return nil end
  local row = m.rows[iy + 1]
  if not row or ix + 1 > #row then return nil end
  local ch = row:sub(ix + 1, ix + 1)
  if ch == " " then return nil end
  return m.zbase + (data.alpha:find(ch, 1, true) - 1) * m.zq
end
DP.ZAt = zat

local function cellOf(m, x, y)
  return math.floor((x - m.x0) / m.cell), math.floor((y - m.y0) / m.cell)
end

local function stepOk(data, m, ax, ay, bx, by)
  local za, zb = zat(data, m, ax, ay), zat(data, m, bx, by)
  if not za or not zb or math.abs(za - zb) > m.climb + m.zq then return false end
  if ax ~= bx and ay ~= by then
    return zat(data, m, bx, ay) ~= nil and zat(data, m, ax, by) ~= nil
  end
  return true
end

local function los(data, m, x0, y0, x1, y1)
  local dx, dy = math.abs(x1 - x0), math.abs(y1 - y0)
  local sx = x1 > x0 and 1 or -1
  local sy = y1 > y0 and 1 or -1
  local x, y, err = x0, y0, dx - dy
  while x ~= x1 or y ~= y1 do
    local e2, nx, ny = 2 * err, x, y
    if e2 > -dy then err = err - dy; nx = nx + sx end
    if e2 < dx then err = err + dx; ny = ny + sy end
    if nx ~= x and ny ~= y then
      if not (stepOk(data, m, x, y, nx, y) and stepOk(data, m, nx, y, nx, ny)
          and stepOk(data, m, x, y, x, ny) and stepOk(data, m, x, ny, nx, ny)) then
        return false
      end
    elseif not stepOk(data, m, x, y, nx, ny) then
      return false
    end
    x, y = nx, ny
  end
  return true
end

-- binary heap keyed by f
local function push(h, f, k)
  h[#h + 1] = { f, k }
  local i = #h
  while i > 1 do
    local p = math.floor(i / 2)
    if h[p][1] <= h[i][1] then break end
    h[p], h[i] = h[i], h[p]
    i = p
  end
end
local function pop(h)
  local top = h[1]
  local last = table.remove(h)
  if #h > 0 then
    h[1] = last
    local i = 1
    while true do
      local l, r, s = 2 * i, 2 * i + 1, i
      if l <= #h and h[l][1] < h[s][1] then s = l end
      if r <= #h and h[r][1] < h[s][1] then s = r end
      if s == i then break end
      h[s], h[i] = h[i], h[s]
      i = s
    end
  end
  return top
end

-- The nearest standable cell to (x, y) within `r` yd (the bot stands on a gangway lip or a
-- rail, the goal may be just off the model): ix, iy or nil.
local function snap(data, m, x, y, r)
  local cx, cy = cellOf(m, x, y)
  if zat(data, m, cx, cy) then return cx, cy end
  local n, best, bx, by = math.ceil(r / m.cell), nil, nil, nil
  for dy = -n, n do
    for dx = -n, n do
      if zat(data, m, cx + dx, cy + dy) then
        local d = dx * dx + dy * dy
        if not best or d < best then best, bx, by = d, cx + dx, cy + dy end
      end
    end
  end
  if best and best * m.cell * m.cell <= r * r then return bx, by end
end

function DP.Route(data, fid, x1, y1, x2, y2, snapYd)
  local m = model(data, fid)
  if not m then return nil end
  local sx, sy = snap(data, m, x1, y1, snapYd or 2)
  local gx, gy = snap(data, m, x2, y2, snapYd or 2)
  if not (sx and gx) then return nil end
  local W = m.w
  local function key(x, y) return y * W + x end
  local came, cost, heap = {}, {}, {}
  local s, g = key(sx, sy), key(gx, gy)
  cost[s] = 0
  push(heap, 0, s)
  local found = false
  while #heap > 0 do
    local cur = pop(heap)[2]
    if cur == g then found = true break end
    local cx, cy = cur % W, math.floor(cur / W)
    for dx = -1, 1 do
      for dy = -1, 1 do
        if dx ~= 0 or dy ~= 0 then
          local nx, ny = cx + dx, cy + dy
          if stepOk(data, m, cx, cy, nx, ny) then
            local n = key(nx, ny)
            local c = cost[cur] + ((dx ~= 0 and dy ~= 0) and 1.41421 or 1)
            if c < (cost[n] or math.huge) then
              cost[n] = c
              came[n] = cur
              local hx, hy = nx - gx, ny - gy
              push(heap, c + math.sqrt(hx * hx + hy * hy), n)
            end
          end
        end
      end
    end
  end
  if not found then return nil end
  local cells = { g }
  while cells[#cells] ~= s do cells[#cells + 1] = came[cells[#cells]] end
  local path = {}
  for i = #cells, 1, -1 do path[#path + 1] = cells[i] end
  -- LOS smoothing
  local out, i = { path[1] }, 1
  while i < #path do
    local j = #path
    while j > i + 1 and not los(data, m, path[i] % W, math.floor(path[i] / W),
                                   path[j] % W, math.floor(path[j] / W)) do
      j = j - 1
    end
    out[#out + 1] = path[j]
    i = j
  end
  local wps = {}
  for _, k in ipairs(out) do
    local ix, iy = k % W, math.floor(k / W)
    wps[#wps + 1] = { m.x0 + (ix + 0.5) * m.cell, m.y0 + (iy + 0.5) * m.cell, zat(data, m, ix, iy) }
  end
  return wps
end

return DP
