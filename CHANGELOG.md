# Changelog

## 0.1.0-rc.6

This entry compares rc.6 with rc.5, the previous published version.

### Changes in existing recordings

An update keeps recordings, annotations, settings and F0 corrections.
openphon analyzes a recording again each time it opens it, so new exports
differ from those of rc.5. Within one study, use the same version throughout.

- Formants are no longer filtered by bandwidth. rc.5 discarded formants with
  a bandwidth over 400 Hz and gave their number to the next one, so F3 could
  appear as F2. In 60 public recordings, removing the filter changes F1, F2
  or F3 in 63.4% of voiced frames. The filter is now an option in Analysis
  settings and in the command line (`--bandwidth-filter`). Even with it,
  values differ a little from rc.5, because the resampling has changed.
- F0 values are no longer timed late. The delay in rc.5 was about 1 ms at
  90 Hz and 5 ms at 350 Hz.
- The rule that marks frames as voiced has changed. For 274 speakers of
  French, English and German, the voicing error falls from 8.2% to 7.4%. Some
  voices that read an octave low now read an octave higher.
- rc.5 did not store a correction to unvoiced for a frame that it already gave
  as unvoiced. Some of those frames can now show F0, so check the stretches
  that you had set to unvoiced.
- HNR is averaged over voiced frames only. rc.5 could include noise in the
  pauses, and read too high in clean voices with shimmer.
- Jitter and shimmer cover every voiced stretch of the selection. rc.5
  stopped at the first unvoiced frame, and noise raised its jitter. In 360
  public recordings, jitter was a median 122% above Praat's and is now 9.1%
  below. A constant offset in the signal no longer lowers shimmer.
- Digital silence no longer lowers the mean intensity of an interval.
- The Child preset sets a formant ceiling of 5500 Hz, where rc.5 set
  8000 Hz. Recordings saved with 8000 Hz keep it.
- The CSV of a single recording always has the column `f0_edited_frames`.

### Recordings and annotations that could be lost

- On Android, recordings went silent a few seconds after the screen turned
  off. They now continue, and a message says when a call interrupts them.
- If the app closed during a recording, the audio never reached the library.
  It is now added at the next start, including audio left behind by rc.5.
- Unsaved annotations were lost if the system closed the app. The app now
  keeps a draft and offers to recover it.
- A label still being typed was lost, without a question, when the editor
  closed. It is now kept.
- One unreadable recording made the library backup fail. The backup now names
  it and includes the others.
- Saving a new TextGrid could overwrite one that the app had failed to read.
  It now reports the failure and asks first.

### App

- The interface is in English and Spanish, and the tools are in four tabs:
  View, Annotate, F0 and Measure.
- On Android, exports can be saved to the device as well as shared.
- Restoring a backup can leave out recordings already in the library.
- On Android, rc.5 left a copy of every imported file in the app's temporary
  storage, even after the recording was deleted. The copies are now deleted
  after each import, and those left by rc.5 at the first start.
- A sustained vowel without pauses no longer gets a warning of low SNR. The
  estimate needs a quiet part to compare with, and is now left out when there
  is none.
- Long recordings take less memory to draw. While recording, the app warns if
  the length exceeds what it can analyze (37 minutes at 44.1 kHz).

### Command line

- `measure` applies `--step` to intensity and formants too, as the app does,
  so commands that use it return different values. It also accepts
  `--formant-ceiling`, `--max-formants` and `--min-pitch`.
- `measure` names the files it skips in a folder and returns exit status 2.
  rc.5 returned 0.
- `--out` cannot overwrite an input file.
- `--praat-grid` has been rewritten. The version in rc.5 was written after
  consulting excerpts of Praat's source code, which the rules of this project
  forbid. The new one is derived from the Praat manual and Praat's output, as
  [PRAAT_GRID.md](docs/PRAAT_GRID.md) explains.

### Costs and known problems

The [validation report](docs/VALIDATION.md) describes the data.

- F0 takes two to three times as long to compute as in rc.5, and formants
  about 2.5 times.
- In the PTDB-TUG corpus, frames read an octave too high rise from 4,835 to
  5,661. Those an octave too low fall from 9,441 to 4,560.
- In the FDA corpus, the voicing error rises from 4.4% to 4.6%.
- Jitter reads lower in clean voices. In synthetic vowels it is a median 28%
  below the true value, against 15% in rc.5 and 29% in Praat.
- In public Spanish speech, openphon leaves unvoiced 5.8% of the frames that
  Praat marks as voiced, against 5.0% in rc.5. Overall agreement on voicing
  rises from 95.1% to 95.7%.

## 0.1.0-rc.5

Formant tracking has an opt-in Praat frame grid (`praat_grid`, CLI
`--praat-grid`): an exact time step and frames centred in the signal, as Praat
places them. The default grid is unchanged.

