# Filarithm by AVEONEX

Filarithm is an offline-first 3D-print pricing, inventory, quoting, OCR, and model-inspection app for Android, Ubuntu, and Windows. It turns slicer output into a defensible AED selling price without sending workshop or customer data to a server.

Architecture and user journeys: [Filarithm — Architecture & User Flows](https://www.tldraw.com/f/TgssehJ8g_XKmpuVkhxSK)

The canonical implementation backlog is the [Filarithm v1.0 Production milestone](https://github.com/Sa3doonAlRa3doon/filarithm/milestone/2), with epics for [slicer imports](https://github.com/Sa3doonAlRa3doon/filarithm/issues/6), [pricing and inventory](https://github.com/Sa3doonAlRa3doon/filarithm/issues/7), [offline OCR](https://github.com/Sa3doonAlRa3doon/filarithm/issues/8), and [PDF, sharing, and release CI](https://github.com/Sa3doonAlRa3doon/filarithm/issues/9).

## What works

- Android camera/image OCR with the bundled Google ML Kit Latin model, high-resolution capture with a compatibility fallback, and tap-to-focus, exposure, flash, and zoom controls where supported.
- The scanner compares standard, enlarged, sharpened, and low-contrast OCR passes by default. You can disable **Accuracy boost** under **Image correction** for faster scans. Review conflicting readings before confirming a price.
- In **Scan to price**, choose a screenshot, rescan it after adjusting image correction, or enter the measurements manually. You can use the per-kilogram price from a saved material and copy a confirmed estimate to the clipboard.
- On Windows, **Select screen region** previews the monitor inside Filarithm. Only the selected rectangle goes through OCR.
- **Units per plate** describes the copies already in each sliced plate. **Print runs** repeats that plate's time and filament use. Compare per-color weights with any slicer total before confirming.
- Ubuntu image OCR through local `tesseract-ocr` with grayscale and contrast normalization.
- Windows screenshot/clipboard/drag-and-drop OCR through local Tesseract with the same preprocessing pipeline, plus a temporary screen-region selector that returns to Filarithm without keeping a permanent screenshot.
- Ubuntu screenshot, clipboard, drag-and-drop, and screen-region OCR through local Tesseract; capture files remain in the system temporary directory and are deleted after processing.
- Bounded `.gcode`, `.3mf`, and `.gcode.3mf` parsing for Creality Print, OrcaSlicer, Bambu Studio, PrusaSlicer, and Cura metadata.
- Multi-plate time and multi-tool material estimates, Cura length-to-weight conversion, and explicit partial-format warnings.
- Integer-only money, mass, duration, percentage, VAT, marketplace fee, minimum-order, and target-margin calculations.
- Unlimited material colours, physical spools, FIFO split allocation, jobs, quotes, and immutable JSON snapshots in local SQLite.
- Arabic/English RTL UI and bilingual PDF quotations with embedded IBM Plex Arabic fonts and HarfBuzz shaping.
- PDF and WhatsApp-style share-sheet workflow, schema-versioned SHA-256 backup/restore, and CSV export.
- Conflict-aware device sync packages: export on one device and import on another through USB, OneDrive, Google Drive, or any shared folder. Rows are merged by primary key and timestamp; local-only data is never deleted.
- User-triggered signed updates from GitHub Releases: exact-ABI APK selection on Android, exact-Ubuntu `.deb` selection, SHA-256 verification, Android package/signing-certificate/version verification, and data-preserving system installation.
- Interactive 3D workspace for STL, OBJ, 3MF, GLTF, GLB, and STEP control-point previews, including component selection, move/rotate/scale, axis controls, snapping, locking, reset, duplicate/delete, view presets, scene save, and undo/redo.
- Android ARCore surface placement with generated offline GLB models, tap-to-place at real millimetre scale, drag/twist/pinch controls, placement locking, and reset.
- Phone-headset stereo VR with gyroscope head tracking, configurable eye separation/FOV/distance, saved X/Y/Z transforms, touch and keyboard manipulation, object locking, and automatic Android Bluetooth/USB gamepad controls for movement, rotation, depth, and scale.

## Privacy

Filarithm has no account, cloud backend, analytics, advertising, or telemetry. Camera captures created by the scanner are deleted after OCR. Ubuntu OCR normalization files are created only in the system temporary directory and deleted immediately. The app contacts the public GitHub Releases API only after the user taps **Check for updates**; update checks never upload workshop or customer data.

## Device sync

Settings → **Sync between devices** creates a `filarithm_sync.json` package with a device ID, schema version, complete workshop payload, and SHA-256 integrity hash. Move that file to another phone, Windows PC, or Ubuntu machine using USB or a shared folder, then choose **Import and merge sync package**. The import verifies the hash before changing anything and merges material profiles, spools, customers, quotes, jobs, print attempts, inventory transactions, business profiles, marketplace presets, and app settings.

Sync is deliberately file-based and offline-first: there is no Filarithm account, hosted database, background upload, or telemetry. Rows that exist only on the destination are preserved. When the same row changed on both devices, the newer `updatedAt`/`createdAt` wins; equal timestamps use a deterministic hash tie-breaker and the Settings page reports how many conflicts were resolved. Use the existing verified backup export before a first sync or major migration.

## Data-preserving updates

Settings → **App updates** checks the public `Sa3doonAlRa3doon/filarithm` GitHub release. Filarithm selects the device ABI or Ubuntu version, requires a published SHA-256 digest, downloads to a temporary/private location, and verifies the file before handing it to the operating-system installer.

On Android, the native bridge additionally rejects an APK unless its package ID is `ae.aveonex.filarithm`, its signing certificate exactly matches the installed app, and its version code is newer. Android may ask the user once to allow installs from Filarithm. Installing the verified upgrade keeps the app-private Drift/SQLite database. No second Android app, local service, PC, or companion server is required.

On Ubuntu, the selected `.deb` is opened in the desktop package installer. Package upgrades do not remove the per-user database under the user data directory. A verified JSON backup remains recommended before any operating-system migration.

## Build

Flutter 3.50.1 or newer, Dart 3.14, JDK 21 for Android builds, and Android SDK 37 are recommended. The Android bytecode target remains Java 17.

```bash
flutter pub get
dart run build_runner build
flutter test
flutter build apk --release
flutter build appbundle --release
flutter build linux --release
flutter build windows --release
```

Run `flutter pub get` before a platform build. This refreshes the generated
plugin registrant and keeps the dev-only `integration_test` plugin out of
release binaries after an emulator test run.

The Android integration test creates and persists a quote, verifies its
immutable revision, generates the bilingual PDF, and launches the production
share flow on an API 24+ emulator or device:

```bash
FILARITHM_X64_ONLY=true flutter test integration_test/quote_share_test.dart -d <device-id> --no-uninstall
```

For a manual ADB inspection of the Android chooser, add
`--dart-define=FILARITHM_SHARE_PROBE_SECONDS=45`. The x64-only flag affects
debug integration APK packaging only; mobile release APKs remain ARMv7/ARM64.

### Huawei scan-and-price test runbook

1. On the phone, enable **USB debugging** and **Allow ADB debugging in charge only mode**, reconnect with **File transfer**, unlock the phone, and accept the RSA prompt.
2. Confirm the device appears with `adb devices`, then install the ARM APK. For a local build use `dist/testing/Filarithm_scan_pricing_release.apk`; for an in-place update of a signed production install, use the matching signed GitHub Release APK:

```powershell
adb install -r Filarithm_scan_pricing_release.apk
adb shell am start -n ae.aveonex.filarithm/.MainActivity
```

3. Open **Scan → Choose image**, select the Creality Preview screenshot, and confirm `14h15m` and `524.05 g`. The confirmation should show one **Total filament** value and explain that Line Type row weights are not separate spools.

The local fallback release uses the Android debug certificate when `android/key.properties` is absent. Android will reject it as an update if the installed app was signed with a different certificate; in that case use the signed GitHub Release build or uninstall only after exporting a verified backup. The database is preserved when the certificates match. Do not attempt to bypass the lock screen; the user must unlock and approve the installer.

Android release signing reads `android/key.properties`; if it is absent, local release builds use the Android debug key for development only. Tagged GitHub releases require the signing secrets documented in the workflow. The release workflow derives `versionName` from the Git tag, assigns a monotonically increasing workflow run number as `versionCode`, and publishes `SHA256SUMS.txt` beside the APK/AAB artifacts so the in-app updater can reject unverified files.

AR requires an ARCore-capable Android device. VR requires a gyroscope-equipped Android phone and a phone headset. Standard Android gamepads are supported; full tracked OpenXR hand-controller runtimes are not bundled in v1.0. Both immersive features expose an explicit unsupported-device result rather than presenting a simulated success state.

Ubuntu runtime OCR requires:

```bash
sudo apt install tesseract-ocr tesseract-ocr-eng
```

Windows desktop OCR requires a local Tesseract installation. Put `tesseract.exe` on `PATH`, or set `FILARITHM_TESSERACT_PATH` to its full path before launching Filarithm. Windows release bundles are published as `filarithm-VERSION-windows-x64.zip` on the GitHub Releases page.

On Windows, the repository includes `scripts/install_windows_ocr.ps1` for a one-time setup. Run it from an elevated PowerShell prompt; it installs Tesseract through `winget` when available and verifies that the executable can be found. If `winget` is unavailable, install Tesseract manually and set `FILARITHM_TESSERACT_PATH`.

Create `.deb` and `.tar.gz` artifacts after the Linux build:

```bash
./scripts/package_linux.sh 1.0.0
```

The packaging script runs Debian `dpkg-shlibdeps` against the compiled Flutter binary and adds `tesseract-ocr` and `tesseract-ocr-eng` explicitly.

## Precision model

- currency: micros (`1 AED = 1,000,000`)
- mass: milligrams
- time: seconds
- percentages: basis points (`100% = 10,000`)

The protected pre-tax price is:

```text
(total cost + fixed platform fee) / (1 - platform fee % - target margin %)
```

UAE VAT is applied after the optional minimum-order floor. VAT and the minimum-order floor are both disabled until the user explicitly enables and configures them.

## License

MIT. IBM Plex fonts retain their bundled SIL Open Font License in `assets/fonts/LICENSE-IBM-PLEX.txt`.
