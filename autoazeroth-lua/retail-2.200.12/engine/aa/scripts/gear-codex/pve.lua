-- aa/scripts/gear-codex/pve.lua -- the Dungeons and Raids views.
--
-- Renders `player.pve`, which the site fills from Blizzard's armory
-- (autoazeroth-site/src/lib/murlok/armory.ts). murlok publishes none of this:
--   pve.dungeonRating  overall M+ rating
--   pve.keystones[]    { dungeon, level, durationMs, rating, completed, affixes }
--                      the season's BEST run per dungeon -- all 8, not just the
--                      4 recent ones the armory's own front page shows
--   pve.raids[]        { raid, difficulty, killed, total, progress, bosses[] }
--                      one row per raid PER DIFFICULTY, already flattened
--
-- A player the site could not enrich has `pve = nil`, and both views say so
-- rather than drawing an empty frame that looks broken.
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local Pve = {}
GC.Pve = Pve

local Theme = AA.Theme
local ROW_H = 20

local function add(bag, o) if bag then bag[#bag + 1] = o end return o end
local function list(v) return type(v) == "table" and v or {} end
local function str(v) return type(v) == "string" and v or (type(v) == "number" and tostring(v) or "") end
local function num(v) return tonumber(v) end

local function fs(parent, text, size, colour, bag)
    local t = parent:CreateFontString(nil, "OVERLAY")
    add(bag, t)
    Theme:SetFont(t, size or 11, colour or "text_primary")
    t:SetText(tostring(text or ""))
    return t
end

-- Blizzard's own rating bands, so a 4074 reads the colour the game gives it.
local function ratingColour(r)
    r = num(r) or 0
    if r >= 3000 then return 1.00, 0.50, 0.00 end   -- orange (legendary band)
    if r >= 2400 then return 0.64, 0.21, 0.93 end   -- purple
    if r >= 1800 then return 0.00, 0.44, 0.87 end   -- blue
    if r >= 1000 then return 0.12, 1.00, 0.00 end   -- green
    return 0.62, 0.62, 0.62
end

-- ms -> "32:47". Keystone times are the one number here people compare at a
-- glance, so they are minutes and seconds, never raw milliseconds.
local function clock(ms)
    local s = math.floor((num(ms) or 0) / 1000 + 0.5)
    if s <= 0 then return "-" end
    return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

-- === DUNGEONS ============================================================

function Pve:Dungeons(parent, player, width, bag)
    local pve = player and player.pve
    local runs = pve and list(pve.keystones)
    local y = -6

    if not pve then
        fs(parent, "No dungeon data for this player.", 11, "text_dim", bag)
            :SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
        return 40
    end

    local rating = num(pve.dungeonRating)
    if rating then
        local t = fs(parent, "Mythic+ Rating  " .. tostring(rating), 13, nil, bag)
        t:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
        t:SetTextColor(ratingColour(rating))
        y = y - 24
    end

    if #runs == 0 then
        fs(parent, "No timed runs this season.", 11, "text_dim", bag)
            :SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
        return -y + 30
    end

    -- Header row, so the three numbers are not a mystery.
    local h = CreateFrame("Frame", nil, parent)
    add(bag, h)
    h:SetHeight(16)
    h:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
    h:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, y)
    fs(h, "Dungeon", 10, "text_dim", bag):SetPoint("LEFT", h, "LEFT", 2, 0)
    local hs = fs(h, "Score", 10, "text_dim", bag); hs:SetPoint("RIGHT", h, "RIGHT", 0, 0)
    local ht = fs(h, "Time", 10, "text_dim", bag);  ht:SetPoint("RIGHT", h, "RIGHT", -52, 0)
    local hl = fs(h, "Key", 10, "text_dim", bag);   hl:SetPoint("RIGHT", h, "RIGHT", -104, 0)
    y = y - 18

    -- Highest key first: that is the order the question "what have they done"
    -- is actually asked in.
    local sorted = {}
    for _, r in ipairs(runs) do sorted[#sorted + 1] = r end
    table.sort(sorted, function(a, b)
        local la, lb = num(a.level) or 0, num(b.level) or 0
        if la ~= lb then return la > lb end
        return str(a.dungeon) < str(b.dungeon)
    end)

    for _, r in ipairs(sorted) do
        local row = CreateFrame("Frame", nil, parent)
        add(bag, row)
        row:SetHeight(ROW_H)
        row:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
        row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, y)

        local lvl = num(r.level) or 0

        -- The key level sits UNDER ITS OWN HEADER, on the right with Time and
        -- Score. It used to be printed at the far left while the "Key" header
        -- was over on the right, so the column heads named the wrong columns.
        local key = fs(row, "+" .. tostring(lvl), 12, nil, bag)
        key:SetPoint("RIGHT", row, "RIGHT", -104, 0)
        key:SetTextColor(ratingColour(num(r.rating)))

        -- The dungeon's own Encounter Journal badge. The armory sends a zone
        -- image as an https URL, which the client cannot load as a texture --
        -- aa/data/instance_icons.lua is the in-client equivalent.
        local ic = row:CreateTexture(nil, "ARTWORK")
        add(bag, ic)
        ic:SetSize(ROW_H - 4, ROW_H - 4)
        ic:SetPoint("LEFT", row, "LEFT", 2, 0)
        ic:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        local dicon = AA.InstanceIcons and AA.InstanceIcons.Lookup
                      and AA.InstanceIcons.Lookup(str(r.dungeon))
        ic:SetTexture(dicon or 134400)

        fs(row, str(r.dungeon), 11, nil, bag):SetPoint("LEFT", ic, "RIGHT", 6, 0)

        local sc = fs(row, tostring(num(r.rating) or "-"), 11, nil, bag)
        sc:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        sc:SetTextColor(ratingColour(num(r.rating)))

        fs(row, clock(r.durationMs), 11, "text_secondary", bag)
            :SetPoint("RIGHT", row, "RIGHT", -52, 0)

        local affixes = list(r.affixes)
        if #affixes > 0 then
            local parts = {}
            for i = 1, #affixes do parts[i] = str(affixes[i]) end
            row:EnableMouse(true)
            local tip = table.concat(parts, ", ")
            local done = str(r.completed):sub(1, 10)
            row:SetScript("OnEnter", function(self_)
                pcall(function()
                    GameTooltip:SetOwner(self_, "ANCHOR_RIGHT")
                    GameTooltip:AddLine(str(r.dungeon))
                    GameTooltip:AddLine("+" .. lvl .. "  " .. clock(r.durationMs), 1, 0.82, 0)
                    GameTooltip:AddLine(tip, 0.6, 0.85, 1)
                    if done ~= "" then GameTooltip:AddLine(done, 0.6, 0.6, 0.6) end
                    GameTooltip:Show()
                end)
            end)
            row:SetScript("OnLeave", function()
                if GameTooltip then pcall(function() GameTooltip:Hide() end) end
            end)
        end

        y = y - ROW_H - 2
    end
    return -y + 10
