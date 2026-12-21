-- Headless test harness for WeightedRoll.lua: stubs just enough of the WoW
-- API to load the addon and drive it through its own methods.
-- Run everything with: sh tools/test/run.sh

local H = {}
local ADDON_FILE = "WeightedRoll.lua"
local unpack = unpack or table.unpack

---------------------------------------------------------------------------
-- Frames: every unknown method is a no-op; a few are tracked.
---------------------------------------------------------------------------

local FrameMethods = {}
FrameMethods.__index = function(f, k)
    local m = FrameMethods[k]
    if m then return m end
    -- WoW methods are CamelCase; lowercase keys are the addon's own fields.
    if type(k) == "string" and k:match("^%u") then return function() end end
end

function FrameMethods.Show(f) f._shown = true end
function FrameMethods.Hide(f)
    f._shown = false
end
function FrameMethods.IsShown(f) return f._shown == true end
function FrameMethods.IsVisible(f) return f._shown == true end
function FrameMethods.SetShown(f, v) f._shown = v and true or false end
function FrameMethods.SetText(f, t) f._text = t end
function FrameMethods.GetText(f) return f._text end
function FrameMethods.SetScript(f, k, fn) f._scripts[k] = fn end
function FrameMethods.GetScript(f, k) return f._scripts[k] end
function FrameMethods.HookScript(f, k, fn)
    local old = f._scripts[k]
    f._scripts[k] = function(...) if old then old(...) end fn(...) end
end
function FrameMethods.GetFrameLevel() return 1 end
function FrameMethods.GetStringHeight() return 0 end
function FrameMethods.GetStringWidth() return 0 end
function FrameMethods.GetWidth() return 100 end
function FrameMethods.GetHeight() return 20 end
function FrameMethods.GetPoint() return "CENTER", nil, "CENTER", 0, 0 end
function FrameMethods.GetCenter() return 0, 0 end
function FrameMethods.GetEffectiveScale() return 1 end
function FrameMethods.GetVerticalScrollRange() return 0 end
function FrameMethods.IsMouseOver() return false end
function FrameMethods.HasFocus() return false end
function FrameMethods.SetChecked(f, v) f._checked = v end
function FrameMethods.GetChecked(f) return f._checked end
function FrameMethods.Enable(f) f._disabled = false end
function FrameMethods.Disable(f) f._disabled = true end
function FrameMethods.IsEnabled(f) return not f._disabled end
function FrameMethods.SetEnabled(f, v) f._disabled = not v end
function FrameMethods.GetAlpha() return 1 end
function FrameMethods.SetTexture(f, t) f._texture = t end
function FrameMethods.GetTexture(f) return f._texture end
function FrameMethods.SetVertexColor(f, r, g, b) f._color = { r, g, b } end
function FrameMethods.GetName(f) return f._name end
local function NewFrame(name)
    local f = setmetatable({ _scripts = {}, _name = name }, FrameMethods)
    return f
end
for _, k in ipairs({ "CreateTexture", "CreateFontString", "GetThumbTexture", "GetNormalTexture",
                     "GetHighlightTexture", "GetPushedTexture", "CreateAnimationGroup", "CreateAnimation" }) do
    FrameMethods[k] = function() return NewFrame() end
end
function FrameMethods.Click(f, button)
    local fn = f._scripts.OnClick
    if fn then fn(f, button or "LeftButton") end
end

---------------------------------------------------------------------------
-- Globals
---------------------------------------------------------------------------

