<p align="center">
  <img src="images/banner.png" alt="DiskRescue" width="100%">
</p>

# DiskRescue

A native macOS app that shows what fills your disk and helps you free space without putting the system at risk.

> Not yet released: there are no downloadable builds, so it has to be built from source.

## Screenshots

The pictures show a made-up disk (`--demo`), not a real one.

| | |
|---|---|
| ![Summary: what to clean and what changed since the last scan](docs/screenshots/summary.png) | ![Disk map: a treemap coloured by how safe each folder is to remove](docs/screenshots/map.png) |
| **Summary.** What to clean, how much each step frees, and what changed since the last scan. | **Disk map.** Every block is a folder or file, sized by the space it takes. |
| ![Cleanup: regenerable caches grouped and preselected](docs/screenshots/cleanup.png) | ![Scanning: a live sunburst of the folders found so far](docs/screenshots/scanning.png) |
| **Cleanup.** Everything apps rebuild by themselves, grouped and preselected. | **Scanning.** A live chart of the disk while it is read. |

## What it does

- **Summary.** After a scan, the first screen says how much can be freed without losing anything, lists what to clean with the space each step gives back (marked "No risk" or "Review"), and ranks where the space goes with an explanation of each place and how to shrink it.
- **Disk map.** One scan builds a treemap where every block's area is its size on disk. Double-click a folder to open it, click any block to see what it is. Green is regenerated automatically; blue is your own files, amber is data kept by apps and purple is applications, all three needing a review; grey is part of macOS or a folder the system relies on, and cannot be removed from the app.
- **Cleanup.** Everything regenerable, grouped (app caches, caches inside app data, developer tool caches, Xcode build data, logs) and preselected. Caches of apps that are open are left unselected. Installers in Downloads and data of apps that are no longer installed are listed but never preselected.
- **Folders.** A review tool for Desktop, Documents and Downloads that reads every file, however small: space by type and by age, the usual clutter picked out (screenshots, installers, archives already extracted, empty folders, files over 100 MB, files untouched for two years), thumbnails, Quick Look and selection straight into the basket. Files that are only in iCloud are marked and never downloaded.
- **Apps.** Installed apps by size, with an uninstaller that also finds what each app left in the Library, matched by exact bundle identifier or name.
- **What changed.** Every scan is remembered. From the second scan of a folder on, the Summary shows what grew and what shrank since an earlier one, pointing at the deepest folder or file responsible, with the change in free space.
- **Menu bar.** An optional menu bar item shows the free space, turns into a warning when it drops under a limit you choose, and opens a panel with the disk gauge, the result of the last scan and a button to scan again. A notification is sent when space runs low. DiskRescue can open at login and stay in the menu bar.
- **Large files.** Your biggest files, filtered by size and by how long they have gone unchanged.
- **Duplicates.** Identical files found by content. They can be merged as APFS clones, which keeps every file in place and frees the extra copies at once, or the unwanted copies can go to the Trash.
- **Basket and Trash.** Removal always goes through a basket you review, then to the Trash. Everything moved in the session can be put back from the app. Emptying the Trash is a separate, confirmed step and the only permanent deletion.

## How it works

- The scanner reads directories with `getattrlistbulk` on several threads. A whole 460 GB startup disk with 3.1 million files scans in about 17 seconds on an M4 Pro, using about 125 MB of memory.
- Sizes are allocated sizes. Hard links and APFS clones are counted once, so a folder's size approximates what removing it releases.
- Cloud-only folders are skipped so a scan never downloads anything. Other volumes are left out.
- On the map, files under 1 MB do not get their own block; they are summed into a "small files" block per folder. The Folders tool scans its folders again with every file.
- Duplicates are found by size, then a sample of each file, then a full SHA-256. Before a copy is replaced with a clone the two files are compared byte by byte, and the copy keeps its own dates, permissions and extended attributes. Compressed and hard-linked files are left alone.
- After each scan the sizes of every folder and file of 50 MB or more, down to seven levels, are saved as JSON in `~/Library/Application Support/DiskRescue/History`. All of the three newest scans of a folder are kept, then one per day, up to thirty. Nothing leaves the Mac.
- Removal goes through `Trasher`, which refuses protected paths, any folder that contains an essential one, symbolic links, and anything outside the scanned folder, and checks each path again right before moving it.

## Requirements

- macOS 14 or later, Apple silicon or Intel.
- **Full Disk Access** (System Settings > Privacy & Security) to see folders macOS hides from apps by default, such as Mail, Photos and other apps' data. Without it the scan still works, but those folders are missing from the map.

## Build

```bash
brew install xcodegen
scripts/build.sh              # builds build/Build/Products/Release/DiskRescue.app
scripts/build.sh --install    # and copies it to /Applications
```

The build is signed ad hoc by default. macOS ties Full Disk Access and the other privacy permissions to the signature, so with an ad hoc signature they have to be granted again after each rebuild. To keep them, create a code signing certificate once (Keychain Access > Certificate Assistant > Create a Certificate, type "Code Signing"; a self-signed one is enough) and pass its name:

```bash
SIGN_IDENTITY="My Signing Certificate" scripts/build.sh --install
```

Opening at login works only from the Applications folder.

To look around without scanning anything, start the app with `--demo`: it shows a made-up disk built in memory, the one in the screenshots above.

```bash
build/Build/Products/Release/DiskRescue.app/Contents/MacOS/DiskRescue --demo
```

Core logic lives in the `Core` Swift package and has its own tests and a command-line scanner:

```bash
cd Core
swift test
swift run -c release diskrescue-scan / --top 10 --duplicates
```

### Signed and notarized disk image

`scripts/release.sh` builds with the hardened runtime, signs with a Developer ID certificate, has Apple notarize the app and the disk image, and staples the tickets, so the result opens on any Mac without a Gatekeeper warning. It needs an Apple Developer Program membership:

```bash
xcrun notarytool store-credentials diskrescue --apple-id <apple id> --team-id <team id>
DEVELOPER_ID="Developer ID Application: <name> (<team id>)" NOTARY_PROFILE=diskrescue scripts/release.sh
```

The disk image is written to `dist/`.

## Layout

```
Core/Sources/DiskCore/   scanner, tree model, treemap layout, safety rules, finders, advisor, Trash
Core/Sources/diskrescue-scan/   command-line scanner
Core/Tests/              unit tests
App/                     SwiftUI app (English and Spanish)
scripts/                 build, release and icon scripts
images/                  banner and icon sources (SVG) and their PNG renders
docs/screenshots/        pictures used in this README
project.yml              XcodeGen project definition
```

## Roadmap

1. ~~Scanner, disk map, safety colours, basket and Trash.~~
2. ~~One-click cleanup of everything regenerable, Put Back, Empty Trash.~~ Caches are moved to the Trash rather than cleaned with each tool's own command, so every cleanup can be undone.
3. ~~App uninstaller with leftovers, orphaned app data, large files, duplicates with clone merging, the Folders tool and the Summary.~~
4. ~~Menu bar free-space alert, comparison with earlier scans, app icon, script for signed and notarized builds.~~ No notarized build has been published yet.

## License

MIT. See [LICENSE](LICENSE).
