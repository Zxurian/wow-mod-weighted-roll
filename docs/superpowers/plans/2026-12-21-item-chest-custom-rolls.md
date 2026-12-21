# Item, Chest and "Rolling on…" Rolls Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every weighted roll says what it's for (an item, a chest, or typed text). The popup gets Need / Greed / Pass, with Need beating Greed. An item hotkey and new minimap actions start rolls, and the roll's starter can undo the last roll.

**Architecture:** Everything stays in `WeightedRoll.lua`, plus a new `Bindings.xml`.
- **Subject:** a roll's subject travels in a new `SUB` message sent before `REQ`.
- **Need / Greed:** each result gets `kind = "N" | "G"`. `RES` gets a kind field, and a new `KND` message sets the kind for kept early rolls.
- **Ranking:** `BuildRound` sorts Need before Greed, so the existing "list[1] wins, tie on list[1]/list[2]" logic keeps working for the real roll and the simulator.
- **Undo:** reverses the recorded change and syncs with `STA`.

**Tech Stack:** WoW: Forever addon (interface 16001, Mainline API), Lua 5.1. There's no test framework today. Task 1 adds a headless Lua 5.1 harness with stubbed WoW API, run in Docker.

**Spec:** `docs/superpowers/specs/2026-12-21-item-chest-custom-rolls-design.md`

## Global Constraints

- `PROTO = "5"`.
- The default item hotkey is Ctrl+Shift + Left-click: `DB.clickMods = "CTRL-SHIFT"`, `DB.clickButton = "LeftButton"`.
- **Popup titles:**
  - Item: the item name in its quality color.
  - Chest: `Rolling for Chest`.
  - Text: `Rolling on <text>`.
  - The second line is `from <Short(initiator)>`, or `Your roll: <n> (kept)` for an early roller. The simulator shows `Simulated roll`.
- **Chat start line:**
  - `[Weighted Roll] Rolling for <item link>`
  - `[Weighted Roll] Rolling for Chest`
  - `[Weighted Roll] Rolling on <text>`
- **Winner line:**
  - `<name> wins <subject> (<Need|Greed>) with <score>[ (rolled <roll>, -<pen>)]!`
  - The subject is the link, `the Chest`, or the text.
  - Tie-break wording as today: `wins the tie-break for <subject>`.
- **Roll list in chat:** `Bob [67 (87-20) Need]`. Greed rolls carry no tag.
- **"Rolling on…" text:** max 60 characters. `|` is replaced with `/`. Text that is empty or only spaces is ignored.
- **Players without the addon, and chat rolls:** count as Greed. An addon user's chat roll is Greed until their `RES` sets the kind.
- **Early rollers with the addon:**
  - They get the popup in kept mode. Need or Greed sends `KND`, and Pass withdraws the roll.
  - Timing out keeps the roll as Greed.
  - The round waits for their answers.
- **Undo:** only the roll's starter, only the latest roll, once.
  - Any new roll (ours, or a `REQ` from anyone else) clears it.
  - It's greyed out when the roll had no winner.
  - It posts `[Weighted Roll] <me> undid the last roll (<subject>, won by <winner>).`
- **Minimap button:**
  - Left-click starts a Chest roll.
  - Right-click opens the "Rolling on…" box.
  - Shift-click opens the options.
  - Ctrl-click toggles the results.
- **Slash:**
  - `/wr` and `/wr roll` start a Chest roll.
  - `/wr on <text>` keeps the case of the text. With no text it opens the box.
- **Version 3.2.0.**
  - Work on branch `item-rolls`. Squash it into one commit on `main`, `Item, chest and "Rolling on" rolls; Need/Greed; undo (3.2.0)`.
  - Push and tag only after the user has tested in-game.
- **Syntax check:** `sh tools/test/run.sh` must run `luac5.1 -p` on `WeightedRoll.lua` and `Changelog.lua` first. Expected output: `syntax ok` and then all tests `ok`.

## Review Focus

1. **Typed text with `|` or over 60 characters:** the text is cleaned before it's sent. `SendChatMessage` never gets an invalid escape. *(Task 6 test)*
2. **A receiver hasn't cached the item yet:** the popup shows a placeholder and fills in the icon and name once the item loads. There's no nil error. *(Task 4 test)*
3. **An addon user's chat `/roll` arrives before their `RES`, or after it:** the stored kind ends up as the RES kind either way. *(Task 2 tests)*
4. **Everyone rolled early:** the round doesn't end at once. It ends when every addon user has answered, or at the round timer, with unanswered kept rolls as Greed. *(Task 3 test)*
5. **Undo after a member left or a loot win:** the loot win stays. Only members still in the group get the level back. A `REQ` from someone else turns undo off. *(Task 7 tests)*

---

### Task 1: Headless test harness

