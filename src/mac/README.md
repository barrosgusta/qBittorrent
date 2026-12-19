# qBittorrent

Version 0.3.0 is an experimental Apple silicon client for macOS 27. The SwiftUI app has its own bundle identifier and a separate engine profile in `~/Library/Application Support/qBittorrent Swift/`. It does not import an existing qBittorrent session. Choose a separate destination if you already have another copy of the same download running.

## Installing a release

Open `qBittorrent-0.3.0-macOS-arm64.dmg` and drag **qBittorrent** onto **Applications**. Eject the disk image, then open the app from Applications. Quit a running copy before updating. If Applications already contains another edition named qBittorrent.app, rename that copy first to keep both. The app retains the same bundle identifier and profile as the 0.2 preview. Local builds are ad hoc signed and unnotarized, so macOS may block launch.

## Using the app

| Action | Shortcut or location |
| --- | --- |
| Open one or more torrent files | ⌘O, Finder Open With, or drag into the library |
| Add a magnet link or HTTP(S) torrent URL | ⌘L |
| Create a torrent from a file or folder | ⌘N |
| Refresh the full library | ⌘R |
| Show or hide the speed graph | ⌥⌘S, the toolbar chart button or the status bar |
| Reveal a selected transfer in Finder | ⇧⌘R |
| Start, stop, recheck, move, rename or remove | Transfers menu or the selection's context menu |
| Inspect pieces, files, trackers and peers | Inspector button in the customizable toolbar |
| Adjust downloads, connection, speed, queue and background behavior | Settings, ⌘, |

### Adding transfers

Local torrent files open with a file tree. For a magnet link or HTTP(S) URL, choose **Preview Files** to fetch metadata. This contacts the source or peers before the transfer is added. Choose **Stop** to cancel the request. If metadata is unavailable, you can still submit the original link directly. Pending links appear in the library once accepted by the engine.

Use the folder checkboxes or **All** and **None** to change the selection. The sheet compares the selected size with available space and flags inaccessible destinations. If the torrent already exists, **Show Transfer** takes you to the existing entry. Starting a torrent can upload its data to peers. Removal keeps downloaded data by default.

Select multiple .torrent files using ⌘O or drop them together. Choose a category and start behavior, then use **Add Selected** for whole torrents or **Review Individually** to choose files inside each one. Review failed items in the list. A successful import stays in the library even if another item fails.

### Storage and automation

* Set a destination when creating a category, or Control-click a category in the sidebar and choose **Edit Download Folder**. Selecting that category during import fills in the destination. Existing downloads stay in place. Use **Move Files to…** to relocate them explicitly.
* In **Settings → Storage**, choose a separate folder for incomplete downloads and click **Apply**. The app checks the available space for both folders when the selected size is known. Check the destinations section for unavailable folders.
* Choose **Watch Folder…** to import existing and new .torrent files from a trusted folder while the app runs. The default is to add them stopped. Folder rules take effect immediately. A scan runs about every ten seconds and skips hidden files, subfolders, symlinks and files modified in the last two seconds. Original files stay in place. The app remembers imported names, sizes and modification times in its own profile. Removing a watch clears that history for the folder.
* When a mounted drive with a volume UUID leaves, the app requests a stop for active transfers that depend on it. It requests a restart when all required volumes return at the same paths with the same UUIDs. Manually stopping a waiting transfer cancels automatic restart. An unexpected disconnect can still cause a disk error. Check the transfer before retrying.
* Select transfers and choose **Seeding Limits…**. Use defaults, allow unlimited seeding, or stop when any or all selected ratio, elapsed time and inactivity limits are met. A custom stop rule keeps downloaded files. The engine checks limits about every ten seconds. Force-started transfers bypass these checks until returned to the queue.

### Monitoring transfers

The [wide table](docs/light.png) switches to a [compact list](docs/narrow.png) at smaller widths. Control-click a column header to choose columns, including seeds, peers and uploaded bytes. The graph keeps up to five minutes of in-memory history. The solid blue line shows downloads and the dashed green line shows uploads. The [dark](docs/dark.png) and light previews use synthetic data.

Open the inspector's **Info** tab to see piece completion and availability. The map groups pieces when the transfer has more pieces than squares. Green indicates completed groups, blue indicates pieces in progress, and orange indicates a missing piece without a known source. The sidebar includes status filters, categories, tags, RSS feeds and execution logs.

Closing the last window quits the app unless you enable background transfers in Settings. Background mode keeps the engine running and shows transfer rates in the menu bar. Quit waits for the engine to save the session.

### Current limits

