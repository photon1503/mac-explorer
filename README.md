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

A folder on a server, over SSH:

![A folder on a server](docs/server.png)

What fills the disk:

![Map of the disk](docs/disk-map.png)

Inside a zip file, without unpacking it:

![Inside a zip file](docs/zip.png)

FITS and XISF images with their headers as columns:

![FITS images](docs/fits.png)

## Features

- Tabs in the title bar, as in Windows 11, with the path of the folder. Drag them to sort them, out of the window for a new one, or to another window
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
- Folder sizes: what takes the space, as a list and as a map, and the largest files
- Servers over SSH (SFTP): browse, copy, rename, delete and edit there as on your own disk
- Servers and shares keep an icon in the folder tree and under This Mac, also when they are not connected: one click connects
- Zip files open like folders: look inside, search, view files and copy them out without unpacking everything
- FITS and XISF images: header values as columns, pictures in the preview and as icons, with an automatic stretch as in PixInsight
- View any file as text or bytes, however large, and edit text files
- Compare two folders: marks what is new or different on each side
- F1 to F12 do what you choose
- Properties of one item or of everything selected together
- Open in Terminal
- Network shares: finds the servers in your network, connects by address (`smb://server/share` or `\\server\share`)
- iCloud Drive, Google Drive, OneDrive, Nextcloud and other cloud drives in the folder tree
- Eject for disks and shares
- Open with, Move to, Copy to, Zip, Extract, Share, Email, AirDrop, WhatsApp
- Email opens the mail app you choose: Outlook, Apple Mail, Thunderbird or another
- Undo for moves and renames; deleted and replaced files go to the Trash
  (most network shares have none: there the app asks before it deletes for good)

## Download

Get [SimpleExplorer.zip](https://github.com/photon1503/mac-explorer/releases/latest/download/SimpleExplorer.zip),
unzip it and move Simple Explorer to Applications. It needs a Mac with Apple silicon (M1 or later). For an Intel Mac, build it yourself with `./build.sh --universal`.

### "Simple Explorer" not opened

The downloaded app is not notarized by Apple, so macOS says it could not check it for malware and
blocks it the first time. To open it anyway:

1. Click **Done**, not "Move to Trash".
2. Open System Settings > Privacy & Security and scroll down to Security.
3. Next to the line about Simple Explorer, click **Open Anyway** and confirm.

On a German Mac: **Fertig**, then Systemeinstellungen > Datenschutz & Sicherheit > **Dennoch öffnen**.

This is needed once: updates that the app installs itself are not blocked. macOS may ask again for access to
your folders after an update. A copy that you build yourself opens directly, but does not update itself.

## Servers over SSH

Click **Connect to server…** under This Mac, or press ⌘K, choose SSH server and type `name@server`, `sftp://name@server`, or `name@server:/folder` as for `scp`. Hosts from your `~/.ssh/config` are in the list,
and your keys, SSH agent and known hosts work as in Terminal, because the app uses the `ssh` of macOS. It asks before it trusts a new
server, and keeps a password only if you tick the box for it, in your keychain.

- Copying goes on by itself after a lost connection. A cancelled or failed upload leaves the old file as it was.
- A file that you open from a server is sent back each time you save it. If someone changed it there meanwhile, the app asks first.
- Servers have no Trash: there the app asks before it deletes for good.
- The server must offer SFTP, as almost all SSH servers do. Old devices with `scp` alone do not work.

## Zip files

Double-click a zip file to look into it. Copy or drag out what you need, or choose **Extract** on the Share tab for everything.
Zip files on servers and inside other zip files work too; those are copied to your Mac first. Nothing in a zip file can be changed, and
files with a password or an unusual kind of compression are listed, but cannot be opened. To unpack with another app as before, use Open with.

## FITS and XISF

In a folder with `.fits`, `.fit`, `.fts`, `.fz` or `.xisf` files the list gets columns with what their headers say: object, filter, exposure, gain, temperature and dimensions.
Right-click the column titles, or choose **Columns** on the View tab, to pick others or any keyword you type. Click a title to sort.

The preview pane, large icons, Quick Look and the viewer (F3) draw the image. **Auto stretch** brightens the faint parts as Ctrl+A does in PixInsight,
with the same formulas. **Link RGB** stretches all colors alike; switch it off to remove a color cast. This changes only what you see, never the file.

In the viewer, zoom with a mouse wheel, a pinch or a double-click, and move by dragging. Keys: A stretch, L link, + and − zoom, 0 fit, 1 actual size. **Header** shows all keywords.

- Reads all number formats, FITS packed with Rice or GZIP (`fpack`), and XISF packed with zlib or LZ4. XISF packed with Zstandard, and FITS packed with HCOMPRESS or PLIO, show their header only.
- Shows the first image of a file. Raw images of color cameras appear gray, as they are not debayered.
- Images on servers and in zip files have columns and a viewer, but no picture as icon. The preview fetches them up to 150 MB.

## Email and WhatsApp

**Email** on the Share tab opens the mail app of macOS. To use another one, choose it with **Mail app** next to it. The app gets the files and starts a new mail with them, if it can; folders are zipped first.

**WhatsApp** appears on the Share tab and in the Share list when it is installed. It has no way to take files from other apps, so they are copied and WhatsApp opens: choose a chat and press ⌘V.

## Building

With Xcode or Apple's Command Line Tools (`xcode-select --install`):

```bash
./build.sh
```

This makes `build/Simple Explorer.app`. Move it to Applications.

GitHub Actions runs the tests on every push to a branch. With `[full]` in the commit message it also builds the app, presses real keys in it and takes the README pictures, as for a release.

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
| ⇧⌘D | Two folders side by side |
| ⌘R | Refresh |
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

The function keys can be changed under Simple Explorer > Function Keys…, one by one or all at once to those of Windows Explorer or of the
old Commanders (F5 copies and F6 moves to the other side). On most Mac keyboards, hold fn to use them.

| F1 | F2 | F3 | F4 | F5 | F6 | F7 | F8 | F9 | F10 |
|---|---|---|---|---|---|---|---|---|---|
| Help | Rename | View | Edit | Refresh | Other side | New folder | Delete | Two folders | Properties |

Dragging moves files on the same disk and copies them to another one. Hold Option to copy.

## License

[MIT](LICENSE), © 2026 Gerald Hitz

## Trademarks

Simple Explorer is an independent project, not affiliated with or endorsed by Microsoft.
Microsoft and Windows are trademarks of the Microsoft group of companies.
