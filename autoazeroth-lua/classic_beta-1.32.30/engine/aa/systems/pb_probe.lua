-- aa/systems/pb_probe.lua
-- Pet Battle feasibility probe. Diagnostic ONLY: registers /aapbprobe and does
-- nothing else at load. Answers the seven questions in
-- docs/superpowers/specs/2026-08-18-petbattle-bakhushek-powerlevel-design.md section 9.
-- Delete this file once Task 10 passes.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local P = { name = "PBProbe" }
local TAG = "PBProbe"
local function log(fmt, ...) if AA.Log then AA.Log:Info(TAG, fmt, ...) end end

-- Classify one value: plain / SECRET(unwrapped=N) / SECRET(unwrap FAILED).
-- The probe's JOB is partly to discover which reads are Secret, so it must
-- never crash on one.
local function classify(v)
    if issecretvalue and issecretvalue(v) then
        local n = AA.UnwrapNum and AA.UnwrapNum(v)
        if n ~= nil then return "SECRET(unwrapped=" .. tostring(n) .. ")" end
        return "SECRET(unwrap FAILED)"
    end
    return "plain(" .. tostring(v) .. ")"
end

-- Ruling 1 (T1 -> T4, progress.md): a later task's AbilityIndexOf(slot, index)
-- guesses that GetPetLoadOutInfo(slot) puts the three equipped ability ids at
-- return positions 8, 9 and 10. That is unverified. This probe must capture
-- the COMPLETE, true-arity return shape of GetPetLoadOutInfo so the guess can
-- be checked against reality instead of assumed. Never bare-truthiness or
-- tostring a value that might be a WoW Secret without laundering it first.
local function describeLoadoutValue(v)
    local t = type(v)
    if issecretvalue and issecretvalue(v) then
        local ok, u = pcall(AA.Unwrap, v)
        if ok and u ~= nil and not (issecretvalue and issecretvalue(u)) then
            local ok2, s = pcall(tostring, u)
            if ok2 then return s .. " (" .. t .. ", was SECRET)" end
        end
        return "SECRET(unwrap FAILED) (" .. t .. ")"
    end
    local ok3, s = pcall(tostring, v)
    if ok3 then return s .. " (" .. t .. ")" end
    return "TOSTRING THREW (" .. t .. ")"
end

-- Dump the full, true-arity return of C_PetJournal.GetPetLoadOutInfo(slot).
-- select("#", ...) on the actual call result -- never a packed table's #,
-- which silently miscounts trailing nils -- so nothing about the shape is
-- assumed.
local function dumpLoadoutSlot(cpj, slot)
    local function capture(...)
        local n = select("#", ...)
        local parts = {}
        for i = 1, n do
            parts[i] = "[" .. i .. "]=" .. describeLoadoutValue((select(i, ...)))
        end
        log("  loadout slot %d return: %s", slot, table.concat(parts, " "))
    end
    local ok, err = pcall(function() capture(cpj.GetPetLoadOutInfo(slot)) end)
    if not ok then
        log("  loadout slot %d: threw %s", slot, tostring(err))
    end
end

local WANT_CPB = {
    "IsInBattle", "GetActivePet", "GetNumPets", "GetHealth", "GetMaxHealth",
    "GetAbilityInfo", "GetAbilityState", "GetNumAuras", "GetAuraInfo",
    "UseAbility", "ChangePet", "SkipTurn", "ForfeitGame",
    "IsSkipAvailable", "ShouldShowPetSelect",
}
local WANT_CPJ = {
    "GetPetLoadOutInfo", "SetPetLoadOutInfo", "SetAbility",
    "GetPetAbilityList", "GetPetAbilityListTable", "GetPetAbilityInfo",
    "FindPetIDByName", "GetPetInfoByPetID", "GetPetStats",
}

