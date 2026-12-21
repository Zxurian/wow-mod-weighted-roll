# Weighted Roll

A **WoW: Forever** addon (interface 16001) that rolls for the whole group with one click, for an item, a chest or anything you name, with Need / Greed / Pass and a weighting system that spreads wins around.

## How it works

1. **Every roll says what it's for.** There are three kinds:
   - **Item roll:** hover over an item and **Ctrl+Shift+Left-click** it (in your bags, the loot window, the character pane or a chat link). You can change the click in the options, or bind a key in **Esc > Key Bindings > AddOns > Weighted Roll** and press it while hovering an item. Everyone's window shows that item's icon and name, and hovering the icon shows the item's tooltip.
   - **Chest roll:** left-click the minimap dice (or type `/wr`). The window says "Rolling for Chest".
   - **"Rolling on..." roll:** right-click the minimap dice, type what it's for and press Enter (or type `/wr on <text>`). The window says "Rolling on <your text>".
2. **Everyone does a plain `/roll` (1-100).** Weighting is a penalty that's subtracted from the roll afterwards, so nobody needs a special range.
3. **The addon is optional.** Players with it talk to each other with addon messages sent to the group, which never show in anyone's chat, and get a **Need / Greed / Pass** window (see the next step). Players without it just type `/roll`, and the clicker's addon reads their roll from chat.
4. **Whoever starts the roll is in charge of it.** The request goes out to the other addons in the group, and the clicker's addon posts what it's for in party/raid chat (`[Weighted Roll] Rolling for [Shiny Sword]`). If anyone in the group doesn't have the addon, it also posts who needs to type `/roll`.
   - **Need, Greed or Pass:** everyone with the addon, the clicker included, gets a window like the game's loot roll: the item (or chest, or text), "from Alice", a countdown bar, and **Need**, **Greed** and **Pass** buttons. Need and Greed both do your `/roll`. Pass sits this roll out, and so does not answering before the bar runs out (30 seconds by default). You can drag the window wherever you like.
   - **Need beats Greed**, like the game's own loot rolls. If anyone rolled Need, only the Need rolls can win; the Greed rolls are still shown. If nobody did, the Greed rolls compete. The addon doesn't judge who should press which: that's up to your group.
   - A `/roll` typed by a player without the addon counts as **Greed**.
   - Tie-break re-rolls don't ask again: the tied players roll automatically, and keep the Need or Greed they had.
5. **Rolled a moment too early? It still counts.** Anyone in the group who did a plain `/roll` in the 20 seconds before the roll started keeps that roll, and the addon says so in party/raid chat (`Already rolled, counting it: Bob 87`). Players with the addon still get the window, showing "Your roll: 87 (kept)": **Need** or **Greed** says how that roll counts (no new roll), **Pass** withdraws it, and not answering keeps it as Greed. If they rolled more than once in those 20 seconds, only the first one counts. Rolls made during an earlier weighted roll are never reused.
6. **Only a player's first `/roll` counts.** A roll with a different range (like `/roll 50`) is ignored, and the addon asks that player to use a plain `/roll`. Rolls older than 20 seconds and rolls by players who aren't in the round are ignored.
7. The clicker's addon waits 30 seconds, or longer if the `/roll` wait (20 seconds) is set higher and someone has to type `/roll` (it finishes early once everyone has rolled or passed). Then it:
   - **Posts the results to party/raid chat:** the winner, what they won and whether it was Need or Greed (`Bob wins [Shiny Sword] (Need) with 67 (rolled 87, -20)!`), every score with the roll and penalty behind it (e.g. `Bob [67 (87-20) Need]`), who passed (`Passed: Bob`), and anyone without the addon who didn't roll. If everyone passes, it just says `Everyone passed.`
   - **Shows a popup** with the same details plus everyone's penalty for the next roll. It stays up for 10 seconds, then fades out (change this in the options). Hovering over it keeps it open.
