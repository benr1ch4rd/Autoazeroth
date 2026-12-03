-- aa/systems/arena_callout.lua
-- AA.ArenaCallout -- turn a teammate's target call during arena prep into the
-- engine's Arena Target Priority.
--
-- === WHAT THE OWNER ASKED FOR ============================================
--
-- Owner, 2026-08-21: "at the start of the round, before the gates open....
-- sometimes the team will pick someone to focus... they would usually say the
-- players class or spec name, or a shortened version of that... lock =
-- warlock, rog - rogue, pala - paladin, ret - retribution paladin bla bla bla
-- ... then in settings -> combat we have "Arena Target Priority" setting, we
-- basically need to look at the players class, spec, figure out what slot they
-- are in and then set the focus from none to that target players arena number?"
--
-- So: parse the call, resolve it to an arena SLOT, and drive the setting that
-- already exists. This file adds no targeting logic of its own -- it only moves
-- a dropdown the user could have moved by hand, which is deliberately the
-- entire blast radius. aa/ported/utils/score.lua:493 does the rest:
--
--     local arenaPriority = AA.Setting("arena_target_priority", "none")
--     if arenaPriority ~= "none" and enemy.isUnit(AA[arenaPriority]) then
--         addScore(ENEMY_WEIGHTS.USER_KILL_TARGET, "Arena target priority")
--
-- === WHY THIS WORKS BEFORE THE GATES OPEN ================================
--
-- This is the part that decides whether the feature works at all.
--
-- During prep the enemy is NOT targetable. UnitExists("arena1") is false, so
-- every unit-object route -- AA.arena1.class, AA.arena1.spec, AA.enemies -- is
-- empty, and the obvious implementation silently does nothing for the entire
-- window the feature exists to serve. It would look correct in code review and
-- never fire once in a real game.
--
-- GetArenaOpponentSpec(i) DOES answer during prep. That is the whole purpose of
-- ARENA_PREP_OPPONENT_SPECIALIZATIONS, and the engine already leans on it that
-- way at aa/ported/helpers/fighting.lua:91. A spec id on its own yields class,
-- spec name AND role, so the full slot map is built without a single unit read.
--
-- NO COUNT API. GetNumArenaOpponents() counts OPPONENT UNITS and can answer 0
-- during prep for exactly the reason above; GetNumArenaOpponentSpecs() exists
-- but is one more thing to be wrong about on a build we do not control. Slots
-- 1..5 are simply probed and whatever resolves is kept. A slot that is not
-- there returns nil and costs nothing.
--
-- === CHAT IN AN ARENA IS THE MOST TAINT-PRONE STRING THERE IS =============
--
-- aa/systems/notifications.lua:422 already launders CHAT_MSG payloads, with the
-- comment "Chat payloads can be SECRET under ForceTaint_Strong". This feature
-- is nothing BUT string operations on arena chat, inside a restricted instance,
-- while the engine is running -- precisely the conditions that produced the
-- 15,000-error storm fixed in 2.175.1.
--
-- A secret reaching :lower() throws. So the message is unwrapped, type-checked,
-- and the whole parse runs inside a pcall that latches nothing and simply drops
-- the message. A dropped callout costs one manual dropdown click. A thrown
-- error in arena prep costs the log.
--
-- === PARTY, INSTANCE, AND SAY FROM YOUR OWN GROUP =========================
--
-- THIS FILE ORIGINALLY REFUSED SAY, on the grounds that it carries ~40 yards,
-- every arena map puts the enemy inside that, and accepting it would let the
-- other team type "kill lock" and pick your bot's kill target -- a free win
-- button handed to the opponent. Recorded because the reasoning is sound in
-- general; it is the PREMISE that turned out not to hold here.
--
-- CORRECTED by the owner, same day: "when arenas start, the enemies cant see
-- our chat.. so say from everyone in my group". The 40-yard premise does not
-- apply during prep -- the teams are separated and the enemy cannot read SAY --
-- and prep is the only window this listener is armed in. See the note above
-- isGroupMember for why it is still filtered to the group rather than opened.
--
-- Party and instance stay unfiltered, because only teammates can write to them.
--
-- YELL stays out entirely: there is no reason to shout at your own bot, and it
-- carries further than SAY.
--
-- === IT CLEARS UP AFTER ITSELF ===========================================
--
-- arena_target_priority is PERSISTENT -- it survives the match, the session and
-- a /reload. Left alone, "arena2" carries into the next game where arena2 is a
-- completely different player, and the bot quietly trains the wrong target with
-- no visible cause. That is the most likely way this feature ruins a game, so
-- the value is cleared when the match ends.
--
-- It only ever clears a value IT set (`self._owned`). If the user moved the
-- dropdown by hand after the callout landed, that choice is theirs and is left
-- exactly where they put it.
local Host, AA = ...

