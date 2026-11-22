-- Weighted Roll
-- One player clicks the minimap button; every group member running the addon
-- does their own real /roll (1-100) and reports the result back to that player.
-- Group members without the addon type /roll themselves; the clicker's addon
-- reads their roll from chat. All addon traffic goes over a hidden custom chat
-- channel shared by the group. Every win gives the winner a penalty that is
-- subtracted from their later rolls (0 -> -10 -> -20 ...). Once every group
-- member is down at least one level, that shared level is removed from
-- everyone. A player keeps their weight for as long as they stay in the group;
-- leaving the group clears it.

local ADDON_NAME = ...

local PREFIX = "WRoll"          -- addon message prefix (max 16 chars)
local PROTO = "2"               -- protocol version, bumped on breaking changes
local ROLL_MAX = 100            -- everyone does a plain /roll (1-100)
local PENDING_TTL = 30          -- seconds a client waits for its own roll to show in chat
local POPUP_TIME = 10           -- seconds the results popup stays fully visible
local FADE_TIME = 1.5           -- seconds it takes to fade out
local MAX_TIEBREAKS = 5         -- give up after this many tied re-rolls in a row

local DEFAULTS = {
    step = 10,        -- penalty added per win
    cap = 90,         -- largest penalty a player can have
    timeout = 10,     -- seconds the initiator waits when everyone has the addon
    wait = 20,        -- seconds it waits when someone has to type /roll themselves
    minimapAngle = 225,
    hideMinimap = false,
}

local DB                         -- WeightedRollDB, set on ADDON_LOADED
local WR = CreateFrame("Frame")  -- event frame + namespace
WR.answered = {}                 -- request ids this client has already rolled for
WR.incoming = {}                 -- message id -> { [name] = { wins, max } } from PEN/STA
WR.syncAnswered = {}             -- HEY ids someone already answered
WR.hasAddon = {}                 -- group members we've heard from over the hidden channel
WR.protoWarned = {}              -- senders already warned about a version mismatch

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

