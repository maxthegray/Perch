# Saved shelves: design

## Goal

Clear a full shelf in one click, use Perch normally, and get that exact shelf back later.
Example: a shelf full of application files that Max returns to for weeks, kept separate from
whatever passes through Perch in between.

Success: save, switch away and switch back without losing, reordering or mixing up an item.

## Decisions

- **One main shelf, any number of others.** Main always exists and is plain Perch. It has no name on
  the card, since Max didn't want it called anything, and is "Default" in menus, where a row needs
  words. This document calls it Main. It can't be renamed or deleted. Exactly one shelf is open at a
  time, and everything Perch does (drops, drag-out, conversions) acts on it.
- **Saved shelves are ongoing, not snapshots.** Changes made while one is open stay with it.
  Files are never duplicated.
- **A home to come back to.** Two earlier versions felt wrong in use: a "Normal Shelf" with a Save Shelf
  command, then an "Untitled" shelf that turned into a dated one when a new shelf was started. Max made
  a shelf called "main" by hand, which is what this copies.
- **Coming home is relief.** Max wants the other shelves to feel like tension and Main like its
  resolution. So Main is bare, just its files, and the others always say where you are.
- **A pile, not a bar.** The name, a menu arrow and the + first shared a pill at the top of the card. Max
  hated it. Out of three mockups he was torn between a pile of shelves and swiping between them, so this
  is both: the other shelves are a pile under the card, and a swipe goes through it.
- **Perch never asks for a name.** A shelf is named after its first item until Max renames it.
- **+ starts Main over.** What was on Main becomes a saved shelf and Main is empty, in one click with no
  questions. A version where + opened a separate empty shelf and left Main alone was built and dropped:
  it is not what Max expects a + to do. Every other shelf has a house instead, which goes back to Main.
- **An empty Main isn't a shelf.** Max: "you should never have a saved empty tab". Main exists even when
  empty, but while another shelf is open it is only listed if it holds something.
- **Tier:** a regular setting, "Multiple shelves" under Shelf, on by default. It started in Labs. Off with
  no saved shelves means nothing runs.
- **Never strands files:** if the switch is turned off while saved shelves exist, the pile and the Shelves submenu stay, without New Shelf, until the last one is gone.

## Behavior

A **Shelves** submenu appears in the shelf's right-click menu and the menu bar icon's menu:

- Main, then the others, newest first, each with its item count. The open one is checked. Picking
  another switches to it, and shows the shelf if it was hidden. An empty Main is left out while another
  shelf is open.
- **New Shelf**: puts everything on Main away as a saved shelf and opens Main, now empty. The saved shelf
  is named after its first item, with a number if that name is taken. From another shelf it does the
  same and leaves that shelf alone. Disabled while an empty Main is open.
- **Rename Shelf** (another shelf open): edits the name on the card, or in an alert when the card is
  hidden. A blank name brings back the automatic one. Duplicate names are allowed.
- **Return All Items** (another shelf open): files go back where they came from. Anything that
  can't, such as clippings, files with no recorded origin and files whose return failed, moves to
  Main. The shelf is then removed and Main opens. If it holds items
  Perch could not read, it stays, and an alert says so.
- **Delete Shelf** (another shelf open): confirms with the name and item count, then permanently
  deletes it, as Delete does for items today. Linked files stay where they are. Files dragged out
  moments earlier are kept until the next launch, since their destination may still be reading them.

On the card:

- **The pile.** While the pointer is on Perch, every shelf that isn't open shows an edge under the card. At
  rest they are hidden behind it and don't take clicks. Only five edges show, each a little thinner than the
  last: with ten it looked like a lampshade. Clicking them spreads the pile into a list of every shelf, below
  the card, or beside it, level with its bottom, where there is no room below. The list never covers the card,
  and only scrolls when it is taller than the screen. Each row has previews of the first three items, the
  name and the item count. Main is a house without a name. Clicking a row opens it. Pointing at one shows a
  pencil and a trash can. The trash asks first, like Delete Shelf, and leaves the list open. Moving the pointer away, Escape or a click between rows closes the list.