local ArenaCallout = {}
AA.ArenaCallout = ArenaCallout

local MAX_SLOTS = 5
local CONFIG_KEY = "pvp.arena_callout"

-- Safety net for the armed window. Arena prep is a 60s countdown, so 150s is
-- far past any legitimate prep. It exists only so a missed combat event cannot
-- leave the listener armed for the whole match.
local ARM_TIMEOUT = 150

-- ============================================================================
--  SPEC TABLE
-- ============================================================================
--
-- Owned here rather than read from AA.specIdToString (aa/core/data/id_spec.lua)
-- because that table is installed into the ENGINE contract, and the engine
-- loads on demand -- for most of a session it is not there. This file must work
-- during arena prep whether or not a rotation was ever loaded.
--
-- `healer` is hardcoded rather than read from GetSpecializationRoleByID for the
-- same reason it is spelled out in the port matrix elsewhere: it is fixed data
-- with no logic to re-derive, and a nil from an API we do not control would
-- silently turn the healer preference off with no error.
local SPECS = {
    -- Death Knight
    [250]  = { name = "Blood",         class = "DEATHKNIGHT" },
    [251]  = { name = "Frost",         class = "DEATHKNIGHT" },
    [252]  = { name = "Unholy",        class = "DEATHKNIGHT" },
    -- Demon Hunter
    [577]  = { name = "Havoc",         class = "DEMONHUNTER" },
    [581]  = { name = "Vengeance",     class = "DEMONHUNTER" },
    [1480] = { name = "Devourer",      class = "DEMONHUNTER" },
    -- Druid
    [102]  = { name = "Balance",       class = "DRUID" },
    [103]  = { name = "Feral",         class = "DRUID" },
    [104]  = { name = "Guardian",      class = "DRUID" },
    [105]  = { name = "Restoration",   class = "DRUID",   healer = true },
    -- Evoker
    [1467] = { name = "Devastation",   class = "EVOKER" },
    [1468] = { name = "Preservation",  class = "EVOKER",  healer = true },
    [1473] = { name = "Augmentation",  class = "EVOKER" },
    -- Hunter
    [253]  = { name = "Beast Mastery", class = "HUNTER" },
    [254]  = { name = "Marksmanship",  class = "HUNTER" },
    [255]  = { name = "Survival",      class = "HUNTER" },
    -- Mage
    [62]   = { name = "Arcane",        class = "MAGE" },
    [63]   = { name = "Fire",          class = "MAGE" },
    [64]   = { name = "Frost",         class = "MAGE" },
    -- Monk
    [268]  = { name = "Brewmaster",    class = "MONK" },
    [269]  = { name = "Windwalker",    class = "MONK" },
    [270]  = { name = "Mistweaver",    class = "MONK",    healer = true },
    -- Paladin
    [65]   = { name = "Holy",          class = "PALADIN", healer = true },
    [66]   = { name = "Protection",    class = "PALADIN" },
    [70]   = { name = "Retribution",   class = "PALADIN" },
    -- Priest
    [256]  = { name = "Discipline",    class = "PRIEST",  healer = true },
    [257]  = { name = "Holy",          class = "PRIEST",  healer = true },
    [258]  = { name = "Shadow",        class = "PRIEST" },
    -- Rogue
    [259]  = { name = "Assassination", class = "ROGUE" },
    [260]  = { name = "Outlaw",        class = "ROGUE" },
    [261]  = { name = "Subtlety",      class = "ROGUE" },
    -- Shaman
    [262]  = { name = "Elemental",     class = "SHAMAN" },
    [263]  = { name = "Enhancement",   class = "SHAMAN" },
    [264]  = { name = "Restoration",   class = "SHAMAN",  healer = true },
    -- Warlock
    [265]  = { name = "Affliction",    class = "WARLOCK" },
    [266]  = { name = "Demonology",    class = "WARLOCK" },
    [267]  = { name = "Destruction",   class = "WARLOCK" },
    -- Warrior
    [71]   = { name = "Arms",          class = "WARRIOR" },
    [72]   = { name = "Fury",          class = "WARRIOR" },
    [73]   = { name = "Protection",    class = "WARRIOR" },
}

