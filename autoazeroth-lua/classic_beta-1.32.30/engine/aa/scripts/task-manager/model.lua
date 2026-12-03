-- aa/scripts/task-manager/model.lua -- the Task Manager QUEUE and RUNNER.
--
-- Owner request 2026-09-15: queue scripts to run one after another, each until a
-- condition (item looted N times, time elapsed, deaths, a real clock time, ...),
-- with actions in between (hearthstone, bank, warband bank, auction house,
-- repair, ...). Uses the user's REAL time.
--
-- This file holds no WoW calls of its own. Everything it asks the game is behind
-- `TM.env` (clock, item counts, deaths, bag space, gold, durability, script
-- control, action runners) -- installed by env.lua in game and faked by
-- tools/test_task_manager.lua offline, so the whole runner state machine is
-- tested without a client.
--
-- === SHAPES ================================================================
-- queue = { loop = bool, steps = { step, ... } }
-- step  = { kind = "script", script = "<slug>", label = "...",
--           mode = "any" | "all",            -- stop when ANY / ALL conditions hold
--           conditions = { cond, ... } }
--       | { kind = "action", action = "<id>", label = "...", arg = <string|number> }
-- cond  = { type = "<id>", value = <number|string>, item = <itemId>, itemName = "..." }
local Host, AA = ...

AA.TaskManager = AA.TaskManager or {}
local TM = AA.TaskManager

local LOG = "Task Manager"

-- ============================================================ catalogues

-- Conditions a SCRIPT step stops on. `unit` is shown next to the value box;
-- `needsItem` asks for an item. Evaluated against a BASELINE taken when the step
-- starts, so "looted 200" means 200 more than you had when it began.
TM.CONDITIONS = {
    { key = "time_elapsed",  label = "Time elapsed",            unit = "minutes" },
    { key = "clock_time",    label = "Real clock time reached", unit = "HH:MM" },
    { key = "item_looted",   label = "Item looted (count)",     unit = "items", needsItem = true },
    { key = "item_total",    label = "Item in bags (total)",    unit = "items", needsItem = true },
    { key = "deaths",        label = "Deaths",                  unit = "deaths" },
    { key = "bags_free",     label = "Free bag slots at most",  unit = "slots" },
    { key = "gold_gained",   label = "Gold gained",             unit = "gold" },
    { key = "durability",    label = "Durability below",        unit = "%" },
    { key = "level",         label = "Character level reached", unit = "level" },
    { key = "script_stopped", label = "Script stopped by itself", unit = "" },
}
TM.CONDITION_BY_KEY = {}
for _, c in ipairs(TM.CONDITIONS) do TM.CONDITION_BY_KEY[c.key] = c end

-- Actions between scripts. Each is run by env.RunAction(id, arg, done) and
-- must call done(ok, message) exactly once; the runner times it out after
-- ACTION_TIMEOUT regardless.
TM.ACTIONS = {
    { key = "hearthstone",    label = "Use Hearthstone" },
    { key = "repair",         label = "Repair (nearest repair vendor)" },
    { key = "sell_junk",      label = "Sell junk (nearest vendor)" },
    { key = "bank_deposit",   label = "Deposit at bank" },
    { key = "warband_deposit", label = "Deposit at warband bank" },
    { key = "auction_house",  label = "Auction house (run Auto Auctionhouse)" },
    { key = "wait",           label = "Wait (minutes)", unit = "minutes" },
    { key = "wait_until",     label = "Wait until clock time", unit = "HH:MM" },
    { key = "stop_bot",       label = "Stop the queue" },
    { key = "swap_character", label = "Swap to character", unit = "character" },
    { key = "logout",         label = "Log out" },
}
TM.ACTION_BY_KEY = {}
for _, a in ipairs(TM.ACTIONS) do TM.ACTION_BY_KEY[a.key] = a end

TM.ACTION_TIMEOUT = 15 * 60       -- s: an action that never reports back is abandoned
TM.SCRIPT_START_GRACE = 10        -- s before "script stopped by itself" can fire

-- ============================================================ helpers

-- "HH:MM" -> minutes after midnight, or nil.
function TM.ParseClock(s)
    local h, m = tostring(s or ""):match("^%s*(%d%d?):(%d%d)%s*$")
    h, m = tonumber(h), tonumber(m)
    if not h or not m or h > 23 or m > 59 then return nil end
    return h * 60 + m
end

