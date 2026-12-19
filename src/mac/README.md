# qBittorrent Swift

An experimental Apple silicon client for macOS 27. The SwiftUI app has its own bundle identifier and a separate engine profile in `~/Library/Application Support/qBittorrent Swift/`. It does not import an existing qBittorrent session. Choose a separate destination if you already have another copy of the same download running.

## Using the app

| Action | Shortcut or location |
| --- | --- |
| Open one or more torrent files | ⌘O, Finder Open With, or drag into the library |
| Add a magnet link or HTTP(S) torrent URL | ⌘L |
| Create a torrent from a file or folder | ⌘N |
| Refresh the library | ⌘R |
| Start, stop, recheck, move, rename or remove | Transfers menu or the selection's context menu |
| Inspect files, trackers and peers | Inspector button in the customizable toolbar |
| Adjust downloads, connection, speed, queue and background behavior | Settings, ⌘, |

The add sheet previews local files and lets you select what to download. Starting a torrent can upload its data to peers. Removal keeps the downloaded data by default. The app quits when its last window closes unless you enable background transfers, which adds a menu bar control. Quit waits for the engine to save the session.

The sidebar supports status filters, categories, tags, a basic RSS reader and execution logs. The [wide table](docs/light.png) switches to a [compact list](docs/narrow.png) at smaller widths. All three previews, including [dark mode](docs/dark.png), use synthetic transfers.

### Current limits

* This branch builds against the upstream development engine. Treat the port as a preview. Keep your working profile and resume files separate.
* Search plugins, RSS auto-download rules, watched folders, advanced proxy and network settings, and the full Qt preferences and localization set remain outside this implementation. The SwiftUI labels are in English.
* The add sheet previews file selection for local torrent files. A magnet or HTTP URL may need to retrieve metadata after submission. Check the transfer list and log for the outcome.
* The client refreshes the transfer list once per second while its window is open. Large libraries and heavy workloads still need testing.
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

The result is `build/macos/qBittorrent Swift.app`. Run it directly. The script refuses to overwrite an existing app. Pass a new absolute output directory to keep multiple builds. Set `QBT_ENGINE_BUILD` to reuse a compatible CMake build directory and `JOBS` to adjust C++ parallelism.

Open [Package.swift](Package.swift) in Xcode and select the **QBittorrentMac** scheme. Run the packaging script once before debugging. Debug builds look for the packaged helper in the default output directory. For a custom output directory, set the scheme's `QBT_ENGINE_PATH` to the full path of `Contents/MacOS/qbt-engine` inside that bundle. The release app only uses its bundled helper.

## Architecture

The SwiftUI executable owns the observable main-actor library model. The QBTCore package target owns typed models, import validation and an engine actor. A dedicated serial executor keeps pipe I/O off the main thread. The two processes exchange newline-delimited JSON over standard input and output with one outstanding request. Closing the request pipe asks the engine to exit gracefully.

The CMake option `SWIFTUI=ON` adds a small bridge to the headless app. It dispatches an explicit set of commands to the existing C++ controllers after the BitTorrent session restores. The packaging script sets `GUI=OFF`, `WEBUI=OFF` and `PLUGINS=OFF`. The app uses no web view or HTTP control listener. The helper uses Qt Core, Network, SQL and XML, together with libtorrent. The SwiftUI executable does not link Qt.

## Verification

Run these commands from the repository root after packaging. Omitting the environment variables skips the corresponding integration or rendering tests.

```sh
app="$PWD/build/macos/qBittorrent Swift.app"
src/mac/Tools/verify-build.sh "$app"
export QBT_TEST_ENGINE="$app/Contents/MacOS/qbt-engine"
export QBT_SNAPSHOTS="$PWD/build/screenshots"
swift test --package-path src/mac -Xswiftc -warnings-as-errors
```

The integration suite creates disposable profiles, binds the engines to loopback, disables peer discovery and port forwarding, and transfers generated data between two instances. It checks the received bytes, errors, settings, Unicode names, categories, tags, shutdown, restart and removal with data retained. Rendering tests save light, dark and narrow previews, including a 260-point transfer list for the layout with both side panels open. These checks do not exercise a public swarm or interactive window controls.

Before distributing a build, review the [release checklist](RELEASING.md). See [COPYING](../../COPYING) for the upstream license and OpenSSL exception. The icon uses the original [macOS monogram](../icons/qbittorrent_mac.svg).
