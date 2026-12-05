# Greed / Pass Popup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the automatic `/roll` on a weighted-roll request with a Greed / Pass popup; passing (or ignoring it) sits that player out.

**Architecture:** Everything lives in `WeightedRoll.lua` (single-file addon; keep it that way). The clicker's session gains a `passed` set fed by a new `PAS` addon message; receivers show a popup on a first-round `REQ` instead of calling `DoRoll`. Tie-break rounds still auto-roll.

**Tech Stack:** WoW: Forever addon, Lua 5.1, modern (Mainline) frame API. No test framework exists; verification is a Lua 5.1 syntax check plus an in-game checklist.

**Spec:** `docs/superpowers/specs/2026-12-01-greed-pass-popup-design.md`

## Global Constraints

- Popup text: `Weighted Roll from <Short(clicker)>`; buttons exactly **Greed** and **Pass**.
- No answer before the popup's timer ends = pass.
- `DEFAULTS.timeout` = 30. A round lasts `DB.timeout`, or `math.max(DB.timeout, DB.wait)` when someone must type `/roll`.
- `PROTO` = `"3"`.
- Players whose early `/roll` is reused, and players without the addon, behave exactly as today (no popup).
- Version 2.7.0; release per the project's release workflow (commit `... (2.7.0)`, tag `v2.7.0`, GitHub release with `dist/WeightedRoll-2.7.0.zip`, CHANGELOG entry).
- Syntax check: copy `WeightedRoll.lua` to the scratchpad, then
  `docker run --rm -v <dir>:/src:ro alpine:3.20 sh -c 'apk add -q lua5.1 >/dev/null && luac5.1 -p /src/WeightedRoll.lua'` — expected: no output, exit 0.

## Review Focus

1. A player passes, then types `/roll` by hand anyway → the roll is ignored (they stay "passed").
2. Everyone in the group passes → chat says `[Weighted Roll] Everyone passed.`, no winner, weights unchanged.
3. A saved `DB.timeout` of 10 (the old default) → becomes 30 once on load; any other saved value is kept.
4. The round ends early (everyone answered) or a new `REQ` arrives while a popup is open → the popup closes on `END`, or is replaced, without sending an extra `PAS`.
5. The channel fallback path (addon messages fail) → the clicker still gets a popup locally, and its Pass is recorded directly.

---

### Task 1: Pass bookkeeping on the clicker (protocol, round timing, results)

**Files:**
- Modify: `WeightedRoll.lua` — `PROTO` (~line 18), `DEFAULTS.timeout` (~39), ADDON_LOADED migration (~1546), `StartRound` (~388-466), `RecordResult` (~490), `Finish` (~521), `Announce` (~620), `OnAddonMessage` (~680), `RefreshResults` (~1060), timing option tips (~1230)

**Interfaces:**
- Produces:
  - `WR:RecordPass(id: string, name: string)` — marks `name` passed in the current session `id`, then ends the round if everyone answered.
  - `WR:CheckDone(id: string)` — calls `Finish(id)` when every roster member is in `results` or `passed`. `RecordResult` and `RecordPass` both use it.
  - `REQ` gains a 7th tab field: popup seconds (`math.max(DB.timeout - 2, 3)`). Fields: `REQ id ROLL_MAX PROTO only skip seconds`.
  - Addon message `PAS\t<id>` from a receiver → `RecordPass(id, sender)` when the session is ours.
  - Each `rounds[i]` gains `passed` (sorted list of full names); `missing` no longer includes passed players.

- [ ] **Step 1:** `PROTO = "3"`; `DEFAULTS.timeout = 30`. In ADDON_LOADED add a one-time migration: `if not DB.popupVersion then if DB.timeout == 10 then DB.timeout = 30 end DB.popupVersion = 1 end`.
- [ ] **Step 2:** `StartRound`: session gets `passed = {}`. Append `"\t" .. math.max(DB.timeout - 2, 3)` to the REQ string. The skip list must still fit, so count the new field in the 200-char budget. Round timer: `#manual > 0 and math.max(DB.timeout, DB.wait) or DB.timeout`, and use the same value in the "Type /roll now (%ds)" line.
- [ ] **Step 3:** Add `RecordPass` and `CheckDone`. `RecordResult` returns early if `s.passed[name]`, and ends with `self:CheckDone(id)` instead of its own loop.
- [ ] **Step 4:** `Finish`: build `passed` (sorted) and `missing` (= not in results and not passed); store both on the round.
- [ ] **Step 5:** `Announce`: when `#rounds[1].list == 0` and `#rounds[1].missing == 0` and `#rounds[1].passed > 0`, say `[Weighted Roll] Everyone passed.` and return; otherwise keep "Nobody rolled." After the "No roll:" list, `SayList("Passed:", shortNames)` for the first round when non-empty.
- [ ] **Step 6:** `RefreshResults`: same "Everyone passed." header case (orange); per round, after the missing lines, add `|cff888888<Short> passed|r` for each name in `round.passed or {}` (`or {}` keeps results saved by older code from erroring).
- [ ] **Step 7:** `OnAddonMessage`: `elseif cmd == "PAS" and a then self:RecordPass(a, sender)`.
- [ ] **Step 8:** Timing options: `timeout` label `Time to choose Greed or Pass`, tip `Seconds players get to click Greed or Pass. The round ends sooner once everyone has.`; `wait` tip `Seconds to collect rolls when someone has to /roll by hand (the longer of the two is used).` Update the matching `/wr timeout` / `/wr wait` help lines.
- [ ] **Step 9:** Run the syntax check (Global Constraints). Expected: no output, exit 0.
- [ ] **Step 10:** Don't commit yet. Tasks 1 and 2 ship as one release commit in Task 3, because the project commits once per version.

