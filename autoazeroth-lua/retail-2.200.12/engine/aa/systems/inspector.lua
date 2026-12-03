-- aa/systems/inspector.lua
-- Descriptor snapshot + diff. DIAGNOSTICS ONLY -- nothing here influences
-- gameplay, and both functions are pure reads.
--
-- PORTED FROM V1 engine/systems/object_inspector.lua:170-315. V1's file is 549
-- lines and most of it is an inspector PANEL (V2 already has its own,
-- aa/ui/panels/object_inspector.lua) plus slash commands. What is ported here
-- is the NODEFLAGS probe, which is the only part the gatherer calls:
--
--   Inspector.nodeFlagProbe        object_inspector.lua:44   (the gate)
--   Inspector:DumpDescriptors(obj) object_inspector.lua:244
--   Inspector:DiffDescriptors(...) object_inspector.lua:268
--
-- === WHAT IT IS FOR ======================================================
--
-- The 12.x gameobject depleted-flag offset is not known on this build: the
-- offsets V1 tried false-positived on LIVE nodes. Rather than guess another
-- one, this snapshots EVERY readable dword-aligned descriptor on a node handle
-- before and after a confirmed gather and diffs them -- whatever offset flips
-- IS the depletion flag. The gatherer calls it at four points around a gather
-- (script.lua:2308, :3268, :4124, :4138), each already gated on
-- `AA.Inspector.nodeFlagProbe`.
--
-- OFF BY DEFAULT. The scan is 129 descriptor reads per call, four calls per
-- gather; that is fine for an investigation and pointless the rest of the time.
-- Turn it on with:  /run AA.Inspector.nodeFlagProbe = true
--
-- === THIS BUILD ==========================================================
--
-- Probed live 2026-08-01 on NilName: ObjectDescriptor is NIL and ObjectField
-- IS a function. V1 tries ObjectDescriptor first and falls back to
-- ObjectField(obj, offset, 3) -- that fallback is the path this build takes,
-- and the order is kept so the file behaves identically on an unlocker that
-- has both.
--
-- Every read is pcall-guarded AND issecretvalue-checked: a Secret must never be
-- stored, because it would poison the table it is written into.
local Host, AA = ...

local Inspector = {
    name = "Inspector",
    -- The gate. The gatherer checks this before doing any of the work.
    nodeFlagProbe = false,
}

local DESCRIPTOR_SCAN_MAX_OFFSET = 0x200

-- One dword-aligned descriptor read. Returns a plain number, or nil for
-- anything unreadable/secret. Never throws.
local function safeDescriptorRead(obj, offset)
    local v
    if type(AA.Host.ObjectDescriptor) == "function" then
        pcall(function() v = AA.Host.ObjectDescriptor(obj, offset) end)
    end
    if v == nil and type(AA.Host.ObjectField) == "function" then
        pcall(function() v = AA.Host.ObjectField(obj, offset, 3) end) -- 3 = DWORD cast
    end
    if v == nil then return nil end
    local plain = AA.UnwrapNum and AA.UnwrapNum(v) or nil
    if plain ~= nil then return plain end
    -- UnwrapNum already refuses Secrets; this second path only catches a
    -- numeric-looking string return from an older unlocker.
    local ok, n = pcall(tonumber, v)
    if ok and type(n) == "number" then return n end
    return nil
end

-- One named flag accessor read. Skipped entirely (not stored) when the global
-- does not exist on this client, which is why the diff below tolerates nil on
-- either side.
local function safeNamedRead(fn, obj)
    if type(fn) ~= "function" then return nil end
    local v
    local ok = pcall(function() v = fn(obj) end)
    if not ok or v == nil then return nil end
    local plain = AA.UnwrapNum and AA.UnwrapNum(v) or nil
    if plain ~= nil then return plain end
    local ok2, n = pcall(tonumber, v)
    if ok2 and type(n) == "number" then return n end
    return nil
end

-- bit.bxor without assuming a bit library. Only ever used for the diff log's
-- xor column -- never for a decision -- so a nil result is harmless.
local function safeXor(a, b)
    if type(a) ~= "number" or type(b) ~= "number" then return nil end
    local ok, r = pcall(function()
        if type(bit) == "table" and bit.bxor then return bit.bxor(a, b) end
        local res, bitv = 0, 1
        local maxv = a > b and a or b
        while bitv <= maxv do
            local abit = (a % (bitv * 2)) >= bitv
            local bbit = (b % (bitv * 2)) >= bitv
            if abit ~= bbit then res = res + bitv end
            bitv = bitv * 2
        end
        return res
    end)
    if ok then return r end
    return nil
