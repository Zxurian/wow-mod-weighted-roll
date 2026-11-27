# Weighted Roll

A **WoW: Forever** addon (interface 16001) that rolls for the whole group with one click, with a weighting system that spreads wins around.

## How it works

1. **Everyone does a plain `/roll` (1-100).** Weighting is a penalty that's subtracted from the roll afterwards, so nobody needs a special range.
2. **The addon is optional.** Players with it join a hidden chat channel shared by the group (named from the group leader's name, never shown in any chat window) and roll automatically. Players without it just type `/roll`, and the clicker's addon reads their roll from chat.
3. **Whoever clicks Roll is in charge of that roll.** They left-click the minimap dice (or type `/wr`), and the request goes out over the hidden channel. If anyone in the group doesn't have the addon, the clicker's addon posts in party/raid chat who needs to type `/roll`.
4. **Rolled a moment too early? It still counts.** Anyone in the group who did a plain `/roll` in the 20 seconds before Roll was clicked keeps that roll and isn't asked again. The addon says so in party/raid chat (`Already rolled, counting it: Bob 87`). If they rolled more than once in those 20 seconds, only the first one counts. If everyone already rolled, the results come out right away. Rolls made during an earlier weighted roll are never reused.
5. **Only a player's first `/roll` counts.** A roll with a different range (like `/roll 50`) is ignored, and the addon asks that player to use a plain `/roll`. Rolls older than 20 seconds and rolls by players who aren't in the round are ignored.
6. The clicker's addon waits 10 seconds when everyone has the addon, or 20 seconds when someone has to type `/roll` (it finishes early once everyone has rolled). Then it:
   - **Posts the results to party/raid chat:** the winner, every score with the roll and penalty behind it (e.g. `Bob 67 (87-20)`), and anyone who didn't roll.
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
- **Need wins count. Greed wins don't**, unless you turn on "Greed wins add a penalty" in the options (or `/wr greed`). That keeps a Greed win on vendor trash from costing anyone. Disenchant and Transmog wins never count. If the chat line doesn't say which button the winner pressed, the addon uses the earlier "has selected Need for:" line, and if it missed that too, it treats the win as Need.
- You'll see a line in your chat window (`Bob won [Shiny Sword] (Need roll). Penalty for the next roll: -10.`) and the results popup shows the last loot win it counted. Nothing is posted to party/raid chat.
- Only wins by people in your group count. Personal loot, master loot and trading don't count.
- Every player's addon counts loot wins on its own, using its own settings. If someone's addon missed a win (for example, they were too far away to see the loot message) or has different settings, it gets corrected on the next weighted roll, since everyone takes the weights from the player who clicks Roll.
- **Use one or the other for each item.** If your group rolls Need/Greed on an item and then also does a weighted roll for it, the winner is counted twice.
- Untested: inside restricted instances the game may hide loot chat from addons, and then loot wins there won't be counted.

## Install

Copy the `WeightedRoll` folder into `World of Warcraft/_forever_/Interface/AddOns/`, then restart the game (`/reload` may not pick up a new addon).

## Options

Open the options panel from **Esc > Options > AddOns > Weighted Roll**, by shift-clicking the minimap button, or with `/wr options`. It has a slider and number box for each setting below, checkboxes for counting Need and Greed loot wins and for the minimap button, and buttons to reset everyone's weights, show the results, and restore the default settings. Changes take effect right away and are saved per character. Each roll uses the settings of the player who clicks Roll.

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
| `/wr reset` | Reset all weights for the whole group |
| `/wr step <n>` | Penalty added per win (default 10) |
| `/wr cap <n>` | Largest possible penalty (default 90) |
| `/wr timeout <sec>` | Seconds to wait when everyone has the addon (default 10) |
| `/wr wait <sec>` | Seconds to wait when someone has to type `/roll` (default 20) |
| `/wr fade <sec>` | Seconds the results popup stays up before fading, `0` = until closed (default 10) |
| `/wr need` | Turn on/off counting Need loot wins as wins (default on) |
| `/wr greed` | Turn on/off counting Greed loot wins as wins (default off) |
| `/wr minimap` | Show/hide the minimap button |
| Drag results popup | Move it (also movable in Edit Mode, where it shows highlighted) |

## Notes

- Built for WoW: Forever, which uses the modern (Mainline) addon API. When Forever patches, update `## Interface:` in the TOC, or enable "Load out of date AddOns".
- The hidden channel uses one of your custom channel slots (the client allows 10). The addon joins it about 5 seconds after login, and switches channels when the group or leader changes.
- The 20-second window is measured from when each `/roll` showed up in the clicker's chat, using the server clock. The clicker can only reuse rolls they saw, so someone who rolled out of range of the clicker has to roll again.
- The addon knows a player has it once it has heard from their addon over the hidden channel (players with it announce themselves when they join the group). Anyone it hasn't heard from is asked to `/roll` by hand. If someone with the addon is asked too, they still roll automatically.
- If the hidden channel can't be reached (for example, if Forever's instance restrictions block addon messages sent over a custom channel), the clicker's addon falls back to asking everyone to `/roll` and reads every roll from chat. Untested: whether roll messages are readable by addons inside restricted instances.
- Everyone with the addon should be on the same version. A clicker on an older version is ignored, and you'll see a warning.
