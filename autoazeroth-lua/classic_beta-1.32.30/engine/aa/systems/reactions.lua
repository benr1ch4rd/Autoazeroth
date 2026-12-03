-- aa/systems/reactions.lua -- an enemy spell on a timer gets a declared answer.
--
-- A rule says: when this spell is about to land, inside this window, cast this
-- spell of ours on this unit. The timers are the ones we already have: the
-- encounter timeline, the boss-mod bars, the tank-buster and party-damage
-- trackers, and enemy casts. Design: docs/superpowers/specs/2026-10-31-reaction-system-design.md
--
-- OFF BY DEFAULT, Settings > Combat > "Reactions" (combat.reactions). While it is
-- off, Tick is one config read and no event frame exists. No rule ships.
-- Reactions.EXAMPLE shows the format and can never be registered.
--
-- A DEFENSIVE NEVER DOUBLES. A cast sent is PENDING until the cast events answer.
-- A landing starts the LOCKOUT, on the spell and on the rule's group. No answer
-- is UNCONFIRMED, not failed, and takes the lockout too: a lost event must not
-- cost a second cooldown.
--
-- A ROTATION DOES NOT DOUBLE IT EITHER. From firing to the end of the lockout the
-- response spell is HELD: ShouldCast in aa/ported/utils/Spell.lua refuses it to
-- everything but this file and a manual cast. A failed cast releases it. The holds
-- are on the engine table as reactionHolds, nil when there are none.
--
-- A NIL IS A QUESTION. An instance, spec, timer or target that does not read is
-- "not now, ask again". Nothing is cast on a guess.
--
-- SECRETS. Every spell id and timer goes through plainNum before it is compared
-- or used as a key. There is no flavour gate, on purpose: classic_beta hands out
-- secrets too (.claude/skills/midnight-secret-taint/SKILL.md).
--
-- Reads and actions go through `_env` at the bottom, so every rule here runs
-- offline (tools/test_reactions.lua). Tick runs inside the engine tick, so
-- nothing here may throw into it.
--
-- Unrelated to aa/ported/helpers/reaction-tracker.lua, which learns enemy kick
-- timing for fake-casting.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local Reactions = {}

Reactions.POLL_S = 0.1              -- timers are read this often
Reactions.PENDING_S = 1.5           -- how long a sent cast waits for its event, plus cast time
Reactions.DEFAULT_LOCKOUT_S = 5     -- used when a rule gives no lockout
Reactions.RETRY_S = 0.25            -- the wait after a definite failure
Reactions.SPENT_PAD_S = 1           -- a fired rule stays spent this long past the impact
Reactions.HELD_SAY_S = 5            -- one "held" line per reason per this long
Reactions.AUDIT_RING = 50           -- audit entries kept

Reactions.SOURCES = { timeline = true, bar = true, cast = true }
Reactions.PICKERS = { self = true, tank = true, target = true, lowest = true, source = true }

-- The format, for whoever writes the first real rule. Spell id 0 fails Validate,
-- so this can never run. Real ids come from research, not from a guess.
Reactions.EXAMPLE = {
    id = "example_disabled",
    description = "Example only: the shape of a rule. Never registered.",
    enabled = false,
    instance = 0,
    trigger = { spell = 0, source = "timeline" },
    window = { before = 2.0, after = 0 },
    response = { spell = 0, target = "self", group = "major", lockout = 8 },
}

-- === LAUNDERING ============================================================

local function launderNum(v)
    local unwrap = AA.UnwrapNum
    if unwrap then v = unwrap(v) end
    if issecretvalue and issecretvalue(v) then return nil end
    if type(v) == "number" then return v end
    return nil
end

local function plainNum(v)
    local ok, n = pcall(launderNum, v)
    if ok then return n end
    return nil
end

local function launderText(v)
    local unwrap = AA.Unwrap
    if unwrap then v = unwrap(v) end
    if issecretvalue and issecretvalue(v) then return nil end
    if type(v) == "string" then return v end
    return nil
end

local function plainText(v)
    local ok, s = pcall(launderText, v)
    if ok then return s end
    return nil
end

-- === RULES =================================================================

local function isId(v)
    return type(v) == "number" and v > 0 and v == math.floor(v)
end

-- A number or a non-empty list of numbers, as a set; nil if it is neither.
local function idSet(v)
    if isId(v) then return { [v] = true } end
    if type(v) ~= "table" or #v == 0 then return nil end
    local out = {}
    for _, id in ipairs(v) do
        if not isId(id) then return nil end
        out[id] = true
    end
    return out
