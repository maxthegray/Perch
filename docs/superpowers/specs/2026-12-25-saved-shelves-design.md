# Saved shelves: design

## Goal

Clear a full shelf in one click, use Perch normally, and get that exact shelf back later.
Example: a shelf full of application files that Max returns to for weeks, kept separate from
whatever passes through the normal shelf in between.

Success: save, switch away and switch back without losing, reordering or mixing up an item.

## Decisions

- **One normal shelf, any number of saved ones.** The normal shelf always exists. Exactly one
  shelf is open at a time, and everything Perch does (drops, drag-out, conversions) acts on it.
- **Saved shelves are ongoing, not snapshots.** Changes made while one is open stay with it.
  Files are never duplicated.
- **Name:** "Save Shelf", because "put away" already means hiding the shelf.
- **Tier:** Labs, off by default. Off with no saved shelves means nothing runs.
- **Never strands files:** if the switch is turned off, or Labs is locked, while saved shelves
  exist, the Shelves submenu stays, without Save Shelf, until the last one is gone.

## Behavior

A **Shelves** submenu appears in the shelf's right-click menu and the menu bar icon's menu:

- "Normal Shelf", then saved shelves, newest first, each with its item count. The open one is
  checked. Picking another switches to it, and shows the shelf if it was hidden.
- **Save Shelf** (normal shelf open, at least one item): moves every item into a new saved shelf
  and leaves the empty normal shelf open. It asks for a name first; left blank, it uses
  "12 items, Dec 25". Cancel saves nothing.
- **Rename Shelf** (saved shelf open): edits the name on the card, or in an alert when the card is
  hidden. A blank name changes nothing.
  Duplicate names are allowed.
- **Return All Items** (saved shelf open): files go back where they came from. Anything that
  can't, such as clippings, files with no recorded origin and files whose return failed, moves to
  the normal shelf. The saved shelf is then removed and the normal shelf opens. If it holds items
  Perch could not read, it stays, and an alert says so.
- **Delete Shelf** (saved shelf open): confirms with the name and item count, then permanently
  deletes it, as Delete does for items today. Linked files stay where they are. Files dragged out
  moments earlier are kept until the next launch, since their destination may still be reading them.

While any shelf is saved, the open shelf's name shows at the top of the card, below the grab handle
when there is one. Without saved shelves the card has no name line and keeps its old height. The
name is also the quickest way to switch:

- Clicking it opens a menu of the shelves with Save Shelf or Rename Shelf below them. Return All
  Items and Delete Shelf stay in the right-click menu.
- Double-clicking a saved shelf's name edits it in place. Return or clicking away keeps the new
  name, Escape the old one. The menu waits a quarter of a second for the second click; clicking the
  arrow, or the normal shelf's name, opens it at once.
- Clicks on the name never count toward triple-click to hide.
- The card is at least wide enough for the name, up to 180 points. Longer names are truncated.

The open shelf is remembered across restarts. If it can't be found, the normal shelf opens. An
emptied saved shelf stays until it is deleted.

**When switching is blocked.** Every action in the submenu is disabled, with a line saying
"Waiting for Perch to finish", while any of these is true:

- a dropped file is still copying or arriving (promised files stop blocking at the existing
  30-second timeout)
- a conversion is running, or a Merge or Split PDF window is open
- a row is being deleted or returned

## Storage

The normal shelf keeps its current location. Each saved shelf is a folder with the same layout:

```
Perch/
  index.json, items/<uuid>/        normal shelf, unchanged
  shelves/<shelf-uuid>/
    shelf.json                     id, name, createdAt
    index.json, items/<uuid>/
```

Switching points `ItemStore` at another folder and moves nothing. Older Perch versions ignore
`shelves/`, so they can't sweep saved items. The rejected alternative, one `items/` folder plus a
list of which item belongs where, needs less code, but an older build would delete every saved
item at launch.

