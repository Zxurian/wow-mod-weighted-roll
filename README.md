# Weighted Roll

A **WoW: Forever** addon (interface 16001) that rolls for the whole group with one click, with a weighting system that spreads wins around.

## How it works

1. **Everyone in the group needs the addon.** It automatically joins a hidden chat channel shared by the group. The channel name comes from the group leader's name, and it doesn't show in any chat window.
2. **Whoever clicks Roll is in charge of that roll.** They left-click the minimap dice (or type `/wr`), and the request goes out over the hidden channel.
3. Each player's addon does that player's own real `/roll` with their weighted range, then sends the result back to the clicker.
4. After 5 seconds the clicker's addon:
   - **Posts the results to party/raid chat:** the winner, every roll with any downweight, and anyone who didn't answer.
   - **Shows a popup** with the same details plus everyone's range for the next roll. It stays up for 10 seconds, then fades out. Hovering over it keeps it open.
5. **Weighting:** each win takes 10 off the winner's range (`1-100` → `1-90` → `1-80` …). The lowest range is `1-10`.
6. **Shared level removed:** when everyone in the group is down at least one level, that level comes off everyone.
7. **Ties:** only a tie for the highest roll matters. The tied players automatically re-roll with their same weighted ranges until one wins, and the popup and chat show every tie-break round. If it's still tied after 5 re-rolls, there's no winner. Ties lower down are ignored.
8. **Weights last as long as you're in the group.** Leaving clears your weight, and players who join partway through get the current weights automatically. Anyone can be the next clicker.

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

## Controls

| Action | Effect |
|---|---|
| Left-click minimap button | Roll for the group |
| Right-click minimap button | Show the last results again |
| Drag minimap button | Move it around the minimap |
| `/wr` or `/wr roll` | Roll for the group |
| `/wr show` | Show the last results again |
| `/wr reset` | Reset all weights for the whole group |
| `/wr step <n>` | Range lost per win (default 10) |
| `/wr floor <n>` | Smallest possible range (default 10) |
| `/wr base <n>` | Normal range (default 100) |
| `/wr timeout <sec>` | Seconds to wait for rolls (default 5) |
| `/wr minimap` | Show/hide the minimap button |

## Notes

- Built for WoW: Forever, which uses the modern (Mainline) addon API. When Forever patches, update `## Interface:` in the TOC, or enable "Load out of date AddOns".
- The hidden channel uses one of your custom channel slots (the client allows 10). The addon joins it about 5 seconds after login, and switches channels when the group or leader changes.
- Untested: whether Forever's instance restrictions also block addon messages sent over a custom channel. If rolls fail inside a dungeon, you'll see "Couldn't send the roll request".
