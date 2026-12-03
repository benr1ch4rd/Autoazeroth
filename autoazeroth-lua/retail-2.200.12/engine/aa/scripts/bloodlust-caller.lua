-- @name Bloodlust Caller
-- @flavours retail   -- Bloodlust/Heroism are not in 1.60; Shamans get Bloodlust in TBC
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Casts Bloodlust/Heroism when a TRUSTED group member types "bl"
-- @plugin true
--
-- aa/scripts/bloodlust-caller.lua
--
-- A PLUGIN, so it loads additively and never becomes the active script:
-- OnStart and OnStop are NEVER called for a plugin (script-authoring.md s13),
-- so every arm lives in OnLoad and every release in OnUnload. Do not move work
-- into OnStart expecting it to fire -- that failure is silent.
--
-- === WHY A TRUST LIST AND NOT "ANY PARTY MEMBER" =========================
--
-- The trigger is a chat word, so anyone who can write to the channel can press
-- a 5-minute raid cooldown on our character. The list is the consent: OFF for
-- everyone until the owner ticks a name, and the master switch defaults OFF
-- too. Both have to be on before this file ever casts.
--
-- Matched on GUID, not name, for the reason arena_callout.lua:522 gives: names
-- are not unique across realms and a dungeon group is cross-realm by default,
-- so "Frostenjoyer" is not an identity. The panel shows the name; the config
-- stores the GUID. A trusted player keeps working after a name change and a
-- same-named stranger on another realm is not trusted by accident.
--
-- === SECRET VALUES =======================================================
--
-- A CHAT_MSG_* payload can be SECRET under ForceTaint_Strong -- :lower() on a
-- secret string throws, and so does comparing one (CLAUDE.md, the taint rules;
-- arena_callout.lua:614 hit exactly this). Every read here is laundered with
-- AA.Unwrap / AA.SafeBool at the point of the read, and the whole event
-- handler sits inside one pcall so a throw cannot fire on every party message
-- for a whole dungeon.
--
-- === WHICH LUST ==========================================================
--
-- The owner asked for Heroism 32182, which is the ALLIANCE shaman spell. The
-- Horde one is Bloodlust 2825 and the other classes bring their own, so the id
-- is resolved per character rather than hardcoded -- a hardcoded 32182 casts
-- nothing at all on a Horde shaman.
--
-- EVERY ID BELOW IS VERIFIED against the client DB2 extract, build 69587
-- (game-data/build_69587/spells/spell.csv + spellname.csv), not from memory:
-- 272678 is the hunter's "Command Pet Ability" whose description resolves to
-- Primal Rage 264667, and 390386 is the evoker's Fury of the Aspects.
--
-- === SATED =================================================================
--
-- Every lust applies a debuff whose own tooltip reads "Cannot benefit from X
-- OR OTHER SIMILAR EFFECTS" -- so ANY of the six blocks ALL of them, and the
-- check has to test the whole set rather than only the debuff our own spell
-- would apply. Casting into it burns the cooldown for no haste at all, which
-- is worse than not answering the call.
--
-- Read through AA.Secrets.AuraBySpellID (aa/core/secrets.lua:44), which is the
-- house path for this: it launders every scalar and pcalls the read. It is
-- player-only by construction, which is exactly our case -- we are asking
-- whether WE are sated. The nil-is-ambiguous caveat in its header applies to
-- OTHER units; for "player" a nil is a real "no such aura".
local Host, AA = ...

local script = AA.API:RegisterScript({
    name        = "Bloodlust Caller",
    version     = "1.0.0",
    author      = "AutoAzeroth",
    description = "Casts Bloodlust/Heroism when a trusted group member types \"bl\"",
})
if not script then return end

local LOG        = "Bloodlust Caller"
local CFG        = "bloodlust_caller."
local PANEL_NAME = "Bloodlust"

-- Tried in order; the first one this character actually knows wins.
-- `pet` marks a command-pet button, which IsSpellKnown only reports with its
-- second argument set.
local SPELLS = {
    { id = 32182,  label = "Heroism" },              -- Alliance shaman
    { id = 2825,   label = "Bloodlust" },            -- Horde shaman
    { id = 80353,  label = "Time Warp" },            -- Mage
    { id = 390386, label = "Fury of the Aspects" },  -- Evoker
    { id = 272678, label = "Primal Rage", pet = true }, -- Hunter, via the pet
}

