-- aa/systems/slave_gate.lua
-- AA.SlaveGate -- quest gates for slave mode: the wire forms of the gate link
-- codes (Q, QD, W) and the master's gate state machine.
-- Pure: no game API calls; the clock is injected (a function returning seconds).
-- Wire: Q  = kind|qid|giver     kind accept | turnin
--       QD = qid|state          state have | na | fail
--       W  = secs               1..300, "I need longer" (an errand in progress)
local Host, AA = ...

local G = { name = "SlaveGate" }
local GATE_TIMEOUT, MAX_ERRAND, GIVER_MAX = 90, 300, 40
G.GATE_TIMEOUT, G.MAX_ERRAND = GATE_TIMEOUT, MAX_ERRAND
local KINDS = { accept = true, turnin = true }
local STATES = { have = true, na = true, fail = true }

local function qidOf(v)
    v = tonumber(v)
    if not v or v < 1 or v ~= math.floor(v) then return nil end
    return v
end

-- A giver name: a non-empty string, no '|' or control characters, at most 40 chars.
local function cleanGiver(s)
    if type(s) ~= "string" or s == "" then return nil end
    if s:find("[%c|]") then return nil end
    return s:sub(1, GIVER_MAX)
end

local function split(arg, n)
    if type(arg) ~= "string" then return nil end
    local f = {}
    for x in (arg .. "|"):gmatch("([^|]*)|") do f[#f + 1] = x end
    if #f ~= n then return nil end
    return f
end

function G.PackQ(kind, qid, giver)
    if not KINDS[kind] then return nil end
    qid = qidOf(qid)
    giver = cleanGiver(giver)
    if not qid or not giver then return nil end
    return ("%s|%d|%s"):format(kind, qid, giver)
end

function G.UnpackQ(arg)
    local f = split(arg, 3)
    if not f or not KINDS[f[1]] or not f[2]:match("^%d+$") then return nil end
    local qid, giver = qidOf(f[2]), cleanGiver(f[3])
    if not qid or not giver then return nil end
    return { kind = f[1], qid = qid, giver = giver }
end

function G.PackQD(qid, state)
    qid = qidOf(qid)
    if not qid or not STATES[state] then return nil end
    return ("%d|%s"):format(qid, state)
end

function G.UnpackQD(arg)
    local f = split(arg, 2)
    if not f or not f[1]:match("^%d+$") or not STATES[f[2]] then return nil end
    local qid = qidOf(f[1])
    if not qid then return nil end
    return { qid = qid, state = f[2] }
end

local function secsOf(v)
    v = tonumber(v)
    if not v or v < 1 or v > MAX_ERRAND then return nil end
    return v
end

function G.PackW(secs)
    secs = secsOf(secs)
    if not secs then return nil end
    return ("%d"):format(math.floor(secs))
end

function G.UnpackW(arg)
    if type(arg) ~= "string" or not arg:match("^%d+$") then return nil end
    return secsOf(arg)
end

-- === MASTER GATE ===========================================================
local Gate = {}
Gate.__index = Gate

function G.new(clock)
    local g = setmetatable({ clock = type(clock) == "function" and clock or function() return 0 end }, Gate)
    g:_reset()
    return g
end

function Gate:_reset()
    self.isOpen, self.kind, self.qid, self.giver = false, nil, nil, nil
    self.names, self.answers, self.extra, self.timedOut = {}, {}, {}, {}
    self.openedAt = 0
end

function Gate:Open(kind, qid, giver, linkedNames)
    self:_reset()
    self.kind, self.qid, self.giver = kind, qid, giver
    self.openedAt = self.clock()
    local seen = {}
    for _, n in ipairs(type(linkedNames) == "table" and linkedNames or {}) do
        if type(n) == "string" and n ~= "" and not seen[n] then
            seen[n] = true
            self.names[#self.names + 1] = n
        end
    end
    self.isOpen = #self.names > 0
end

local function listed(self, name)
    for _, n in ipairs(self.names) do if n == name then return true end end
    return false
end

function Gate:Answer(name, qid, state)
    if not self.isOpen or qid ~= self.qid or not STATES[state] or not listed(self, name) then return end
    self.answers[name] = state
end

function Gate:Extend(name, secs)
    if not self.isOpen or not listed(self, name) then return end
    secs = tonumber(secs)
    if not secs or secs <= 0 then return end
    self.extra[name] = math.min(MAX_ERRAND, (self.extra[name] or 0) + secs)
end

local function deadline(self, name)
    return self.openedAt + GATE_TIMEOUT + (self.extra[name] or 0)
end

-- Unanswered names split into still-waiting and timed-out at the clock's now.
local function pending(self)
    local now = self.clock()
    local waiting, late = {}, {}
    for _, n in ipairs(self.names) do
        if not self.answers[n] then
            if now > deadline(self, n) then late[#late + 1] = n else waiting[#waiting + 1] = n end
        end
    end
    return waiting, late
end

function Gate:Close(reason)
    self.isOpen = false
    self.closeReason = reason
end

function Gate:Unlink(name)
    if not self.isOpen or not listed(self, name) then return end
    for i, n in ipairs(self.names) do
        if n == name then table.remove(self.names, i) break end
    end
    self.answers[name], self.extra[name] = nil, nil
    local waiting, late = pending(self)
    if #waiting == 0 and #late == 0 then self:Close("unlinked") end
end

function Gate:Holding(selfDone)
    if not self.isOpen then return false end
    local waiting, late = pending(self)
    -- Nobody left to wait for (all answered, or every unanswered one is past its
    -- deadline): close, whether or not the master's own part was ever observed.
    -- The gate's own clock is the only bound on a hold.
    if #waiting == 0 then
        self.timedOut = late
        self:Close(#late > 0 and "timeout" or "answered")
        return false
    end
    if selfDone ~= true then return false end
    return true
end

function Gate:Status()
    local waiting, late = {}, self.timedOut
    if self.isOpen then waiting, late = pending(self) end
    local done = 0
    for _, n in ipairs(self.names) do if self.answers[n] then done = done + 1 end end
    return { open = self.isOpen, kind = self.kind, qid = self.qid, giver = self.giver,
             waiting = waiting, done = done, total = #self.names, timedOut = late }
end

-- === SLAVE ERRAND =========================================================
-- One quest-gate errand: walk to the giver, accept or hand in, answer once.
-- A pure state machine over an injected env seam table (see NewErrand).
-- A nil from any seam is "unknown, keep working", never a negative answer.
local GATE_WORK_SECS, FIND_SECS, PANEL_SECS, CLOSE_ENOUGH, DEAD_SECS = 60, 10, 8, 2.5, 3
G.GATE_WORK_SECS = GATE_WORK_SECS
local Errand = {}
Errand.__index = Errand

-- Every seam must return nil when its value is unreadable (never false): the
-- real QuestInteraction InLog/Completed/ReadyForTurnIn collapse errors to false,
-- so the wiring must wrap them (pcall, nil on error) before plugging them in.
function G.NewErrand(env)
    return setmetatable({ env = type(env) == "table" and env or {}, active = false }, Errand)
end

-- Call a seam inside a pcall; a missing or throwing seam reads as nil.
local function seam(self, name, ...)
    local f = self.env[name]
    if type(f) ~= "function" then return nil end
    local ok, a, b = pcall(f, ...)
    if not ok then return nil end
    return a, b
end

-- A nil clock reads as unknown: Tick keeps working without answering, so the
-- wiring must supply a working now() (a permanently nil clock never times out).
local function clockOf(self)
    local t = seam(self, "now")
    return tonumber(t)
end

function Errand:Active() return self.active end

local function finish(self, state)
    self.active = false
    return state
end

function Errand:Abort()
    if self.active then seam(self, "stop") end
    self.active = false
end

function Errand:Begin(kind, qid, giver)
    if not KINDS[kind] then return nil end
    qid = qidOf(qid)
    if not qid then return nil end
    if self.active then
        if self.qid == qid then return nil end
        seam(self, "stop")
    end
    self.kind, self.qid, self.giver = kind, qid, giver
    self.active = true
    local t = clockOf(self) or 0
    self.startAt, self.seenAt, self.panelAt = t, t, nil
    self.interacted, self.heldAt, self.deadSince = nil, nil, nil
    self.inRange, self.tooFar = false, false
    local completed = seam(self, "completed", qid)
    local inLog = seam(self, "inLog", qid)
    if kind == "accept" then
        if completed == true then return finish(self, "na") end
        if inLog == true then return finish(self, "have") end
    else
        if completed == true then return finish(self, "have") end
        if inLog == false then return finish(self, "na") end
        if inLog == true and seam(self, "ready", qid) == false then return finish(self, "na") end
    end
    return nil
end

function Errand:_done()
    if self.kind == "accept" then return seam(self, "inLog", self.qid) == true end
    return seam(self, "completed", self.qid) == true
end

function Errand:Tick()
    if not self.active then return nil end
    local ok, r = pcall(self._step, self)
    if not ok then return nil end
    return r
end

function Errand:_step()
    local now = clockOf(self)
    if not now then return nil end
    if self:_done() then seam(self, "stop") return finish(self, "have") end
    -- an accept whose completed flag only became readable after Begin: nothing to accept
    if self.kind == "accept" and not self.interacted and seam(self, "completed", self.qid) == true then
        seam(self, "stop")
        return finish(self, "na")
    end
    -- A hold (combat or death) is not work: the 60 s budget stops while held, and
    -- the stop is asked ONCE when the hold starts (a stop every tick would cancel the
    -- fight's own approach leg). Dead for DEAD_SECS: the slave is "na" and catches up.
    local dead = seam(self, "dead") == true
    local held = dead or seam(self, "inCombat") == true
    if dead then
        self.deadSince = self.deadSince or now
        if now - self.deadSince >= DEAD_SECS then seam(self, "stop") return finish(self, "na") end
    else
        self.deadSince = nil
    end
    if held then
        if not self.heldAt then self.heldAt = now seam(self, "stop") end
        self.seenAt = now
        return nil
    end
    if self.heldAt then
        self.startAt = self.startAt + (now - self.heldAt)
        self.heldAt = nil
    end
    if now - self.startAt >= GATE_WORK_SECS then seam(self, "stop") return finish(self, "fail") end
    local unit = seam(self, "findUnit", self.giver)
    if not unit then
        if now - self.seenAt >= FIND_SECS then seam(self, "stop") return finish(self, "na") end
        return nil
    end
    self.seenAt = now
    local d = tonumber((seam(self, "dist", unit)))
    if not d or d > CLOSE_ENOUGH then
        seam(self, "walk", unit)
        self.panelAt = nil
        self.inRange, self.tooFar = false, false
        return nil
    end
    -- Stop ONCE on entering range (a stop every tick would clear the walk
    -- throttle and re-ask the nav at 4 Hz when interact keeps saying toofar).
    if not self.inRange then
        self.inRange = true
        seam(self, "stop")
    end
    local fired, why = seam(self, "interact", unit)
    self.interacted = true
    if fired == false and (why == "toofar" or why == "noptr") then
        -- interact refused (3D range, or no object pointer yet): keep walking
        -- on the walk throttle, never stand still
        self.tooFar = true
        seam(self, "walk", unit)
        self.panelAt = nil
        return nil
    end
    if self.tooFar then
        -- the walk got us close enough: stand still now
        self.tooFar = false
        seam(self, "stop")
    end
    local advanced, panelUp = seam(self, "advance", self.qid)
    if panelUp == true and advanced ~= true then
        self.panelAt = self.panelAt or now
        if now - self.panelAt >= PANEL_SECS then return finish(self, "fail") end
    else
        self.panelAt = nil
    end
    return nil
end

AA.SlaveGate = G
return G
