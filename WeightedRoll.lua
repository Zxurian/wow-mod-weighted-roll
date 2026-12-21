-- Weighted Roll
-- One player clicks the minimap button; every group member running the addon
-- does their own real /roll (1-100) and reports the result back to that player.
-- Group members without the addon type /roll themselves; the clicker's addon
-- reads their roll from chat. Addon traffic is sent as addon messages to the
-- group (party, raid or instance), which no one sees in chat. Every win gives the winner a penalty that is
-- subtracted from their later rolls (0 -> -10 -> -20 ...). Once every group
-- member is down at least one level, that shared level is removed from
-- everyone. A player keeps their weight for as long as they stay in the group;
-- leaving the group clears it.
-- The game's own Need/Greed loot rolls are left alone (the server picks that
-- winner), but winning one counts as a win here too, so the penalties carry
-- over to the next weighted roll.

local ADDON_NAME, ns = ...

-- The installed version, e.g. "2.6.1". Packaged builds get the tag name
-- (e.g. "v2.6.1") in the TOC; a git checkout keeps the raw keyword, shown as "dev".
local function AddonVersion()
    local getMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    local version = getMeta and getMeta(ADDON_NAME, "Version")
    if not version then return nil end
    if version:find("^@") then return "dev" end
    return (version:gsub("^v", ""))
end

-- "Weighted Roll  v2.6.1" with the version in grey.
local function TitleWithVersion()
    local version = AddonVersion()
    if not version then return "Weighted Roll" end
    return "Weighted Roll  |cff888888v" .. version .. "|r"
end

local PREFIX = "WRoll"          -- addon message prefix (max 16 chars)
local PROTO = "5"               -- protocol version, bumped on breaking changes
local ROLL_MAX = 100            -- everyone does a plain /roll (1-100)
local PENDING_TTL = 30          -- seconds a client waits for its own roll to show in chat
local EARLY_ROLL_SECONDS = 20   -- a /roll made this long before Roll is clicked still counts
local ROUND_GUARD = 180         -- stop logging rolls this long after someone's request, unless it ends sooner
local FADE_TIME = 1.5           -- seconds it takes to fade out
local MAX_TIEBREAKS = 5         -- give up after this many tied re-rolls in a row

local DEFAULTS = {
    step = 10,        -- penalty added per win
    cap = 90,         -- largest penalty a player can have
    timeout = 30,     -- seconds players get to click Greed or Pass
    wait = 20,        -- seconds it waits when someone has to type /roll (the longer of the two is used)
    fade = 10,        -- seconds the results popup stays up before fading (0 = never)
    minimapAngle = 225,
    hideMinimap = false,
    clickMods = "CTRL-SHIFT",     -- item roll hotkey: modifiers held ("NONE" turns it off)...
    clickButton = "LeftButton",   -- ...and the mouse button clicked on the item
}

local DB                         -- WeightedRollDB, set on ADDON_LOADED
local WR = CreateFrame("Frame")  -- event frame + namespace
WR.answered = {}                 -- request ids this client has already rolled for
WR.incoming = {}                 -- message id -> { [name] = { wins, max } } from PEN/STA
WR.syncAnswered = {}             -- HEY ids someone already answered
WR.hasAddon = {}                 -- group members whose addon told us it speaks our PROTO
WR.protoWarned = {}              -- senders already warned about a version mismatch
WR.rollLog = {}                  -- recent plain /rolls outside any round: { name, roll, time }
WR.roundUntil = 0                -- server time until which someone else's round may still be running
WR.subjects = {}                 -- request id -> subject from SUB, until its REQ arrives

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

-- Points subtracted from this player's roll. `wins` defaults to the real
-- weights; the simulator passes its own copy.
local function PenaltyFor(name, wins)
    return math.min(((wins or DB.wins)[name] or 0) * DB.step, DB.cap)
end

-- What a roll is for: { kind = "item", value = <item link> },
-- { kind = "chest" } or { kind = "text", value = <what the starter typed> }.
local SUBJECT_KINDS = { item = true, chest = true, text = true }

-- "<link>", "the Chest" or the typed text, as in "Bob wins the Chest"; nil without a subject.
local function SubjectLabel(subject)
    if not subject then return nil end
    if subject.kind == "chest" then return "the Chest" end
    return subject.value
end

-- "Rolling for <link>", "Rolling for Chest" or "Rolling on <text>".
local function SubjectTitle(subject)
    if not subject then return nil end
    if subject.kind == "item" then return "Rolling for " .. (subject.value or "?") end
    if subject.kind == "chest" then return "Rolling for Chest" end
    return "Rolling on " .. (subject.value or "?")
end

---------------------------------------------------------------------------
-- Chat filters
---------------------------------------------------------------------------

-- The winner line goes out as "{rt1} [Weighted Roll] Bob wins with 67! {rt1}", so
-- everyone sees star icons around it. Chat can't carry colors, so addon users
-- recolor it locally.
local WIN_ICON = "{rt1}"
local WIN_PATTERN = "^{rt1} %[Weighted Roll%] (.+) {rt1}$"
local WIN_TAG = "|cff33ff99[Weighted Roll]|r"
local WIN_COLOR = "|cffffd100"
local WINNER_TEXT_MAX = 255 - #(WIN_ICON .. " [Weighted Roll] " .. " " .. WIN_ICON)

local function WinnerFilter(_, _, msg, ...)
    if type(msg) ~= "string" or IsSecret(msg) then return end
    local text = msg:match(WIN_PATTERN)
    if text then
        return false, WIN_ICON .. " " .. WIN_TAG .. " " .. WIN_COLOR .. text .. "|r " .. WIN_ICON, ...
    end
end

local function InstallChatFilters()
    local add = ChatFrame_AddMessageEventFilter or (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter)
    if not add then return end
    for _, event in ipairs({ "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
                             "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER" }) do
        add(event, WinnerFilter)
    end
end

-- Sends one addon message to the group. Returns false on failure.
local function Send(msg)
    local channel = GroupChannel()
    if not channel then return false end
    local result = SendAddonMessage(PREFIX, msg, channel)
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
        self.lastLoot = nil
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
    if not Send("HEY\t" .. string.format("%d%03d", GetServerTime(), math.random(0, 999)) .. "\t" .. PROTO)
        and tries > 0 then
        C_Timer.After(1, function() WR:RequestSync(tries - 1) end)
    end
end

