# mac-explorer

Simple Explorer: a native file manager for the Mac that works like the Windows 10 File Explorer.
Written in Swift with AppKit, without other dependencies. Needs macOS 12 or later.

- Ribbon with File, Home, Share and View tabs
- Folder tree, address bar with clickable folders, details list or icons, preview pane
- Folders always first, file extensions always shown
- Cut, copy and paste, also to and from Finder
- Drag and drop to and from other apps
- Search in the open folder and everything below it
- Open with, Move to, Copy to, Zip, Extract, Share, Email, AirDrop
- Undo for moves and renames; deleted and replaced files go to the Trash

## Building

With Xcode or Apple's Command Line Tools (`xcode-select --install`):

```bash
./build.sh
```

This makes `build/Simple Explorer.app`. Move it to Applications.

GitHub Actions also builds the app and runs the tests on every push. The app is attached to each
run as `SimpleExplorer`. It is not notarized by Apple, so macOS blocks a downloaded copy the first
time: allow it under System Settings > Privacy & Security > Open Anyway. A copy that you build
yourself opens directly.

## Access to files

macOS asks once each for Desktop, Documents, Downloads and external disks. To avoid the questions,
turn on Simple Explorer under System Settings > Privacy & Security > Full Disk Access.

## Keys

| Key | Action |
|---|---|
| ⌘X / ⌘C / ⌘V | Cut, copy, paste |
| ⌘Z | Undo a move or rename |
| Return | Open |
| Backspace | Up one folder |
| ⌘Backspace | Move to Trash |
| F2 | Rename |
| F5 | Refresh |
| ⌘F | Search |
| ⌘L | Type a path |
| ⌥← / ⌥→ | Back, forward |
| ⇧⌘N | New folder |
| ⌘N / ⌘T | New window, new tab |
| ⌘1 / ⌘2 / ⌘3 | Details, medium icons, large icons |

Dragging moves files on the same disk and copies them to another one. Hold Option to copy.

## web/

`web/index.html` is an earlier version that runs as a Claude artifact, not needed for the app.