-- The full exclusion set. Any one of these on the player means no lust will
-- land, whichever spell we were about to press.
local LUST_DEBUFFS = {
    { id = 57723,  label = "Exhaustion" },            -- Heroism
    { id = 57724,  label = "Sated" },                 -- Bloodlust
    { id = 80354,  label = "Temporal Displacement" }, -- Time Warp
    { id = 390435, label = "Exhaustion" },            -- Fury of the Aspects
    { id = 264689, label = "Fatigued" },              -- Primal Rage
    { id = 95809,  label = "Insanity" },              -- Ancient Hysteria / drums
}

-- Teammate channels only. Anyone who can write to these is already in the
-- group; SAY and YELL are not admitted, because a stranger standing next to
-- you is not a teammate and the trust list is not meant to be the only wall.
local CHANNELS = {
    "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER",
    "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
}

-- Group units in panel order. Party only (player + 4) -- the owner asked for
-- "the 5 players in my party"; a raid roster would need virtualised rows.
local UNITS = { "player", "party1", "party2", "party3", "party4" }

-- One press per this many seconds, however many people type "bl". Two
-- teammates calling it at the same moment is the normal case, and the second
-- message must not queue a second cast behind the first.
local DEBOUNCE = 15

-- === THE DELAY ===========================================================
--
-- An INSTANT cast on a chat word is the tell: no human reads "bl" and presses
-- a button inside the same frame. A fresh uniform roll between the two ends of
-- the range slider is taken before every cast, the same shape fishing's recast
-- delay uses (aa/scripts/fishing/panel.lua:215, owner 2026-09-13: "use RNG and
-- use a value in between") -- a fixed delay is its own fingerprint.
--
-- Stored in SECONDS, shown in MILLISECONDS, because the slider steps in 100ms
-- and a float in the config file is easier to read back than 2400.
local DELAY_MIN_DEFAULT = 1.2
local DELAY_MAX_DEFAULT = 3.0

-- === RETRY, AND WHY A CAST THAT "SUCCEEDED" OFTEN DID NOT =================
--
-- Owner, 2026-09-18, after a live M+: "we had to press a macro 3/4 times for
-- it to work". That is the normal case in a dungeon, not bad luck -- a caster
-- mid-pull is hardcasting or on the global cooldown nearly all of the time, and
-- an instant pressed during a hardcast is simply refused unless it lands inside
-- Blizzard's spell queue window.
--
-- The first version of this file could not survive that, for two reasons:
--
--   1. It gave up after 3s. In a real pull that is a handful of attempts.
--   2. Worse, it BELIEVED ITSELF. `_cast` returns true when the pcall did not
--      throw -- but `Unlock(CastSpellByID, id)` not throwing says nothing about
--      whether the spell went out. So a refused cast logged "cast Bloodlust"
--      and stopped, which is exactly the "it did nothing and said it worked"
--      failure the charter calls out.
--
-- So the loop below VERIFIES instead of assuming, and the proof is the
-- exclusion debuff: every lust applies one to everybody it hits, the caster
-- included. MEASURED 2026-09-18 on this character -- Heroism 32182 applied
-- Exhaustion 57723 and AA.Secrets.AuraBySpellID read it 0.1s later.
--
-- That single check does three jobs at once, which is why the loop is small:
--   * our cast landed            -> stop, and report success honestly
--   * a TEAMMATE lusted instead  -> stop, we must not double up
--   * nothing landed             -> try again
local RETRY_EVERY = 0.4
local RETRY_FOR   = 15.0

local Caller = {
    _down     = false,  -- set by OnUnload; every armed callback checks it first
    _frame    = nil,
    _lastCast = 0,
    -- Bumped on every schedule and on Shutdown. C_Timer.After cannot be
    -- cancelled, so a pending callback checks that its own token is still the
    -- current one -- that is what stops a lust landing after an unload, or two
    -- overlapping calls both firing.
    _token    = 0,
}

-- === CONFIG ==============================================================
-- AA.Config is per character and persists on every :Set (script-authoring.md
-- s11). Defaults live here rather than being written into the profile, so
-- changing one later actually takes effect.

local function enabled()
    return AA.Config:Get(CFG .. "enabled", false) and true or false
end

local function isTrusted(guid)
    if type(guid) ~= "string" or guid == "" then return false end
    return AA.Config:Get(CFG .. "trusted." .. guid, false) and true or false
end

-- Seconds. Kept sane whatever is in the profile: a hand-edited min above max
-- would otherwise make the roll below return NaN-ish nonsense.
local function delayRange()
    local lo = tonumber(AA.Config:Get(CFG .. "delay_min", DELAY_MIN_DEFAULT)) or DELAY_MIN_DEFAULT
    local hi = tonumber(AA.Config:Get(CFG .. "delay_max", DELAY_MAX_DEFAULT)) or DELAY_MAX_DEFAULT
    if lo < 0 then lo = 0 end
    if hi < lo then hi = lo end
    return lo, hi
end

local function setTrusted(guid, on, name)
    if type(guid) ~= "string" or guid == "" then return end
    AA.Config:Set(CFG .. "trusted." .. guid, on and true or false)
    -- The name is cached only so the panel can label a GUID that is no longer
    -- in the group. It is never what the trigger matches on.
    if on and type(name) == "string" and name ~= "" then
        AA.Config:Set(CFG .. "names." .. guid, name)
    end
end

-- === THE LUST ============================================================

-- Returns id, label for the lust this character can actually press.
--
-- Fails to a faction guess rather than to nothing: IsSpellKnown can hand back
-- a SECRET, and AA.SafeBool's false default would then read as "you know no
-- lust at all" on every character. A silent no-op is the hardest version of
-- this to diagnose in game, so an unreadable spellbook logs and guesses by
-- faction instead -- casting a spell you do not know is a no-op, not a risk.
local function resolveSpell()
    for _, s in ipairs(SPELLS) do
        if AA.SafeBool(false, IsSpellKnown, s.id, s.pet and true or false)
        or AA.SafeBool(false, IsPlayerSpell, s.id) then
            return s.id, s.label
        end
    end

    local faction
    pcall(function() faction = AA.Unwrap(UnitFactionGroup("player")) end)
    if faction == "Horde" then return 2825, "Bloodlust (assumed)" end
    if faction == "Alliance" then return 32182, "Heroism (assumed)" end
    return nil, nil
end

-- Returns the debuff label when the player cannot benefit from a lust right
-- now, nil when they can. See the SATED block in the header for why this tests
-- all six ids rather than only our own spell's.
local function satedBy()
    if not (AA.Secrets and AA.Secrets.AuraBySpellID) then return nil end
    for _, d in ipairs(LUST_DEBUFFS) do
        if AA.Secrets.AuraBySpellID("player", d.id) then return d.label end
    end
    return nil
end

-- The protected call in actions.lua:288's form, which assist.lua:275 copies:
-- pcall, then Host.Unlock with the function object; with no unlocker the cast
-- is REFUSED, never a direct call. CastSpellByID because we hold a numeric id.
function Caller:_cast(spellId)
    local H = AA.Host
    if not (H and type(H.Unlock) == "function" and type(H.CastSpellByID) == "function") then
        AA.Log:Debug(LOG, "Cast refused: no Host.Unlock / Host.CastSpellByID")
        return false
    end
    local ok, err = pcall(H.Unlock, H.CastSpellByID, spellId)
    if not ok then
        AA.Log:Error(LOG, "The cast raised an error: %s", tostring(err))
        return false
    end
    return true
end

-- === THE TRIGGER =========================================================

-- Whole word, so "bl" and "bl pls" fire and "blast"/"unbl" do not. %f is Lua
-- 5.1's frontier pattern and the client runs PUC 5.1.
local function saysBl(text)
    return text:find("%f[%a]bl%f[%A]") ~= nil
end

function Caller:_onChat(msg, sender, guid)
    if self._down or not enabled() then return end

    guid = AA.Unwrap and AA.Unwrap(guid) or guid
    if type(guid) ~= "string" or guid == "" then return end  -- SECRET, or unread
    if not isTrusted(guid) then return end

    local text = AA.Unwrap and AA.Unwrap(msg) or msg
    if type(text) ~= "string" or text == "" then return end
    if not saysBl(text:lower()) then return end

    local who = AA.Unwrap and AA.Unwrap(sender) or sender
    if type(who) ~= "string" or who == "" then who = "someone" end
    who = who:match("^([^%-]+)") or who   -- strip "-Realm" for display

    local now = GetTime()
    if now - self._lastCast < DEBOUNCE then
        AA.Log:Debug(LOG, "%s called bl inside the %ds debounce, ignored.",
                     who, DEBOUNCE)
        return
    end

    local spellId, label = resolveSpell()
    if not spellId then
        AA.Log:Warn(LOG, "%s called bl, but no lust could be resolved for this character.", who)
        return
    end

    -- Checked BEFORE the debounce is stamped: being sated is a state that
    -- passes on its own, and stamping here would swallow the real call that
    -- arrives seconds later when the debuff drops.
    local sated = satedBy()
    if sated then
        AA.Log:Info(LOG, "%s called bl, holding because the group is %s.", who, sated)
        return
    end

    -- Reused rather than reimplemented, exactly as assist.lua:232 does:
    -- covers alive / not already casting / not on the GCD in one call.
    if AA.Actions then
        local ok, reason = AA.Actions:_validate({ dead = true, casting = true, gcd = true })
        if not ok then
            AA.Log:Debug(LOG, "%s called bl, not casting (%s).", who, tostring(reason))
            return
        end
    end

    -- Stamped at SCHEDULE time, not at cast time: everyone shouting "bl" during
    -- the delay must not each queue their own cast behind the first.
    self._lastCast = now

    local lo, hi = delayRange()
    local wait = lo + math.random() * (hi - lo)

    self._token = self._token + 1
    local token = self._token

    AA.Log:Info(LOG, "%s called bl, casting %s in %.1fs.", who, tostring(label), wait)
    self:_later(wait, function()
        self:_attempt(token, spellId, label, who, 0, 0)
    end)
end

-- C_Timer.After cannot be cancelled, so every deferred step goes through here
-- and the callback re-checks the token it was armed with.
function Caller:_later(wait, fn)
    if not (C_Timer and C_Timer.After) then return end
    C_Timer.After(wait, fn)
end

-- One pass of the retry loop. Re-checks everything that could have changed
-- since the last pass, because none of it was knowable when the timer was set:
-- the plugin can be unloaded, the switch turned off, and -- the point of the
-- whole exercise -- the lust can have landed.
--
-- `elapsed` is time spent in the loop; `tries` counts CASTS ACTUALLY ISSUED,
-- not passes, so the log line says something true about how hard it worked.
function Caller:_attempt(token, spellId, label, who, elapsed, tries)
    if self._down or token ~= self._token then return end
    if not enabled() then return end

    -- THE VERIFICATION, and it is deliberately the first thing checked. See the
    -- RETRY block in the header: a lust landing is the only proof a cast worked,
    -- and it reads the same whether the lust was ours or a teammate's.
    local sated = satedBy()
    if sated then
        if tries > 0 then
            AA.Log:Info(LOG, "%s called bl, %s landed (%d attempt%s, %.1fs).",
                        who, tostring(label), tries, tries == 1 and "" or "s", elapsed)
            if AA.Toasts then
                AA.Toasts:Post({
                    category = "combat",
                    title    = "Bloodlust",
                    message  = ("%s called it -- %s"):format(who, tostring(label)),
                    level    = "info",
                })
            end
        else
            -- Never cast, yet the group is lusted: a teammate beat us to it
            -- during the answer delay. Correct outcome, not a failure.
            AA.Log:Info(LOG, "Dropping %s's call, %s landed first.", who, sated)
        end
        return
    end

    if elapsed >= RETRY_FOR then
        AA.Log:Warn(LOG, "Gave up on %s's call after %d attempt%s over %.0fs, no lust landed.",
                    who, tries, tries == 1 and "" or "s", elapsed)
        return
    end

    -- A real cooldown on our own lust, as opposed to the GCD. Retrying cannot
    -- fix it, so stop rather than spend the whole window failing. > 1.5s is the
    -- same "real cooldown, not the GCD" test actions.lua:270 uses.
    local _, dur = AA.Secrets.SpellCooldown(spellId)
    if dur and dur > 1.5 then
        AA.Log:Warn(LOG, "Dropping %s's call, %s is on cooldown (%.0fs left).",
                    who, tostring(label), dur)
        return
    end

    -- Reused rather than reimplemented, as assist.lua:232 does: alive, not
    -- already casting, not on the GCD. A refusal here is the ordinary case
    -- mid-pull and is NOT an error -- it is why this loop exists.
    local ready, reason = true, nil
    if AA.Actions then
        ready, reason = AA.Actions:_validate({ dead = true, casting = true, gcd = true })
    end

    if ready then
        self:_cast(spellId)
        tries = tries + 1
    elseif tries == 0 and elapsed == 0 then
        -- Say once why the first press did not go out; the rest is Debug noise.
        AA.Log:Debug(LOG, "%s called bl, waiting for a gap (%s).", who, tostring(reason))
    end

    -- Come back either way. A cast that threw no error may still never have
    -- reached the server, and the next pass is what finds that out.
    self:_later(RETRY_EVERY, function()
        self:_attempt(token, spellId, label, who, elapsed + RETRY_EVERY, tries)
    end)
end

-- === ROSTER ==============================================================

-- The current party as { guid, name } rows. Anything unreadable is dropped
-- rather than shown as a blank row: a row with no GUID cannot be trusted or
-- untrusted, so offering its checkbox would be a lie.
local function roster()
    local out = {}
    for _, unit in ipairs(UNITS) do
        if unit == "player" or AA.SafeBool(false, UnitExists, unit) then
            local guid, name
            pcall(function()
                guid = AA.Unwrap(UnitGUID(unit))
                name = AA.Unwrap(UnitName(unit))
            end)
            if type(guid) == "string" and guid ~= "" then
                out[#out + 1] = {
                    guid = guid,
                    name = (type(name) == "string" and name ~= "" and name) or "?",
                    isPlayer = (unit == "player"),
                }
            end
        end
    end
    return out
end

-- === PANEL ===============================================================
-- Registered in OnLoad and unregistered in OnUnload, per script-authoring.md
-- s10: the panel is how the owner ticks a name BEFORE anything needs to fire,
-- and the unregister is what makes load -> unload -> load idempotent.

local Panel = { frame = nil }

local ROW_H = 24

function Panel:Create(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()

    local head = AA.UI.Heading(f, { label = "Bloodlust Caller" })
    head:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -14)

    local blurb = AA.UI.Label(f, {
        label = "A trusted player typing \"bl\" in party, instance or raid chat "
             .. "casts your lust. Untick someone and they lose the button.",
        width = 380,
    })
    blurb:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -6)

    local master = AA.UI.Checkbox(f, {
        label    = "Listen for \"bl\"",
        value    = enabled(),
        tooltip  = "Master switch. Off means no chat message casts anything.",
        onChange = function(v) AA.Config:Set(CFG .. "enabled", v and true or false) end,
    })
    master:SetPoint("TOPLEFT", blurb, "BOTTOMLEFT", 0, -12)
    self._master = master

    -- Two thumbs on one track. Shown in ms, stored in seconds -- and the next
    -- row is anchored to its BOTTOMLEFT rather than a constant offset, because
    -- an older loader falls back to two stacked sliders that are twice as tall
    -- (script_widgets.lua:195).
    local delayLo, delayHi = delayRange()
    local delay = AA.UI.RangeSlider(f, {
        label  = "Delay before casting",
        min    = 0, max = 10000, step = 100,
        low    = math.floor(delayLo * 1000 + 0.5),
        high   = math.floor(delayHi * 1000 + 0.5),
        format = function(lo, hi) return string.format("%d - %d ms", lo, hi) end,
        tooltip = "A fresh random delay in this range is rolled before every "
               .. "cast, so the answer to \"bl\" is never instant and never "
               .. "the same twice.",
        onChange = function(lo, hi)
            AA.Config:Set(CFG .. "delay_min", lo / 1000)
            AA.Config:Set(CFG .. "delay_max", hi / 1000)
        end,
    })
    delay:SetPoint("TOPLEFT", master, "BOTTOMLEFT", 0, -14)
    delay:SetPoint("RIGHT", f, "RIGHT", -14, 0)
    self._delay = delay

    local who = AA.UI.Heading(f, { label = "Trusted players", size = 11 })
    who:SetPoint("TOPLEFT", delay, "BOTTOMLEFT", 0, -16)

    -- A FIXED pool of five rows, built once and relabelled on refresh. Rows are
    -- not rebuilt per roster change because a checkbox's label cannot be
    -- re-set through AA.UI, and reaching into the widget's internals to do it
    -- would be exactly the "do not reach past AA.UI" the author contract
    -- forbids. So: our own FontString for the name, the widget for the tick.
    self._rows = {}
    for i = 1, #UNITS do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(360, ROW_H)
        if i == 1 then
            row:SetPoint("TOPLEFT", who, "BOTTOMLEFT", 0, -8)
        else
            row:SetPoint("TOPLEFT", self._rows[i - 1].frame, "BOTTOMLEFT", 0, -4)
        end

        local cb = AA.UI.Checkbox(row, {
            label    = "",
            value    = false,
            onChange = function(v)
                local r = self._rows[i]
                if r and r.guid then setTrusted(r.guid, v, r.name) end
            end,
        })
        cb:SetPoint("LEFT", row, "LEFT", 0, 0)

        local nameFS = AA.UI.Label(row, { label = "", color = "text_primary", wrap = false })
        nameFS:SetPoint("LEFT", cb, "RIGHT", 8, 0)

        self._rows[i] = { frame = row, cb = cb, label = nameFS }
        row:Hide()
    end

    self._status = AA.UI.Label(f, { label = "", color = "text_dim", width = 380 })
    self._status:SetPoint("TOPLEFT", self._rows[#UNITS].frame, "BOTTOMLEFT", 0, -12)

    self.frame = f
    self:Refresh()
    return f
end

-- Called about once a second while this tab is the visible one.
function Panel:Refresh()
    if not self.frame or not self._rows then return end

    if self._master then self._master:SetChecked(enabled()) end

    local list = roster()
    for i, r in ipairs(self._rows) do
        local m = list[i]
        if m then
            r.guid = m.guid
            r.name = m.name
            r.label:SetText(m.isPlayer and (m.name .. " (you)") or m.name)
            r.cb:SetChecked(isTrusted(m.guid))
            r.frame:Show()
        else
            r.guid, r.name = nil, nil
            r.frame:Hide()
        end
    end

    local _, label = resolveSpell()
    if label then
        local sated = satedBy()
        if sated then
            self._status:SetText(("Your lust: %s -- currently %s, so nothing would land.")
                                 :format(label, sated))
        else
            local lo, hi = delayRange()
            self._status:SetText(("Your lust: %s. Answers after %.1f-%.1fs, keeps trying for %ds until it lands.")
                                 :format(label, lo, hi, RETRY_FOR))
        end
    else
        self._status:SetText("No lust on this character -- nothing to cast.")
    end
end

-- === LIFECYCLE ===========================================================

function Caller:Init()
    if self._frame then return end

    local f = Host.CreateEventFrame("Frame")
    for _, ev in ipairs(CHANNELS) do
        f:RegisterEvent(ev)
    end

    f:SetScript("OnEvent", function(_, event, ...)
        -- Captured POSITIONALLY. arg12 of a CHAT_MSG_* event is the sender
        -- GUID; a named parameter list is what put that read one argument
        -- early in arena_callout.lua:682 and silently broke its whole SAY
        -- path, so this file does not write one.
        local a, b = ...
        local guid = select(12, ...)

        local ok, err = pcall(function() Caller:_onChat(a, b, guid) end)
        if not ok then
            AA.Log:Error(LOG, "The %s handler raised an error: %s", tostring(event), tostring(err))
        end
    end)

    self._frame = f
    AA.Log:Info(LOG, "Ready (%s).", enabled() and "listening" or "switched off")
end

function Caller:Shutdown()
    self._down = true
    -- Orphans any cast still sitting in a C_Timer: those callbacks compare
    -- their own token against this one and return.
    self._token = self._token + 1
    if self._frame then
        pcall(function()
            self._frame:UnregisterAllEvents()
            self._frame:SetScript("OnEvent", nil)
        end)
        self._frame = nil
    end
end

AA.BloodlustCaller = Caller

script:OnLoad(function()
    Caller._down = false
    Caller:Init()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel(PANEL_NAME, Panel, true) end)
    end
end)

script:OnUnload(function()
    Caller:Shutdown()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel(PANEL_NAME) end)
    end
end)

return script
