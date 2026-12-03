-- aa/systems/sick_chores.lua -- AA.SickChores: the MAIL RUN of the quest
-- engine's Resurrection Sickness hold (QuestEngine:_sickChores).
--
-- Owner, 2026-11-07: "when we have res sickness, we do chores ... do vendor
-- run, do mail run, do crafts". The vendor run is the engine's own
-- _vendorGate and the crafts are AA.Exploration's (RunChoresNow). Mailing had
-- only ever existed in GRIND mode (AA.GrindErrands), where the route supplies
-- a Mailbox slot; questing has none. This finds the nearest mailbox the same
-- way AA.TownStop finds a merchant -- AA.ServiceClaims' ranking (confidence-
-- weighted distance) plus the bot's own captures -- and then reuses the same
-- parts the grind trip does:
--
--   settings   AA.GrindErrands._mailSettings (Settings > Inventory: Enable
--              Mail Items, the Mail Items list, a valid recipient, keep gold)
--   bags       AA.GrindErrands._bagItems + AA.GrindLogic.MailPick / MoneyToSend
--   leg        AA.Travel:GoToPoint(..., interact = "mailbox") to the claim
--   frame      until MailFrame shows; Travel idle with no frame is a failed
--              leg, LEG_TRIES walks, then the run is SKIPPED with a Warn
--   mailing    AA.Mailer:Begin{ recipient, whitelist, money } until it ends
--
-- It is not AA.GrindErrands' own stop on purpose: that finishes by counting
-- failed trips and STOPPING THE BOT after two, which a chore must never do.
--
-- Classic mail-send is unmeasured. Every wait is bounded, each phase is said
-- once at Info, and every failure ends in "skipped" (a Warn), never a stuck
-- hold. A NIL IS A QUESTION: unreadable bags, position, map or balance send
-- nothing and walk nowhere.
local Host, AA = ...

local SCH = { name = "SickChores" }
AA.SickChores = SCH

local LOG = "SickChores"

SCH.cfg = {
    REACH_YD = 600,       -- the nearest mailbox must be this close (straight line)
    LEG_TRIES = 3,        -- walks before the run is skipped
    LEG_MAX_S = 240,      -- one walk, start to frame
    IDLE_GRACE_S = 4,     -- Travel idle with no frame this long = a failed walk
    MAIL_MAX_S = 300,     -- Mailer:Begin to its end
    POSTAGE_GUESS = 30,   -- copper kept back when sending gold
}

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

local function shown(name)
    local s = false
    pcall(function()
        local f = AA.Host[name]
        s = f and f.IsShown and f:IsShown() and true or false
    end)
    return s
end

local function num(v)
    if AA.UnwrapNum then
        local ok, u = pcall(AA.UnwrapNum, v)
        if ok then return tonumber(u) end
        return nil
    end
    return tonumber(v)
end

local function travelBusy()
    local busy = false
    pcall(function()
        busy = (AA.Travel and AA.Travel.Busy and AA.Travel:Busy())
            or (AA.Navigation and AA.Navigation.IsNavigating and AA.Navigation:IsNavigating())
            or (AA.Interact and AA.Interact._busy) or false
    end)
    return busy and true or false
end

-- The nearest mailbox to the character: { x, y, z, name, d, source } or nil,
-- why. Claims ranked by AA.ServiceClaims (a claim the bot has captured is
-- returned as its capture); the bot's own captured mailboxes are added at
-- their plain distance. Anything the character's side cannot use, or that
-- AA.Unreachable holds, is passed over by the claims' own rules.
function SCH:NearestMailbox()
    local px, py, pz, map
    pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    pcall(function() map = AA.Travel:PlayerMapID() end)
    px, py, pz, map = num(px), num(py), num(pz), num(map)
    if not (px and py and map) then return nil, "position or map unreadable" end
    local best
    local SC = AA.ServiceClaims
    if SC and SC.Candidates and SC.Enabled and SC:Enabled() then
        local okC, list = pcall(function()
            return SC:Candidates("mailbox", { x = px, y = py, map = map,
                reach = self.cfg.REACH_YD, captured = true })
        end)
        if okC and type(list) == "table" then
            for i = 1, #list do
                local rec = list[i].rec
                local cap = rec and rec.cap
                local fitsOk = true
                if SC.Fits and SC.Faction then
                    local okF, f = pcall(function() return SC.Fits(rec.f, SC:Faction()) end)
                    fitsOk = okF and f == true
                end
                if rec and fitsOk then
                    local x, y = cap and cap.x or rec.x, cap and cap.y or rec.y
                    if num(x) and num(y) then
                        best = { x = x, y = y, z = num(cap and cap.z) or num(rec.z) or pz,
                                 name = rec.n or "Mailbox", d = list[i].d,
                                 eff = tonumber(list[i].eff) or list[i].d, source = "claim" }
                        break
                    end
                end
            end
        end
    end
    local data = AA.ServiceNPCData
    local list = data and type(data.categories) == "table" and data.categories.mailbox or nil
    for i = 1, #(type(list) == "table" and list or {}) do
        local r = list[i]
        if type(r) == "table" and r.m == map and num(r.x) and num(r.y) then
            local d = ((r.x - px) ^ 2 + (r.y - py) ^ 2) ^ 0.5
            if d <= self.cfg.REACH_YD and (not best or d < best.eff) then
                best = { x = r.x, y = r.y, z = num(r.z) or pz, name = r.n or "Mailbox",
                         d = d, eff = d, source = "capture" }
            end
        end
    end
    if not best then return nil, "no mailbox within " .. self.cfg.REACH_YD .. " yd is known" end
    best.map = map
    return best
