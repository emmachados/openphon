# Validation scripts

This directory holds the scripts that compare openphon with Praat and with
other references. The [validation report](../docs/VALIDATION.md) gives the
results and [release_report.json](release_report.json) the detail of the
release check.

## Reproducing the release check

The commands need Rust with Cargo and Python with `praat-parselmouth==0.4.7`,
which embeds Praat 6.1.38, and NumPy. Without SciPy some of the tests are
skipped. From this directory:

```sh
cargo build --locked --release --manifest-path ../core/Cargo.toml --example voice_report --example spectral_moments
python fetch_public.py
python -m unittest discover -p 'test_*.py'
python release_check.py --out release_report.json
python synthesize.py --grid
python formant_grid.py --out release_formant_grid.json
python formant_diagnosis.py --out release_formant_diagnosis.json
python root_solver_check.py --out release_root_solver_check.json
python resampling_check.py --out release_resampling_invariants.json
python voice_quality_check.py
python spectral_check.py
```

`release_check.py` verifies the SHA-256 of every public recording and the
committed speaker partition. It then synthesizes the test signals, computes
Praat's tracks in a temporary directory and scores both. A missing recording, a
changed hash or an incomplete score is an error. The report holds source and
manifest hashes, versions, results by file, coverage and thresholds, and
`all_targets_passed` gives the outcome of the targets, which read the unfiltered
formants. While a change is being developed, use `--split calib`, which scores
the calibration recordings alone. `--tracks-csv` scores the `tracks_csv` example
of another build, such as that of the last published version:

```sh
git worktree add /tmp/rc5 v0.1.0-rc.5
cargo build --locked --release --manifest-path /tmp/rc5/core/Cargo.toml --example tracks_csv --example voice_report
cargo build --locked --release --manifest-path /tmp/rc5/cli/Cargo.toml
cargo build --locked --release --manifest-path ../cli/Cargo.toml
python release_check.py --tracks-csv /tmp/rc5/core/target/release/examples/tracks_csv --out public_rc5.json
```

`voicing_diagnosis.py` describes the frames on which the two programs disagree
about voicing. With `--subset calib` and `--unvoiced-cost` it gives the
agreement on the calibration recordings at other costs.

The sections below describe the comparisons outside the release check. A few
figures of the report come from scripts that are not in the repository: the
computing times, the delay of rc.5's frames, the harmonics-to-noise ratio at
one period and on the public recordings, the voicing of KEELE against closures
found without a pitch tracker, and the estimate of signal-to-noise ratio in
sustained vowels.

## Scoring and material

`compare.py` samples both programs onto one frame grid with `gridalign.py`, at
the settings given in the report. Each formant slot is compared with the same
slot of Praat. A slot that is empty in either program has no error and counts
as missing among all eligible frames, so errors have to be read together with
their coverage.

Formants are scored on two tracks: `unfiltered`, the default of the app and the
command line, and `filtered`, with the optional 400 Hz bandwidth filter.
`formant_tracks` reports both, and only the first has to meet the targets.
`matched_filter_control` applies the filter to Praat's candidates too, and
`common_support_control` compares both references on the same frames. Files
written up to 0.1.0-rc.5 use other names: `raw` is the unfiltered track,
`shipped`, `openphon_shipped`, `native_default` and `displayed` are the
filtered one, and `displayed_formants` is `formant_tracks`. The calibration
records and the two temporal reports keep those names.

The synthetic tier has 19 signals with targets and two that are reported apart.
The public tier has 360 recordings of 120 speakers. `fetch_public.py` downloads
them as one archive, identified in `public_audio_archive.json`, and checks its
SHA-256 and that of every file. The archive also holds the manifest and the
[licence notice](PUBLIC_AUDIO_LICENSES.md): CIEMPIESS Light has the CC BY-SA
4.0 licence and Common Voice CC0. `sample_public.py --from-manifest` rebuilds
the selection from the original corpora, for which it needs FFmpeg and PyArrow.
The rebuilt CIEMPIESS clips have the same samples as the archived ones. Those
of Common Voice differ, in the clip examined by one 16-bit step in some
samples, for a reason that was not found, and the checks therefore use the
archive.

`split.py` assigns each speaker to a subset by one bit of a BLAKE2b hash, so
that adding a speaker moves no other. The committed partition,
`partition_public.json`, has 56 calibration speakers (168 recordings) and 64
evaluation speakers (192 recordings). Reports made with the earlier alternating
partition cannot be combined with those of this one. `compare.py` and
`generate_references.py` may also read other local recordings;
`release_check.py` reads only the public ones.

## Thresholds

