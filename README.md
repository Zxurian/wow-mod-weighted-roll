# Weighted Roll

A **WoW: Forever** addon (interface 16001) that rolls for the whole group with one click, with a weighting system that spreads wins around.

## How it works

1. **Everyone does a plain `/roll` (1-100).** Weighting is a penalty that's subtracted from the roll afterwards, so nobody needs a special range.
2. **The addon is optional.** Players with it join a hidden chat channel shared by the group (named from the group leader's name, never shown in any chat window) and roll automatically. Players without it just type `/roll`, and the clicker's addon reads their roll from chat.
3. **Whoever clicks Roll is in charge of that roll.** They left-click the minimap dice (or type `/wr`), and the request goes out over the hidden channel. If anyone in the group doesn't have the addon, the clicker's addon posts in party/raid chat who needs to type `/roll`.
4. **Only a player's first `/roll` counts.** A roll with a different range (like `/roll 50`) is ignored, and the addon asks that player to use a plain `/roll`. Rolls made before the request or by players who aren't in the round are ignored.
5. The clicker's addon waits 10 seconds when everyone has the addon, or 20 seconds when someone has to type `/roll` (it finishes early once everyone has rolled). Then it:
   - **Posts the results to party/raid chat:** the winner, every score with the roll and penalty behind it (e.g. `Bob 67 (87-20)`), and anyone who didn't roll.
   - **Shows a popup** with the same details plus everyone's penalty for the next roll. It stays up for 10 seconds, then fades out (change this in the options). Hovering over it keeps it open.
6. **Weighting:** each win adds a 10-point penalty to the winner's later rolls (`0` → `-10` → `-20` …). The largest penalty is `-90`. Both numbers can be changed in the options.
7. **Shared level removed:** when everyone in the group is down at least one level, that level comes off everyone.
8. **Ties:** only a tie for the highest score matters. The tied players automatically re-roll (players without the addon are asked to `/roll` again) until one wins, and the popup and chat show every tie-break round. If it's still tied after 5 re-rolls, there's no winner. Ties lower down are ignored.
9. **Weights last as long as you're in the group.** Leaving clears your weight, and players who join partway through get the current weights automatically. Anyone with the addon can be the next clicker.

### Example (players A, B, C, D)

| Roll | Winner | A | B | C | D |
|---|---|---|---|---|---|
| 1 | A | -10 | 0 | 0 | 0 |
| 2 | C | -10 | 0 | -10 | 0 |
| 3 | B | -10 | -10 | -10 | 0 |
| 4 | C | -10 | -10 | -20 | 0 |
| 5 | D | 0 | 0 | -10 | 0 |

On roll 5 everyone reached at least -10, so -10 was removed from everyone.

## Install

Copy the `WeightedRoll` folder into `World of Warcraft/_forever_/Interface/AddOns/`, then restart the game (`/reload` may not pick up a new addon).

## Options

Open the options panel from **Esc > Options > AddOns > Weighted Roll**, by shift-clicking the minimap button, or with `/wr options`. It has a slider and number box for each setting below, a checkbox for the minimap button, and buttons to reset everyone's weights, show the results, and restore the default settings. Changes take effect right away and are saved per character. Each roll uses the settings of the player who clicks Roll.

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
| `/wr minimap` | Show/hide the minimap button |
| Drag results popup | Move it (also movable in Edit Mode, where it shows highlighted) |

## Notes

- Built for WoW: Forever, which uses the modern (Mainline) addon API. When Forever patches, update `## Interface:` in the TOC, or enable "Load out of date AddOns".
- The hidden channel uses one of your custom channel slots (the client allows 10). The addon joins it about 5 seconds after login, and switches channels when the group or leader changes.
- The addon knows a player has it once it has heard from their addon over the hidden channel (players with it announce themselves when they join the group). Anyone it hasn't heard from is asked to `/roll` by hand. If someone with the addon is asked too, they still roll automatically.
- If the hidden channel can't be reached (for example, if Forever's instance restrictions block addon messages sent over a custom channel), the clicker's addon falls back to asking everyone to `/roll` and reads every roll from chat. Untested: whether roll messages are readable by addons inside restricted instances.
- Everyone with the addon should be on the same version. A clicker on an older version is ignored, and you'll see a warning.
