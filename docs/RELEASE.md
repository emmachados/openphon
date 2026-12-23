# Releases

openphon is published as prereleases on
[GitHub](https://github.com/emmachados/openphon/releases). Each one has an
APK to install on Android 7.0 or later, an AAB for Google Play, and two files
to verify them: `SHA256SUMS` and `verification.json`, which gives the source
commit and the results of the package checks. The
[changelog](../CHANGELOG.md) describes the changes, and the
[validation report](VALIDATION.md) the accuracy of the measurements.

There is no iOS package, and openphon is not in Google Play, the App Store or
F-Droid.

## Versions

| Version | Date | Commit | Tests passed | Checked in the running app |
|---|---|---|---|---|
| 0.1.0-rc.6 | 2026-12-23 | `f677a08` | App 802, core 344, command line 116, bridge 38, Python 288, native 15 | Android 16 emulator: update from rc.5, recording with the screen off, recovery after the app was closed, backup, restore and exports |
| 0.1.0-rc.5 | 2026-10-26 | `2d43078` | App 184, core 104, command line 9, Python 78, native 15 | Android 16 emulator: start of the signed APK |
| 0.1.0-rc.4 | 2026-10-02 | `4d8e2a3` | App 147, native 10; Rust code as in rc.3 | Android 16 emulator: start of the signed APK |
| 0.1.0-rc.3 | 2026-10-02 | `689bd92` | App 147, core 82, command line 6, native 10 | Android 16 emulator: start of the signed APK |
| 0.1.0-rc.2 | 2026-09-29 | `b36f1d2` | App 137, core 74, command line 4, native 9 | iPhone 17: interrupted recording, denied microphone, update from rc.1 |
| 0.1.0-rc.1 | 2026-09-29 | `7da7ee4` | App 134, core 74, command line 4, native 9 | iPhone 17: recording and playback. iPad simulator: import, sharing and annotation |

Native tests run inside the app, on an Android 16 emulator and an iOS 26.5
simulator. The release record of rc.1 does not name its source commit, so the
table gives the commit of its tag.

## How a release is built

1. Set the version and the build number in `app/pubspec.yaml`, and the
   version in `app/lib/src/version.dart` and `CITATION.cff`. A test compares
   the last two.
2. If `core/` or `cli/` has changed, regenerate the validation results as
   [validation/README.md](../validation/README.md) explains, and compare them
   with those of the previous release.
3. Run `scripts/export_release_source.py`, which copies the source to a new
   folder and writes `SOURCE_MANIFEST.json` with a checksum of every file.
4. Run the automatic checks on that commit.
5. Build the signed APK and AAB with the toolchain and the signing steps of
   the [application README](../app/README.md).
6. Check both packages, install the APK over the previous release and carry
   out the checks by hand.
7. Publish the packages, `SHA256SUMS` and `verification.json` on GitHub.
   Zenodo archives the release and gives it a DOI.

## Automatic checks

Two GitHub workflows run on every change to the code they cover. Application
runs the static analysis, the app and bridge tests, the native tests on an
iOS simulator, and unsigned release builds for Android and iOS. Validation
runs the core, command-line and Python tests and compares the measurements
with Praat. It fails if a measurement exceeds one of the limits listed in
[validation/README.md](../validation/README.md).

The workflows have no Android emulator, so the native tests for Android are
run separately before each release:

```sh
cd app
flutter test integration_test --no-pub --no-uninstall -d <device-id>
```

The Android packages must meet these conditions:

- `apksigner` verifies the signature, and the certificate is the one below.
- `zipalign -c -P 16 -v 4` passes, and the 64-bit native libraries are
  aligned to 16 KB, as devices with 16 KB memory pages need.
- The app has no Internet permission and is left out of system backups.
- The licences of all the Rust dependencies are included.

## Checks by hand

Use generated audio or recordings of people who have agreed to the test. Note
the version, the device, its operating system and the result.

| Check | Expected result |
|---|---|
| Update | Recordings, annotations, settings and F0 corrections of the previous release are still there |
| Recording | A signal with a marked beginning and end is complete after stopping, playing it and restarting the app, and the exported WAV has the sample rate and duration shown in the library |
| Screen off and interruptions | Recording continues with the screen off. After a call, the app says that the recording is paused and keeps what was recorded |
| App closed while recording or annotating | The recording and the unsaved annotations are recovered at the next start |
| Microphone permission | A denial is reported without adding a recording, and recording works once the permission is given |
| Import and export | WAV and TextGrid files imported from the file picker, saved to the device and shared with another app keep their contents. Cancelling leaves the library unchanged |
| Backup | A backup restored on another device gives identical files, and a system backup or transfer does not contain the library |

## Not checked

- No test on a physical Android device is recorded for any release, and none
  since rc.2 on a physical iPhone.
- The native tests have not run on an Android emulator with 4 KB pages since
  rc.1.
- On iPhone and iPad, openphon records in the default audio mode of the
  system. Whether iOS changes the level or the spectrum in that mode has not
  been measured.
- The Windows version is untested.
- An iOS package for the App Store or TestFlight needs a distribution
  signature, which the project does not have yet.

## Signing certificate

`apksigner verify --print-certs` must show this SHA-256 fingerprint for every
APK:

```text
B3:04:5A:5A:BA:94:1B:75:46:33:A2:8F:89:60:F3:90:83:59:B7:99:46:34:E9:95:98:67:7A:7D:4F:25:A5:34
```
