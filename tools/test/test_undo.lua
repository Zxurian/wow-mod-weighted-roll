local H = dofile("tools/test/harness.lua")

-- Runs a roll as Me that `winner` wins with a Greed 50; everyone else passes.
local function win(WR, winner)
    WR:StartRoll()
    local id = H.lastReqId()
    for _, n in ipairs(H.names) do
        if n == winner then
            if n == "Me Self" then
                WR:DoRoll(id, n, "G")
                H.roll(n, 50)
            else
                H.roll(n, 50)
                H.addon(n, "RES\t" .. id .. "\t50\t1\t100\tG")
            end
        elseif n == "Me Self" then
            WR:RecordPass(id, n)
        else
            H.addon(n, "PAS\t" .. id)
        end
    end
    H.runTimers()
    H.eq(WR.last.winner.name, winner, "setup: winner")
end

local function lastSta()
    local sta = H.sentOf("STA")
    return sta[#sta]
end

H.test("undo removes the win", function()
    local WR = H.addonGroup()
    win(WR, "Bob Smith")
    H.eq(WeightedRollDB.wins["Bob Smith"], 1)
    WR:UndoLast()
    H.eq(WeightedRollDB.wins["Bob Smith"], nil)
    H.ok(not lastSta():find("Bob Smith", 1, true), "synced weights no longer list Bob")
    H.ok(H.findChat("undid the last roll (the Chest, won by Bob Smith).", true), "undo announced")
    H.ok(WR.last.undone, "marked undone")
end)

H.test("undo restores removed level", function()
    local WR = H.addonGroup()
    WeightedRollDB.wins["Me Self"], WeightedRollDB.wins["Bob Smith"] = 1, 1
    win(WR, "Cat Jones")
    H.eq(WeightedRollDB.wins["Me Self"], nil, "setup: level removed")
    WR:UndoLast()
    H.eq(WeightedRollDB.wins["Me Self"], 1)
    H.eq(WeightedRollDB.wins["Bob Smith"], 1)
    H.eq(WeightedRollDB.wins["Cat Jones"], nil)
end)

H.test("undo keeps a later loot win", function()
    local WR = H.addonGroup()
    win(WR, "Bob Smith")
    WR:OnLootMessage("Cat Jones won: |cff9d9d9d|Hitem:1::::::::60:::::|h[Old Boot]|h|r")
    H.eq(WeightedRollDB.wins["Cat Jones"], 1, "setup: loot win counted")
    WR:UndoLast()
    H.eq(WeightedRollDB.wins["Cat Jones"], 1)
    H.eq(WeightedRollDB.wins["Bob Smith"], nil)
end)

H.test("undo skips members who left", function()
    local WR = H.addonGroup()
    WeightedRollDB.wins["Me Self"], WeightedRollDB.wins["Cat Jones"] = 1, 1
    win(WR, "Bob Smith")
    H.group({ "Me Self", "Bob Smith" })
    WR:UpdateMembership()
    WR:UndoLast()
    H.eq(WeightedRollDB.wins["Me Self"], 1)
    H.eq(WeightedRollDB.wins["Bob Smith"], nil)
    H.eq(WeightedRollDB.wins["Cat Jones"], nil)
end)

H.test("only once", function()
    local WR = H.addonGroup()
    win(WR, "Bob Smith")
    WR:UndoLast()
    local chats, wins = #H.chat, WeightedRollDB.wins["Me Self"]
    WR:UndoLast()
    H.eq(#H.chat, chats, "nothing posted")
    H.eq(WeightedRollDB.wins["Me Self"], wins)
end)

H.test("other player's REQ clears undo", function()
    local WR = H.addonGroup()
    win(WR, "Bob Smith")
    H.ok(WR.last.undo, "setup: undo available")
    H.addon("Bob Smith", "REQ\t999\t100\t5\t\t\t28")
    H.eq(WR.last.undo, nil)
end)

H.test("starting a new roll clears undo", function()
    local WR = H.addonGroup()
    win(WR, "Bob Smith")
    WR:StartRoll()
    H.eq(WR.last.undo, nil)
end)

H.test("no winner, no undo", function()
    local WR = H.addonGroup()
    WR:StartRoll()
    local id = H.lastReqId()
    WR:RecordPass(id, "Me Self")
    H.addon("Bob Smith", "PAS\t" .. id)
    H.addon("Cat Jones", "PAS\t" .. id)
    H.runTimers()
    H.ok(WR.last, "setup: roll finished")
    H.eq(WR.last.undo, nil)
end)

H.test("undo button follows the record", function()
    local WR = H.addonGroup()
    win(WR, "Bob Smith")
    WR:ShowResults()
    H.ok(WR.frame.undoButton:IsEnabled(), "enabled after a win")
    WR:UndoLast()
    H.ok(not WR.frame.undoButton:IsEnabled(), "disabled after undo")
end)

H.done()
