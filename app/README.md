# Application build and development

The Flutter application calls the Rust core in `../core` through
`flutter_rust_bridge` and the crate in `rust/`. Cargokit builds the native
library during the Flutter build.

## Toolchain

Flutter 3.47.0, Dart 3.13.0, Rust stable (the release used rustc 1.97.1),
Java 17 for Android, and Xcode with CocoaPods for iOS. The minimum versions
are Android API 24 and iOS 15.0. The versions of the dependencies are in
`pubspec.lock`, `ios/Podfile.lock` and the Swift package lockfiles of Xcode.

Flutter warns that a future version will not support the CocoaPods fallback,
which the Rust plugin still uses. The versions above build with it.

## Commands

Run these from `app/`:

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --target-platform android-arm64 --no-pub
flutter build ios --simulator --debug --no-pub
flutter devices
flutter test integration_test --no-pub --no-uninstall -d <device-id>
cargo test --locked --manifest-path rust/Cargo.toml
cargo test --release --manifest-path ../core/Cargo.toml
cargo test --locked --manifest-path ../cli/Cargo.toml
```

For Android, set `JAVA_HOME` to a Java 17 installation. Take the device
identifier from `flutter devices`.

Keep `--no-uninstall` on a device that contains recordings: without it,
`flutter test` removes the app and its library when it finishes. On a
physical iPhone, the integration tests need a USB connection. They do not
cover the share sheet or the dialog with which Android saves a file, so both
have to be checked by hand.

The checks of the measurements are described in the [validation
instructions](../validation/README.md).

## Generated files

Commit the files that these commands generate.

- After editing `rust/src/api/*.rs`, run
  `flutter_rust_bridge_codegen generate` with version 2.12.0.
- After changing the Drift schema, run
  `dart run build_runner build --delete-conflicting-outputs`.
- After adding or changing a text of the interface, edit both
  `lib/l10n/app_en.arb` and `lib/l10n/app_es.arb` and run
  `flutter gen-l10n`. `test/spanish_test.dart` fails if a text or a
  placeholder is missing in one of them.
- After changing the Rust lockfile, run
  `python3 ../scripts/generate_rust_licenses.py`, which writes the Rust
  licenses shown in the app. Flutter collects those of the Dart packages.

## Release builds

`.github/workflows/app.yml` runs the static analysis, the Flutter and bridge
tests, an unsigned Android release build, the integration tests on an iOS
simulator and an unsigned iOS release build. The unsigned packages cannot be
distributed. [Releases](../docs/RELEASE.md) gives the steps of a release, the
test results and the devices checked.

### Android signing

Copy `android/key.properties.example` to a private location outside the
repository and fill in the keystore and its credentials. Relative keystore
paths start at the folder of that file. Then run:

```sh
export OPENPHON_ANDROID_KEY_PROPERTIES=/absolute/private/path/key.properties
flutter build appbundle --release
flutter build apk --release
```

Without the variable, the build reads `android/key.properties`, which Git
ignores. It fails if the signing data are missing or incomplete, unless
`OPENPHON_UNSIGNED_RELEASE=1` asks for an unsigned package.

Do not use `--no-pub` in Android release builds. With Flutter 3.47 it can
leave a reference to a test plugin in the package.

Before distributing an APK, check its signature with
`apksigner verify --verbose --print-certs`. Never commit signing files or
passwords.

### iOS distribution

TestFlight and the App Store need an active Apple Developer Program
membership and a distribution signature. Select the team in Xcode and
archive the Runner scheme with automatic signing. Keep certificates and
provisioning profiles outside the repository.

## Storage

`libraryRoot()` in `lib/src/audio/recorder_service.dart` returns the
application-support directory, which contains the database, the preferences
and the `recordings` folder. The [privacy statement](../docs/PRIVACY.md)
describes the exclusion from system backups.

A TextGrid is saved to a temporary file that then replaces the previous one.
Unsaved edits are written to `<name>.draft.TextGrid` two seconds after the
last change. At start, `take_recovery.dart` adds to the library any WAV in
`recordings` that is not in the database, and `clearTemporaryCopies()`, in
`file_exchange.dart`, removes the temporary copies that exports, imports and
the file picker left behind.

## Windows

The app can also be built for Windows, but the current version is untested
there. In an earlier one, the recorder was seen to omit the beginning of a
recording and to write the `fmt` header twice, which the WAV reader accepts.