### Task 2: The Greed / Pass popup on every client

**Files:**
- Modify: `WeightedRoll.lua` — new section "Greed / Pass popup" placed after the "Every client" section (before `OnAddonMessage`), `REQ` and `END` handling in `OnAddonMessage`, fallback branch of `StartRound`

**Interfaces:**
- Consumes: `REQ` 7th field and `PAS` from Task 1; `WR:RecordPass`; existing `WR:DoRoll(id, initiator)`, `Short`, `Me`, `Send`.
- Produces:
  - `WR:ShowGreedPopup(id: string, initiator: string, seconds: number)` — opens (or replaces) the popup.
  - `WR:AnswerPopup(greed: boolean)` — Greed → `DoRoll(id, initiator)`; Pass → if `initiator == Me()` then `RecordPass(id, Me())` else `Send("PAS\t" .. id)`. Hides the popup; the call is ignored once the popup has been answered.
  - `WR:HideGreedPopup(id: string|nil)` — hides without answering (nil = any).
  - `DB.greedPos` = `{ point, relPoint, x, y }` like `DB.popupPos`.

- [ ] **Step 1:** Build the frame lazily in `WR:CreateGreedPopup()`. Use the same backdrop style as the results frame, about 260×96, strata `DIALOG`, draggable, position saved to `DB.greedPos`, default `("BOTTOM", UIParent, "BOTTOM", 0, 300)`. Contents:
  - Dice icon on the left: `Interface\\Buttons\\UI-GroupLoot-Dice-Up`.
  - Title fontstring: `Weighted Roll from X`.
  - A `StatusBar` countdown (`Interface\\TargetingFrame\\UI-StatusBar`, gold), drained in `OnUpdate`. When it hits 0, call `AnswerPopup(false)`.
  - Two icon buttons:
    - Greed: `Interface\\Buttons\\UI-GroupLoot-Coin-Up/-Down/-Highlight`
    - Pass: `Interface\\Buttons\\UI-GroupLoot-Pass-Up/-Down/-Highlight`
    - Each gets a "Greed"/"Pass" label and a GameTooltip on hover.
- [ ] **Step 2:** `OnAddonMessage` REQ: after the `only`/`skip` checks, read the 7th field. If `only ~= ""` (tie-break), call `DoRoll(a, sender)` as today. Otherwise call `ShowGreedPopup(a, sender, tonumber(seconds) or 28)`.
- [ ] **Step 3:** `END` handler: also `self:HideGreedPopup(a)`. (The END message already carries the id as `a`.)
- [ ] **Step 4:** `StartRound` fallback branch (channel unreachable): replace the clicker's own `self:DoRoll(id, Me())` with `self:ShowGreedPopup(id, Me(), math.max(DB.timeout - 2, 3))` on the first round (`#rounds == 0`); keep `DoRoll` for tie-breaks and solo (not in a group).
- [ ] **Step 5:** Run the syntax check. Expected: no output, exit 0.

### Task 3: Docs, version, in-game check, release

**Files:**
- Modify: `README.md` ("How it works" steps 2-3, 6; Options/Controls tables: `/wr timeout` default 30 and new meaning), `WeightedRoll.toc` `## Notes:` (mention Greed or Pass), `CHANGELOG.md` (new `## 2.7.0` at top)
- Add: `docs/superpowers/specs/2026-12-01-greed-pass-popup-design.md`, `docs/superpowers/plans/2026-12-05-greed-pass-popup.md`

- [ ] **Step 1:** Update the docs listed above. CHANGELOG 2.7.0 bullets:
  - Addon users get a Greed / Pass popup instead of rolling automatically.
  - Not answering counts as a pass.
  - Results and chat list who passed.
  - The default wait is now 30 seconds.
  - Everyone needs 2.7.0, because older versions are ignored.
- [ ] **Step 2:** Final syntax check. Then give the user this in-game checklist to run, ideally with 2 clients:
  - Greed → roll counted.
  - Pass → listed under "Passed:" and the round ends early.
  - Ignore → passed after ~28 s.
  - Everyone passes → "Everyone passed."
  - A tie → auto re-roll, no popup.
  - `/roll` just before the click → no popup.
  - Drag the popup → position remembered.
- [ ] **Step 3:** Once the user confirms, commit everything as `Greed / Pass popup instead of auto-rolling (2.7.0)`, push, tag `v2.7.0`, build `dist/WeightedRoll-2.7.0.zip` (python zipfile, files under `WeightedRoll/`, `@project-version@` → `v2.7.0`), and create the GitHub release marked latest.