-- Q1 + presence.
function P:Api()
    log("=== api presence ===")
    local cpb, cpj = C_PetBattles, C_PetJournal
    log("C_PetBattles table: %s   C_PetJournal table: %s",
        tostring(type(cpb) == "table"), tostring(type(cpj) == "table"))
    for _, fn in ipairs(WANT_CPB) do
        log("  C_PetBattles.%s = %s", fn,
            (cpb and type(cpb[fn]) == "function") and "function" or "MISSING")
    end
    for _, fn in ipairs(WANT_CPJ) do
        log("  C_PetJournal.%s = %s", fn,
            (cpj and type(cpj[fn]) == "function") and "function" or "MISSING")
    end
end

-- Q1: are in-battle reads plain? Run this INSIDE a battle.
function P:Reads()
    local cpb = C_PetBattles
    if not cpb then log("Reads: no C_PetBattles"); return end
    local inb = AA.SafeBool(false, cpb.IsInBattle)
    log("=== reads === IsInBattle=%s", tostring(inb))
    if not inb then log("  (not in a battle, run this during one)"); return end
    local ok, v = pcall(cpb.GetActivePet, 1); log("  GetActivePet(ally)  = %s", ok and classify(v) or "THREW")
    ok, v = pcall(cpb.GetHealth, 1, 1);       log("  GetHealth(ally,1)   = %s", ok and classify(v) or "THREW")
    ok, v = pcall(cpb.GetMaxHealth, 1, 1);    log("  GetMaxHealth(ally,1)= %s", ok and classify(v) or "THREW")
    ok, v = pcall(cpb.GetNumPets, 2);         log("  GetNumPets(enemy)   = %s", ok and classify(v) or "THREW")
    -- Capture AND the log that reads it live in the same pcall: a Secret
    -- string can throw on tostring() even after the call that produced it
    -- already returned, so the format call must be guarded too.
    local infoOk = pcall(function()
        local id, name = cpb.GetAbilityInfo(1, 1, 1)
        log("  GetAbilityInfo(ally,1,slot1) id=%s name=%s", classify(id), tostring(name))
    end)
    if not infoOk then
        log("  GetAbilityInfo(ally,1,slot1) id=THREW name=THREW")
    end
end

-- Q4: do the events reach a Host.CreateEventFrame?
local _evt = { open = 0, res = 0, pb = 0, chg = 0, sel = 0, close = 0 }
function P:Events()
    log("=== event counters === open=%d results=%d playback=%d changed=%d selected=%d close=%d",
        _evt.open, _evt.res, _evt.pb, _evt.chg, _evt.sel, _evt.close)
end

-- Q5: ability capture. Run OUT of battle with the three pets owned.
local TEAM = { "Sophic Amalgamation", "Tranquil Mechanical Yeti", "Runeforged Servitor" }
local WANT_ABILITY = { [460] = "Illuminate", [484] = "Feedback",
                       [208] = "Supercharge", [204] = "Call Lightning" }
