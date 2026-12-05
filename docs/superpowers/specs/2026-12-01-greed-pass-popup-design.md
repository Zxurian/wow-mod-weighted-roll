# Greed / Pass popup — design

## Why
Weighted rolls get used for chests and anything else, where not everyone
wants a shot. Today every addon user rolls automatically. Players need a way
to opt out, and opting out (or ignoring it) must not count as a roll.

## Goals
- A roll request shows addon users a popup like the native loot roll frame,
  with only **Greed** and **Pass**. Text: "Weighted Roll from <clicker>".
- Greed does the `/roll`. Pass tells the clicker you passed. No answer
  before time runs out = pass.
- The winner line in party/raid chat stands out.

## Non-goals
- No item link / icon in the popup.
- No change for players without the addon (they still type `/roll`), or
  for players whose roll from the 20 s before the click is reused (they get
  no popup).

## Approaches
1. **Popup on every addon user, new PAS message (picked).** Only way that
   lets each player decide for themselves.
2. Clicker-only popup / clicker decides for others: doesn't let people opt
   out themselves. Rejected.

Chat coloring: color codes are blocked in player chat, so:
- The winner line is sent wrapped in `{star}` raid-marker icons (visible to
  everyone).
- Addon users' chat filter rewrites that line locally to a colored version
  (user asked for both).

## Design
- **Popup:** small frame styled like the group-loot frame (dice icon,
  "Weighted Roll from X", countdown status bar, Greed + Pass buttons).
  Shown on REQ for the first round only, including on the clicker's own
  client. Several popups at once aren't possible (one round at a time);
  a new REQ replaces an open popup.
- **Pass:** new `PAS\t<id>` message; the clicker records the sender as
  passed. A popup that times out sends PAS. The clicker passing records
  itself directly. Round ends early once everyone has rolled or passed.
- **Tie-breaks:** tied players already chose Greed, so they roll
  automatically (no popup), as today.
- **Timing:** `timeout` default becomes 30 s, and every round lasts that
  long, including rounds with manual `/roll` players (the `wait` setting is
  kept for when it's longer). The popup countdown matches the clicker's
  timeout (sent in REQ) minus a small margin so the PAS/roll lands in time.
- **Results:** chat and popup list "Passed:" separately from "No roll:"
  (no-roll = non-addon players who never rolled). Passed players are
  ignored for winner, ties and weights, as no-roll is today.
- **Protocol:** bump `PROTO` to 3, since old clients would still auto-roll.
- **Chat color:** already shipped in 2.6.3 (`{rt1}` stars around the
  winner line, `WinnerFilter` recolors it for addon users). No work here.
- README, TOC notes and version (2.7.0) updated; release per the usual
  workflow.

## Left to the builder
Exact colors, frame art/size, popup placement (default near the native
loot frame position, draggable).