end

function Reactions:Validate(rule)
    if type(rule) ~= "table" then return false, "not a table" end
    if type(rule.id) ~= "string" or not rule.id:match("^[%w_]+$") then
        return false, "id must be letters, digits and underscores"
    end
    if type(rule.description) ~= "string" or rule.description == "" then
        return false, "no description"
    end
    if rule.instance ~= nil and not idSet(rule.instance) then return false, "bad instance" end
    if rule.spec ~= nil and not idSet(rule.spec) then return false, "bad spec" end

    local trigger, window, response = rule.trigger, rule.window, rule.response
    if type(trigger) ~= "table" or not idSet(trigger.spell) then return false, "bad trigger spell" end
    if trigger.source ~= nil and not self.SOURCES[trigger.source] then return false, "bad trigger source" end

    if type(window) ~= "table" or type(window.before) ~= "number" or window.before < 0 then
        return false, "bad window"
    end
    if window.after ~= nil and (type(window.after) ~= "number" or window.after < 0) then
        return false, "bad window"
    end

    if type(response) ~= "table" or not idSet(response.spell) then return false, "bad response spell" end
    if not self.PICKERS[response.target] then return false, "bad response target" end
    if response.group ~= nil and type(response.group) ~= "string" then return false, "bad group" end
    if response.lockout ~= nil and (type(response.lockout) ~= "number" or response.lockout < 0) then
        return false, "bad lockout"
    end
    if response.options ~= nil and type(response.options) ~= "table" then return false, "bad options" end
    return true
end

local function compile(rule)
    local entry = {
        rule = rule,
        triggers = idSet(rule.trigger.spell),
        responses = idSet(rule.response.spell),
        instances = rule.instance and idSet(rule.instance) or nil,
        specs = rule.spec and idSet(rule.spec) or nil,
        keys = {},
    }
    for id in pairs(entry.responses) do entry.keys["spell:" .. id] = true end
    if rule.response.group then entry.keys["group:" .. rule.response.group] = true end
    return entry
end

