# Simple Explorer

**A simple file manager for the Mac, for people who miss the way Windows does it.** If Finder never felt right to you, this puts back what
you miss: a folder tree, an address bar you can type in, folders before files, and a real Cut and Paste.
It is a small native app, written in Swift, free of other dependencies, for macOS 12 or later.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/details-dark.png">
  <img alt="Simple Explorer with ribbon, folder tree and file list" src="docs/details-light.png">
</picture>

Large icons with the preview pane:

![Large icons and preview pane](docs/icons-light.png)

Two folders side by side:

![Two folders side by side](docs/two-folders.png)

"This Mac" with folders, disks and network locations:

![This Mac](docs/this-mac.png)

## Features

- Tabs in the title bar, as in Windows 11, with the path of the folder
- Ribbon with File, Home, Share and View tabs
- "This Mac" with your folders and disks, as Windows has This PC
- Quick Look with the space bar
- Opens from any app with ⌃⌘E, as Windows does with Windows+E; can start at login
- Opens with the windows and tabs of the last time
- Updates itself: looks for a new version once a day, asks, and installs only what has a valid signature
- Folder tree, address bar with clickable folders, details list or icons, preview pane
- Folders always first, file extensions always shown
- Cut, copy and paste, also to and from Finder
- Drag and drop to and from other apps
- Copies show progress, speed and time left, can be cancelled, and run beside your other work
- Two folders side by side, each with its own address bar
- Rename several files at once: numbers, find and replace, or dates, with a preview of the new names
- Search in the open folder and everything below it, also by kind, date and size
- Folder sizes: what takes the space, largest first
- Properties of one item or of everything selected together
- Open in Terminal
- Network shares: finds the servers in your network, connects by address (`smb://server/share` or `\\server\share`)
- iCloud Drive, Google Drive, OneDrive, Nextcloud and other cloud drives in the folder tree
- Eject for disks and shares
- Open with, Move to, Copy to, Zip, Extract, Share, Email, AirDrop
- Undo for moves and renames; deleted and replaced files go to the Trash
  (most network shares have none: there the app asks before it deletes for good)

## Download

Get [SimpleExplorer.zip](https://github.com/photon1503/mac-explorer/releases/latest/download/SimpleExplorer.zip),
unzip it and move Simple Explorer to Applications. It runs on Apple and Intel Macs.

### "Simple Explorer" not opened

The downloaded app is not notarized by Apple, so macOS says it could not check it for malware and
blocks it the first time. To open it anyway:

1. Click **Done**, not "Move to Trash".
2. Open System Settings > Privacy & Security and scroll down to Security.
3. Next to the line about Simple Explorer, click **Open Anyway** and confirm.

On a German Mac: **Fertig**, then Systemeinstellungen > Datenschutz & Sicherheit > **Dennoch öffnen**.

This is needed once: updates that the app installs itself are not blocked. macOS may ask again for access to
your folders after an update. A copy that you build yourself opens directly, but does not update itself.

## Building

With Xcode or Apple's Command Line Tools (`xcode-select --install`):

```bash
./build.sh
```

This makes `build/Simple Explorer.app`. Move it to Applications.

GitHub Actions also builds the app and runs the tests on every push.

## Releasing

1. Raise both versions in `Resources/Info.plist`, describe the changes in `RELEASE.md`, and push to `main`.
2. On GitHub, open Actions > Build > **Run workflow**. It tests, builds, signs and publishes the release with the app attached,
   and then checks that the release before it updates to it.

This needs the secret `UPDATE_KEY` once, under Settings > Secrets and variables > Actions. Make the key on your Mac:

```bash
openssl ecparam -name prime256v1 -genkey -noout | pbcopy
```

It is now on the clipboard: paste it as the value, and keep a copy in a password manager. GitHub does not show it again,
and with another key installed copies refuse the update and have to be replaced by hand. Never put it in the repository.

## Access to files

macOS asks once each for Desktop, Documents, Downloads and external disks. To avoid the questions,
turn on Simple Explorer under System Settings > Privacy & Security > Full Disk Access.

The first time you open Network in the folder tree, macOS asks whether Simple Explorer may find devices
in your local network. Without that permission no servers appear.

## Keys

| Key | Action |
|---|---|
| ⌃⌘E | Open Simple Explorer from any app |
| ⌘X / ⌘C / ⌘V | Cut, copy, paste |
| ⌘Z | Undo a move or rename |
| Return | Open |
| Space | Quick Look |
| ⇧⌘C | This Mac |
| ⌃F1 | Show or hide the ribbon |
| Backspace | Up one folder |
| ⌘Backspace | Move to Trash |
| F2 | Rename one item, or all that are selected |
| ⇧⌘D | Two folders side by side |
| F6 | Go to the other side |
| F5 | Refresh |
| ⌘F | Search |
| ⌘L | Type a path |
| ⌥← / ⌥→ | Back, forward |
| ⇧⌘N | New folder |
| ⌘K | Connect to a server |
| ⌘E | Eject the disk or share that is open |
| ⌘N / ⌘T | New window, new tab |
| ⌘W / ⌃⇥ / ⌃⇧⇥ | Close tab, next tab, previous tab |
| Hold ⌘Q, or press it twice | Quit |
| ⌘1 / ⌘2 / ⌘3 | Details, medium icons, large icons |

Dragging moves files on the same disk and copies them to another one. Hold Option to copy.

## License

[MIT](LICENSE), © 2026 Gerald Hitz

## Trademarks

Simple Explorer is an independent project, not affiliated with or endorsed by Microsoft.
Microsoft and Windows are trademarks of the Microsoft group of companies.
