# Item, Chest and "Rolling on…" rolls: design

## Why
Today every weighted roll is anonymous: the popup says "Weighted Roll from
Alice" with a dice icon, and nobody can tell what is being rolled for. The
user wants every roll to say what it's for. There are three kinds:

- **Item roll:** started by a hotkey while the mouse is over an item. The
  popup looks like the game's own loot roll window for that item.
- **Chest roll:** "Rolling for Chest", with a chest icon.
- **"Rolling on…" roll:** the initiator types a label, for example
  "Rolling on the Onyxia head quest".

The popup also gets a **Need** button next to Greed and Pass. The addon only
runs the rolls. It doesn't judge whether someone should pick Need or Greed
(user's words: "It's not up to the addon to decide whether someone _should_
select need or greed").

## Goals
- An **item-roll hotkey**, set in the options. The default is
  **Ctrl+Shift+Left-click** on an item. There is also an optional key binding.
- The **minimap button** gets new actions:
  - Left-click starts a Chest roll.
  - Right-click opens a "Rolling on…" text box.
- **One popup for all three kinds**, with Need / Greed / Pass, laid out like
  the game's loot roll frame.
- Weights work as they do now, whichever button the winner pressed.

## Non-goals
- No change to how the game's own Need/Greed loot rolls are counted.
- No checks on who may press Need. The addon doesn't use item type, class or
  usability for anything.
- No item distribution. The addon announces a winner, and nothing else.

## Anti-goals
- Breaking the existing click behaviour on items: linking, dress-up,
  splitting stacks, using items. The hotkey must not trigger these, and they
  must not trigger the hotkey.

## Constraints
- Interface 16001 (WoW: Forever, Mainline API). Single `WeightedRoll.lua`
  file plus `Changelog.lua`.
- Addon messages are limited to 255 bytes. The REQ message already carries
  several fields, and an item link can be about 100+ bytes.
- Players without the addon can only type `/roll`, so they can't say Need or
  Greed.
- Slash command input is lowercased today (`SlashCmdList.WEIGHTEDROLL`). The
  `/wr on <text>` command must keep the original case.

## Approaches (hotkey)
1. **Click only, by hooking `HandleModifiedItemClick`.** One hook covers every
   window that uses the game's shared item-click handler: bags, character
   pane, loot window, chat links, vendor, bank. Its limit is that it only
   reaches items in those windows.
2. **Click plus a key binding. This is the one picked.** Same as 1, plus an
   entry in Esc > Key Bindings that reads whichever item tooltip is showing.
   It also covers items the click can't reach, and gives the user both
   "modifier + click" and "modifier + key", which they asked for.
3. Key binding only. Rejected: it doesn't support the click default the user
   chose.

## Design

### Starting a roll
- **Item roll, by click:** post-hook `HandleModifiedItemClick(link, ...)`.
  When the configured modifiers are held exactly and the configured mouse
  button was used, start an item roll for `link`.
  - Exactly means, for example, that Ctrl+Shift doesn't fire if Alt is also
    down.
  - The mouse button comes from `GetMouseButtonClicked()`, or whatever
    Forever offers.
  - The default Ctrl+Shift+Left doesn't trigger CHATLINK (Shift-Left) or
    DRESSUP (Ctrl-Left).
  - The hook runs after the game's own click handling, so it can't stop
    anything the click already does.
  - The options only offer modifier and button combinations the builder has
    checked in-game, in bags, the loot window and the character pane. A
    combination is offered only if it doesn't also split a stack, use,
    equip or pick up the item.
  - If Right-button combinations use the item, drop Right from the button
    dropdown and keep Left only.
  - This is my call, from the builder check.
- **Item roll, by key:** add a `Bindings.xml` entry "Roll for hovered item"
  under a "Weighted Roll" header, unbound by default. When pressed, if
  `GameTooltip` is showing an item (`GameTooltip:GetItem()`), start an item
  roll for that link. If not, print "Hover over an item first."
- **Options panel:** add a "Item roll click" row with two dropdowns:
  - Modifiers: None/off, Alt, Ctrl, Shift, Alt+Ctrl, Alt+Shift, Ctrl+Shift,
    Alt+Ctrl+Shift.
  - Button: Left, Right.
  - Saved per character like the other settings. Default is Ctrl+Shift +
    Left. "Restore defaults" covers it.
  - A note under the row says the key binding is in Key Bindings.
- **Minimap button:**
  - Left-click starts a Chest roll.
  - Right-click opens the "Rolling on…" box.
  - Shift-click opens options, as before.
  - **Ctrl-click** toggles the last results. This used to be right-click.
  - Update the tooltip lines to match.
- **"Rolling on…" box:** a small window in the existing `SkinWindow` style.
  - Title "Rolling on…", one edit box with focus, Enter starts the roll,
    Esc closes it.
  - Empty text, or text that is only spaces, does nothing.
  - Max length about 60 characters, so it fits the popup and chat.
- **Slash:**
  - `/wr` and `/wr roll` start a Chest roll.
  - `/wr on <text>` starts a "Rolling on…" roll with the case kept. With no
    text it opens the box.
  - `/wr show` and the other commands stay as they are.
  - Update the help text.
- Every kind goes through the existing `StartRoll`, which gets a "subject"
  argument. Starting while a roll is running prints "A roll is already in
  progress." as it does now.

### The subject on the wire
- A subject is `{ kind = "item" | "chest" | "text", value = link | nil | text }`.
- A new message **`SUB\t<id>\t<kind>\t<value>`** is sent right before REQ, the
  same way PEN is. Receivers store it under the request id and use it when
  REQ arrives.
- If SUB is missing when REQ arrives, the popup falls back to a generic
  "Weighted Roll" label with the dice icon.
- **Bump `PROTO` to "5".** Older clients would show a popup without Need and
  would ignore SUB.

### Need / Greed / Pass
- The popup gets a working **Need** button in the empty Need spot, using the
  `need` / `Dice` art from `LootRollButton`.
- Need and Greed both do the real `/roll 1-100`. The client remembers which
  one it pressed in `self.pending`. **RES gets a sixth field, `N` or `G`.**
  The clicker stores it as `results[name].kind`.
- **Players without the addon:** a `/roll` read from chat counts as
  **Greed**. This is my call, since they can't say Need.
- **Addon users' rolls, which arrive two ways:**
  - The initiator usually sees the chat `/roll` line before the RES message.
    So the chat roll is recorded with kind Greed for now, and RES (with its
    N/G field) sets the kind when it arrives. The roll value comes from
    whichever arrived first, as today.
  - If RES never arrives, the roll stays Greed.
  - The initiator's own kind comes from `self.pending`, since it sends no RES.
  - This is my call, settled from the builder check.
- **Reused early rolls (user's choice):** players who did a plain `/roll` in
  the 20 s before the click keep that roll, but now **also get the popup**,
  in "roll kept" mode.
  - The second line reads "Your roll: 87 (kept)".
  - **Need** or **Greed** sets how the kept roll counts, without rolling
    again. The client sends a new message, `KND\t<id>\t<N|G>`. The initiator
    answers its own popup directly.
  - **Pass** withdraws the kept roll. It sends PAS, and the initiator drops
    that player's result and marks them passed.
  - **Running out of time keeps the roll as Greed** (my call). Unlike a fresh
    roll, these players already chose to roll, so silence doesn't mean pass.
  - Early rollers without the addon count as Greed and get no popup, as
    today.
  - On the wire, the REQ "skip" field keeps listing early rollers. PROTO 5
    receivers read it as "show the kept-roll popup" instead of "no popup".
    The early roll value is carried as `name=87` entries, or read from the
    "Already rolled" chat line. This is the builder's choice.
  - The round no longer finishes at once when everyone rolled early. It
    waits until every addon-using early roller has answered or run out,
    which is the same `CheckDone` rule with a `confirmed` set.
- **Tie-break re-rolls** keep the kind that player had in round 1.
- **Who wins (my call, the game's own rule):** if anyone rolled Need, only
  the Need rolls compete and the Greed rolls are shown but can't win.
  Otherwise the Greed rolls compete.
  - Within the group that competes, scoring (roll minus penalty), ties and
    tie-breaks work as today.
  - Only a tie for the top score among the competing group triggers a
    re-roll.
- The winner gets the penalty, whichever button they pressed. The shared
  level is removed as today.

### Popup look (all three kinds)
```
[icon]  Title                        (Need) (Greed) (Pass)
        from Alice
[====== countdown bar ======]
```

| Kind | Icon | Title | Icon hover |
|---|---|---|---|
| Item | the item's icon, with a border in the item's quality color | the item name in its quality color | the full item tooltip (`GameTooltip:SetHyperlink`) |
| Chest | a chest icon (builder picks one that exists on Forever, e.g. `Interface\Icons\INV_Box_02`) | "Rolling for Chest" | — |
| Text | the dice icon | "Rolling on <text>", truncated to fit | — |

- "from <initiator>" goes on a small second line.
- The simulator's popup keeps saying "Simulated roll" on that line.
- Button tooltips:
  - Need: "Roll for it as Need. Need rolls beat Greed rolls."
  - Greed: "Roll for it as Greed."
  - Pass: "Sit this roll out."
- Item info may not be cached for a link from chat. Use `GetItemInfo` /
  `Item:CreateFromItemLink(...):ContinueOnItemLoad` and fill in the icon and
  color when the info arrives.

### Chat and results
- When the roll starts, the initiator posts one line to group chat:
  - `[Weighted Roll] Rolling for [item link]`
  - `[Weighted Roll] Rolling for Chest`
  - `[Weighted Roll] Rolling on <text>`
  - The existing "Type /roll now" line still follows when it's needed.
- The winner line names the subject and the kind, for example
  `Bob wins [Shiny Sword] (Need) with 67 (rolled 87, -20)!`.
- The roll lists mark Need rolls, e.g. `Bob [67 (87-20) Need]`.
- The **results popup** shows the subject at the top, and marks each roll as
  Need or Greed.
- `self.last` keeps the subject, so `/wr show` shows it.

### Undo last roll
- The results popup gets an **Undo last roll** button next to "Reset
  everyone's weights".
- **Who can undo (user's choice):** only the player who started that roll.
  They already hold its results (`self.last`), so no new message type is
  needed.
- **Reverse the change instead of restoring a snapshot.**
  - `Finish` saves `undo = { id, winner, leveled, roster }` on `self.last`.
    `roster` is the names that were normalized.
  - Undo first gives the removed shared level back: `+leveled` to each name
    from `roster` that is still in the group.
  - Then it takes one win off the winner, if the winner is still in the
    group. Zero is stored as nil, as elsewhere.
  - Reversing means anything that changed in between survives, such as a
    game loot win or a member leaving.
- **Only the group's latest weighted roll, and only once.**
  - The button is enabled only while `self.last.undo` exists.
  - The undo record is cleared when the undo is done.
  - It is also cleared when a new roll starts: ours, or a REQ from anyone
    else.
  - A roll with no winner (everyone passed, nobody rolled, still tied after
    the re-rolls) has no undo record, so the button is greyed out.
- **Undo syncs to the group** with `SendWeights("STA", …)`, the same as
  `Finish` does.
- It posts `[Weighted Roll] <me> undid the last roll (<subject>, won by
  <winner>).` with `Say`.
- The results popup marks that roll as "|cff888888(undone)|r" and refreshes
  the penalty lines.
- Game loot-roll wins aren't covered, since each client counts those on its
  own.
- Not in the simulator.

### Simulator
- The simulator's own popup gets Need, which is the same popup.
- Each made-up player gets **Need** and **Greed** actions in place of the
  single Greed action.
- The simulator always uses a Chest roll for its subject. The builder may add
  a subject picker if it's cheap.

### Docs and release
- Update the README:
  - How it works.
  - The controls table: minimap actions and `/wr on`.
  - Options: the hotkey row, and the Undo last roll button.
  - A note that everyone must update.
- Update the TOC Notes line.
- Add a CHANGELOG.md and `Changelog.lua` entry.
- The version is **3.2.0** (my call). Release per the usual workflow: its own
  commit plus a `v3.2.0` tag.

## Left to the builder
- The exact chest icon, text truncation, the layout of the dropdowns in the
  options panel, and edit box styling.
- Whether to tidy the "only/skip" field budget in REQ now that SUB carries
  the subject. REQ itself doesn't change size.
