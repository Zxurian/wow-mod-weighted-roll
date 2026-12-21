local H = dofile("tools/test/harness.lua")
local LINK = "|cffa335ee|Hitem:19019::::::::60:::::|h[Shiny Sword]|h|r"

local function printed(text)
    for _, p in ipairs(H.prints) do
        if p:find(text, 1, true) then return true end
    end
end

H.test("ctrl-shift-left starts item roll", function()
    local WR = H.addonGroup()
    H.mods = { ctrl = true, shift = true }
    H.button = "LeftButton"
    HandleModifiedItemClick(LINK)
    H.ok(WR.session, "a roll started")
    H.eq(WR.session.subject.kind, "item")
    H.eq(WR.session.subject.value, LINK)
end)

H.test("extra alt does not fire", function()
    local WR = H.addonGroup()
    H.mods = { ctrl = true, shift = true, alt = true }
    HandleModifiedItemClick(LINK)
    H.eq(WR.session, nil)
end)

H.test("right button does not fire by default", function()
    local WR = H.addonGroup()
    H.mods = { ctrl = true, shift = true }
    H.button = "RightButton"
    HandleModifiedItemClick(LINK)
    H.eq(WR.session, nil)
end)

H.test("other settings fire", function()
    local WR = H.addonGroup()
    WeightedRollDB.clickMods, WeightedRollDB.clickButton = "ALT", "RightButton"
    H.mods = { alt = true }
    H.button = "RightButton"
    HandleModifiedItemClick(LINK)
    H.ok(WR.session, "a roll started")
end)

H.test("Off disables", function()
    local WR = H.addonGroup()
    WeightedRollDB.clickMods = "NONE"
    H.mods = {}
    HandleModifiedItemClick(LINK)
    H.eq(WR.session, nil)
end)

H.test("non-item link does not fire", function()
    local WR = H.addonGroup()
    H.mods = { ctrl = true, shift = true }
    HandleModifiedItemClick("|cff71d5ff|Hspell:133|h[Fireball]|h|r")
    H.eq(WR.session, nil)
end)

H.test("double hook call starts one roll quietly", function()
    local WR = H.addonGroup()
    H.mods = { ctrl = true, shift = true }
    HandleModifiedItemClick(LINK)
    HandleModifiedItemClick(LINK)
    H.eq(#H.sentOf("REQ"), 1)
    H.ok(not printed("already in progress"), "no second start attempt")
end)

H.test("hovered key rolls tooltip item", function()
    local WR = H.addonGroup()
    H.tooltipLink = LINK
    WeightedRoll_RollHovered()
    H.ok(WR.session, "a roll started")
    H.eq(WR.session.subject.value, LINK)
end)

H.test("hovered key with no item", function()
    local WR = H.addonGroup()
    WeightedRoll_RollHovered()
    H.eq(WR.session, nil)
    H.ok(printed("Hover over an item first."), "hint printed")
end)

H.test("binding names exist", function()
    H.addonGroup()
    H.eq(BINDING_HEADER_WEIGHTEDROLL, "Weighted Roll")
    H.eq(BINDING_NAME_WEIGHTEDROLL_HOVERED, "Roll for hovered item")
end)

H.test("restore defaults resets the hotkey", function()
    local WR = H.addonGroup()
    WeightedRollDB.clickMods, WeightedRollDB.clickButton = "ALT", "RightButton"
    WR:RestoreDefaultOptions()
    H.eq(WeightedRollDB.clickMods, "CTRL-SHIFT")
    H.eq(WeightedRollDB.clickButton, "LeftButton")
end)

H.done()
