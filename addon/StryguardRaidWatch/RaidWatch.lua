-- Stryguard Raid Watch
-- Keeps an eye on the group finder's Raids and on chat while you do other things, and tells you
-- when a raid group is forming, so you can hop to your main.
--
-- How it searches: the game only lets an addon search the group finder from a key press or a
-- click (C_LFGList.Search needs a hardware event; a timer is refused). So about once a minute the
-- next key you press or click you make runs one Raids search, the way LFG Forever's Search button
-- would. It also reads every search anyone else runs (your own LFG Forever or Blizzard searches),
-- and watches trade, LFG, world and guild chat for "LFM Ony" style posts. If the game still refuses
-- the search, Raid Watch stops searching and keeps the chat watch.
--
-- WoW: Forever runs on the modern (12.x) engine: search results and chat can be "secret" values in
-- lockdown (boss fights). A secret value is treated as unknown and never compared or shown.

local ADDON = ...
local DB

local RAID_CATEGORY = 114     -- the group finder's Raids category (Blizzard's LFGVanilla constants)
local MIN_EVERY = 30          -- fastest search interval, seconds
local FOREIGN_PAUSE = 120     -- after a search that wasn't ours, leave the finder alone this long
local REALERT = 30 * 60       -- a group gone this long and back alerts again
local CHAT_KEEP = 15 * 60     -- chat posts stay in the list this long
local SEARCH_TIMEOUT = 15
local ROWS = 8
local ROW_H = 36

-- Raids on Forever, for the chat watch before the group finder has loaded, and short names
-- people use in chat. Patterns, lower case.
local KNOWN = {
    { name = "Onyxia's Lair", words = { "onyxia", "%f[%a]ony%f[%A]" } },
    { name = "The Barrow Deeps", words = { "barrow" } },
    { name = "Hyjal Summit", words = { "hyjal" } },
}
-- Words that make a chat post a group looking for people, not a player looking for a group.
local LFM = {
    "%f[%a]lf%d*m%f[%A]", "%f[%a]lf%s*%d+%f[%A]", "%f[%a]need%f[%A]", "%f[%a]needs%f[%A]", "forming",
    "recruit", "%f[%a]lf%s+tanks?%f[%A]", "%f[%a]lf%s+heal", "%f[%a]lf%s+dps", "%f[%a]lf%s+all%f[%A]",
    "%f[%a]lf%s+more%f[%A]", "%f[%a]lf%s+ranged", "%f[%a]lf%s+melee", "%f[%d]%d%d?%s*/%s*[1-4]0%f[%D]",
    "/w%s+me", "w/%s*me", "%f[%a]pst%f[%A]", "%f[%a]whisper%f[%A]", "spots?%s+left", "%f[%a]sr%f[%A]",
}

local f, rows, statusText, emptyText, onButton, searchButton
local groups, chatHits = {}, {}
local seen, hidden, asked = {}, {}, {}
local searching, searchAt, mine = false, 0, false
local nextSearch, lastForeign = 0, -math.huge
local blocked = false
local popupLater = false
local lastSearchNote = nil

-- Helpers ----------------------------------------------------------------------------------

local canAccess = canaccessvalue or function(v) return not (issecretvalue and issecretvalue(v)) end
local function Plain(v)
    if v == nil or not canAccess(v) then return nil end
    return v
end

local function Say(msg) print("|cffff9933Raid Watch:|r " .. msg) end

local function Me() return (UnitName("player")) end

local function Short(name)
    if not name then return nil end
    if Ambiguate then return Ambiguate(name, "none") end
    return (name:gsub("%-.*$", ""))
end

local function Lower(s) return s and s:lower() or "" end

local function Matches(text, patterns)
    for _, p in ipairs(patterns) do
        if text:find(p) then return true end
    end
    return false
end

local function LooksLikeLFM(text) return Matches(Lower(text), LFM) end

local function Ago(secs)
    secs = math.max(0, math.floor(secs))
    if secs < 60 then return secs .. "s" end
    if secs < 3600 then return math.floor(secs / 60) .. "m" end
    return ("%dh%02d"):format(math.floor(secs / 3600), math.floor(secs / 60) % 60)
end

local function ClassColor(file)
    local c = file and RAID_CLASS_COLORS and RAID_CLASS_COLORS[file]
    return c and c.colorStr or "ffffffff"
end

-- Saved data -------------------------------------------------------------------------------

local DEFAULTS = {
    on = true,        -- alerts and searching
    every = 60,       -- seconds between searches
    chat = true,      -- watch chat too
    solo = false,     -- alert for one-person listings that don't say LFM
    sound = true,
    popup = true,     -- open the window on an alert
    flash = true,     -- flash the game's taskbar icon
    warn = true,      -- big raid-warning text on screen
    inRaid = false,   -- keep watching while you're in a raid
    min = 1,          -- fewest members a listing needs
}