-- Diagnostics, only shown after /wr debug. Pipes are doubled so color codes
-- and links show as raw text.
local function Debug(...)
    if not (WeightedRollDB and WeightedRollDB.debug) then return end
    local parts = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if issecretvalue ~= nil and issecretvalue(v) then
            v = "<secret>"
        else
            v = tostring(v):gsub("|", "||")
        end
        parts[#parts + 1] = v
    end
    local line = table.concat(parts, " ")
    DEFAULT_CHAT_FRAME:AddMessage("|cffff9900WR debug|r: " .. line)
    -- Also kept (raw, without doubled pipes) for the /wr log copy window and SavedVariables.
    local log = WeightedRollDB.debugLog or {}
    WeightedRollDB.debugLog = log
    log[#log + 1] = date("%H:%M:%S ") .. line:gsub("||", "|")
    while #log > 300 do table.remove(log, 1) end
end

-- A window with the debug log in a text box, so it can be copied (Ctrl+A, Ctrl+C).
local function ShowLogWindow()
    local f = WeightedRollLogFrame
    if not f then
        f = CreateFrame("Frame", "WeightedRollLogFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
        f:SetSize(600, 400)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        if f.SetBackdrop then
            f:SetBackdrop({
                bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
                edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                tile = true, tileSize = 32, edgeSize = 32,
                insets = { left = 11, right = 12, top = 12, bottom = 11 },
            })
        end
        tinsert(UISpecialFrames, "WeightedRollLogFrame")

        local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        title:SetPoint("TOP", 0, -16)
        title:SetText("Weighted Roll debug log - Ctrl+A, Ctrl+C to copy")

        local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -6, -6)

        local scroll = CreateFrame("ScrollFrame", "WeightedRollLogScroll", f, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 20, -40)
        scroll:SetPoint("BOTTOMRIGHT", -38, 18)

        local edit = CreateFrame("EditBox", nil, scroll)
        edit:SetMultiLine(true)
        edit:SetAutoFocus(false)
        edit:SetFontObject(ChatFontNormal)
        edit:SetWidth(540)
        edit:SetScript("OnEscapePressed", function() f:Hide() end)
        scroll:SetScrollChild(edit)
        f.edit = edit
    end
    local log = WeightedRollDB.debugLog or {}
    -- Double the pipes so color codes and links show as raw text instead of rendering.
    local text = #log > 0 and table.concat(log, "\n") or "(empty - turn on /wr debug and roll first)"
    f.edit:SetText((text:gsub("|", "||")))
    f:Show()
    f.edit:SetFocus()
    f.edit:HighlightText()
end

-- Character names on WoW: Forever are "<first> <last>". Everything is keyed by
-- that whole name, the way roll messages and addon message senders write it
-- ("Gwynn Ataraxia"). The unit functions return the two parts separately
-- (UnitName gives "Gwynn", "Ataraxia"), so UnitKey joins them.
-- A "-Realm" suffix, if one ever shows up, is dropped for our own realm.

local function MyRealm()
    local realm = GetNormalizedRealmName and GetNormalizedRealmName()
    if not realm or realm == "" then realm = GetRealmName and GetRealmName() end
    return realm and (realm:gsub("[%s%-]", "")) or ""
end

-- Name from a roll message or an addon message sender.
local function FullName(name)
    if not name or name == "" then return nil end
    local mine = MyRealm()
    if mine ~= "" then
        local n, r = name:match("^(.+)-([^-]+)$")
        if n and r:gsub("[%s%-]", "") == mine then return n end
    end
    return name
end

-- Whole name of a unit ("player", "party1", "raid3"), or nil if it hasn't loaded.
local function UnitKey(unit)
    local first, last = UnitName(unit)
    if not first or first == "" or first == UNKNOWNOBJECT then return nil end
    if last and last ~= "" then return first .. " " .. last end
    return first
end

local function Me()
    return UnitKey("player")
end

-- Display form.
local function Short(name)
    return name or "?"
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
            local name = UnitKey("raid" .. i)
            if name then roster[name] = true else complete = false end
        end
    else
        roster[Me()] = true
        for i = 1, GetNumSubgroupMembers() do
            local name = UnitKey("party" .. i)
            if name then roster[name] = true else complete = false end
        end
    end
    return roster, complete
end

-- Points subtracted from this player's roll.
local function PenaltyFor(name)
    return math.min((DB.wins[name] or 0) * DB.step, DB.cap)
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
            local unit = "raid" .. i
            if UnitIsGroupLeader(unit) then return UnitKey(unit) end
        end
    elseif IsInGroup() then
        if UnitIsGroupLeader("player") then return Me() end
        for i = 1, GetNumSubgroupMembers() do
            local unit = "party" .. i
            if UnitIsGroupLeader(unit) then return UnitKey(unit) end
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

-- Sends the weights of everyone in `roster` as "name:wins" entries, split
-- into as many messages as needed. The last message has more = "0".
local function SendWeights(cmd, id, roster)
    local chunks, chunk = {}, ""
    for name in pairs(roster) do
        local wins = DB.wins[name] or 0
        if wins > 0 then
            local entry = name .. ":" .. wins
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
        local name, wins = entry:match("^([^:]+):(%d+)")
        if name then into[name] = { wins = tonumber(wins) } end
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
    if not self:ChannelID() then self:UpdateChannel() end
    if self:StartRound(GetRoster(), {}) then Print("Rolling for the group...") end
end

-- Group members in `roster` we haven't heard from over the hidden channel.
-- They have to type /roll themselves.
function WR:WithoutAddon(roster)
    local list = {}
    for name in pairs(roster) do
        if name ~= Me() and not self.hasAddon[name] then list[#list + 1] = name end
    end
    table.sort(list)
    return list
end

-- One round of rolling. The first round is the whole group; a tie-break round
-- is only the players tied for the highest score. `rounds` holds the finished
-- earlier rounds so the final results can show all of them.
function WR:StartRound(roster, rounds)
    local id = string.format("%d%03d", GetServerTime(), math.random(0, 999))
    self.session = { id = id, roster = roster, results = {}, rounds = rounds, warned = {} }
    if WeightedRollDB.debug then
        local names = {}
        for name in pairs(roster) do names[#names + 1] = name end
        Debug("start round", id, "roster:", table.concat(names, ", "), "me:", Me(), "pattern:", ROLL_PATTERN)
    end

    local manual = {}
    if not IsInGroup() then
        self:DoRoll(id, Me())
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
        -- Our own copy of REQ comes back to us and makes us roll too.
        local sent = SendWeights("PEN", id, (GetRoster()))
            and Send("REQ\t" .. id .. "\t" .. ROLL_MAX .. "\t" .. PROTO .. "\t" .. only)
        if sent then
            manual = self:WithoutAddon(roster)
        else
            -- Fall back to reading everyone's /roll from chat.
            Print("|cffff8000Couldn't reach the other addons over the hidden channel. Everyone will need to /roll.|r")
            for name in pairs(roster) do
                if name ~= Me() then manual[#manual + 1] = name end
            end
            table.sort(manual)
            if roster[Me()] then self:DoRoll(id, Me()) end
        end
    end

    if #manual > 0 then
        local names = {}
        for i, name in ipairs(manual) do names[i] = Short(name) end
        self:SayList(string.format("[Weighted Roll] %s! Type /roll now (%ds):",
            #rounds > 0 and "Tie-break" or "Rolling", DB.wait), names)
    end

    C_Timer.After(#manual > 0 and DB.wait or DB.timeout, function() WR:Finish(id) end)
    return true
end

-- Only a player's first roll in a round counts. Ends the round early once
-- everyone has rolled.
function WR:RecordResult(id, name, roll)
    local s = self.session
    Debug("record", id, name, roll, "session:", s and s.id, "in roster:", s and s.roster[name] and "yes" or "no",
        "already:", s and s.results[name] and "yes" or "no")
    if not s or s.id ~= id or not roll or not s.roster[name] or s.results[name] then return end
    local penalty = PenaltyFor(name)
    s.results[name] = { roll = roll, penalty = penalty, score = roll - penalty }
    for n in pairs(s.roster) do
        if not s.results[n] then return end
    end
    self:Finish(id)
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

local function PenaltyText(penalty)
    return (penalty and penalty > 0) and ("-" .. penalty) or nil
end

function WR:Finish(id)
    local s = self.session
    if not s or s.id ~= id then return end
    self.session = nil

    local list = {}
    for name, r in pairs(s.results) do
        list[#list + 1] = { name = name, roll = r.roll, penalty = r.penalty, score = r.score }
    end
    table.sort(list, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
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

    -- Tie for the highest score: automatically re-roll just those players.
    -- (Ties lower down don't matter.)
    if list[2] and list[2].score == list[1].score then
        local tied, names = {}, {}
        for _, r in ipairs(list) do
            if r.score == list[1].score then
                tied[r.name] = true
                names[#names + 1] = Short(r.name)
            end
        end
        rounds[#rounds].tied = names
        if #rounds <= MAX_TIEBREAKS then
            self:Say(string.format("[Weighted Roll] %s tied with %d. Re-rolling them...",
                table.concat(names, " and "), list[1].score))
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
        Print("Weights reset. Nobody has a penalty.")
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

-- "Bob 67 (87-20)", or just "Bob 87" with no penalty.
local function RollText(r)
    local pt = PenaltyText(r.penalty)
    return Short(r.name) .. " " .. r.score .. (pt and (" (" .. r.roll .. pt .. ")") or "")
end

function WR:Announce()
    local last = self.last
    if not last then return end
    local rounds, w = last.rounds, last.winner

    if w then
        local pt = PenaltyText(w.penalty)
        self:Say(string.format("[Weighted Roll] %s wins%s with %d%s!", Short(w.name),
            #rounds > 1 and " the tie-break" or "", w.score,
            pt and string.format(" (rolled %d, %s)", w.roll, pt) or ""))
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
        self:SayList("No roll:", names)
    end

    if last.leveled > 0 then
        self:Say(string.format("Everyone was down at least -%d, so -%d was removed from everyone.",
            last.leveled * DB.step, last.leveled * DB.step))
    end
end

---------------------------------------------------------------------------
-- Every client: answer requests with a real /roll
---------------------------------------------------------------------------

function WR:DoRoll(id, initiator)
    self.pending = { id = id, initiator = initiator, expires = GetTime() + PENDING_TTL }
    RandomRoll(1, ROLL_MAX)
end

function WR:OnAddonMessage(prefix, msg, channel, sender)
    if prefix ~= PREFIX or channel ~= "CHANNEL" or IsSecret(msg) or IsSecret(sender) then return end
    sender = FullName(sender)
    Debug("addon msg from", sender, ":", msg)
    if not GetRoster()[sender] then return end -- strangers can join a custom channel; ignore them
    self.hasAddon[sender] = true
    local cmd, a, b, c, d = strsplit("\t", msg)

    if cmd == "PEN" and a then
        local t = self.incoming[a] or {}
        self.incoming[a] = t
        ParseWeights(c, t)

    elseif cmd == "REQ" and a then
        if c ~= PROTO then
            if not self.protoWarned[sender] then
                self.protoWarned[sender] = true
                Print("|cffff8000" .. Short(sender) .. " has a different version of Weighted Roll. "
                    .. "Rolls they start are ignored; everyone should update.|r")
            end
            return
        end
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
        self:DoRoll(a, sender)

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
        if tonumber(c) == 1 and tonumber(d) == ROLL_MAX then
            self:RecordResult(a, sender, tonumber(b))
        end


    elseif cmd == "RST" and sender ~= Me() then
        self:ResetWeights(true)
        Print(Short(sender) .. " reset the weights.")
    end
end

function WR:OnSystemMessage(msg)
    Debug("system msg:", msg, IsSecret(msg) and "(secret)" or "")
    if IsSecret(msg) or not ROLL_PATTERN then return end
    local name, roll, lo, hi = msg:match(ROLL_PATTERN)
    Debug("  parsed:", name, roll, lo, hi)
    if not name then return end
    name = FullName(name)
    Debug("  as:", name)
    roll, lo, hi = tonumber(roll), tonumber(lo), tonumber(hi)

    -- We started this roll: count any group member's /roll, addon or not.
    local s = self.session
    if s and s.roster[name] and not s.results[name] then
        if lo == 1 and hi == ROLL_MAX then
            self:RecordResult(s.id, name, roll)
        elseif not s.warned[name] then
            s.warned[name] = true
            self:Say(string.format("[Weighted Roll] %s, that roll doesn't count. Use a plain /roll (1-%d).",
                Short(name), ROLL_MAX))
        end
    end

    -- Our own roll answering someone else's request: report it to them.
    local p = self.pending
    if p and GetTime() > p.expires then
        self.pending, p = nil, nil
    end
    if p and name == Me() and lo == 1 and hi == ROLL_MAX then
        self.pending = nil
        if p.initiator ~= Me() then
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
                local pt = PenaltyText(r.penalty)
                add(string.format("%d. %s%s|r  %d%s", rank, color, Short(r.name), r.score,
                    pt and string.format("  |cff888888(rolled %d)|r  |cffff6060%s|r", r.roll, pt) or ""))
            end
            for _, name in ipairs(round.missing) do
                add("|cff888888" .. Short(name) .. "  no roll|r")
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
        if wins > 0 then weighted[#weighted + 1] = { name = name, penalty = PenaltyFor(name) } end
    end
    table.sort(weighted, function(a, b)
        if a.penalty ~= b.penalty then return a.penalty > b.penalty end
        return a.name < b.name
    end)
    add(" ")
    add("|cffffd100Penalties for the next roll|r")
    if #weighted == 0 then
        add("|cff888888None. Everyone's roll counts in full.|r")
    else
        for _, w in ipairs(weighted) do
            add(string.format("%s  |cffff6060%s|r", Short(w.name), PenaltyText(w.penalty) or "0"))
        end
        add("|cff888888Everyone else: none|r")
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
        GameTooltip:AddLine("Your penalty: " .. (PenaltyText(PenaltyFor(Me())) or "none"), 1, 1, 1)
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
    elseif cmd == "cap" then
        SetNumber("cap", arg, 0)
    elseif cmd == "timeout" then
        SetNumber("timeout", arg, 1)
    elseif cmd == "wait" then
        SetNumber("wait", arg, 1)
    elseif cmd == "log" then
        ShowLogWindow()
    elseif cmd == "clearlog" then
        DB.debugLog = nil
        Print("Debug log cleared.")
    elseif cmd == "debug" then
        DB.debug = not DB.debug
        Print("Debug output " .. (DB.debug and "on" or "off") .. ".")
    elseif cmd == "minimap" then
        DB.hideMinimap = not DB.hideMinimap
        if DB.hideMinimap then WR.minimapButton:Hide() else WR.minimapButton:Show() end
        Print("Minimap button " .. (DB.hideMinimap and "hidden" or "shown") .. ".")
    else
        Print("Commands:")
        Print("/wr  or  /wr roll - roll for the group")
        Print("/wr show - show the results window")
        Print("/wr reset - reset everyone's weights (synced to the group)")
        Print("/wr step <n> - penalty added per win (now " .. DB.step .. ")")
        Print("/wr cap <n> - largest possible penalty (now " .. DB.cap .. ")")
        Print("/wr timeout <sec> - wait for rolls when everyone has the addon (now " .. DB.timeout .. ")")
        Print("/wr wait <sec> - wait for rolls when someone has to /roll by hand (now " .. DB.wait .. ")")
        Print("/wr minimap - show/hide the minimap button")
        Print("/wr debug - turn debug output on/off")
        Print("/wr log - open the debug log to copy it")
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
        if DB.floor ~= nil and DB.timeout == 5 then DB.timeout = 10 end -- version 1's default
        DB.base, DB.floor = nil, nil -- settings from version 1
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