-- Turns a localized format string like "%s rolls %d (%d-%d)" into a Lua
-- pattern. Also returns the kind of each capture ("s" or "d") in the order
-- they appear, since positional strings ("%2$s") can reorder them.
local function BuildPattern(fmt)
    local kinds = {}
    local p = fmt:gsub("%%%d*%$?([sd])", function(kind)
        kinds[#kinds + 1] = kind
        return kind == "s" and "\001" or "\002"
    end)
    p = p:gsub("[%(%)%.%-%+%[%]%^%$%*%?%%]", "%%%0")
    p = p:gsub("\001", "(.+)"):gsub("\002", "(%%d+)")
    return "^" .. p .. "$", kinds
end

local ROLL_PATTERN
local function BuildRollPattern()
    ROLL_PATTERN = BuildPattern(RANDOM_ROLL_RESULT or "%s rolls %d (%d-%d)")
end

---------------------------------------------------------------------------
-- Initiator: start a roll, collect results, pick a winner
---------------------------------------------------------------------------

-- `subject` says what the roll is for; nil means a Chest roll.
function WR:StartRoll(subject)
    if self.session then
        Print("A roll is already in progress.")
        return
    end
    subject = subject or { kind = "chest" }
    self:ClearUndo()
    if not IsInGroup() then
        Print("Not in a group: rolling just for you.")
        self:StartRound({ [Me()] = true }, {}, nil, subject)
        return
    end
    if self:StartRound(GetRoster(), {}, nil, subject) then Print("Rolling for the group...") end
end

-- Group members in `roster` whose addon we haven't heard from.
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
-- `kinds` (tie-breaks only) keeps each tied player's Need or Greed from the
-- first round. `subject` is what the roll is for.
function WR:StartRound(roster, rounds, kinds, subject)
    local id = string.format("%d%03d", GetServerTime(), math.random(0, 999))
    -- Anyone who did a plain /roll in the last few seconds keeps it (first round only).
    local early = (#rounds == 0) and self:TakeEarlyRolls(roster) or {}
    wipe(self.rollLog)
    -- `keep`: early rollers with the addon who still have to say Need, Greed
    -- or Pass for the roll they kept. The round waits for them.
    self.session = { id = id, roster = roster, results = early, passed = {}, rounds = rounds, warned = {},
                     kinds = kinds, subject = subject, keep = {} }
    if #rounds == 0 and subject then self:Say("[Weighted Roll] " .. SubjectTitle(subject)) end

    local earlyNames = {}
    for name in pairs(early) do earlyNames[#earlyNames + 1] = name end
    table.sort(earlyNames)
    if #earlyNames > 0 then
        local items = {}
        for i, name in ipairs(earlyNames) do items[i] = Short(name) .. " " .. early[name].roll end
        self:SayList("[Weighted Roll] Already rolled, counting it:", items)
    end

    local manual = {}
    if not IsInGroup() then
        if not early[Me()] then self:DoRoll(id, Me()) end
    else
        -- Only tie-breaks name who rolls; an empty list means everyone.
        local only = ""
        if #rounds > 0 then
            local names = {}
            for name in pairs(roster) do names[#names + 1] = name end
            only = table.concat(names, ",")
        end
        -- Send everyone's weights, then the request itself. Addon messages to
        -- the group arrive in order, so PEN always lands before REQ.
        -- Always the whole group's weights, even for a tie-break, since every
        -- receiver adopts this list as the group's weights.
        -- Our own copy of REQ comes back to us and makes us roll too.
        -- The last field names players who already rolled, so their addons
        -- don't roll again. It's cut short rather than overflow the message;
        -- anyone left off just gets the popup, and their answer is ignored.
        -- (Older versions ignore the field and roll anyway, which is harmless.)
        -- The field after it is how long the Greed / Pass popup stays up; a bit
        -- shorter than the round, so a late click still reaches us in time.
        -- Skip entries are "Name=87": early rollers with the addon get the
        -- popup to say Need, Greed or Pass for that kept roll.
        local skip = ""
        for _, name in ipairs(earlyNames) do
            local piece = (skip == "" and "" or ",") .. name .. "=" .. early[name].roll
            if #only + #skip + #piece > 196 then break end
            skip = skip .. piece
        end
        -- The subject goes in its own message just before REQ, since an item
        -- link doesn't fit next to the name lists.
        local sent = SendWeights("PEN", id, (GetRoster()))
            and (#rounds > 0 or not subject
                or Send("SUB\t" .. id .. "\t" .. subject.kind .. "\t" .. (subject.value or "")))
            and Send("REQ\t" .. id .. "\t" .. ROLL_MAX .. "\t" .. PROTO .. "\t" .. only .. "\t" .. skip
                .. "\t" .. self:PopupSeconds())
        if sent then
            for _, name in ipairs(self:WithoutAddon(roster)) do
                if not early[name] then manual[#manual + 1] = name end
            end
            for _, name in ipairs(earlyNames) do
                if name == Me() or self.hasAddon[name] then self.session.keep[name] = true end
            end
        else
            -- Fall back to reading everyone's /roll from chat. No REQ went
            -- out, so no RES will come to say Need or Greed: don't wait for one.
            self.session.noRes = true
            Print("|cffff8000Couldn't reach the other addons. Everyone will need to /roll.|r")
            for name in pairs(roster) do
                if name ~= Me() and not early[name] then manual[#manual + 1] = name end
            end
            table.sort(manual)
            if roster[Me()] and not early[Me()] then
                if #rounds == 0 then
                    self:ShowGreedPopup(id, Me(), self:PopupSeconds())
                else
                    self:DoRoll(id, Me())
                end
            end
        end
    end

    -- Everyone already rolled (and nobody has to confirm a kept roll): no need to wait.
    local waiting = next(self.session.keep) ~= nil
    for name in pairs(roster) do
        if not early[name] then waiting = true end
    end
    if not waiting then
        C_Timer.After(0, function() WR:Finish(id) end)
        return true
    end

    local seconds = (#manual > 0) and math.max(DB.timeout, DB.wait) or DB.timeout
    if #manual > 0 then
        local names = {}
        for i, name in ipairs(manual) do names[i] = Short(name) end
        self:SayList(string.format("[Weighted Roll] %s! Type /roll now (%ds):",
            #rounds > 0 and "Tie-break" or "Rolling", seconds), names)
    end

    C_Timer.After(seconds, function() WR:Finish(id) end)
    return true
end

-- Plain /rolls group members made in the last EARLY_ROLL_SECONDS, as round
-- results. Only a player's first roll in that window counts.
function WR:TakeEarlyRolls(roster)
    local early, now = {}, GetServerTime()
    for _, e in ipairs(self.rollLog) do -- oldest first
        if roster[e.name] and not early[e.name] and now - e.time <= EARLY_ROLL_SECONDS then
            local penalty = PenaltyFor(e.name)
            early[e.name] = { roll = e.roll, penalty = penalty, score = e.roll - penalty, kind = "G" }
        end
    end
    return early
end

-- Remembers a plain /roll made outside any round, dropping ones too old to use.
function WR:LogRoll(name, roll)
    local now, log = GetServerTime(), self.rollLog
    while log[1] and now - log[1].time > EARLY_ROLL_SECONDS do table.remove(log, 1) end
    log[#log + 1] = { name = name, roll = roll, time = now }
end

-- Seconds the Greed / Pass popup stays up: a little under the round, so a
-- click right at the end still reaches the clicker in time.
function WR:PopupSeconds()
    return math.max(DB.timeout - 2, 3)
end

-- Only a player's first roll in a round counts, and none after they passed.
-- Ends the round early once everyone has rolled or passed.
-- `kind` is "N" (Need) or "G" (Greed, the default). In a tie-break the kind
-- each player had in the first round is kept. `provisional` marks a roll read
-- from chat for an addon user whose RES (which says Need or Greed) hasn't
-- arrived yet; the round waits for it, and it stays Greed if it never comes.
function WR:RecordResult(id, name, roll, kind, provisional)
    local s = self.session
    if not s or s.id ~= id or not roll or not s.roster[name] or s.results[name] or s.passed[name] then return end
    if s.kinds then kind, provisional = s.kinds[name], nil end
    local penalty = PenaltyFor(name)
    s.results[name] = { roll = roll, penalty = penalty, score = roll - penalty, kind = kind or "G",
                        provisional = provisional or nil }
    self:CheckDone(id)
end

-- Sets how an already recorded roll counts (Need or Greed).
function WR:SetKind(id, name, kind)
    local s = self.session
    local r = s and s.id == id and s.results[name]
    if not r then return end
    if not s.kinds and (kind == "N" or kind == "G") then r.kind = kind end
    r.provisional = nil
    self:CheckDone(id)
end

-- `name` clicked Pass (or let the popup run out) and sits this round out.
-- Passing on a kept early roll withdraws it.
function WR:RecordPass(id, name)
    local s = self.session
    if not s or s.id ~= id or not s.roster[name] or s.passed[name] then return end
    if s.results[name] then
        if not s.keep[name] then return end
        s.results[name], s.keep[name] = nil, nil
    end
    s.passed[name] = true
    self:CheckDone(id)
end

-- An early roller says Need or Greed for the roll they kept.
function WR:ConfirmKept(id, name, kind)
    local s = self.session
    if not s or s.id ~= id or not s.keep[name] then return end
    s.keep[name] = nil
    self:SetKind(id, name, kind)
end

function WR:CheckDone(id)
    local s = self.session
    if not s or s.id ~= id then return end
    if s.keep and next(s.keep) then return end
    for n in pairs(s.roster) do
        local r = s.results[n]
        if (not r and not s.passed[n]) or (r and r.provisional) then return end
    end
    self:Finish(id)
end

-- If every group member is down at least N levels, take N levels off everyone.
-- Returns N (0 when nothing changed). `wins` defaults to the real weights.
function WR:Normalize(roster, wins)
    wins = wins or DB.wins
    local min
    for name in pairs(roster) do
        local w = wins[name] or 0
        if not min or w < min then min = w end
    end
    if not min or min <= 0 then return 0 end
    for name in pairs(roster) do
        local w = wins[name] - min
        wins[name] = (w > 0) and w or nil
    end
    return min
end

local function PenaltyText(penalty)
    return (penalty and penalty > 0) and ("-" .. penalty) or nil
end

-- A finished round of session `s`: its results best first, plus who never
-- rolled and who passed.
local function BuildRound(s)
    local list = {}
    for name, r in pairs(s.results) do
        list[#list + 1] = { name = name, roll = r.roll, penalty = r.penalty, score = r.score, kind = r.kind or "G" }
    end
    -- Need rolls rank above every Greed roll, so list[1] is always the winner.
    table.sort(list, function(a, b)
        if a.kind ~= b.kind then return a.kind == "N" end
        if a.score ~= b.score then return a.score > b.score end
        if a.roll ~= b.roll then return a.roll > b.roll end
        return a.name < b.name
    end)

    local missing, passed = {}, {}
    for name in pairs(s.roster) do
        if s.passed[name] then
            passed[#passed + 1] = name
        elseif not s.results[name] then
            missing[#missing + 1] = name
        end
    end
    table.sort(missing)
    table.sort(passed)
    local need = list[1] ~= nil and list[1].kind == "N"
    return { list = list, missing = missing, passed = passed, need = need }
end

function WR:Finish(id)
    local s = self.session
    if not s or s.id ~= id then return end
    self.session = nil
    self:HideGreedPopup(id)

    local round = BuildRound(s)
    local list = round.list
    local rounds = s.rounds
    rounds[#rounds + 1] = round

    -- Tie for the highest score: automatically re-roll just those players.
    -- (Ties lower down don't matter, and Greed rolls can't tie a Need roll.)
    if list[2] and list[2].kind == list[1].kind and list[2].score == list[1].score then
        local tied, names, kinds = {}, {}, {}
        for _, r in ipairs(list) do
            if r.kind == list[1].kind and r.score == list[1].score then
                tied[r.name] = true
                kinds[r.name] = r.kind
                names[#names + 1] = Short(r.name)
            end
        end
        rounds[#rounds].tied = names
        if #rounds <= MAX_TIEBREAKS then
            self:Say(string.format("[Weighted Roll] %s tied with %d. Re-rolling them...",
                table.concat(names, " and "), list[1].score))
            if self:StartRound(tied, rounds, kinds, s.subject) then return end
        end
    end

    -- The round is over: tell the other addons they can log /rolls again.
    self.roundUntil = 0
    if IsInGroup() then Send("END\t" .. id) end

    local winner = list[1]
    if rounds[#rounds].tied then winner = nil end -- too many ties in a row, or the re-roll failed to send
    local leveled, undo = 0, nil
    if winner then
        DB.wins[winner.name] = (DB.wins[winner.name] or 0) + 1
        local roster = IsInGroup() and GetRoster() or { [Me()] = true }
        leveled = self:Normalize(roster)
        -- Push the new weights to everyone so any member can start the next roll.
        if IsInGroup() then SendWeights("STA", id, roster) end
        -- What Undo has to reverse: the win, and the shared level if one came off.
        local names = {}
        for name in pairs(roster) do names[#names + 1] = name end
        undo = { winner = winner.name, leveled = leveled, roster = names }
    end

    self.last = { rounds = rounds, winner = winner, leveled = leveled, subject = s.subject, undo = undo }
    self:Announce()
    self:ShowResults()
end

-- Undo the last roll this client started: gives back the shared level if one
-- came off (to members still in the group), then takes the win away. Undoing
-- the change instead of restoring old weights keeps anything that happened
-- since, like a loot win. Only the latest roll in the group, and only once.
function WR:UndoLast()
    local last = self.last
    local undo = last and last.undo
    if not undo then return end
    local roster = IsInGroup() and GetRoster() or { [Me()] = true }
    if undo.leveled > 0 then
        for _, name in ipairs(undo.roster) do
            if roster[name] then DB.wins[name] = (DB.wins[name] or 0) + undo.leveled end
        end
    end
    if roster[undo.winner] then
        local w = (DB.wins[undo.winner] or 0) - 1
        DB.wins[undo.winner] = (w > 0) and w or nil
    end
    last.undo, last.undone = nil, true
    if IsInGroup() then
        SendWeights("STA", string.format("%d%03d", GetServerTime(), math.random(0, 999)), roster)
    end
    self:Say(string.format("[Weighted Roll] %s undid the last roll (%s, won by %s).", Short(Me()),
        SubjectLabel(last.subject) or "the roll", Short(undo.winner)))
    self:RefreshResults()
end

-- A newer roll started (ours or someone else's): the last one can't be undone anymore.
function WR:ClearUndo()
    if self.last and self.last.undo then
        self.last.undo = nil
        self:RefreshResults()
    end
end

function WR:ResetWeights(silent)
    wipe(DB.wins)
    if not silent then
        Send("RST")
        Print("Weights reset. Nobody has a penalty.")
    end
    self:RefreshResults()
end

-- Posts to party/raid chat, or just your chat window when solo. While the
-- simulator has `sayTo` set, lines go to it instead and nothing is sent.
function WR:Say(msg)
    if self.sayTo then return self.sayTo(msg) end
    local channel = GroupChannel()
    if channel then SendChatMessage(msg, channel) else Print(msg) end
end

-- Posts the winner line wrapped in star icons (recolored for addon users).
function WR:SayWinner(text)
    if self.sayTo then
        self.sayTo(WIN_TAG .. " " .. WIN_COLOR .. text .. "|r")
    elseif GroupChannel() then
        self:Say(WIN_ICON .. " [Weighted Roll] " .. text .. " " .. WIN_ICON)
    else
        DEFAULT_CHAT_FRAME:AddMessage(WIN_TAG .. " " .. WIN_COLOR .. text .. "|r")
    end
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

-- "Bob [67 (87-20)]", or just "Bob [87]" with no penalty; for group chat.
local function ChatRollText(r)
    local pt = PenaltyText(r.penalty)
    return Short(r.name) .. " [" .. r.score .. (pt and (" (" .. r.roll .. pt .. ")") or "")
        .. (r.kind == "N" and " Need" or "") .. "]"
end

function WR:Announce(last)
    last = last or self.last
    if not last then return end
    local rounds, w = last.rounds, last.winner

    if w then
        local pt = PenaltyText(w.penalty)
        local function winnerText(label)
            return string.format("%s wins%s%s (%s) with %d%s!", Short(w.name),
                #rounds > 1 and " the tie-break" or "",
                label and ((#rounds > 1 and " for " or " ") .. label) or "",
                w.kind == "N" and "Need" or "Greed", w.score,
                pt and string.format(" (rolled %d, %s)", w.roll, pt) or "")
        end
        local label = SubjectLabel(last.subject)
        local text = winnerText(label)
        -- Chat lines stop at 255 bytes and a cut item link is rejected, so a
        -- long link becomes the plain "[Item Name]".
        if #text > WINNER_TEXT_MAX and last.subject and last.subject.kind == "item" and label then
            text = winnerText("[" .. (label:match("|h%[(.-)%]|h") or "item") .. "]")
        end
        self:SayWinner(text)
    elseif #rounds[1].list == 0 then
        local first = rounds[1]
        if #first.missing == 0 and #(first.passed or {}) > 0 then
            self:Say("[Weighted Roll] Everyone passed.")
        else
            self:Say("[Weighted Roll] Nobody rolled.")
        end
    else
        self:Say("[Weighted Roll] Still tied after " .. (#rounds - 1) .. " re-rolls. No winner.")
    end

    for i, round in ipairs(rounds) do
        local items = {}
        for _, r in ipairs(round.list) do items[#items + 1] = ChatRollText(r) end
        if #items > 0 then self:SayList(i == 1 and "Rolls:" or ("Tie-break " .. (i - 1) .. ":"), items) end
    end

    local first = rounds[1]
    if #first.missing > 0 then
        local names = {}
        for i, n in ipairs(first.missing) do names[i] = Short(n) end
        self:SayList("No roll:", names)
    end
    if first.passed and #first.passed > 0 then
        local names = {}
        for i, n in ipairs(first.passed) do names[i] = Short(n) end
        self:SayList("Passed:", names)
    end
end

---------------------------------------------------------------------------
-- Every client: answer requests with a real /roll
---------------------------------------------------------------------------

-- Is `name` in a comma-separated list?
local function ListHas(list, name)
    for n in list:gmatch("[^,]+") do
        if n == name then return true end
    end
    return false
end

-- `kind`: "N" for Need, "G" for Greed (the default).
function WR:DoRoll(id, initiator, kind)
    self.pending = { id = id, initiator = initiator, kind = kind or "G", expires = GetTime() + PENDING_TTL }
    RandomRoll(1, ROLL_MAX)
end

---------------------------------------------------------------------------
-- Window styling: a dark panel with a gold edge and a title bar (dice icon,
-- title, close button, gold rule underneath). The Greed / Pass popup copies
-- the game's loot roll frame instead.
---------------------------------------------------------------------------

local WHITE = "Interface\\Buttons\\WHITE8X8"
local GOLD = { 1, 0.82, 0 }
local HEADER_HEIGHT = 26

local function SkinWindow(f, titleText, titleFont)
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = WHITE,
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = false, edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        f:SetBackdropColor(0.04, 0.04, 0.06, 0.94)
        f:SetBackdropBorderColor(0.75, 0.62, 0.28, 1)
    end

    local header = f:CreateTexture(nil, "BACKGROUND", nil, 1)
    header:SetTexture(WHITE)
    header:SetVertexColor(0.16, 0.13, 0.06, 0.9)
    header:SetPoint("TOPLEFT", 4, -4)
    header:SetPoint("TOPRIGHT", -4, -4)
    header:SetHeight(HEADER_HEIGHT)

    local rule = f:CreateTexture(nil, "BORDER")
    rule:SetTexture(WHITE)
    rule:SetVertexColor(GOLD[1], GOLD[2], GOLD[3], 0.55)
    rule:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, 0)
    rule:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, 0)
    rule:SetHeight(1)

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("LEFT", header, "LEFT", 6, 0)
    icon:SetTexture("Interface\\Buttons\\UI-GroupLoot-Dice-Up")

    local title = f:CreateFontString(nil, "OVERLAY", titleFont or "GameFontNormal")
    title:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    title:SetText(titleText)

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetSize(26, 26)
    close:SetPoint("RIGHT", header, "RIGHT", 2, 0)
    return title, close
end

local function CreateButton(parent, text, width, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

---------------------------------------------------------------------------
-- Greed / Pass popup: a roll request asks before rolling. Greed does the
-- /roll; Pass, or letting the timer run out, tells the clicker we sit it out.
-- Tie-breaks skip it, since the tied players already chose Greed.
---------------------------------------------------------------------------

-- Copies the game's own loot roll frame (WoW Forever's MKBGroupLootFrameTemplate):
-- loot toast background and border, the item icon with its border, the name,
-- the timer bar along the bottom, and the buttons where the game puts them.
-- Need isn't shown; Greed sits under its spot and Pass to the right of Greed.
local function AddTooltip(b, label, tip)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(label)
        GameTooltip:AddLine(tip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function HasAtlas(atlas)
    return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) ~= nil
end

-- A loot roll button with the game's lootroll-toast-icon-<kind> art, or the
-- older UI-GroupLoot-<file> textures on clients that don't have the atlas.
local function LootRollButton(parent, kind, file)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(32, 32)
    local atlas = "lootroll-toast-icon-" .. kind
    if b.SetNormalAtlas and HasAtlas(atlas .. "-up") then
        b:SetNormalAtlas(atlas .. "-up")
        b:SetPushedAtlas(atlas .. "-down")
        b:SetHighlightAtlas(atlas .. "-highlight", "ADD")
    else
        b:SetNormalTexture("Interface\\Buttons\\UI-GroupLoot-" .. file .. "-Up")
        b:SetPushedTexture("Interface\\Buttons\\UI-GroupLoot-" .. file .. "-Down")
        b:SetHighlightTexture("Interface\\Buttons\\UI-GroupLoot-" .. file .. "-Highlight", "ADD")
    end
    return b
end

local DICE_ICON = "Interface\\Icons\\INV_Misc_Dice_01"
local CHEST_ICON = "Interface\\Icons\\INV_Box_02"
local GetItemInfoCompat = (C_Item and C_Item.GetItemInfo) or GetItemInfo

-- Title, icon and second line for the popup's subject. An item the client
-- hasn't seen yet shows its bracket text until its info arrives.
function WR:FillPopupSubject(f, fromLoad)
    local subject = f.subject
    local title, icon, color = "Weighted Roll", DICE_ICON, nil
    if subject and subject.kind == "item" and subject.value then
        local link = subject.value
        local name, _, quality, _, _, _, _, _, _, tex = GetItemInfoCompat(link)
        if name then
            color = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
            title = color and (color.hex .. name .. "|r") or name
            icon = tex or DICE_ICON
        else
            title = link:match("|h%[(.-)%]|h") or link
            if not fromLoad and Item and Item.CreateFromItemLink then
                Item:CreateFromItemLink(link):ContinueOnItemLoad(function()
                    if f.subject == subject then WR:FillPopupSubject(f, true) end
                end)
            end
        end
    elseif subject and subject.kind == "chest" then
        title, icon = "Rolling for Chest", CHEST_ICON
    elseif subject and subject.kind == "text" then
        title = "Rolling on " .. (subject.value or "?")
    end
    f.title:SetText(title)
    f.icon:SetTexture(icon)
    if f.iconBorder then
        if color then f.iconBorder:SetVertexColor(color.r, color.g, color.b) else f.iconBorder:SetVertexColor(1, 1, 1) end
    end
    if f.sim then
        f.from:SetText("Simulated roll")
    elseif f.kept then
        f.from:SetText("Your roll: " .. (type(f.kept) == "number" and f.kept or "?") .. " (kept)")
    else
        f.from:SetText("from " .. Short(f.initiator))
    end
end

function WR:CreateGreedPopup()
    local f = CreateFrame("Frame", "WeightedRollGreedFrame", UIParent)
    f:SetSize(277, 67)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetClampedToScreen(true)
    if f.SetDontSavePosition then f:SetDontSavePosition(true) end
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relPoint, x, y = self:GetPoint(1)
        DB.greedPos = { point, relPoint, x, y }
    end)
    f:ClearAllPoints()
    local pos = DB.greedPos
    if pos then
        f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        f:SetPoint("BOTTOM", UIParent, "BOTTOM", 0, 300)
    end

    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\LootFrame\\LootToast")
    bg:SetTexCoord(0.28222656, 0.55273438, 0.30859375, 0.57031250)
    bg:SetAllPoints()

    local border = f:CreateTexture(nil, "BORDER")
    border:SetTexture("Interface\\LootFrame\\LootToast")
    border:SetTexCoord(0.00097656, 0.28027344, 0.43750000, 0.73437500)
    border:SetSize(286, 76)
    border:SetPoint("CENTER")

    -- What it's for on top ("Rolling for Chest", the item name), who started
    -- it underneath ("from Alice", or "Your roll: 87 (kept)").
    local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    title:SetSize(125, 16)
    title:SetPoint("TOPLEFT", bg, "TOPLEFT", 60, -14)
    title:SetJustifyH("LEFT")
    title:SetWordWrap(false)
    f.title = title

    local from = f:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    from:SetSize(125, 12)
    from:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -1)
    from:SetJustifyH("LEFT")
    from:SetWordWrap(false)
    f.from = from

    local iconFrame = CreateFrame("Button", nil, f)
    iconFrame:SetSize(34, 34)
    iconFrame:SetPoint("TOPLEFT", bg, "TOPLEFT", 10, -11)
    local icon = iconFrame:CreateTexture(nil, "ARTWORK")
    icon:SetSize(34, 34)
    icon:SetPoint("TOPLEFT")
    icon:SetTexture(DICE_ICON)
    f.icon = icon
    if HasAtlas("loottoast-itemborder-gold") then
        -- Tinted to the item's quality color for item rolls.
        local iconBorder = iconFrame:CreateTexture(nil, "OVERLAY")
        iconBorder:SetAtlas("loottoast-itemborder-gold")
        iconBorder:SetDesaturated(true)
        iconBorder:SetSize(42, 42)
        iconBorder:SetPoint("CENTER", 0, -2)
        f.iconBorder = iconBorder
    end
    iconFrame:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local subject = f.subject
        if subject and subject.kind == "item" and subject.value then
            GameTooltip:SetHyperlink(subject.value)
        else
            GameTooltip:SetText("Weighted Roll")
            GameTooltip:AddLine("Need and Greed roll 1-" .. ROLL_MAX .. "; Need rolls beat Greed rolls, "
                .. "and past wins lower your score. Pass sits it out.", 1, 1, 1, true)
        end
        GameTooltip:Show()
    end)
    iconFrame:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local bar = CreateFrame("StatusBar", nil, f)
    bar:SetSize(190, 8)
    bar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 3, 2)
    bar:SetStatusBarTexture("Interface\\PaperDollInfoFrame\\UI-Character-Skills-Bar")
    bar:SetStatusBarColor(1, 1, 0)
    local barBg = bar:CreateTexture(nil, "BACKGROUND")
    barBg:SetAllPoints()
    barBg:SetColorTexture(0, 0, 0)
    f.bar = bar

    local buttons = CreateFrame("Frame", nil, f)
    buttons:SetPoint("LEFT", title, "RIGHT", 3, 0)
    buttons:SetPoint("TOP", f, "TOP")
    buttons:SetPoint("BOTTOMRIGHT", bg, "BOTTOMRIGHT")
    local need = LootRollButton(buttons, "need", "Dice")
    need:SetPoint("TOPLEFT", buttons, "TOPLEFT", 14, -7)
    AddTooltip(need, "Need", "Roll for it as Need. Need rolls beat Greed rolls.")
    need:SetScript("OnClick", function() WR:AnswerPopup("N") end)

    local greed = LootRollButton(buttons, "greed", "Coin")
    greed:SetPoint("TOP", need, "BOTTOM", 0, 5)
    AddTooltip(greed, "Greed", "Roll for it as Greed.")
    greed:SetScript("OnClick", function() WR:AnswerPopup("G") end)

    local pass = LootRollButton(buttons, "pass", "Pass")
    pass:SetPoint("LEFT", greed, "RIGHT", 6, 2)
    AddTooltip(pass, "Pass", "Sit this roll out. Not answering in time counts as passing too, "
        .. "except for a roll you already made, which then counts as Greed.")
    pass:SetScript("OnClick", function() WR:AnswerPopup(nil) end)

    f:SetScript("OnUpdate", function(self)
        local left = self.expires - GetTime()
        if left <= 0 then
            WR:AnswerPopup(nil, true)
        else
            self.bar:SetValue(left)
        end
    end)
    f:Hide()
    self.greedPopup = f
    return f
end

-- Opens the popup for request `id` from `initiator`, replacing any open one
-- (only one round runs at a time, so an open one is already over).
-- `sim` marks a popup opened by the simulator; its answer stays in the simulator.
function WR:ShowGreedPopup(id, initiator, seconds, sim, subject, keptRoll)
    local f = self.greedPopup or self:CreateGreedPopup()
    f.id, f.initiator, f.sim = id, initiator, sim
    f.subject, f.kept = subject, keptRoll
    f.expires = GetTime() + seconds
    self:FillPopupSubject(f)
    f.bar:SetMinMaxValues(0, seconds)
    f.bar:SetValue(seconds)
    -- Above the simulator window when it's the simulator's.
    f:SetFrameStrata(sim and "FULLSCREEN_DIALOG" or "DIALOG")
    f:Show()
    f:Raise()
    f.bar:SetFrameLevel(math.max(f:GetFrameLevel() - 1, 0)) -- under the border, as in the game's frame
end

-- `choice`: "N" (Need) or "G" (Greed) rolls; nil is Pass, which tells the
-- clicker (or records it, if we're the clicker). For a roll we kept from
-- just before the click, Need or Greed only says how it counts, Pass
-- withdraws it, and running out of time keeps it as Greed.
function WR:AnswerPopup(choice, timedOut)
    local f = self.greedPopup
    if not f or not f:IsShown() then return end
    f:Hide()
    local id, initiator, kept = f.id, f.initiator, f.kept
    if f.sim then
        self:SimAnswerMine(id, choice, timedOut, kept)
    elseif kept and (choice or timedOut) then
        choice = choice or "G"
        if initiator == Me() then self:ConfirmKept(id, Me(), choice) else Send("KND\t" .. id .. "\t" .. choice) end
    elseif choice and not kept then
        self:DoRoll(id, initiator, choice)
    elseif initiator == Me() then
        self:RecordPass(id, Me())
    else
        Send("PAS\t" .. id)
    end
end

-- Closes the popup without answering; `id` nil closes it whatever it's for.
function WR:HideGreedPopup(id)
    local f = self.greedPopup
    if f and f:IsShown() and (not id or f.id == id) then f:Hide() end
end

function WR:OnAddonMessage(prefix, msg, channel, sender)
    if prefix ~= PREFIX or IsSecret(msg) or IsSecret(sender) then return end
    if channel ~= "PARTY" and channel ~= "RAID" and channel ~= "INSTANCE_CHAT" then return end
    sender = FullName(sender)
    if not GetRoster()[sender] then return end -- only listen to our own group
    local cmd, a, b, c, d, e = strsplit("\t", msg)
    -- Only a member whose addon proved it's on our version gets the popup
    -- instead of being asked to /roll. Older versions would drop our requests.
    if cmd == "PAS" then self.hasAddon[sender] = true end

    if cmd == "PEN" and a then
        local t = self.incoming[a] or {}
        self.incoming[a] = t
        ParseWeights(c, t)

    elseif cmd == "REQ" and a then
        if c ~= PROTO then
            self.hasAddon[sender] = nil
            if not self.protoWarned[sender] then
                self.protoWarned[sender] = true
                Print("|cffff8000" .. Short(sender) .. " has a different version of Weighted Roll. "
                    .. "Rolls they start are ignored; everyone should update.|r")
            end
            if sender ~= Me() and not self.answered[a] then
                self.answered[a] = true
                Print("|cffff8000" .. Short(sender) .. " started a roll. Type /roll yourself if you want in.|r")
            end
            return
        end
        self.hasAddon[sender] = true
        local pens = self.incoming[a] or {}
        self.incoming[a] = nil
        local subject = self.subjects[a]
        self.subjects[a] = nil
        -- Someone else's round: rolls from now until it ends belong to it, and
        -- rolls from before it can't be used by a later click.
        if sender ~= Me() then
            self.roundUntil = GetServerTime() + ROUND_GUARD
            wipe(self.rollLog)
            self:ClearUndo()
        end
        if self.answered[a] then return end
        self.answered[a] = true
        self:HideGreedPopup() -- a popup still open belongs to an earlier round
        -- The initiator's list is the group's weights; adopt it so everyone matches.
        if sender ~= Me() then AdoptWeights(pens) end
        -- Tie-break requests list who should roll; everyone else sits it out.
        -- The last field lists players who already rolled just before the click.
        local only, skip, seconds = select(5, strsplit("\t", msg))
        if only and only ~= "" and not ListHas(only, Me()) then return end
        -- Skip entries are "Name=87": we rolled just before the click, so the
        -- popup asks how that kept roll counts instead of rolling again.
        local kept
        for entry in (skip or ""):gmatch("[^,]+") do
            local n, r = entry:match("^(.-)=(%d+)$")
            if (n or entry) == Me() then kept = tonumber(r) or true end
        end
        if only and only ~= "" then
            self:DoRoll(a, sender) -- tie-break: they already chose; the clicker keeps their kind
        else
            self:ShowGreedPopup(a, sender, tonumber(seconds) or 28, nil, subject, kept)
        end

    elseif cmd == "SUB" and a and SUBJECT_KINDS[b] then
        self.subjects[a] = { kind = b, value = (c and c ~= "") and c or nil }

    elseif cmd == "KND" and a then
        self:ConfirmKept(a, sender, b)

    elseif cmd == "HEY" and a and sender ~= Me() then
        -- Someone just joined. Older versions send no PROTO here.
        self.hasAddon[sender] = (b == PROTO) or nil
        -- One member answers with the group's weights; a random delay keeps
        -- everyone from answering at once. Everyone says which version they're on.
        C_Timer.After(math.random() * 2, function()
            Send("VER\t" .. PROTO)
            if WR.syncAnswered[a] then return end
            WR.syncAnswered[a] = true
            SendWeights("STA", a, (GetRoster()))
        end)

    elseif cmd == "VER" and a and sender ~= Me() then
        self.hasAddon[sender] = (a == PROTO) or nil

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
            -- Usually the /roll already showed in chat; then this only says
            -- whether it was Need or Greed.
            local s = self.session
            local r = s and s.id == a and s.results[sender]
            if r then
                if r.roll == tonumber(b) then self:SetKind(a, sender, e) end
            else
                self:RecordResult(a, sender, tonumber(b), (e == "N") and "N" or "G")
            end
        end

    elseif cmd == "PAS" and a then
        self:RecordPass(a, sender)


    elseif cmd == "END" then
        -- That round is over; start logging /rolls again.
        self.roundUntil = 0
        if a then self:HideGreedPopup(a) end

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

    -- We started this roll: count any group member's /roll, addon or not.
    -- Our own roll counts as the button we pressed. Another addon user's
    -- counts as Greed until their RES says which button they pressed.
    local s = self.session
    if s and s.roster[name] and not s.results[name] then
        if lo == 1 and hi == ROLL_MAX then
            local p = self.pending
            if name == Me() then
                self:RecordResult(s.id, name, roll, (p and p.id == s.id) and p.kind or nil)
            else
                self:RecordResult(s.id, name, roll, nil, (self.hasAddon[name] and not s.noRes) or nil)
            end
        elseif not s.warned[name] then
            s.warned[name] = true
            self:Say(string.format("[Weighted Roll] %s, that roll doesn't count. Use a plain /roll (1-%d).",
                Short(name), ROLL_MAX))
        end
    end

    -- Nobody's round is running: remember it in case Roll is clicked soon.
    if not s and lo == 1 and hi == ROLL_MAX and GetServerTime() > self.roundUntil then
        self:LogRoll(name, roll)
    end

    -- Our own roll answering someone else's request: report it to them.
    local p = self.pending
    if p and GetTime() > p.expires then
        self.pending, p = nil, nil
    end
    if p and name == Me() and lo == 1 and hi == ROLL_MAX then
        self.pending = nil
        if p.initiator ~= Me() then
            Send("RES\t" .. p.id .. "\t" .. roll .. "\t" .. lo .. "\t" .. hi .. "\t" .. (p.kind or "G"))
        end
    elseif name == Me() and lo == 1 and hi == ROLL_MAX then
        -- We typed /roll instead of clicking: that answers an open popup as
        -- Greed (a kept-roll popup still waits for its own answer).
        local f = self.greedPopup
        if f and f:IsShown() and not f.sim and not f.kept then
            f:Hide()
            if f.initiator ~= Me() then
                Send("RES\t" .. f.id .. "\t" .. roll .. "\t" .. lo .. "\t" .. hi .. "\tG")
            end
        end
    end
end

---------------------------------------------------------------------------
-- The game's own Need / Greed loot rolls
-- The server rolls and picks the winner; an addon can't change that. Every
-- client with the addon reads the "won" line from loot chat and gives the
-- winner a win, the same as winning a weighted roll, whichever button
-- (Need, Greed, Disenchant, Transmog) they pressed. Nothing is sent to the
-- group: each client counts on its own, and the weights the clicker sends
-- with the next weighted roll bring anyone who missed one back in line.
---------------------------------------------------------------------------

local LOOT_KIND_LABEL = { need = "Need", greed = "Greed", disenchant = "Disenchant", transmog = "Transmog" }

-- { global string name, roll kind, is it about you, fallback text }.
-- "You" lines come first, and the typed lines before the plain ones, since
-- the plain patterns would match those lines too.
local LOOT_WON_STRINGS = {
    { "LOOT_ROLL_YOU_WON_NO_SPAM_NEED", "need", true },
    { "LOOT_ROLL_YOU_WON_NO_SPAM_GREED", "greed", true },
    { "LOOT_ROLL_YOU_WON_NO_SPAM_DE", "disenchant", true },
    { "LOOT_ROLL_YOU_WON_NO_SPAM_TRANSMOG", "transmog", true },
    { "LOOT_ROLL_YOU_WON", nil, true, "You won: %s" },
    { "LOOT_ROLL_WON_NO_SPAM_NEED", "need" },
    { "LOOT_ROLL_WON_NO_SPAM_GREED", "greed" },
    { "LOOT_ROLL_WON_NO_SPAM_DE", "disenchant" },
    { "LOOT_ROLL_WON_NO_SPAM_TRANSMOG", "transmog" },
    { "LOOT_ROLL_WON", nil, false, "%s won: %s" },
}

local function CompileLootStrings(list)
    local out = {}
    for _, e in ipairs(list) do
        local fmt = _G[e[1]]
        if type(fmt) ~= "string" or fmt == "" then fmt = e[4] end
        if fmt then
            local pattern, kinds = BuildPattern(fmt)
            out[#out + 1] = { pattern = pattern, kinds = kinds, kind = e[2], self = e[3] }
        end
    end
    return out
end

local LOOT_WON
local function BuildLootPatterns()
    LOOT_WON = CompileLootStrings(LOOT_WON_STRINGS)
end

-- A player name as loot chat writes it, minus any color or player link.
local function CleanName(s)
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    s = s:gsub("|H.-|h(.-)|h", "%1")
    s = s:match("^%[(.*)%]$") or s
    return FullName(s)
end

-- Returns name, item link and the entry's roll kind for the first matching
-- line in `list`, or nil.
local function MatchLoot(list, msg)
    for _, e in ipairs(list) do
        local caps = { msg:match(e.pattern) }
        if caps[1] then
            local strings = {}
            for i, kind in ipairs(e.kinds) do
                if kind == "s" then strings[#strings + 1] = caps[i] end
            end
            -- The item is the string that's an item link; the other is the player.
            local name, item
            for _, v in ipairs(strings) do
                if not item and v:find("|H", 1, true) and not v:find("|Hplayer:", 1, true) then
                    item = v
                elseif not name then
                    name = v
                end
            end
            if e.self then
                item = item or name
                name = Me()
            else
                name = name and CleanName(name)
            end
            if name and item then return name, item, e.kind end
        end
    end
end

function WR:OnLootMessage(msg)
    if IsSecret(msg) or not LOOT_WON or not IsInGroup() then return end

    local name, item, kind = MatchLoot(LOOT_WON, msg)
    if not name then return end
    -- If a typed line was matched by a plain pattern, the " (Greed - 55)" tail
    -- ends up on the item; move it to the label instead.
    local tail = item:match("%s*|c%x+%((%a+) %- %d+%)|r$")
    if tail then
        item = item:gsub("%s*|c%x+%(%a+ %- %d+%)|r$", "")
        kind = kind or tail:lower()
    end
    local roster = GetRoster()
    if not roster[name] then return end

    DB.wins[name] = (DB.wins[name] or 0) + 1
    local leveled = self:Normalize(roster)
    self.lastLoot = { name = name, item = item, kind = kind }

    Print(string.format("%s won %s (%s roll). Penalty for the next roll: %s.", Short(name), item,
        LOOT_KIND_LABEL[kind] or "loot", PenaltyText(PenaltyFor(name)) or "none"))
    if leveled > 0 then
        Print(string.format("Everyone was down at least -%d, so it was removed from everyone.", leveled * DB.step))
    end
    self:RefreshResults()
end

---------------------------------------------------------------------------
-- Results window
---------------------------------------------------------------------------

function WR:CreateResultsFrame()
    local f = CreateFrame("Frame", "WeightedRollFrame", UIParent, BACKDROP_TEMPLATE)
    f:SetSize(320, 368)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function() WR:SaveResultsPosition() end)
    f:SetClampedToScreen(true)
    -- The position lives in WeightedRollDB, not the client's layout cache.
    if f.SetDontSavePosition then f:SetDontSavePosition(true) end
    self.frame = f
    self:ApplyResultsPosition()
    SkinWindow(f, "Weighted Roll")
    tinsert(UISpecialFrames, "WeightedRollFrame") -- Escape closes it

    local scroll = CreateFrame("ScrollFrame", "WeightedRollScroll", f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 14, -40)
    scroll:SetPoint("BOTTOMRIGHT", -32, 42)

    local reset = CreateButton(f, "Reset everyone's weights", 170, function()
        StaticPopup_Show("WEIGHTEDROLL_RESET")
    end)
    reset:SetPoint("BOTTOMLEFT", 14, 12)
    local undo = CreateButton(f, "Undo last roll", 120, function()
        local u = WR.last and WR.last.undo
        if u then StaticPopup_Show("WEIGHTEDROLL_UNDO", Short(u.winner)) end
    end)
    undo:SetPoint("LEFT", reset, "RIGHT", 6, 0)
    f.undoButton = undo

    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(260, 10)
    scroll:SetScrollChild(child)

    local text = child:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("TOPLEFT")
    text:SetWidth(260)
    text:SetJustifyH("LEFT")
    text:SetJustifyV("TOP")
    f.text, f.child = text, child

    -- Edit Mode overlay: a blue highlight like Blizzard's own frames get.
    -- Dragging it moves the popup.
    local edit = CreateFrame("Frame", nil, f)
    edit:SetAllPoints()
    edit:SetFrameLevel(f:GetFrameLevel() + 20)
    edit:EnableMouse(true)
    edit:RegisterForDrag("LeftButton")
    edit:SetScript("OnDragStart", function() f:StartMoving() end)
    edit:SetScript("OnDragStop", function() WR:SaveResultsPosition() end)
    local tint = edit:CreateTexture(nil, "BACKGROUND")
    tint:SetPoint("TOPLEFT", 3, -3)
    tint:SetPoint("BOTTOMRIGHT", -3, 3)
    tint:SetColorTexture(0.25, 0.6, 1, 0.3)
    edit.tint = tint
    local label = edit:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    label:SetPoint("CENTER")
    label:SetText("Weighted Roll\nResults")
    edit:SetScript("OnEnter", function() tint:SetColorTexture(0.25, 0.6, 1, 0.5) end)
    edit:SetScript("OnLeave", function() tint:SetColorTexture(0.25, 0.6, 1, 0.3) end)
    edit:Hide()
    f.editOverlay = edit

    -- Visible for DB.fade seconds, then fades out. Hovering keeps it up, and
    -- so does Edit Mode. A fade of 0 keeps it up until it's closed.
    f:SetScript("OnUpdate", function(self, elapsed)
        if WR.editMode or DB.fade <= 0 then
            self:SetAlpha(1)
            return
        end
        if self:IsMouseOver() then
            self.shownFor = 0
            self:SetAlpha(1)
            return
        end
        self.shownFor = (self.shownFor or 0) + elapsed
        if self.shownFor > DB.fade then
            local alpha = 1 - (self.shownFor - DB.fade) / FADE_TIME
            if alpha <= 0 then
                self:Hide()
            else
                self:SetAlpha(alpha)
            end
        end
    end)

    return f
end

function WR:ApplyResultsPosition()
    local f, pos = self.frame, DB.popupPos
    f:ClearAllPoints()
    if pos then
        f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        f:SetPoint("TOP", UIParent, "TOP", 0, -140)
    end
end

function WR:SaveResultsPosition()
    local f = self.frame
    f:StopMovingOrSizing()
    local point, _, relPoint, x, y = f:GetPoint(1)
    DB.popupPos = { point, relPoint, x, y }
end

-- Blizzard's Edit Mode has no addon API, but it fires these callbacks. While
-- it's open the popup stays up with a highlight so it can be dragged around.
function WR:OnEditModeEnter()
    local f = self.frame or self:CreateResultsFrame()
    self.editMode = true
    f.shownBeforeEdit = f:IsShown()
    f.editOverlay:Show()
    if not f:IsShown() then self:ShowResults() end
end

function WR:OnEditModeExit()
    self.editMode = false
    local f = self.frame
    if not f then return end
    f.editOverlay:Hide()
    if f.shownBeforeEdit and f:IsShown() then
        f.shownFor = 0 -- restart the fade countdown
    else
        f:Hide()
    end
end

function WR:HookEditMode()
    if not (EventRegistry and EventRegistry.RegisterCallback) then return end
    EventRegistry:RegisterCallback("EditMode.Enter", function() WR:OnEditModeEnter() end, WR)
    EventRegistry:RegisterCallback("EditMode.Exit", function() WR:OnEditModeExit() end, WR)
end

function WR:ShowResults()
    local f = self.frame or self:CreateResultsFrame()
    f.shownFor = 0
    f:SetAlpha(1)
    f:Show()
    self:RefreshResults()
end

-- The results window's lines for a finished roll (`last`), passed one by one to `add`.
local function AddRoundLines(add, last)
    local rounds = last.rounds
    local title = SubjectTitle(last.subject)
    if title then add("|cffffd100" .. title .. "|r") end
    if last.winner then
        add("|cffffd100Winner: " .. Short(last.winner.name) .. "|r" .. (last.undone and "  |cff888888(undone)|r" or ""))
    elseif #rounds[1].list == 0 then
        local first = rounds[1]
        if #first.missing == 0 and #(first.passed or {}) > 0 then
            add("|cffff8000Everyone passed.|r")
        else
            add("|cffff8000Nobody rolled.|r")
        end
    else
        add("|cffff8000Still tied after " .. (#rounds - 1) .. " re-rolls. No winner.|r")
    end
    for i, round in ipairs(rounds) do
        add(" ")
        if i > 1 then add("|cffffd100Tie-break " .. (i - 1) .. "|r") end
        for rank, r in ipairs(round.list) do
            local color = (last.winner and i == #rounds and r.name == last.winner.name) and "|cff00ff00" or "|cffffffff"
            local pt = PenaltyText(r.penalty)
            local tag = (r.kind == "N") and "  |cff40c0ffNeed|r" or (round.need and "  |cff888888Greed|r" or "")
            add(string.format("%d. %s%s|r  %d%s%s", rank, color, Short(r.name), r.score,
                pt and string.format("  |cff888888(rolled %d)|r  |cffff6060%s|r", r.roll, pt) or "", tag))
        end
        for _, name in ipairs(round.missing) do
            add("|cff888888" .. Short(name) .. "  no roll|r")
        end
        for _, name in ipairs(round.passed or {}) do
            add("|cff888888" .. Short(name) .. "  passed|r")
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

-- Everyone's penalty for the next roll, from `wins` (the real weights by default).
local function AddPenaltyLines(add, wins, header)
    wins = wins or DB.wins
    local weighted = {}
    for name, w in pairs(wins) do
        if w > 0 then weighted[#weighted + 1] = { name = name, penalty = PenaltyFor(name, wins) } end
    end
    table.sort(weighted, function(a, b)
        if a.penalty ~= b.penalty then return a.penalty > b.penalty end
        return a.name < b.name
    end)
    add("|cffffd100" .. (header or "Penalties for the next roll") .. "|r")
    if #weighted == 0 then
        add("|cff888888None. Everyone's roll counts in full.|r")
    else
        for _, w in ipairs(weighted) do
            add(string.format("%s  |cffff6060%s|r", Short(w.name), PenaltyText(w.penalty) or "0"))
        end
        add("|cff888888Everyone else: none|r")
    end
end

function WR:RefreshResults()
    local f = self.frame
    if not f or not f:IsShown() then return end
    f.undoButton:SetEnabled(self.last ~= nil and self.last.undo ~= nil)
    local lines = {}
    local function add(s) lines[#lines + 1] = s end

    if not self.last then
        add("No rolls yet. Left-click the minimap dice to roll for the group.")
    else
        AddRoundLines(add, self.last)
    end

    local loot = self.lastLoot
    if loot then
        add(" ")
        add("|cffffd100Last loot roll counted|r")
        add(string.format("%s won %s |cff888888(%s)|r", Short(loot.name), loot.item,
            LOOT_KIND_LABEL[loot.kind] or "loot roll"))
    end

    add(" ")
    AddPenaltyLines(add)

    f.text:SetText(table.concat(lines, "\n"))
    f.child:SetHeight(f.text:GetStringHeight() + 4)
end

---------------------------------------------------------------------------
-- "Rolling on..." box: type what the roll is for, Enter starts it.
---------------------------------------------------------------------------

local ROLL_TEXT_MAX = 60

-- Trimmed, at most ROLL_TEXT_MAX characters, with no "|" (chat would reject
-- it as an escape code) or tab (it separates addon message fields).
-- nil when nothing is left.
local function CleanRollText(text)
    text = tostring(text or ""):gsub("|", "/"):gsub("[\t\r\n]", " ")
    text = text:match("^%s*(.-)%s*$")
    -- Count characters, not bytes, so a letter like "é" is never cut in half.
    local chars = {}
    for ch in text:gmatch("[%z\1-\127\192-\255][\128-\191]*") do
        if #chars == ROLL_TEXT_MAX then break end
        chars[#chars + 1] = ch
    end
    text = table.concat(chars):match("^(.-)%s*$")
    return text ~= "" and text or nil
end

function WR:StartTextRoll(text)
    local cleaned = CleanRollText(text)
    if cleaned then self:StartRoll({ kind = "text", value = cleaned }) end
end

function WR:CreateRollOnBox()
    local f = CreateFrame("Frame", "WeightedRollRollOn", UIParent, BACKDROP_TEMPLATE)
    f:SetSize(300, 80)
    f:SetPoint("CENTER", 0, 120)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    SkinWindow(f, "Rolling on...")
    tinsert(UISpecialFrames, "WeightedRollRollOn") -- Escape closes it

    local edit = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    edit:SetSize(256, 22)
    edit:SetPoint("BOTTOM", 0, 14)
    edit:SetAutoFocus(false)
    edit:SetMaxLetters(ROLL_TEXT_MAX)
    edit:SetScript("OnEnterPressed", function(self)
        local text = self:GetText()
        f:Hide()
        WR:StartTextRoll(text)
    end)
    edit:SetScript("OnEscapePressed", function() f:Hide() end)
    f:SetScript("OnHide", function() edit:ClearFocus() end)
    f.edit = edit
    f:Hide()
    self.rollOnBox = f
    return f
end

function WR:ShowRollOnBox()
    local f = self.rollOnBox or self:CreateRollOnBox()
    f.edit:SetText("")
    f:Show()
    f:Raise()
    f.edit:SetFocus()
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
        if IsShiftKeyDown() then
            WR:OpenOptions()
        elseif IsControlKeyDown() then
            local f = WR.frame
            if f and f:IsShown() then f:Hide() else WR:ShowResults() end
        elseif button == "RightButton" then
            WR:ShowRollOnBox()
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
        GameTooltip:AddLine(TitleWithVersion())
        GameTooltip:AddLine("Your penalty: " .. (PenaltyText(PenaltyFor(Me())) or "none"), 1, 1, 1)
        GameTooltip:AddLine("|cff00ff00Left-click|r for a Chest roll")
        GameTooltip:AddLine("|cff00ff00Right-click|r to roll on something you type")
        GameTooltip:AddLine("|cff00ff00Ctrl-click|r to show results")
        GameTooltip:AddLine("|cff00ff00Shift-click|r to open options")
        GameTooltip:AddLine("|cff00ff00Drag|r to move")
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)

    self.minimapButton = b
    self:UpdateMinimapPosition()
    if DB.hideMinimap then b:Hide() end
end

function WR:SetMinimapShown(shown)
    DB.hideMinimap = not shown
    if self.minimapButton then
        if shown then self.minimapButton:Show() else self.minimapButton:Hide() end
    end
    self:RefreshOptions()
end

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------

-- Number settings, in the order the options panel shows them. The slider
-- covers min..max; typing a number (or using the slash command) can go past
-- max but never below min.
local NUMBER_OPTIONS = {
    { section = "Weighting" },
    { key = "step", label = "Penalty per win", min = 0, max = 50,
      tip = "Points each win subtracts from the winner's later rolls." },
    { key = "cap", label = "Largest penalty", min = 0, max = 100,
      tip = "A player's penalty never goes past this." },
    { section = "Timing" },
    { key = "timeout", label = "Time to choose Greed or Pass", min = 5, max = 60, unit = "sec",
      tip = "Seconds players get to click Greed or Pass. The round ends sooner once everyone has." },
    { key = "wait", label = "Wait when someone types /roll", min = 1, max = 120, unit = "sec",
      tip = "Seconds to collect rolls when someone has to /roll by hand (the longer of the two is used)." },
    { section = "Results popup" },
    { key = "fade", label = "Popup stays up", min = 0, max = 60, unit = "sec",
      tip = "Seconds before it fades. 0 keeps it up until you close it." },
}
local OPTION_BY_KEY = {}
for _, opt in ipairs(NUMBER_OPTIONS) do
    if opt.key then OPTION_BY_KEY[opt.key] = opt end
end

-- Returns true if the value was accepted.
function WR:SetOption(key, value)
    local opt = OPTION_BY_KEY[key]
    local n = tonumber(value)
    if not opt or not n or n < opt.min then return false end
    DB[key] = math.floor(n)
    self:RefreshResults()
    self:RefreshOptions()
    return true
end

function WR:RestoreDefaultOptions()
    for key in pairs(OPTION_BY_KEY) do DB[key] = DEFAULTS[key] end
    DB.clickMods, DB.clickButton = DEFAULTS.clickMods, DEFAULTS.clickButton
    self:SetMinimapShown(true)
    self:RefreshResults()
    self:RefreshOptions()
end

---------------------------------------------------------------------------
-- Item roll hotkey: a modified click on an item (bags, loot window,
-- character pane, chat links...) or a key binding while hovering one.
---------------------------------------------------------------------------

-- Modifier choices, in the order the options button cycles through them.
local CLICK_MODS = {
    { key = "CTRL-SHIFT", label = "Ctrl+Shift" },
    { key = "ALT", label = "Alt" },
    { key = "CTRL", label = "Ctrl" },
    { key = "SHIFT", label = "Shift" },
    { key = "ALT-CTRL", label = "Alt+Ctrl" },
    { key = "ALT-SHIFT", label = "Alt+Shift" },
    { key = "ALT-CTRL-SHIFT", label = "Alt+Ctrl+Shift" },
    { key = "NONE", label = "Off" },
}
local CLICK_BUTTONS = {
    { key = "LeftButton", label = "Left-click" },
    { key = "RightButton", label = "Right-click" },
}
local CLICK_DEBOUNCE = 0.3 -- one click can reach the hook more than once

-- The modifiers held right now, as "ALT-CTRL-SHIFT" (in that order) or "NONE".
local function ModsDown()
    local parts = {}
    if IsAltKeyDown() then parts[#parts + 1] = "ALT" end
    if IsControlKeyDown() then parts[#parts + 1] = "CTRL" end
    if IsShiftKeyDown() then parts[#parts + 1] = "SHIFT" end
    return #parts > 0 and table.concat(parts, "-") or "NONE"
end

local function IsItemLink(link)
    return type(link) == "string" and not IsSecret(link) and link:find("|Hitem:", 1, true) ~= nil
end

function WR:StartItemRoll(link)
    local now = GetTime()
    if self.lastItemClick and now - self.lastItemClick < CLICK_DEBOUNCE then return end
    self.lastItemClick = now
    self:StartRoll({ kind = "item", value = link })
end

-- Runs after the game's own HandleModifiedItemClick, so whatever the click
-- already does in that window still happens; the options only offer
-- combinations that do nothing else.
function WR:OnItemClick(link)
    if not DB or DB.clickMods == "NONE" or not IsItemLink(link) then return end
    if ModsDown() ~= DB.clickMods or GetMouseButtonClicked() ~= DB.clickButton then return end
    self:StartItemRoll(link)
end

function WR:HookItemClicks()
    if self.itemClickHooked or not HandleModifiedItemClick then return end
    self.itemClickHooked = true
    hooksecurefunc("HandleModifiedItemClick", function(link) WR:OnItemClick(link) end)
end

-- Key binding (Esc > Key Bindings > AddOns > Weighted Roll): roll for the
-- item in the tooltip that's showing.
BINDING_HEADER_WEIGHTEDROLL = "Weighted Roll"
BINDING_NAME_WEIGHTEDROLL_HOVERED = "Roll for hovered item"

function WeightedRoll_RollHovered()
    local link
    if GameTooltip:IsShown() then
        if TooltipUtil and TooltipUtil.GetDisplayedItem then
            link = select(2, TooltipUtil.GetDisplayedItem(GameTooltip))
        else
            link = select(2, GameTooltip:GetItem())
        end
    end
    if not IsItemLink(link) then
        Print("Hover over an item first.")
        return
    end
    WR:StartItemRoll(link)
end

local function ChoiceLabel(list, key)
    for _, c in ipairs(list) do
        if c.key == key then return c.label end
    end
    return list[1].label
end

-- A button that steps through `list` (left-click forward, right-click back)
-- and stores the choice in DB[dbKey].
local function CreateCycleButton(parent, list, dbKey, width)
    local b = CreateButton(parent, "", width, nil)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetScript("OnClick", function(self, button)
        local i = 1
        for n, c in ipairs(list) do
            if c.key == DB[dbKey] then i = n end
        end
        i = (button == "RightButton") and (i - 2) % #list + 1 or i % #list + 1
        DB[dbKey] = list[i].key
        self:Refresh()
    end)
    function b:Refresh() self:SetText(ChoiceLabel(list, DB[dbKey])) end
    return b
end

---------------------------------------------------------------------------
-- Options panel (Esc > Options > AddOns > Weighted Roll)
---------------------------------------------------------------------------

StaticPopupDialogs["WEIGHTEDROLL_UNDO"] = {
    text = "Undo the last roll? %s loses the win.",
    button1 = YES,
    button2 = NO,
    OnAccept = function() WR:UndoLast() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["WEIGHTEDROLL_RESET"] = {
    text = "Reset everyone's weights? This clears every penalty for the whole group.",
    button1 = YES,
    button2 = NO,
    OnAccept = function() WR:ResetWeights() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- A label, a slider and a number box that stay in sync with DB[opt.key].
local function CreateNumberRow(parent, opt)
    local row = CreateFrame("Frame", nil, parent)
    row:SetSize(600, 46)

    local label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("TOPLEFT")
    label:SetText(opt.label)

    local slider = CreateFrame("Slider", nil, row)
    slider:SetOrientation("HORIZONTAL")
    slider:SetSize(220, 16)
    slider:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 4, -8)
    slider:SetHitRectInsets(0, 0, -6, -6)
    slider:SetMinMaxValues(opt.min, opt.max)
    slider:SetValueStep(1)
    if slider.SetObeyStepDragging then slider:SetObeyStepDragging(true) end
    local track = slider:CreateTexture(nil, "BACKGROUND")
    track:SetColorTexture(0, 0, 0, 0.6)
    track:SetPoint("LEFT")
    track:SetPoint("RIGHT")
    track:SetHeight(6)
    slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    slider:GetThumbTexture():SetSize(32, 32)

    local low = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    low:SetPoint("TOPLEFT", slider, "BOTTOMLEFT", 0, -1)
    low:SetText(opt.min)
    local high = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    high:SetPoint("TOPRIGHT", slider, "BOTTOMRIGHT", 0, -1)
    high:SetText(opt.max)

    local box = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
    box:SetSize(44, 20)
    box:SetPoint("LEFT", slider, "RIGHT", 18, 0)
    box:SetAutoFocus(false)
    box:SetNumeric(true)
    box:SetMaxLetters(4)
    box:SetJustifyH("CENTER")

    local unit = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    unit:SetPoint("LEFT", box, "RIGHT", 4, 0)
    unit:SetText(opt.unit or "")

    local tip = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    tip:SetPoint("LEFT", box, "RIGHT", 36, 0)
    tip:SetWidth(250)
    tip:SetJustifyH("LEFT")
    tip:SetTextColor(0.7, 0.7, 0.7)
    tip:SetText(opt.tip)

    function row:Refresh()
        local v = DB[opt.key]
        self.updating = true
        slider:SetValue(math.max(opt.min, math.min(opt.max, v)))
        if not box:HasFocus() then box:SetText(tostring(v)) end
        self.updating = false
    end

    slider:SetScript("OnValueChanged", function(_, value)
        if row.updating then return end
        WR:SetOption(opt.key, math.floor(value + 0.5))
    end)

    -- Typed values are applied when the box loses focus (Enter, Tab or a click elsewhere).
    box:SetScript("OnEditFocusLost", function(self)
        if not WR:SetOption(opt.key, self:GetText()) then
            self:SetText(tostring(DB[opt.key]))
        end
        row:Refresh()
    end)
    box:SetScript("OnEnterPressed", box.ClearFocus)
    box:SetScript("OnTabPressed", box.ClearFocus)
    box:SetScript("OnEscapePressed", function(self)
        self:SetText(tostring(DB[opt.key]))
        self:ClearFocus()
    end)

    return row
end

local function CreateCheck(parent, text, onClick)
    local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    check:SetSize(26, 26)
    local label = check:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("LEFT", check, "RIGHT", 2, 0)
    label:SetText(text)
    check:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
    return check
end

function WR:CreateOptionsPanel()
    local panel = CreateFrame("Frame")
    panel.name = "Weighted Roll"
    panel:Hide()
    self.optionsPanel = panel
    self.optionRows = {}

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText(TitleWithVersion())

    local changelog = CreateButton(panel, "ChangeLog", 100, function() WR:ShowChangelog() end)
    changelog:SetPoint("TOPRIGHT", -16, -14)

    local simulate = CreateButton(panel, "Simulate", 100, function() WR:ShowSimulator() end)
    simulate:SetPoint("RIGHT", changelog, "LEFT", -8, 0)

    local intro = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    intro:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    intro:SetWidth(580)
    intro:SetJustifyH("LEFT")
    intro:SetText("Each roll uses the settings of the player who clicks Roll. "
        .. "Changes take effect right away and are saved per character.")

    local anchor = intro
    for _, opt in ipairs(NUMBER_OPTIONS) do
        if opt.section then
            local header = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            header:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", anchor == intro and 0 or -4, -18)
            header:SetText(opt.section)
            anchor = header
        else
            local row = CreateNumberRow(panel, opt)
            row:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", anchor.isRow and 0 or 4, -10)
            row.isRow = true
            self.optionRows[#self.optionRows + 1] = row
            anchor = row
        end
    end

    local minimap = CreateCheck(panel, "Show minimap button", function(checked) WR:SetMinimapShown(checked) end)
    minimap:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", -4, -6)
    self.minimapCheck = minimap

    local hotkey = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    hotkey:SetPoint("TOPLEFT", minimap, "BOTTOMLEFT", 0, -18)
    hotkey:SetText("Item roll hotkey")

    local mods = CreateCycleButton(panel, CLICK_MODS, "clickMods", 130)
    mods:SetPoint("TOPLEFT", hotkey, "BOTTOMLEFT", 4, -8)
    local plus = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    plus:SetPoint("LEFT", mods, "RIGHT", 6, 0)
    plus:SetText("+")
    local button = CreateCycleButton(panel, CLICK_BUTTONS, "clickButton", 110)
    button:SetPoint("LEFT", plus, "RIGHT", 6, 0)
    self.hotkeyButtons = { mods, button }

    local hotkeyTip = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    hotkeyTip:SetPoint("TOPLEFT", mods, "BOTTOMLEFT", -4, -6)
    hotkeyTip:SetWidth(580)
    hotkeyTip:SetJustifyH("LEFT")
    hotkeyTip:SetTextColor(0.7, 0.7, 0.7)
    hotkeyTip:SetText("Hover over an item and use this click to roll for it (click the buttons to change it; "
        .. "right-click goes back). You can also bind a key: Esc > Key Bindings > AddOns > Weighted Roll.")

    local loot = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    loot:SetPoint("TOPLEFT", hotkeyTip, "BOTTOMLEFT", 0, -18)
    loot:SetText("Game loot rolls (Need / Greed)")

    local lootIntro = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    lootIntro:SetPoint("TOPLEFT", loot, "BOTTOMLEFT", 0, -6)
    lootIntro:SetWidth(580)
    lootIntro:SetJustifyH("LEFT")
    lootIntro:SetTextColor(0.7, 0.7, 0.7)
    lootIntro:SetText("The game still decides who gets the item. Winning it adds a penalty, "
        .. "the same as winning a weighted roll, whichever button the winner pressed.")

    local defaults = CreateButton(panel, "Restore default settings", 180, function()
        WR:RestoreDefaultOptions()
    end)
    defaults:SetPoint("TOPLEFT", lootIntro, "BOTTOMLEFT", 0, -18)

    panel:SetScript("OnShow", function() WR:RefreshOptions() end)

    -- Hooks the Settings window (and the older Interface Options window) call.
    panel.OnRefresh = function() WR:RefreshOptions() end
    panel.OnDefault = function() WR:RestoreDefaultOptions() end
    panel.OnCommit = function() end
    panel.refresh, panel.default, panel.okay = panel.OnRefresh, panel.OnDefault, panel.OnCommit

    if Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        Settings.RegisterAddOnCategory(category)
        self.optionsCategory = category
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end
end

function WR:RefreshOptions()
    if not self.optionsPanel or not self.optionsPanel:IsVisible() then return end
    for _, row in ipairs(self.optionRows) do row:Refresh() end
    self.minimapCheck:SetChecked(not DB.hideMinimap)
    for _, b in ipairs(self.hotkeyButtons) do b:Refresh() end
end

function WR:OpenOptions()
    local category = self.optionsCategory
    if category and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(category.GetID and category:GetID() or category.ID)
    elseif InterfaceOptionsFrame_OpenToCategory then
        -- The old window only opens to the right page on the second call.
        InterfaceOptionsFrame_OpenToCategory(self.optionsPanel)
        InterfaceOptionsFrame_OpenToCategory(self.optionsPanel)
    else
        Print("Couldn't open the options window. Use /wr help for the slash commands.")
    end
end

---------------------------------------------------------------------------
-- Simulator: try a roll with made-up group members. It follows the same
-- rules as a real roll (popup, early /rolls, passes, tie-breaks, penalties),
-- but nothing leaves the Simulate window: no addon messages, no group chat,
-- no real /roll, and the real weights never change. It keeps its own copy of
-- the weights, so simulated wins carry over to the next simulated roll until
-- Reset.
---------------------------------------------------------------------------

local SIM_PLAYERS = {
    { name = "Sim Ashby", wins = 0 },
    { name = "Sim Brook", wins = 1 },
    { name = "Sim Corrin", wins = 2 },
    { name = "Sim Dace", wins = 0 },
}
local SIM_LOG_MAX = 300
local SIM_SUBJECT = { kind = "chest" } -- simulated rolls are always Chest rolls

local function SimRoster()
    local roster = { [Me()] = true }
    for _, p in ipairs(SIM_PLAYERS) do roster[p.name] = true end
    return roster
end

-- You always have the addon; a made-up player has it when their box is ticked.
local function SimHasAddon(sim, name)
    return name == Me() or sim.addon[name] == true
end

-- ", scores 67 (-20)" when a penalty applies.
local function ScoreNote(r)
    if not r then return "" end
    local pt = PenaltyText(r.penalty)
    return pt and string.format(", scores %d (%s)", r.score, pt) or ""
end

function WR:SimReset()
    local sim = self.sim
    if sim and sim.session then self:HideGreedPopup(sim.session.id) end
    -- The "has the addon" boxes stay as they were.
    sim = { wins = {}, log = {}, rollLog = {}, addon = sim and sim.addon or {}, counter = sim and sim.counter or 0 }
    self.sim = sim
    sim.wins[Me()] = DB.wins[Me()]
    for _, p in ipairs(SIM_PLAYERS) do sim.wins[p.name] = (p.wins > 0) and p.wins or nil end
    self:SimLog("|cff888888Simulated roll with you and four made-up players. Nothing is sent to the group, "
        .. "no real /roll is made, and your real weights don't change.|r")
    self:SimRefresh()
end

function WR:SimLog(line)
    local log = self.sim.log
    log[#log + 1] = line
    while #log > SIM_LOG_MAX do table.remove(log, 1) end
    local f = self.simFrame
    if f and f:IsShown() then
        f.logText:SetText(table.concat(log, "\n"))
        f.logChild:SetHeight(f.logText:GetStringHeight() + 4)
        C_Timer.After(0, function() f.logScroll:SetVerticalScroll(f.logScroll:GetVerticalScrollRange()) end)
    end
end

-- Runs fn with group chat redirected into the simulator log.
function WR:SimChat(fn)
    self.sayTo = function(msg) WR:SimLog("|cffaaaaff[Group chat]|r " .. msg) end
    local ok, err = pcall(fn)
    self.sayTo = nil
    if not ok then geterrorhandler()(err) end
end

-- You clicked Roll.
function WR:SimStart()
    if self.sim.session then return end
    self:SimStartRound(SimRoster(), {})
end

function WR:SimStartRound(roster, rounds, kinds)
    local sim = self.sim
    sim.counter = sim.counter + 1
    local id = "sim" .. sim.counter

    -- /rolls from the last few seconds count (first round only).
    local early = {}
    if #rounds == 0 then
        local now = GetTime()
        for _, e in ipairs(sim.rollLog) do
            if roster[e.name] and not early[e.name] and now - e.time <= EARLY_ROLL_SECONDS then
                local penalty = PenaltyFor(e.name, sim.wins)
                early[e.name] = { roll = e.roll, penalty = penalty, score = e.roll - penalty, kind = "G" }
            end
        end
    end
    wipe(sim.rollLog)

    -- `keep`: early rollers with the addon who still have to say Need, Greed or Pass.
    local s = { id = id, roster = roster, results = early, passed = {}, idle = {}, rounds = rounds,
                kinds = kinds, keep = {} }
    sim.session = s

    self:SimLog(" ")
    self:SimLog(#rounds == 0 and "|cff33ff99You click Roll.|r" or ("|cff33ff99Tie-break " .. #rounds .. " starts.|r"))
    if #rounds == 0 then
        self:SimChat(function() WR:Say("[Weighted Roll] " .. SubjectTitle(SIM_SUBJECT)) end)
    end

    local earlyNames = {}
    for name in pairs(early) do earlyNames[#earlyNames + 1] = name end
    table.sort(earlyNames)
    if #earlyNames > 0 then
        local items = {}
        for i, name in ipairs(earlyNames) do items[i] = Short(name) .. " " .. early[name].roll end
        self:SimChat(function() WR:SayList("[Weighted Roll] Already rolled, counting it:", items) end)
    end

    local seconds = DB.timeout
    if #rounds == 0 then
        self:ShowGreedPopup(id, Me(), self:PopupSeconds(), true, SIM_SUBJECT, early[Me()] and early[Me()].roll)
        -- Addon users get the popup (early rollers to say how their kept roll
        -- counts); everyone else is asked to /roll, and the round waits
        -- longer for them, like a real one.
        local popups, manual = {}, {}
        for name in pairs(roster) do
            if SimHasAddon(sim, name) then
                popups[#popups + 1] = name
                if early[name] then s.keep[name] = true end
            elseif not early[name] then
                manual[#manual + 1] = name
            end
        end
        table.sort(popups)
        table.sort(manual)
        if #popups > 0 then
            local names = {}
            for i, name in ipairs(popups) do
                names[i] = ((name == Me()) and "you" or Short(name)) .. (early[name] and " (kept roll)" or "")
            end
            self:SimLog("|cff888888Need / Greed / Pass popup opens for: " .. table.concat(names, ", ") .. "|r")
        end
        if #manual > 0 then
            seconds = math.max(DB.timeout, DB.wait)
            local names = {}
            for i, name in ipairs(manual) do names[i] = Short(name) end
            self:SimChat(function()
                WR:SayList(string.format("[Weighted Roll] Rolling! Type /roll now (%ds):", seconds), names)
            end)
        end
        -- Popups nobody answered run out, which counts as a pass.
        C_Timer.After(self:PopupSeconds(), function() WR:SimPopupsRanOut(id) end)
    else
        -- Addon users re-roll by themselves; anyone without it has to /roll again.
        local auto, manual = {}, {}
        for name in pairs(roster) do
            if SimHasAddon(sim, name) then auto[#auto + 1] = name else manual[#manual + 1] = name end
        end
        table.sort(auto)
        table.sort(manual)
        if #manual > 0 then
            seconds = math.max(DB.timeout, DB.wait)
            local names = {}
            for i, name in ipairs(manual) do names[i] = Short(name) end
            self:SimChat(function()
                WR:SayList(string.format("[Weighted Roll] Tie-break! Type /roll now (%ds):", seconds), names)
            end)
        end
        for _, name in ipairs(auto) do
            local roll = math.random(1, ROLL_MAX)
            local r = self:SimRecord(id, name, roll)
            self:SimLog(Short(name) .. " re-rolls automatically: " .. roll .. ScoreNote(r))
        end
    end

    s.ends = GetTime() + seconds
    C_Timer.After(seconds, function() WR:SimFinish(id, true) end)
    self:SimRefresh()
    self:SimCheckDone(id)
end

-- The made-up addon users' popups run out: anyone who hasn't answered passes.
-- (Your own popup times out by itself.)
function WR:SimPopupsRanOut(id)
    local sim = self.sim
    local s = sim.session
    if not s or s.id ~= id or #s.rounds > 0 then return end
    local names = {}
    for name in pairs(s.roster) do
        if name ~= Me() and SimHasAddon(sim, name)
            and (s.keep[name] or (not s.results[name] and not s.passed[name])) then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    for _, name in ipairs(names) do
        s.idle[name] = nil
        if s.keep[name] then
            s.keep[name] = nil
            self:SimLog(Short(name) .. "'s popup ran out; their kept roll counts as Greed.")
        else
            s.passed[name] = true
            self:SimLog(Short(name) .. "'s popup ran out, which counts as a pass.")
        end
    end
    self:SimRefresh()
    self:SimCheckDone(id)
end

-- Ticks or unticks a made-up player's "has the addon" box. Not during a roll.
function WR:SimSetAddon(name, on)
    local sim = self.sim
    if not sim.session then
        sim.addon[name] = on or nil
        self:SimLog(Short(name) .. (on and " now has the addon." or " no longer has the addon."))
    end
    self:SimRefresh()
end

-- Records a roll if it counts; returns the result, or nil if it doesn't.
function WR:SimRecord(id, name, roll, kind)
    local s = self.sim.session
    if not s or s.id ~= id or not s.roster[name] or s.results[name] or s.passed[name] then return nil end
    if s.kinds then kind = s.kinds[name] end
    local penalty = PenaltyFor(name, self.sim.wins)
    local r = { roll = roll, penalty = penalty, score = roll - penalty, kind = kind or "G" }
    s.results[name] = r
    s.idle[name] = nil
    return r
end

-- Ends the round once everyone has rolled or passed. Anyone doing nothing
-- holds it open until the timer runs out, like a real round.
function WR:SimCheckDone(id)
    local s = self.sim.session
    if not s or s.id ~= id or next(s.keep) then return end
    for name in pairs(s.roster) do
        if not s.results[name] and not s.passed[name] then return end
    end
    self:SimFinish(id)
end

-- A simulated player does something. action: "need", "greed", "pass", "roll", "nothing".
function WR:SimAction(name, action)
    local sim = self.sim
    local s = sim.session
    local open = s and s.roster[name] and not s.results[name] and not s.passed[name]
    -- Only addon users get the popup, and only in the first round.
    local popup = open and #s.rounds == 0 and SimHasAddon(sim, name)
    -- An early roller's popup asks how their kept roll counts.
    local kept = s and s.keep[name]

    if action == "need" or action == "greed" then
        local kind, label = (action == "need") and "N" or "G", (action == "need") and "Need" or "Greed"
        if kept then
            s.keep[name] = nil
            s.results[name].kind = kind
            s.idle[name] = nil
            self:SimLog(string.format("%s clicks %s, keeping their roll %d.", Short(name), label, s.results[name].roll))
        elseif popup then
            local roll = math.random(1, ROLL_MAX)
            local r = self:SimRecord(s.id, name, roll, kind)
            self:SimLog(Short(name) .. " clicks " .. label .. " and rolls " .. roll .. ScoreNote(r))
        else
            return
        end
    elseif action == "pass" then
        if kept then
            s.keep[name], s.results[name] = nil, nil
            self:SimLog(Short(name) .. " clicks Pass, withdrawing their roll.")
        elseif popup then
            self:SimLog(Short(name) .. " clicks Pass.")
        else
            return
        end
        s.passed[name] = true
        s.idle[name] = nil
    elseif action == "roll" then
        local roll = math.random(1, ROLL_MAX)
        local line = string.format("%s types /roll: rolls %d (1-%d)", Short(name), roll, ROLL_MAX)
        if not s then
            sim.rollLog[#sim.rollLog + 1] = { name = name, roll = roll, time = GetTime() }
            line = line .. string.format(" |cff888888- no roll running; it counts if you click Roll within %ds|r",
                EARLY_ROLL_SECONDS)
        elseif open then
            line = line .. ScoreNote(self:SimRecord(s.id, name, roll))
        else
            local why = not s.roster[name] and "not in this tie-break"
                or s.passed[name] and "already passed" or "only the first roll counts"
            line = line .. " |cff888888- doesn't count (" .. why .. ")|r"
        end
        self:SimLog(line)
    elseif action == "nothing" then
        if not (open or kept) or s.idle[name] then return end
        s.idle[name] = true
        if kept then
            self:SimLog(Short(name) .. " does nothing. Their popup will run out, and their kept roll counts as Greed.")
        elseif popup then
            self:SimLog(Short(name) .. " does nothing. Their popup will run out, which counts as a pass.")
        else
            self:SimLog(Short(name) .. " does nothing. The round waits for the timer.")
        end
    end

    self:SimRefresh()
    if s then self:SimCheckDone(s.id) end
end

-- Your answer to the simulated popup: `choice` "N", "G" or nil (Pass).
function WR:SimAnswerMine(id, choice, timedOut, kept)
    local s = self.sim and self.sim.session
    if not s or s.id ~= id then return end
    local label = (choice == "N") and "Need" or "Greed"
    if s.keep[Me()] then
        s.keep[Me()] = nil
        if choice or timedOut then
            s.results[Me()].kind = choice or "G"
            self:SimLog(timedOut and "Your popup ran out; your kept roll counts as Greed."
                or string.format("You click %s, keeping your roll %d.", label, s.results[Me()].roll))
        else
            s.results[Me()] = nil
            s.passed[Me()] = true
            self:SimLog("You click Pass, withdrawing your roll.")
        end
    elseif s.results[Me()] or s.passed[Me()] then
        return
    elseif choice then
        local roll = math.random(1, ROLL_MAX)
        self:SimLog("You click " .. label .. " and roll " .. roll .. ScoreNote(self:SimRecord(id, Me(), roll, choice)))
    else
        s.passed[Me()] = true
        self:SimLog(timedOut and "Your popup ran out, which counts as a pass." or "You click Pass.")
    end
    self:SimRefresh()
    self:SimCheckDone(id)
end

-- Same as WR:Finish, but on the simulator's copy of everything.
function WR:SimFinish(id, timedOut)
    local sim = self.sim
    local s = sim and sim.session
    if not s or s.id ~= id then return end
    sim.session = nil
    self:HideGreedPopup(id)
    if timedOut then self:SimLog("|cff888888Time's up.|r") end

    local round = BuildRound(s)
    local list, rounds = round.list, s.rounds
    rounds[#rounds + 1] = round

    if list[2] and list[2].kind == list[1].kind and list[2].score == list[1].score then
        local tied, names, kinds = {}, {}, {}
        for _, r in ipairs(list) do
            if r.kind == list[1].kind and r.score == list[1].score then
                tied[r.name] = true
                kinds[r.name] = r.kind
                names[#names + 1] = Short(r.name)
            end
        end
        round.tied = names
        if #rounds <= MAX_TIEBREAKS then
            self:SimChat(function()
                WR:Say(string.format("[Weighted Roll] %s tied with %d. Re-rolling them...",
                    table.concat(names, " and "), list[1].score))
            end)
            self:SimStartRound(tied, rounds, kinds)
            return
        end
    end

    local winner = not round.tied and list[1] or nil
    local leveled = 0
    if winner then
        sim.wins[winner.name] = (sim.wins[winner.name] or 0) + 1
        leveled = self:Normalize(SimRoster(), sim.wins)
    end
    local last = { rounds = rounds, winner = winner, leveled = leveled, subject = SIM_SUBJECT }

    local function add(line) WR:SimLog(line) end
    self:SimLog(" ")
    self:SimLog("|cffffd100Chat|r")
    self:SimChat(function() WR:Announce(last) end)
    self:SimLog(" ")
    self:SimLog("|cffffd100Results popup|r")
    AddRoundLines(add, last)
    self:SimLog(" ")
    AddPenaltyLines(add, sim.wins, "Simulated penalties for the next roll (real weights unchanged)")
    self:SimRefresh()
end

-- "Ends now" button: the timer runs out early.
function WR:SimEndNow()
    local s = self.sim.session
    if s then self:SimFinish(s.id, true) end
end

local SIM_ACTIONS = {
    { key = "need", label = "Need", width = 46,
      tip = "Clicks Need on the popup. Needs the addon box ticked; first round only. After an early /roll, "
          .. "it keeps that roll as Need." },
    { key = "greed", label = "Greed", width = 50,
      tip = "Clicks Greed on the popup. Needs the addon box ticked; first round only. After an early /roll, "
          .. "it keeps that roll as Greed." },
    { key = "pass", label = "Pass", width = 44,
      tip = "Clicks Pass on the popup. Needs the addon box ticked; first round only. After an early /roll, "
          .. "it withdraws that roll." },
    { key = "roll", label = "/roll", width = 44,
      tip = "Types /roll in chat. It counts whether or not they have the addon. Before you click Roll, it counts "
          .. "if you click Roll within " .. EARLY_ROLL_SECONDS .. " seconds. Without the addon, they have to /roll "
          .. "again in a tie-break." },
    { key = "nothing", label = "Nothing", width = 60,
      tip = "Never answers. With the addon, their popup runs out and counts as a pass. Without it, the round "
          .. "waits for the timer and lists them under No roll." },
}

function WR:CreateSimFrame()
    local f = CreateFrame("Frame", "WeightedRollSimulator", UIParent, BACKDROP_TEMPLATE)
    f:SetSize(600, 500)
    f:SetPoint("CENTER")
    f:SetFrameStrata("FULLSCREEN_DIALOG") -- above the Settings window it's opened from
    f:SetToplevel(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    SkinWindow(f, "Weighted Roll Simulator")
    tinsert(UISpecialFrames, "WeightedRollSimulator") -- Escape closes it

    local start = CreateButton(f, "Click Roll", 100, function() WR:SimStart() end)
    start:SetPoint("TOPLEFT", 22, -48)
    start:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Click Roll")
        GameTooltip:AddLine("Starts a simulated roll, the same as clicking the minimap dice. "
            .. "Your Need / Greed / Pass popup opens; your real weights don't change.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    start:SetScript("OnLeave", function() GameTooltip:Hide() end)
    local endNow = CreateButton(f, "End now", 80, function() WR:SimEndNow() end)
    endNow:SetPoint("LEFT", start, "RIGHT", 6, 0)
    local reset = CreateButton(f, "Reset", 70, function() WR:SimReset() end)
    reset:SetPoint("LEFT", endNow, "RIGHT", 6, 0)
    local status = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    status:SetPoint("LEFT", reset, "RIGHT", 14, 0)
    status:SetJustifyH("LEFT")
    f.start, f.endNow, f.status = start, endNow, status

    local headAddon = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    headAddon:SetPoint("TOPLEFT", 18, -82)
    headAddon:SetText("Addon")
    local headName = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    headName:SetPoint("TOPLEFT", 56, -82)
    headName:SetText("Player")
    local headPen = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    headPen:SetPoint("TOPLEFT", 150, -82)
    headPen:SetText("Penalty")
    local headDo = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    headDo:SetPoint("TOPLEFT", 206, -82)
    headDo:SetText("Do")
    local headNow = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    headNow:SetPoint("TOPLEFT", 472, -82)
    headNow:SetText("This round")

    -- One row for you, then one per made-up player.
    f.rows = {}
    local names = { false }
    for _, p in ipairs(SIM_PLAYERS) do names[#names + 1] = p.name end
    for i, name in ipairs(names) do
        local y = -98 - (i - 1) * 26
        local row = {}
        row.name = name or nil
        row.label = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        -- Ticked: this player has the addon (you always do).
        row.check = CreateCheck(f, "", function(checked) if name then WR:SimSetAddon(name, checked) end end)
        row.check:SetPoint("TOPLEFT", 20, y + 1)
        row.check:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText("Has the addon")
            GameTooltip:AddLine(name and ("Ticked: " .. Short(name) .. " gets the Need / Greed / Pass popup and re-rolls by "
                .. "themselves in a tie-break. Unticked: they're asked to /roll. Can't change during a roll.")
                or "You always have it.", 1, 1, 1, true)
            GameTooltip:Show()
        end)
        row.check:SetScript("OnLeave", function() GameTooltip:Hide() end)
        if not name then
            row.check:SetChecked(true)
            row.check:Disable()
        end
        row.label:SetPoint("TOPLEFT", 56, y - 5)
        row.label:SetWidth(90)
        row.label:SetJustifyH("LEFT")
        row.label:SetWordWrap(false)
        row.label:SetText(name and Short(name) or "You")
        row.penalty = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        row.penalty:SetPoint("TOPLEFT", 150, y - 5)
        row.buttons = {}
        if name then
            local x = 206
            for _, a in ipairs(SIM_ACTIONS) do
                local b = CreateButton(f, a.label, a.width, function() WR:SimAction(name, a.key) end)
                b:SetPoint("TOPLEFT", x, y)
                b:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(a.label)
                    GameTooltip:AddLine(a.tip, 1, 1, 1, true)
                    GameTooltip:Show()
                end)
                b:SetScript("OnLeave", function() GameTooltip:Hide() end)
                row.buttons[a.key] = b
                x = x + a.width + 4
            end
        else
            local hint = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            hint:SetPoint("TOPLEFT", 206, y - 6)
            hint:SetText("Answer with the Need / Greed / Pass popup")
        end
        row.state = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        row.state:SetPoint("TOPLEFT", 472, y - 5)
        row.state:SetWidth(110)
        row.state:SetJustifyH("LEFT")
        row.state:SetWordWrap(false)
        f.rows[i] = row
    end

    local logLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    logLabel:SetPoint("TOPLEFT", 24, -98 - #names * 26 - 8)
    logLabel:SetText("What happens")

    local scroll = CreateFrame("ScrollFrame", "WeightedRollSimulatorScroll", f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", logLabel, "BOTTOMLEFT", 0, -6)
    scroll:SetPoint("BOTTOMRIGHT", -40, 20)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(530, 10)
    scroll:SetScrollChild(child)
    local text = child:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT")
    text:SetWidth(530)
    text:SetJustifyH("LEFT")
    text:SetJustifyV("TOP")
    text:SetSpacing(2)
    f.logScroll, f.logChild, f.logText = scroll, child, text

    -- Keeps the countdown and the early-roll notes current.
    f:SetScript("OnUpdate", function(self, elapsed)
        self.sinceRefresh = (self.sinceRefresh or 0) + elapsed
        if self.sinceRefresh >= 0.25 then WR:SimRefresh() end
    end)
    f:SetScript("OnShow", function() WR:SimRefresh() end)

    self.simFrame = f
end

-- What a player has done so far, for the "This round" column.
local function SimState(sim, name)
    local s = sim.session
    if s then
        if not s.roster[name] then return "|cff888888not in tie-break|r" end
        local r = s.results[name]
        if r then
            local pt = PenaltyText(r.penalty)
            if s.keep[name] then return "|cffffd100kept " .. r.roll .. ", choosing...|r" end
            return "|cff00ff00" .. r.score .. "|r" .. (pt and ("  |cff888888(" .. r.roll .. pt .. ")|r") or "")
                .. (r.kind == "N" and " |cff40c0ffNeed|r" or "")
        end
        if s.passed[name] then return "|cff888888passed|r" end
        if s.idle[name] then return "|cff888888doing nothing|r" end
        return "|cffffd100waiting...|r"
    end
    local now = GetTime()
    for _, e in ipairs(sim.rollLog) do -- oldest first: only the first one counts
        if e.name == name and now - e.time <= EARLY_ROLL_SECONDS then
            return string.format("rolled %d |cff888888(%ds)|r", e.roll, math.ceil(EARLY_ROLL_SECONDS - (now - e.time)))
        end
    end
    return ""
end

function WR:SimRefresh()
    local f, sim = self.simFrame, self.sim
    if not f or not f:IsShown() or not sim then return end
    f.sinceRefresh = 0
    local s = sim.session
    if s then
        f.start:Disable()
        f.endNow:Enable()
        f.status:SetText(string.format("%s: |cffffd100%ds|r left", #s.rounds == 0 and "Rolling" or ("Tie-break " .. #s.rounds),
            math.max(0, math.ceil(s.ends - GetTime()))))
    else
        f.start:Enable()
        f.endNow:Disable()
        f.status:SetText("|cff888888No roll running.|r")
    end
    for _, row in ipairs(f.rows) do
        local name = row.name or Me()
        row.penalty:SetText("|cffff6060" .. (PenaltyText(PenaltyFor(name, sim.wins)) or "") .. "|r")
        row.state:SetText(SimState(sim, name))
        if row.name then
            local hasAddon = SimHasAddon(sim, name)
            row.check:SetChecked(hasAddon)
            if s then row.check:Disable() else row.check:Enable() end
            local open = s and s.roster[name] and not s.results[name] and not s.passed[name]
            local kept = s and s.keep[name]
            local popup = (open and #s.rounds == 0 and hasAddon) or kept
            for key, b in pairs(row.buttons) do
                local on = (key == "roll") or (key == "nothing" and (open or kept) and not s.idle[name])
                    or ((key == "need" or key == "greed" or key == "pass") and popup)
                if on then b:Enable() else b:Disable() end
            end
        end
    end
end

function WR:ShowSimulator()
    if not self.simFrame then self:CreateSimFrame() end
    if not self.sim then self:SimReset() end
    local f = self.simFrame
    f:Show()
    f:Raise()
    f.logText:SetText(table.concat(self.sim.log, "\n"))
    f.logChild:SetHeight(f.logText:GetStringHeight() + 4)
    self:SimRefresh()
end

---------------------------------------------------------------------------
-- Changelog window (CHANGELOG.md, embedded by tools/embed-changelog.sh)
---------------------------------------------------------------------------

-- The newest "## x.y.z" heading in the embedded changelog.
local function ChangelogVersion()
    return ns.changelog and ns.changelog:match("\n## ([^\n]-)%s*\n")
end

-- The version used to decide whether the changelog should open on login.
-- A git checkout has no real version in the TOC, so it uses the newest changelog entry.
local function SeenVersionKey()
    local version = AddonVersion()
    if not version or version == "dev" then version = ChangelogVersion() end
    return version
end

-- Turns the changelog's Markdown into chat-style colored text.
local function FormatChangelog(markdown)
    local lines = {}
    for line in (markdown .. "\n"):gmatch("(.-)\r?\n") do
        line = line:gsub("|", "||")                                -- a lone | is an escape code in WoW
        line = line:gsub("%*%*(.-)%*%*", "|cffffffff%1|r")         -- **bold**
        line = line:gsub("`(.-)`", "|cff66ccff%1|r")               -- `code`
        if line:find("^# ") then
            -- The document title; the window has its own.
        elseif line:find("^## ") then
            if #lines > 0 then lines[#lines + 1] = "" end
            lines[#lines + 1] = "|cffffd100Version " .. line:sub(4) .. "|r"
        elseif line:find("^%s*[-*] ") then
            lines[#lines + 1] = line:gsub("^%s*[-*] ", "|cffffd100•|r ")
        elseif line:find("%S") then
            lines[#lines + 1] = line
        end
    end
    return table.concat(lines, "\n")
end

function WR:CreateChangelogFrame()
    local f = CreateFrame("Frame", "WeightedRollChangelog", UIParent, BACKDROP_TEMPLATE)
    f:SetSize(520, 440)
    f:SetPoint("CENTER")
    f:SetFrameStrata("FULLSCREEN_DIALOG") -- above the Settings window it's opened from
    f:SetToplevel(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetClampedToScreen(true)
    SkinWindow(f, "Weighted Roll ChangeLog")
    tinsert(UISpecialFrames, "WeightedRollChangelog") -- Escape closes it

    local scroll = CreateFrame("ScrollFrame", "WeightedRollChangelogScroll", f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 16, -42)
    scroll:SetPoint("BOTTOMRIGHT", -34, 14)

    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(450, 10)
    scroll:SetScrollChild(child)

    local text = child:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("TOPLEFT")
    text:SetWidth(450)
    text:SetJustifyH("LEFT")
    text:SetJustifyV("TOP")
    text:SetSpacing(3)
    text:SetText(ns.changelog and FormatChangelog(ns.changelog)
        or "The changelog didn't load.\n\nMake sure Changelog.lua is in the Interface\\AddOns\\WeightedRoll "
        .. "folder, then /reload.")
    child:SetHeight(text:GetStringHeight() + 4)

    f.scroll = scroll
    self.changelogFrame = f
end

function WR:ShowChangelog()
    if not self.changelogFrame then self:CreateChangelogFrame() end
    self.changelogFrame.scroll:SetVerticalScroll(0) -- newest entry first
    self.changelogFrame:Show()
    self.changelogFrame:Raise()
end

-- Opens the changelog once after the addon is updated. A new install just
-- remembers the version, so the first thing a new user sees isn't a changelog.
function WR:CheckChangelog(freshInstall)
    local version = SeenVersionKey()
    if not version or DB.seenVersion == version then return end
    DB.seenVersion = version
    if not freshInstall then
        C_Timer.After(3, function() WR:ShowChangelog() end)
    end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function SetNumber(key, value)
    if WR:SetOption(key, value) then
        Print(key .. " set to " .. DB[key] .. ".")
    else
        Print(key .. " must be a number >= " .. OPTION_BY_KEY[key].min .. ".")
    end
end

SLASH_WEIGHTEDROLL1 = "/wroll"
SLASH_WEIGHTEDROLL2 = "/wr"
SlashCmdList.WEIGHTEDROLL = function(input)
    local cmd, arg = (input or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
    if cmd == "" or cmd == "roll" then
        WR:StartRoll()
    elseif cmd == "on" then
        -- The text keeps its case: take it from the input as typed.
        local text = (input or ""):match("^%s*%S+%s+(.-)%s*$")
        if text and text ~= "" then WR:StartTextRoll(text) else WR:ShowRollOnBox() end
    elseif cmd == "show" then
        WR:ShowResults()
    elseif cmd == "reset" then
        WR:ResetWeights()
    elseif cmd == "options" or cmd == "config" then
        WR:OpenOptions()
    elseif cmd == "changelog" then
        WR:ShowChangelog()
    elseif cmd == "sim" or cmd == "simulate" then
        WR:ShowSimulator()
    elseif OPTION_BY_KEY[cmd] then
        SetNumber(cmd, arg)
    elseif cmd == "minimap" then
        WR:SetMinimapShown(DB.hideMinimap)
        Print("Minimap button " .. (DB.hideMinimap and "hidden" or "shown") .. ".")
    else
        Print("Commands:")
        Print("/wr  or  /wr roll - Chest roll for the group")
        Print("/wr on <text> - roll on something you name (no text opens a box)")
        Print("/wr show - show the results window")
        Print("/wr options - open the options panel (also in Esc > Options > AddOns)")
        Print("/wr changelog - show what's new in each version")
        Print("/wr sim - try a roll with made-up players (nothing is sent, weights don't change)")
        Print("/wr reset - reset everyone's weights (synced to the group)")
        Print("/wr step <n> - penalty added per win (now " .. DB.step .. ")")
        Print("/wr cap <n> - largest possible penalty (now " .. DB.cap .. ")")
        Print("/wr timeout <sec> - time to click Greed or Pass (now " .. DB.timeout .. ")")
        Print("/wr wait <sec> - wait for rolls when someone has to /roll by hand, if longer (now " .. DB.wait .. ")")
        Print("/wr fade <sec> - seconds the results popup stays up, 0 = until closed (now " .. DB.fade .. ")")
        Print("/wr minimap - show/hide the minimap button")
        Print("Move the results popup by dragging it, or in Edit Mode.")
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

WR:RegisterEvent("ADDON_LOADED")
WR:RegisterEvent("PLAYER_LOGIN")
WR:RegisterEvent("CHAT_MSG_ADDON")
WR:RegisterEvent("CHAT_MSG_SYSTEM")
WR:RegisterEvent("CHAT_MSG_LOOT")
WR:RegisterEvent("PLAYER_ENTERING_WORLD")
WR:RegisterEvent("GROUP_ROSTER_UPDATE")

WR:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON_NAME then return end
        self.freshInstall = WeightedRollDB == nil
        WeightedRollDB = WeightedRollDB or {}
        DB = WeightedRollDB
        for k, v in pairs(DEFAULTS) do
            if DB[k] == nil then DB[k] = v end
        end
        DB.wins = DB.wins or {}
        if DB.floor ~= nil and DB.timeout == 5 then DB.timeout = 10 end -- version 1's default
        if not DB.popupVersion then -- 2.7.0: the wait became time to click Greed or Pass
            if DB.timeout == 10 then DB.timeout = 30 end
            DB.popupVersion = 1
        end
        if DB.timeout < 5 then DB.timeout = 5 end -- the popup needs time to be answered
        DB.base, DB.floor = nil, nil -- settings from version 1
        DB.debug, DB.debugLog = nil, nil -- debug log from version 2.1.0
        DB.lootNeed, DB.lootGreed = nil, nil -- loot toggles from versions 2.4.0-2.5.0
        RegisterAddonMessagePrefix(PREFIX)
        BuildRollPattern()
        BuildLootPatterns()
        InstallChatFilters()
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        self:CreateMinimapButton()
        self:CreateOptionsPanel()
        self:HookEditMode()
        self:HookItemClicks()
        self:CheckChangelog(self.freshInstall)
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- Versions before 3.0 talked over a hidden "WRoll<number>" channel.
        -- Leave it if an older version joined it this session.
        local list = { GetChannelList() }
        for i = 2, #list, 3 do
            local name = list[i]
            if type(name) == "string" and not IsSecret(name) and name:match("^WRoll%d+$") then
                LeaveChannelByName(name)
            end
        end
        self:UpdateMembership()
    elseif event == "GROUP_ROSTER_UPDATE" then
        self:UpdateMembership()
    elseif event == "CHAT_MSG_ADDON" then
        if DB then self:OnAddonMessage(...) end
    elseif event == "CHAT_MSG_SYSTEM" then
        if DB then self:OnSystemMessage(...) end
    elseif event == "CHAT_MSG_LOOT" then
        if DB then self:OnLootMessage(...) end
    end
end)