local function Init()
    StryguardRaidWatchDB = StryguardRaidWatchDB or {}
    DB = StryguardRaidWatchDB
    DB.opts = DB.opts or {}
    for k, v in pairs(DEFAULTS) do
        if DB.opts[k] == nil then DB.opts[k] = v end
    end
    DB.opts.raids = DB.opts.raids or {}    -- raid name -> false to ignore it
    DB.chars = DB.chars or {}              -- name -> { class, file, level }
end

local function NoteCharacter()
    local me = Me()
    if not me then return end
    local class, file = UnitClass("player")
    DB.chars[me] = { class = class, file = file, level = UnitLevel("player") }
end

-- Raids ------------------------------------------------------------------------------------

local activityCache = {}
local function Activity(id)
    local a = activityCache[id]
    if a == nil then
        local info = C_LFGList.GetActivityInfoTable and C_LFGList.GetActivityInfoTable(id)
        a = info and {
            name = info.fullName or info.shortName or ("Raid " .. id),
            cat = info.categoryID, max = info.maxNumPlayers or 0,
        } or false
        activityCache[id] = a
    end
    return a or nil
end

-- Every raid the group finder offers, whatever your level: you may be levelling an alt.
local function RaidActivities()
    if not (C_LFGList and C_LFGList.GetAvailableActivities) then return {} end
    local ok, list = pcall(C_LFGList.GetAvailableActivities, RAID_CATEGORY)
    return ok and type(list) == "table" and list or {}
end

local function Watching(raidName)
    return DB.opts.raids[raidName] ~= false
end

