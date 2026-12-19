# macOS build and release checks

1. Build from a clean checkout on Apple silicon using Xcode 27 and a fresh output directory. Verify both version fields in `Packaging/Info.plist` and the upstream engine revision. Run the tests with `QBT_TEST_ENGINE` and `QBT_SNAPSHOTS` set as described in the [build guide](README.md).
2. Inspect light, dark, narrow and increased-contrast appearances using synthetic data. Verify the toolbar before customization, the inspector, keyboard control, drag and drop, the file selection sheet and the first-launch notice. Check the speed graph at both time ranges and verify that hiding it restores space. Check duplicate handling, preview cancellation, missing volumes and wake recovery using disposable data. Test closing, reopening and quitting with background transfers both on and off. Use only disposable data to test file deletion.
3. Run `Tools/verify-build.sh` against the final bundle. Check the icon, nested signatures, arm64 architecture, minimum system version, linked SDK, runtime libraries, licenses and absence of personal paths. Keep profiles, logs, test payloads and developer credentials out of the archive.
4. Local ad hoc builds have no signing team. The main executable uses the hardened runtime. The local helper uses an ordinary ad hoc signature so it can load bundled ad hoc libraries. With a Developer ID identity in `SIGN_IDENTITY`, the packaging script signs the entire bundle with the hardened runtime and a timestamp. Notarization and stapling are separate steps.
5. When preparing a public distribution, include the corresponding source and required notices for the application and bundled dependencies. Clearly label unnotarized previews. Check the mounted disk image and a copy of its application, record its SHA-256 digest and verify any published download against it.

## Drag-to-Applications disk image

The release artifacts are a compressed DMG and its SHA-256 checksum. Use a fresh build directory and Python 3.11 or newer. Run from the repository root with the build environment in the [build guide](README.md).

```sh
out=$(mktemp -d "$PWD/build/release.XXXXXX")
src/mac/build.sh "$out"
python3 -m venv "$out/tools"
source "$out/tools/bin/activate"
python -m pip install -r src/mac/Packaging/requirements.txt
src/mac/Tools/package-dmg.sh "$out/qBittorrent Swift.app" "$out"
(cd "$out" && shasum -a 256 -c *.dmg.sha256)
```

The script reads the version from the built app, refuses to overwrite a previous release, generates standard and Retina backgrounds and signs the DMG. It mounts the image read-only, checks Finder icon locations and the Applications shortcut, and verifies signatures and contents after copying the app into a temporary folder. It never writes to /Applications. With the virtual environment active, repeat verification with `src/mac/Tools/verify-dmg.sh "$out"/*.dmg "$out/qBittorrent Swift.app"`.

Before publication, open the DMG in Finder. Confirm the arrow points from the app to Applications and both labels fit. Test an installed copy with an isolated account, including watched imports, seeding rules and disconnecting a disposable volume. Verify that a different volume at the same path does not resume transfers. If signing, notarization or stapling changes the image, repeat verification and regenerate the checksum from the final bytes.
