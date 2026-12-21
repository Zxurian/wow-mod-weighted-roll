local H = dofile("tools/test/harness.lua")

H.test("loads and starts a solo roll", function()
    local WR = H.load()
    WR:StartRoll()
    H.eq(H.randomRolls, 1, "solo rolls right away")
    H.ok(WR.session ~= nil, "a session is running")
end)

H.done()