- **Swiping.** Two fingers sideways on the card go through the shelves, Main first and then newest to
  oldest, then round to Main again. Max: "swiping left all the way should create the default shelf again".
  Main is always in the loop, even empty and left out of the pile. While Main has something on it, a New
  shelf stop after the last shelf does what + does, so all the way round is always a fresh shelf. One swipe is one shelf, however long it coasts. The card follows the fingers a little and
  springs back from a small nudge. The old card flies off the way the fingers went. While it gives way, a
  label beside it names the shelf it is heading for, or shows the house for Main. It is on the side that
  shelf comes from, or the open side when the card is against the edge of the screen, never on the card.
- **The round button** hangs from the card's bottom edge, low enough to stay clear of the items, and only
  shows under the pointer: a **+** for New Shelf on
  Main, a house back to Main anywhere else. An empty Main has no button when it is open, and nothing worth
  going back to when it isn't: the open shelf then has a + that puts it in the pile and opens Main. With the
  setting off there is no +, so the house stays.
- **Names.** Every shelf but Main shows its name at the top left of the card, below the grab handle when
  there is one. Double-clicking it edits it in place. In the list, the pencil edits a name without opening
  the shelf, and double-clicking a row opens the shelf and then edits its name. Return or clicking away
  keeps the new name, Escape the old one. Clicks on the name never count toward triple-click to hide. The
  card is at least wide enough for the name, up to 200 points; longer ones are truncated.
- **Coming home.** The name folds away and the rows drop softly into place. The pointer is still on the
  card, so Main stays bare until it leaves and returns.
- A smaller shelf can end up away from the pointer that opened it. The shelf stays up, and further swipes
  still reach it, until the pointer moves off.
- Reduce Motion turns off the flying cards, the spreading and the drop.

The open shelf is remembered across restarts. If it can't be found, Main opens.

**An emptied shelf removes itself.** When the last item is deleted, returned or dragged out, the shelf goes
and Main opens on the card. If Main is empty too, the card hides as it does without saved shelves. Max
asked for this after emptied shelves stayed in the pile.

- It waits while Perch is busy (below), since a file or the result of a conversion may still land there.
- A shelf with items Perch could not read is not empty, and stays.
- If the last item was dragged out and the destination fails to take it, the shelf comes back with it.
- Shelves that are already empty are removed at launch.

**When switching is blocked.** Every action in the submenu is disabled, with a line saying
"Waiting for Perch to finish", and the pile, a swipe and the button only beep, while any of these is true:

- a dropped file is still copying or arriving (promised files stop blocking at the existing
  30-second timeout)
- a conversion is running, or a Merge or Split PDF window is open
- a row is being deleted or returned

## Storage

Main keeps its current location. Each other shelf is a folder with the same layout:

```
Perch/
  index.json, items/<uuid>/        the main shelf, unchanged
  shelves/<shelf-uuid>/
    shelf.json                     id, name, createdAt
    index.json, items/<uuid>/
```

Switching points `ItemStore` at another folder and moves nothing. Older Perch versions ignore
`shelves/`, so they can't sweep saved items. The rejected alternative, one `items/` folder plus a
list of which item belongs where, needs less code, but an older build would delete every saved
item at launch.

**New Shelf order** (all moves are renames on one volume):

1. Create the shelf folder and write `shelf.json`.
2. Write its `index.json` with every item ID, in order.
3. Move each item folder.
4. Rewrite Main's `index.json`.

A crash at any point leaves each item folder in one place and listed by the index beside it.
Loading already ignores an index entry whose folder is gone. If a move fails without a crash,
the moved folders go back, the new shelf is removed, and an alert says nothing was moved.

**Damage:** a saved shelf with an unreadable `shelf.json` is listed as "Unnamed Shelf". Unreadable
items or indexes follow `ItemStore`'s existing degraded mode, per shelf. Items Main could
not read stay there when the rest moves to a new shelf.

## Architecture

New:

- `Model/SavedShelfLibrary.swift`: lists, creates, renames and deletes saved shelves on disk, and
  finds which shelf holds an item. No AppKit.
- `App/SavedShelvesCoordinator.swift`: the open shelf, the blocked check, new, switch, return and
  delete, and the alerts. Keeps this logic out of `ShelfController`, which only wires it up.