end

-- === RAIDS ===============================================================

local DIFF_ORDER = { LFR = 1, Normal = 2, Heroic = 3, Mythic = 4 }

function Pve:Raids(parent, player, width, bag)
    local pve = player and player.pve
    local rows = pve and list(pve.raids)
    local y = -6

    if not pve or #rows == 0 then
        fs(parent, "No raid data for this player.", 11, "text_dim", bag)
            :SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
        return 40
    end

    -- The payload is already flat (one row per raid per difficulty); group it
    -- back under the raid so the reader sees one heading with its four lines.
    local order, byRaid = {}, {}
    for _, r in ipairs(rows) do
        local name = str(r.raid)
        if name ~= "" then
            if not byRaid[name] then byRaid[name] = {}; order[#order + 1] = name end
            table.insert(byRaid[name], r)
        end
    end

    for _, name in ipairs(order) do
        local ricon = AA.InstanceIcons and AA.InstanceIcons.Lookup
                      and AA.InstanceIcons.Lookup(name)
        local hrow = CreateFrame("Frame", nil, parent)
        add(bag, hrow)
        hrow:SetHeight(20)
        hrow:SetPoint("TOPLEFT", parent, "TOPLEFT", 6, y)
        hrow:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, y)
        local rt = hrow:CreateTexture(nil, "ARTWORK")
        add(bag, rt)
        rt:SetSize(18, 18)
        rt:SetPoint("LEFT", hrow, "LEFT", 0, 0)
        rt:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        rt:SetTexture(ricon or 134400)
        local head = fs(hrow, name, 12, "gold", bag)
        head:SetPoint("LEFT", rt, "RIGHT", 6, 0)
        y = y - 22

        local diffs = byRaid[name]
        table.sort(diffs, function(a, b)
            return (DIFF_ORDER[str(a.difficulty)] or 9) < (DIFF_ORDER[str(b.difficulty)] or 9)
        end)

        for _, d in ipairs(diffs) do
            local killed, total = num(d.killed) or 0, num(d.total) or 0
            local row = CreateFrame("Frame", nil, parent)
            add(bag, row)
            row:SetHeight(18)
            row:SetPoint("TOPLEFT", parent, "TOPLEFT", 14, y)
            row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, y)

            fs(row, str(d.difficulty), 11, "text_secondary", bag)
                :SetPoint("LEFT", row, "LEFT", 0, 0)

            local prog = fs(row, killed .. "/" .. total, 11, nil, bag)
            prog:SetPoint("RIGHT", row, "RIGHT", 0, 0)
            if total > 0 and killed >= total then prog:SetTextColor(0.2, 0.9, 0.2)
            elseif killed > 0 then prog:SetTextColor(1, 0.82, 0)
            else prog:SetTextColor(0.5, 0.5, 0.5) end

            -- A progress BAR as well as the count: at a glance "3/8" and "7/8"
            -- look alike, the bars do not.
            local track = row:CreateTexture(nil, "BACKGROUND")
            add(bag, track)
            track:SetPoint("LEFT", row, "LEFT", 66, 0)
            track:SetPoint("RIGHT", row, "RIGHT", -34, 0)
            track:SetHeight(10)
            track:SetColorTexture(1, 1, 1, 0.05)
            if total > 0 and killed > 0 then
                local fill = row:CreateTexture(nil, "ARTWORK")
                add(bag, fill)
                fill:SetPoint("LEFT", track, "LEFT", 0, 0)
                fill:SetHeight(10)
                fill:SetWidth(math.max(2, (track:GetWidth() or 100) * (killed / total)))
                if killed >= total then fill:SetColorTexture(0.2, 0.8, 0.2, 0.45)
                else fill:SetColorTexture(0.95, 0.80, 0.25, 0.40) end
            end

            local bosses = list(d.bosses)
            if #bosses > 0 then
                row:EnableMouse(true)
                row:SetScript("OnEnter", function(self_)
                    pcall(function()
                        GameTooltip:SetOwner(self_, "ANCHOR_RIGHT")
                        GameTooltip:AddLine(name .. " -- " .. str(d.difficulty))
                        for _, b in ipairs(bosses) do
                            if b.killed then
                                GameTooltip:AddLine(str(b.name), 0.2, 0.9, 0.2)
                            else
                                GameTooltip:AddLine(str(b.name), 0.55, 0.55, 0.55)
                            end
                        end
                        GameTooltip:Show()
                    end)
                end)
                row:SetScript("OnLeave", function()
                    if GameTooltip then pcall(function() GameTooltip:Hide() end) end
                end)
            end
            y = y - 20
        end
        y = y - 6
    end
    return -y + 10
end

return Pve
