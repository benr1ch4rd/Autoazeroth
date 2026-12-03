-- PORTED TO AA -- aa/ported/helpers/auto-accept.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/auto-accept.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local function IsFriend(name)
    local numFriends = C_FriendList.GetNumFriends()
    for i = 1, numFriends do
        local friendInfo = C_FriendList.GetFriendInfo(i)
        if friendInfo and friendInfo.name == name then
            return true
        end
    end
    return false
end

local function IsGuildMember(name)
    local numGuildMembers = GetNumGuildMembers()
    for i = 1, numGuildMembers do
        local guildName = GetGuildRosterInfo(i)
        if guildName == name then
            return true
        end
    end
    return false
end

local function ShouldAcceptInvite(inviteeName)
    local acceptMode = AA.saved.auto_accept_invites

    if not acceptMode or acceptMode == "disabled" then
        return false
    end

    if acceptMode == "everyone" then
        return true
    end

    if acceptMode == "friends" then
        return IsFriend(inviteeName)
    end

    if acceptMode == "guild" then
        return IsGuildMember(inviteeName)
    end

    if acceptMode == "friends_guild" then
        return IsFriend(inviteeName) or IsGuildMember(inviteeName)
    end

    return false
end

AA.onEvent(function(self, event, inviteeName)
    if not ShouldAcceptInvite(inviteeName) then
        return
    end

    AcceptGroup()
    StaticPopup_Hide("PARTY_INVITE")
end, "PARTY_INVITE_REQUEST")
