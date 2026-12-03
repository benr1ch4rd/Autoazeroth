-- aa/systems/copy_box.lua -- make "copy to clipboard" actually copy.
--
-- === WHY THE EXISTING BUTTONS DO NOTHING ===
--
-- 27 advanced rotations carry a "Talent Build: [Click]" control that calls
-- AA.protected.CopyToClipboard(talentString). On NilName that resolves to
-- aa/ported/lock/n.lua:325 -> Unlock('CopyToClipboard', text), and it silently
-- does nothing:
--
-- *** THE THREE CLAIMS BELOW WERE WRONG. KEPT, STRUCK THROUGH, BECAUSE THEY
-- *** ARE WHY THIS FILE EXISTS AND WHY IT MADE THINGS WORSE (2026-09-05):
--
--   * (WRONG) NilName documents Unlock(func, ...) as taking a function
--     reference, so a string naming a non-API has nothing to call.
--     -- The STRING FORM resolves a flat global (engine_host.lua:1064), which
--        is the same path the working Unlock("SetCVar", ...) uses.
--   * (WRONG) CopyToClipboard is not a WoW API.
--     -- MEASURED on build 120100: _G.CopyToClipboard is a function and
--        issecurevariable("CopyToClipboard") is true. It is a real, secure
--        Blizzard global. docs/VERSIONS.md:1565 even recorded the round trip
--        working (returned 17; Get-Clipboard read the string back) BEFORE
--        VERSIONS.md:2170 reversed that on an assumption with no measurement.
--   * (WRONG) NilName has no clipboard function.
--     -- It does not need one: Unlock reaches Blizzard's own global.
--
-- It is vendored engine code that presumably works against their own unlocker.
-- Reported by the owner (2026-08-09): "i click the click text but nothing copies
-- to my clipboard."
--
-- === WHAT EVERY OTHER ADDON DOES INSTEAD ===
--
-- (READ "because no PLAIN addon can reach the clipboard" -- the "no clipboard
-- API" phrasing this paragraph used to open with is the same wrong claim struck
-- through above. WeakAuras et al are unmodified addons with no unlocker; we
-- have one, and Copy.ToClipboard below uses it.)
--
-- WeakAuras, Details and ElvUI all do the same thing: show a small window
-- holding an EditBox with the text already selected, and let the player press
-- Ctrl+C. That is what players expect, it needs no protected call at all, and
-- it works on every unlocker -- including Daemonic, which has no clipboard
-- native either. That is why it remains the FALLBACK here rather than the
-- primary path (aa/ui/log_view.lua:LogView:Copy does the same: clipboard
-- first, this box only if the write failed).
--
-- === WHY THIS REPLACES THE FUNCTION INSTEAD OF EDITING 27 BUNDLES ===
--
-- Replacing protected.CopyToClipboard fixes every bundle at a stroke, with no
-- edit to a vendored file. Editing them individually would mean 33 diffs
-- against code we deliberately do not touch, and any bundle added later would
-- arrive broken again.
--
-- *** "TIMING IS THE WHOLE TRICK" WAS ALSO WRONG (checked 2026-09-05). ***
-- This block used to claim every bundle captures the function ONCE at file-load
-- time (`local copyToClipboard = AA.protected.CopyToClipboard`), so the shim had
-- to be installed before any rotation loaded. It was checked across all 33
-- vendored bundles: every one indexes it at CALL time inside the click handler
-- (e.g. demon_hunter/vengeance/gui.lua:227). The only load-time capture in the
-- tree is aa/ported/cmds/skill-capped.lua:25, which is a slash command, not a
-- talent line. Install order is therefore NOT load-bearing, and a fix that
-- depends on winning that race was solving a problem that does not exist.
--
-- Installing on AA_ENGINE_LOADED is still the right hook -- protected does not
-- exist until the engine walk runs lock/n.lua -- it just is not a race.
local Host, AA = ...

local LOG = "CopyBox"
local Copy = {}

local frame

