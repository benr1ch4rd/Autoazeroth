-- aa/ui/panels/object_inspector.lua
-- Detail panel for the selected object. Docked to the BOTTOM edge of the
-- Object Manager, mirroring how the filter pane docks to the right.
--
-- Three columns: identity/unit, live state + facing, and the aura list. Plus a
-- "Path To" action that walks the character to the selected object.
--
-- === WHY THE EXPENSIVE READ LIVES HERE ===================================
--
-- MEASURED: WoW's Unit* APIs do not accept a raw object pointer
-- (UnitLevel(ptr)=0, UnitClass(ptr)=nil, UnitExists(ptr)=false) but work fully
-- through a unit TOKEN (90 / "Rogue" / true). None of it is secret.
--
-- Tokens are acquired through ObjectManager:WithToken, which prefers one that
-- already exists and otherwise borrows mouseover -- never focus. Focus puts a
-- visible FocusFrame in the player's UI; mouseover is transient and reads
-- identically (measured: same name, level, class and auras).
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local Inspector = {
    _frame = nil,
    _entry = nil,
    _cols = { {}, {}, {} },
}

-- MEASURED: the middle column emitted 17 lines while only 15 were rendered, so
-- Heading and "Toward You" were built and then silently dropped -- the facing
-- maths was correct all along, it just never reached a FontString. The fix is
-- not a bigger number but a scroll frame: rows go up to MAX_ROWS, VISIBLE_ROWS
-- of them fit on screen, and anything past that scrolls instead of vanishing.
-- 41 covers the worst case, a unit carrying the full 40 auras plus its header.
local MAX_ROWS     = 42
local VISIBLE_ROWS = 13
local ROW_PITCH    = 16
local ROW_TOP      = 34
local PANEL_HEIGHT = ROW_TOP + VISIBLE_ROWS * ROW_PITCH + 12

-- Label column width. Fixed, because that is the only thing that makes the
-- values line up (see fmt).
local LABEL_W = 88

local COMPASS = { "N", "NW", "W", "SW", "S", "SE", "E", "NE" }

local POWER_TYPES = {
    [0] = "Mana", [1] = "Rage", [2] = "Focus", [3] = "Energy",
    [4] = "Combo Points", [6] = "Runic Power", [7] = "Soul Shards",
    [8] = "\076unar Power", [9] = "Holy Power", [11] = "Maelstrom",
    [12] = "Chi", [13] = "Insanity", [17] = "Fury", [18] = "Pain",
    [19] = "Essence",
}

-- === AURAS ===============================================================
--
-- MEASURED: the engine object attribute `.auras` reads NIL on a player, so it is
-- not the source. The real path is the one the charter and [ENG-3.4] both name:
--   Unlock(C_UnitAuras.GetAuraDataByIndex, token, i, filter)
-- and the engine exposes the same native as protected.GetAuraDataByIndex,
-- complete with the recursive secretunwrap an aura table needs (it is secret all
-- the way down). Using THEIR wrapper rather than rolling our own keeps the
-- laundering in one place.
local function readAuras(tok, filter, out, kind)
    local LN = AA.Engine
    local getter = LN and LN.protected and LN.protected.GetAuraDataByIndex
    if type(getter) ~= "function" then return end
    for i = 1, 40 do
        local ok, a = pcall(getter, tok, i, filter)
        if not ok or type(a) ~= "table" then break end
        local name = a.name
        if not name or name == "" then break end
        out[#out + 1] = {
            name = name,
            kind = kind,
            stacks = tonumber(a.applications) or tonumber(a.charges) or 0,
            expires = tonumber(a.expirationTime) or 0,
            duration = tonumber(a.duration) or 0,
            spellId = tonumber(a.spellId),
            dispel = a.dispelName,
            -- fileID for the icon. Rendered inline with |T...|t rather than as
            -- a Texture frame: the rows are FontStrings, and an escape sequence
            -- costs nothing and scrolls/aligns with the text automatically.
            icon = tonumber(a.icon),
        }
    end
end

-- Labels are written lower-case at the call sites (they read as field names
-- there) and capitalised on the way out, so there is one place to change the
-- presentation. Acronyms and two-word keys need spelling out; everything else
-- is just a leading upper-case letter.
local LABEL_OVERRIDE = {
    guid        = "GUID",
    pvp         = "PvP",
    afk         = "AFK",
    inCombat    = "In Combat",
    canAttack   = "Can Attack",
    isDead      = "Is Dead",
    targetOf    = "Target Of",
    ["toward you"] = "Toward You",
}

local function label(k)
    return LABEL_OVERRIDE[k] or (k:gsub("^%l", string.upper))
end

-- Returns a PAIR, not a formatted string.
--
-- The old version padded the label to 13 characters with %-13s, which cannot
-- align anything: the panel font is proportional, so "Name" + 9 spaces and
-- "Title" + 8 spaces are different widths on screen and every value started at
-- a slightly different x. Alignment has to come from layout, so a row is two
-- FontStrings at fixed positions and this just says which is which.
--
-- A row that is a plain string instead spans the whole column (headers, blanks,
-- aura lines).
local function fmt(k, v)
    return { label(k), tostring(v) }
end

local function unw(v)
    if AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
    end
    return v
end

-- === ICONS ===============================================================
--
-- Every icon here is an inline texture ESCAPE inside the FontString, not a
-- Texture frame. The panel is columns of plain FontStrings, so an escape
-- aligns and scrolls with its own line for free, whereas a real texture would
-- need a frame per row plus its own layout pass.
local ICON_SIZE = 16

local FACTION_ICON = {
    Horde    = "Interface\\Timer\\Horde-Logo",
    Alliance = "Interface\\Timer\\Alliance-Logo",
}

-- No API hands these back -- PLAYER_FACTION_COLORS is not a reliable global --
-- so they are the brand colours, written out.
local FACTION_COLOR = {
    Horde    = "|cffe50d12",
    Alliance = "|cff0078ff",
}

local function colored(prefix, text)
    if not prefix then return tostring(text) end
    return prefix .. tostring(text) .. "|r"
