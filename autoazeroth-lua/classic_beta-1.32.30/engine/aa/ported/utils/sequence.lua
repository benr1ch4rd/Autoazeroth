-- aa/ported/utils/sequence.lua
-- AA.Sequence: a named list of steps for openers and bursts.
--
-- The rule that makes this safe to hand a rotation: IT CAN NEVER WEDGE. Every
-- step has a timeout, and New refuses to build a sequence where one does not.
-- While a sequence is running, Run() answers true and the rotation holds; the
-- moment it ends, for any reason, Run() answers false and the rotation carries
-- on, so the worst a broken step can cost is its timeout.
--
--   local opener = AA.Sequence:New({
--       name = "opener",
--       stepTimeout = 3,                       -- or `timeout` on every step
--       abort = function(seq) return not target.exists end,
--       reset = function(seq) return not player.combat end,
--       steps = {
--           { name = "cooldown", spell = S.Big, run = function() return S.Big:Cast(player) end },
--           { name = "nuke", spell = S.Nuke, run = function() return S.Nuke:Cast(target) end,
--             timeout = 4, skip = function() return not S.Nuke.known end },
--       },
--   })
--
--   -- at the top of the actor, inside whatever decides the opener is wanted:
--   if (opener:Active() or wantOpener) and opener:Run() then return end
--
-- A STEP advances only on evidence. With `spell` (an id, or anything with .id)
-- that is UNIT_SPELLCAST_SUCCEEDED for the player and that id: Cast() returning
-- true only means the press was issued. Without `spell` a truthy return from
-- `run` is all the evidence there is, so use that for steps that are not casts.
-- A spell that fires a different id from the one named (an override) never
-- confirms and times out, which ends the sequence rather than doubling a cast.
--
-- A sequence that has ended stays down until Reset() or `reset` says otherwise.
-- It never restarts itself: that would be a timeout loop.
--
-- States: ready, running, done, aborted, timeout, error.
--
-- Reads no WoW API. Nothing runs unless a rotation builds a sequence.
local unlocker, AA = ...

local Sequence = {}
Sequence.__index = Sequence

-- Sequences with a press in flight. Weak, so an unloaded bundle's sequence is
-- not kept alive by a confirm that will now never come.
local waiting = setmetatable({}, { __mode = "k" })

local function refuse(msg)
    error("AA.Sequence: " .. msg, 3)
end

local function validTimeout(v)
    return type(v) == "number" and v > 0
end

function Sequence:New(opts)
    if type(opts) ~= "table" then refuse("New takes a table") end
    local name = opts.name
    if type(name) ~= "string" or name == "" then refuse("needs a name") end
    local steps = opts.steps
    if type(steps) ~= "table" or #steps == 0 then refuse("'" .. name .. "' needs steps") end

    local fallback = opts.stepTimeout
    if fallback ~= nil and not validTimeout(fallback) then
        refuse("'" .. name .. "' stepTimeout must be a positive number")
    end

    for i = 1, #steps do
        local step = steps[i]
        if type(step) ~= "table" or type(step.name) ~= "string" then
            refuse("'" .. name .. "' step " .. i .. " needs a name")
        end
        if type(step.run) ~= "function" then
            refuse("'" .. name .. "' step '" .. step.name .. "' needs a run function")
        end
        if step.timeout ~= nil and not validTimeout(step.timeout) then
            refuse("'" .. name .. "' step '" .. step.name .. "' timeout must be a positive number")
        end
        if step.timeout == nil and fallback == nil then
            refuse("'" .. name .. "' step '" .. step.name .. "' has no timeout: set stepTimeout")
        end
    end

    return setmetatable({
        name = name,
        steps = steps,
        stepTimeout = fallback,
        abortWhen = opts.abort,
        resetWhen = opts.reset,
        index = 1,
        state = "ready",
        reason = nil,
        stepStarted = 0,
        pending = false,
        pendingId = nil,
    }, Sequence)
end