* This branch builds against the upstream development engine. Treat the port as a preview. Keep your working profile and resume files separate.
* Search plugins, RSS auto-download rules, advanced proxy and network settings, and the full Qt preferences and localization set remain outside this implementation. The SwiftUI labels are in English.
* A preview waits up to one minute for peers or the source. A direct link without metadata cannot be checked for required space in advance. The space estimate uses the full selected size, including any data already present.
* Reconnecting restores the library. In-flight commands are never replayed automatically. Check the resulting state before retrying an interrupted action.
* Local builds are ad hoc signed and unnotarized. There is no automatic updater or profile migration.

## Build

Use Xcode 27 with Swift 6.4, CMake, Ninja, Boost, libtorrent-rasterbar, OpenSSL and Qt 6. The app targets arm64 and macOS 27.0. Build with the same Qt distribution for CMake, `qmake` and `macdeployqt`. The script uses the Qt macOS distribution's Secure Transport, network information and SQLite plugins. The development build used Qt 6.12.1, libtorrent 2.1.3, Boost 1.92 and OpenSSL 4.

One setup uses Homebrew for the C++ dependencies and aqtinstall for Qt. From the repository root, with the full Xcode toolchain selected, run the following in a shell configured for Apple silicon.

```sh
brew install cmake ninja boost libtorrent-rasterbar
python3 -m venv build/tools
build/tools/bin/python -m pip install aqtinstall
build/tools/bin/aqt install-qt mac desktop 6.12.1 clang_64 -O "$PWD/build/Qt" \
    --archives qtbase qttools qtdeclarative qtsvg
export QT_ROOT_DIR="$PWD/build/Qt/6.12.1/macos"
export PATH="$QT_ROOT_DIR/bin:$PATH"
export CMAKE_PREFIX_PATH="$QT_ROOT_DIR:$(brew --prefix libtorrent-rasterbar):$(brew --prefix boost):$(brew --prefix openssl)"
src/mac/build.sh
```

The result is `build/macos/qBittorrent.app`. Run it directly. The script refuses to overwrite an existing app. Pass a new absolute output directory to keep multiple builds. Set `QBT_ENGINE_BUILD` to reuse a compatible CMake build directory and `JOBS` to adjust C++ parallelism.

Open [Package.swift](Package.swift) in Xcode and select the **QBittorrentMac** scheme. Run the packaging script once before debugging. Debug builds look for the packaged helper in the default output directory. For a custom output directory, set the scheme's `QBT_ENGINE_PATH` to the full path of `Contents/MacOS/qbt-engine` inside that bundle. The release app only uses its bundled helper.

## Architecture

The SwiftUI executable owns the observable main-actor library model. The QBTCore package target owns typed models, import validation and an engine actor. A dedicated serial executor keeps pipe I/O off the main thread. The two processes exchange newline-delimited JSON over standard input and output with one outstanding request. Closing the request pipe asks the engine to exit gracefully.

The engine actor uses `sync/maindata` and acknowledges the last applied response ID. It merges partial rows, removals, category changes and transfer totals. Initial connection, wake, volume changes and manual refresh request full snapshots. Foreground updates run about once per second. The app checks every five seconds while inactive and retries a disconnected engine up to three times.

The CMake option `SWIFTUI=ON` adds a small bridge to the headless app. It dispatches an explicit set of commands to the existing C++ controllers after the BitTorrent session restores. The packaging script sets `GUI=OFF`, `WEBUI=OFF` and `PLUGINS=OFF`. The app uses no web view or HTTP control listener. The helper uses Qt Core, Network, SQL and XML, together with libtorrent. The SwiftUI executable does not link Qt.

## Verification

Run these commands from the repository root after packaging. Omitting the environment variables skips the corresponding integration or rendering tests.

```sh
app="$PWD/build/macos/qBittorrent.app"
src/mac/Tools/verify-build.sh "$app"
export QBT_TEST_ENGINE="$app/Contents/MacOS/qbt-engine"
export QBT_SNAPSHOTS="$PWD/build/screenshots"
swift test --package-path src/mac --no-parallel -Xswiftc -warnings-as-errors
```

The integration suite creates disposable profiles, binds two engines and a test tracker to loopback, and disables peer discovery and port forwarding. It retrieves magnet metadata before adding the transfer and verifies a generated payload byte for byte. A separate test seeds an existing file without peers for a minute, then verifies automatic stopping with the payload intact. Other checks cover errors, settings, Unicode names, categories, tags, shutdown, restart and removal with data retained. Other tests cover a 2,000-row synthetic library, helper reconnection, watched imports, category folders, seeding rules, volume identity, folder selection and window resizing with the speed graph and inspector. Rendering tests save light, dark, narrow and compact previews. These checks do not exercise a public swarm or interactive window controls.

Before distributing a build, review the [release checklist](RELEASING.md). See [COPYING](../../COPYING) for the upstream license and OpenSSL exception. The icon uses the original [macOS monogram](../icons/qbittorrent_mac.svg).