| Tier | Metric | Target |
|---|---|---|
| Synthetic | Voicing agreement | > 99% |
| Synthetic | Median absolute F0 deviation | < 2 Hz |
| Synthetic | F1/F2/F3 RMSE, unfiltered track | < 150/250/350 Hz |
| Public evaluation | Voicing agreement | > 90% |
| Public evaluation | Median absolute F0 deviation | < 2 Hz |
| Public evaluation | Median absolute F1/F2/F3 deviation, unfiltered track | < 15/45/75 Hz |
| Voice quality, mean of the files | HNR, jitter, shimmer, median F0 | < 2 dB, 0.002, 0.010, 2 Hz |
| Voice quality, each file | HNR, jitter, shimmer, median F0 | < 3 dB, 0.0005, 0.005, 0.5 Hz |
| Spectral moments, mean | Centre of gravity, standard deviation, kurtosis (relative) | < 0.01, 0.02, 0.05 |
| Spectral moments, mean | Skewness (absolute) | < 0.05 |

The voice-quality limits apply to absolute deviations from Praat on eight
synthetic vowels, and those of HNR leave out the two constant ones,
`vq_clean_150` and `vq_clean_220`. The spectral check uses six constructed
spectra at power exponent 2. The core, command-line and Python tests and the
checks in this table run on GitHub for every change to `core/`, `cli/` or
`validation/` (`.github/workflows/validation.yml`).

## Glottal-pulse methods

These commands give the jitter and shimmer figures of the report. The two EGG
scripts need SciPy.

```sh
OPENPHON_PULSE_SIGNALS=/tmp/pulse_signals cargo test --release --manifest-path ../core/Cargo.toml --test pulse_signals -- --ignored
VR=waveform=../core/target/release/examples/voice_report
python pulse_methods.py /tmp/pulse_signals --method $VR --method rc5=/tmp/rc5/core/target/release/examples/voice_report --public
python shimmer_amplitude.py
python egg_check.py /tmp/avid --all --method $VR --matched-span
python egg_corpora.py ptdb /tmp/corpora --method $VR --threshold 0.8 --matched-span
```

`core/tests/pulse_signals.rs` writes the synthetic signals with their true
jitter and shimmer. `pulse_methods.py` compares each `voice_report` build and
Praat with those values and, with `--public`, each build with Praat on the
public recordings. `shimmer_amplitude.py` works out from Praat's output which
pulses have an amplitude and which window comes closest to Praat's shimmer.
`egg_check.py` reads 51 recordings of AVID (7.67 GB to download, 11.61 GB on
disk) and `egg_corpora.py` the PTDB-TUG, Saarbrücken and KEELE recordings (0.8,
1.1 and 0.02 GB); run it with `ptdb`, `svd_vowel`, `svd_phrase` and `keele`,
the last with a cache of its own.

With `--matched-span` both scripts also score the periods that lie inside the
spans of the reference and of every method, as defined in `matched_span.py`.
The figures therefore depend on the methods named. Those of the report also
included an earlier pulse search by peaks, in a version that is not published,
so these commands can give slightly different values for the matched span.

## Period-doubled voices

```sh
python period_doubling.py grid --out period_doubling_grid.json
python period_doubling.py pvqd /tmp/pvqd --out period_doubling_pvqd.json
```

`grid` needs SciPy and generates 1,440 one-second vowels at F0 of 100, 150, 220
and 300 Hz, whose alternate cycles differ in amplitude, duration or both by 15
combinations of steps, with and without noise and at four sampling rates. The
ratio of subharmonic to harmonic energy in the clean signal classes each file:
type 2 above −10 dB, audible type 1 between −20 and −10 dB, and type 1 below. A
reported median F0 is short when it lies within 20% of F0, long within 20% of
half of it, and other or none otherwise.

`pvqd` downloads 38 recordings of the Perceptual Voice Qualities Database
(version 4, CC BY 4.0, doi:10.17632/9dz247gnyb.4), 69 MB, and cuts from each
the sustained vowel listed in [pvqd_selection.json](pvqd_selection.json). That
file states the rule: five recordings by grade of overall severity and sex,
chosen without either program's F0; two of the 40 have no usable vowel. The
octave of openphon is compared with Praat's by file, on the median F0, and by
frame. `--cli` and `--voice-report` name other builds. The audio is not
redistributed.

## Laryngograph and EGG references for the pitch tracker

```sh
CUR=current=../cli/target/release/openphon
RC5=rc5=/tmp/rc5/cli/target/release/openphon
python -I laryngograph_pitch.py ptdb keele fda /tmp/corpora --out laryngograph_pitch.json --cli $CUR
python -I egg_octave.py heldout ptdb keele fda svd /tmp/corpora --out egg_octave.json --cli $CUR
python -I egg_voicing.py avid svd_vowel svd_phrase ptdb keele keele_sent /tmp/corpora --out egg_voicing.json --cli $CUR
python -I heldout_voicing.py /tmp/corpora --out heldout_voicing_report.json --cli $RC5 --late rc5 --cli $CUR
```

For rc.5, run the first three again with `--cli $RC5` alone and another `--out`:
they need builds that share frame times, and the frames of rc.5 start 16 samples
earlier. Since the frame grid depends on the build, Praat's own figures differ
slightly between the two runs. All four compare the `pitch` command and Praat's
To Pitch (ac), at 10 ms and 75 to 600 Hz, with a reference from a laryngograph
or EGG signal. They need SciPy.