Measurement exports wait for completed analyses and retain computation errors
with a retry action. Outdated analysis requests cannot replace tracks computed
with newer settings. Missing measurements are empty CSV cells; interval exports
report frame counts, average the middle pair for even-sized medians, and retain
multiline annotation labels. The default interval recipe uses the same columns
in the app and CLI. A midpoint formant requires a frame inside the measured
interval.

Analysis settings reject nonfinite or invalid values. Corrupt stored settings
and failed settings or pitch-correction saves are reported with recovery
actions. Pending saves finish before library exports, and removing pitch
corrections waits for earlier writes before deleting the sidecar.

Library measurements use saved per-recording settings and an explicitly chosen
tier name, and report all exclusions. Application measurement exports include
JSON metadata with analysis parameters, source checksums and the bundled
software version.
Backups are versioned ZIP archives containing complete analysis settings and
associated files. Restore verifies checksums and native file contents before
adding new entries, and preserves the existing library.
Backup creation validates the copied WAV, TextGrid and pitch corrections with
the same content and metadata rules used by restore. A rejected recording is
identified before the archive is finalized; a failed backup preserves an
existing destination file.

Validation now reports the default bandwidth-filtered formant output alongside
raw LPC candidates, including missingness and error tails. A 252-cell synthetic
grid compares both configurations with known resonance frequencies. A matched
reference control applies the same bandwidth selection to Praat and retains
the original raw-reference comparison and coverage separately.

Formant preprocessing now removes constant offsets before resampling and
windowing, scales the anti-aliasing filter with the sampling-rate ratio and
normalizes its gain. Exterior roots receive the bandwidth of their reflected
radius instead of zero. The 400 Hz selection cutoff and existing numerical
targets are unchanged. Calibration and evaluation retain the remaining
known-resonance errors; increasing the cutoff cannot resolve the documented
pair of conflicting selection cases. Measurement metadata identifies this
formant algorithm as revision 4 and records its effective parameters and
root rejection policy. Root sets must converge and pass finite, residual,
conjugacy and coefficient-reconstruction checks before producing formants.
Unresolved sets are missing estimates. Fixed numerical controls and unchanged
calibration/evaluation scores accompany the change.

Resampling now accumulates differences from a local sample when the full
kernel lies inside the recording. Exactly constant regions remain constant,
so silent gaps do not acquire numerical residue that LPC can report as
formants. Recording boundaries retain zero extension. No amplitude threshold
or selection parameter is added.

An offline temporal-selection experiment adds 32 known-resonance transition
and control fixtures, explicit missing states, paired-support scoring and a
no-continuity ablation. It remains separate from application selection.

## 0.1.0-rc.4

The About screen asks researchers who use openphon to cite it and gives
the reference. Citation metadata are in `CITATION.cff`, and each release is
archived on Zenodo with a DOI. Analysis is unchanged from 0.1.0-rc.3.

## 0.1.0-rc.3

Pitch can be corrected by hand. In pitch edit mode each frame's candidates
are drawn and can be chosen by tapping; a selection can be moved an octave
down or up, set unvoiced or voiced, or reverted. Corrections are saved
beside the recording as `<name>.pitchedits.csv` and apply to the readout,
measurement exports, the voice report, library backups and the CLI
`measure` and `voice` commands, which add an `f0_edited_frames` column or
row when they apply. In the voice report the corrected track places the
glottal pulses, so jitter, shimmer and the period count follow the edits;
HNR does not. The app's voice report now uses the displayed F0 track, so
a selection's report follows the whole recording's track at the analysis
time step instead of tracking the selected stretch on its own.

The pitch tracker now lowers the cost of the unvoiced candidate for faint
frames, following Boersma (1993), with 0.03 as the silence threshold, the
standard value in the Praat manual. Its unvoiced cost was recalibrated from
0.40 to 0.475 on the calibration subset. Public-speech voicing agreement
with Praat rose from 89.48% to 95.07%; the voicing target is now enforced
in CI. F0 values on recordings analysed with earlier versions can differ at
voicing edges and in faint stretches.

## 0.1.0-rc.2

Recording controls now reflect native audio interruptions. The button
shows **Paused · Stop** and the elapsed timer stops while capture is
paused. Stop saves the recorded portion, including after an interruption
during startup or a failed stop attempt that is retried.

## 0.1.0-rc.1

Initial Android release candidate, with WAV recording and import,
waveform and spectrogram views, pitch, intensity and formant analysis,
TextGrid editing, and CSV measurement export. iOS source is included.

Mobile file handling supports document-provider imports and paired
WAV/TextGrid sharing, including the iPad share sheet. Leaving an editor
with unsaved changes offers Save, Discard and Cancel. TextGrid saves are
atomic, and edits made during a save remain marked as unsaved. The editor
is retained when the layout changes between phone and tablet sizes.

The internal library is excluded from system backups. Android release
builds require signing credentials; iOS includes a privacy manifest.

See the [validation report](docs/VALIDATION.md) for numerical comparisons
with Praat. Public-speech voicing agreement is 89.48%, below its target of
more than 90%.
