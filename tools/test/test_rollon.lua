local H = dofile("tools/test/harness.lua")

H.test("slash on keeps case", function()
    local WR = H.addonGroup()
    SlashCmdList.WEIGHTEDROLL("on Onyxia Head")
    H.ok(WR.session, "a roll started")
    H.eq(WR.session.subject.kind, "text")
    H.eq(WR.session.subject.value, "Onyxia Head")
end)

H.test("pipe and tab are replaced and long text cut", function()
    local WR = H.addonGroup()
    WR:StartTextRoll("a|b\tc" .. string.rep("x", 80))
    local v = WR.session.subject.value
    H.ok(not v:find("|", 1, true), "no pipe")
    H.ok(not v:find("\t", 1, true), "no tab")
    H.eq(#v, 60)
    H.ok(not H.chat[1]:find("|", 1, true), "chat start line has no pipe")
end)

H.test("blank text does nothing", function()
    local WR = H.addonGroup()
    WR:StartTextRoll("   ")
    H.eq(WR.session, nil)
end)

H.test("slash roll is chest", function()
    local WR = H.addonGroup()
    SlashCmdList.WEIGHTEDROLL("")
    H.eq(WR.session.subject.kind, "chest")
end)

H.test("slash on alone opens the box", function()
    local WR = H.addonGroup()
    SlashCmdList.WEIGHTEDROLL("on")
    H.eq(WR.session, nil)
    H.ok(WR.rollOnBox and WR.rollOnBox:IsShown(), "box shown")
end)

H.test("minimap clicks", function()
    local WR = H.addonGroup()
    local b = WR.minimapButton
    b:GetScript("OnClick")(b, "RightButton")
    H.ok(WR.rollOnBox and WR.rollOnBox:IsShown(), "right-click opens the box")
    H.eq(WR.session, nil)
    H.mods = { ctrl = true }
    b:GetScript("OnClick")(b, "LeftButton")
    H.ok(WR.frame and WR.frame:IsShown(), "ctrl-click shows results")
    H.eq(WR.session, nil)
    H.mods = {}
    b:GetScript("OnClick")(b, "LeftButton")
    H.eq(WR.session.subject.kind, "chest")
end)

H.test("enter in the box starts the roll", function()
    local WR = H.addonGroup()
    WR:ShowRollOnBox()
    local edit = WR.rollOnBox.edit
    edit:SetText("Black Lotus node")
    edit:GetScript("OnEnterPressed")(edit)
    H.eq(WR.session.subject.value, "Black Lotus node")
    H.ok(not WR.rollOnBox:IsShown(), "box closed")
end)

H.done()