`pitch_corpora.py` fetches the corpora into the folder named, checks them
against published or pinned checksums and never redistributes them:

| Corpus | Source and licence | Download |
|---|---|---:|
| KEELE | Zenodo record 3920591, non-commercial use | 23 MB |
| FDA | Centre for Speech Technology Research, Edinburgh; no licence stated | 17 MB |
| PTDB-TUG | Open Database License 1.0 | 6.7 GB |
| Saarbrücken Voice Database | Zenodo record 16874898, CC BY 4.0 | 1.4 GB |
| AVID | Zenodo record 10524873, CC BY 4.0 | 11.6 GB on disk |
| New speakers: French Lombard Dataset, MOCHA-TIMIT, CMU ARCTIC | CC BY-NC-SA 4.0; no commercial use; free with its notice | 2.3 GB |

`laryngograph_pitch.py` scores the published references of PTDB-TUG (4,718
sentences, F0 by RAPT on the laryngograph), KEELE (ten passages, without the
blocks marked as uncertain) and FDA (100 sentences, one value per laryngeal
period). It reads the trackers at the documented times and at those measured by
`reference_position.py`, which are kept by speaker in
[reference_positions.json](reference_positions.json). `--shift MS` moves all of
them. By corpus and sex it gives the voicing error, the gross F0 error above
20% with its octave parts, and the fine error in cents.

`egg_octave.py` finds one closure per contact phase of the high-passed EGG,
without a pitch tracker. A frame is regular, alternating, irregular or unvoiced
according to the closure intervals around it, and at regular frames each F0
counts as the same octave, an octave low, an octave high, other or unvoiced.
[egg_octave_heldout.json](egg_octave_heldout.json) fixes the 785 Saarbrücken
pairs and [egg_octave_ptdb.json](egg_octave_ptdb.json) lists the PTDB-TUG
files.

`egg_voicing.py` calls a frame voiced when it lies in a closure period whose
rate is within 5% of Praat's pitch of the EGG, excludes frames in other periods
of up to 20 ms, and keeps the recordings in which at least 90% of the periods
agree. The voiced extent of this reference follows Praat's decision on the EGG.

`heldout_voicing.py` compares voicing on the 274 new speakers, with the 1,435
recordings fixed in [heldout_voicing.json](heldout_voicing.json). Its reference
comes from the closures alone, and errors are averaged over the speakers of
each group and then over the three groups, with bootstrap bounds. `--late` also
reads a build at the time that it analysed.

These scripts, `period_doubling.py` and the next one remove `OPENPHON_*`
variables from the environment, record hashes and versions, and write no report
if a source changes during the run.

## Hand-edited formants of Hillenbrand et al. (1995)

```sh
python -I hillenbrand_formants.py run /tmp/hillenbrand --out hillenbrand_formants.json --cli $RC5 --cli $CUR
```

The script scores each build and Praat against F1 to F3 of 1,668 /hVd/ words,
at 16 kHz, by 45 men, 48 women and 46 children. The authors' site no longer
resolves, and the audio and tables (21.8 MB) come from the captures of the
Wayback Machine listed in [hillenbrand_files.json](hillenbrand_files.json),
each checked against its SHA-256. The rule in that file takes the most recent
valid capture from 2006 onwards. No licence or terms of use was found. Captures
of other data files of the same authors from 2003 carried the notice "This data
file is not for public distribution and should not be used without written
permission from the author", which no capture from 17 September 2006 on
carries. The files are fetched for scoring and never redistributed.

The steady state is taken at the first judge's time in `timedata.dat`, an
inference from the data, since neither the paper nor the files say which
judge's times were used. Each track is read at its nearest frame. The report
gives, by condition, program, group, point and formant, the empty slots, the
errors and, with a tolerance of 15%, patterns such as an extra pole between F1
and F2 or the reference F3 in the F2 slot. `--points FILE` writes every point.

## Other checks of the formant tracker

`formant_grid.py` scores both tracks and Praat against the 252 vowels with
known resonances, slot by slot; an assignment of poles to the nearest resonance
is reported apart. `formant_diagnosis.py` counts the resonances left without a
candidate by the filter. `root_solver_check.py` runs the pole finder and the
version without its checks on fixed polynomials, and `resampling_check.py`
covers constant stretches, silent gaps and very faint signals. The
`release_*_calibration.json` files and `release_resampling_check.json` record
the decisions of earlier revisions of the formant code.

`temporal_formant_check.py` and `temporal_formant_challenge.py` score the
selector over time that was not adopted, by the
[protocol](temporal_formant_protocol.json) fixed before its first scoring; the
second script was added after that scoring. Their reports,
[release_temporal_formant_check.json](release_temporal_formant_check.json) and
[release_temporal_formant_challenge.json](release_temporal_formant_challenge.json),
come from commit f463995. On that code the selector passed the first test, and
on the present code it fails.