**Files:**
- Create: `tools/test/wow_stub.lua`, `tools/test/harness.lua`, `tools/test/run.sh`, `tools/test/test_smoke.lua`
- `tools/` is already in `.pkgmeta`'s ignore list, so none of this ships.

**Interfaces:**
- **Produces** `H` (from `dofile("tools/test/harness.lua")`):
  - `H.load()`: resets the globals, loads `WeightedRoll.lua` as `loadfile(path)("WeightedRoll", {})`, and fires `ADDON_LOADED` and `PLAYER_LOGIN`. Returns `WR`, which is the first frame `CreateFrame` made.
  - `H.group(names)`: names[1] is the player. Sets `IsInGroup` and party units. An empty or nil list means solo.
  - `H.addon(sender, msg)`: calls `WR:OnAddonMessage("WRoll", msg, "PARTY", sender)`.
  - `H.roll(name, n, lo, hi)`: fires a system message, `"<name> rolls <n> (<lo or 1>-<hi or 100>)"`.
  - `H.runTimers()`: runs every queued `C_Timer.After` callback, including ones queued while running.
  - `H.sent`: a list of addon message strings.
  - `H.chat`: a list of group chat lines.
  - `H.prints`: a list of local chat lines.
  - `H.randomRolls`: the number of `RandomRoll` calls.
  - `H.mods = { alt, ctrl, shift }` and `H.button`: feed the `Is*KeyDown` functions and `GetMouseButtonClicked`.
  - `H.itemInfo[link] = { name, quality, icon }` feeds the item APIs. A link that isn't listed acts as not cached.
  - `H.test(name, fn)` and `H.eq(a, b, msg)`: print `ok <name>`, or `FAIL <name>: <msg>` and set the exit code to 1.
- **Stub frames:** any unknown method is a no-op returning nil. These are tracked:
  - `Show`, `Hide` and `IsShown`.
  - `SetText` and `GetText`.
  - `SetScript` and `GetScript`.
  - `GetFrameLevel()` returns 1, and `GetStringHeight()` returns 0.
  - `GetPoint()` returns `"CENTER", nil, "CENTER", 0, 0`.
- **Stub globals:**
  - `hooksecurefunc(name, fn)` post-hooks the global.
  - `GameTooltip`, `UISpecialFrames`, `StaticPopupDialogs`, `StaticPopup_Show`, `Minimap`, `UIParent`, `Settings` and `EventRegistry` are all stubs.
  - `GetServerTime()` and `GetTime()` return a controllable `H.now`.
  - `UnitName(unit)` splits `"First Last"` into two values, as Forever does.

- [ ] **Step 1: Write `run.sh`.** It copies the repo into the scratch dir, then runs `docker run --rm -v <copy>:/src:ro -w /src alpine:3.20 sh -c 'apk add -q lua5.1 >/dev/null && luac5.1 -p WeightedRoll.lua Changelog.lua && echo "syntax ok" && for t in tools/test/test_*.lua; do lua5.1 "$t" || exit 1; done'`.
- [ ] **Step 2: Write `test_smoke.lua`.**
  - `H.test("loads and starts a solo roll", ...)`:
    1. `H.load()`, then `WR:StartRoll()`.
    2. Assert `H.randomRolls == 0`, because a solo first round shows the popup.
    3. Assert `WR.session ~= nil`.
- [ ] **Step 3: Run `sh tools/test/run.sh`.** Expected: `syntax ok`, `ok loads and starts a solo roll`. Fix the stubs until the current addon loads with no change to `WeightedRoll.lua`.
- [ ] **Step 4: Branch and commit.** Run `git checkout -b item-rolls`, then commit `tools/test` as "Test harness for WeightedRoll.lua".

### Task 2: Need / Greed results, ranking and protocol

**Files:**
- Modify: `WeightedRoll.lua`:
  - `PROTO` (line 35)
  - `RecordResult` (438)
  - `BuildRound` (486)
  - `Finish` (510)
  - `RollText`, `ChatRollText` and `Announce` (603-653)
  - `DoRoll` (666)
  - `OnSystemMessage` (1013)
  - the `RES` branch of `OnAddonMessage` (993)
  - `AddRoundLines` (1304)
  - `SimFinish`'s tie check (2017)
- Test: `tools/test/test_needgreed.lua`

