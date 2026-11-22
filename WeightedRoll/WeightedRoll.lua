-- Weighted Roll
-- One player clicks the minimap button; every group member running the addon
-- does their own real /roll and reports the result back to that player.
-- All addon traffic goes over a hidden custom chat channel shared by the group. The first roll
-- is a normal 1-100. Every win shrinks the winner's range on later rolls
-- (1-100 -> 1-90 -> 1-80 ...). Once every group member is down at least one
-- level, that shared level is removed from everyone. A player keeps their
-- weight for as long as they stay in the group; leaving the group clears it.

local ADDON_NAME = ...

local PREFIX = "WRoll"          -- addon message prefix (max 16 chars)
local PROTO = "1"               -- protocol version, bumped on breaking changes
local PENDING_TTL = 30          -- seconds a client waits for its own roll to show in chat
local POPUP_TIME = 10           -- seconds the results popup stays fully visible
local FADE_TIME = 1.5           -- seconds it takes to fade out
local MAX_TIEBREAKS = 5         -- give up after this many tied re-rolls in a row

local DEFAULTS = {
    base = 100,       -- unweighted roll range (1-base)
    step = 10,        -- range lost per win
    floor = 10,       -- smallest range a player can be reduced to
    timeout = 5,      -- seconds the initiator waits for results
    minimapAngle = 225,
    hideMinimap = false,
}

local DB                         -- WeightedRollDB, set on ADDON_LOADED
local WR = CreateFrame("Frame")  -- event frame + namespace
WR.answered = {}                 -- request ids this client has already rolled for
WR.incoming = {}                 -- message id -> { [name] = { wins, max } } from PEN/STA
WR.syncAnswered = {}             -- HEY ids someone already answered

---------------------------------------------------------------------------
-- API compatibility (retail + every classic flavor)
---------------------------------------------------------------------------

local SendAddonMessage = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterAddonMessagePrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
local SendChatMessage = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
local atan2 = math.atan2 or math.atan
local BACKDROP_TEMPLATE = BackdropTemplateMixin and "BackdropTemplate" or nil

local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v)
end

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99Weighted Roll|r: " .. msg)
end

-- Realm names are compared without spaces/dashes, as addon message senders use.
local function NormalizeRealm(realm)
    return realm and (realm:gsub("[%s%-]", "")) or nil
end

local function MyRealm()
    local realm = GetNormalizedRealmName and GetNormalizedRealmName()
    if not realm or realm == "" then realm = NormalizeRealm(GetRealmName()) end
    return realm
end

-- Always "Name-Realm" so names from rolls, the roster and addon messages match.
local function FullName(name, realm)
    if not name or name == "" then return nil end
    if realm and realm ~= "" then return name .. "-" .. NormalizeRealm(realm) end
    local n, r = name:match("^([^-]+)-(.+)$")
    if n then return n .. "-" .. NormalizeRealm(r) end
    return name .. "-" .. MyRealm()
end

local function Me()
    return FullName(UnitName("player"))
end

local function Short(name)
    if not name then return "?" end
    local n, r = name:match("^([^-]+)-(.+)$")
    if n and r == MyRealm() then return n end
    return name
end

local function GroupChannel()
    if LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        return "INSTANCE_CHAT"
    elseif IsInRaid() then
        return "RAID"
    elseif IsInGroup() then
        return "PARTY"
    end
end

-- Returns the group as a set of full names, plus false if any member's name
-- hasn't loaded yet (so callers don't prune someone who is really still here).
local function GetRoster()
    local roster, complete = {}, true
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            local name = GetRaidRosterInfo(i)
            if name and name ~= UNKNOWNOBJECT then roster[FullName(name)] = true else complete = false end
        end
    else
        roster[Me()] = true
        for i = 1, GetNumSubgroupMembers() do
            local name, realm = UnitName("party" .. i)
            if name and name ~= UNKNOWNOBJECT then roster[FullName(name, realm)] = true else complete = false end
        end
    end
    return roster, complete
end

local function MaxFor(name)
    local wins = DB.wins[name] or 0
    return math.max(DB.floor, DB.base - wins * DB.step)
end

---------------------------------------------------------------------------
-- Hidden chat channel
-- Everyone in the group with the addon joins the same custom channel, named
-- from a hash of the group leader's name. Addon messages travel over it.
-- It is removed from every chat window and its notices are filtered out.
---------------------------------------------------------------------------

