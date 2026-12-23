# openphon

openphon is an open-source phonetics app for Android and iOS. It records or
imports WAV audio, shows the waveform and the spectrogram, measures F0,
intensity and formants, and stores annotations as Praat TextGrids.
Measurements are exported as CSV files. The analysis runs on the device, and
the interface is in English and Spanish.

## Installation

Download the APK of the [Android
prerelease](https://github.com/emmachados/openphon/releases/tag/v0.1.0-rc.6),
which needs Android 7.0 or later. The AAB file is for Google Play and cannot
be installed directly. There is no iOS package yet: iOS builds need Xcode and
local signing. openphon can also be built for Windows, but that version is
untested.

Version 0.1.0-rc.6 is a release candidate for testing. The
[changelog](CHANGELOG.md) lists its changes. The release record gives [its
tests](docs/RELEASE.md#versions) and [what has not been
checked](docs/RELEASE.md#not-checked).

## Using openphon

1. Tap Record, or import WAV files with Import audio, and open the recording
   from the library.
2. In View > Settings, choose the pitch range and the formant ceiling for the
   speaker.
3. Correct F0 errors in the F0 tab.
4. Create or import a TextGrid in the Annotate tab, and label its intervals.
5. In the Measure tab, open the voice report or export the measurements. The
   CSV comes with a JSON file that records the settings, the version and a
   checksum of the audio. Exported files can be saved to the device or
   shared.

A TextGrid created in the app has one interval tier. Imported TextGrids keep
all their interval and point tiers. The [user guide](docs/GUIDE.md) explains
each step, the supported WAV formats and the limits of the measurements.

The library is stored only on the device, and system backups leave it out.
Before you remove the app or change device, use Back up library…, which
creates a ZIP that openphon can restore. See the [privacy
statement](docs/PRIVACY.md).

## Development

The mobile interface is written in Flutter; the analysis core is written
in Rust and connected through `flutter_rust_bridge`. Builds use Flutter
3.47.0 and Rust, plus Java 17 and the Android SDK for Android, or Xcode and
CocoaPods for iOS.

From a clone of this repository:

```sh
cd app
flutter pub get --enforce-lockfile
flutter run
```

The [application README](app/README.md) covers platform setup, tests,
bridge generation and release signing. [CONTRIBUTING.md](CONTRIBUTING.md)
covers issue reports, required checks and the rules for changes to the
analysis core.

| Directory | Contents |
|---|---|
| `app/` | Flutter application and native platform integration |
| `core/` | Rust signal analysis and TextGrid input/output |
| `cli/` | [Command-line tools](cli/README.md) for analysis and batch measurements |
| `validation/` | Test signals, public-audio benchmark and comparison scripts |
| `docs/` | User guide, validation results and release documentation |

## Validation

openphon is compared with Praat 6.1.38 on synthesized signals and on 192
public recordings of Spanish speech, where both agree on voicing in 95.7% of
frames. By default, formants are unfiltered. Their median difference from
Praat's is 5.4 Hz for F1, 13.1 Hz for F2 and 18.5 Hz for F3, but one frame in
twenty differs by more than 58, 203 and 340 Hz. With the optional 400 Hz
bandwidth filter, the median for F3 is 62.4 Hz, and F3 is missing in 29.0% of
frames. The [validation report](docs/VALIDATION.md) also gives errors against
known resonances and laryngograph recordings, and the [validation
folder](validation/README.md) explains how to repeat the tests.

## Citing openphon

If you use openphon in research, please cite it. The citation data are in
[`CITATION.cff`](CITATION.cff), and GitHub's "Cite this repository" button
formats them:

> Machado de Souza, E. (2026). *openphon* (Version 0.1.0-rc.6) [Computer
> software]. University of Salamanca. https://doi.org/10.5281/zenodo.23100641

Each release is archived on Zenodo. DOI 10.5281/zenodo.23100641 always
resolves to the latest version, and every version also has its own DOI on
the [Zenodo record](https://doi.org/10.5281/zenodo.23100641).

## License

The code is licensed under [Apache-2.0](LICENSE). Third-party dependencies
and the [public benchmark audio](validation/PUBLIC_AUDIO_LICENSES.md) have
their own license notices.