-- Adds or replaces by id. A rule that fails is refused and the rest still load.
function Reactions:Register(rules)
    local allGood = true
    for _, rule in ipairs(rules) do
        local good, why = self:Validate(rule)
        if good then
            local entry = compile(rule)
            local at = self._index[rule.id]
            if at then
                self._rules[at] = entry
            else
                self._rules[#self._rules + 1] = entry
                self._index[rule.id] = #self._rules
            end
        else
            allGood = false
            self._env.warn(string.format("rule %s refused: %s",
                tostring(type(rule) == "table" and rule.id or rule), tostring(why)))
        end
    end
    return allGood
end

function Reactions:Rules()
    local out = {}
    for i, entry in ipairs(self._rules) do out[i] = entry.rule end
    return out
end

function Reactions:Clear()
    self._rules = {}
    self._index = {}
end

function Reactions:_ruleOn(entry)
    local override = self._env.override(entry.rule.id)
    if override ~= nil then return override == true end
    return entry.rule.enabled == true
end

-- A tagged rule whose tag does not read is not active: not now, ask again.
function Reactions:_matches(entry, state)
    if entry.instances and not (state.mapID and entry.instances[state.mapID]) then return false end
    if entry.specs and not (state.specID and entry.specs[state.specID]) then return false end
    return self:_ruleOn(entry)
end

function Reactions:_active(state)
    local active = {}
    local want = { ids = {} }
    for _, entry in ipairs(self._rules) do
        if self:_matches(entry, state) then
            active[#active + 1] = entry
            for id in pairs(entry.triggers) do want.ids[id] = true end
            local source = entry.rule.trigger.source
            if source then
                want[source] = true
            else
                want.timeline, want.bar, want.cast = true, true, true
            end
        end
    end
    return active, want
end

function Reactions:ActiveCount(state)
    local active = self:_active(state)
    return #active
end

-- === AUDIT =================================================================

local function words(kind, f)
    local head = string.format("%s %s", tostring(f.rule), kind)
    if kind == "fired" then
        return string.format("%s: %s on %s for %s (%s, %.1fs)", head, tostring(f.response),
            tostring(f.target), tostring(f.trigger), tostring(f.source), f.remaining or 0)
    end
    local out = head
    if f.response then out = out .. ": " .. tostring(f.response) end
    if f.detail then out = out .. " -- " .. tostring(f.detail) end
    return out
end

function Reactions:_record(kind, fields, quiet)
    fields.kind = kind
    fields.at = self._env.now()
    fields.text = words(kind, fields)
    local audit = self._audit
    audit[#audit + 1] = fields
    if #audit > self.AUDIT_RING then table.remove(audit, 1) end
    if not quiet then
        self._env.say(self._env.debugOn() and true or false, fields.text)
    end
end

function Reactions:Audit()
    return self._audit
end

function Reactions:Pending()
    return self._pending
end

function Reactions:_held(entry, reason, now)
    if entry.heldWhy == reason and entry.heldAt and (now - entry.heldAt) < self.HELD_SAY_S then
        return
    end
    entry.heldWhy, entry.heldAt = reason, now
    self:_record("held", { rule = entry.rule.id, response = self:_responseName(entry), detail = reason })
end

function Reactions:_responseName(entry)
    local spell = entry.rule.response.spell
    return self._env.spellName(type(spell) == "table" and spell[1] or spell)
end

-- === PENDING AND LOCKOUT ===================================================

function Reactions:_blockedBy(entry, now)
    for key in pairs(entry.keys) do
        for _, p in ipairs(self._pending) do
            if p.entry.keys[key] then return "pending " .. p.entry.rule.id end
        end
        local untilAt = self._locks[key]
        if untilAt and now < untilAt then
            return string.format("lockout %.1fs", untilAt - now)
        end
    end
    return nil
end

-- Returns when the rule's lockout ends.
function Reactions:_lock(entry, now)
    local lockout = entry.rule.response.lockout or self.DEFAULT_LOCKOUT_S
    local untilAt = now + lockout
    for key in pairs(entry.keys) do
        if not self._locks[key] or self._locks[key] < untilAt then
            self._locks[key] = untilAt
        end
    end
    return untilAt
end

-- A hold only exists after a Reaction fired, so the spell's own rotation is never
-- blocked by a cast of its own.
function Reactions:_hold(entry, untilAt)
    local holds = self._holds
    if not holds then
        holds = {}
        self._holds = holds
        self._env.publishHolds(holds)
    end
    for id in pairs(entry.responses) do holds[id] = untilAt end
end

function Reactions:_dropHoldsIfEmpty()
    if self._holds and next(self._holds) == nil then
        self._holds = nil
        self._env.publishHolds(nil)
    end
end

function Reactions:_release(entry)
    local holds = self._holds
    if not holds then return end
    for id in pairs(entry.responses) do holds[id] = nil end
    self:_dropHoldsIfEmpty()
end

function Reactions:_expireHolds(now)
    local holds = self._holds
    if not holds then return end
    for id, untilAt in pairs(holds) do
        if now >= untilAt then holds[id] = nil end
    end
    self:_dropHoldsIfEmpty()
end

function Reactions:_begin(entry, hit, now, castTime)
    local deadline = now + self.PENDING_S + (plainNum(castTime) or 0)
    self._pending[#self._pending + 1] = {
        entry = entry,
        at = now,
        deadline = deadline,
        trigger = hit.spellID,
    }
    entry.spentUntil = now + hit.remaining + (entry.rule.window.after or 0) + self.SPENT_PAD_S
    self:_hold(entry, deadline)
end

function Reactions:_expire(now)
    self:_expireHolds(now)
    for i = #self._pending, 1, -1 do
        local p = self._pending[i]
        if now >= p.deadline then
            table.remove(self._pending, i)
            self:_hold(p.entry, self:_lock(p.entry, now))
            self:_record("unconfirmed", {
                rule = p.entry.rule.id,
                response = self:_responseName(p.entry),
                detail = "no cast event came back; locked out in case it landed",
            })
        end
    end
end

function Reactions:_pendingFor(id)
    for i, p in ipairs(self._pending) do
        if p.entry.responses[id] then return i, p end
    end
end

-- kind is "landed" or "failed". An id that does not launder answers nothing, so
-- a pending cast runs on to "unconfirmed".
function Reactions:OnCastEvent(kind, rawId)
    local id = plainNum(rawId)
    if not id then return end
    local now = self._env.now()
    local at, p = self:_pendingFor(id)

    if kind == "landed" then
        if p then
            table.remove(self._pending, at)
            self:_hold(p.entry, self:_lock(p.entry, now))
            self:_record("landed", {
                rule = p.entry.rule.id,
                response = self:_responseName(p.entry),
                detail = string.format("%.1fs after firing", now - p.at),
            })
        end
        -- Every rule on this spell, so a rotation's own cast blocks them too.
        for _, entry in ipairs(self._rules) do
            if entry.responses[id] then self:_lock(entry, now) end
        end
    elseif kind == "failed" and p then
        table.remove(self._pending, at)
        self:_release(p.entry)
        p.entry.spentUntil = nil
        p.entry.retryAt = now + self.RETRY_S
        self:_record("failed", { rule = p.entry.rule.id, response = self:_responseName(p.entry) })
    end
end

-- === STEP ==================================================================

function Reactions:_clean(rows)
    local out = {}
    for _, row in ipairs(rows or {}) do
        local id = plainNum(row.spellID)
        local remaining = plainNum(row.remaining)
        if id and id > 0 and remaining then
            out[#out + 1] = {
                spellID = id,
                remaining = remaining,
                source = row.source,
                enemy = row.enemy,
                name = plainText(row.name),
            }
        end
    end
    return out
end

local function inWindow(rule, remaining)
    local window = rule.window
    return remaining <= window.before and remaining >= -(window.after or 0)
end

-- True once a cast went out, which ends this poll.
function Reactions:_try(entry, hit, now)
    local env = self._env
    local rule = entry.rule

    local blocked = self:_blockedBy(entry, now)
    if blocked then
        self:_held(entry, blocked, now)
        return false
    end

    local pickOk, found, target = pcall(env.pick, rule.response.target, hit)
    if not pickOk then
        self:_held(entry, "target read failed", now)
        return false
    end
    if not found then
        self:_held(entry, "no " .. rule.response.target .. " to cast on", now)
        return false
    end

    -- A throw may have come after the cast went out, so it counts as sent.
    local callOk, sent, why, castTime = pcall(env.cast, rule, target, hit)
    if not callOk then
        self._lastError = tostring(sent)
        sent = true
    end
    if not sent then
        self:_held(entry, why or "refused", now)
        return false
    end

    self:_begin(entry, hit, now, castTime)
    self:_record("fired", {
        rule = rule.id,
        response = self:_responseName(entry),
        target = rule.response.target,
        trigger = string.format("%s [%d]", hit.name or env.spellName(hit.spellID), hit.spellID),
        source = hit.source,
        remaining = hit.remaining,
    })
    return true
end

function Reactions:_step()
    local env = self._env
    local now = env.now()

    if not self._listening then
        self._listening = true
        env.listen(function(kind, id) pcall(self.OnCastEvent, self, kind, id) end)
    end

    self:_expire(now)

    if self._polledAt and (now - self._polledAt) < self.POLL_S then return end
    self._polledAt = now

    local state = env.read()
    if not state then return end

    local active, want = self:_active(state)
    if #active == 0 then return end

    local hits = self:_clean(env.hits(want))
    if #hits == 0 then return end

    for _, entry in ipairs(active) do
        if now >= (entry.spentUntil or 0) and now >= (entry.retryAt or 0) then
            local rule = entry.rule
            local source = rule.trigger.source
            for _, hit in ipairs(hits) do
                if entry.triggers[hit.spellID]
                        and (not source or source == hit.source)
                        and inWindow(rule, hit.remaining) then
                    if self:_try(entry, hit, now) then return end
                    break
                end
            end
        end
    end
end

function Reactions:_forget()
    self._pending = {}
    self._locks = {}
    self._holds = nil
    self._env.publishHolds(nil)
    self._polledAt = nil
    self._wasOn = false
    for _, entry in ipairs(self._rules or {}) do
        entry.spentUntil, entry.retryAt, entry.heldWhy, entry.heldAt = nil, nil, nil, nil
    end
end

function Reactions:Tick()
    local read, on = pcall(self._env.enabled)
    if not (read and on) then
        if self._wasOn then self:_forget() end
        return
    end
    self._wasOn = true
    local good, err = pcall(self._step, self)
    if not good then self._lastError = tostring(err) end
end

function Reactions:Reset()
    self:_forget()
    self._audit = {}
    self._listening = nil
    self._lastError = nil
end

-- === COMMAND ===============================================================

function Reactions:Command(input)
    local cmd, arg = tostring(input or ""):match("^%s*reactions%s*(%a*)%s*(%S*)%s*$")
    if not cmd then return end
    local env = self._env
    local function tell(text) env.say(true, text) end

    if cmd == "on" or cmd == "off" then
        if not self._index[arg] then
            tell("no rule called " .. arg)
            return
        end
        env.setOverride(arg, cmd == "on")
        tell(arg .. " " .. cmd)
    elseif cmd == "list" then
        for _, entry in ipairs(self._rules) do
            tell(string.format("%s [%s] %s", entry.rule.id,
                self:_ruleOn(entry) and "on" or "off", entry.rule.description))
        end
        if #self._rules == 0 then tell("no rules loaded") end
    elseif cmd == "log" then
        local audit = self._audit
        for i = math.max(1, #audit - 9), #audit do tell(audit[i].text) end
        if #audit == 0 then tell("nothing recorded") end
    elseif cmd == "" or cmd == "status" then
        tell(string.format("%s, %d rule(s), %d pending, last error: %s",
            env.enabled() and "on" or "off", #self._rules, #self._pending,
            tostring(self._lastError or "none")))
    else
        tell("usage: /aa reactions [status|list|log|on <id>|off <id>]")
    end
end

-- === ENV ===================================================================

local function loggable(on, text)
    local L = AA.Log
    if not (L and L.Info and L.Debug) then return end
    if on then L:Info("Reaction", "%s", text) else L:Debug("Reaction", "%s", text) end
end

local function barRows(list, now, add)
    for _, bar in ipairs(list or {}) do
        local at = plainNum(bar.damageTime)
        if at then add(bar.spellID, at - now, "bar", bar.enemy, bar.spellName) end
    end
end

local BAR_READS = {
    bigwigs = "checkBigWigsAll",
    blizzard = "checkBlizzardAll",
    dbm = "checkDBMAll",
}

local function readBars(E, add)
    local now = plainNum(E.time)
    if not now then return end
    local name = BAR_READS[E.saved and E.saved.pve_integration]
    if name then
        local good, list = pcall(E[name])
        if good then barRows(list, now, add) end
    end
    -- Each tracker alone: PartyDamageAll answers {} for a healer without auto
    -- bloom, and that says nothing about the bars read above.
    for _, tracker in ipairs({ "TankBusterAll", "PartyDamageAll" }) do
        local good, list = pcall(E[tracker])
        if good then barRows(list, now, add) end
    end
end

local function timelineRow(T, Enum, id, add)
    if T.GetEventState(id) ~= Enum.EncounterTimelineEventState.Active then return end
    if T.IsEventBlocked(id) then return end
    local info = T.GetEventInfo(id)
    if not info or info.source ~= Enum.EncounterTimelineEventSource.Encounter then return end
    add(info.spellID, T.GetEventTimeRemaining(id), "timeline", nil, info.spellName)
end

-- The engine's proxy launders everything here but GetEventTimeRemaining, and _clean
-- launders that. A throw loses the one event.
local function readTimeline(add)
    local host = AA.EngineHost
    local env = host and host.ENV
    local T = env and env.C_EncounterTimeline
    local Enum = env and env.Enum
    if not (T and Enum) then return end
    local list = T.GetEventList()
    for _, id in ipairs(list or {}) do
        pcall(timelineRow, T, Enum, id, add)
    end
end

local function castRow(unit, ids, add)
    local castID = plainNum(unit.castID)
    if castID and ids[castID] then
        add(castID, unit.castRemains, "cast", unit)
        return
    end
    local channelID = plainNum(unit.channelID)
    if channelID and ids[channelID] then
        add(channelID, 0, "cast", unit)
    end
end

local function readCasts(E, want, add)
    local enemies = E.enemies
    if not enemies then return end
    enemies.loop(function(unit)
        pcall(castRow, unit, want.ids, add)
    end)
end

local function lowestFriend(E)
    local best, bestHp
    E.fgroup.loop(function(friend)
        local read, hp = pcall(function()
            if friend.dead then return nil end
            return plainNum(friend.hp)
        end)
        if read and hp and (not bestHp or hp < bestHp) then
            best, bestHp = friend, hp
        end
    end)
    return best
end

local function copyOptions(rule)
    local out = {}
    for k, v in pairs(rule.response.options or {}) do out[k] = v end
    return out
end

local spellObjects = {}

Reactions._env = {
    now = function() return (GetTime and GetTime()) or 0 end,

    enabled = function()
        local C = AA.Config
        return (C and C:Get("combat.reactions", false)) == true
    end,

    debugOn = function()
        local C = AA.Config
        return C and C:Get("combat.rotation_debug", false) and true or false
    end,

    -- nil holds every rule this poll.
    read = function()
        local E = AA.Engine
        local player = E and E.player
        if not player then return nil end
        if player.dead or player.mounted then return nil end
        return { mapID = plainNum(E.mapID), specID = plainNum(player.specID) }
    end,

    hits = function(want)
        local E = AA.Engine
        local rows = {}
        local function add(spellID, remaining, source, enemy, name)
            rows[#rows + 1] = { spellID = spellID, remaining = remaining, source = source,
                                enemy = enemy, name = name }
        end
        if E and want.bar then pcall(readBars, E, add) end
        if want.timeline then pcall(readTimeline, add) end
        if E and want.cast then pcall(readCasts, E, want, add) end
        return rows
    end,

    -- found, unit. "self" is found with no unit: spell:Cast then has no target.
    pick = function(name, hit)
        local E = AA.Engine
        if name == "self" then return true, nil end
        local unit
        if name == "tank" then
            unit = E.tank
        elseif name == "target" then
            unit = E.target
        elseif name == "source" then
            unit = hit.enemy
        elseif name == "lowest" then
            unit = lowestFriend(E)
            return unit ~= nil, unit
        end
        if unit and unit.exists then return true, unit end
        return false
    end,

    -- sent, reason, castTime
    cast = function(rule, target)
        local E = AA.Engine
        local spell = spellObjects[rule.id]
        if not spell or spell.rule ~= rule then
            spell = { rule = rule, object = E.Spell(rule.response.spell) }
            spellObjects[rule.id] = spell
        end
        local object = spell.object
        if E.IsSpellQueued and E.IsSpellQueued(object.id) then
            return false, "already queued"
        end
        local castTime = object.castTime
        local options = copyOptions(rule)
        -- Lets this cast past its own hold, including the delayed re-casts inside
        -- spell:Cast, which reuse this table.
        options.reactionCast = true
        local picker = rule.response.target
        if options.beneficial == nil and picker ~= "source" and picker ~= "target" then
            options.beneficial = true
        end
        local sent, why = object:Cast(target, options)
        return sent and true or false, why, castTime
    end,

    override = function(id)
        local C = AA.Config
        if not C then return false end
        return C:Get("combat.reactions_rules." .. id, nil)
    end,

    setOverride = function(id, on)
        AA.Config:Set("combat.reactions_rules." .. id, on and true or false)
    end,

    spellName = function(id)
        local row = AA.BossMods and AA.BossMods[id]
        if row and row.name then return row.name end
        local name
        if C_Spell and C_Spell.GetSpellName then
            local good, read = pcall(C_Spell.GetSpellName, id)
            if good then name = plainText(read) end
        end
        return name or ("spell " .. tostring(id))
    end,

    say = loggable,

    -- Read by ShouldCast in aa/ported/utils/Spell.lua. nil when nothing is held.
    publishHolds = function(holds)
        local E = AA.Engine
        if E then E.reactionHolds = holds end
    end,

    warn = function(text)
        local L = AA.Log
        if L and L.Warn then L:Warn("Reaction", "%s", text) end
    end,

    listen = function(fn)
        if not CreateFrame then return end
        local frame = CreateFrame("Frame")
        frame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
        frame:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
        frame:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTED", "player")
        frame:SetScript("OnEvent", function(_, event, _, _, spellID)
            fn(event == "UNIT_SPELLCAST_SUCCEEDED" and "landed" or "failed", spellID)
        end)
    end,
}

Reactions:Clear()
Reactions:Reset()

AA.Reactions = Reactions
if AA.Engine then AA.Engine.Reactions = Reactions end

-- Runs with the bot enabled and not paused, before the rotation in the same tick.
local function arm()
    local E = AA.Engine
    if Reactions._armed or not (E and E.onTick) then return end
    Reactions._armed = true
    E.Reactions = Reactions
    E.onTick(function() Reactions:Tick() end, true)
end

if AA.Commands and AA.Commands.Register then
    AA.Commands:Register(function(input) Reactions:Command(input) end)
end

local host = AA.EngineHost
if host and host.OnReady then host:OnReady(arm) end
