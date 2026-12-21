local H = dofile("tools/test/harness.lua")

local realRandom = math.random
local function fixedRolls(f)
    math.random = function(a, b) if a then return 50 end return 0.5 end
    local ok, err = pcall(f)
    math.random = realRandom
    if not ok then error(err, 0) end
end

local function logHas(WR, text)
    for _, line in ipairs(WR.sim.log) do
        if line:find(text, 1, true) then return true end
    end
end

local PLAYERS = { "Sim Ashby", "Sim Brook", "Sim Corrin", "Sim Dace" }

local function setup()
    local WR = H.load()
    WR:ShowSimulator()
    for _, n in ipairs(PLAYERS) do WR:SimSetAddon(n, true) end
    return WR
end

H.test("sim need beats greed", function()
    fixedRolls(function()
        local WR = setup()
        WR:SimStart()
        local id = WR.sim.session.id
        WR:SimAction("Sim Ashby", "need")
        WR:SimAction("Sim Brook", "greed")
        WR:SimAction("Sim Corrin", "greed")
        WR:SimAction("Sim Dace", "greed")
        WR:SimAnswerMine(id, nil)
        H.ok(WR.sim.session == nil, "round finished")
        H.ok(logHas(WR, "Sim Ashby wins the Chest (Need)"), "Ashby wins with Need")
    end)
end)

H.test("sim early roller keeps roll", function()
    fixedRolls(function()
        local WR = setup()
        WR:SimAction("Sim Brook", "roll")
        WR:SimStart()
        H.ok(WR.sim.session.keep["Sim Brook"], "Brook must choose")
        WR:SimAction("Sim Brook", "need")
        H.ok(logHas(WR, "keeping their roll 50"), "logged")
        H.eq(WR.sim.session.results["Sim Brook"].kind, "N")
        H.eq(WR.sim.session.keep["Sim Brook"], nil)
    end)
end)

H.test("sim kept roll pass withdraws", function()
    fixedRolls(function()
        local WR = setup()
        WR:SimAction("Sim Brook", "roll")
        WR:SimStart()
        WR:SimAction("Sim Brook", "pass")
        H.eq(WR.sim.session.results["Sim Brook"], nil)
        H.ok(WR.sim.session.passed["Sim Brook"], "passed")
    end)
end)

H.test("sim popup for my own early roll is kept", function()
    fixedRolls(function()
        local WR = setup()
        WR:SimAction("Sim Ashby", "roll")
        WR.sim.rollLog[#WR.sim.rollLog + 1] = { name = "Me Self", roll = 77, time = GetTime() }
        WR:SimStart()
        H.eq(WR.greedPopup.kept, 77)
        WR:AnswerPopup("N")
        H.eq(WR.sim.session.results["Me Self"].kind, "N")
    end)
end)

H.done()