**Interfaces:**
- **Produces:**
  - `WR:DoRoll(id, initiator, kind)` stores `self.pending.kind`. `kind` defaults to `"G"`.
  - `WR:RecordResult(id, name, roll, kind)`:
    - In a tie-break round (`s.kinds` set), the kind is `s.kinds[name]`.
    - Otherwise it's the given `kind`, or `"G"` when none is given.
    - It stores `results[name] = { roll, penalty, score, kind }`.
  - `WR:SetKind(id, name, kind)` changes an existing result's kind, and is ignored if there's no result.
  - **RES format:** `RES\t<id>\t<roll>\t1\t100\t<N|G>`. When the clicker receives it:
    - If no result is stored yet, call `RecordResult` with that kind.
    - Otherwise, if the stored roll equals the RES roll, call `SetKind`.
  - **`OnSystemMessage`:** when the roller is `Me()` and `self.pending.id == s.id`, pass `self.pending.kind` to `RecordResult`.
  - **`BuildRound`:**
    - Each list entry carries `kind`.
    - Sort order: Need before Greed, then score, then roll, then name.
    - The round gets `need = true` when any entry is Need.
  - **Tie check:** in `Finish` and `SimFinish`, a tie is `list[2] and list[2].kind == list[1].kind and list[2].score == list[1].score`. The tied set takes only entries with `list[1].kind`.
  - **Tie-break rounds:** `StartRound` gets an optional third argument, `kinds` (name → kind), which is stored as `s.kinds`. `Finish` passes the tied players' kinds.
  - **`AddRoundLines` and `ChatRollText`:**
    - Need entries get ` Need`, as `Bob [67 (87-20) Need]`. The results window adds `|cff40c0ffNeed|r`.
    - When a round had Need, Greed entries in the results window show `|cff888888Greed|r`.

- [ ] **Step 1: Write the failing tests** in `test_needgreed.lua`. Every test starts with `H.group({"Me Self","Bob Smith","Cat Jones"})`, and all three have the addon (`HEY` with `PROTO` 5 sent from each). Run `WR:StartRoll()`, then:
  - `"need beats a higher greed"`:
    - Me rolls 20 with pending kind N.
    - Bob's RES is 90 G, and Cat passes.
    - After `H.runTimers()`, assert `WR.last.winner.name == "Me Self"` and `WR.last.winner.kind == "N"`.
  - `"chat roll before RES gets RES kind"`:
    - `H.roll("Bob Smith", 50)`, then `H.addon("Bob Smith", "RES\t"..id.."\t50\t1\t100\tN")`.
    - Assert `WR.session.results["Bob Smith"].kind == "N"`.
  - `"RES before chat roll keeps kind"`:
    - RES 50 N first, then `H.roll("Bob Smith", 50)`.
    - The kind is `"N"`, and the roll value is 50.
  - `"player without addon counts as greed"`:
    - Cat has no `HEY`, then `H.roll("Cat Jones", 99)`.
    - The kind is `"G"`.
  - `"need tie only re-rolls needers"`:
    - Me N 50, Bob N 50, Cat G 50.
    - The tie-break `REQ` `only` field lists exactly Me and Bob.
    - The tie-break session's `s.kinds["Bob Smith"] == "N"`.
  - `"chat line tags need"`: after a finished roll, `H.chat` contains a line matching `"%[%d+ %(%d+%-%d+%) Need%]"` or `"%[%d+ Need%]"`.
- [ ] **Step 2: Run the tests.** Expected: FAIL. The `kind` fields are nil, and `need beats...` picks Bob.
- [ ] **Step 3: Implement** the Interfaces above and bump `PROTO` to `"5"`. `DoRoll`'s existing callers pass `"G"`, and Task 4 wires up Need.
- [ ] **Step 4: Run `sh tools/test/run.sh`.** Expected: all tests `ok`.
- [ ] **Step 5: Commit** as "Need/Greed kinds, Need-first ranking, RES kind field".

### Task 3: Subjects on the wire, and kept early rolls

**Files:**
- Modify: `WeightedRoll.lua`:
  - `StartRoll` and `StartRound` (293-408)
  - `RecordPass` and `CheckDone` (447-461)
  - `Finish` (store the subject on `self.last`)
  - `Announce`
  - the `REQ`, `PAS`, `SUB` and `KND` branches of `OnAddonMessage`
- Test: `tools/test/test_subject.lua`