function P:Abilities()
    local cpj = C_PetJournal
    if not cpj then log("Abilities: no C_PetJournal"); return end
    log("=== ability capture ===")
    for _, petName in ipairs(TEAM) do
        local petID
        pcall(function() petID = cpj.FindPetIDByName(petName) end)
        if not petID then
            log("  %s: not owned (FindPetIDByName returned nil)", petName)
        else
            -- Capture AND the log that reads it live in the same pcall: a
            -- Secret value can throw on tostring() after the capturing call
            -- already returned.
            local speciesID
            local specOk = pcall(function()
                speciesID = select(2, cpj.GetPetInfoByPetID(petID))
                log("  %s petID=%s species=%s", petName, tostring(petID), tostring(speciesID))
            end)
            if not specOk then
                log("  %s petID/species capture threw", petName)
            end
            local list
            pcall(function() list = { cpj.GetPetAbilityList(speciesID) } end)
            -- GetPetAbilityList returns (idTable, levelTable); log every id with
            -- its index so the loadout table is CAPTURED, never guessed.
            local ids = list and list[1]
            if type(ids) == "table" then
                for idx, aid in ipairs(ids) do
                    -- Capture AND the log that reads it live in the same
                    -- pcall: a Secret id/name can throw on tostring(), or on
                    -- indexing WANT_ABILITY[aid], after the capturing call
                    -- already returned.
                    local nm
                    local nmOk = pcall(function()
                        nm = cpj.GetPetAbilityInfo(aid)
                        log("    index=%d id=%s name=%s %s", idx, tostring(aid), tostring(nm),
                            WANT_ABILITY[aid] and "  <== WANTED" or "")
                    end)
                    if not nmOk then
                        log("    index=%d ability capture threw", idx)
                    end
                end
            else
                log("    GetPetAbilityList returned no id table (shape differs, record what it did return)")
            end
        end
    end
    -- Ruling 1 (T1 -> T4): capture the COMPLETE GetPetLoadOutInfo(slot) return
    -- for all three loadout slots, true arity, every position indexed and
    -- typed. This is the data Task 4's AbilityIndexOf must be built from,
    -- not the guessed positions 8/9/10.
    log("=== loadout slot shape (GetPetLoadOutInfo, full return, all 3 slots) ===")
    for slot = 1, 3 do
        dumpLoadoutSlot(cpj, slot)
    end
end

-- Q2 + Q3: THE gate. Protected calls.
function P:Act()
    local cpb = C_PetBattles
    if not (cpb and AA.SafeBool(false, cpb.IsInBattle)) then
        log("Act: refused, must be in a pet battle"); return
    end
    if not (AA.Host and type(AA.Host.Unlock) == "function") then log("Act: no Unlock"); return end
    local before
    pcall(function() before = cpb.GetActivePet(1) end)
    -- The tostring() calls below read a value AFTER its capturing pcall
    -- already returned; a Secret can still throw there, so the log call
    -- itself needs its own guard.
    local beforeLogOk = pcall(function()
        log("=== act === submitting UseAbility(1) via Unlock; activePet before=%s", tostring(before))
    end)
    if not beforeLogOk then
        log("=== act === submitting UseAbility(1) via Unlock; activePet before=THREW")
    end
    local ok, err = pcall(AA.Host.Unlock, cpb.UseAbility, 1)
    local actLogOk = pcall(function()
        log("  pcall(Unlock, UseAbility, 1) -> ok=%s err=%s", tostring(ok), tostring(err))
    end)
    if not actLogOk then
        log("  pcall(Unlock, UseAbility, 1) -> ok=%s err=THREW-ON-LOG", tostring(ok))
    end
    log("  Now watch the battle: did an ability actually fire? That answer, not ok=true, is the gate.")
end

function P:Loadout()
    local cpj = C_PetJournal
    if not cpj then log("Loadout: no C_PetJournal"); return end
    if not (AA.Host and type(AA.Host.Unlock) == "function") then log("Loadout: no Unlock"); return end
    local petID
    pcall(function() petID = cpj.FindPetIDByName(TEAM[1]) end)
    if not petID then log("Loadout: %s not owned", TEAM[1]); return end
    local ok, err = pcall(AA.Host.Unlock, cpj.SetPetLoadOutInfo, 1, petID)
    -- The tostring() calls below read petID (and err) AFTER the capturing
    -- pcall above already returned; a Secret value can still throw there, so
    -- the log call itself needs its own guard.
    local writeLogOk = pcall(function()
        log("=== loadout === SetPetLoadOutInfo(1, %s) -> ok=%s err=%s",
            tostring(petID), tostring(ok), tostring(err))
    end)
    if not writeLogOk then
        log("=== loadout === SetPetLoadOutInfo(1, ...) -> ok=%s err=THREW-ON-LOG", tostring(ok))
    end
    local now
    pcall(function() now = select(1, cpj.GetPetLoadOutInfo(1)) end)
    local nowLogOk = pcall(function()
        log("  slot 1 now holds petID=%s (want %s)", tostring(now), tostring(petID))
    end)
    if not nowLogOk then
        log("  slot 1 now holds petID=THREW (want %s)", describeLoadoutValue(petID))
    end
