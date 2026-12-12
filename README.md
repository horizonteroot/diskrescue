# DiskRescue

A native macOS app that shows what fills your disk and helps you free space without putting the system at risk.

> Work in progress and not yet released; see the roadmap below.

## What it does

- **Summary.** After a scan, the first screen says how much can be freed without losing anything, lists what to clean with the space each step gives back (marked "No risk" or "Review"), and ranks where the space goes with an explanation of each place and how to shrink it.
- **Disk map.** One scan builds a treemap where every block's area is its size on disk. Double-click a folder to open it, click any block to see what it is. Green is regenerated automatically; blue is your own files, amber is data kept by apps and purple is applications, all three needing a review; grey is part of macOS or a folder the system relies on, and cannot be removed from the app.
- **Cleanup.** Everything regenerable, grouped (app caches, caches inside app data, developer tool caches, Xcode build data, logs) and preselected. Caches of apps that are open are left unselected. Installers in Downloads and data of apps that are no longer installed are listed but never preselected.
- **Folders.** A review tool for Desktop, Documents and Downloads that reads every file, however small: space by type and by age, the usual clutter picked out (screenshots, installers, archives already extracted, empty folders, files over 100 MB, files untouched for two years), thumbnails, Quick Look and selection straight into the basket. Files that are only in iCloud are marked and never downloaded.
- **Apps.** Installed apps by size, with an uninstaller that also finds what each app left in the Library, matched by exact bundle identifier or name.
- **Large files.** Your biggest files, filtered by size and by how long they have gone unchanged.
- **Duplicates.** Identical files found by content. They can be merged as APFS clones, which keeps every file in place and frees the extra copies at once, or the unwanted copies can go to the Trash.
- **Basket and Trash.** Removal always goes through a basket you review, then to the Trash. Everything moved in the session can be put back from the app. Emptying the Trash is a separate, confirmed step and the only permanent deletion.

## How it works

- The scanner reads directories with `getattrlistbulk` on several threads. A whole 460 GB startup disk with 3.1 million files scans in about 17 seconds on an M4 Pro, using about 125 MB of memory.
- Sizes are allocated sizes. Hard links and APFS clones are counted once, so a folder's size approximates what removing it releases.
- Cloud-only folders are skipped so a scan never downloads anything. Other volumes are left out.
- On the map, files under 1 MB do not get their own block; they are summed into a "small files" block per folder. The Folders tool scans its folders again with every file.
- Duplicates are found by size, then a sample of each file, then a full SHA-256. Before a copy is replaced with a clone the two files are compared byte by byte, and the copy keeps its own dates, permissions and extended attributes. Compressed and hard-linked files are left alone.
- Removal goes through `Trasher`, which refuses protected paths, any folder that contains an essential one, symbolic links, and anything outside the scanned folder, and checks each path again right before moving it.

## Requirements

- macOS 14 or later, Apple silicon or Intel.
- **Full Disk Access** (System Settings > Privacy & Security) to see folders macOS hides from apps by default, such as Mail, Photos and other apps' data. Without it the scan still works, but those folders are missing from the map.

## Build

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project DiskRescue.xcodeproj -scheme DiskRescue -configuration Release -derivedDataPath build build
open build/Build/Products/Release/DiskRescue.app
```

The build is signed ad hoc. macOS ties Full Disk Access to the signature, so the permission has to be granted again after each rebuild.

Core logic lives in the `Core` Swift package and has its own tests and a command-line scanner:

```bash
cd Core
swift test
swift run -c release diskrescue-scan / --top 10 --duplicates
```

## Layout

```
Core/Sources/DiskCore/   scanner, tree model, treemap layout, safety rules, finders, advisor, Trash
Core/Sources/diskrescue-scan/   command-line scanner
Core/Tests/              unit tests
App/                     SwiftUI app (English and Spanish)
project.yml              XcodeGen project definition
```

## Roadmap

1. ~~Scanner, disk map, safety colours, basket and Trash.~~
2. ~~One-click cleanup of everything regenerable, Put Back, Empty Trash.~~ Caches are moved to the Trash rather than cleaned with each tool's own command, so every cleanup can be undone.
3. ~~App uninstaller with leftovers, orphaned app data, large files, duplicates with clone merging, the Folders tool and the Summary.~~
4. Menu bar free-space alert, comparison with the previous scan, signed and notarized builds.

## License

MIT. See [LICENSE](LICENSE).