end

local YELLOW = "|cffffd100"

-- Green at full, through yellow at half, to red at empty -- the same ramp the
-- default unit frames use, so a glance reads the same way it does on a
-- nameplate. Both channels saturate by the midpoint, which is what puts a true
-- yellow at 50% rather than a muddy olive.
local function healthColor(pct)
    local p = math.max(0, math.min(1, pct or 0))
    return ("|cff%02x%02x00"):format(
        math.floor(math.min(1, 2 * (1 - p)) * 255),
        math.floor(math.min(1, 2 * p) * 255))
end

-- The same lookup as classColor below, but as three 0-1 floats instead of a
-- text escape -- SetVertexColor wants numbers, and re-parsing the hex out of a
-- "|cffRRGGBB" string to get them back would be silly.
local function classRGB(classFile)
    if not classFile then return nil end
    local t = RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
    if type(t) == "table" and type(t.r) == "number" then return t.r, t.g, t.b end
    if type(GetClassColor) == "function" then
        local ok, r, g, b = pcall(GetClassColor, classFile)
        if ok and type(r) == "number" then return r, g, b end
    end
    return nil
end

-- classFile is the locale-independent token ("DRUID") every colour source is
-- keyed by. RAID_CLASS_COLORS is the usual one and already carries a ready-made
-- escape in .colorStr; GetClassColor is the fallback for when it does not.
local function classColor(classFile)
    if not classFile then return nil end
    local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
    if type(c) == "table" then
        if type(c.colorStr) == "string" then return "|c" .. c.colorStr end
        if type(c.r) == "number" then
            return ("|cff%02x%02x%02x"):format(
                math.floor(c.r * 255), math.floor(c.g * 255), math.floor(c.b * 255))
        end
    end
    if type(GetClassColor) == "function" then
        local ok, r, g, b, hex = pcall(GetClassColor, classFile)
        if ok then
            if type(hex) == "string" then return "|c" .. hex end
            if type(r) == "number" then
                return ("|cff%02x%02x%02x"):format(
                    math.floor(r * 255), math.floor(g * 255), math.floor(b * 255))
            end
        end
    end
    return nil
end

-- Accepts a path or a numeric fileID -- aura and spec icons come back as
-- fileIDs, which |T renders directly.
local function iconStr(tex, size)
    if tex == nil or tex == "" then return "" end
    return ("|T%s:%d:%d|t "):format(tostring(tex), size or ICON_SIZE, size or ICON_SIZE)
end

-- The class rings are one 256x256 atlas. CLASS_ICON_TCOORDS gives the cell as
-- 0-1 fractions; the inline escape wants pixel bounds, hence the x256.
local function classIconStr(classFile, size)
    local t = classFile and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[classFile]
    if not t then return "" end
    size = size or ICON_SIZE
    return ("|TInterface\\TargetingFrame\\UI-Classes-Circles:%d:%d:0:0:256:256:%d:%d:%d:%d|t ")
        :format(size, size, t[1] * 256, t[2] * 256, t[3] * 256, t[4] * 256)
end

local function ptrOf(o)
    return rawget(o, "truePointer") or rawget(o, "pointer")
end

-- === FACING ==============================================================
--
-- Two different questions, both worth answering:
--   heading  -- which way are they pointing, in world terms
--   relative -- are they pointing AT ME
--
-- WoW orientation is radians counter-clockwise from +x, the same convention
-- atan2 uses, so the bearing to the player and the unit's own rotation are
-- directly comparable. Inside 90 degrees of the bearing counts as facing.
local function facingInfo(o)
    local ptr = ptrOf(o)
    local rot
    local rf = AA.Host.ObjectRotation or AA.Host.ObjectRawRotation or AA.Host.ObjectFacing
    if ptr and type(rf) == "function" then
        local ok, r = pcall(rf, ptr)
        if ok and type(r) == "number" then rot = r % (math.pi * 2) end
    end
    if not rot then return nil end

    local deg = math.floor(rot * 180 / math.pi + 0.5) % 360
    -- 8-point compass. +x is East in WoW's frame, and the table starts at N,
    -- so the index is offset by a quarter turn.
    local idx = (math.floor((deg + 22.5) / 45) % 8) + 1
    local compass = COMPASS[idx] or "?"

    local towards
    local okP, px, py = pcall(function()
        local a, b = AA.Host.ObjectPosition("player")
        return a, b
    end)
    local ox, oy
    pcall(function() ox, oy = o.position() end)
    if okP and type(px) == "number" and type(ox) == "number" then
        -- "Is he pointed at me" is meaningless when he IS me -- the bearing from
        -- a point to itself is atan2(0, 0), which is 0 and would print a
        -- confident "YES". Anything under a yard is the same degenerate case.
        local sep = math.sqrt((px - ox) ^ 2 + (py - oy) ^ 2)
        if sep >= 1 then
            local bearing = math.atan2(py - oy, px - ox) % (math.pi * 2)
            local diff = math.abs((bearing - rot + math.pi) % (math.pi * 2) - math.pi)
            towards = math.deg(diff)
        end
    end
    return { deg = deg, compass = compass, offBy = towards }
end

-- === SPEC, VIA AN INSPECT ROUND-TRIP =====================================
--
-- Another player's spec is NOT directly readable: UnitSpecializationID does not
-- take a pointer, and GetInspectSpecialization returns 0 until an inspect has
-- actually completed. MEASURED on a live player: CanInspect=true,
-- GetInspectSpecialization=0.
--
-- So it is asynchronous by nature -- NotifyInspect, wait for INSPECT_READY,
-- then read. Results are cached per GUID because a spec does not change while
-- you watch, and re-requesting per refresh would spam the server.
--
-- Deliberately NOT auto-requested for every row: NotifyInspect is a server
-- round-trip and firing one per object per refresh would be both rude and
-- conspicuous. It fires once, for the object actually being inspected.
local specCache = {}