end

-- Snapshot one handle's raw descriptors (0x000-0x200, dword-aligned) plus
-- whichever named flag accessors this client has. Returns
--   { raw = { [offset] = number }, named = { dynamicFlags=, gameObjectFlags=,
--     objectFlags=, goType=, objType= } }
-- or nil when the handle does not exist.
function Inspector:DumpDescriptors(obj)
    if obj == nil then return nil end
    local exists = AA.SafeBool(false, AA.Host.ObjectExists, obj)
    if not exists then return nil end

    local dump = { raw = {}, named = {} }
    for off = 0, DESCRIPTOR_SCAN_MAX_OFFSET, 4 do
        local n = safeDescriptorRead(obj, off)
        if n ~= nil then dump.raw[off] = n end
    end

    dump.named.dynamicFlags    = safeNamedRead(AA.Host.DynamicFlags, obj)
    dump.named.gameObjectFlags = safeNamedRead(AA.Host.GameObjectFlags, obj)
    dump.named.objectFlags     = safeNamedRead(AA.Host.ObjectFlags, obj)
    dump.named.goType          = safeNamedRead(AA.Host.GameObjectType, obj)
    dump.named.objType         = safeNamedRead(AA.Host.GetObjectType, obj)

    return dump
end

-- Diff two DumpDescriptors snapshots of the SAME handle and log only what
-- changed. The xor column is the whole point: it names the bits that flipped.
function Inspector:DiffDescriptors(before, after, label)
    label = tostring(label or "?")
    if type(before) ~= "table" or type(after) ~= "table" then
        AA.Log:Debug("Inspector", "NODEFLAGS[%s] missing before/after snapshot, skipping diff", label)
        return
    end
    local changed = false

    local seen, offs = {}, {}
    for off in pairs(before.raw or {}) do seen[off] = true end
    for off in pairs(after.raw or {}) do seen[off] = true end
    for off in pairs(seen) do offs[#offs + 1] = off end
    table.sort(offs)

    for i = 1, #offs do
        local off = offs[i]
        local b, a = (before.raw or {})[off], (after.raw or {})[off]
        if b == nil and a ~= nil then
            AA.Log:Debug("Inspector", "NODEFLAGS[%s] off=0x%03X appeared: after=0x%08X", label, off, a)
            changed = true
        elseif b ~= nil and a == nil then
            AA.Log:Debug("Inspector", "NODEFLAGS[%s] off=0x%03X vanished: before=0x%08X", label, off, b)
            changed = true
        elseif b ~= nil and a ~= nil and b ~= a then
            local xor = safeXor(b, a)
            AA.Log:Debug("Inspector", "NODEFLAGS[%s] off=0x%03X  before=0x%08X  after=0x%08X  xor=%s",
                label, off, b, a, xor and string.format("0x%08X", xor) or "?")
            changed = true
        end
    end

    local names = { "dynamicFlags", "gameObjectFlags", "objectFlags", "goType", "objType" }
    for i = 1, #names do
        local name = names[i]
        local b, a = (before.named or {})[name], (after.named or {})[name]
        if b ~= a then
            if b == nil then
                AA.Log:Debug("Inspector", "NODEFLAGS[%s] %s appeared: after=0x%08X", label, name, a)
            elseif a == nil then
                AA.Log:Debug("Inspector", "NODEFLAGS[%s] %s vanished: before=0x%08X", label, name, b)
            else
                local xor = safeXor(b, a)
                AA.Log:Debug("Inspector", "NODEFLAGS[%s] %s: before=0x%08X after=0x%08X xor=%s",
                    label, name, b, a, xor and string.format("0x%08X", xor) or "?")
            end
            changed = true
        end
    end

    if not changed then
        AA.Log:Debug("Inspector", "NODEFLAGS[%s] no descriptor changes detected", label)
    end
end

-- V1 ships /aanodeflags for this. V2's slash surface is the agent bridge and
-- the UI, so the toggle is a method rather than a command -- one place, and it
-- reports the new state so a caller cannot be unsure which way it went.
function Inspector:ToggleNodeFlagProbe(on)
    if on == nil then on = not self.nodeFlagProbe end
    self.nodeFlagProbe = on and true or false
    AA.Log:Info("Inspector", "node-flag probe %s", self.nodeFlagProbe and "ON" or "OFF")
    return self.nodeFlagProbe
end

AA.Inspector = Inspector
return Inspector
