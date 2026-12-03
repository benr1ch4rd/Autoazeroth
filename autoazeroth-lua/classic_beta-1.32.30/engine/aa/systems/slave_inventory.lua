-- aa/systems/slave_inventory.lua
-- AA.SlaveInventory -- a slave tells its master what is in its bags and purse,
-- and the master keeps the latest complete picture of each slave.
--
-- Slave side: BAG_UPDATE_DELAYED / PLAYER_MONEY only MARK the state dirty; the
-- slave's own ticker calls Tick(), which sends once the burst has settled
-- (DEBOUNCE_SECS of quiet) and never more often than MIN_INTERVAL_SECS. A
-- refresh is also marked every REFRESH_SECS so a master that joined late fills in.
-- Wire: AA.SlaveLink code "I" (encoded, PARTY/RAID, nothing readable). The
-- payload is cut into CHUNK_CHARS pieces; arg = "v,part,total,slice".
-- Master side: Receive() reassembles per sender; only a COMPLETE, parseable
-- set replaces what is held. A dropped or partial set is never shown.
local Host, AA = ...

local I = { name = "SlaveInventory" }
I.cfg = {
    DEBOUNCE_SECS = 1.5,       -- quiet time after the last change before sending
    MIN_INTERVAL_SECS = 4,     -- never two sends closer than this
    REFRESH_SECS = 120,        -- safety re-send even with no change
    CHUNK_CHARS = 90,          -- slice size: hex doubles it, +overhead, under 255 bytes
    BAGS = { 0, 1, 2, 3, 4 },
    MAX_TOOLTIP_LINES = 40,
}

-- === NATIVES (swapped by the test) =========================================
function I._now() return (GetTime and GetTime()) or 0 end
function I._money()
    if type(GetMoney) ~= "function" then return nil end
    local ok, m = pcall(GetMoney)
    if ok and type(m) == "number" then return m end