8. **Weighting:** each win adds a 10-point penalty to the winner's later rolls (`0` → `-10` → `-20` …), whether they won with Need or Greed. The largest penalty is `-90`. Both numbers can be changed in the options.
9. **Shared level removed:** when everyone in the group is down at least one level, that level comes off everyone.
10. **Ties:** only a tie for the highest score matters (a Greed roll can't tie a Need roll). The tied players automatically re-roll (players without the addon are asked to `/roll` again) until one wins, and the popup and chat show every tie-break round. If it's still tied after 5 re-rolls, there's no winner. Ties lower down are ignored.
11. **Undo:** the player who started a roll can take it back with **Undo last roll** at the bottom of the results popup. The winner loses that win, a shared level that came off goes back on, and the new weights go to the whole group. Only the latest roll can be undone, and only once: as soon as anyone starts a new roll, the button turns off. Game loot-roll wins aren't affected.
12. **The game's own loot rolls (Need / Greed) count as wins too.** See [Using it with the game's loot rolls](#using-it-with-the-games-loot-rolls) below.
13. **Weights last as long as you're in the group.** Leaving clears your weight, and players who join partway through get the current weights automatically. Anyone with the addon can start the next roll.
14. **Everyone in the group needs version 3.2.0 or later.** Older versions can't take part in a 3.2.0 roll: they're treated as not having the addon and asked to `/roll`.

### Example (players A, B, C, D)

| Roll | Winner | A | B | C | D |
|---|---|---|---|---|---|
| 1 | A | -10 | 0 | 0 | 0 |
| 2 | C | -10 | 0 | -10 | 0 |
| 3 | B | -10 | -10 | -10 | 0 |
| 4 | C | -10 | -10 | -20 | 0 |
| 5 | D | 0 | 0 | -10 | 0 |

On roll 5 everyone reached at least -10, so -10 was removed from everyone.

## Using it with the game's loot rolls

When the game's loot window pops up (Need / Greed / Pass), the addon leaves it alone. The server still makes those rolls and gives the item to the highest one, and no addon can change that. What the addon does is **notice who won and count it as a win**, so the item still costs a penalty on the next weighted roll.

- When loot chat says `Bob won: [Shiny Sword]`, Bob gets the same 10-point penalty as for winning a weighted roll, and the shared level is removed if everyone is now down at least one level.
- **Every win counts**, whichever button the winner pressed (Need, Greed, Disenchant or Transmog).
- You'll see a line in your chat window (`Bob won [Shiny Sword] (Need roll). Penalty for the next roll: -10.`) and the results popup shows the last loot win it counted. Nothing is posted to party/raid chat.
- Only wins by people in your group count. Personal loot, master loot and trading don't count.
- Every player's addon counts loot wins on its own, using its own settings. If someone's addon missed a win (for example, they were too far away to see the loot message) or has different settings, it gets corrected on the next weighted roll, since everyone takes the weights from the player who clicks Roll.
- **Use one or the other for each item.** If your group rolls Need/Greed on an item and then also does a weighted roll for it, the winner is counted twice.
- Untested: inside restricted instances the game may hide loot chat from addons, and then loot wins there won't be counted.

## Install

Unzip a release (from GitHub Releases or CurseForge) into `World of Warcraft/_forever_/Interface/AddOns/` so you end up with an `AddOns/WeightedRoll` folder, then restart the game (`/reload` may not pick up a new addon).

## Options

Open the options panel from **Esc > Options > AddOns > Weighted Roll**, by shift-clicking the minimap button, or with `/wr options`. It has a slider and number box for each setting below, a checkbox for the minimap button, the **item roll hotkey** (two buttons: the modifiers, Ctrl+Shift by default or Off, and the mouse button, Left by default; click to step through the choices, right-click to step back), and a button to restore the default settings. To reset everyone's weights, use the **Reset everyone's weights** button at the bottom of the results popup (ctrl-click the minimap button to open it) or `/wr reset`. The **ChangeLog** button at the top right lists what changed in each version. It also opens by itself the first time you log in after an update. The **Simulate** button next to it opens a window where you can try a Chest roll with four made-up players: click Roll, answer your own Need / Greed / Pass popup, and have each player click Need, Greed or Pass, type `/roll`, or do nothing. Each player's **Addon** box sets whether they act as if they have the addon. Nothing is sent to your group and the real weights don't change. Changes take effect right away and are saved per character. Each roll uses the settings of the player who starts it.

## Controls

| Action | Effect |
|---|---|
| Ctrl+Shift+Left-click an item | Item roll for that item (change the click in the options) |
| Key binding "Roll for hovered item" | Item roll for the item you're hovering (set it in Esc > Key Bindings > AddOns > Weighted Roll) |
| Left-click minimap button | Chest roll |
| Right-click minimap button | Open the "Rolling on..." box: type what it's for, press Enter |
| Ctrl-click minimap button | Show the last results again |
| Shift-click minimap button | Open the options |
| Drag minimap button | Move it around the minimap |
| **Undo last roll** (results popup) | Take back the last roll you started |
| `/wr` or `/wr roll` | Chest roll |
| `/wr on <text>` | "Rolling on <text>" roll (no text opens the box) |
| `/wr show` | Show the last results again |
| `/wr options` | Open the options panel |
| `/wr changelog` | Show what changed in each version |
| `/wr sim` | Open the simulator (try a roll with made-up players) |
| `/wr reset` | Reset all weights for the whole group |
| `/wr step <n>` | Penalty added per win (default 10) |
| `/wr cap <n>` | Largest possible penalty (default 90) |
| `/wr timeout <sec>` | Seconds players get to click Need, Greed or Pass (default 30) |
| `/wr wait <sec>` | Seconds to wait when someone has to type `/roll`, if longer than the above (default 20) |
| `/wr fade <sec>` | Seconds the results popup stays up before fading, `0` = until closed (default 10) |
| `/wr minimap` | Show/hide the minimap button |
| Drag results popup | Move it (also movable in Edit Mode, where it shows highlighted) |

## Notes

- Built for WoW: Forever, which uses the modern (Mainline) addon API. When Forever patches, update `## Interface:` in the TOC, or enable "Load out of date AddOns".
- The addon doesn't join any chat channel. It sends addon messages to your party, raid or instance group, the same way other group addons do, so your channel numbers never change.
- The 20-second window is measured from when each `/roll` showed up in the clicker's chat, using the server clock. The clicker can only reuse rolls they saw, so someone who rolled out of range of the clicker has to roll again.
- The addon knows a player has it once their addon has said that it's on the same version (players with it announce themselves when they join the group, and everyone answers). Anyone it hasn't heard that from, including players on an older version, is asked to `/roll` by hand. If someone with the addon is asked too, they still get the Greed / Pass window.
- If the addon messages can't be sent (for example, if Forever's instance restrictions block them), the clicker's addon falls back to asking everyone to `/roll` and reads every roll from chat. Untested: whether roll messages are readable by addons inside restricted instances.
- Everyone with the addon should be on the same version (2.7.0 or later for the Greed / Pass window). A clicker on an older version is ignored, and you'll see a warning.
