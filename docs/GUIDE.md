# openphon user guide

openphon records or imports speech on a phone or tablet, shows its waveform
and spectrogram, measures F0, intensity and formants, and stores annotations
as Praat TextGrids. To see the name of an icon, hold a finger on it. The app
can also be built for Windows, where it has not been tested.

## Record

Choose the Sample rate in Settings. To measure, keep Automatic gain control,
Echo cancellation and Noise suppression off: they alter the level and the
spectrum. iPhone and iPad do not have these three switches.

1. Tap Record and allow the microphone.
2. Watch Input level. If it says Clipping, move away from the microphone and
   start again.
3. Tap Stop.

The recording takes its name from the time at which it started. Recording
continues with the screen off. If a call or another app interrupts it, the
recording does not resume and a message stays on the screen: tap “Paused,
stop” to keep what was recorded. If the app closes while recording, the
library shows what was stored the next time you open it, as “Recovered
recording”.

openphon opens recordings of up to 34 minutes at 48000 Hz, 37 at 44100 Hz or
104 at 16000 Hz. Longer ones are saved and can only be exported.

## Import

Import audio, in the library, accepts WAV files up to the same length: 16-,
24- or 32-bit PCM or 32-bit float, at any sample rate. Stereo channels are
averaged for the analysis. TextGrids are imported separately (see
[Annotate](#annotate)).

## Check the recordings

The library shows the date of each recording, or that of its import. The next
line has the duration, the file details, any clipping and the estimated
signal-to-noise ratio (SNR). It is red if there is clipping, if the SNR is
below 15 dB or if the recording is “almost silent”. The SNR compares loud and
quiet parts, so a recording without pauses, such as a sustained vowel,
usually has none.

With six or more recordings, Search recordings finds them by name.

## Look and listen

On the waveform or the spectrogram of an open recording:

- Tap to place the cursor and read F0, intensity and F1 to F3.
- Drag one finger to select a stretch, and drag its edges to adjust it.
- Pinch to zoom, and move two fingers sideways to scroll.
- Double tap to see the whole recording, except in the F0 tab.

Play starts at the cursor, and Pause leaves the cursor where the sound
stopped. Play selection repeats the stretch if Loop selection is on.
Playback speed offers 0.5×, 0.75× and 1×.

In the View tab, Layers chooses what is drawn and Zoom in enlarges the
selection. Zoom in on a long recording to see every value.

Formants are hidden where the intensity is more than 30 dB below the maximum
of the recording. Exports do include them, so check the intensity there.

## Choose the analysis settings

View > Settings opens the settings stored with the recording. Default
analysis settings, in the library Settings, applies to recordings not opened
yet.

Adult male, Adult female and Child fill in the pitch range and a formant
ceiling of 5000, 5500 and 5500 Hz. Tap Apply to use them. Write numbers such
as 5500 without a separator.

Before you measure formants, compare the dots with the spectrogram, and
change Ceiling or Count, under Formants, if they do not match. In high
voices, including most children's voices, the harmonics are so far apart that
a dot can fall on a harmonic and a formant can be missing. The ceiling of
Child was [checked with 46 children](VALIDATION.md#ceiling-for-children),
none under 10 years old.

“Discard formants with a bandwidth over 400 Hz” is a filter that earlier
versions always applied and that is now off. Try it if there are dots between
two formants where the spectrogram has no band. In recordings it [discards
true formants more often than false
ones](VALIDATION.md#the-optional-bandwidth-filter), and then the value given
as F2 can be that of F3. Turn it off if a visible band loses its dots.

## Measure a voice

Select the steady part of a sustained vowel and tap Report in the Measure
tab. The voice report gives F0 (median, mean and SD), mean HNR, jitter,
shimmer and the number of glottal periods. Intonation and consonants also
change HNR, jitter and shimmer, so do not compare the values of connected
speech with those of a vowel.

In voices with almost no noise, openphon can give a [much lower HNR than
Praat](VALIDATION.md#harmonics-to-noise-ratio): 28.4 dB against 36.5 in one
synthetic vowel.

## Correct F0

In the F0 tab, spread two fingers until about one second fills the screen.
Rings show up to four candidates per value: tap the right one. To correct a
stretch, select it and tap a tool. −1 octave halves F0 and +1 octave doubles
it. Unvoiced removes it, Voiced adds it where it is missing and Revert
returns to the automatic values.

Squares mark the corrected values, and crosses those set to unvoiced.
Corrections are saved automatically and used in every measurement. If you
then change the pitch range or the time step, you cannot measure until you
tap Restore pitch settings or Discard edits in the F0 tab.

## Annotate

In the Annotate tab, TextGrid > New TextGrid creates one interval tier called
“phones”. For several tiers or for points, create the TextGrid in Praat and
use TextGrid > Import TextGrid…. If the TextGrid is longer than the
recording, openphon asks before importing it and does not measure the
intervals that go past the end.

1. Tap a tier to make it active and select the interval.
2. Place the cursor and tap Boundary, which adds a point on a point tier.
   During playback, the mark goes where the sound is.
3. Double tap an interval or a point, type its label and tap outside it.
4. Drag a boundary to move it. To remove it, tap it and then Delete.
5. Choose TextGrid > Save TextGrid.

A dot on the tab marks unsaved changes. If the app closes first, it offers to
recover them.

## Export

On Android, each export offers Save to this device…, which asks where to put
each file, and Share…, which sends the files to another app. On iPhone and
iPad, the share sheet opens.

- Recording actions > Export WAV + TextGrid…, in the library.
- Annotate > TextGrid > Export TextGrid…, with unsaved changes included.
- Measure > Save WAV: the selection, as a 16-bit mono WAV.
- Measure > Export: a CSV file with the measurements of the recording, which
  needs a TextGrid.
- Export measurements (library), in the library menu: one CSV file for all
  recordings.

The CSV has one row for each labelled interval of the active tier, or of the
first interval tier if the active one has points: duration, mean and median
F0, F1 to F3 at the midpoint and the mean of the intensity values in dB. An
empty cell is a missing measurement. The columns ending in `_frames` count
the values behind each figure, and `f0_edited_frames` those corrected by
hand.

Each CSV comes with a `.metadata.json` file that records the analysis
settings, the openphon version and a checksum of the audio.

For all recordings, you choose a tier by name. Each one is measured with its
own settings, and a report explains which were left out. The `file` column
has the name of the file inside the app, and `display_name` in the JSON file
the name in the library.

## Back up

System backups leave the library out. Back up library…, in the library menu,
creates a ZIP with all recordings, TextGrids, F0 corrections and analysis
settings. Make one before you remove the app or change device.

Restore library backup… adds the recordings of a ZIP and replaces nothing. If
some are already in the library, choose Only the missing ones, because
Restore all adds them again. Restored files take the name of the recording.

## Language and colors

Settings has the Language, the Appearance and, under Tracks, the colors. In
Spanish, the screen shows a decimal comma and exported files a point.

## Command line

The [`openphon` command](../cli/README.md) runs the same analyses on a
computer. To use your F0 corrections there, unzip a library backup: each
folder in `recordings` has the audio, its TextGrid and
`audio.pitchedits.csv`. The [validation report](VALIDATION.md) compares the
results with Praat.