local function strsplit(sep, str, limit)
    local out, start = {}, 1
    while true do
        if limit and #out == limit - 1 then out[#out + 1] = str:sub(start) break end
        local i = str:find(sep, start, true)
        if not i then out[#out + 1] = str:sub(start) break end
        out[#out + 1] = str:sub(start, i - 1)
        start = i + 1
    end
    return unpack(out)
end

local BASE_GLOBALS = {}
local function Reset()
    H.now = 1000000
    H.sent, H.chat, H.prints, H.timers, H.frames = {}, {}, {}, {}, {}
    H.randomRolls = 0
    H.mods = {}
    H.button = "LeftButton"
    H.itemInfo = {}
    H.itemLoads = {}
    H.tooltipLink = nil
    H.names = nil
    H.delivered = 0
    H.sendFails = false

    local G = _G
    G.WeightedRollDB = nil
    G.SlashCmdList = {}
    G.StaticPopupDialogs = {}
    G.UISpecialFrames = {}
    G.YES, G.NO = "Yes", "No"
    G.RANDOM_ROLL_RESULT = "%s rolls %d (%d-%d)"
    G.UNKNOWNOBJECT = "Unknown"
    G.issecretvalue = nil
    G.strsplit = strsplit
    G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
    G.tinsert = table.insert
    G.Enum = nil
    G.ITEM_QUALITY_COLORS = {
        [0] = { r = .6, g = .6, b = .6, hex = "|cff9d9d9d" },
        [1] = { r = 1, g = 1, b = 1, hex = "|cffffffff" },
        [2] = { r = .1, g = 1, b = 0, hex = "|cff1eff00" },
        [3] = { r = 0, g = .4, b = .9, hex = "|cff0070dd" },
        [4] = { r = .6, g = .2, b = .9, hex = "|cffa335ee" },
        [5] = { r = 1, g = .5, b = 0, hex = "|cffff8000" },
    }

    G.CreateFrame = function(_, name)
        local f = NewFrame(name)
        H.frames[#H.frames + 1] = f
        if name then G[name] = f end
        return f
    end
    G.UIParent = NewFrame("UIParent")
    G.Minimap = NewFrame("Minimap")
    G.GameTooltip = NewFrame("GameTooltip")
    G.GameTooltip.GetItem = function()
        if H.tooltipLink then return "item", H.tooltipLink end
    end
    G.GameTooltip.IsShown = function() return H.tooltipLink ~= nil or G.GameTooltip._shown == true end
    G.TooltipUtil = nil
    G.DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg) H.prints[#H.prints + 1] = msg end }
    G.ChatFrame_AddMessageEventFilter = function() end
    G.StaticPopup_Show = function(which, a) H.staticPopup = { which = which, arg = a } end
    G.Settings = {
        RegisterCanvasLayoutCategory = function() return { ID = 1, GetID = function() return 1 end } end,
        RegisterAddOnCategory = function() end,
        OpenToCategory = function() H.optionsOpened = true end,
    }
    G.EventRegistry = { RegisterCallback = function() end }
    G.C_AddOns = { GetAddOnMetadata = function() return nil end }
    G.C_Texture = nil
    G.C_ChatInfo = {
        SendAddonMessage = function(prefix, msg, channel)
            if H.sendFails then return false end
            H.sent[#H.sent + 1] = msg
            return true
        end,
        RegisterAddonMessagePrefix = function() return true end,
    }
    G.SendChatMessage = function(msg, channel)
        assert(not msg:find("|[^cHhrT|]"), "invalid escape in chat: " .. msg)
        H.chat[#H.chat + 1] = msg
    end
    G.C_Timer = {
        After = function(sec, fn) H.timers[#H.timers + 1] = { at = H.now + (sec or 0), fn = fn } end,
    }
    G.GetServerTime = function() return math.floor(H.now) end
    G.GetTime = function() return H.now end
    G.RandomRoll = function() H.randomRolls = H.randomRolls + 1 end
    G.IsInGroup = function() return H.names ~= nil and #H.names > 1 end
    G.IsInRaid = function() return false end
    G.GetNumGroupMembers = function() return H.names and #H.names or 0 end
    G.GetNumSubgroupMembers = function() return H.names and (#H.names - 1) or 0 end
    G.UnitName = function(unit)
        local list = H.names or { H.me }
        local name
        if unit == "player" then name = list[1]
        else
            local i = tonumber(unit:match("^party(%d+)$"))
            name = i and list[i + 1]
        end
        if not name then return nil end
        local first, last = name:match("^(%S+) (.+)$")
        if first then return first, last end
        return name
    end
    G.GetNormalizedRealmName = function() return "Forever" end
    G.GetRealmName = function() return "Forever" end
    G.GetChannelList = function() return end
    G.LeaveChannelByName = function() end
    G.IsAltKeyDown = function() return H.mods.alt == true end
    G.IsControlKeyDown = function() return H.mods.ctrl == true end
    G.IsShiftKeyDown = function() return H.mods.shift == true end
    G.IsModifiedClick = function() return false end
    G.GetMouseButtonClicked = function() return H.button end
    G.HandleModifiedItemClick = function() return false end
    G.hooksecurefunc = function(name, fn)
        local orig = G[name] or function() end
        G[name] = function(...)
            local r = { orig(...) }
            fn(...)
            return unpack(r)
        end
    end
    local function itemInfo(link)
        local i = H.itemInfo[link]
        if not i then return nil end
        -- name, link, quality, level, minLevel, type, subType, stack, equipLoc, icon
        return i[1], link, i[2], 1, 1, "Weapon", "Sword", 1, "", i[3]
    end
    G.GetItemInfo = itemInfo
    G.C_Item = { GetItemInfo = itemInfo }
    G.Item = {
        CreateFromItemLink = function(_, link)
            return {
                ContinueOnItemLoad = function(_, fn)
                    if H.itemInfo[link] then fn() return end
                    H.itemLoads[link] = H.itemLoads[link] or {}
                    table.insert(H.itemLoads[link], fn)
                end,
            }
        end,
    }
end

---------------------------------------------------------------------------
-- Driving the addon
---------------------------------------------------------------------------

-- Sets the group. names[1] is the player; nil or one name = solo.
function H.group(names)
    H.names = names
    H.me = names and names[1] or H.me
end

-- Loads a fresh copy of the addon as `me` (default "Me Self") and logs in.
function H.load(me, names)
    Reset()
    H.me = me or "Me Self"
    if names then H.group(names) end
    local chunk = assert(loadfile(ADDON_FILE))
    chunk("WeightedRoll", {})
    local WR = H.frames[1]
    H.WR = WR
    local onEvent = WR:GetScript("OnEvent")
    onEvent(WR, "ADDON_LOADED", "WeightedRoll")
    onEvent(WR, "PLAYER_LOGIN")
    -- Drop login timers (changelog etc.) so tests start clean.
    H.timers = {}
    return WR
end

function H.addon(sender, msg)
    H.WR:OnAddonMessage("WRoll", msg, "PARTY", sender)
end

function H.roll(name, n, lo, hi)
    H.WR:OnSystemMessage(string.format("%s rolls %d (%d-%d)", name, n, lo or 1, hi or 100))
end

-- Runs queued timers in time order. `limit` (seconds from now) stops at
-- timers due later than that; nil runs everything.
function H.runTimers(limit)
    local stopAt = limit and (H.now + limit) or math.huge
    for _ = 1, 10000 do
        local best, bi
        for i, t in ipairs(H.timers) do
            if t.at <= stopAt and (not best or t.at < best.at) then best, bi = t, i end
        end
        if not best then return end
        table.remove(H.timers, bi)
        if best.at > H.now then H.now = best.at end
        best.fn()
    end
    error("timers never settled")
end

-- Fires the load callbacks for an item that wasn't cached.
function H.loadItem(link, info)
    H.itemInfo[link] = info
    for _, fn in ipairs(H.itemLoads[link] or {}) do fn() end
    H.itemLoads[link] = nil
end

-- Messages in H.sent that start with `cmd`.
function H.sentOf(cmd)
    local out = {}
    for _, m in ipairs(H.sent) do
        if m:sub(1, #cmd + 1) == cmd .. "\t" or m == cmd then out[#out + 1] = m end
    end
    return out
end

-- Delivers our own sent addon messages back to us, as the game does for
-- group addon messages. Only messages not delivered yet.
function H.deliver()
    H.delivered = H.delivered or 0
    while H.delivered < #H.sent do
        H.delivered = H.delivered + 1
        H.addon(H.me, H.sent[H.delivered])
    end
end

-- Loads as names[1] in a group where every other member has the addon.
function H.addonGroup(names, proto)
    names = names or { "Me Self", "Bob Smith", "Cat Jones" }
    local WR = H.load(names[1], names)
    for i = 2, #names do H.addon(names[i], "HEY\t" .. i .. "\t" .. (proto or "5")) end
    H.timers, H.sent, H.delivered = {}, {}, 0
    return WR
end

-- The id of the last REQ we sent.
function H.lastReqId()
    local reqs = H.sentOf("REQ")
    local last = reqs[#reqs]
    return last and last:match("^REQ\t([^\t]+)")
end

function H.findChat(pattern, plain)
    for _, line in ipairs(H.chat) do
        if line:find(pattern, 1, plain) then return line end
    end
end

---------------------------------------------------------------------------
-- Assertions
---------------------------------------------------------------------------

local failed = false

function H.eq(a, b, msg)
    if a ~= b then
        error((msg and (msg .. ": ") or "") .. "expected " .. tostring(b) .. ", got " .. tostring(a), 2)
    end
end

function H.ok(v, msg)
    if not v then error(msg or "expected true", 2) end
end

function H.test(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        print("ok " .. name)
    else
        failed = true
        print("FAIL " .. name .. ": " .. tostring(err))
    end
end

function H.done()
    os.exit(failed and 1 or 0)
end

return H
