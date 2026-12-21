-- Generated from CHANGELOG.md by tools/embed-changelog.sh. Do not edit by hand.
local _, ns = ...
ns.changelog = [==[
# Changelog

## 3.2.0

- **Every roll now says what it's for.** Hover over an item and **Ctrl+Shift+Left-click** it to roll for that item: everyone's window shows the item's icon and name, and hovering the icon shows its tooltip. Change the click under **Item roll hotkey** in the options, or bind a key in **Esc > Key Bindings > AddOns > Weighted Roll** and press it while hovering an item.
- **Left-click the minimap dice** for a **Chest roll** ("Rolling for Chest"). **Right-click** it to type what the roll is for ("Rolling on ..."), or use `/wr on <text>`. **Ctrl-click** shows the last results (that used to be right-click).
- The roll window now has **Need**, **Greed** and **Pass**. **Need beats Greed**, like the game's loot rolls: if anyone rolls Need, only Need rolls can win. Winning gives the same penalty either way. A `/roll` from someone without the addon counts as Greed.
- Rolled just before the roll started? You now get the window too, showing your kept roll: Need or Greed says how it counts, Pass withdraws it, and not answering keeps it as Greed.
- Chat and the results popup say what was rolled for and whether the winner picked Need or Greed.
- New **Undo last roll** button in the results popup, for the player who started the roll: the winner loses the win, a removed shared level goes back on, and the group gets the corrected weights. Only the latest roll, and only once.
- The simulator has Need too.
- **Everyone in the group needs to update to 3.2.0.** Older versions are treated as not having the addon and asked to `/roll`.

## 3.1.0

- The **Reset everyone's weights** button moved from the options panel to the bottom of the results popup, under everyone's penalties. Right-click the minimap button to open the popup. `/wr reset` still works too.
- The options panel no longer has a **Show results** button. Right-click the minimap button or type `/wr show` to open the results popup.

## 3.0.0

- The addon no longer joins a hidden chat channel. It now talks to the other addons in your group with addon messages sent to the party, raid or instance group, the way other group addons do. These never show in anyone's chat.
- This fixes General (and other channels) sometimes moving to a different number, which happened when the hidden channel joined before General, for example right after logging in or inside a dungeon. Channels it already moved stay moved, because the game saves the channel order: logging out and back in doesn't fix it. To get the usual numbers back, quit WoW completely, then delete `chat-cache.txt` in `WTF/Account/<account>/<realm>/<character>/` (and in `WTF/Account/<account>/` if that isn't enough). This also resets which chat tab shows which channel.
- **Everyone in the group needs to update to 3.0.0.** Version 3 and older versions can't hear each other: each side treats the other as not having the addon and asks them to `/roll` by hand.

## 2.10.0

- The download now includes the README and the changelog.

## 2.9.1

- New look for the results popup, the changelog and the simulator: a dark panel with a gold edge, and a title bar with the dice icon.
- The Greed / Pass popup now looks like the game's own loot roll window, with the Greed button and a Pass (X) button to its right.

## 2.9.0

- Added a simulator. Click **Simulate** in the options panel (or type `/wr sim`) to try a roll with four made-up players. Click Roll and answer your own Greed / Pass popup, then have each made-up player click Greed, click Pass, type `/roll`, or do nothing. Tick a player's **Addon** box to have them act as if they have the addon: they get the Greed / Pass popup, a popup they don't answer counts as a pass, and they re-roll by themselves in a tie-break. Unticked, they're asked to `/roll` like someone without the addon. You see what chat would say and what the results popup would show, ties and tie-breaks included.
- Nothing in the simulator is sent to your group, it never does a real /roll, and it never changes the real weights. Simulated wins only carry over to the next simulated roll; **Reset** clears them.

## 2.8.0

- Added an in-game changelog. Open it with the **ChangeLog** button in the options panel, or `/wr changelog`.
- After an update, the changelog opens by itself the first time you log in.

## 2.7.0

- Players with the addon no longer roll automatically. A Greed / Pass window pops up instead (like the game's loot roll): Greed rolls, Pass sits it out. Not answering before the bar runs out counts as a pass. Good for chests and anything else not everyone wants.
- Results in chat and the results popup list who passed. If everyone passes, chat says "Everyone passed."
- Tie-break re-rolls still roll automatically, with no window.
- The wait now defaults to 30 seconds (the option is now "Time to choose Greed or Pass"). If yours was still the old default of 10, it's moved to 30.
- Everyone should update to 2.7.0. Rolls started by older versions are ignored (you're told to /roll yourself if you want in), and players still on an older version are asked in chat to /roll by hand.

## 2.6.3

- The winner line in party/raid chat is wrapped in star icons so it stands out, and addon users see it in color. (It was meant to stand out before, but went out as plain text.)
- Each roll on the "Rolls:" and "Tie-break" lines has its score in square brackets, e.g. `Rolls: Bob [67 (87-20)], Alice [50]`.
- Chat no longer says "Everyone was down at least -10, so -10 was removed from everyone." The penalties are still lowered the same way.

## 2.6.2

- The minimap button's tooltip shows the addon version.

## 2.6.1

- Packaged for CurseForge: the addon now sits at the repository root, and the version comes from the release tag.

## 2.6.0

- Every won Need/Greed loot roll (Need, Greed, Disenchant, Transmog) by a group member now counts as a win. Before, only Need wins counted by default, and a Greed win was skipped without any message.
- Removed the Need/Greed checkboxes and `/wr need` / `/wr greed`.

## 2.5.0

- A plain `/roll` made in the 20 seconds before Roll is clicked now counts, and that player isn't asked to roll again.

## 2.4.0

- Winning a Need/Greed loot roll counts as a win, the same as winning a weighted roll.

## 2.3.0

- Added an options panel under **Esc > Options > AddOns > Weighted Roll** (also shift-click the minimap button, or `/wr options`).

## 2.2.0

- The results popup can be moved in Edit Mode, and its fade time is configurable.

## 2.1.1

- Removed the debug commands (`/wr debug`, `/wr log`, `/wr clearlog`).

## 2.1.0

- Fixed name matching for WoW: Forever's "First Last" character names, which caused every roll to be dropped.

## 2.0.0

- Everyone does a standard 1-100 `/roll`, and each player's win penalty is subtracted from the result.
- Players without the addon can take part: they're asked to `/roll` in group chat.

## 1.0.0

- First release: one click makes every group member with the addon roll, and each win lowers the winner's later rolls.
]==]
