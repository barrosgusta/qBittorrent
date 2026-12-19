# macOS build and release checks

1. Build from a clean checkout on Apple silicon using Xcode 27 and a fresh output directory. Verify both version fields in `Packaging/Info.plist` and the upstream engine revision. Run the tests with `QBT_TEST_ENGINE` and `QBT_SNAPSHOTS` set as described in the [build guide](README.md).
2. Inspect light, dark, narrow and increased-contrast appearances using synthetic data. Verify the toolbar before customization, the inspector, keyboard control, drag and drop, the file selection sheet and the first-launch notice. Check the speed graph at both time ranges and verify that hiding it restores space. Check duplicate handling, preview cancellation, missing volumes and wake recovery using disposable data. Test closing, reopening and quitting with background transfers both on and off. Use only disposable data to test file deletion.
3. Run `Tools/verify-build.sh` against the final bundle. Check the icon, nested signatures, arm64 architecture, minimum system version, linked SDK, runtime libraries, licenses and absence of personal paths. Keep profiles, logs, test payloads and developer credentials out of the archive.
4. Local ad hoc builds have no signing team. The main executable uses the hardened runtime. The local helper uses an ordinary ad hoc signature so it can load bundled ad hoc libraries. With a Developer ID identity in `SIGN_IDENTITY`, the packaging script signs the entire bundle with the hardened runtime and a timestamp. Notarization and stapling are separate steps.
5. When preparing a public distribution, include the corresponding source and required notices for the application and bundled dependencies. Clearly label unnotarized previews. Check the extracted archive, record its SHA-256 digest and verify any published download against it.

From the repository root, use an empty directory for the archive check.

```sh
out=$(mktemp -d "$PWD/build/archive.XXXXXX")
ditto -c -k --keepParent "build/macos/qBittorrent Swift.app" "$out/qBittorrent-Swift-macOS-arm64.zip"
ditto -x -k "$out/qBittorrent-Swift-macOS-arm64.zip" "$out/extracted"
src/mac/Tools/verify-build.sh "$out/extracted/qBittorrent Swift.app"
shasum -a 256 "$out/qBittorrent-Swift-macOS-arm64.zip"
```