-- Returns name, icon -- the icon being the fileID GetSpecializationInfoByID
-- hands back in slot 4, cached alongside the name so the icon costs nothing.
function Inspector:_specInfo(tok)
    local guid
    pcall(function() guid = AA.Unwrap and AA.Unwrap(UnitGUID(tok)) or UnitGUID(tok) end)
    if type(guid) ~= "string" then return "-" end

    local hit = specCache[guid]
    if hit then return hit.name, hit.icon end

    -- Your OWN spec needs no round-trip at all -- GetSpecialization returns the
    -- active index straight away. MEASURED: index 1 -> "Balance", while the
    -- inspect path sat on "(inspecting...)" indefinitely for self.
    if AA.SafeBool(false, function() return UnitIsUnit(tok, "player") end) then
        local nm, ic
        pcall(function()
            local idx = GetSpecialization()
            if idx then
                local _, n, _, i = GetSpecializationInfo(idx)
                nm, ic = unw(n), unw(i)
            end
        end)
        if type(nm) == "string" and nm ~= "" then
            specCache[guid] = { name = nm, icon = tonumber(ic) }
            return nm, tonumber(ic)
        end
    end

    local canInspect = AA.SafeBool(false, function() return CanInspect(tok) end)
    if not canInspect then return "(cannot inspect)" end

    -- Already resolved by a previous request?
    local id
    pcall(function() id = GetInspectSpecialization and GetInspectSpecialization(tok) end)
    id = tonumber(AA.UnwrapNum and AA.UnwrapNum(id) or id) or 0
    if id > 0 then
        local nm, ic
        pcall(function()
            local _, n, _, i = GetSpecializationInfoByID(id)
            nm, ic = unw(n), unw(i)
        end)
        if type(nm) == "string" and nm ~= "" then
            specCache[guid] = { name = nm, icon = tonumber(ic) }
            return nm, tonumber(ic)
        end
    end

    -- Request once, and let the next refresh pick up the answer.
    if not self._inspectSent then self._inspectSent = {} end
    if not self._inspectSent[guid] then
        self._inspectSent[guid] = true
        pcall(function() NotifyInspect(tok) end)
        return "(inspecting...)"
    end
    return "(unavailable)"
end

-- === HARVEST =============================================================