-- Has the wall clock passed `target` minutes-after-midnight since `startEpoch`?
-- Handles midnight: a 01:00 target set at 23:00 fires tomorrow, not now.
function TM.ClockReached(target, startEpoch, nowEpoch, dateFn)
    if not (target and startEpoch and nowEpoch) then return false end
    local function mins(epoch)
        local t = dateFn("*t", epoch)
        return t.hour * 60 + t.min
    end
    local startMin = mins(startEpoch)
    local elapsedMin = math.floor((nowEpoch - startEpoch) / 60)
    local wait = (target - startMin) % 1440
    if wait == 0 then wait = 1440 end          -- set at exactly that minute: next day
    return elapsedMin >= wait
end

local function copy(t)
    if type(t) ~= "table" then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = copy(v) end
    return o
end
TM.Copy = copy

-- ============================================================ queue editing

function TM:NewQueue()
    return { loop = false, steps = {} }
end

function TM:Queue()
    if not self.queue then self.queue = self:NewQueue() end
    return self.queue
end

function TM:AddScriptStep(slug, label)
    local q = self:Queue()
    q.steps[#q.steps + 1] = { kind = "script", script = slug, label = label or slug,
                              mode = "any", conditions = {} }
    self:_changed("edit")
    return #q.steps
end

function TM:AddActionStep(action, arg)
    local def = TM.ACTION_BY_KEY[action]
    if not def then return nil end
    local q = self:Queue()
    q.steps[#q.steps + 1] = { kind = "action", action = action, label = def.label, arg = arg }
    self:_changed("edit")
    return #q.steps
end

function TM:AddCondition(stepIndex, ctype, value, item, itemName)
    local step = self:Queue().steps[stepIndex]
    if not (step and step.kind == "script" and TM.CONDITION_BY_KEY[ctype]) then return nil end
    step.conditions[#step.conditions + 1] = { type = ctype, value = value, item = item, itemName = itemName }
    self:_changed("edit")
    return #step.conditions
end

function TM:RemoveCondition(stepIndex, ci)
    local step = self:Queue().steps[stepIndex]
    if not (step and step.conditions and step.conditions[ci]) then return false end
    table.remove(step.conditions, ci)
    self:_changed("edit")
    return true
end

function TM:RemoveStep(i)
    local steps = self:Queue().steps
    if not steps[i] then return false end
    table.remove(steps, i)
    self:_changed("edit")
    return true
end

function TM:MoveStep(i, delta)
    local steps = self:Queue().steps
    local j = i + delta
    if not (steps[i] and steps[j]) then return false end
    steps[i], steps[j] = steps[j], steps[i]
    self:_changed("edit")
    return true
end

-- A step that can never finish is refused at Start, not discovered at 3am.
function TM:Validate()
    local steps = self:Queue().steps
    if #steps == 0 then return false, "The queue is empty." end
    for i, s in ipairs(steps) do
        if s.kind == "script" then
            if not s.script or s.script == "" then return false, ("Step %d has no script."):format(i) end
            if #s.conditions == 0 then
                return false, ("Step %d (%s) has no stop condition -- it would run forever."):format(i, tostring(s.label))
            end
            for _, c in ipairs(s.conditions) do
                local def = TM.CONDITION_BY_KEY[c.type]
                if not def then return false, ("Step %d: unknown condition."):format(i) end
                if def.needsItem and not tonumber(c.item) then
                    return false, ("Step %d: '%s' needs an item that resolved to an id."):format(i, def.label)
                end
                if c.type == "clock_time" and not TM.ParseClock(c.value) then
                    return false, ("Step %d: clock time must be HH:MM."):format(i)
                end
                if c.type ~= "script_stopped" and c.type ~= "clock_time" and not tonumber(c.value) then
                    return false, ("Step %d: '%s' needs a number."):format(i, def.label)
                end
            end
        elseif s.kind == "action" then
            if not TM.ACTION_BY_KEY[s.action] then return false, ("Step %d: unknown action."):format(i) end
            if s.action == "wait" and not tonumber(s.arg) then return false, ("Step %d: wait needs minutes."):format(i) end
            if s.action == "wait_until" and not TM.ParseClock(s.arg) then return false, ("Step %d: wait until needs HH:MM."):format(i) end
            if s.action == "swap_character" and (type(s.arg) ~= "string" or s.arg:gsub("%s", "") == "") then
                return false, ("Step %d: swap to character needs a character name."):format(i)
            end
        else
            return false, ("Step %d: unknown kind."):format(i)
        end
    end
    return true
end

-- ============================================================ listeners

TM._listeners = TM._listeners or {}
function TM:OnChange(fn) self._listeners[#self._listeners + 1] = fn end
function TM:ClearListeners() self._listeners = {} end
function TM:_changed(why)
    if why == "edit" and self.env and self.env.SaveQueue then pcall(self.env.SaveQueue, self:Queue()) end
    for i = 1, #self._listeners do pcall(self._listeners[i], why) end
end

-- ============================================================ conditions

-- Snapshot everything a condition compares against, at step start.
function TM:_baseline(step)
    local env = self.env
    local b = { startEpoch = env.Now(), deaths = env.Deaths(), gold = env.Gold(), items = {} }
    for _, c in ipairs(step.conditions or {}) do
        if c.type == "item_looted" and tonumber(c.item) then
            b.items[tonumber(c.item)] = env.ItemCount(tonumber(c.item))
        end
    end
    return b
end

-- -> met (bool), progress text
function TM:EvalCondition(c, b)
    local env, v = self.env, tonumber(c.value)
    local t = c.type
    if t == "time_elapsed" then
        local mins = (env.Now() - b.startEpoch) / 60
        return v ~= nil and mins >= v, string.format("%.0f/%s min", mins, tostring(c.value))
    elseif t == "clock_time" then
        local target = TM.ParseClock(c.value)
        return TM.ClockReached(target, b.startEpoch, env.Now(), env.Date), "until " .. tostring(c.value)
    elseif t == "item_looted" then
        local id = tonumber(c.item)
        local got = id and (env.ItemCount(id) - (b.items[id] or 0)) or 0
        return v ~= nil and got >= v, string.format("%d/%s %s", got, tostring(c.value), tostring(c.itemName or id))
    elseif t == "item_total" then
        local id = tonumber(c.item)
        local have = id and env.ItemCount(id) or 0
        return v ~= nil and have >= v, string.format("%d/%s %s in bags", have, tostring(c.value), tostring(c.itemName or id))
    elseif t == "deaths" then
        local d = env.Deaths() - (b.deaths or 0)
        return v ~= nil and d >= v, string.format("%d/%s deaths", d, tostring(c.value))
    elseif t == "bags_free" then
        local free = env.FreeBagSlots()
        return v ~= nil and free ~= nil and free <= v, string.format("%s free slots (stop at %s)", tostring(free), tostring(c.value))
    elseif t == "gold_gained" then
        local g = (env.Gold() - (b.gold or 0)) / 10000
        return v ~= nil and g >= v, string.format("%.0f/%s gold", g, tostring(c.value))
    elseif t == "durability" then
        local pct = env.DurabilityPct()
        return v ~= nil and pct ~= nil and pct < v, string.format("durability %s%% (stop under %s)", tostring(pct and math.floor(pct)), tostring(c.value))
    elseif t == "level" then
        local lvl = env.Level()
        return v ~= nil and lvl ~= nil and lvl >= v, string.format("level %s/%s", tostring(lvl), tostring(c.value))
    elseif t == "script_stopped" then
        local grace = (env.Now() - b.startEpoch) >= TM.SCRIPT_START_GRACE
        return grace and not env.ScriptRunning(), "script running"
    end
    return false, "?"
end

-- -> met, { progress text per condition }
function TM:EvalStep(step, b)
    local anyMet, allMet, parts = false, true, {}
    for i, c in ipairs(step.conditions) do
        local ok, met, txt = pcall(self.EvalCondition, self, c, b)
        if not ok then met, txt = false, "error: " .. tostring(met) end
        parts[i] = txt
        anyMet = anyMet or met
        allMet = allMet and met
    end
    if #step.conditions == 0 then return false, parts end
    if step.mode == "all" then return allMet, parts end
    return anyMet, parts
end

-- ============================================================ runner

-- state: idle | running | paused
TM.state = TM.state or "idle"

function TM:IsRunning() return self.state == "running" end

function TM:Start(fromStep)
    if not self.env then return false, "Task Manager environment not installed." end
    local ok, err = self:Validate()
    if not ok then return false, err end
    self.state = "running"
    self.lap = 1
    self._skips = 0
    self:_enter(tonumber(fromStep) or 1)
    AA.Log:Info(LOG, "Queue started (%d steps).", #self:Queue().steps)
    return true
end

function TM:Stop(reason)
    if self.state == "idle" then return end
    local cur = self.current
    self.state = "idle"
    self.current = nil
    if cur and cur.step.kind == "script" then pcall(self.env.StopScript, cur.step.script) end
    AA.Log:Info(LOG, "Queue stopped (%s).", tostring(reason or "user"))
    self:_changed("state")
end

-- Begin step i (or finish / loop past the end).
function TM:_enter(i)
    local steps = self:Queue().steps
    if i > #steps then
        if self:Queue().loop and #steps > 0 then
            self.lap = (self.lap or 1) + 1
            i = 1
        else
            self:Stop("queue finished")
            return
        end
    end
    local step = steps[i]
    local env = self.env
    self.current = { index = i, step = step, startedAt = env.Now(), progress = {} }
    AA.Log:Info(LOG, "Step %d/%d: %s.", i, #steps, tostring(step.label))
    if step.kind == "script" then
        self.current.baseline = self:_baseline(step)
        local ok, err = env.StartScript(step.script)
        if not ok then
            AA.Log:Warn(LOG, "Could not start %s: %s. Skipping the step.", tostring(step.script), tostring(err))
            -- Every step failing to start (a looping queue of broken scripts)
            -- must stop, not recurse forever.
            self._skips = (self._skips or 0) + 1
            if self._skips >= #steps then return self:Stop("no step could start") end
            return self:_enter(i + 1)
        end
        self._skips = 0
    else
        self:_runAction(step)
    end
    self:_changed("step")
end

function TM:_runAction(step)
    local env, cur = self.env, self.current
    if step.action == "stop_bot" then
        return self:Stop("stop step")
    elseif step.action == "wait" then
        cur.waitUntil = env.Now() + (tonumber(step.arg) or 0) * 60
        return
    elseif step.action == "wait_until" then
        cur.waitClock = TM.ParseClock(step.arg)
        return
    end
    cur.actionPending = true
    local token = {}
    cur.actionToken = token
    local ok, err = pcall(env.RunAction, step.action, step.arg, function(success, msg)
        if self.current ~= cur or cur.actionToken ~= token then return end   -- stale
        cur.actionPending = false
        cur.actionResult = { ok = success, msg = msg }
        AA.Log:Info(LOG, "Action %s %s%s.", tostring(step.action), success and "done" or "failed",
            msg and (": " .. tostring(msg)) or "")
    end)
    if not ok then
        cur.actionPending = false
        cur.actionResult = { ok = false, msg = tostring(err) }
    end
end

-- Called ~1/s. Advances when the current step is complete.
function TM:Tick()
    if self.state ~= "running" or not self.current then return end
    local cur, env = self.current, self.env
    local step = cur.step
    if step.kind == "script" then
        -- The bot stopped OUTSIDE the queue (user pressed Stop, a safety limit,
        -- the script halted itself) and the step does not treat that as its stop
        -- condition: stop the queue rather than silently start the next script
        -- the user may have just stopped on purpose.
        if not env.ScriptRunning() and (env.Now() - cur.startedAt) >= TM.SCRIPT_START_GRACE then
            local handles = false
            for _, c in ipairs(step.conditions) do if c.type == "script_stopped" then handles = true end end
            if not handles then return self:Stop("the bot was stopped outside the queue") end
        end
        local met, parts = self:EvalStep(step, cur.baseline)
        cur.progress = parts
        if met then
            AA.Log:Info(LOG, "Step %d done: %s.", cur.index, table.concat(parts, "; "))
            pcall(env.StopScript, step.script)
            return self:_enter(cur.index + 1)
        end
    else
        if cur.waitUntil then
            cur.progress = { string.format("%.0f s left", math.max(0, cur.waitUntil - env.Now())) }
            if env.Now() >= cur.waitUntil then return self:_enter(cur.index + 1) end
        elseif cur.waitClock then
            cur.progress = { "until " .. tostring(step.arg) }
            if TM.ClockReached(cur.waitClock, cur.startedAt, env.Now(), env.Date) then return self:_enter(cur.index + 1) end
        elseif cur.actionPending then
            cur.progress = { "running..." }
            if env.Now() - cur.startedAt > TM.ACTION_TIMEOUT then
                AA.Log:Warn(LOG, "Action %s timed out, continuing.", tostring(step.action))
                cur.actionToken = nil
                pcall(env.CancelAction, step.action)
                return self:_enter(cur.index + 1)
            end
        else
            -- A failed action does not stall the queue: it is logged and skipped.
            return self:_enter(cur.index + 1)
        end
    end
    self:_changed("tick")
end

return TM
