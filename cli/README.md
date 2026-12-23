# openphon-cli

`openphon` runs the analyses of the app on a computer. It reads WAV and
TextGrid files and writes CSV to the terminal, or to a file with `--out`,
which cannot be the input file. It does not need Praat.

```sh
cargo build --release          # creates target/release/openphon
```

## Commands

```sh
openphon info        file.wav                      # format, duration, peak, F0 and intensity
openphon pitch       file.wav --out pitch.csv      # time_s,f0_hz (0 = unvoiced)
openphon intensity   file.wav                      # time_s,intensity_db
openphon formants    file.wav --ceiling 5000       # time_s,f1_hz,f2_hz... (0 = missing)
openphon spectrogram file.wav --max-freq 8000      # one row per time, one column per frequency
openphon voice       file.wav                      # HNR, jitter, shimmer, periods and F0
openphon textgrid    file.TextGrid                 # summary of the tiers
openphon textgrid    file.TextGrid --write out.TextGrid   # copy in UTF-8
openphon measure     file.wav                      # measurements of each labelled interval
openphon help                                      # every option
```

In `formants`, `--max` sets the number of formants of the analysis, from 3
to 6, and changes every value. `--bandwidth-filter` discards formants with a
bandwidth over 400 Hz, and the next one takes their number. It is off unless
you give it, as in the app. `--raw`, which earlier versions needed to turn
the filter off, is now the default. `--praat-grid` places the frames at the
same times as Praat, by [these rules](../docs/PRAAT_GRID.md).

`voice` analyzes the whole file and is meant for a sustained vowel. A
measure that cannot be computed is `nan`. Jitter and shimmer are
proportions: 0.01 is 1%. In voices with almost no noise, HNR can be [much
lower than Praat's](../docs/VALIDATION.md#harmonics-to-noise-ratio).

## Measuring annotations

`measure` looks for the TextGrid with the same name beside the WAV and
writes one row for each labelled interval of the first interval tier: times,
duration, mean and median F0, F1 to F3 at the midpoint and mean intensity.
Missing measurements are empty cells. The columns `f0_frames`,
`voiced_f0_frames` and `intensity_frames` count the values behind each
figure.

```sh
openphon measure file.wav
openphon measure file.wav --textgrid other.TextGrid --all
openphon measure file.wav --tier phones --join words --mid50
openphon measure file.wav --contour --moments
openphon measure file.wav --formant-ceiling 5000 --floor 75 --ceiling 300
openphon measure file.wav --tier bursts --rel-tier phones
openphon measure corpus_dir/ --tier phones --out corpus.csv
```

| Option | Effect |
|---|---|
| `--textgrid FILE` | Uses this TextGrid |
| `--tier NAME` | Measures this tier. On a point tier, each row has the time, F0, intensity and F1 to F3 of one point |
| `--all` | Includes intervals and points without a label |
| `--mid50` | Computes F0 and intensity over the middle 50% of each interval |
| `--contour` | Adds F0 and intensity at 20, 50 and 80% of the interval |
| `--moments` | Adds the spectral center of gravity, standard deviation, skewness and kurtosis of the middle 50% |
| `--join TIER` | Adds the label that another interval tier has at the midpoint |
| `--rel-tier TIER` | For a point tier, adds the label of the interval that contains the point and the distances to its start and end, as for VOT |

With a folder, `measure` processes every WAV that has a TextGrid and adds a
`file` column. Files with errors are skipped and named on the screen, and
the exit status is then 2.

To repeat the measurements of the app, give `measure` the settings that the
recording has there. They are in the `.metadata.json` file of an export and
in the `manifest.json` file of a library backup. Use `--step` for the time
step of F0, intensity and formants, `--floor` and `--ceiling` for F0,
`--formant-ceiling`, `--max-formants` and `--bandwidth-filter` for formants,
and `--min-pitch` for intensity.

## F0 corrections made in the app

`measure` and `voice` apply the corrections in `<name>.pitchedits.csv`, a
file that comes in the library backup of the app, if it is beside the WAV.
They then report the number of corrected values as `f0_edited_frames`
(`f0_edited` in point tiers). The CSV that the app exports for one recording
always has this column.

If the step, floor or ceiling are not those of the corrections, the command
stops and gives the values to use. `--ignore-pitch-edits` measures the
automatic F0.

The [validation report](../docs/VALIDATION.md) describes the analysis and
compares it with Praat.