-- The raids to watch for in chat: the group finder's, with nicknames where known.
local function RaidWords()
    local list, have = {}, {}
    for _, id in ipairs(RaidActivities()) do
        local a = Activity(id)
        if a and not have[a.name] then
            have[a.name] = true
            local words = { (Lower(a.name):gsub("^the ", ""):gsub("(%p)", "%%%1")) }
            for _, k in ipairs(KNOWN) do
                if k.name == a.name then for _, w in ipairs(k.words) do words[#words + 1] = w end end
            end
            list[#list + 1] = { name = a.name, words = words }
        end
    end
    for _, k in ipairs(KNOWN) do
        if not have[k.name] then list[#list + 1] = k end
    end
    return list
end

local function RaidNames()
    local names, have = {}, {}
    for _, r in ipairs(RaidWords()) do
        if not have[r.name] then have[r.name] = true names[#names + 1] = r.name end
    end
    return names
end

-- Why Raid Watch is quiet right now, or nil when it's watching.
local function Paused()
    if not DB.opts.on then return "alerts are off" end
    if DB.opts.muteUntil and time() < DB.opts.muteUntil then
        return ("snoozed for %s"):format(Ago(DB.opts.muteUntil - time()))
    end
    if IsInRaid and IsInRaid() and not DB.opts.inRaid then return "you're in a raid" end
    return nil
end

-- The window -------------------------------------------------------------------------------

local Refresh, Search, SetOn

local function RoleText(g)
    if not g.tank then return "" end
    return ("|cff8fb3ff%d|r |cff7fff7f%d|r |cffff8080%d|r"):format(g.tank or 0, g.heal or 0, g.dps or 0)
end

local function GroupTip(row)
    local g = row.group
    if not g then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(g.raid, 1, 0.82, 0)
    if g.chat then
        GameTooltip:AddLine(("Said in %s %s ago"):format(g.channel or "chat", Ago(GetTime() - g.at)), 0.6, 0.6, 0.6)
    else
        local size = g.max and g.max > 0 and ("%d/%d"):format(g.members, g.max) or tostring(g.members)
        GameTooltip:AddDoubleLine("Members", size, 1, 1, 1, 1, 1, 1)
        if g.tank then
            GameTooltip:AddDoubleLine("Tanks / healers / damage", ("%d / %d / %d"):format(g.tank, g.heal, g.dps), 1, 1, 1, 1, 1, 1)
        end
        local classes = {}
        for file, n in pairs(g.classes or {}) do
            local name = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[file]) or file
            classes[#classes + 1] = ("|c%s%d %s|r"):format(ClassColor(file), n, name)
        end
        table.sort(classes)
        if #classes > 0 then GameTooltip:AddLine(table.concat(classes, ", "), 1, 1, 1, true) end
        GameTooltip:AddDoubleLine("Listed", Ago((g.age or 0) + GetTime() - g.at) .. " ago", 1, 1, 1, 1, 1, 1)
        if g.bosses and #g.bosses > 0 then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Bosses defeated", 1, 0.82, 0)
            for _, b in ipairs(g.bosses) do GameTooltip:AddLine(b, 1, 0.3, 0.3) end
        end
    end
    GameTooltip:AddLine(" ")
    local leader = g.leader and Short(g.leader) or "?"
    local who = g.leaderLevel and ("%s, level %d %s"):format(leader, g.leaderLevel, g.leaderClass or "") or leader
    GameTooltip:AddDoubleLine(g.chat and "Posted by" or "Leader", who, 1, 1, 1, 1, 1, 1)
    if g.comment and g.comment ~= "" then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(g.comment, 0.9, 0.9, 0.9, true)
    end
    if asked[g.key] then GameTooltip:AddLine(" ") GameTooltip:AddLine("You asked this group to join.", 0.4, 1, 0.4) end
    GameTooltip:Show()
end

-- The whisper for Ask: who you'd bring, filled in from the characters you've logged in on.
local function Fill(text, g)
    local main = DB.opts.main
    local c = main and DB.chars[main] or DB.chars[Me()] or {}
    local values = {
        raid = g.raid or "the raid", main = main or Me() or "", class = c.class or "", level = c.level and tostring(c.level) or "",
        role = DB.opts.role or "", me = Me() or "",
    }
    return (text:gsub("%%(%a+)%%", function(k) return values[k] end):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function AskText(g)
    if DB.opts.msg and DB.opts.msg ~= "" then return Fill(DB.opts.msg, g) end
    local main = DB.opts.main
    local c = main and DB.chars[main]
    local what = c and c.level and ("%level% %class%" .. (DB.opts.role and ", %role%" or "")) or (DB.opts.role and "%role%" or nil)
    if main and main ~= Me() then
        return Fill("Hi! Any room in %raid% for %main%" .. (what and (" (" .. what .. ")") or "")
            .. "? I'm on an alt right now and can log over.", g)
    end
    return Fill("Hi! Any room in %raid%" .. (what and (" for a " .. what) or "") .. "?", g)
end

local function Whisper(name, text)
    if not name or not canAccess(name) or #text > 255 then return false end
    local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    return (pcall(send, text, "WHISPER", nil, name))
end

local function OpenWhisper(name)
    if not name or not canAccess(name) then return end
    if ChatFrameUtil and ChatFrameUtil.SendTell then ChatFrameUtil.SendTell(name)
    elseif ChatFrame_SendTell then ChatFrame_SendTell(name) end
end

local function SmallButton(parent, text, w)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w, 18)
    b:SetText(text)
    local fs = b:GetFontString()
    if fs then fs:SetFontObject("GameFontHighlightSmall") end
    return b
end

local function Build()
    if f then return end
    f = CreateFrame("Frame", "StryguardRaidWatchFrame", UIParent, "BackdropTemplate")
    f:SetSize(440, 92 + ROWS * ROW_H)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        DB.opts.pos = { p, rp, x, y }
    end)
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    f:SetBackdropColor(0.07, 0.06, 0.05, 0.94)
    f:SetBackdropBorderColor(0.55, 0.45, 0.25, 1)
    local pos = DB.opts.pos
    if pos then f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else f:SetPoint("TOP", 0, -140) end
    tinsert(UISpecialFrames, "StryguardRaidWatchFrame")

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("TOPLEFT", 10, -8)
    icon:SetTexture("Interface\\Icons\\INV_Misc_Head_Dragon_01")
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    title:SetText("Raid Watch")

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 2, 2)

    onButton = SmallButton(f, "", 84)
    onButton:SetPoint("TOPRIGHT", -30, -8)
    onButton:SetScript("OnClick", function() SetOn(not DB.opts.on) end)
    searchButton = SmallButton(f, "Search now", 84)
    searchButton:SetPoint("RIGHT", onButton, "LEFT", -4, 0)
    searchButton:SetScript("OnClick", function() Search(true) end)

    statusText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    statusText:SetPoint("TOPLEFT", 10, -32)
    statusText:SetWidth(420)
    statusText:SetJustifyH("LEFT")

    rows = {}
    for i = 1, ROWS do
        local r = CreateFrame("Frame", nil, f)
        r:SetSize(420, ROW_H)
        r:SetPoint("TOPLEFT", 10, -50 - (i - 1) * ROW_H)
        r:EnableMouse(true)
        r:SetScript("OnEnter", GroupTip)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)

        r.hide = SmallButton(r, "x", 20)
        r.hide:SetPoint("TOPRIGHT", 0, -2)
        r.whisper = SmallButton(r, "Whisper", 58)
        r.whisper:SetPoint("RIGHT", r.hide, "LEFT", -2, 0)
        r.ask = SmallButton(r, "Ask", 40)
        r.ask:SetPoint("RIGHT", r.whisper, "LEFT", -2, 0)
        r.ask:SetScript("OnClick", function(self)
            local g = self:GetParent().group
            if not g then return end
            local text = AskText(g)
            if Whisper(g.leader, text) then
                asked[g.key] = true
                Say(("asked %s: \"%s\""):format(Short(g.leader), text))
            else
                OpenWhisper(g.leader)
            end
            Refresh()
        end)
        r.ask:SetScript("OnEnter", function(self)
            local g = self:GetParent().group
            if not g then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine("Whisper the leader:", 1, 0.82, 0)
            GameTooltip:AddLine(AskText(g), 1, 1, 1, true)
            GameTooltip:AddLine("/raidwatch msg changes it, /raidwatch main sets your main.", 0.6, 0.6, 0.6, true)
            GameTooltip:Show()
        end)
        r.ask:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r.whisper:SetScript("OnClick", function(self)
            local g = self:GetParent().group
            if g then OpenWhisper(g.leader) end
        end)
        r.hide:SetScript("OnClick", function(self)
            local g = self:GetParent().group
            if g then hidden[g.key] = true Refresh() end
        end)

        r.top = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        r.top:SetPoint("TOPLEFT", 0, -3)
        r.top:SetPoint("RIGHT", r.ask, "LEFT", -6, 0)
        r.top:SetJustifyH("LEFT")
        r.top:SetWordWrap(false)
        r.sub = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        r.sub:SetPoint("TOPLEFT", r.top, "BOTTOMLEFT", 0, -3)
        r.sub:SetPoint("RIGHT", r, "RIGHT", 0, 0)
        r.sub:SetJustifyH("LEFT")
        r.sub:SetWordWrap(false)
        rows[i] = r
    end
    emptyText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    emptyText:SetPoint("TOP", 0, -80)
    emptyText:SetWidth(400)

    local hint = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("BOTTOMLEFT", 10, 10)
    hint:SetWidth(420)
    hint:SetJustifyH("LEFT")
    hint:SetText("Hover a group for its classes, bosses and note.  /raidwatch help for settings.")

    f:SetScript("OnShow", function() Refresh() end)
    f:Hide()
end

-- Groups in the window: listings first (wanted before not), then chat posts, newest first.
local function Shown()
    local list = {}
    for _, g in ipairs(groups) do
        if not hidden[g.key] and Watching(g.raid) then list[#list + 1] = g end
    end
    table.sort(list, function(a, b)
        if (a.wanted and 1 or 0) ~= (b.wanted and 1 or 0) then return a.wanted and true or false end
        return (a.members or 0) > (b.members or 0)
    end)
    for i = #chatHits, 1, -1 do
        local g = chatHits[i]
        if not hidden[g.key] and Watching(g.raid) then list[#list + 1] = g end
    end
    return list
end

local function StatusLine()
    local why = Paused()
    if why then return "|cffff6060Not watching: " .. why .. ".|r" end
    if blocked then
        return "|cffffcc00The game won't let Raid Watch search on its own; watching chat and your own searches.|r"
    end
    if searching then return "Searching..." end
    local wait = nextSearch - GetTime()
    if lastSearchNote then return lastSearchNote end
    if GetTime() - lastForeign < FOREIGN_PAUSE then
        return "You're using the group finder; Raid Watch waits till you're done."
    end
    if wait > 0 then return ("Watching. Next look in %s, on your next key press or click."):format(Ago(wait)) end
    return "Watching. Looks on your next key press or click."
end

function Refresh()
    if not f or not f:IsShown() then return end
    onButton:SetText(DB.opts.on and "|cff40ff40Alerts: on|r" or "|cffff6060Alerts: off|r")
    statusText:SetText(StatusLine())
    local list = Shown()
    for i, r in ipairs(rows) do
        local g = list[i]
        r.group = g
        if g then
            local size = g.chat and "|cffaaaaaa(chat)|r"
                or (g.max and g.max > 0 and ("%d/%d"):format(g.members, g.max) or tostring(g.members))
            local bosses = g.bosses and #g.bosses > 0 and ("  |cffff5050%d boss%s down|r"):format(#g.bosses, #g.bosses == 1 and "" or "es") or ""
            local mark = asked[g.key] and "  |cff40ff40asked|r" or ""
            local dim = g.wanted and "" or "|cff9d9d9d"
            r.top:SetText(("%s|cffffd100%s|r  %s  %s%s%s"):format(dim, g.raid, size, RoleText(g), bosses, mark))
            local who = g.leader and ("|c%s%s|r"):format(ClassColor(g.leaderFile), Short(g.leader)) or "?"
            local age = g.chat and Ago(GetTime() - g.at) or Ago((g.age or 0) + GetTime() - g.at)
            local note = g.comment ~= "" and (": " .. g.comment:gsub("|", "||")) or ""
            r.sub:SetText(("%s ago  %s%s"):format(age, who, note))
            r.ask:SetShown(g.leader ~= nil)
            r.whisper:SetShown(g.leader ~= nil)
            r:Show()
        else
            r:Hide()
        end
    end
    emptyText:SetShown(#list == 0)
    emptyText:SetText(Paused() and "Turn alerts on to watch for raids." or "No raid groups seen yet. They'll show up here.")
end

local function ShowWindow()
    if InCombatLockdown() then popupLater = true return end
    Build()
    f:Show()
    Refresh()
end

-- Alerts -----------------------------------------------------------------------------------

local function Alert(fresh)
    if #fresh == 0 or Paused() then return end
    local g = fresh[1]
    local text
    if #fresh == 1 then
        local size = g.chat and "" or (" (%d%s)"):format(g.members, g.max and g.max > 0 and ("/" .. g.max) or "")
        text = ("%s forming%s, %s %s"):format(g.raid, size, g.chat and "posted by" or "led by", Short(g.leader) or "someone")
    else
        local names, have = {}, {}
        for _, x in ipairs(fresh) do
            if not have[x.raid] then have[x.raid] = true names[#names + 1] = x.raid end
        end
        text = ("%d raid groups forming: %s"):format(#fresh, table.concat(names, ", "))
    end
    Say(text .. " |cff9d9d9d(/raidwatch to see them, /raidwatch off to stop)|r")
    if DB.opts.warn and RaidNotice_AddMessage and RaidWarningFrame then
        pcall(RaidNotice_AddMessage, RaidWarningFrame, "Raid Watch: " .. text, ChatTypeInfo and ChatTypeInfo.RAID_WARNING or { r = 1, g = 0.5, b = 0 })
    end
    if DB.opts.sound and PlaySound and SOUNDKIT then
        pcall(PlaySound, SOUNDKIT.RAID_WARNING or SOUNDKIT.READY_CHECK, "Master")
    end
    if DB.opts.flash and FlashClientIcon then pcall(FlashClientIcon) end
    if DB.opts.popup then ShowWindow() end
end

-- A group counts as new the first time it shows up, and again once it's been gone REALERT.
local function IsNew(g)
    local last = seen[g.key]
    seen[g.key] = time()
    return not last or time() - last > REALERT
end

-- The group finder -------------------------------------------------------------------------

local function ReadGroup(id)
    local info = C_LFGList.GetSearchResultInfo(id)
    if not info or not canAccess(info) then return nil end
    if Plain(info.isDelisted) or Plain(info.hasSelf) then return nil end
    local ids = Plain(info.activityIDs) or { Plain(info.activityID) }
    local raid, raidId
    for _, a in ipairs(ids) do
        local act = Activity(a)
        if act and act.cat == RAID_CATEGORY then raid, raidId = act, a break end
    end
    if not raid then return nil end
    local leader = Plain(info.leaderName)
    local g = {
        id = id, raid = raid.name, raidId = raidId, max = raid.max, leader = leader,
        members = Plain(info.numMembers) or 1, comment = Plain(info.comment) or "",
        age = Plain(info.age) or 0, at = GetTime(),
    }
    g.key = Plain(info.partyGUID) or ("lfg|" .. (leader or id) .. "|" .. raidId)
    g.solo = g.members <= 1
    local counts = C_LFGList.GetSearchResultMemberCounts and Plain(C_LFGList.GetSearchResultMemberCounts(id))
    if counts then g.tank, g.heal, g.dps = Plain(counts.TANK), Plain(counts.HEALER), Plain(counts.DAMAGER) end
    if not (g.tank and g.heal and g.dps) then g.tank, g.heal, g.dps = nil, nil, nil end
    g.classes = {}
    if C_LFGList.GetSearchResultPlayerInfo then
        for i = 1, g.members do
            local m = Plain(C_LFGList.GetSearchResultPlayerInfo(id, i))
            local file = m and Plain(m.classFilename)
            if file then g.classes[file] = (g.classes[file] or 0) + 1 end
        end
    end
    local lead = C_LFGList.GetSearchResultLeaderInfo and Plain(C_LFGList.GetSearchResultLeaderInfo(id))
    if lead then
        g.leaderFile, g.leaderLevel = Plain(lead.classFilename), Plain(lead.level)
        g.leaderClass = g.leaderFile and LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[g.leaderFile]
    end
    local enc = C_LFGList.GetSearchResultEncounterInfo and Plain(C_LFGList.GetSearchResultEncounterInfo(id))
    if type(enc) == "table" then
        g.bosses = {}
        for _, b in ipairs(enc) do b = Plain(b) if b then g.bosses[#g.bosses + 1] = b end end
    end
    g.wanted = g.members >= (DB.opts.min or 1) and (not g.solo or DB.opts.solo or LooksLikeLFM(g.comment))
    return g
end

local function SearchResults()
    local fn = C_LFGList.GetSearchResults or C_LFGList.GetFilteredSearchResults
    if not fn then return {} end
    local _, list = fn()
    return Plain(list) or {}
end

local function OnResults()
    local wasMine = mine
    mine, searching = false, false
    if not wasMine then lastForeign = GetTime() end
    local found = {}
    for _, id in ipairs(SearchResults()) do
        local ok, g = pcall(ReadGroup, id)
        if ok and g then found[#found + 1] = g end
    end
    -- Someone else's search of something that isn't raids tells us nothing about raids.
    if not wasMine and #found == 0 then Refresh() return end
    groups = found
    local fresh = {}
    if not Paused() then
        for _, g in ipairs(found) do
            if g.wanted and Watching(g.raid) and not hidden[g.key] and IsNew(g) then fresh[#fresh + 1] = g end
        end
    end
    Alert(fresh)
    Refresh()
end

local function OnResultUpdated(id)
    for i, g in ipairs(groups) do
        if g.id == id then
            local ok, fresh = pcall(ReadGroup, id)
            if ok and fresh then
                fresh.wanted = g.wanted or fresh.wanted
                groups[i] = fresh
            elseif ok then
                table.remove(groups, i)  -- delisted
            end
            Refresh()
            return
        end
    end
end

-- Can Raid Watch search this moment? (Not when you're using the group finder yourself.)
local function CanSearch()
    if blocked or Paused() then return false end
    if searching and GetTime() - searchAt < SEARCH_TIMEOUT then return false end
    if InCombatLockdown() then return false end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then return false end
    if LFGParentFrame and LFGParentFrame:IsShown() then return false end
    return true
end

-- One Raids search. Must run inside a key press or click.
function Search(byHand)
    if byHand then
        if blocked then Say("the game refused Raid Watch's searches this session; use the group finder.") return false end
        if Paused() then Say("not watching: " .. Paused() .. ". /raidwatch on") return false end
    end
    if not CanSearch() then return false end
    if not byHand and GetTime() - lastForeign < FOREIGN_PAUSE then return false end
    local acts = {}
    for _, id in ipairs(RaidActivities()) do
        local a = Activity(id)
        if a and Watching(a.name) then acts[#acts + 1] = id end
    end
    nextSearch = GetTime() + math.max(MIN_EVERY, DB.opts.every or 60)
    if #acts == 0 then
        lastSearchNote = "The group finder has no raids to search yet (or you've turned them all off)."
        Refresh()
        return false
    end
    lastSearchNote = nil
    mine, searching, searchAt = true, true, GetTime()
    local ok = pcall(C_LFGList.Search, RAID_CATEGORY, 0, 0, nil, false, nil, acts)
    if not ok then mine, searching = false, false end
    Refresh()
    return ok
end

-- Every key press and world click: search if one is due.
local function OnInput()
    if GetTime() >= nextSearch then Search(false) end
end

-- Chat -------------------------------------------------------------------------------------

local function OnChat(text, sender, channel)
    if not DB.opts.chat or Paused() then return end
    text, sender = Plain(text), Plain(sender)
    if type(text) ~= "string" or not sender then return end
    if Short(sender) == Me() then return end
    local low = Lower(text)
    if not Matches(low, LFM) then return end
    for _, r in ipairs(RaidWords()) do
        if Matches(low, r.words) and Watching(r.name) then
            local key = "chat|" .. Short(sender) .. "|" .. r.name
            for i = #chatHits, 1, -1 do
                if chatHits[i].key == key then table.remove(chatHits, i) end
            end
            local g = { chat = true, key = key, raid = r.name, leader = sender, comment = text, at = GetTime(),
                        channel = channel, members = 0, wanted = true }
            chatHits[#chatHits + 1] = g
            if not hidden[key] and IsNew(g) then Alert({ g }) end
            Refresh()
            return
        end
    end
end

-- Switching on and off ---------------------------------------------------------------------

function SetOn(on, minutes)
    if minutes then
        DB.opts.on = true
        DB.opts.muteUntil = time() + minutes * 60
        Say(("snoozed for %d minute%s. /raidwatch on wakes it."):format(minutes, minutes == 1 and "" or "s"))
    else
        DB.opts.on = on
        DB.opts.muteUntil = nil
        Say(on and "alerts |cff40ff40on|r: watching for raid groups." or "alerts |cffff6060off|r. /raidwatch on turns them back on.")
        if on then nextSearch = 0 end
    end
    Refresh()
end

-- Global for the key bindings and the AddOns menu by the minimap.
function StryguardRaidWatch_Toggle() SetOn(not DB.opts.on) end
function StryguardRaidWatch_Window()
    Build()
    f:SetShown(not f:IsShown())
end
function StryguardRaidWatch_Search() Search(true) end
function StryguardRaidWatch_Compartment() StryguardRaidWatch_Window() end
BINDING_HEADER_STRYGUARDRAIDWATCH = "Stryguard Raid Watch"
BINDING_NAME_STRYGUARDRAIDWATCH_TOGGLE = "Turn raid alerts on or off"
BINDING_NAME_STRYGUARDRAIDWATCH_WINDOW = "Show or hide the Raid Watch window"
BINDING_NAME_STRYGUARDRAIDWATCH_SEARCH = "Look for raids now"

-- Events -----------------------------------------------------------------------------------

local ev = CreateFrame("Frame")
local registered, missing = {}, {}

local function Listen(event)
    if C_EventUtils and C_EventUtils.IsEventValid and not C_EventUtils.IsEventValid(event) then
        missing[#missing + 1] = event
        return
    end
    if pcall(ev.RegisterEvent, ev, event) then registered[#registered + 1] = event
    else missing[#missing + 1] = event end
end

-- A frame that sees every key you press and passes it on to the game untouched, and a hook on
-- clicks in the world. Setting up the keys isn't allowed in combat, so it waits for the end of it.
local keys, keysOn, mouseOn
local function WatchInput()
    if not mouseOn and WorldFrame and WorldFrame.HookScript then
        mouseOn = pcall(WorldFrame.HookScript, WorldFrame, "OnMouseDown", OnInput)
    end
    if keysOn or InCombatLockdown() then return end
    keys = keys or CreateFrame("Frame", "StryguardRaidWatchKeys", UIParent)
    if pcall(keys.SetPropagateKeyboardInput, keys, true) and pcall(keys.EnableKeyboard, keys, true) then
        keys:SetScript("OnKeyDown", OnInput)
        keysOn = true
    end
end

local handlers = {}
function handlers.PLAYER_LOGIN()
    NoteCharacter()
    WatchInput()
    if DB.opts.muteUntil and time() >= DB.opts.muteUntil then DB.opts.muteUntil = nil end
end
handlers.PLAYER_LEVEL_UP = function() C_Timer.After(1, NoteCharacter) end
handlers.LFG_LIST_SEARCH_RESULTS_RECEIVED = OnResults
function handlers.LFG_LIST_SEARCH_FAILED()
    if mine then mine, searching = false, false Refresh() end
end
function handlers.LFG_LIST_SEARCH_RESULT_UPDATED(id) OnResultUpdated(Plain(id)) end
function handlers.LFG_LIST_AVAILABILITY_UPDATE() wipe(activityCache) end
function handlers.CHAT_MSG_CHANNEL(text, sender, _, _, _, _, _, _, base) OnChat(text, sender, Plain(base)) end
function handlers.CHAT_MSG_GUILD(text, sender) OnChat(text, sender, "guild chat") end
function handlers.PLAYER_REGEN_ENABLED()
    WatchInput()
    if popupLater then popupLater = false ShowWindow() end
end
local function OnBlocked(addon, func)
    if Plain(addon) ~= ADDON then return end
    func = Plain(func) or ""
    if not blocked and (func == "" or func:find("Search")) then
        blocked, mine, searching = true, false, false
        Say("the game won't let an addon search the group finder by itself here. Raid Watch still watches chat "
            .. "and any search you run, and alerts on raids it sees there.")
        Refresh()
    end
end
handlers.ADDON_ACTION_BLOCKED = OnBlocked
handlers.ADDON_ACTION_FORBIDDEN = OnBlocked

ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON then return end
        Init()
        self:UnregisterEvent("ADDON_LOADED")
        for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_LEVEL_UP", "LFG_LIST_SEARCH_RESULTS_RECEIVED",
            "LFG_LIST_SEARCH_FAILED", "LFG_LIST_SEARCH_RESULT_UPDATED", "LFG_LIST_AVAILABILITY_UPDATE",
            "CHAT_MSG_CHANNEL", "CHAT_MSG_GUILD", "PLAYER_REGEN_ENABLED", "ADDON_ACTION_BLOCKED",
            "ADDON_ACTION_FORBIDDEN" }) do
            Listen(e)
        end
        if IsLoggedIn and IsLoggedIn() then handlers.PLAYER_LOGIN() end
        return
    end
    local h = handlers[event]
    if h then
        local ok, err = pcall(h, ...)
        if not ok then Say("|cffff6060error in " .. event .. ": " .. tostring(err) .. "|r") end
    end
end)

-- Once a second: time out a lost search, drop old chat posts, wake from a snooze.
local function Tick()
    if not DB then return end
    if searching and GetTime() - searchAt > SEARCH_TIMEOUT then mine, searching = false, false end
    for i = #chatHits, 1, -1 do
        if GetTime() - chatHits[i].at > CHAT_KEEP then table.remove(chatHits, i) end
    end
    if DB.opts.muteUntil and time() >= DB.opts.muteUntil then
        DB.opts.muteUntil = nil
        nextSearch = 0
        Say("snooze over: watching for raid groups again.")
    end
    Refresh()
end
C_Timer.NewTicker(1, function() pcall(Tick) end)

-- Slash commands ---------------------------------------------------------------------------

local function OnOff(word, key, label)
    if word == "on" then DB.opts[key] = true elseif word == "off" then DB.opts[key] = false
    else DB.opts[key] = not DB.opts[key] end
    Say(label .. ": " .. (DB.opts[key] and "on" or "off"))
end

local function Help()
    Say("|cffffd100/raidwatch|r window  |cffffd100on|r / |cffffd100off|r alerts  |cffffd100off 30|r snooze 30 min  "
        .. "|cffffd100search|r look now  |cffffd100status|r")
    Say("|cffffd100main <name>|r your main (blank: this character)  |cffffd100role tank/healer/dps/none|r  "
        .. "|cffffd100msg <text>|r your Ask whisper (%raid% %main% %level% %class% %role%; blank: default)")
    Say("|cffffd100every <sec>|r how often (30+)  |cffffd100raid <name>|r watch or skip a raid  |cffffd100min <n>|r fewest members  "
        .. "|cffffd100chat|r |cffffd100solo|r |cffffd100sound|r |cffffd100popup|r |cffffd100flash|r |cffffd100warn|r |cffffd100inraid|r on/off  "
        .. "|cffffd100test|r |cffffd100clear|r")
end

local function Status()
    local o = DB.opts
    Say(("alerts %s%s. Searching %s, every %ds. Chat watch %s."):format(o.on and "on" or "off",
        Paused() and (" (" .. Paused() .. ")") or "", blocked and "refused by the game" or "on key press or click",
        o.every, o.chat and "on" or "off"))
    local raids = {}
    for _, n in ipairs(RaidNames()) do raids[#raids + 1] = (Watching(n) and "" or "|cff9d9d9dnot ") .. n .. "|r" end
    Say("raids: " .. table.concat(raids, ", "))
    Say(("main: %s%s.  Ask says: \"%s\""):format(o.main or "not set", o.role and (", " .. o.role) or "",
        AskText({ raid = "Onyxia's Lair" })))
    Say(("%d listing%s from the last search, %d chat post%s."):format(#groups, #groups == 1 and "" or "s",
        #chatHits, #chatHits == 1 and "" or "s"))
    if #missing > 0 then Say("not on this client: " .. table.concat(missing, ", ")) end
end

SLASH_STRYGUARDRAIDWATCH1 = "/raidwatch"
SLASH_STRYGUARDRAIDWATCH2 = "/rwatch"
SlashCmdList.STRYGUARDRAIDWATCH = function(input)
    input = (input or ""):match("^%s*(.-)%s*$")
    local cmd, rest = input:match("^(%S*)%s*(.-)$")
    cmd = cmd:lower()
    local word = rest:lower()
    if cmd == "" then
        StryguardRaidWatch_Window()
    elseif cmd == "on" then
        SetOn(true)
    elseif cmd == "off" then
        local m = tonumber(rest)
        if m and m > 0 then SetOn(true, math.floor(m)) else SetOn(false) end
    elseif cmd == "toggle" then
        SetOn(not DB.opts.on)
    elseif cmd == "search" or cmd == "now" then
        Search(true)
    elseif cmd == "status" then
        Status()
    elseif cmd == "every" then
        local s = tonumber(rest)
        if s then DB.opts.every = math.max(MIN_EVERY, math.floor(s)) end
        Say(("looks about every %d seconds."):format(DB.opts.every))
    elseif cmd == "min" then
        DB.opts.min = math.max(1, math.floor(tonumber(rest) or 1))
        Say(("alerts for listings with %d or more members."):format(DB.opts.min))
    elseif cmd == "main" then
        DB.opts.main = rest ~= "" and rest or Me()
        Say(("main: %s. Log in on it once so Raid Watch knows its class and level."):format(DB.opts.main))
    elseif cmd == "role" then
        DB.opts.role = (word == "tank" or word == "healer" or word == "dps") and word or nil
        Say("role in the Ask whisper: " .. (DB.opts.role or "none"))
    elseif cmd == "msg" then
        DB.opts.msg = rest ~= "" and rest or nil
        Say("Ask whispers: \"" .. AskText({ raid = "Onyxia's Lair" }) .. "\"")
    elseif cmd == "raid" then
        local hit
        for _, n in ipairs(RaidNames()) do
            if word ~= "" and n:lower():find(word, 1, true) then hit = n break end
        end
        if hit then
            if Watching(hit) then DB.opts.raids[hit] = false else DB.opts.raids[hit] = nil end
            Say(hit .. ": " .. (Watching(hit) and "watching" or "skipping"))
            Refresh()
        else
            Say("which raid? " .. table.concat(RaidNames(), ", "))
        end
    elseif cmd == "chat" then OnOff(word, "chat", "chat watch")
    elseif cmd == "solo" then OnOff(word, "solo", "alert for one-person listings")
    elseif cmd == "sound" then OnOff(word, "sound", "sound")
    elseif cmd == "popup" then OnOff(word, "popup", "open the window on an alert")
    elseif cmd == "flash" then OnOff(word, "flash", "flash the taskbar icon")
    elseif cmd == "warn" then OnOff(word, "warn", "raid-warning text")
    elseif cmd == "inraid" then OnOff(word, "inRaid", "keep watching while in a raid")
    elseif cmd == "clear" then
        wipe(seen) wipe(hidden) wipe(chatHits) wipe(groups)
        Say("forgot every group seen; they'll alert again.")
        Refresh()
    elseif cmd == "test" then
        local g = { key = "test|" .. time(), raid = "Onyxia's Lair", max = 40, members = 17, leader = "Old Iron",
            tank = 2, heal = 4, dps = 11, comment = "LFM Ony, need heals and 1 tank. /w for inv", age = 240,
            at = GetTime(), wanted = true, classes = { WARRIOR = 4, PRIEST = 3, MAGE = 5, ROGUE = 5 }, test = true }
        table.insert(groups, 1, g)
        if not Paused() then Alert({ g }) else Say("not watching (" .. Paused() .. "); the test group is in the window.") ShowWindow() end
    else
        Help()
    end
end
