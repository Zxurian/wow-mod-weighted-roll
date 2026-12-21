local H = dofile("tools/test/harness.lua")

H.test("typed /roll with the popup open answers it as Greed", function()
    local WR = H.addonGroup({ "Bob Smith", "Me Self", "Cat Jones" })
    H.addon("Me Self", "SUB\t123\tchest\t")
    H.addon("Me Self", "REQ\t123\t100\t5\t\t\t28")
    H.ok(WR.greedPopup:IsShown(), "setup: popup open")
    H.roll("Bob Smith", 40)
    H.eq(H.sent[#H.sent], "RES\t123\t40\t1\t100\tG")
    H.ok(not WR.greedPopup:IsShown(), "popup closed")
end)

H.test("clicker's own typed /roll closes their popup", function()
    local WR = H.addonGroup()
    WR:StartRoll()
    H.deliver()
    H.ok(WR.greedPopup:IsShown(), "setup: popup open")
    H.roll("Me Self", 40)
    H.ok(not WR.greedPopup:IsShown(), "popup closed")
    H.eq(WR.session.results["Me Self"].kind, "G")
end)

H.test("fallback round doesn't wait for RES", function()
    local WR = H.addonGroup()
    H.sendFails = true
    WR:StartRoll()
    local s = WR.session
    WR:RecordPass(s.id, "Me Self")
    H.roll("Bob Smith", 40)
    H.roll("Cat Jones", 30)
    H.ok(WR.session == nil, "finished without waiting for RES")
    H.eq(WR.last.winner.name, "Bob Smith")
end)

H.test("multibyte text is cut by characters", function()
    local WR = H.addonGroup()
    local forty = string.rep("\195\169", 40) -- 40 x "é", 80 bytes
    WR:StartTextRoll(forty)
    H.eq(WR.session.subject.value, forty, "40 characters kept whole")
    WR.session = nil
    WR:StartTextRoll(string.rep("\195\169", 70))
    H.eq(WR.session.subject.value, string.rep("\195\169", 60), "cut to 60 characters")
end)

H.test("winner line with a long link stays under the chat limit", function()
    local WR = H.addonGroup({ "Me Self", "Bartholomew Featherstonehaugh", "Cat Jones" })
    local link = "|cffa335ee|Hitem:19019:" .. string.rep("1:", 60) .. "|h[" .. string.rep("X", 50) .. "]|h|r"
    WR:StartRoll({ kind = "item", value = link })
    local id = H.lastReqId()
    WR:RecordPass(id, "Me Self")
    H.roll("Bartholomew Featherstonehaugh", 50)
    H.addon("Bartholomew Featherstonehaugh", "RES\t" .. id .. "\t50\t1\t100\tN")
    H.addon("Cat Jones", "PAS\t" .. id)
    local winLine = H.findChat("wins", true)
    H.ok(winLine, "winner announced")
    for _, line in ipairs(H.chat) do H.ok(#line <= 255, "chat line too long (" .. #line .. ")") end
    H.ok(winLine:find("[" .. string.rep("X", 50) .. "]", 1, true), "item name kept")
end)

H.done()
