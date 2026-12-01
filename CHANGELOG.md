# Changelog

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