local CLASS_LABEL = {
    HUNTER      = "Hunter",
    PRIEST      = "Priest",
    WARLOCK     = "Warlock",
    SHAMAN      = "Shaman",
    EVOKER      = "Evoker",
    ROGUE       = "Rogue",
    DEMONHUNTER = "Demon Hunter",
    DEATHKNIGHT = "Death Knight",
    WARRIOR     = "Warrior",
    MAGE        = "Mage",
    MONK        = "Monk",
    DRUID       = "Druid",
    PALADIN     = "Paladin",
}

-- ============================================================================
--  THE SHORTHAND TABLES
-- ============================================================================
--
-- Two tiers, because "ret" and "pala" are not the same kind of statement. A
-- SPEC call names one spec; a CLASS call names up to three. When a message
-- contains both -- "kill their ret pala" -- the spec tier wins outright and the
-- class tier is not even consulted, so a Holy/Ret double-paladin comp resolves
-- to the Ret rather than to a coin flip.
--
-- AMBIGUOUS SHORTHAND IS A LIST, NOT A DROPPED TOKEN. "frost" means Frost DK
-- OR Frost Mage; "holy" means Holy Paladin OR Holy Priest; "bm" means Beast
-- Mastery OR Brewmaster. Rather than refuse those, each maps to every spec it
-- could mean and the ambiguity is settled against the ACTUAL LOBBY -- if only
-- one Frost spec is across the gate, "frost" resolves cleanly. The shorthand is
-- only ambiguous in the abstract; in a specific game it usually is not.
local SPEC_TOKENS = {
    -- Death Knight
    ["blood"] = { 250 }, ["bdk"] = { 250 }, ["blood dk"] = { 250 },
    ["fdk"] = { 251 }, ["frost dk"] = { 251 },
    ["uh"] = { 252 }, ["unholy"] = { 252 }, ["unholy dk"] = { 252 }, ["udk"] = { 252 },
    -- Demon Hunter
    ["havoc"] = { 577 },
    ["veng"] = { 581 }, ["vengeance"] = { 581 }, ["vdh"] = { 581 },
    ["devourer"] = { 1480 },
    -- Druid
    ["boomy"] = { 102 }, ["boomkin"] = { 102 }, ["moonkin"] = { 102 },
    ["balance"] = { 102 }, ["owl"] = { 102 }, ["boomy druid"] = { 102 },
    ["feral"] = { 103 }, ["kitty"] = { 103 }, ["cat"] = { 103 }, ["feral druid"] = { 103 },
    ["guardian"] = { 104 }, ["bear"] = { 104 },
    ["rdruid"] = { 105 }, ["rdru"] = { 105 }, ["resto druid"] = { 105 },
    -- Evoker
    ["devastation"] = { 1467 }, ["deva"] = { 1467 }, ["dev"] = { 1467, 1480 },
    ["pres"] = { 1468 }, ["preservation"] = { 1468 }, ["prevoker"] = { 1468 },
    ["aug"] = { 1473 }, ["augmentation"] = { 1473 }, ["augvoker"] = { 1473 },
    -- Hunter
    ["bm hunter"] = { 253 }, ["beast mastery"] = { 253 }, ["beastmaster"] = { 253 },
    ["mm"] = { 254 }, ["marks"] = { 254 }, ["marksman"] = { 254 }, ["marksmanship"] = { 254 },
    ["surv"] = { 255 }, ["survival"] = { 255 }, ["sv"] = { 255 },
    -- Mage
    ["arcane"] = { 62 },
    ["fire"] = { 63 },
    ["fmage"] = { 64 }, ["frost mage"] = { 64 },
    -- Monk
    ["brew"] = { 268 }, ["brewmaster"] = { 268 }, ["brew monk"] = { 268 }, ["bm monk"] = { 268 },
    ["ww"] = { 269 }, ["windwalker"] = { 269 }, ["ww monk"] = { 269 },
    ["mw"] = { 270 }, ["mistweaver"] = { 270 }, ["mw monk"] = { 270 },
    -- Paladin
    ["hpal"] = { 65 }, ["hpala"] = { 65 }, ["holy pala"] = { 65 }, ["holy paladin"] = { 65 },
    ["ppal"] = { 66 }, ["prot pala"] = { 66 }, ["prot pal"] = { 66 },
    ["ret"] = { 70 }, ["retribution"] = { 70 }, ["rpal"] = { 70 }, ["ret pala"] = { 70 },
    -- Priest
    ["disc"] = { 256 }, ["discipline"] = { 256 }, ["disc priest"] = { 256 }, ["dpriest"] = { 256 },
    ["hpriest"] = { 257 }, ["holy priest"] = { 257 },
    ["spriest"] = { 258 }, ["shadow"] = { 258 }, ["sp"] = { 258 }, ["shadow priest"] = { 258 },
    -- Rogue
    ["assa"] = { 259 }, ["assassination"] = { 259 }, ["sin"] = { 259 }, ["mut"] = { 259 },
    ["outlaw"] = { 260 },
    ["sub"] = { 261 }, ["subtlety"] = { 261 },
    -- Shaman
    ["ele"] = { 262 }, ["elemental"] = { 262 }, ["elesham"] = { 262 },
    ["enh"] = { 263 }, ["enhance"] = { 263 }, ["enhancement"] = { 263 },
    ["rsham"] = { 264 }, ["resto sham"] = { 264 }, ["resto shaman"] = { 264 },
    -- Warlock
    ["aff"] = { 265 }, ["affli"] = { 265 }, ["affliction"] = { 265 },
    ["demo"] = { 266 }, ["demonology"] = { 266 },
    ["destro"] = { 267 }, ["destruction"] = { 267 },
    -- Warrior
    ["arms"] = { 71 }, ["arms warr"] = { 71 },
    ["fury"] = { 72 }, ["fury warr"] = { 72 },
    ["pwarr"] = { 73 }, ["prot warr"] = { 73 },
    -- Genuinely ambiguous in the abstract; settled against the lobby.
    ["frost"] = { 251, 64 },
    ["holy"] = { 65, 257 },
    ["prot"] = { 66, 73 },
    ["protection"] = { 66, 73 },
    ["resto"] = { 105, 264 },
    ["restoration"] = { 105, 264 },
    ["bm"] = { 253, 268 },
}