**Interfaces:**
- **Consumes:** `RecordResult` and `SetKind` from Task 2.
- **Produces:**
  - **Subject:** `{ kind = "item"|"chest"|"text", value = string|nil }`.
  - **`WR:StartRoll(subject)`:**
    - `nil` means `{ kind = "chest" }`.
    - The session and `self.last` carry `subject`, and tie-break rounds keep it.
  - **`SubjectLabel(subject)`** (local): returns the link, `"the Chest"`, the text, or `nil` when there's no subject.
  - **`StartLine(subject)`** (local) returns the chat start line from Global Constraints. The first round posts it with `Say` before anything else.
  - **`SUB\t<id>\t<kind>\t<value or "">`:**
    - Sent after the `PEN` messages and before `REQ`, first round only.
    - Receivers store it in `self.subjects[id]`. `REQ` reads it and clears it.
    - If it's missing, the popup gets `nil` as its subject.
  - **REQ `skip` field:** entries are `Name=87`, under the same 196-character budget.
  - **REQ receivers:**
    - If `Me()` is in `skip` with a roll, call `WR:ShowGreedPopup(id, sender, seconds, nil, subject, keptRoll)`.
    - Otherwise call `ShowGreedPopup(id, sender, seconds, nil, subject)`.
  - **`s.keep`:** a set of early rollers who have the addon and haven't confirmed yet. Early rollers without the addon are never in it.
    - The initiator's own early roll is also in `keep`, and the initiator's own popup opens in kept mode.
  - **`KND\t<id>\t<N|G>`:**
    - On the clicker, call `SetKind(id, sender, kind)` and remove sender from `s.keep`. Then run `CheckDone`.
    - It's also used locally for the initiator's own answer: `WR:ConfirmKept(id, name, kind)`.
  - **`RecordPass(id, name)`:** when `s.keep[name]`, it first removes `results[name]` and `keep[name]`, then marks the player passed.
  - **`CheckDone`:** also requires `next(s.keep) == nil`.
  - **The "everyone already rolled" shortcut:** it only fires when `s.keep` is empty.
  - **Old-protocol fallback** (Send failed): early rollers count as Greed with no popup, as today. `keep` stays empty.
  - **`Announce`:**
    - The winner line uses `SubjectLabel` and the winner's kind (see Global Constraints).
    - With no subject it keeps today's wording, plus the kind.
  - **`AddRoundLines`:** starts with a gold subject header (`Rolling for <link>`, `Rolling for Chest` or `Rolling on <text>`) before the Winner line.

- [ ] **Step 1: Write the failing tests** in `test_subject.lua`, using the three-player addon group from Task 2:
  - `"item roll sends SUB before REQ"`:
    - Call `WR:StartRoll({kind="item", value=LINK})`.
    - In `H.sent`, a `SUB\t<id>\titem\t<LINK>` entry comes before the `REQ\t<id>` entry.
    - `H.chat[1] == "[Weighted Roll] Rolling for " .. LINK`.
  - `"chest is the default subject"`:
    - Call `WR:StartRoll()`.
    - `H.chat[1] == "[Weighted Roll] Rolling for Chest"`, and the SUB kind is `chest`.
  - `"receiver passes subject to popup"`:
    - Load as Bob. Run `H.addon("Me Self", SUB...)`, then `H.addon("Me Self", REQ...)`.
    - `WR.greedPopup.subject.kind == "item"`.
  - `"early roller gets kept popup and KND sets kind"`:
    - `H.roll("Bob Smith", 87)` before `StartRoll`.
    - The REQ skip field contains `Bob Smith=87`.
    - `H.addon("Bob Smith", "KND\t"..id.."\tN")` gives `results["Bob Smith"].kind == "N"`, and `keep["Bob Smith"] == nil`.
  - `"early roller pass withdraws roll"`: PAS from Bob gives `results["Bob Smith"] == nil`, and `passed["Bob Smith"] == true`.
  - `"everyone early waits for answers"`:
    - All three roll early, then `StartRoll`.
    - `WR.session ~= nil` right after `H.runTimers()` with a zero delay only.
    - After `KND` from Bob and Cat and `WR:ConfirmKept(id, "Me Self", "G")`, the session is finished.
  - `"unanswered kept roll stays greed"`:
    - Bob rolls early and never answers.
    - Run all timers.
    - Bob is in `WR.last.rounds[1].list` with kind `"G"`.
  - `"winner line names subject and kind"`: `H.chat` contains `"wins " .. LINK .. " (Need) with"`.
- [ ] **Step 2: Run the tests.** Expected: FAIL.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run `sh tools/test/run.sh`.** Expected: all tests `ok`, including Task 2's.
- [ ] **Step 5: Commit** as "Roll subjects (SUB), kept early rolls (KND)".

### Task 4: Popup with Need, subject display and kept mode

**Files:**
- Modify: `WeightedRoll.lua`: `CreateGreedPopup`, `ShowGreedPopup`, `AnswerPopup` and `HideGreedPopup` (772-910)
- Test: `tools/test/test_popup.lua`