end
-- list of { bag, slot, id, count }; nil when the container API is unreadable
function I._bags()
    local CC = C_Container
    if type(CC) ~= "table" or type(CC.GetContainerNumSlots) ~= "function"
        or type(CC.GetContainerItemInfo) ~= "function" then return nil end
    local items = {}
    for _, bag in ipairs(I.cfg.BAGS) do
        local okn, n = pcall(CC.GetContainerNumSlots, bag)
        if okn and type(n) == "number" then
            for slot = 1, n do
                local oki, info = pcall(CC.GetContainerItemInfo, bag, slot)
                if oki and type(info) == "table" and type(info.itemID) == "number" then
                    local cnt = info.stackCount
                    if type(cnt) ~= "number" or cnt < 1 then cnt = 1 end
                    items[#items + 1] = { bag = bag, slot = slot, id = info.itemID, count = cnt }
                end
            end
        end
    end
    return items
end
function I._itemName(id)
    local CI = C_Item
    if type(CI) == "table" and type(CI.GetItemInfo) == "function" then
        local ok, name = pcall(CI.GetItemInfo, id)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return "item " .. tostring(id)
end

-- === PURE: serialise ========================================================
-- "m<copper>;b<bag>:<slot>.<id>.<count>,<slot>.<id>.<count>;b<bag>:..."
function I.Serialize(money, items)
    local parts = { "m" .. tostring(math.floor(tonumber(money) or 0)) }
    local byBag, order = {}, {}
    for _, it in ipairs(items or {}) do
        if not byBag[it.bag] then byBag[it.bag] = {}; order[#order + 1] = it.bag end
        local t = byBag[it.bag]
        t[#t + 1] = ("%d.%d.%d"):format(it.slot, it.id, it.count or 1)
    end
    table.sort(order)
    for _, bag in ipairs(order) do
        parts[#parts + 1] = "b" .. bag .. ":" .. table.concat(byBag[bag], ",")
    end
    return table.concat(parts, ";")
end

-- returns { money = copper, items = { {bag, slot, id, count} } } or nil
function I.Parse(s)
    if type(s) ~= "string" then return nil end
    local money = s:match("^m(%d+)")
    if not money then return nil end
    local inv = { money = tonumber(money), items = {} }
    for sec in s:gmatch(";([^;]*)") do
        local bag, list = sec:match("^b(%d+):(.*)$")
        if not bag then return nil end
        for slot, id, cnt in list:gmatch("(%d+)%.(%d+)%.(%d+)") do
            inv.items[#inv.items + 1] = { bag = tonumber(bag), slot = tonumber(slot),
                                          id = tonumber(id), count = tonumber(cnt) }
        end
    end
    return inv
end

-- === PURE: chunking =========================================================
function I.Chunk(payload, v, size)
    size = size or I.cfg.CHUNK_CHARS
    local total = math.max(1, math.ceil(#payload / size))
    local out = {}
    for p = 1, total do
        out[p] = ("%d,%d,%d,%s"):format(v, p, total, payload:sub((p - 1) * size + 1, p * size))
    end
    return out
end

local function parseChunk(arg)
    if type(arg) ~= "string" then return nil end
    local v, p, t, slice = arg:match("^(%d+),(%d+),(%d+),(.*)$")
    v, p, t = tonumber(v), tonumber(p), tonumber(t)
    if not v or p < 1 or t < 1 or p > t or t > 64 then return nil end
    return v, p, t, slice
end

-- Feed one chunk into `store` (sender -> { v, total, parts, n }). Returns the
-- reassembled payload string only when the set is complete, else nil.
function I.Reassemble(store, sender, arg)
    local v, p, t, slice = parseChunk(arg)
    if not v then return nil end
    local a = store[sender]
    if not a or a.v ~= v or a.total ~= t then
        a = { v = v, total = t, parts = {}, n = 0 }
        store[sender] = a
    end
    if a.parts[p] == nil then a.parts[p] = slice; a.n = a.n + 1 end
    if a.n < a.total then return nil end
    local buf = {}
    for i = 1, a.total do
        if a.parts[i] == nil then return nil end
        buf[i] = a.parts[i]
    end
    store[sender] = nil
    return table.concat(buf)
end

-- === PURE: money and display ================================================
function I.SplitMoney(copper)
    copper = math.max(0, math.floor(tonumber(copper) or 0))
    return math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100
end

-- Tooltip text for one inventory. nameFn(id) -> string.
function I.Render(inv, nameFn)
    if type(inv) ~= "table" then return nil end
    nameFn = nameFn or I._itemName
    local g, s, c = I.SplitMoney(inv.money)
    local lines = { ("Money: %dg %ds %dc"):format(g, s, c) }
    local byBag, order = {}, {}
    for _, it in ipairs(inv.items or {}) do
        if not byBag[it.bag] then byBag[it.bag] = {}; order[#order + 1] = it.bag end
        local t = byBag[it.bag]
        t[#t + 1] = it
    end
    table.sort(order)
    local budget = I.cfg.MAX_TOOLTIP_LINES
    local hidden = 0
    for _, bag in ipairs(order) do
        local list = byBag[bag]
        table.sort(list, function(a, b) return a.slot < b.slot end)
        lines[#lines + 1] = ("Bag %d (%d items)"):format(bag, #list)
        for _, it in ipairs(list) do
            if budget > 0 then
                budget = budget - 1
                lines[#lines + 1] = ("  [%d] %s%s"):format(it.slot, tostring(nameFn(it.id)),
                    (it.count or 1) > 1 and (" x" .. it.count) or "")
            else
                hidden = hidden + 1
            end
        end
    end
    if #order == 0 then lines[#lines + 1] = "Bags empty" end
    if hidden > 0 then lines[#lines + 1] = ("... and %d more"):format(hidden) end
    return table.concat(lines, "\n")
end

-- === PURE: throttle =========================================================
-- st = { dirtyAt, lastSent, lastMark }. Mark on every change; Due() answers
-- whether to send NOW; Sent() records it. A burst (every Mark pushes dirtyAt
-- forward) therefore coalesces to a single send once it has settled.
function I.NewThrottle() return { dirtyAt = nil, lastSent = nil } end
function I.Mark(st, now) st.dirtyAt = now end
function I.Due(st, now, cfg)
    cfg = cfg or I.cfg
    if not st.dirtyAt then return false end
    if now - st.dirtyAt < cfg.DEBOUNCE_SECS then return false end
    if st.lastSent and now - st.lastSent < cfg.MIN_INTERVAL_SECS then return false end
    return true
end
function I.Sent(st, now) st.dirtyAt, st.lastSent = nil, now end

-- === SLAVE SIDE =============================================================
function I:MarkDirty() I.Mark(self._st, I._now()) end

-- Build and send the full state now. true only when every chunk went.
function I:SendNow()
    local L = AA.SlaveLink
    if not (L and L.Send) then return false end
    local items = I._bags()
    local money = I._money()
    if items == nil or money == nil then return false end   -- a nil is a question: send nothing
    self._v = ((self._v or 0) + 1) % 1000
    local chunks = I.Chunk(I.Serialize(money, items), self._v)
    for _, arg in ipairs(chunks) do
        if L:Send("I", arg) ~= true then return false end
    end
    return true
end

-- Called from the slave's ticker. Cheap when nothing is pending.
function I:Tick()
    local now = I._now()
    if self._lastMark == nil or now - self._lastMark >= I.cfg.REFRESH_SECS then
        self._lastMark = now
        I.Mark(self._st, now - I.cfg.DEBOUNCE_SECS)   -- due as soon as the interval allows
    end
    if not I.Due(self._st, now) then return false end
    -- Stamp the attempt either way: a refused send (not grouped yet) retries
    -- after MIN_INTERVAL_SECS, not every tick.
    local ok = self:SendNow()
    if ok then I.Sent(self._st, now) else self._st.lastSent = now end
    return ok
end

-- One event frame ever (kept on AA; a reload re-executes this chunk).
function I:StartSlave()
    self._st = self._st or I.NewThrottle()
    self._lastMark = nil
    self:MarkDirty()
    if AA._slaveInvFrame then return end
    local mk = (Host and Host.CreateEventFrame) or CreateFrame
    if not mk then return end
    local ok, f = pcall(mk, "Frame")
    if not (ok and f) then return end
    for _, ev in ipairs({ "BAG_UPDATE_DELAYED", "PLAYER_MONEY" }) do pcall(f.RegisterEvent, f, ev) end
    f:SetScript("OnEvent", function()
        local cur = AA.SlaveInventory
        if cur and cur._active then pcall(cur.MarkDirty, cur) end
    end)
    AA._slaveInvFrame = f
end

function I:Activate() self._active = true; self._st = self._st or I.NewThrottle(); self:StartSlave() end
function I:Deactivate() self._active = false end

-- === MASTER SIDE ============================================================
function I:Reset() self._asm, self._held = {}, {} end

-- sender: stripped character name
function I:Receive(sender, arg)
    self._asm, self._held = self._asm or {}, self._held or {}
    if type(sender) ~= "string" then return false end
    local payload = I.Reassemble(self._asm, sender, arg)
    if not payload then return false end
    local inv = I.Parse(payload)
    if not inv then return false end
    inv.at = I._now()
    self._held[sender] = inv
    return true
end

function I:Get(sender) return self._held and self._held[sender] or nil end

-- Slave number 1..n for a sender: its rank among the sorted linked names, the
-- same alphabetical rule slave_follow's party index uses. nil if not linked.
function I.Index(sender, names)
    local list = {}
    for n in pairs(names or {}) do list[#list + 1] = n end
    table.sort(list)
    for i, n in ipairs(list) do if n == sender then return i, list end end
    return nil, list
end

-- Tooltip text for slave #index among `names`, or nil when none complete yet.
function I:TooltipFor(index, names)
    local _, list = I.Index(nil, names)
    local who = list[index]
    local inv = who and self:Get(who)
    return inv and I.Render(inv, I._itemName) or nil, who
end

function I:Init() self._st = self._st or I.NewThrottle(); self._asm, self._held = self._asm or {}, self._held or {} end
AA.SlaveInventory = I
return I
