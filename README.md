# mac-explorer

Simple Explorer: a file manager for the Mac that works like the Windows 10 File Explorer.

- Folder tree, breadcrumb address bar and details list; folders always first
- Cut, copy and paste, undo for moves and renames, "Open with…"
- Drag and drop inside the app, and from Finder into it
- Deleted and replaced files go to the Trash
- Light and dark mode

## Running it

The whole app is `index.html`. It is a Claude artifact, not a standalone Mac app: it reaches
the disk through the artifact `desktop` capability, so opening the file in a browser only
shows a short description.

1. Publish `index.html` as a Claude artifact with the capabilities `{"desktop": {}, "ui": {"claims": "all"}}`.
2. Open the artifact in the Claude desktop app on the Mac and choose **Install as app**.
3. Start the app and allow file access.

## Keys

| Key | Action |
|---|---|
| ⌘X / ⌘C / ⌘V | Cut, copy, paste |
| ⌘Z | Undo a move or rename |
| Enter | Open |
| Backspace | Up one folder |
| ⌘Backspace | Move to Trash |
| F2 | Rename |
| F5 | Refresh |
| ⌘F | Filter this folder |
| ⌘L | Type a path |
| ⇧⌘N | New folder |

Dragging moves files; hold Option to copy. Dragging to another disk always copies.

## Limits

- Files cannot be dragged out to other apps; use "Show in Finder".
- Files dropped in from other apps are always copied, and `.app` bundles are refused.