- `UI/SavedShelvesMenu.swift`: builds the submenu for both menus.
- `Windows/ShelfPileController.swift`: the pile and the round button. The card fills its window exactly and
  much of `ShelfController` reads that window's frame, so both are windows of their own that follow the
  card. They take clicks in AppKit, and let everything through during a drag or while the card is hidden.
- `UI/ShelfPileLayout.swift`, `UI/ShelfPileView.swift`: where the shelves go, and how they are drawn. The
  card is translucent, so nothing is drawn behind it.
- `UI/ShelfSwipeTracker.swift`: tells a swipe from a scroll and turns it into single steps.
- `Windows/ShelfCardFlight.swift`: the picture of the old card that flies off or sinks into the pile.
- `Windows/ShelfSwipeLabel.swift`: the name of the shelf a swipe is heading for.
- `Windows/ShelfCardPull.swift`: the card giving way under a swipe. Anything else that moves or resizes the
  card meanwhile wins.
- `UI/InlineRename.swift`: the text field for names, shared by the rows, the card and the pile.

Changed:

- `HoldingDirectory`: adds `shelvesDir` and `shelf(_:)`, which returns a `HoldingDirectory` rooted
  at that shelf's folder.
- `ItemStore`:
  - Its holding directory becomes switchable. A switch publishes `items` once, with no empty state
    in between, which would otherwise hide the card.
  - Switching never sweeps. Dragged-out items keep their folder for 15 minutes so slow destinations
    can read them, and a sweep on switch would delete those. Every shelf is swept at launch only.
  - `unretire` puts an item back on the shelf its folder belongs to, even if that shelf is closed. If
    the shelf was removed meanwhile, it comes back with the item.
- `PasteboardSnapshotter`: checks new item folders against the store's open shelf, not a fixed root.
- `ShelfController`: keeps the card high enough for the edges under it. Late promised files are added to their item on whichever shelf holds it. Today
  an item missing from the open shelf means the late file is deleted. Arrival exclusions also cover
  closed shelves, so their files are never offered as new downloads.
- `ClipboardCoordinator`: its check for clips of deleted shelf files covers `shelves/` too. A copied file
  is only its location, so when items move to another shelf, the clipboard (if Perch wrote it) and the
  clipboard history are pointed at the new place.
- `ThumbnailStore`: forgets failed previews on a switch, so a preview interrupted by a save retries.
- Smart Perch: reloads its stored names and suggestions after a switch.
- `ShelfSettingsPane`: the "Multiple shelves" switch.

## Builds on: Return keeps files it can't put back

`ItemStore.returnToOrigin` used to remove an item even when moving its file back failed, deleting
the only copy. Fixed separately on 2026-12-25: the item stays, listing only the files that did not
go back. Return All Items relies on this to know what to move to Main.

## Known limits

- A promised file that arrives after the 30-second timeout, for an item that has since been saved,
  is not added to that item.

## Out of scope for v1

Saving only selected items, moving items between shelves, sorting shelves automatically, syncing,
keyboard shortcuts, and remembering a shelf's position or size.

## Testing

`PerchTests`, against temporary folders:

- New Shelf, switch and switch back keep items, order and file contents; `items` publishes once.
- An interruption after each save step loses and duplicates nothing after a relaunch.
- A failed move rolls back.
- Launch cleanup never removes items on any shelf; switching never removes a dragged-out item.
- A failed drag-out after a switch, a new shelf or a removal returns the item to the right shelf.
- A late promised file reaches an item on a closed shelf.
- An emptied shelf goes away, but not while busy or holding unreadable items, and never Main.
- Return All Items: normal files, clippings, linked files, name clashes and an unwritable origin.
- Unreadable `shelf.json`, and a remembered shelf that no longer exists.
- An empty Main is in neither the pile nor the menu while another shelf is open, unless the setting is off.
- Turning the setting off keeps the submenu while saved shelves exist, and hides it when none do.
- Every blocked condition disables switching.
- Swipes: one step each, nudges, the loop through Main, vertical scrolling, coasting and mouse wheels.
- Deleting a closed shelf: asks first, leaves the open shelf alone, and keeps a shelf something arrived on.
- The pile: where edges and rows are drawn and clicked, keeping up with the card, room at the bottom of the
  screen, renaming, and letting drags through.

Manual: swipe on a trackpad, save, switch and restart in the real app, and check each layout and size.