end

-- Start the run. -> a reason when it began, nil when there is nothing to do
-- (ONE Info line says why). Never starts over a mail window, a busy Interact
-- or a mail already in flight.
function SCH:Start()
    if self._run then return "mail run" end
    local function skip(why)
        AA.Log:Info(LOG, "Mail run skipped: %s.", why)
        return nil
    end
    local GE, GL, MA = AA.GrindErrands, AA.GrindLogic, AA.Mailer
    if not (GE and GE._mailSettings and GE._bagItems and GL and GL.MailPick and GL.MoneyToSend
        and MA and MA.Begin and MA.Busy and AA.Travel and AA.Travel.GoToPoint) then
        return skip("mailing is not available in this build")
    end
    local ms = GE._mailSettings()
    if not ms.on then return skip("Enable Mail Items is off in Settings > Inventory") end
    if not ms.recipientOk then
        return skip("no usable recipient in Settings > Inventory (" .. tostring(ms.why) .. ")")
    end
    if MA:Busy() or (AA.Interact and AA.Interact._busy) then return skip("busy with something else") end
    local items, clean = GE._bagItems()
    if not clean then return skip("the bags could not be read") end
    local wl = GL.MailPick(items, ms.whitelist)
    local copper = 0
    if ms.keepCopper then
        local money
        pcall(function() money = num(GetMoney()) end)
        copper = GL.MoneyToSend(money, ms.keepCopper, self.cfg.POSTAGE_GUESS)
    end
    if next(wl) == nil and copper <= 0 then return skip("nothing on the Mail Items list is in the bags") end
    local box, why = self:NearestMailbox()
    if not box then return skip(why) end
    self._run = { phase = "leg", tries = 0, at = now(), box = box, wl = wl, copper = copper,
                  recipient = ms.recipient }
    AA.Log:Info(LOG, "Mail run: %d item type(s)%s to %s, mailbox %s %.0f yd away (%s).",
        (function() local n = 0 for _ in pairs(wl) do n = n + 1 end return n end)(),
        copper > 0 and (" and %d copper"):format(copper) or "", tostring(ms.recipient),
        tostring(box.name), box.d or -1, box.source)
    return "mail run"
end

function SCH:Active() return self._run ~= nil end

function SCH:Abort(why)
    local run = self._run
    if not run then return false end
    self._run = nil
    if run.phase == "walking" then pcall(function() AA.Travel:Stop() end) end
    if AA.Mailer and AA.Mailer.Busy and AA.Mailer:Busy() then
        pcall(AA.Mailer.Abort, AA.Mailer, why or "stopped")
    end
    AA.Log:Info(LOG, "Mail run dropped (%s).", tostring(why))
    return true
end

local function over(self, why)
    AA.Log:Warn(LOG, "Mail run skipped: %s.", tostring(why))
    self._run = nil
    return nil
end

-- One tick. -> a reason while it is walking or sending, nil once it is over.
function SCH:Tick()
    local run = self._run
    if not run then return nil end
    local t = now()
    local c = self.cfg
    if run.phase == "leg" then
        if shown("MailFrame") then run.phase, run.at = "work", t return "mail run: at the mailbox" end
        if run.tries >= c.LEG_TRIES then return over(self, "could not reach the mailbox") end
        run.tries = run.tries + 1
        local b = run.box
        local okT, went, why = pcall(AA.Travel.GoToPoint, AA.Travel, b.x, b.y, b.z, {
            label = "Mail run", name = b.name, interact = "mailbox", mapId = b.map,
            source = "sick chores" })
        if not (okT and went) then return over(self, tostring(okT and why or went)) end
        run.phase, run.at, run.idleAt = "walking", t, nil
        return "mail run: walking to the mailbox"
    end
    if run.phase == "walking" then
        if shown("MailFrame") then run.phase, run.at = "work", t return "mail run: at the mailbox" end
        if t - run.at > c.LEG_MAX_S then
            pcall(function() AA.Travel:Stop() end)
            run.phase = "leg"
            return "mail run: the walk took too long -- trying again"
        end
        if travelBusy() then run.idleAt = nil return "mail run: walking to the mailbox" end
        run.idleAt = run.idleAt or t
        if t - run.idleAt < c.IDLE_GRACE_S then return "mail run: at the mailbox" end
        run.phase = "leg"
        return "mail run: the walk ended short -- trying again"
    end
    if run.phase == "work" then
        run.phase, run.at, run.done = "mailing", t, nil
        local okB, started, why = pcall(AA.Mailer.Begin, AA.Mailer, {
            recipient = run.recipient, subject = "Mail run", whitelist = run.wl,
            money = (run.copper > 0) and run.copper or nil,
            onDone = function(okM, whyM) run.done = { ok = okM and true or false, why = whyM } end,
        })
        if not (okB and started) then return over(self, "the mail could not start: " .. tostring(okB and why or started)) end
        AA.Log:Info(LOG, "Mailing to %s.", tostring(run.recipient))
        return "mail run: mailing to " .. tostring(run.recipient)
    end
    -- mailing
    if run.done then
        if not run.done.ok then return over(self, tostring(run.done.why)) end
        AA.Log:Info(LOG, "Mail run done.")
        self._run = nil
        return nil
    end
    if t - run.at > c.MAIL_MAX_S then
        pcall(AA.Mailer.Abort, AA.Mailer, "took too long")
        return over(self, "mailing took too long")
    end
    return "mail run: mailing to " .. tostring(run.recipient)
end

return SCH