local function clearPending(seq)
    seq.pending = false
    seq.pendingId = nil
    waiting[seq] = nil
end

local function finish(seq, state, reason)
    clearPending(seq)
    seq.state = state
    seq.reason = reason
    AA.debug.actor("[SEQUENCE] " .. seq.name .. " " .. state .. (reason and (": " .. reason) or ""))
end

local function advance(seq)
    clearPending(seq)
    seq.index = seq.index + 1
    seq.stepStarted = GetTime()
    if seq.index > #seq.steps then
        finish(seq, "done")
    end
end

local function spellIdOf(spell)
    if type(spell) == "table" then return spell.id end
    return spell
end

-- Runs a rotation predicate. Throwing ends the sequence: the alternative is an
-- error through the actor on every tick.
local function ask(seq, fn)
    if not fn then return false end
    local good, res = pcall(fn, seq)
    if not good then
        finish(seq, "error", tostring(res))
        return nil
    end
    return res
end

function Sequence:Reset()
    clearPending(self)
    self.index = 1
    self.state = "ready"
    self.reason = nil
end

function Sequence:Abort(reason)
    if self.state == "running" then
        finish(self, "aborted", reason)
    end
end

-- True means the sequence has control this tick and the rotation should stop
-- here. False means carry on: not started, or ended.
function Sequence:Run()
    if self.state == "error" then
        return false
    end
    if ask(self, self.resetWhen) then
        self:Reset()
    end
    if self.state ~= "ready" and self.state ~= "running" then
        return false
    end

    local abort = ask(self, self.abortWhen)
    if self.state == "error" then return false end
    if abort then
        self:Abort("abort condition")
        return false
    end

    local now = GetTime()
    if self.state == "ready" then
        self.state = "running"
        self.stepStarted = now
    end

    -- Passes over skipped steps. Bounded by the step list.
    while true do
        local step = self.steps[self.index]
        if now - self.stepStarted > (step.timeout or self.stepTimeout) then
            finish(self, "timeout", "step '" .. step.name .. "'")
            return false
        end
        if self.pending then
            return true
        end
        local skip = ask(self, step.skip)
        if self.state == "error" then return false end
        if not skip then break end
        advance(self)
        if self.state == "done" then return false end
    end

    local step = self.steps[self.index]
    local good, res = pcall(step.run, self)
    if not good then
        finish(self, "error", "step '" .. step.name .. "': " .. tostring(res))
        return false
    end
    if res then
        if step.spell ~= nil then
            self.pending = true
            self.pendingId = spellIdOf(step.spell)
            waiting[self] = true
        else
            advance(self)
        end
    end
    return true
end

function Sequence:State() return self.state end
function Sequence:Active() return self.state == "running" end
function Sequence:Reason() return self.reason end

function Sequence:StepName()
    local step = self.steps[self.index]
    return step and step.name or nil
end

local function same(a, b)
    return a == b
end

-- Event arguments are laundered by combatlog.lua. The pcall covers one that was
-- not: a comparison that throws means "cannot tell", which leaves the step to
-- its timeout.
local function matches(a, b)
    local good, res = pcall(same, a, b)
    return good and res == true
end

local function onCastEnded(_, event, unitID, __2, spellID)
    if next(waiting) == nil or not matches(unitID, "player") then
        return
    end
    for seq in pairs(waiting) do
        if seq.pendingId ~= nil and matches(seq.pendingId, spellID) then
            if event == "UNIT_SPELLCAST_SUCCEEDED" then
                advance(seq)
            else
                -- Press it again, on the same step clock.
                clearPending(seq)
            end
        end
    end
end

AA.onEvent(onCastEnded, "UNIT_SPELLCAST_SUCCEEDED")
AA.onEvent(onCastEnded, "UNIT_SPELLCAST_FAILED")
AA.onEvent(onCastEnded, "UNIT_SPELLCAST_FAILED_QUIET")
AA.onEvent(onCastEnded, "UNIT_SPELLCAST_INTERRUPTED")

AA.Sequence = Sequence