-- Deliberately plain CreateFrame rather than AA.Widgets: this has to work when
-- the engine's own UI is mid-load, and it is the fallback path for a control
-- that is currently broken. Fewer dependencies is the point.
local function build()
    if frame then return frame end

    frame = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    frame:SetSize(560, 130)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("FULLSCREEN_DIALOG")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:Hide()

    if frame.SetBackdrop then
        pcall(function()
            frame:SetBackdrop({
                bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
                edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                tile = true, tileSize = 32, edgeSize = 20,
                insets = { left = 6, right = 6, top = 6, bottom = 6 },
            })
        end)
    end

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", 0, -14)
    frame.title = title

    local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hint:SetPoint("BOTTOM", 0, 16)
    hint:SetText("Press Ctrl+C to copy, then Escape to close.")

    local box = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
    box:SetPoint("TOPLEFT", 22, -42)
    box:SetPoint("TOPRIGHT", -18, -42)
    box:SetHeight(28)
    box:SetAutoFocus(true)
    box:SetFontObject("GameFontHighlightSmall")
    -- ESCAPE CLOSES, but the text must NOT be editable away by accident: any
    -- change puts the original straight back, so a stray keypress cannot leave
    -- the player copying a corrupted talent string.
    box:SetScript("OnEscapePressed", function() frame:Hide() end)
    box:SetScript("OnTextChanged", function(self)
        if frame._text and self:GetText() ~= frame._text then
            self:SetText(frame._text)
            self:HighlightText()
        end
    end)
    frame.box = box

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -4, -4)

    return frame
end

-- Show `text` in a selectable box. `label` is optional and titles the window.
function Copy:Show(text, label)
    text = tostring(text or "")
    if text == "" then
        AA.Log:Warn(LOG, "nothing to copy")
        return false
    end

    local f = build()
    f._text = text
    f.title:SetText(label or "Copy to clipboard")
    f.box:SetText(text)
    f:Show()
    -- Select AFTER Show: highlighting a hidden EditBox does not stick, so the
    -- player would land on a box they still had to select by hand.
    f.box:SetFocus()
    f.box:HighlightText()
    return true
end

AA.ShowCopyBox = function(text, label) return Copy:Show(text, label) end
AA.CopyBox = Copy

