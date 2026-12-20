# Weighted Roll

A **WoW: Forever** addon (interface 16001) that rolls for the whole group with one click, with a weighting system that spreads wins around.

## How it works

1. **Everyone does a plain `/roll` (1-100).** Weighting is a penalty that's subtracted from the roll afterwards, so nobody needs a special range.
2. **The addon is optional.** Players with it talk to each other with addon messages sent to the group, which never show in anyone's chat, and get a **Greed / Pass** window (see the next step). Players without it just type `/roll`, and the clicker's addon reads their roll from chat.
3. **Whoever clicks Roll is in charge of that roll.** They left-click the minimap dice (or type `/wr`), and the request goes out to the other addons in the group. If anyone in the group doesn't have the addon, the clicker's addon posts in party/raid chat who needs to type `/roll`.
   - **Greed or Pass:** everyone with the addon, the clicker included, gets a small window like the game's loot roll: "Weighted Roll from Alice", a countdown bar, and **Greed** and **Pass** buttons. Greed does your `/roll`. Pass sits this roll out, and so does not answering before the bar runs out (30 seconds by default). Handy for chests and anything else not everyone wants. You can drag the window wherever you like.
   - Tie-break re-rolls don't ask again: the tied players already chose Greed, so they roll automatically.
4. **Rolled a moment too early? It still counts.** Anyone in the group who did a plain `/roll` in the 20 seconds before Roll was clicked keeps that roll and isn't asked again (no Greed / Pass window). The addon says so in party/raid chat (`Already rolled, counting it: Bob 87`). If they rolled more than once in those 20 seconds, only the first one counts. If everyone already rolled, the results come out right away. Rolls made during an earlier weighted roll are never reused.
5. **Only a player's first `/roll` counts.** A roll with a different range (like `/roll 50`) is ignored, and the addon asks that player to use a plain `/roll`. Rolls older than 20 seconds and rolls by players who aren't in the round are ignored.
6. The clicker's addon waits 30 seconds, or longer if the `/roll` wait (20 seconds) is set higher and someone has to type `/roll` (it finishes early once everyone has rolled or passed). Then it:
   - **Posts the results to party/raid chat:** the winner, every score with the roll and penalty behind it (e.g. `Bob 67 (87-20)`), who passed (`Passed: Bob`), and anyone without the addon who didn't roll. If everyone passes, it just says `Everyone passed.`
   - **Shows a popup** with the same details plus everyone's penalty for the next roll. It stays up for 10 seconds, then fades out (change this in the options). Hovering over it keeps it open.
7. **Weighting:** each win adds a 10-point penalty to the winner's later rolls (`0` → `-10` → `-20` …). The largest penalty is `-90`. Both numbers can be changed in the options.
8. **Shared level removed:** when everyone in the group is down at least one level, that level comes off everyone.
9. **Ties:** only a tie for the highest score matters. The tied players automatically re-roll (players without the addon are asked to `/roll` again) until one wins, and the popup and chat show every tie-break round. If it's still tied after 5 re-rolls, there's no winner. Ties lower down are ignored.
10. **The game's own loot rolls (Need / Greed) count as wins too.** See [Using it with the game's loot rolls](#using-it-with-the-games-loot-rolls) below.
11. **Weights last as long as you're in the group.** Leaving clears your weight, and players who join partway through get the current weights automatically. Anyone with the addon can be the next clicker.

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

Open the options panel from **Esc > Options > AddOns > Weighted Roll**, by shift-clicking the minimap button, or with `/wr options`. It has a slider and number box for each setting below, a checkbox for the minimap button, and a button to restore the default settings. To reset everyone's weights, use the **Reset everyone's weights** button at the bottom of the results popup (right-click the minimap button to open it) or `/wr reset`. The **ChangeLog** button at the top right lists what changed in each version. It also opens by itself the first time you log in after an update. The **Simulate** button next to it opens a window where you can try a roll with four made-up players: click Roll, answer your own Greed / Pass popup, and have each player click Greed, click Pass, type `/roll`, or do nothing. Each player's **Addon** box sets whether they act as if they have the addon. Nothing is sent to your group and the real weights don't change. Changes take effect right away and are saved per character. Each roll uses the settings of the player who clicks Roll.

## Controls

| Action | Effect |
|---|---|
| Left-click minimap button | Roll for the group |
| Right-click minimap button | Show the last results again |
| Shift-click minimap button | Open the options |
| Drag minimap button | Move it around the minimap |
| `/wr` or `/wr roll` | Roll for the group |
| `/wr show` | Show the last results again |
| `/wr options` | Open the options panel |
| `/wr changelog` | Show what changed in each version |
| `/wr sim` | Open the simulator (try a roll with made-up players) |
| `/wr reset` | Reset all weights for the whole group |
| `/wr step <n>` | Penalty added per win (default 10) |
| `/wr cap <n>` | Largest possible penalty (default 90) |
| `/wr timeout <sec>` | Seconds players get to click Greed or Pass (default 30) |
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
