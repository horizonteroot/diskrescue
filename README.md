# DiskRescue

A native macOS app that shows what fills your disk and helps you free space without putting the system at risk.

> Work in progress. The disk map, the basket and the one-click cleanup are done; see the roadmap below.

## What it does

- **Maps the whole disk.** One scan builds a treemap where every block's area is its size on disk. Double-click a folder to open it, click any block to see what it is.
- **Colours by safety.** Green is regenerated automatically (caches, logs, build output, the Trash). Blue is your own files, amber is data kept by apps and purple is applications: all three need a review. Grey is part of macOS or a folder the system relies on, and cannot be removed from the app.
- **Explains each item.** The side panel says what the selected item is and what removing it means.
- **Removes through a basket.** Add items to the basket from the map or the list, review the exact list, then move it to the Trash. Nothing is deleted permanently: the space is freed when you empty the Trash, and until then everything can be put back.
- **Cleans up in one step.** The Cleanup tab lists everything regenerable it found, grouped (app caches, caches inside app data, developer tool caches, Xcode build data, logs) and preselected. Caches of apps that are open are left unselected. Installers in Downloads are listed but never preselected.
- **Undoes.** Everything moved to the Trash in the session can be put back from the app. Emptying the Trash is a separate, confirmed step and the only permanent deletion.
- **Accounts for the gap.** It compares what the files add up to with what the disk reports as used, so space held by snapshots, swap or unreadable folders is not a mystery.

## How it works

- The scanner reads directories with `getattrlistbulk` on several threads. A whole 460 GB startup disk with 3.1 million files scans in about 17 seconds on an M4 Pro, using about 125 MB of memory.
- Sizes are allocated sizes. Hard links and APFS clones are counted once, so a folder's size approximates what removing it releases.
- Cloud-only folders are skipped so a scan never downloads anything. Other volumes are left out.
- Files under 1 MB do not get their own block; they are summed into a "small files" block per folder.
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
swift run -c release diskrescue-scan / --top 10
```

## Layout

```
Core/Sources/DiskCore/   scanner, tree model, treemap layout, safety rules, cleanup finder, Trash
Core/Sources/diskrescue-scan/   command-line scanner
Core/Tests/              unit tests
App/                     SwiftUI app (English and Spanish)
project.yml              XcodeGen project definition
```

## Roadmap

1. ~~Scanner, disk map, safety colours, basket and Trash.~~
2. ~~One-click cleanup of everything regenerable, Put Back, Empty Trash.~~ Caches are moved to the Trash rather than cleaned with each tool's own command, so every cleanup can be undone.
3. App uninstaller with leftovers, orphaned app data, large and old files, duplicates (with the option to turn duplicates into APFS clones instead of removing them).
4. Menu bar free-space alert, comparison with the previous scan, apps not used for a long time, forgotten installers.

## License

MIT. See [LICENSE](LICENSE).