function Inspector:Harvest(o)
    local OM = AA.ObjectManager
    local L, M, R = {}, {}, {}
    if not (o and OM) then return L, M, R end

    local d = OM:Describe(o) or {}
    local ptr = ptrOf(o)

    -- ONE token for the whole harvest, via the object manager's acquirer.
    --
    -- It prefers a token that ALREADY exists (target/focus/party/nameplate --
    -- free, changes nothing) and only borrows `mouseover` when none does,
    -- restoring it afterwards. It does NOT touch focus: a FocusFrame appearing
    -- in the player's UI every time a row is clicked is a state change nobody
    -- asked for, and mouseover reads identically -- measured: name, level,
    -- class and auras all came back the same.
    --
    -- EVERY read lives inside the callback. WithToken releases on return, so a
    -- token captured out of it would be stale by the time it was used -- and
    -- holding the borrow open across all ~30 reads is the point: one borrow,
    -- one release, no window where it can be left set.
    local tok

    local function u(list, label, fn, idx)
        if not tok then list[#list + 1] = fmt(label, "-") return end
        local ok, a, b = pcall(fn)
        if not ok then list[#list + 1] = fmt(label, "ERR") return end
        local v = (idx == 2) and b or a
        if AA.Unwrap then
            local okU, uv = pcall(AA.Unwrap, v)
            if okU then v = uv end
        end
        -- Flags read at a glance: green true, red false. Everything on this
        -- panel that is boolean is a state you are scanning for, not reading.
        if type(v) == "boolean" then
            list[#list + 1] = fmt(label,
                v and "|cff4ade80true|r" or "|cffff6b6bfalse|r")
            return
        end
        list[#list + 1] = fmt(label, (v == nil or v == "") and "-" or v)
    end

    OM:WithToken(ptr, d.guid, function(t)
    tok = t

    -- Class read FIRST: the name and title are drawn in the class colour, so
    -- the colour has to exist before the identity block is built.
    local classLoc, classFile
    if tok then pcall(function()
        local a, b = UnitClass(tok)
        classLoc, classFile = unw(a), unw(b)
    end) end
    local cc = classColor(classFile)

    -- Published for the ground marker, which draws every frame and must not do
    -- a token borrow of its own to find out what colour to be. The engine's own
    -- .classColor attribute would be the obvious source, but it MEASURED nil on
    -- a player object, so the token read that already happened here is it.
    local cr, cg, cb = classRGB(classFile)
    self._entryRGB = cr and { cr, cg, cb } or nil

    L[#L + 1] = "|cff00d4ffIDENTITY|r"
    L[#L + 1] = fmt("name", colored(cc, d.name))
    -- UnitPVPName returns the NAME with the title woven into it ("Grand Marshal
    -- Bob", "Bob the Explorer") -- there is no API that hands back the title on
    -- its own. The line above already shows the name, so subtract it and keep
    -- only what the title contributed. Untitled units come back as just the
    -- name, which subtracts to nothing and renders "-".
    local titleOnly = "-"
    if tok then
        local pn, un
        pcall(function() pn, un = unw(UnitPVPName(tok)), unw(UnitName(tok)) end)
        if type(pn) == "string" and type(un) == "string" and un ~= "" then
            -- Names can carry a realm suffix and other non-word characters, so
            -- escape before using it as a pattern.
            local t = (pn:gsub((un:gsub("(%W)", "%%%1")), ""))
            t = (t:gsub("^[%s,]+", "")):gsub("%s+$", "")
            if t ~= "" then titleOnly = t end
        end
    end
    L[#L + 1] = fmt("title", titleOnly == "-" and "-" or colored(cc, titleOnly))
    u(L, "guild",     function() return GetGuildInfo(tok) end)
    L[#L + 1] = fmt("guid", tostring(d.guid or "-"):sub(1, 30))
    L[#L + 1] = ""
    L[#L + 1] = "|cff00d4ffUNIT|r"
    u(L, "level",     function() return UnitLevel(tok) end)

    -- class / spec / faction all carry their icon inline. classFile is the
    -- locale-independent token ("WARRIOR") that indexes the ring atlas; the
    -- localised name is what gets shown next to it.
    local classLoc, classFile
    if tok then pcall(function()
        local a, b = UnitClass(tok)
        classLoc, classFile = unw(a), unw(b)
    end) end
    -- Spec is coloured by CLASS, not by spec: a spec has no colour of its own,
    -- and reading "Balance" in druid orange is how the rest of the UI presents
    -- it everywhere else.
    L[#L + 1] = fmt("class", classIconStr(classFile) .. colored(cc, classLoc or "-"))

    local specNm, specIcon = "-", nil
    if tok then specNm, specIcon = Inspector:_specInfo(tok) end
    L[#L + 1] = fmt("spec", iconStr(specIcon) .. colored(cc, specNm or "-"))

    u(L, "race",      function() return UnitRace(tok) end, 2)

    local fac
    if tok then pcall(function() fac = unw(UnitFactionGroup(tok)) end) end
    L[#L + 1] = fmt("faction",
        iconStr(FACTION_ICON[fac]) .. colored(FACTION_COLOR[fac], fac or "-"))

    M[#M + 1] = "|cff00d4ffSTATE|r"
    -- REAL numbers, not just a percentage -- measured readable through the
    -- token: 569580/569580 hp, 250000/250000 power on another player.
    local hp, hpMax, pw, pwMax, pwType
    if tok then
        pcall(function()
            hp     = AA.UnwrapNum(UnitHealth(tok))
            hpMax  = AA.UnwrapNum(UnitHealthMax(tok))
            pw     = AA.UnwrapNum(UnitPower(tok))
            pwMax  = AA.UnwrapNum(UnitPowerMax(tok))
            pwType = AA.UnwrapNum(UnitPowerType(tok))
        end)
    end
    if hp and hpMax and hpMax > 0 then
        local pct = hp / hpMax
        M[#M + 1] = fmt("health", colored(healthColor(pct),
            ("%d / %d  (%d%%)"):format(hp, hpMax, pct * 100)))
    else
        local raw = tonumber(d.hp)
        M[#M + 1] = fmt("health", (raw or -1) >= 0
            and colored(healthColor(raw / 100), raw .. "%") or "-")
    end
    if pw and pwMax and pwMax > 0 then
        M[#M + 1] = fmt(POWER_TYPES[pwType] or "power",
            ("%d / %d  (%d%%)"):format(pw, pwMax, (pw / pwMax) * 100))
    end
    -- LIVE range, recomputed from raw positions every refresh.
    --
    -- d.distance comes off the object manager's bucket, which only rebuilds on
    -- its 1.25s cadence while the bot is stopped -- so the number sat frozen
    -- while you walked. Computing it here from ObjectPosition makes it move
    -- with the character, the same way the aura timers do.
    --
    -- BOTH ObjectPosition calls are pcall'd. MEASURED: the unprotected
    -- ObjectPosition("player") threw, and because it sat mid-way through the
    -- WithToken callback it took the whole rest of the harvest with it -- STATE
    -- stopped after the power line and the AURAS column came back empty. An
    -- unreadable position must cost the distance line, nothing more.
    local liveDist
    do
        local px, py, pz, ox, oy, oz
        if type(AA.Host.ObjectPosition) == "function" then
            local okm, a0, b0, c0 = pcall(AA.Host.ObjectPosition, "player")
            if okm then px, py, pz = unw(a0), unw(b0), unw(c0) end
            if ptr then
                local okp, a1, b1, c1 = pcall(AA.Host.ObjectPosition, ptr)
                if okp then ox, oy, oz = unw(a1), unw(b1), unw(c1) end
            end
        end
        if type(px) == "number" and type(ox) == "number" then
            local dx, dy, dz = ox - px, oy - py, (oz or pz) - pz
            liveDist = math.sqrt(dx * dx + dy * dy + dz * dz)
        end
    end
    -- Published so the title bar can show the same live number rather than the
    -- stale bucket one.
    self._liveDist = liveDist
    M[#M + 1] = fmt("distance",
        ("%.2f yd"):format(liveDist or tonumber(d.distance) or -1))
    M[#M + 1] = fmt("position", colored(YELLOW,
        ("%.0f, %.0f, %.0f"):format(d.x or 0, d.y or 0, d.z or 0)))
    u(M, "moving",    function() return (AA.UnwrapNum(GetUnitSpeed(tok)) or 0) > 0 end)
    u(M, "inCombat",  function() return UnitAffectingCombat(tok) end)
    u(M, "pvp",       function() return UnitIsPVP(tok) end)
    u(M, "afk",       function() return UnitIsAFK(tok) end)
    u(M, "canAttack", function() return UnitCanAttack("player", tok) end)
    u(M, "isDead",    function() return UnitIsDead(tok) end)
    u(M, "casting",   function() return UnitCastingInfo(tok) end)
    u(M, "targetOf",  function() return UnitName(tok .. "target") end)

    -- FACING heads the right-hand column, above the auras. It belongs next to
    -- them rather than tacked onto the end of STATE: in a fight "is he pointed
    -- at me" and "what is he carrying" are read together.
    R[#R + 1] = "|cff00d4ffFACING|r"
    local fi = facingInfo(o)
    if fi then
        R[#R + 1] = fmt("heading", ("%d deg (%s)"):format(fi.deg, fi.compass))
        if fi.offBy then
            local facingYou = fi.offBy < 90
            R[#R + 1] = fmt("toward you",
                ("%s (off by %d deg)"):format(facingYou and "|cff4ade80YES|r" or "no",
                    math.floor(fi.offBy + 0.5)))
        else
            R[#R + 1] = fmt("toward you", "-")
        end
    else
        R[#R + 1] = fmt("heading", "unreadable")
    end
    R[#R + 1] = ""

    local auras = {}
    if tok then
        readAuras(tok, "HELPFUL", auras, "buff")
        readAuras(tok, "HARMFUL", auras, "debuff")
    end
    -- Published for the hover tooltips. Kept as a field rather than passed
    -- along, because the tooltip fires from a mouse event long after Harvest
    -- has returned and the token has been released.
    self._auras = auras
    -- Where the aura list starts, so the hover hot zones can map a ROW back to
    -- an aura index. FACING sits above them now, so the offset is no longer the
    -- constant 1 it was when AURAS was the first line in the column.
    self._auraRow0 = #R + 1
    R[#R + 1] = ("|cff00d4ffAURAS|r  |cff888888%d|r"):format(#auras)
    if #auras > 0 then
        local now = GetTime()
        for i = 1, math.min(#auras, MAX_ROWS - self._auraRow0) do
            local a = auras[i]
            -- expirationTime is an absolute GetTime stamp; 0 means no duration
            -- (a permanent aura), which must render as such rather than "0s".
            local left = (a.expires > 0) and (a.expires - now) or nil
            -- Spell ID shown inline, not just in the tooltip: it is the thing
            -- you actually need when authoring a rotation, and having to hover
            -- each one to read it defeats the point of a list.
            R[#R + 1] = ("%s%s%-15s|r %s%s %s"):format(
                iconStr(a.icon, 15),
                a.kind == "debuff" and "|cffff6666" or "|cff88ff88",
                tostring(a.name):sub(1, 15),
                left and ("|cff888888" .. ("%.0fs"):format(math.max(0, left)) .. "|r")
                    or "|cff555555--|r",
                (a.stacks or 0) > 1 and (" |cffffcc00x" .. a.stacks .. "|r") or "",
                a.spellId and ("|cff5599cc#" .. a.spellId .. "|r") or "")
        end
        local shown = math.min(#auras, MAX_ROWS - self._auraRow0)
        if #auras > shown then
            R[#R + 1] = ("|cff555555... %d more|r"):format(#auras - shown)
        end
    else
        R[#R + 1] = "|cff555555(none)|r"
    end

    end)
    -- No restore here on purpose: WithToken owns acquiring AND releasing, so
    -- there is exactly one place that can leak a borrowed token, and it always
    -- runs. The old code restored focus by hand right here, which meant an
    -- early return anywhere above would have left the player's focus changed.

    return L, M, R
end

-- === GROUND CIRCLE =======================================================
--
-- One textured ground ellipse under the inspected object, drawn through
-- AA.WorldDraw. Deliberately NOT through AA.Engine.Draw: MEASURED, AA.Engine.Draw
-- registers fine and the callback is correct -- driving it by hand produced
-- exactly the right FilledCircle/Outline calls -- but nothing reaches the screen
-- unless AA._routine_loaded is true (drawings.lua:1897). That flag means "a
-- rotation is running", and you inspect things with the bot switched off.
-- AA.WorldDraw has no dispatcher of its own to be gated by; see its header.
local CIRCLE_RADIUS = 1.25
local CIRCLE_RGB = { 1, 0.82, 0 }
-- Fill under ring, the pairing the engine's own modules use: a low-alpha disc with a
-- stronger outline over it.
local DISC_ALPHA = 0.55
local RING_ALPHA = 0.9

-- === THIS WAS A FORK OF world_draw, AND THE FORK HAD ROTTED =============
--
-- Until 2026-09-26 this file carried its own copy of the whole ground-quad
-- renderer -- a local worldToScreen, the five-point conic solve, draw3DTexture,
-- ~200 lines from the same source aa/ui/world_draw.lua was built from. The copy
-- diverged, and the divergence IS the owner's 2026-09-25 report: "when a circle
-- texture is BEHIND me, my entire screen goes the colour of that circle".
--
-- Two defects, both fixed in world_draw.lua on 2026-09-25, neither carried
-- across:
--
--   1. The behind-camera guard read `visible == false`. MEASURED
--      (world_draw.lua:87-111): the native reports off-screen with visible =
--      NIL and a -1,-1 sentinel, never with false -- so the guard never fired
--      once. With the object partly behind the camera some rim points projected
--      normally while the rest came back as -1,-1 scaled by WorldFrame's size,
--      and a conic fitted through THAT mixture solves a valid but enormous
--      ellipse, painted gold at alpha 0.9 with ADD blending. The all-sentinel
--      case was already caught by the degenerate-conic returns, which is why it
--      washed the screen only at certain angles.
--   2. No distance guard. MEASURED (see THE DISTANCE GUARD in world_draw.lua):
--      the same call that renders a 1.5 yd circle at 100 px from 1.5 yd away
--      renders it at 553 px from 23.8 yd, because the projected rim goes
--      near-collinear and the solved major axis runs away. world_draw checks the
--      fit against a directly measured screen radius; this fork had no
--      maxRadius parameter at all.
--
-- Porting both would have left a THIRD copy of the conic solve in the tree. The
-- marker is a textured billboard lying on the ground, which is exactly what
-- AA.WorldDraw is for, so it calls it -- and inherits what the fork never had
-- besides: the BACKGROUND + ADD blend that lets the character show through
-- instead of being painted over, the per-asset texture probes, and the
-- VectorDraw fallback for an install where the engine's texture pack was never
-- downloaded (there, the fork drew nothing and said nothing).
--
-- The named pool replaces the two hand-held texture keys: Begin claims, Finish
-- hides whatever this frame did not claim.
local INSPECTOR_POOL = "inspector_marker"

function Inspector:_drawCircle(x, y, z, radius, r, g, b)
    local WD = AA.WorldDraw
    if not WD then return false end
    -- Argument-passing pcall, not a wrapped closure: this runs every frame from
    -- the OnUpdate driver below, and in PUC-Lua 5.1 a function expression with
    -- upvalues allocates a fresh closure on every evaluation.
    pcall(WD.Begin, WD, INSPECTOR_POOL)
    local okDraw, drew = pcall(WD.Circle, WD, INSPECTOR_POOL, x, y, z, radius,
        r, g, b, DISC_ALPHA, RING_ALPHA)
    pcall(WD.Finish, WD, INSPECTOR_POOL)
    -- Set even when the draw refused: Begin/Finish still touched the pool, so
    -- there is state for _hideCircle to clear.
    self._drawn = true
    return (okDraw and drew) and true or false
end

-- Cleared ONCE, not every frame. The driver below calls this on every tick the
-- panel is shut or the position read failed, and Clear walks the pool hiding
-- objects; the flag is what keeps the idle case free.
function Inspector:_hideCircle()
    if not self._drawn then return end
    self._drawn = false
    local WD = AA.WorldDraw
    if WD then pcall(WD.Clear, WD, INSPECTOR_POOL) end
end

function Inspector:CircleEnabled()
    if self._circle == nil then
        self._circle = AA.Config and AA.Config:Get("inspector.circle", true)
        if self._circle == nil then self._circle = true end
    end
    return self._circle and true or false
end

function Inspector:SetCircleEnabled(on)
    self._circle = on and true or false
    if AA.Config then
        AA.Config:Set("inspector.circle", self._circle)
        AA.Config:Save()
    end
end

-- Our own per-frame driver, on WorldFrame's OnUpdate. Independent of the
-- engine, so the marker is there whether or not a rotation is loaded.
function Inspector:_registerDraw()
    if self._drawRegistered then return end
    self._drawRegistered = true

    local driver = CreateFrame("Frame", nil, UIParent)
    driver:SetScript("OnUpdate", function()
        local o = Inspector._entry
        if not (o and Inspector:CircleEnabled()
                and Inspector._frame and Inspector._frame:IsVisible()) then
            Inspector:_hideCircle()
            return
        end

        local x, y, z
        local ok = pcall(function() x, y, z = o.position() end)
        if not (ok and type(x) == "number") then
            Inspector:_hideCircle()
            return
        end

        -- Class colour when the harvest found one; yellow for everything with
        -- no class to speak of -- gameobjects, triggers, mailboxes.
        local col = Inspector._entryRGB or CIRCLE_RGB
        pcall(function()
            Inspector:_drawCircle(x, y, z, CIRCLE_RADIUS, col[1], col[2], col[3])
        end)
    end)
    self._driver = driver
end

-- === DOCKING =============================================================
--
-- Docked is TWO anchors, not one: TOPLEFT and TOPRIGHT both pinned to the
-- Object Manager's bottom corners. That is what keeps the widths identical --
-- the panel is stretched between them rather than given a width of its own, so
-- it tracks the OM when the OM is resized or dragged.
--
-- It could not do that before because _create ran while AA.ObjectsPopout._frame
-- was still nil and fell through to a fixed 790px at screen centre, with
-- nothing to re-attach it later. Dock() is callable at any time and simply does
-- nothing until the OM exists.
function Inspector:Dock()
    local f = self._frame
    local anchor = AA.ObjectsPopout and AA.ObjectsPopout._frame
    if not f then return false end
    if not anchor then
        -- No OM yet: park it somewhere sane, still flagged as docked so the
        -- next Dock() call (or Show) can attach it properly.
        if not self._placed then
            f:ClearAllPoints()
            f:SetWidth(790)
            f:SetPoint("CENTER", UIParent, "CENTER", 0, -300)
            self._placed = true
        end
        return false
    end
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -4)
    f:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -4)
    self._docked = true
    self._placed = true
    return true
end

-- Freeze the panel where it currently sits, on a single anchor.
--
-- The two docked anchors have to go before StartMoving will do anything: a
-- frame pinned on both left and right has its width derived from those points,
-- and WoW will not move a frame whose geometry is defined by another frame.
-- Width and height are captured first so releasing the anchors does not
-- collapse it.
function Inspector:Undock()
    local f = self._frame
    if not f or not self._docked then return end
    local l, t = f:GetLeft(), f:GetTop()
    local w, h = f:GetWidth(), f:GetHeight()
    f:ClearAllPoints()
    f:SetWidth(w)
    f:SetHeight(h)
    f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
    self._docked = false
end

function Inspector:IsDocked() return self._docked and true or false end

-- === PANEL ===============================================================

function Inspector:Show(o)
    if not self._frame then self:_create() end
    -- Dropped on every selection change so a new target cannot inherit the
    -- previous one's colour for the frames before the first harvest lands.
    if o ~= self._entry then self._entryRGB = nil end
    self._entry = o
    -- Re-attempt the dock: the OM usually does not exist when _create runs, and
    -- by the time anything is being inspected it always does.
    if self._docked ~= false then self:Dock() end
    -- Retried here as well as in _create: the panel can be built before the
    -- engine finishes loading, and AA.Engine.Draw does not exist until it has.
    self:_registerDraw()
    self:Refresh()
    self._frame:Show()
end

function Inspector:Hide()
    self._entry = nil
    self:_hideCircle()
    if self._frame then self._frame:Hide() end
end

-- Is the inspected object still in the world?
--
-- ObjectExists is the authoritative answer -- a unit that teleports, despawns
-- or goes out of range leaves a pointer behind that reads back nothing, which
-- is what produced the blank panel: every field resolved to "-" and the thing
-- just sat there.
function Inspector:_entryGone()
    local o = self._entry
    if not o then return true end
    local ptr = ptrOf(o)
    if not ptr then return true end
    if type(AA.Host.ObjectExists) == "function" then
        local ok, alive = pcall(AA.Host.ObjectExists, ptr)
        if ok then return not AA.SafeBool(false, function() return alive end) end
    end
    -- No ObjectExists: fall back to whether a position can still be read.
    local x
    local okp = pcall(function() x = o.position() end)
    return not (okp and type(x) == "number")
end

function Inspector:Refresh()
    if not (self._frame and self._entry) then return end

    -- Gone means gone: close rather than leave a panel of dashes on screen.
    if self:_entryGone() then
        AA.Log:Info("Inspect", "%s is no longer in the world, closing.",
            tostring(self._entryName or "object"))
        self:Hide()
        return
    end
    local L, M, R = self:Harvest(self._entry)
    local sets = { L, M, R }
    local used = 0
    for ci = 1, 3 do
        local lines, col = sets[ci], self._cols[ci]
        if #lines > used then used = #lines end
        for i = 1, MAX_ROWS do
            local row, line = col[i], lines[i]
            if row then
                if type(line) == "table" then
                    -- label / value pair
                    if row.span then
                        row.label:SetWidth(LABEL_W)
                        row.span = false
                    end
                    row.label:SetText(line[1] or "")
                    row.value:SetText(line[2] or "")
                else
                    -- Full-width line (header, blank, aura). The label widens to
                    -- span the column so it is not clipped at LABEL_W, and the
                    -- width is only touched when the row actually changes mode.
                    if not row.span then
                        row.label:SetWidth(row.w)
                        row.span = true
                    end
                    row.label:SetText(line or "")
                    row.value:SetText("")
                end
            end
        end
    end

    -- Content sized to the lines actually present, so the wheel cannot scroll
    -- past the end of the data.
    if self._content and self._scroll then
        local h = math.max(self._scroll:GetHeight(), used * ROW_PITCH + 6)
        self._content:SetHeight(h)
        local maxScroll = math.max(0, h - self._scroll:GetHeight())
        if self._scroll:GetVerticalScroll() > maxScroll then
            self._scroll:SetVerticalScroll(maxScroll)
        end
    end

    local nm, ty = "?", ""
    pcall(function() nm = self._entry.name or "?" end)
    local d = AA.ObjectManager and AA.ObjectManager:Describe(self._entry)
    if d then ty = ("  |cff888888%.1f yd|r"):format(tonumber(self._liveDist or d.distance) or -1) end
    if self._title then self._title:SetText("Inspect: " .. tostring(nm) .. ty) end
end

-- Walk to the inspected object.
--
-- Routing is AANav's job: AA.Engine.path is the GenerateLocalPath shim pointed at
-- the nav server, and Steering:MoveTo (steering.lua:424) asks it first and only
-- falls back to a straight line when it comes back empty. That fallback is the
-- silent failure mode -- it will happily try to walk you through a wall -- so
-- the path source is resolved HERE and reported, rather than left to guess.
function Inspector:_pathTo()
    local o = self._entry
    if not o then return end
    local d = AA.ObjectManager and AA.ObjectManager:Describe(o)
    if not (d and d.x) then
        AA.Log:Warn("Inspect", "No position for that object.")
        return
    end
    if not AA.Steering then
        AA.Log:Warn("Inspect", "The steering system is unavailable.")
        return
    end

    -- Routed through Travel, which POLLS. A one-shot AA.Engine.path call can never
    -- succeed from cold: the shim fires the HTTP request and returns nil on a
    -- cache miss, and the engine only copes because its rotation re-asks every tick.
    -- MEASURED -- a single call here reported "no route" for a mailbox 58 yd
    -- away that AANav routed fine one poll later.
    if not AA.Travel then
        AA.Log:Warn("Inspect", "The travel system is unavailable.")
        return
    end
    AA.Log:Info("Inspect", "Asking AANav for a route to %s (%.0f yd).",
        tostring(d.name), tonumber(d.distance) or -1)
    AA.Travel:Route(d.x, d.y, d.z, function(pts, err)
        if not pts then
            -- No straight-line fallback: this walks the character, and a
            -- straight line to something behind a wall walks into the wall.
            AA.Log:Warn("Inspect", "No AANav route to %s (%s), not moving.",
                tostring(d.name), tostring(err))
            return
        end
        AA.Log:Debug("Inspect", "AANav corridor to %s: %d waypoints.",
            tostring(d.name), #pts)
        -- goal, with no replanner: this button exists to TELL you what the nav
        -- stack did, so "path complete" must not appear when the corridor ran
        -- out 100 yd short of the object. With no replan supplied the shortfall
        -- is reported on the first exhaustion instead of being retried, which is
        -- the right trade for a diagnostic that walks nothing else.
        AA.Steering:Follow(pts, function(ok, why)
            AA.Log:Info("Inspect", "Path %s (%s).",
                ok and "complete" or "failed", tostring(why))
        end, { goal = { x = d.x, y = d.y, z = d.z } })
    end)
end

function Inspector:_create()
    local anchor = AA.ObjectsPopout and AA.ObjectsPopout._frame

    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 2,
    })
    f:SetBackdropColor(c("bg_deep"))
    f:SetBackdropBorderColor(c("border"))
    f:SetFrameStrata("DIALOG")
    f:SetFrameLevel((anchor and anchor:GetFrameLevel() or 10) + 5)
    f:SetHeight(PANEL_HEIGHT)

    -- Dragging. Grabbing the panel anywhere that is not a control undocks it and
    -- it becomes a free-floating window; the Dock button on the Object Manager
    -- puts it back.
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self_)
        Inspector:Undock()
        self_:StartMoving()
    end)
    f:SetScript("OnDragStop", function(self_) self_:StopMovingOrSizing() end)

    self._frame = f
    self:Dock()

    local title = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(title, 12, "text_primary")
    title:SetPoint("TOPLEFT", 12, -9)
    self._title = title

    local close = Theme:CreateCloseButton(f)
    close:SetPoint("TOPRIGHT", -4, -4)
    close:SetScript("OnClick", function() Inspector:Hide() end)

    local pathBtn = Theme:CreateButton(f, "Path To", 74, 20)
    pathBtn:SetPoint("TOPRIGHT", close, "TOPLEFT", -6, -2)
    pathBtn:SetScript("OnClick", function() Inspector:_pathTo() end)

    -- Target kept as an EXPLICIT button, not a click side effect. Pressing a
    -- button labelled "Target" is a deliberate act; having a row selection
    -- silently retarget your character is not, and that is why it was removed
    -- from the row click.
    local targetBtn = Theme:CreateButton(f, "Target", 68, 20)
    targetBtn:SetPoint("TOPRIGHT", pathBtn, "TOPLEFT", -6, 0)
    targetBtn:SetScript("OnClick", function()
        if Inspector._entry and AA.ObjectsPanel and AA.ObjectsPanel.targetObject then
            AA.ObjectsPanel.targetObject(Inspector._entry)
        end
    end)

    -- Ground-circle toggle, mirroring the engine's own "draw range circle" switch --
    -- except this one marks whoever is being inspected rather than you.
    local circleBox = Theme:CreateCheckbox(f, "Circle")
    circleBox:SetPoint("TOPRIGHT", targetBtn, "TOPLEFT", -52, -2)
    circleBox:SetChecked(self:CircleEnabled())
    circleBox:OnChanged(function(on) Inspector:SetCircleEnabled(on) end)
    self._circleBox = circleBox
    self:_registerDraw()

    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", 8, -28)
    div:SetPoint("TOPRIGHT", -8, -28)

    -- === SCROLLING =======================================================
    --
    -- The rows live on a content frame inside a ScrollFrame rather than on the
    -- panel itself, so a unit with 40 auras scrolls instead of being cut off at
    -- whatever happens to fit. Content height is set per refresh from the real
    -- line count, so there is never empty space to scroll into.
    local scroll = CreateFrame("ScrollFrame", nil, f)
    scroll:SetPoint("TOPLEFT", 0, -ROW_TOP)
    scroll:SetPoint("BOTTOMRIGHT", -4, 6)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(780, MAX_ROWS * ROW_PITCH)
    scroll:SetScrollChild(content)
    scroll:SetScript("OnSizeChanged", function(_, w) content:SetWidth(w or 780) end)

    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self_, delta)
        local maxScroll = math.max(0, content:GetHeight() - self_:GetHeight())
        local v = self_:GetVerticalScroll() - delta * ROW_PITCH * 2
        self_:SetVerticalScroll(math.min(maxScroll, math.max(0, v)))
    end)
    self._scroll, self._content = scroll, content

    -- Three columns. Left/middle are fixed width; auras take the remainder.
    --
    -- Two FontStrings per row, at FIXED x positions -- that is what actually
    -- aligns the values. A row given a plain string instead of a label/value
    -- pair widens the label to span the column and leaves the value blank.
    local COL_X  = { 12, 280, 545 }
    local COL_W  = { 258, 258, 230 }
    for ci = 1, 3 do
        for i = 1, MAX_ROWS do
            local y = -(i - 1) * ROW_PITCH

            local lab = content:CreateFontString(nil, "OVERLAY")
            lab:SetFont(Theme.FONT, 11, "")
            lab:SetPoint("TOPLEFT", COL_X[ci], y)
            lab:SetWidth(LABEL_W)
            lab:SetJustifyH("LEFT")
            lab:SetWordWrap(false)
            lab:SetTextColor(c("text_secondary"))

            local val = content:CreateFontString(nil, "OVERLAY")
            val:SetFont(Theme.FONT, 11, "")
            val:SetPoint("TOPLEFT", COL_X[ci] + LABEL_W, y)
            val:SetWidth(COL_W[ci] - LABEL_W)
            val:SetJustifyH("LEFT")
            val:SetWordWrap(false)
            val:SetTextColor(c("text_secondary"))

            self._cols[ci][i] = { label = lab, value = val, span = false, w = COL_W[ci] }
        end
    end

    -- === AURA TOOLTIPS ===================================================
    --
    -- A FontString cannot receive mouse events, so each aura line gets an
    -- invisible Button sitting over it. Row 1 of column 3 is the "AURAS n"
    -- header, so the hot zones start at row 2 and map to aura i = row - 1.
    --
    -- SetSpellByID, not SetUnitAura: the tooltip fires from a mouse event long
    -- after Harvest returned and the token was released, so there is no unit to
    -- ask -- but the spellId was captured with the aura and needs nothing. This
    -- is Blizzard's own GameTooltip, so it renders exactly as it does anywhere
    -- else in the UI.
    self._auraHots = {}
    for i = 2, MAX_ROWS do
        local hot = CreateFrame("Button", nil, content)
        hot:SetPoint("TOPLEFT", COL_X[3], -(i - 1) * ROW_PITCH)
        hot:SetSize(230, ROW_PITCH - 1)
        hot:SetScript("OnEnter", function(self_)
            -- Row -> aura index, via the offset Harvest recorded. FACING now
            -- sits above the list, so this is not a fixed -1 any more.
            local a = Inspector._auras
                and Inspector._auras[i - (Inspector._auraRow0 or 1)]
            if not (a and a.spellId) then return end
            GameTooltip:SetOwner(self_, "ANCHOR_RIGHT")
            local ok = pcall(function() GameTooltip:SetSpellByID(a.spellId) end)
            if not ok then
                GameTooltip:SetText(tostring(a.name))
            end
            -- The instance details the spell tooltip cannot know.
            if (a.stacks or 0) > 1 then
                GameTooltip:AddLine(("Stacks: %d"):format(a.stacks), 1, 0.82, 0)
            end
            if (a.expires or 0) > 0 then
                GameTooltip:AddLine(("Remaining: %.0fs"):format(
                    math.max(0, a.expires - GetTime())), 0.6, 0.6, 0.6)
            end
            if a.dispel and a.dispel ~= "" then
                GameTooltip:AddLine("Dispel: " .. tostring(a.dispel), 0.6, 0.8, 1)
            end
            GameTooltip:AddLine(("Spell ID: %d"):format(a.spellId), 0.4, 0.4, 0.4)
            GameTooltip:Show()
        end)
        hot:SetScript("OnLeave", function() GameTooltip:Hide() end)
        self._auraHots[i] = hot
    end

    -- Live: health, distance, facing and auras all move.
    -- 0.4s, not 1s: range and aura timers are live values and a one-second
    -- step reads as laggy rather than live. The harvest borrows one token and
    -- caches level/class, so the extra frequency is cheap.
    C_Timer.NewTicker(0.4, function()
        if f:IsVisible() then pcall(function() Inspector:Refresh() end) end
    end)

    self._frame = f
end

AA.ObjectInspector = Inspector
return Inspector