local CHANNEL_PATTERN = "^WRoll%d+$"

local function Hash(str)
    local h = 5381
    for i = 1, #str do h = (h * 33 + str:byte(i)) % 2147483647 end
    return h
end

local function GroupLeader()
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            local name, rank = GetRaidRosterInfo(i)
            if name and rank == 2 then return FullName(name) end
        end
    elseif IsInGroup() then
        if UnitIsGroupLeader("player") then return Me() end
        for i = 1, GetNumSubgroupMembers() do
            local unit = "party" .. i
            if UnitIsGroupLeader(unit) then return FullName(UnitName(unit)) end
        end
    end
end

local function IsOurChannelName(name)
    if type(name) ~= "string" or IsSecret(name) then return false end
    return name:match(CHANNEL_PATTERN) ~= nil or name:match("^%d+%. (WRoll%d+)$") ~= nil
end

local function HideFromChatFrames(name)
    local remove = ChatFrame_RemoveChannel or (ChatFrameUtil and ChatFrameUtil.RemoveChannel)
    if not remove then return end
    for i = 1, (NUM_CHAT_WINDOWS or 10) do
        local cf = _G["ChatFrame" .. i]
        if cf then pcall(remove, cf, name) end
    end
end

-- Swallow join/leave/notice lines for our channel in every chat window.
local function ChannelFilter(_, _, ...)
    local channelString, channelBase = select(4, ...), select(9, ...)
    if IsOurChannelName(channelBase) or IsOurChannelName(channelString) then return true end
end

local function InstallChatFilters()
    local add = ChatFrame_AddMessageEventFilter or (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter)
    if not add then return end
    for _, event in ipairs({ "CHAT_MSG_CHANNEL", "CHAT_MSG_CHANNEL_NOTICE", "CHAT_MSG_CHANNEL_NOTICE_USER",
                             "CHAT_MSG_CHANNEL_JOIN", "CHAT_MSG_CHANNEL_LEAVE" }) do
        add(event, ChannelFilter)
    end
end

-- Join the channel for the current group, leaving any stale WRoll channels.
function WR:UpdateChannel()
    local leader = GroupLeader()
    local want = leader and ("WRoll" .. Hash(leader:lower())) or nil

    local list = { GetChannelList() }
    for i = 2, #list, 3 do
        local name = list[i]
        if type(name) == "string" and name:match(CHANNEL_PATTERN) and name ~= want then
            LeaveChannelByName(name)
        end
    end

    self.channel = want
    if want and GetChannelName(want) == 0 then
        JoinTemporaryChannel(want)
    end
    if want then HideFromChatFrames(want) end
end

function WR:ChannelID()
    if not self.channel then return nil end
    local id = GetChannelName(self.channel)
    if id and id > 0 then return id end
end

-- Sends one addon message over the hidden channel. Returns false on failure.
local function Send(msg)
    local id = WR:ChannelID()
    if not id then return false end
    local result = SendAddonMessage(PREFIX, msg, "CHANNEL", id)
    if result == nil or result == true then return true end
    return Enum ~= nil and Enum.SendAddonMessageResult ~= nil and result == Enum.SendAddonMessageResult.Success
end