**Interfaces:**
- **Consumes:** the subject (Task 3), `DoRoll(id, initiator, kind)` (Task 2), `ConfirmKept` and `KND` (Task 3).
- **Produces:**
  - **`WR:ShowGreedPopup(id, initiator, seconds, sim, subject, keptRoll)`** sets `f.subject` and `f.kept`.
  - **Title:**
    - Item: the name in its quality color, from `GetItemInfo(link)` (or `C_Item.GetItemInfo`).
    - Chest: `Rolling for Chest`.
    - Text: `Rolling on <text>`.
    - No subject: `Weighted Roll`.
  - **`f.from`:** a new small font string under the title, with the text from Global Constraints.
  - **Icon:**
    - Item: the item icon.
    - Chest: `Interface\Icons\INV_Box_02`.
    - Text, or no subject: `Interface\Icons\INV_Misc_Dice_01`.
    - For items, the border's vertex color is `ITEM_QUALITY_COLORS[q]`, when present.
  - **Icon hover:**
    - Item: `GameTooltip:SetHyperlink(link)`.
    - Otherwise: the current text tooltip.
  - **Uncached items:**
    - The title shows the link's bracket text, taken from the link.
    - Fill in the icon and color when the item loads: `Item:CreateFromItemLink(link):ContinueOnItemLoad(fn)` if `Item` exists, otherwise a `GET_ITEM_INFO_RECEIVED` one-shot.
    - The fill-in only applies if `f.subject` is still the same table.
  - **Need button:** `LootRollButton(buttons, "need", "Dice")` in the existing `need` spot, with the tooltip from the spec.
  - **`WR:AnswerPopup(choice, timedOut)`:** `choice` is `"N"`, `"G"`, or `nil` for Pass.
    - Kept mode:
      - Need or Greed: `KND` (or `ConfirmKept` when we're the initiator).
      - Pass: `PAS` (or `RecordPass`).
      - Timeout: just hides the popup and sends nothing.
    - Normal mode:
      - Need or Greed: `DoRoll(id, initiator, choice)`.
      - Pass or timeout: as today.
    - Sim mode: `SimAnswerMine(id, choice, timedOut, kept)`, from Task 8.

- [ ] **Step 1: Write the failing tests** in `test_popup.lua`:
  - `"item popup title is colored name"`:
    - `H.itemInfo[LINK] = {"Shiny Sword", 4, 135274}`, `ITEM_QUALITY_COLORS[4].hex = "|cffa335ee"`.
    - After `ShowGreedPopup`, `f.title:GetText() == "|cffa335eeShiny Sword|r"`.
    - `f.from:GetText() == "from Me Self"`.
  - `"uncached item shows bracket text"`:
    - The link isn't in `H.itemInfo`.
    - The title contains `Shiny Sword`, and there's no error.
    - Then add the info and fire the load callback. The title is now colored.
  - `"chest and text titles"`: `Rolling for Chest`, `Rolling on Onyxia head`.
  - `"need click rolls with N"`:
    - `AnswerPopup("N")` on a normal popup from Bob.
    - `WR.pending.kind == "N"`, and `H.randomRolls == 1`.
  - `"kept popup need sends KND, timeout sends nothing"`:
    - With a kept roll of 87, `f.from:GetText() == "Your roll: 87 (kept)"`.
    - `AnswerPopup("N")` gives a last sent message of `KND\t<id>\tN`, and `H.randomRolls == 0`.
    - A second kept popup with `AnswerPopup(nil, true)` sends nothing.
- [ ] **Step 2: Run the tests.** Expected: FAIL.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run `sh tools/test/run.sh`.** Expected: all tests `ok`.
- [ ] **Step 5: Commit** as "Popup: Need button, subject icon/title, kept mode".

### Task 5: Item hotkey (click hook, key binding, options)

**Files:**
- Modify: `WeightedRoll.lua`:
  - `DEFAULTS` (line 43)
  - `RestoreDefaultOptions` (1514)
  - `CreateOptionsPanel` and `RefreshOptions` (1627-1709)
  - `PLAYER_LOGIN` (install the hook)
- Create: `Bindings.xml`. It's auto-loaded by the client and isn't listed in the TOC.
- Test: `tools/test/test_hotkey.lua`

**Interfaces:**
- **Produces:**
  - `DEFAULTS.clickMods = "CTRL-SHIFT"` and `DEFAULTS.clickButton = "LeftButton"`.
  - **`CLICK_MODS`:** `"NONE"`, `"ALT"`, `"CTRL"`, `"SHIFT"`, `"ALT-CTRL"`, `"ALT-SHIFT"`, `"CTRL-SHIFT"`, `"ALT-CTRL-SHIFT"`. The labels shown are "Off", "Alt", "Ctrl", "Shift", "Alt+Ctrl", "Alt+Shift", "Ctrl+Shift" and "Alt+Ctrl+Shift".
  - **`ModsDown()`** (local) returns the current modifiers in the same `"ALT-CTRL-SHIFT"` order, or `"NONE"`.
  - **`WR:OnItemClick(link)`**, installed as `hooksecurefunc("HandleModifiedItemClick", function(link) WR:OnItemClick(link) end)`. It starts `StartRoll({kind="item", value=link})` only when all of these hold:
    - `link` is a string containing `|Hitem:`.
    - `DB.clickMods ~= "NONE"`.
    - `ModsDown() == DB.clickMods`.
    - `GetMouseButtonClicked() == DB.clickButton`.
    - No other trigger in the last 0.3 s (`GetTime`).
  - **`WeightedRoll_RollHovered()`** (global), called by the binding:
    - It gets the link from `TooltipUtil.GetDisplayedItem(GameTooltip)` if that exists, otherwise `GameTooltip:GetItem()`. Only while `GameTooltip:IsShown()`.
    - It then calls `StartRoll` for that item.
    - With no item, it prints `Hover over an item first.`
  - **Binding globals:** `BINDING_HEADER_WEIGHTEDROLL = "Weighted Roll"` and `BINDING_NAME_WEIGHTEDROLL_HOVERED = "Roll for hovered item"`.
  - **`Bindings.xml`:** `<Bindings><Binding name="WEIGHTEDROLL_HOVERED" header="WEIGHTEDROLL" category="ADDONS">WeightedRoll_RollHovered()</Binding></Bindings>`.
  - **Options panel:** a new section, "Item roll hotkey".
    - Two cycling buttons: left-click goes forward, right-click goes back, with the current label as the button text.
    - Use cycling buttons, not dropdowns, so it doesn't depend on a dropdown template Forever may not have.
    - One for the modifiers (`CLICK_MODS`) and one for the button ("Left" / "Right").
    - A grey note: "Hover over an item and use this click to roll for it. You can also bind a key: Esc > Key Bindings > AddOns > Weighted Roll."
    - "Restore default settings" resets both.

- [ ] **Step 1: Write the failing tests** in `test_hotkey.lua`:
  - `"ctrl-shift-left starts item roll"`:
    - `H.mods = {ctrl=true, shift=true}`, `H.button = "LeftButton"`.
    - `HandleModifiedItemClick(LINK)` gives `WR.session.subject.value == LINK`.
  - `"extra alt does not fire"`: with alt also held, there's no session.
  - `"right button does not fire by default"`: no session.
  - `"Off disables"`: `DB.clickMods = "NONE"`, so there's no session.
  - `"double hook call starts one roll"`:
    - Call it twice at the same `H.now`.
    - Exactly one `REQ` appears in `H.sent`.
  - `"hovered key rolls tooltip item"`:
    - `GameTooltip` is shown with `LINK`.
    - `WeightedRoll_RollHovered()` starts the roll.
  - `"hovered key with no item"`: the last print contains `Hover over an item first.`
- [ ] **Step 2: Run the tests.** Expected: FAIL.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run `sh tools/test/run.sh`.** Expected: all tests `ok`.
- [ ] **Step 5: Commit** as "Item roll hotkey: click hook, key binding, options".

### Task 6: Minimap actions, "Rolling on…" box, slash commands

**Files:**
- Modify: `WeightedRoll.lua`:
  - the minimap `OnClick` and tooltip (1438-1460)
  - a new `CreateRollOnBox` / `ShowRollOnBox` after the results window section
  - `SlashCmdList.WEIGHTEDROLL` (2391) and its help text
- Test: `tools/test/test_rollon.lua`

**Interfaces:**
- **Consumes:** `StartRoll(subject)` from Task 3.
- **Produces:**
  - **`CleanRollText(s)`** (local):
    - Trims the text and replaces `|` with `/`.
    - Cuts it to 60 characters.
    - Returns `nil` when the result is empty.
  - **`WR:StartTextRoll(text)`:** if `CleanRollText` gives text, call `StartRoll({kind="text", value=cleaned})`. Otherwise do nothing.
  - **`WR:ShowRollOnBox()`:**
    - A `SkinWindow` frame titled `Rolling on…`, about 300×80, in `UISpecialFrames`.
    - One `InputBoxTemplate` edit box, `SetMaxLetters(60)`, focused when the box opens.
    - Enter: `StartTextRoll`, then hide. Esc: hide.
  - **Minimap `OnClick` order:**
    1. Shift opens the options.
    2. Ctrl toggles the results.
    3. Right-click opens `ShowRollOnBox`.
    4. Anything else starts `StartRoll()`.
  - **Minimap tooltip lines:** "Left-click for a Chest roll", "Right-click to roll on something you type", "Ctrl-click to show results", "Shift-click to open options", "Drag to move".
  - **Slash:**
    - Parse `cmd` lowercased, and `rest` from the raw input: `input:match("^%s*%S+%s+(.-)%s*$")`.
    - `on` with text calls `StartTextRoll(rest)`, and `on` alone opens `ShowRollOnBox`.
    - Help lines: "/wr  or  /wr roll - Chest roll for the group", "/wr on <text> - roll on something you name".

- [ ] **Step 1: Write the failing tests** in `test_rollon.lua`:
  - `"slash on keeps case"`: `SlashCmdList.WEIGHTEDROLL("on Onyxia Head")` gives `WR.session.subject.value == "Onyxia Head"`.
  - `"pipe is replaced and long text cut"`:
    - `StartTextRoll("a|b" .. string.rep("x", 80))` stores a value with no `|`, of length 60.
    - The chat start line has no `|`.
  - `"blank text does nothing"`: `StartTextRoll("   ")` gives `WR.session == nil`.
  - `"slash roll is chest"`: `SlashCmdList.WEIGHTEDROLL("")` gives the subject kind `chest`.
  - `"minimap right opens box, ctrl shows results"`:
    - Call the button's `OnClick` script with `"RightButton"`. `WR.rollOnBox:IsShown()` is true.
    - With `H.mods.ctrl`, `"LeftButton"` gives `WR.frame:IsShown()` and no session.
- [ ] **Step 2: Run the tests.** Expected: FAIL.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run `sh tools/test/run.sh`.** Expected: all tests `ok`.
- [ ] **Step 5: Commit** as "Minimap: Chest roll / Rolling on box; /wr on".

### Task 7: Undo last roll

**Files:**
- Modify: `WeightedRoll.lua`:
  - `Finish` (save the undo record)
  - `StartRoll` and the `REQ` branch (clear it)
  - `CreateResultsFrame` (button layout)
  - `RefreshResults` (button state and the "(undone)" mark)
  - a new `StaticPopupDialogs["WEIGHTEDROLL_UNDO"]`
- Test: `tools/test/test_undo.lua`

**Interfaces:**
- **Consumes:** `self.last.subject` (Task 3) and `SubjectLabel`.
- **Produces:**
  - **The undo record:** when there's a winner, `self.last.undo = { winner = name, leveled = n, roster = { names... } }`. `roster` is the names the round's `Normalize` ran over.
  - **`WR:UndoLast()`:**
    - It does nothing without `self.last.undo`.
    - Each name in `undo.roster` that's still in the current group (`GetRoster()`, or just `Me()` when solo) gets `DB.wins[name] = (DB.wins[name] or 0) + leveled`.
    - Then, if the winner is still in the group, they get `w = (DB.wins[winner] or 0) - 1`, stored as nil when ≤ 0.
    - When in a group, it sends `SendWeights("STA", <new id>, GetRoster())`.
    - It posts the undo line from Global Constraints with `Say`. The subject uses `SubjectLabel`, or `the roll` when there's none.
    - It sets `self.last.undone = true` and `self.last.undo = nil`, then runs `RefreshResults`.
  - **`WR:ClearUndo()`:** sets `self.last.undo = nil` when `self.last` exists, then runs `RefreshResults`.
    - It's called at the start of `StartRoll`, after the "already in progress" check.
    - It's also called on `REQ` from `sender ~= Me()`.
  - **Results window:**
    - Width 320.
    - The "Reset everyone's weights" button (170 wide) and the "Undo last roll" button (120 wide) sit side by side at the bottom.
    - Undo asks for confirmation through `WEIGHTEDROLL_UNDO`: `"Undo the last roll? %s loses the win."`.
    - Undo is enabled only when `self.last and self.last.undo`.
  - **`AddRoundLines`:** shows `|cff888888(undone)|r` after the Winner line when `last.undone`.

- [ ] **Step 1: Write the failing tests** in `test_undo.lua`, using the three-player group with `DB.step = 10`:
  - `"undo removes the win"`:
    - Bob wins a roll.
    - `WR:UndoLast()` gives `DB.wins["Bob Smith"] == nil`.
    - The last `STA` in `H.sent` doesn't list Bob.
    - `H.chat` has a line ending `won by Bob Smith).`
  - `"undo restores removed level"`:
    - Start from wins `{Me=1, Bob=1}`.
    - Cat wins, and the level is removed, so everyone is at 0.
    - After undo, the wins are `Me 1, Bob 1, Cat nil`.
  - `"undo keeps a later loot win"`:
    - Bob wins. Then `WR:OnLootMessage` gives Cat a win.
    - After undo, Cat is at 1 and Bob is at nil.
  - `"undo skips members who left"`:
    - Bob wins with the level removed.
    - Cat leaves (`H.group` without Cat, then `WR:UpdateMembership()`).
    - After undo, Cat has no entry.
  - `"only once"`: a second `UndoLast()` changes nothing and posts nothing.
  - `"other player's REQ clears undo"`: `H.addon("Bob Smith", "REQ\t...")` gives `WR.last.undo == nil`.
  - `"no winner, no undo"`: when everyone passes, `WR.last.undo == nil`.
- [ ] **Step 2: Run the tests.** Expected: FAIL.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run `sh tools/test/run.sh`.** Expected: all tests `ok`.
- [ ] **Step 5: Commit** as "Undo last roll".

### Task 8: Simulator with Need and kept rolls

**Files:**
- Modify: `WeightedRoll.lua`:
  - `SimStartRound`, `SimRecord`, `SimAction`, `SimAnswerMine` and `SimPopupsRanOut` (1798-2002)
  - `SIM_ACTIONS` (2062)
  - the row buttons in `CreateSimFrame` and `SimRefresh`
- Test: `tools/test/test_sim.lua`

**Interfaces:**
- **Consumes:** the Task 2 ranking and Task 4 popup signature.
- **Produces:**
  - **The simulator's subject:** always `{ kind = "chest" }`. Its popup is `ShowGreedPopup(id, Me(), secs, true, subject, keptRoll)`.
  - **`WR:SimRecord(id, name, roll, kind)`:** in tie-breaks the kind comes from `s.kinds`.
  - **`SIM_ACTIONS`:**
    - Becomes `need`, `greed`, `pass`, `roll`, `nothing`.
    - Need is 52 wide, and Greed shrinks to 52 wide so the row still fits in 600.
    - The Need tooltip: "Clicks Need on the popup. Needs the addon box ticked; first round only."
  - **Early made-up addon players:**
    - They're in `s.keep`.
    - Need or Greed sets the kind and logs `<name> clicks Need, keeping their roll <n>`.
    - Pass withdraws the roll.
    - When their popup runs out (`SimPopupsRanOut`), the kept roll stays Greed.
  - **`WR:SimAnswerMine(id, choice, timedOut, kept)`:** `choice` is `"N"`, `"G"` or `nil`.
  - **`SimCheckDone`** also requires `s.keep` to be empty. The "This round" column adds ` Need` for Need results.
  - **`SimFinish`:** passes `subject` into `last`, so `Announce` names `the Chest`.

- [ ] **Step 1: Write the failing tests** in `test_sim.lua`:
  - `"sim need beats greed"`:
    - Run `WR:ShowSimulator()`, then `WR:SimStart()`.
    - Call `SimAction` for Ashby `"need"`, and `"greed"` for Brook, Corrin and Dace (tick their addon boxes first).
    - Call `WR:SimAnswerMine(id, nil)`.
    - The sim log contains `Sim Ashby wins the Chest (Need)`, unless Ashby's own roll tied with another Need.
    - Seed `math.random` with stubs for determinism: `math.random = function() return 50 end`.
  - `"sim early roller keeps roll"`:
    - Brook (with the addon) does `"roll"` before `SimStart`.
    - Then `"need"`.
    - The log contains `keeping their roll 50`, and the kind is `"N"`.
- [ ] **Step 2: Run the tests.** Expected: FAIL.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run `sh tools/test/run.sh`.** Expected: all tests `ok`.
- [ ] **Step 5: Commit** as "Simulator: Need, kept early rolls".

### Task 9: Docs, version, squash

**Files:**
- Modify: `README.md`, `WeightedRoll.toc` (the Notes line), `CHANGELOG.md`, and `Changelog.lua` (through `sh tools/embed-changelog.sh`).

- [ ] **Step 1: Update the README.**
  - "How it works": the three roll kinds, Need / Greed / Pass, Need beats Greed, kept early rolls, and that a chat `/roll` counts as Greed.
  - Controls table:
    - Minimap actions and `/wr on <text>`.
    - The item hotkey and its key binding.
    - Undo.
  - Options: the item-roll hotkey row.
  - **Everyone in the group needs to update to 3.2.0.**
- [ ] **Step 2: Add the `## 3.2.0` CHANGELOG entry** in the same voice as 3.0.0 and 3.1.0, including the "everyone must update" line. Run `sh tools/embed-changelog.sh`.
- [ ] **Step 3: Run `sh tools/test/run.sh`.** Expected: `syntax ok` and all tests `ok`.
- [ ] **Step 4: Squash onto `main`.**
  1. `git checkout main && git merge --squash item-rolls`
  2. Commit `Item, chest and "Rolling on" rolls; Need/Greed; undo (3.2.0)`.
  3. Delete the branch.
  4. Don't push or tag. Hand over the in-game checklist below.

**In-game checklist for the user** (some of this can't be tested headless):
1. Ctrl+Shift+Left-click an item in:
   - bags: no stack split, no pick-up, no use;
   - the loot window;
   - the character pane;
   - a chat link.
2. Try each modifier and button choice in bags, especially the Right-button ones. Report any that also use or equip the item, so they can be removed from the list.
3. Bind a key in Key Bindings > AddOns > Weighted Roll, hover an item, and press it.
4. Check that the popup shows the icon, quality color, item tooltip on hover, and Need / Greed / Pass.
5. Run a roll with someone who `/roll`ed early: they get "Your roll: N (kept)".
6. Undo after a win: the weights go back in both clients.