end

-- Q6: Beastmaster Tirren.
function P:Gossip()
    local gi = C_GossipInfo
    if not gi or type(gi.GetOptions) ~= "function" then log("Gossip: no C_GossipInfo.GetOptions"); return end
    local opts
    pcall(function() opts = gi.GetOptions() end)
    if type(opts) ~= "table" then log("Gossip: no options (is the frame open?)"); return end
    log("=== gossip === %d options", #opts)
    for i, o in ipairs(opts) do
        -- The field reads AND the log that reports them live in the same
        -- pcall: a Secret field value can throw on tostring() even though
        -- indexing the table itself does not.
        local optLogOk = pcall(function()
            log("  [%d] id=%s name=%q", i, tostring(o.gossipOptionID), tostring(o.name))
        end)
        if not optLogOk then
            log("  [%d] id/name capture threw", i)
        end
    end
    for i = 1, 4 do
        local f = AA.Host["StaticPopup" .. i]
        if f and f:IsShown() then
            -- f.which is a frame FIELD read, not a function return -- do not
            -- assume it is safe just because no API call produced it here.
            -- Guard the read itself, not just the log.
            local popupLogOk = pcall(function()
                local which = f.which
                log("  popup StaticPopup%d visible, which=%s", i, tostring(which))
            end)
            if not popupLogOk then
                log("  popup StaticPopup%d visible, which=THREW", i)
            end
        end
    end
end

-- Q7: is the tamer still where we think, on this build?
function P:Target()
    local NPC = 197102
    local om = AA.ObjectManager
    if not om then log("Target: no AA.ObjectManager"); return end
    local obj = om:NearestById("units", NPC)
    if not obj then log("Target: npc %d not in range", NPC); return end
    local x, y, z
    pcall(function() x, y, z = Host.ObjectPosition(rawget(obj, "truePointer") or rawget(obj, "pointer") or obj) end)
    -- %.1f formatting of a Secret number, and the unguarded AA.GetMapID()
    -- call feeding straight into tostring(), can both throw; do the whole
    -- report inside one pcall so a throw here reports as a failed read
    -- instead of aborting the subcommand.
    local targetLogOk = pcall(function()
        local mapID = AA.GetMapID and AA.GetMapID()
        log("=== target === npc %d live at (%.1f, %.1f, %.1f); seed says (-678, 2128, 452); map=%s",
            NPC, x or 0, y or 0, z or 0, tostring(mapID))
    end)
    if not targetLogOk then
        log("=== target === npc %d position/map capture threw", NPC)
    end
end

AA.PBProbe = P

if Host and Host.CreateEventFrame then
    local ef = Host.CreateEventFrame("Frame")
    local MAP = {
        PET_BATTLE_OPENING_START = "open", PET_BATTLE_PET_ROUND_RESULTS = "res",
        PET_BATTLE_PET_ROUND_PLAYBACK_COMPLETE = "pb", PET_BATTLE_PET_CHANGED = "chg",
        PET_BATTLE_ACTION_SELECTED = "sel", PET_BATTLE_CLOSE = "close",
    }
    for ev in pairs(MAP) do pcall(function() ef:RegisterEvent(ev) end) end
    ef:SetScript("OnEvent", function(_, event)
        local k = MAP[event]
        if k then _evt[k] = _evt[k] + 1 end
    end)
end


P.Command = function(msg)  -- not a slash command; reach it from the agent bridge
    msg = tostring(msg or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if msg == "reads" then P:Reads()
    elseif msg == "events" then P:Events()
    elseif msg == "abilities" then P:Abilities()
    elseif msg == "act" then P:Act()
    elseif msg == "loadout" then P:Loadout()
    elseif msg == "gossip" then P:Gossip()
    elseif msg == "target" then P:Target()
    else P:Api() end
end

return P