local CLASS_TOKENS = {
    ["lock"] = "WARLOCK", ["warlock"] = "WARLOCK", ["wl"] = "WARLOCK", ["locky"] = "WARLOCK",
    ["rog"] = "ROGUE", ["rogue"] = "ROGUE", ["rouge"] = "ROGUE",
    ["pala"] = "PALADIN", ["pally"] = "PALADIN", ["paladin"] = "PALADIN", ["pal"] = "PALADIN",
    ["dk"] = "DEATHKNIGHT", ["deathknight"] = "DEATHKNIGHT", ["death knight"] = "DEATHKNIGHT",
    ["dh"] = "DEMONHUNTER", ["demonhunter"] = "DEMONHUNTER", ["demon hunter"] = "DEMONHUNTER",
    ["druid"] = "DRUID", ["dru"] = "DRUID",
    ["evoker"] = "EVOKER", ["evo"] = "EVOKER", ["voker"] = "EVOKER", ["dracthyr"] = "EVOKER",
    ["hunter"] = "HUNTER", ["hunt"] = "HUNTER", ["hunta"] = "HUNTER", ["huntard"] = "HUNTER",
    ["mage"] = "MAGE",
    ["monk"] = "MONK",
    ["priest"] = "PRIEST",
    ["shaman"] = "SHAMAN", ["sham"] = "SHAMAN", ["shammy"] = "SHAMAN",
    ["warrior"] = "WARRIOR", ["warr"] = "WARRIOR", ["war"] = "WARRIOR",
}