-- === THE SHIM ===
--
-- Installed once the engine has built its `protected` table. Idempotent:
-- a second engine load must not wrap the wrapper.
--
-- === IT MUST PATCH THE ENGINE TABLE, NOT THE HOST ONE (fixed 2026-08-18) ===
--
-- This file is a HOST module, so its `local Host, AA = ...` binds the HOST
-- table -- and the host table has no `protected` field. There is not one
-- assignment to `AA.protected` anywhere outside aa/ported/. `protected` lives
-- on the ENGINE table (`LN` in aa/core/engine_host.lua:36, published as
-- AA.Engine at :189), which is the table ROTATIONS receive as their own second
-- vararg -- also spelled `AA`, which is precisely how the two got conflated:
--
--     aa/systems/copy_box.lua   local Host, AA = ...   -> AA is the HOST
--     rogue/outlaw/gui.lua      local unlocker, AA, ns = ...  -> AA is the ENGINE
--
-- So the original `if not AA.protected then return end` was not a timing guard
-- that occasionally lost a race. It was unsatisfiable: it took the early return
-- on EVERY call, the shim never installed once, and all 27 copy buttons kept
-- calling the raw NilName Unlock('CopyToClipboard') that this file exists to
-- replace. The only reason it looked plausible is that the failure is silent at
-- both ends -- the guard logs at Debug, and the vendor path returns falsy so
-- even the rotation's own "copied!" alert is skipped.
--
-- Reported by the owner 2026-08-18 against rogue/assassination; the same click
-- had been dead in every bundle since this file landed.
--
-- aa/core/engine_host.lua:1064 already had the correct shape for reaching it
-- (`local prot = LN and LN.protected`), as does aa/ui/rotation_settings.lua:776
-- (`AA.Engine.protected`). This now matches them.
-- === THE ONE PLACE THAT WRITES THE CLIPBOARD ==============================
--
-- Every copy control in the tree should call this rather than reaching for
-- CopyToClipboard itself, because there are three ways to get at it and the
-- call sites kept picking different ones -- including, twice, the host table
-- where `protected` does not exist at all.
--
-- ORDER MATTERS, and it is the vendored engine's order:
--   1. AA.Engine.protected.CopyToClipboard -- what the vendored bundles call,
--      and what is measured working. It is Unlock('CopyToClipboard', text)
--      (aa/ported/lock/n.lua:343), i.e. Blizzard's own global invoked under the
--      unlocker's taint bypass.
--   2. _G.Unlock("CopyToClipboard", text) -- the same call without the engine
--      loaded, for a copy control on a page reachable before a rotation.
--   3. _G.CopyToClipboard(text) -- bare. LAST, deliberately: the global is
--      secure (issecurevariable -> true), so a bare call from our tainted stack
--      is the one most likely to be refused.
--
-- Returns true only if a call was actually made without erroring. That is the
-- best signal available -- the global returns a number, not a success flag --
-- and it is what decides whether the fallback box is shown.
function Copy.ToClipboard(text)
    if type(text) ~= "string" or text == "" then return false end

    local done = false
    pcall(function()
        local prot = AA.Engine and AA.Engine.protected
        if prot and type(prot.CopyToClipboard) == "function" then
            prot.CopyToClipboard(text)
            done = true
        end
    end)
    if done then return true end

    pcall(function()
        if type(Host.Unlock) == "function" and type(Host.CopyToClipboard) == "function" then
            Host.Unlock(Host.CopyToClipboard, text)
            done = true
        end
    end)
    return done
end

local function install()
    local LN = AA.Engine
    local prot = LN and LN.protected
    if type(prot) ~= "table" then
        AA.Log:Debug(LOG, "AA.Engine.protected absent, clipboard shim not installed")
        return
    end
    if prot._aaCopyBoxInstalled then return end
    prot._aaCopyBoxInstalled = true

    local original = prot.CopyToClipboard
    prot.CopyToClipboard = function(text)
        -- A FALLBACK, NOT A REPLACEMENT.
        --
        -- This used to discard the vendor call's result, show the box
        -- unconditionally and `return true` regardless. So on this build --
        -- where the native path WORKS -- every copy still threw a popup at the
        -- user, and no caller could tell success from failure: rotation
        -- settings logged "copied" either way. The owner's report that "ours
        -- still doesn't" was partly this: it did copy, then covered the screen
        -- with a box that made it look like it had not.
        --
        -- Now the box appears only when the native call ERRORED. Note the
        -- limit of that: pcall returning true means "did not raise", not
        -- "reached the clipboard", so a silent refusal would suppress the box.
        -- Unlock on an unresolvable name DOES raise (engine_host.lua:1064), so
        -- the host-without-the-global case is covered; a host that accepts the
        -- call and quietly does nothing is not, and cannot be from here.
        if type(original) == "function" then
            local ok = pcall(original, text)
            if ok then return true end
        end
        -- NEUTRAL LABEL. This shim sits under every caller of
        -- protected.CopyToClipboard, not just the talent rows -- the list
        -- profile export reaches it too, and a modal headed "Talent build"
        -- containing list JSON is just confusing.
        Copy:Show(text, "Copy -- Ctrl+C")
        return true
    end

    AA.Log:Debug(LOG, "clipboard fallback installed (box shown only if the "
        .. "native copy fails)")
end

if AA.Events then
    AA.Events:On("AA_ENGINE_LOADED", install)
end
-- The engine may ALREADY be loaded when this file arrives (a reload with a
-- rotation auto-resumed), in which case the event above has been and gone.
if AA.EngineHost and AA.EngineHost.IsLoaded and AA.EngineHost:IsLoaded() then
    install()
end

return Copy