**Save order** (all moves are renames on one volume):

1. Create the shelf folder and write `shelf.json`.
2. Write its `index.json` with every item ID, in order.
3. Move each item folder.
4. Rewrite the normal shelf's `index.json`.

A crash at any point leaves each item folder in one place and listed by the index beside it.
Loading already ignores an index entry whose folder is gone. If a move fails without a crash,
the moved folders go back, the new shelf is removed, and an alert says nothing was saved.

**Damage:** a saved shelf with an unreadable `shelf.json` is listed as "Unnamed Shelf". Unreadable
items or indexes follow `ItemStore`'s existing degraded mode, per shelf. Items the normal shelf
could not read stay with the normal shelf when it is saved.

## Architecture

New:

- `Model/SavedShelfLibrary.swift`: lists, creates, renames and deletes saved shelves on disk, and
  finds which shelf holds an item. No AppKit.
- `App/SavedShelvesCoordinator.swift`: the open shelf, the blocked check, save, switch, return and
  delete, and the alerts. Keeps this logic out of `ShelfController`, which only wires it up.
- `UI/SavedShelvesMenu.swift`: builds the submenu for both menus.

Changed:

- `HoldingDirectory`: adds `shelvesDir` and `shelf(_:)`, which returns a `HoldingDirectory` rooted
  at that shelf's folder.
- `ItemStore`:
  - Its holding directory becomes switchable. A switch publishes `items` once, with no empty state
    in between, which would otherwise hide the card.
  - Switching never sweeps. Dragged-out items keep their folder for 15 minutes so slow destinations
    can read them, and a sweep on switch would delete those. Every shelf is swept at launch only.
  - `unretire` puts an item back on the shelf its folder belongs to, even if that shelf is closed.
- `PasteboardSnapshotter`: checks new item folders against the store's open shelf, not a fixed root.
- `ShelfController`: late promised files are added to their item on whichever shelf holds it. Today
  an item missing from the open shelf means the late file is deleted. Arrival exclusions also cover
  closed shelves, so their files are never offered as new downloads.
- `ClipboardCoordinator`: its check for clips of deleted shelf files covers `shelves/` too.
- `ThumbnailStore`: forgets failed previews on a switch, so a preview interrupted by a save retries.
- Smart Perch: reloads its stored names and suggestions after a switch.
- `LabsAccess.featureKeys` and the Labs pane: the new "Saved shelves" switch.

## Builds on: Return keeps files it can't put back

`ItemStore.returnToOrigin` used to remove an item even when moving its file back failed, deleting
the only copy. Fixed separately on 2026-12-25: the item stays, listing only the files that did not
go back. Return All Items relies on this to know what to move to the normal shelf.

## Known limits

- A copied shelf file, on the clipboard or in the clipboard history, points at its old location once
  its shelf is saved, so it no longer pastes. The file itself is safe on the saved shelf.
- A promised file that arrives after the 30-second timeout, for an item that has since been saved,
  is not added to that item.

## Out of scope for v1

Saving only selected items, moving items between shelves, sorting shelves automatically, syncing,
keyboard shortcuts, and remembering a shelf's position or size.

## Testing

`PerchTests`, against temporary folders:

- Save, switch and switch back keep items, order and file contents; `items` publishes once.
- An interruption after each save step loses and duplicates nothing after a relaunch.
- A failed move rolls back.
- Launch cleanup never removes items on any shelf; switching never removes a dragged-out item.
- A failed drag-out after a switch or a save returns the item to the right shelf.
- A late promised file reaches an item on a closed shelf.
- Return All Items: normal files, clippings, linked files, name clashes and an unwritable origin.
- Unreadable `shelf.json`, and a remembered shelf that no longer exists.
- Turning Labs off keeps the submenu while saved shelves exist, and hides it when none do.
- Every blocked condition disables switching.

Manual: save, switch and restart in the real app, and check the name line in each layout and size.