-- Class token -> every spec id of that class. Built from SPECS so the two can
-- never drift: adding a spec above is enough.
local CLASS_SPECS = {}
for specID, info in pairs(SPECS) do
    CLASS_SPECS[info.class] = CLASS_SPECS[info.class] or {}
    local list = CLASS_SPECS[info.class]
    list[#list + 1] = specID
end

-- ============================================================================
--  SLOT MAP
-- ============================================================================

-- Probe slots 1..MAX_SLOTS. See the header for why there is no count call.
function ArenaCallout:_buildSlots()
    local slots = {}
    if type(GetArenaOpponentSpec) ~= "function" then return slots end

    for i = 1, MAX_SLOTS do
        -- pcall because this is an arena, the engine is tainted, and a
        -- protected return here would otherwise take the whole prep handler
        -- down with it.
        local ok, raw = pcall(GetArenaOpponentSpec, i)
        if ok then
            local specID = tonumber(AA.UnwrapNum and AA.UnwrapNum(raw) or raw)
            local info = specID and SPECS[specID]
            if info then
                slots[#slots + 1] = {
                    slot   = i,
                    specID = specID,
                    spec   = info.name,
                    class  = info.class,
                    healer = info.healer and true or false,
                }
            end
        end
    end
    return slots
end

local function describe(entry)
    return ("%s %s"):format(entry.spec, CLASS_LABEL[entry.class] or entry.class)
end

-- ============================================================================
--  PARSING
-- ============================================================================

-- Bigrams are tested BEFORE unigrams so "frost dk" beats a bare "frost", and
-- "holy pala" beats a bare "holy". Without that ordering every two-word call
-- would degrade to its ambiguous first half.
local function tokenise(text)
    local words = {}
    for w in text:gmatch("[a-z]+") do
        words[#words + 1] = w
    end

    local specHits, classHits = {}, {}
    local i = 1
    while i <= #words do
        local pair = words[i + 1] and (words[i] .. " " .. words[i + 1]) or nil
        if pair and SPEC_TOKENS[pair] then
            specHits[#specHits + 1] = SPEC_TOKENS[pair]; i = i + 2
        elseif pair and CLASS_TOKENS[pair] then
            classHits[#classHits + 1] = CLASS_TOKENS[pair]; i = i + 2
        elseif SPEC_TOKENS[words[i]] then
            specHits[#specHits + 1] = SPEC_TOKENS[words[i]]; i = i + 1
        elseif CLASS_TOKENS[words[i]] then
            classHits[#classHits + 1] = CLASS_TOKENS[words[i]]; i = i + 1
        else
            i = i + 1
        end
    end
    return specHits, classHits
end

-- Resolve a message against the current slot map.
--
-- Returns entry, nil        -- one slot, act on it
--         nil, candidates   -- more than one survived, say so and do nothing
--         nil, nil          -- nothing recognised, stay quiet
function ArenaCallout:_resolve(text, slots)
    local specHits, classHits = tokenise(text)

    local wanted = {}
    if #specHits > 0 then
        -- SPEC TIER WINS OUTRIGHT. No falling back to the class tier when the
        -- spec call matches nobody: "ret" against a Holy-paladin-only team is a
        -- call for a player who is not there, and falling back would point the
        -- bot at the healer -- the opposite of what was said.
        for _, list in ipairs(specHits) do
            for _, id in ipairs(list) do wanted[id] = true end
        end
    else
        for _, class in ipairs(classHits) do
            for _, id in ipairs(CLASS_SPECS[class] or {}) do wanted[id] = true end
        end
    end

    local hits = {}
    for _, entry in ipairs(slots) do
        if wanted[entry.specID] then hits[#hits + 1] = entry end
    end

    if #hits == 0 then return nil, nil end
    if #hits == 1 then return hits[1], nil end

    -- Owner's call: prefer the non-healer. A "pala" in a Holy/Ret comp is far
    -- more often the Ret.
    local dps = {}
    for _, entry in ipairs(hits) do
        if not entry.healer then dps[#dps + 1] = entry end
    end
    if #dps == 1 then return dps[1], nil end

    -- Still tied -- two of the same spec, or two healers. There is no honest
    -- way to pick, and picking wrong here trains the wrong player for the whole
    -- game, so report it and leave the setting alone.
    return nil, hits
end

-- ============================================================================
--  APPLYING AND CLEARING
-- ============================================================================

function ArenaCallout:_enabled()
    if not AA.Config then return false end
    return AA.Config:Get(CONFIG_KEY, true) and true or false
end

function ArenaCallout:_apply(entry, sender, text)
    local LS = AA.EngineSettings
    if not LS then return end

    local key = "arena" .. entry.slot
    LS:Set("arena_target_priority", key)
    self._owned = key

    -- Never the chat text itself (logging standard): who called it and the result.
    AA.Log:Info("ArenaCallout", "%s called a target: arena%d (%s)",
                sender, entry.slot, describe(entry))

    if AA.Toasts then
        AA.Toasts:Post({
            category = "pvp",
            title    = "Arena callout",
            message  = ("Focus -> Arena%d  %s   (%s: \"%s\")")
                       :format(entry.slot, describe(entry), sender, text),
            level    = "info",
        })
    end
end

-- Clear ONLY a value we set. If the user moved the dropdown by hand since the
-- callout landed, that is their choice and it stays.
function ArenaCallout:_clear(reason)
    local owned = self._owned
    self._owned = nil
    if not owned then return end

    local LS = AA.EngineSettings
    if not LS then return end
    if LS:Get("arena_target_priority") ~= owned then
        AA.Log:Debug("ArenaCallout", "not clearing %s, it was changed by hand since", owned)
        return
    end

    LS:Set("arena_target_priority", "none")
    AA.Log:Info("ArenaCallout", "cleared arena target priority (%s)", reason or "match over")
end

-- ============================================================================
--  THE ARMED WINDOW
-- ============================================================================
--
-- Owner chose prep-phase only, so the listener is armed at
-- ARENA_PREP_OPPONENT_SPECIALIZATIONS and disarmed the moment combat starts.
--
-- PLAYER_REGEN_DISABLED is the disarm signal rather than the ARENA_PREPARATION
-- aura dropping, because reading an aura in a restricted instance under engine
-- taint is the exact operation that produced the 2.175.1 error storm. Combat
-- entry is an event, not a read -- nothing to taint.
--
-- The cost of that choice is a small grace period between the gates opening and
-- the first swing, during which a callout still lands. That is a feature, not a
-- gap: teams call the target as the gates open at least as often as before.

function ArenaCallout:_arm()
    if not self:_enabled() then return end

    -- New match: whatever we set last time is meaningless now.
    self:_clear("new match")

    local slots = self:_buildSlots()
    self._slots = slots
    self._armed = #slots > 0
    self._armToken = (self._armToken or 0) + 1
    self._sayUnverifiedLogged = false

    if not self._armed then
        AA.Log:Debug("ArenaCallout", "prep fired but no opponent specs resolved")
        return
    end

    local parts = {}
    for _, e in ipairs(slots) do
        parts[#parts + 1] = ("arena%d=%s"):format(e.slot, describe(e))
    end
    AA.Log:Info("ArenaCallout", "armed: %s", table.concat(parts, ", "))

    local token = self._armToken
    if C_Timer and C_Timer.After then
        C_Timer.After(ARM_TIMEOUT, function()
            if self._armToken == token then self._armed = false end
        end)
    end
end

-- === SAY IS ACCEPTED FROM YOUR OWN GROUP =================================
--
-- Owner 2026-08-23: "i want to listen to say as well as party / instance, but
-- only when in prep as we do now" -- then, correcting the objection below:
-- "when arenas start, the enemies cant see our chat.. so say from everyone in
-- my group".
--
-- OWNER RULING on live mechanics, and it supersedes the reasoning this file
-- shipped with. The original header refused SAY because "SAY carries ~40 yards
-- and the enemy team is inside that radius in every arena map", so an opponent
-- could type "kill lock" and choose your kill target. That premise is wrong for
-- the window this feature runs in: during prep the teams are separated and the
-- enemy cannot read your SAY at all. The listener is only ever armed in prep
-- (ARENA_PREP_OPPONENT_SPECIALIZATIONS -> PLAYER_REGEN_DISABLED), so the attack
-- it was guarding against cannot happen.
--
-- Still filtered to the GROUP rather than opened outright, because the arming
-- window is a safety net and not a guarantee -- a missed PLAYER_REGEN_DISABLED
-- leaves the listener armed until ARM_TIMEOUT (150s), which is well into a live
-- match. Restricting to group members means that even in that failure the worst
-- case is a teammate calling a target, which is the feature working.
--
-- Matched on GUID, not name: names are not unique across realms and an arena is
-- cross-realm by definition. The comparison runs INSIDE _onChat's pcall,
-- because a CHAT_MSG payload can be SECRET under ForceTaint_Strong and
-- comparing a secret throws.
local GROUP_UNITS = { "player", "party1", "party2", "party3", "party4" }

-- Three-valued, and the third value is the point:
--   true  -- the sender is in our group
--   false -- we read the group cleanly and the sender is not in it
--   nil   -- we could not read a single group GUID, so we cannot tell
--
-- The old two-valued version folded nil into false, which means every way of
-- failing to READ the group looked identical to "this is an enemy" and dropped
-- the message. Under ForceTaint_Strong UnitGUID can hand back a SECRET, and a
-- SECRET fails type(guid) == "string" -- so a taint change alone could switch
-- SAY off across every map with no error and no log line. See _onChat for what
-- the caller does with nil.
local function isGroupMember(senderGuid)
    if type(senderGuid) ~= "string" or senderGuid == "" then return nil end

    local readAny = false

    local function matches(unit)
        local guid
        local ok = pcall(function()
            if UnitExists and not UnitExists(unit) then return end
            guid = UnitGUID and UnitGUID(unit)
        end)
        if not (ok and guid) then return false end
        guid = AA.Unwrap and AA.Unwrap(guid) or guid
        if type(guid) ~= "string" then return false end  -- SECRET, or not read
        readAny = true
        return guid == senderGuid
    end

    for _, unit in ipairs(GROUP_UNITS) do
        if matches(unit) then return true end
    end

    -- Raid-framed group. Never true in an arena party, so this whole block is
    -- skipped there; it exists so RAID chat resolves in a battleground.
    local inRaid = false
    pcall(function() inRaid = (IsInRaid and IsInRaid()) or false end)
    if inRaid == true then
        local n = 0
        pcall(function() n = (GetNumGroupMembers and GetNumGroupMembers()) or 0 end)
        if type(n) ~= "number" then n = 0 end
        if n > 40 then n = 40 end
        for idx = 1, n do
            if matches("raid" .. idx) then return true end
        end
    end

    if not readAny then return nil end
    return false
end

function ArenaCallout:_onChat(msg, sender, isSay, senderGuid)
    if not self._armed then return end
    if not self:_enabled() then return end

    if isSay then
        local guid = AA.Unwrap and AA.Unwrap(senderGuid) or senderGuid
        local mine = isGroupMember(guid)

        if mine == false then
            -- Read the group cleanly and this sender is not in it. Dropped --
            -- but at Debug rather than in silence. The silent version of this
            -- drop is what hid the argument-offset bug (see Init) for the whole
            -- life of the feature: SAY looked registered, armed and wired, and
            -- produced not one line either way.
            AA.Log:Debug("ArenaCallout", "SAY from outside the group, ignored")
            return
        end

        if mine == nil then
            -- Could not read the group at all. ACCEPTED, not dropped. Owner's
            -- ruling on live mechanics: the enemy team's chat is never
            -- delivered to us inside an arena, so anything reaching a listener
            -- that is only armed during prep came from a teammate. Failing
            -- closed here buys no safety the arming window does not already
            -- give, and failing closed is exactly what "SAY is broken" looks
            -- like from the outside.
            if not self._sayUnverifiedLogged then
                self._sayUnverifiedLogged = true
                AA.Log:Warn("ArenaCallout",
                            "could not read any group GUID, accepting SAY "
                            .. "unverified for this match")
            end
        end
    end

    -- See the header. Chat payloads can be SECRET; :lower() on one throws.
    local text = AA.Unwrap and AA.Unwrap(msg) or msg
    if type(text) ~= "string" or text == "" then return end
    local who = AA.Unwrap and AA.Unwrap(sender) or sender
    if type(who) ~= "string" or who == "" then who = "Someone" end

    -- Strip the realm off "Name-Realm" for the toast.
    who = who:match("^([^%-]+)") or who

    local entry, tied = self:_resolve(text:lower(), self._slots or {})

    if entry then
        self:_apply(entry, who, text)
        return
    end

    if tied then
        local parts = {}
        for _, e in ipairs(tied) do
            parts[#parts + 1] = ("arena%d (%s)"):format(e.slot, describe(e))
        end
        local joined = table.concat(parts, " and ")
        AA.Log:Info("ArenaCallout", "A call matched %s, so it was ignored", joined)
        if AA.Toasts then
            AA.Toasts:Post({
                category = "pvp",
                title    = "Arena callout",
                message  = ("\"%s\" matched %s -- ignored, pick one by hand")
                           :format(text, joined),
                level    = "warn",
            })
        end
    end
end

-- ============================================================================
--  INIT
-- ============================================================================

function ArenaCallout:Init()
    if self._inited then return end
    self._inited = true

    self._armed = false
    self._slots = {}

    local f = Host.CreateEventFrame("Frame")
    f:RegisterEvent("ARENA_PREP_OPPONENT_SPECIALIZATIONS")
    f:RegisterEvent("PLAYER_REGEN_DISABLED")
    f:RegisterEvent("PLAYER_ENTERING_WORLD")

    -- Teammate channels: anyone who can write to these is on our side.
    f:RegisterEvent("CHAT_MSG_PARTY")
    f:RegisterEvent("CHAT_MSG_PARTY_LEADER")
    f:RegisterEvent("CHAT_MSG_INSTANCE_CHAT")
    f:RegisterEvent("CHAT_MSG_INSTANCE_CHAT_LEADER")
    -- RAID/RAID_LEADER: an arena party never uses them, but a raid-framed
    -- group (battleground, or a premade that formed as a raid before queueing)
    -- routes group chat here rather than to PARTY, and the callout should hear
    -- a teammate the same way whichever frame the group happens to be in.
    f:RegisterEvent("CHAT_MSG_RAID")
    f:RegisterEvent("CHAT_MSG_RAID_LEADER")
    -- SAY is admitted but filtered to the player's GROUP in _onChat -- see
    -- the note there. YELL stays out entirely: it carries further than SAY and
    -- there is no reason to shout at your own team.
    f:RegisterEvent("CHAT_MSG_SAY")

    f:SetScript("OnEvent", function(_, event, ...)
        -- Captured positionally, NOT as a named parameter list. What this
        -- replaced read
        --     function(_, event, a, b, c, d, e, g, h, i, j, k, guid)
        -- which skips "f" -- the frame local above owns that name -- so every
        -- name after it sat one argument early and "guid" landed on arg11
        -- (lineID, a number) instead of arg12. isGroupMember's first line is
        -- type(senderGuid) ~= "string", so it rejected EVERY sender and SAY
        -- never matched once, silently, from the day SAY was admitted.
        local a, b = ...
        local guid = select(12, ...)

        -- One pcall around every path. In arena prep, under a tainted engine,
        -- an uncaught throw here would fire on every party message for the
        -- whole match.
        local ok, err = pcall(function()
            if event == "ARENA_PREP_OPPONENT_SPECIALIZATIONS" then
                self:_arm()
            elseif event == "PLAYER_REGEN_DISABLED" then
                self._armed = false
            elseif event == "PLAYER_ENTERING_WORLD" then
                self._armed = false
                self:_clear("left the arena")
            else
                -- arg12 of a CHAT_MSG_* event is the sender GUID, which is what
                -- the SAY filter needs; party/instance/raid ignore it.
                self:_onChat(a, b, event == "CHAT_MSG_SAY", guid)
            end
        end)
        if not ok then
            AA.Log:Error("ArenaCallout", "handler failed on %s: %s",
                        tostring(event), tostring(err))
        end
    end)

    AA.Log:Debug("ArenaCallout", "ready (%s)",
                self:_enabled() and "enabled" or "disabled")
end

return ArenaCallout
