-- aa/ported/helpers/kick-timing.lua
-- Off by default: Settings > Combat, kick_timing_reroll.
--
-- WHAT THE ENGINE DOES WITHOUT THIS. PvE kicks are ready at a literal 0.3s into
-- every cast (pve/interrupt.lua). PvP rolls AA.delay(base - 0.1, base + 0.1) on
-- every poll, and AA.delay builds a new holder each call, so nothing is held: a
-- cast is polled many times, the first low roll passes, and in practice every
-- kick lands near the bottom of the band.
--
-- WHAT THIS DOES. One point in the cast, rolled the first time the cast is
-- looked at and held until it ends. The roll sits on the interrupt entry, which
-- both lists build fresh per cast, so the next cast after a kick always rolls
-- again. It needs no combat-log event, so it cannot quietly stop re-rolling on
-- a client where SPELL_INTERRUPT does not arrive.
--
-- A cast lands between CAST_MIN and CAST_MAX of its length. CAST_MAX is 70, not
-- higher, because bundles stack their own "no later than" check on top of these
-- lists (one rotation defaults to 80%) and the two must leave a window. A
-- channel is already running, so it only waits a little past the floor.
local unlocker, AA = ...

local KickTiming = {
    CAST_MIN = 0.40,
    CAST_MAX = 0.70,
    CHANNEL_SPREAD = 0.5,   -- seconds past the floor
    LAND_MARGIN = 0.15,     -- seconds left before the cast ends, past AA.buffer
    MIN_CHANGE = 0.15,      -- of the band, between one cast and the next
}

local lastRoll

local function roll()
    local r = math.random()
    for _ = 1, 8 do
        if not lastRoll or math.abs(r - lastRoll) >= KickTiming.MIN_CHANGE then
            break
        end
        r = math.random()
    end
    lastRoll = r
    return r
end

-- Seconds into the cast to kick at, or nil when the setting is off and the
-- caller keeps its own number. `floor` is what the caller would otherwise use.
function KickTiming:Threshold(enemy, floor, entry)
    local saved = AA.saved
    if not (saved and saved.kick_timing_reroll) then
        return nil
    end

    entry = entry or {}
    local r = entry.kickRoll
    if not r then
        r = roll()
        entry.kickRoll = r
    end

    if not enemy.casting then
        return floor + r * self.CHANNEL_SPREAD
    end

    local total = enemy.castTime
    if type(total) ~= "number" or total <= 0 then
        return floor
    end

    local at = total * (self.CAST_MIN + r * (self.CAST_MAX - self.CAST_MIN))
    if at < floor then
        at = floor
    end
    local latest = total - (AA.buffer or 0) - self.LAND_MARGIN
    if at > latest then
        at = latest
    end
    if at < 0 then
        at = 0
    end
    return at
end

AA.KickTiming = KickTiming