-- Sends the weights of everyone in `roster` as "name:wins:max" entries, split
-- into as many messages as needed. The last message has more = "0".
local function SendWeights(cmd, id, roster)
    local chunks, chunk = {}, ""
    for name in pairs(roster) do
        local wins = DB.wins[name] or 0
        if wins > 0 then
            local entry = name .. ":" .. wins .. ":" .. MaxFor(name)
            if chunk ~= "" and #chunk + #entry + 1 > 200 then
                chunks[#chunks + 1] = chunk
                chunk = ""
            end
            chunk = (chunk == "") and entry or (chunk .. "," .. entry)
        end
    end
    chunks[#chunks + 1] = chunk
    for i, c in ipairs(chunks) do
        if not Send(cmd .. "\t" .. id .. "\t" .. (i == #chunks and "0" or "1") .. "\t" .. c) then return false end
    end
    return true
end

local function ParseWeights(str, into)
    for entry in (str or ""):gmatch("[^,]+") do
        local name, wins, max = entry:match("^([^:]+):(%d+):(%d+)$")
        if name then into[name] = { wins = tonumber(wins), max = tonumber(max) } end
    end
end

-- Replace our weights for current group members with a received full list.
local function AdoptWeights(list)
    local roster = GetRoster()
    for name in pairs(roster) do
        local w = list[name]
        DB.wins[name] = (w and w.wins > 0) and w.wins or nil
    end
end

-- Keep weights only for people currently in the group. Leaving the group
-- (or the group disbanding) clears everything.
function WR:UpdateMembership()
    if not IsInGroup() then
        if next(DB.wins) then wipe(DB.wins) end
        self.inGroup = false
        self:RefreshResults()
        return
    end

    local roster, complete = GetRoster()
    if complete then
        for name in pairs(DB.wins) do
            if not roster[name] then DB.wins[name] = nil end
        end
    end

    if not self.inGroup then
        -- We just joined (or logged in already grouped): ask for the group's weights.
        self.inGroup = true
        self:RequestSync(10)
    end
    self:RefreshResults()
end

function WR:RequestSync(tries)
    if not IsInGroup() then return end
    if self:ChannelID() then
        Send("HEY\t" .. string.format("%d%03d", GetServerTime(), math.random(0, 999)))
    elseif tries > 0 then
        C_Timer.After(1, function() WR:RequestSync(tries - 1) end)
    end
end

-- Builds a Lua pattern from the localized "%s rolls %d (%d-%d)" string.
local ROLL_PATTERN
local function BuildRollPattern()
    local p = RANDOM_ROLL_RESULT or "%s rolls %d (%d-%d)"
    p = p:gsub("%%%d*%$?s", "\001"):gsub("%%%d*%$?d", "\002")
    p = p:gsub("[%(%)%.%-%+%[%]%^%$%*%?%%]", "%%%0")
    p = p:gsub("\001", "(.+)"):gsub("\002", "(%%d+)")
    ROLL_PATTERN = "^" .. p .. "$"
end

---------------------------------------------------------------------------
-- Initiator: start a roll, collect results, pick a winner
---------------------------------------------------------------------------

function WR:StartRoll()
    if self.session then
        Print("A roll is already in progress.")
        return
    end
    if not IsInGroup() then
        Print("Not in a group: rolling just for you.")
        self:StartRound({ [Me()] = true }, {})
        return
    end
    if not self:ChannelID() then
        self:UpdateChannel()
        Print("Still joining the hidden Weighted Roll channel. Try again in a moment.")
        return
    end
    if self:StartRound(GetRoster(), {}) then Print("Rolling for the group...") end
end

-- One round of rolling. The first round is the whole group; a tie-break round
-- is only the players tied for the highest roll. `rounds` holds the finished
-- earlier rounds so the final results can show all of them.
function WR:StartRound(roster, rounds)
    local id = string.format("%d%03d", GetServerTime(), math.random(0, 999))
    self.session = { id = id, roster = roster, results = {}, rounds = rounds }

    if not IsInGroup() then
        self:DoRoll(id, Me(), MaxFor(Me()))
    else
        -- Only tie-breaks name who rolls; an empty list means everyone.
        local only = ""
        if #rounds > 0 then
            local names = {}
            for name in pairs(roster) do names[#names + 1] = name end
            only = table.concat(names, ",")
        end
        -- Send everyone's weights, then the request itself. Messages on one
        -- channel arrive in order, so PEN always lands before REQ.
        -- Always the whole group's weights, even for a tie-break, since every
        -- receiver adopts this list as the group's weights.
        if not SendWeights("PEN", id, (GetRoster()))
            or not Send("REQ\t" .. id .. "\t" .. DB.base .. "\t" .. PROTO .. "\t" .. only) then
            self.session = nil
            Print("|cffff8000Couldn't send the roll request over the hidden channel.|r")
            return false
        end
    end

    C_Timer.After(DB.timeout, function() WR:Finish(id) end)
    return true
end

function WR:RecordResult(id, name, roll, lo, hi)
    local s = self.session
    if not s or s.id ~= id or not roll then return end
    s.results[name] = { roll = roll, min = lo, max = hi }
end

-- If every group member is down at least N levels, take N levels off everyone.
-- Returns N (0 when nothing changed).
function WR:Normalize(roster)
    local min
    for name in pairs(roster) do
        local w = DB.wins[name] or 0
        if not min or w < min then min = w end
    end
    if not min or min <= 0 then return 0 end
    for name in pairs(roster) do
        local w = DB.wins[name] - min
        DB.wins[name] = (w > 0) and w or nil
    end
    return min
end

local function Downweight(max)
    local d = DB.base - (max or DB.base)
    return (d > 0) and ("-" .. d) or nil
end

function WR:Finish(id)
    local s = self.session
    if not s or s.id ~= id then return end
    self.session = nil

    local list = {}
    for name, r in pairs(s.results) do
        list[#list + 1] = { name = name, roll = r.roll, min = r.min, max = r.max }
    end
    table.sort(list, function(a, b)
        if a.roll ~= b.roll then return a.roll > b.roll end
        return a.name < b.name
    end)

    local missing = {}
    for name in pairs(s.roster) do
        if not s.results[name] then missing[#missing + 1] = name end
    end
    table.sort(missing)

    local rounds = s.rounds
    rounds[#rounds + 1] = { list = list, missing = missing }

    -- Tie for the highest roll: automatically re-roll just those players.
    -- (Ties lower down don't matter.)
    if list[2] and list[2].roll == list[1].roll then
        local tied, names = {}, {}
        for _, r in ipairs(list) do
            if r.roll == list[1].roll then
                tied[r.name] = true
                names[#names + 1] = Short(r.name)
            end
        end
        rounds[#rounds].tied = names
        if #rounds <= MAX_TIEBREAKS then
            self:Say(string.format("[Weighted Roll] %s tied with %d. Re-rolling them...",
                table.concat(names, " and "), list[1].roll))
            if self:StartRound(tied, rounds) then return end
        end
    end

    local winner = list[1]
    if rounds[#rounds].tied then winner = nil end -- too many ties in a row, or the re-roll failed to send
    local leveled = 0
    if winner then
        DB.wins[winner.name] = (DB.wins[winner.name] or 0) + 1
        local roster = IsInGroup() and GetRoster() or { [Me()] = true }
        leveled = self:Normalize(roster)
        -- Push the new weights to everyone so any member can start the next roll.
        if IsInGroup() then SendWeights("STA", id, roster) end
    end

    self.last = { rounds = rounds, winner = winner, leveled = leveled }
    self:Announce()
    self:ShowResults()
end

function WR:ResetWeights(silent)
    wipe(DB.wins)
    if not silent then
        Send("RST")
        Print("Weights reset. Everyone is back to 1-" .. DB.base .. ".")
    end
    self:RefreshResults()
end

-- Posts to party/raid chat, or just your chat window when solo.
function WR:Say(msg)
    local channel = GroupChannel()
    if channel then SendChatMessage(msg, channel) else Print(msg) end
end

-- Says "label a, b, c", split over several lines so none passes the chat limit.
function WR:SayList(label, items)
    local line = label
    for i, item in ipairs(items) do
        local piece = (i == 1 and " " or ", ") .. item
        if #line + #piece > 240 then
            self:Say(line)
            line = label .. " " .. item
        else
            line = line .. piece
        end
    end
    self:Say(line)
end

local function RollText(r)
    local dw = Downweight(r.max)
    return Short(r.name) .. " " .. r.roll .. (dw and (" (" .. dw .. ")") or "")
end

function WR:Announce()
    local last = self.last
    if not last then return end
    local rounds, w = last.rounds, last.winner

    if w then
        local dw = Downweight(w.max)
        self:Say(string.format("[Weighted Roll] %s wins%s with %d (1-%d%s)!", Short(w.name),
            #rounds > 1 and " the tie-break" or "", w.roll, w.max, dw and (", " .. dw) or ""))
    elseif #rounds[1].list == 0 then
        self:Say("[Weighted Roll] Nobody rolled.")
        return
    else
        self:Say("[Weighted Roll] Still tied after " .. (#rounds - 1) .. " re-rolls. No winner.")
    end

    for i, round in ipairs(rounds) do
        local items = {}
        for _, r in ipairs(round.list) do items[#items + 1] = RollText(r) end
        self:SayList(i == 1 and "Rolls:" or ("Tie-break " .. (i - 1) .. ":"), items)
    end

    local first = rounds[1]
    if #first.missing > 0 then
        local names = {}
        for i, n in ipairs(first.missing) do names[i] = Short(n) end
        self:SayList("No response:", names)
    end

    if last.leveled > 0 then
        self:Say(string.format("Everyone was down at least -%d, so -%d was removed from everyone.",
            last.leveled * DB.step, last.leveled * DB.step))
    end
end

---------------------------------------------------------------------------
-- Every client: answer requests with a real /roll
---------------------------------------------------------------------------

function WR:DoRoll(id, initiator, max)
    self.pending = { id = id, initiator = initiator, max = max, expires = GetTime() + PENDING_TTL }
    RandomRoll(1, max)
end

function WR:OnAddonMessage(prefix, msg, channel, sender)
    if prefix ~= PREFIX or channel ~= "CHANNEL" or IsSecret(msg) or IsSecret(sender) then return end
    sender = FullName(sender)
    if not GetRoster()[sender] then return end -- strangers can join a custom channel; ignore them
    local cmd, a, b, c, d = strsplit("\t", msg)

    if cmd == "PEN" and a then
        local t = self.incoming[a] or {}
        self.incoming[a] = t
        ParseWeights(c, t)

    elseif cmd == "REQ" and a then
        local pens = self.incoming[a] or {}
        self.incoming[a] = nil
        if self.answered[a] then return end
        self.answered[a] = true
        -- The initiator's list is the group's weights; adopt it so everyone matches.
        if sender ~= Me() then AdoptWeights(pens) end
        -- Tie-break requests list who should roll; everyone else sits it out.
        local only = select(5, strsplit("\t", msg))
        if only and only ~= "" then
            local included = false
            for name in only:gmatch("[^,]+") do
                if name == Me() then included = true end
            end
            if not included then return end
        end
        local mine = pens[Me()]
        self:DoRoll(a, sender, mine and mine.max or tonumber(b) or 100)

    elseif cmd == "HEY" and a and sender ~= Me() then
        -- Someone just joined. One member answers with the group's weights;
        -- a random delay keeps everyone from answering at once.
        C_Timer.After(math.random() * 2, function()
            if WR.syncAnswered[a] then return end
            WR.syncAnswered[a] = true
            SendWeights("STA", a, (GetRoster()))
        end)

    elseif cmd == "STA" and a then
        self.syncAnswered[a] = true
        if sender == Me() then return end
        local t = self.incoming[a] or {}
        self.incoming[a] = t
        ParseWeights(c, t)
        if b == "0" then
            self.incoming[a] = nil
            AdoptWeights(t)
            self:RefreshResults()
        end

    elseif cmd == "RES" and a then
        local s = self.session
        if s and s.roster[sender] then
            self:RecordResult(a, sender, tonumber(b), tonumber(c), tonumber(d))
        end


    elseif cmd == "RST" and sender ~= Me() then
        self:ResetWeights(true)
        Print(Short(sender) .. " reset the weights.")
    end
end

function WR:OnSystemMessage(msg)
    if IsSecret(msg) or not ROLL_PATTERN then return end
    local name, roll, lo, hi = msg:match(ROLL_PATTERN)
    if not name then return end
    name = FullName(name)
    roll, lo, hi = tonumber(roll), tonumber(lo), tonumber(hi)

    -- Our own roll answering a request: report it to whoever asked.
    local p = self.pending
    if p and GetTime() > p.expires then
        self.pending, p = nil, nil
    end
    if p and name == Me() and lo == 1 and hi == p.max then
        self.pending = nil
        if p.initiator == Me() then
            self:RecordResult(p.id, Me(), roll, lo, hi)
        else
            Send("RES\t" .. p.id .. "\t" .. roll .. "\t" .. lo .. "\t" .. hi)
        end
    end
end

---------------------------------------------------------------------------
-- Results window
---------------------------------------------------------------------------

function WR:CreateResultsFrame()
    local f = CreateFrame("Frame", "WeightedRollFrame", UIParent, BACKDROP_TEMPLATE)
    f:SetSize(300, 340)
    f:SetPoint("TOP", 0, -140)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 11, right = 12, top = 12, bottom = 11 },
        })
    end
    tinsert(UISpecialFrames, "WeightedRollFrame") -- Escape closes it

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -18)
    title:SetText("Weighted Roll")

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -6, -6)

    local scroll = CreateFrame("ScrollFrame", "WeightedRollScroll", f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 20, -44)
    scroll:SetPoint("BOTTOMRIGHT", -38, 18)

    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(240, 10)
    scroll:SetScrollChild(child)

    local text = child:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("TOPLEFT")
    text:SetWidth(240)
    text:SetJustifyH("LEFT")
    text:SetJustifyV("TOP")
    f.text, f.child = text, child

    -- Visible for POPUP_TIME seconds, then fades out. Hovering keeps it up.
    f:SetScript("OnUpdate", function(self, elapsed)
        if self:IsMouseOver() then
            self.shownFor = 0
            self:SetAlpha(1)
            return
        end
        self.shownFor = (self.shownFor or 0) + elapsed
        if self.shownFor > POPUP_TIME then
            local alpha = 1 - (self.shownFor - POPUP_TIME) / FADE_TIME
            if alpha <= 0 then
                self:Hide()
            else
                self:SetAlpha(alpha)
            end
        end
    end)

    self.frame = f
    return f
end

function WR:ShowResults()
    local f = self.frame or self:CreateResultsFrame()
    f.shownFor = 0
    f:SetAlpha(1)
    f:Show()
    self:RefreshResults()
end

function WR:RefreshResults()
    local f = self.frame
    if not f or not f:IsShown() then return end
    local lines = {}
    local function add(s) lines[#lines + 1] = s end

    local last = self.last
    if not last then
        add("No rolls yet. Left-click the minimap dice to roll for the group.")
    else
        local rounds = last.rounds
        if last.winner then
            add("|cffffd100Winner: " .. Short(last.winner.name) .. "|r")
        elseif #rounds[1].list == 0 then
            add("|cffff8000Nobody rolled.|r")
        else
            add("|cffff8000Still tied after " .. (#rounds - 1) .. " re-rolls. No winner.|r")
        end
        for i, round in ipairs(rounds) do
            add(" ")
            if i > 1 then add("|cffffd100Tie-break " .. (i - 1) .. "|r") end
            for rank, r in ipairs(round.list) do
                local color = (last.winner and i == #rounds and r.name == last.winner.name) and "|cff00ff00" or "|cffffffff"
                local dw = Downweight(r.max)
                add(string.format("%d. %s%s|r  %d  |cff888888(1-%d)|r%s", rank, color, Short(r.name), r.roll, r.max,
                    dw and ("  |cffff6060" .. dw .. "|r") or ""))
            end
            for _, name in ipairs(round.missing) do
                add("|cff888888" .. Short(name) .. "  no response" .. (i == 1 and " (addon missing?)" or "") .. "|r")
            end
            if round.tied then
                add("|cffff8000Tie for highest: " .. table.concat(round.tied, ", ") .. "|r")
            end
        end
        if last.leveled > 0 then
            add(" ")
            add(string.format("|cff40c0ffEveryone was down at least -%d, so it was removed from everyone.|r",
                last.leveled * DB.step))
        end
    end

    -- Weights for the next roll
    local weighted = {}
    for name, wins in pairs(DB.wins) do
        if wins > 0 then weighted[#weighted + 1] = { name = name, max = MaxFor(name) } end
    end
    table.sort(weighted, function(a, b) return a.max < b.max end)
    add(" ")
    add("|cffffd100Next roll|r")
    if #weighted == 0 then
        add("|cff888888Everyone rolls 1-" .. DB.base .. "|r")
    else
        for _, w in ipairs(weighted) do
            add(string.format("%s  1-%d  |cffff6060%s|r", Short(w.name), w.max, Downweight(w.max)))
        end
        add("|cff888888Everyone else 1-" .. DB.base .. "|r")
    end

    f.text:SetText(table.concat(lines, "\n"))
    f.child:SetHeight(f.text:GetStringHeight() + 4)
end

---------------------------------------------------------------------------
-- Minimap button (no library dependency)
---------------------------------------------------------------------------

function WR:UpdateMinimapPosition()
    local b = self.minimapButton
    local angle = math.rad(DB.minimapAngle)
    local radius = (Minimap:GetWidth() / 2) + 5
    b:ClearAllPoints()
    b:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

function WR:CreateMinimapButton()
    local b = CreateFrame("Button", "WeightedRollMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetPoint("TOPLEFT", 7, -5)

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetTexture("Interface\\Buttons\\UI-GroupLoot-Dice-Up")
    icon:SetPoint("TOPLEFT", 7, -6)

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetPoint("TOPLEFT")

    b:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            local f = WR.frame
            if f and f:IsShown() then f:Hide() else WR:ShowResults() end
        else
            WR:StartRoll()
        end
    end)

    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local px, py = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            DB.minimapAngle = math.deg(atan2(py / scale - my, px / scale - mx))
            WR:UpdateMinimapPosition()
        end)
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)

    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Weighted Roll")
        GameTooltip:AddLine("Your range: 1-" .. MaxFor(Me()), 1, 1, 1)
        GameTooltip:AddLine("|cff00ff00Left-click|r to roll for the group")
        GameTooltip:AddLine("|cff00ff00Right-click|r to show results")
        GameTooltip:AddLine("|cff00ff00Drag|r to move")
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)

    self.minimapButton = b
    self:UpdateMinimapPosition()
    if DB.hideMinimap then b:Hide() end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function SetNumber(key, value, min)
    local n = tonumber(value)
    if not n or n < min then
        Print(key .. " must be a number >= " .. min .. ".")
        return
    end
    DB[key] = math.floor(n)
    Print(key .. " set to " .. DB[key] .. ".")
    WR:RefreshResults()
end

SLASH_WEIGHTEDROLL1 = "/wroll"
SLASH_WEIGHTEDROLL2 = "/wr"
SlashCmdList.WEIGHTEDROLL = function(input)
    local cmd, arg = (input or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
    if cmd == "" or cmd == "roll" then
        WR:StartRoll()
    elseif cmd == "show" then
        WR:ShowResults()
    elseif cmd == "reset" then
        WR:ResetWeights()
    elseif cmd == "step" then
        SetNumber("step", arg, 0)
    elseif cmd == "floor" then
        SetNumber("floor", arg, 1)
    elseif cmd == "base" then
        SetNumber("base", arg, 2)
    elseif cmd == "timeout" then
        SetNumber("timeout", arg, 1)
    elseif cmd == "minimap" then
        DB.hideMinimap = not DB.hideMinimap
        if DB.hideMinimap then WR.minimapButton:Hide() else WR.minimapButton:Show() end
        Print("Minimap button " .. (DB.hideMinimap and "hidden" or "shown") .. ".")
    else
        Print("Commands:")
        Print("/wr  or  /wr roll - roll for the group")
        Print("/wr show - show the results window")
        Print("/wr reset - reset everyone's weights (synced to the group)")
        Print("/wr step <n> - range lost per win (now " .. DB.step .. ")")
        Print("/wr floor <n> - smallest possible range (now " .. DB.floor .. ")")
        Print("/wr base <n> - normal range (now " .. DB.base .. ")")
        Print("/wr timeout <sec> - how long to wait for rolls (now " .. DB.timeout .. ")")
        Print("/wr minimap - show/hide the minimap button")
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

WR:RegisterEvent("ADDON_LOADED")
WR:RegisterEvent("PLAYER_LOGIN")
WR:RegisterEvent("CHAT_MSG_ADDON")
WR:RegisterEvent("CHAT_MSG_SYSTEM")
WR:RegisterEvent("PLAYER_ENTERING_WORLD")
WR:RegisterEvent("GROUP_ROSTER_UPDATE")
WR:RegisterEvent("PARTY_LEADER_CHANGED")
WR:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")

WR:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON_NAME then return end
        WeightedRollDB = WeightedRollDB or {}
        DB = WeightedRollDB
        for k, v in pairs(DEFAULTS) do
            if DB[k] == nil then DB[k] = v end
        end
        DB.wins = DB.wins or {}
        RegisterAddonMessagePrefix(PREFIX)
        BuildRollPattern()
        InstallChatFilters()
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        self:CreateMinimapButton()
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- Give the default channels a moment to join first.
        C_Timer.After(5, function()
            WR:UpdateChannel()
            WR:UpdateMembership()
        end)
    elseif event == "GROUP_ROSTER_UPDATE" then
        self:UpdateChannel()
        self:UpdateMembership()
    elseif event == "PARTY_LEADER_CHANGED" then
        self:UpdateChannel()
    elseif event == "CHAT_MSG_CHANNEL_NOTICE" then
        -- A chat window may add the channel back when the join completes.
        local channelBase = select(9, ...)
        if self.channel and IsOurChannelName(channelBase) and channelBase == self.channel then
            HideFromChatFrames(self.channel)
        end
    elseif event == "CHAT_MSG_ADDON" then
        if DB then self:OnAddonMessage(...) end
    elseif event == "CHAT_MSG_SYSTEM" then
        if DB then self:OnSystemMessage(...) end
    end
end)
