# Validation report

This report compares openphon 0.1.0-rc.6 with Praat 6.1.38, run through
praat-parselmouth 0.4.7, and with synthetic signals, laryngograph and
electroglottograph (EGG) recordings and formants edited by hand. The earlier
version in the tables is 0.1.0-rc.5, the last one published before it.

The default analysis meets every target set for agreement with Praat, while the
optional bandwidth filter for formants misses two, for F2 and F3 in synthetic
speech. On 274 speakers that no earlier comparison had used, voicing is wrong
in an average of 7.41% of frames, against 8.22% in rc.5 and 8.53% in Praat.
Formant values differ from those of rc.5, because the filter is now off by
default and recordings are resampled in another way. Known failures are
described under [Limitations](#limitations).

## Data and procedure

The public material consists of 360 recordings of Spanish by 120 speakers: 261
clips of radio conversation from CIEMPIESS Light and 99 read clips from Common
Voice 17.0, redistributed with [their
licences](../validation/PUBLIC_AUDIO_LICENSES.md). A fixed rule assigns each
speaker to one of two subsets, 56 speakers (168 recordings) for calibration and
64 (192 recordings) for evaluation. The figures below come from the second
unless they mention all 360 recordings. Some of its speakers had been examined
in earlier research, and variants of the resampling and of the pitch tracker
were scored on them before the present ones were kept.

The synthetic material has 19 signals of known F0 and resonances, most of them
vowels, among them a glide, a diphthong and a whispered vowel. Two more, with
noise at 10 dB SNR and with 2% jitter, are reported apart. Every run generates
the signals and Praat's tracks again, and
[release_report.json](../validation/release_report.json) holds the results of
each recording.

Pitch is tracked every 10 ms between 75 and 600 Hz. Five formants are sought
below 5500 Hz, in a 25 ms window with pre-emphasis from 50 Hz. Both programs
are sampled onto one frame grid, and F0 and formants are compared in the frames
that both call voiced. Formants are scored on two tracks: the unfiltered one,
which has every pole found in the band and is the default, and the filtered
one, without the candidates whose bandwidth exceeds 400 Hz. rc.5 applied that
filter by default.

## Agreement with Praat

| Synthetic metric, 19 recordings | rc.6 | Target | rc.5 |
|---|---:|---:|---:|
| Voicing agreement | 99.73% | > 99% | 99.84% |
| Median absolute F0 deviation | 0.032 Hz | < 2 Hz | 0.021 Hz |
| F1 RMSE | 7.7 Hz | < 150 Hz | 8.0 Hz |
| F2 RMSE | 24.7 Hz | < 250 Hz | 20.7 Hz |
| F3 RMSE | 59.2 Hz | < 350 Hz | 67.6 Hz |

| Public evaluation metric, 192 recordings | rc.6 | Target | rc.5 |
|---|---:|---:|---:|
| Voicing agreement | 95.73% | > 90% | 95.07% |
| Median absolute F0 deviation | 0.313 Hz | < 2 Hz | 0.469 Hz |
| Median absolute F1 deviation | 5.4 Hz | < 15 Hz | 6.4 Hz |
| Median absolute F2 deviation | 13.1 Hz | < 45 Hz | 17.1 Hz |
| Median absolute F3 deviation | 18.5 Hz | < 75 Hz | 28.2 Hz |

Formants in these tables are unfiltered in both versions. The five synthetic
frames on which openphon and Praat disagree about voicing all belong to the
whispered vowel, of which Praat voices 5.7% and openphon nothing. Of the 96,490
public frames, both programs voice 56,420 and neither voices 35,947; openphon
alone voices 670 and Praat alone 3,453. The deviations have long tails, since
5% of them exceed 58 Hz for F1, 203 Hz for F2 and 340 Hz for F3.

Part of the difference in formants comes from the position of the frames. With
the command-line option `--praat-grid`, which places them where Praat does,
only the resampling filter separates the two programs, and the medians are
0.36, 0.99 and 2.06 Hz on 40 public recordings ([rules and
tests](PRAAT_GRID.md)).

## Formants

### Preprocessing

The mean of the recording is removed, the signal is resampled to twice the
formant ceiling and pre-emphasized, and the mean of each frame is removed
before a Gaussian window is applied. Burg's method then fits ten coefficients,
and poles outside the unit circle are reflected into it, as the [Praat
manual](https://www.fon.hum.uva.nl/praat/manual/LPC__To_Formant.html)
describes. The resampler keeps a constant stretch constant to the last bit, so
that a silent gap in a recording with an offset gives no formants; [82
checks](../validation/release_resampling_invariants.json) of this behaviour
pass, at eight input rates from 8 to 192 kHz.

### Downsampling

Downsampling uses a Kaiser-windowed sinc of unit sum that is −6 dB at the new
Nyquist frequency, with a transition band of 200 Hz and a stopband attenuation
of 60 dB, which extends 9.1 ms to either side at any input rate. Upsampling
uses a Hann-windowed sinc that extends 32 input samples to either side, with
its cutoff at 0.95 of the input's Nyquist frequency. rc.5 downsampled with a
Hann-windowed sinc as well. Tracking formants takes 2.5 times as long as in
rc.5, measured on 200 sentences at 48 kHz.

Both versions and Praat were scored against the formants that Hillenbrand et
al. (1995) measured by linear prediction and edited by hand, in 1,668 /hVd/
words by 45 men, 48 women and 46 children of 10 to 12 years. Each vowel is read
at its steady state and at 20, 50 and 80% of its duration, which gives
6,672 points. The ceiling is 5500 Hz for every speaker in condition A; in
condition B it follows the advice of Praat's manual, with 5000 Hz for men,
5500 Hz for women and 8000 Hz for children.

| 6,672 hand-edited points | | rc.5, unfiltered | rc.6, unfiltered | Praat | rc.6, filtered |
|---|---|---:|---:|---:|---:|
| Points with an extra pole between F1 and F2 | A | 407 | 220 | 221 | 0 |
| | B | 185 | 101 | 107 | 3 |
| Points with the reference F3 in the F2 slot | A | 7 | 10 | 9 | 233 |
| | B | 108 | 111 | 108 | 166 |
| F2 error, 95th percentile (Hz) | A | 812.7 | 293.7 | 285.3 | 303.3 |
| | B | 594.9 | 434.3 | 462.9 | 3,519.1 |
| F3 error, 95th percentile (Hz) | A | 937.3 | 675.9 | 683.6 | 1,483.6 |
| | B | 1,101.6 | 1,060.6 | 1,081.5 | 2,601.6 |
| F3 slots left empty, of 6,505 | A | 0 | 0 | 0 | 1,088 |
| | B | 0 | 0 | 0 | 1,634 |

The Kaiser window about halves the number of extra poles, to the level of
Praat, and brings the 95th percentiles of the F2 and F3 errors within 3% of
Praat's or below them. It changes the filtered track too: in rc.5 the filter
left 770 and 1,553 of the F3 slots empty in the two conditions, fewer than now,
and the reason for the increase was not found.

### The optional bandwidth filter

The filter, which Praat does not have, removes every candidate whose bandwidth
exceeds 400 Hz, and those above it move one slot down: when F2 is removed, F3
is reported as F2.

| Public evaluation, against Praat | | F1 | F2 | F3 |
|---|---|---:|---:|---:|
| Median deviation (Hz) | rc.6, unfiltered | 5.4 | 13.1 | 18.5 |
| | rc.6, filtered | 5.6 | 16.7 | 62.4 |
| | rc.5, filtered | 6.5 | 20.0 | 113.2 |
| 95th percentile (Hz) | rc.6, unfiltered | 58 | 203 | 340 |
| | rc.6, filtered | 838 | 2,315 | 2,208 |
| | rc.5, filtered | 756 | 2,418 | 2,212 |
| Empty slots | rc.6, unfiltered | 0.0% | 0.0% | 0.0% |
| | rc.6, filtered | 1.1% | 8.4% | 29.0% |
| | rc.5, filtered | 0.8% | 6.5% | 24.5% |

Held to the targets of the unfiltered track, the filtered one meets those of
the public recordings and misses two in the synthetic signals, with an RMSE of
383.5 Hz for F2 and 752.7 Hz for F3. Much of the distance comes from the
selection rule, because all six comparisons meet the targets when the same
filter is applied to Praat's candidates, and in the 37,624 frames where both
programs then keep an F3 the median deviation falls from 48.4 to 10.7 Hz.

In recordings the filter takes away real formants more often than extra poles.
At 5500 Hz it removes the 220 extra poles of the hand-edited vowels, leaves
233 points with F3 in the place of F2 and empties 1,088 F3 slots. In synthetic
vowels it helps, for adults and children alike. Of six vowels in each group,
the table counts those whose median formants lay within 90, 100 and 130 Hz of
the known F1, F2 and F3.

| Synthetic vowels, of six | Unfiltered, F1 / F2 / F3 | Filtered, F1 / F2 / F3 |
|---|---|---|
| Men | 6 / 3 / 0 | 6 / 6 / 6 |
| Women | 6 / 3 / 0 | 6 / 6 / 6 |
| Children, 8000 Hz ceiling | 6 / 6 / 3 | 6 / 6 / 6 |

Praat's counts equal those of the unfiltered track. The filter is off by default
because of the results on recordings. A recording first analysed with rc.5 or an
earlier version shows other formants in rc.6, because of the filter and, in
either track, of the resampling.

### Vowels with known resonances

A grid of 252 synthetic vowels combines 18 pairs of F1 and F2 with seven values
of F0 from 100 to 400 Hz, and with four or five resonances. The table gives the
[errors against the resonances](../validation/release_formant_grid.json), slot
by slot, over 9,072 frames.

| Absolute error, median / 95th percentile (Hz) | F1 | F2 | F3 |
|---|---:|---:|---:|
| rc.6, unfiltered | 27 / 108 | 121 / 1,509 | 198 / 1,288 |
| rc.6, filtered | 28 / 108 | 24 / 120 | 26 / 893 |
| Praat | 27 / 109 | 121 / 1,477 | 200 / 1,287 |

The filter reduces the errors of F2 and F3, although in 450 frames it removes
every candidate near the true F3. No single cutoff serves all signals
([diagnosis](../validation/release_formant_diagnosis.json)). In one vowel of
the grid with F0 at 400 Hz, the narrowest candidate near F3 has a bandwidth of
830 Hz, whereas a false candidate below the F2 of a synthetic child's /i/ at
the same F0 has 721 Hz and would pass any cutoff that kept the first.

### Ceiling for children

The Child preset sets the ceiling at 5500 Hz, and the 46 children of
Hillenbrand et al. support that value over 8000 Hz. At steady state, the median
F2 error of the unfiltered track was 25.0 Hz in boys and 30.1 Hz in girls at
5500 Hz, and 93.3 and 70.3 Hz at 8000 Hz. For F3 it was 32.7 and 51.5 Hz
against 444.1 and 354.2 Hz, and Praat's errors were of the same size at both
ceilings. The preset leaves the filter off: at 5500 Hz the filter lowers the
median F2 error to 21.5 and 22.5 Hz, and empties 72 of 312 F3 slots in boys and
71 of 223 in girls.

### Frames without a verified solution

Poles are found by the Durand–Kerner iteration, in at most 200 steps. They are
accepted when the last relative step is below 1e-12, they form conjugate pairs
and the polynomial can be rebuilt from them within rounding error; otherwise
the frame has no formants. In the
[controls](../validation/release_root_solver_check.json), these conditions
reject five resonances crowded between 50 and 130 Hz, for which a solver
without them gave six, and also a cluster between 100 and 500 Hz whose poles
were correct to 2.7e-7.

### Selection over time

A selector that follows three formants through a recording was tried and not
adopted. It weighed the distance of each candidate from 550, 1650 and 2750 Hz,
its relative bandwidth and its continuity with the previous frame. On the 19
synthetic signals its F2 RMSE was 455.0 Hz, against 21.4 Hz for the filtered
track of that date, and the scores were the same without the continuity term
([protocol and
reports](../validation/README.md#other-checks-of-the-formant-tracker)).

## Pitch

### Frame times and candidates

F0 is estimated with the difference function of YIN (de Cheveigné and Kawahara
2002), and a path is chosen through the candidates of all frames. YIN compares
the start of a frame with later samples; openphon adds the mirror comparison at
the end, so that the samples compared are centred on the frame's time at every
lag. Without that comparison, rc.5 printed its times late by half the
difference between the longest period it searched, 13.3 ms, and the period of
the voice. The delay was larger in higher voices: on synthetic glides it was
1.2 ms at 90 Hz, 2.5 ms at 120 Hz, 4.0 ms at 180 Hz and 5.2 ms at 350 Hz, where
rc.6 is within 0.03 ms.

Each frame keeps up to eight candidates, refined by sinc interpolation of the
difference function; the app shows at most four for correction. With the
parabolic interpolation of rc.5, the minimum came out too shallow when the
period fell midway between two samples. Of 400 strictly periodic vowels between
80 and 580 Hz, rc.5 misread 106 at a sampling rate of 8 kHz and 24 at 16 kHz,
mostly as half their F0; rc.6 reads such vowels within 2.5 cents in every
frame. The search also extends past the pitch floor, so that a voice below the
floor no longer reads as the floor.

The interpolation ends with two parabolas of fixed width, and of 20,000 sines
698 lay outside a bound of 1.5 f0/P² (P, the period in samples), by up to 4.4
times. Widths proportional to the lag removed these errors and were not
adopted, since in noise at 10 dB SNR they raised the frames more than 1% off
from 1,241 to 1,650.

### Voicing agreement

The voiced candidates of a frame compete with an unvoiced one of cost 0.475. By
the rule of Boersma (1993, eq. 23) that cost falls when the frame is faint,
which is judged by comparing the peak near the centre of the frame, weighted by
a Hann window, with the peak of the recording. rc.6 corrects the decision in two
ways. Both peaks come from the signal below the pitch ceiling, where the murmur
of a voiced consonant has most of its energy and faint noise has little. The
silence threshold is accordingly 0.04; rc.5 used 0.03, the standard value of
Praat's manual. At onsets, a frame can look periodic because its louder half
dominates the difference function, so becoming voiced costs more when the two
halves, weighted equally, are less periodic than their sum.

The correction was tested on 1,435 recordings of 274 speakers that no earlier
comparison had used. The versions to compare, the criterion and the rule of
scoring only once were fixed in writing before any tracker ran on them. The
reference is the contact of the vocal folds, found in the laryngograph or EGG
signal without a pitch tracker; it may favour a tracker that voices less, as
rc.6 does. Errors are averaged over speakers and then over the three groups.

| Voicing error on new speakers, % | French, 38 | English, 9 | German, voice clinic, 227 | Mean |
|---|---:|---:|---:|---:|
| rc.5 | 6.76 | 8.25 | 9.65 | 8.22 |
| rc.5, read at the time it analysed | 6.14 | 7.61 | 9.13 | 7.62 |
| rc.6 without the correction | 6.55 | 8.14 | 9.41 | 8.03 |
| rc.6 | 5.79 | 7.45 | 8.98 | 7.41 |
| Praat | 7.06 | 8.49 | 10.05 | 8.53 |

The error of rc.6 is 0.81 points below that of rc.5 (one-sided 95% bounds, 0.70
and 0.93), and 0.22 below it when rc.5 is read at the time it analysed (0.12
and 0.31). Gross F0 errors, those over 20%, affect 1.76% of the frames voiced
in both tracker and reference, against 2.15% in rc.5 and 2.09% in Praat. The
version scored met every condition on accuracy and failed the one on computing
time: it took 1.17 times as long as the tracker without the correction, and the
limit was 1.15. The version adopted was written after that result; it takes
1.12 times as long and gave the same output on all 3,565 speech recordings
compared, these among them.

KEELE (Plante et al. 1995), FDA (Bagshaw et al. 1993) and PTDB-TUG publish F0
and voicing frame by frame. The instant that a frame describes was measured as
the lag at which the F0 of single laryngograph periods fits the published F0
best, plus the delay of the sound, and it differs from the documented one. In
KEELE it lies 4.6 to 5.8 ms earlier, except for one speaker, where it lies
3.2 ms later; in FDA it lies 0.3 to 1.0 ms later and in PTDB-TUG 2.0 to 7.1 ms.

| Voicing error, % | Reading | rc.5 | rc.6 | Praat |
|---|---|---:|---:|---:|
| KEELE, 10 passages | Documented | 6.33 | 6.60 | 6.25 |
| | Measured | 6.62 | 6.12 | 5.99 |
| FDA, 100 sentences | Documented | 4.31 | 4.71 | 4.42 |
| | Measured | 4.38 | 4.58 | 4.66 |
| PTDB-TUG, 4,718 sentences | Documented | 5.51 | 4.77 | 4.76 |
| | Measured | 4.96 | 4.62 | 4.75 |
| AVID, EGG, 1,134 stretches | | 6.17 | 5.20 | 5.98 |
| PTDB-TUG, laryngograph, 81 sentences | | 4.30 | 3.86 | 4.31 |
| Saarbrücken sentences, EGG, 293 | | 7.58 | 7.19 | 8.01 |

The documented times of KEELE are late, and so were those that rc.5 printed,
which favoured rc.5 in that reading. At the measured instants rc.6 makes fewer
voicing errors than rc.5 on KEELE and PTDB-TUG, and more on FDA. The positions
are known to about 1 ms, and moving them by that much changes the errors on
KEELE and FDA by at most 0.3 points. They rest on F0, and voicing supports them
less clearly. The closures behind the last three rows, sought where Praat finds
a pitch in the laryngograph, agree with the published voicing of KEELE no
better at the measured instant (6.73% of frames differ) than at the documented
one (6.56%). Closures found without a pitch tracker do agree better there, with
3.99% against 4.54%.

Agreement with Praat on the public recordings is 95.73%. It was 97.25% without
the correction, which leaves unvoiced some faint frames that Praat voices. Of
the 4,123 frames in dispute, 2,995 (72.6%) lie beside a change of voicing. No
laryngeal signal exists for these recordings, so which program is right there
is not known. The cost of 0.475 was calibrated for agreement with Praat on an
earlier form of the tracker and has not been set again. On the calibration
recordings, agreement is now 95.02% at that cost and highest, 95.62%, at 0.525.

### Local peak and octave rule

After the path is chosen, a voiced frame at frequency f moves to its candidate
within 10% of 2f when two conditions hold. In a spectrum of 8/f seconds, the
odd harmonics must lie on average 10 dB or more below the even ones, and the
waveform must repeat over half the period with a correlation at most 0.10 lower
than over the period. The second condition keeps the rule away from voices
whose alternate cycles differ.

| Measure | rc.5 | rc.6 | Praat |
|---|---:|---:|---:|
| Gross F0 error, PTDB-TUG, documented / measured (%) | 2.60 / 2.48 | 1.98 / 1.85 | 2.46 / 2.35 |
| Gross F0 error, KEELE (%) | 1.31 / 1.40 | 1.07 / 0.99 | 1.46 / 1.37 |
| Gross F0 error, FDA (%) | 0.98 / 0.96 | 0.81 / 0.77 | 0.93 / 0.93 |
| PTDB-TUG, frames an octave low, documented | 9,441 | 4,560 | 8,940 |
| PTDB-TUG, frames an octave high, documented | 4,835 | 5,661 | 4,696 |
| Saarbrücken vowels, regular frames an octave low | 319 of 19,382 | 53 of 19,358 | 310 of 19,187 |
| Saarbrücken sentences, regular frames an octave low | 202 of 15,982 | 85 of 15,970 | 176 of 15,970 |
| PVQD vowels, frames in Praat's octave (%) | 98.41 | 98.14 | |

The Saarbrücken recordings are 785 pairs of speech and EGG, chosen by a rule
written before they were fetched, and their reference is the interval between
closures found without a pitch tracker. In PTDB-TUG rc.6 reads half as many
frames an octave low as rc.5, and more frames an octave high. In 38 sustained
vowels of the Perceptual Voice Qualities Database (PVQD), some of them from
severely disordered voices, 101 frames read an octave above Praat.

In 1,440 synthetic vowels whose alternate cycles differ in amplitude or
duration, both programs report the long period when the difference is large, in
396 (openphon) and 397 (Praat) of 552 files. When it is small and still
audible, openphon reports it in 60 of 432 files and Praat in 277. Jitter does
not show that a voice was read at the long period: in openphon its median in
those 396 files is 0.0006, below the 0.0026 of vowels without alternation.
Tracking pitch takes 2.1 times as long as in rc.5.

## Glottal pulses by waveform matching

The voice report places glottal pulses by the search that the Praat manual
describes for To PointProcess (cc). In each voiced interval, the first pulse is
the largest absolute sample within half a period of the middle. Each further
pulse lies 0.8 to 1.2 periods away, where the waveform within one period
correlates best with that around the previous pulse. A pulse whose correlation
is below 0.3 ends the train, and one pulse beyond the interval is kept when its
correlation exceeds 0.7. rc.5 took the strongest peak of each period, and
stopped at the first unvoiced frame.

Shimmer follows Praat's rules as they appear in its output; no source code was
read. A pulse has an amplitude when both of its periods last between 0.1 and
20 ms and differ by a factor of at most 1.3, which predicts for each of 19,404
pulses whether Praat gives it one. Pairs whose amplitudes differ by a factor
over 1.6 are left out. The amplitude is the root mean square of a bell-shaped
piece of signal around the pulse, as Boersma (2004) describes it. Of eleven
windows tried on 60 recordings, a Gaussian whose standard deviation is a
sixteenth of the period came closest to Praat, with a median difference of
0.76%; on 60 others it gave 0.83%, and a Hann window 0.80%.

Both measures were compared with the true values of synthetic signals. The
connected speech has a base F0 of 110 or 210 Hz and a source jitter of 0.5, 1
or 2%, at 16 and 44.1 kHz.

| Jitter, median error against the source | Signals | rc.5 | rc.6 | Praat |
|---|---:|---:|---:|---:|
| Pulse trains | 24 | −0.7% | −18.2% | −18.4% |
| Pulse trains filtered as /a/, /i/ and /u/ | 72 | −15.4% | −28.3% | −28.8% |
| Connected /a/, level F0 | 12 | +47.7% | −15.9% | −16.6% |
| The same, with noise at 30 dB SNR | 12 | +143.5% | −16.3% | −16.5% |
| The same, with noise at 20 dB SNR | 12 | +200.8% | −13.9% | −15.8% |
| Connected /a/, F0 gliding ±4 semitones | 12 | +2.6% | −14.3% | −15.0% |
| Moving formants /a i u a/, level F0 | 12 | +28.9% | −16.2% | −16.8% |
| Moving formants, gliding F0 | 12 | +11.7% | −17.8% | −17.8% |
| The same, with noise at 30 dB SNR | 12 | +52.0% | −17.4% | −17.9% |
| The same, with noise at 20 dB SNR | 12 | +144.2% | −14.8% | −15.1% |
| The same, with noise at 10 dB SNR | 12 | +292.5% | +9.0% | +6.6% |
| Moving formants, in short stretches | 12 | +1.1% | −17.4% | −15.1% |

The peaks of rc.5 were closer to the source in pulse trains and in clean
signals with a gliding F0, and read jitter far too high in noise. Waveform
matching reads it low, as Boersma (2009) also found. The shimmer of the pulse
trains reads 0.4% low in rc.6 and in Praat, and 18.2 and 18.0% low once they
are filtered as vowels.

In recordings, jitter was compared with that of glottal closures, taken from
the EGG of the Aalto Vocal Intensity Database
([AVID](https://zenodo.org/records/10524873)) and of the [Saarbrücken Voice
Database](https://zenodo.org/records/16874898), and from the laryngograph of
PTDB-TUG. A file is used when at least 90% of its closure periods lie within 5%
of the F0 of its EGG signal; for the long recordings of AVID the limit is half
of them, which keeps 47 of 51. Each source is scored over all of its own
periods, the full span, and over those that lie where every source has some,
the matched span.

| Material | Span | Reference jitter | rc.6 | Praat | Rank correlation, rc.6 / Praat |
|---|---|---:|---:|---:|---:|
| AVID, read speech, 1,880 stretches | Full | 0.02221 | −12.0% | −8.3% | 0.675 / 0.691 |
| | Matched | 0.01810 | −13.9% | −14.5% | 0.579 / 0.559 |
| PTDB-TUG, 81 sentences | Full | 0.02383 | −8.6% | +3.5% | 0.642 / 0.562 |
| | Matched | 0.01771 | −3.7% | −4.3% | 0.633 / 0.636 |
| Saarbrücken, 293 sentences | Full | 0.02545 | −11.1% | −3.1% | 0.594 / 0.596 |
| | Matched | 0.01910 | −6.1% | −6.6% | 0.772 / 0.730 |
| Saarbrücken, 1,201 sustained /a/ | Full | 0.00678 | −29.8% | −31.3% | 0.509 / 0.479 |
| | Matched | 0.00674 | −30.2% | −32.2% | 0.504 / 0.474 |

In connected speech openphon reads jitter 3.7 to 12.1 points lower than Praat
over the full span, and within 0.6 points of it over the matched span. The
difference therefore lies in which periods are counted at the edges of voicing,
where they are least regular and where openphon voices less than Praat. The 360
public recordings show the same: openphon counts a median of 4.6% fewer
periods, and its jitter reads 9.1% below Praat's (quartiles, −18.0 and −3.0%)
and its shimmer 2.4% below (−5.7 and +1.1%).

Two changes measured with an earlier, unpublished pitch tracker were not
adopted. A correlation window narrower than one period raised the jitter read in
speech, by 2.0 to 4.6 points for each fifth of a period, and its error in noise.
A pulse added at each end of the signal fell within 0.035 periods of a true one
in 448 of 453 cases, but in the Saarbrücken vowels it moved jitter away from
that of the closures in more files (409) than towards it (346).

## Harmonics-to-noise ratio

The ratio is that of Boersma (1993), 10 log10(R / (1 − R)), where R is the
height of the normalized autocorrelation at the period of the voice. The
normalization, with a window w, is that of McLeod (2008, eq. 4.22):

R(T) = 2 Σ w(j) w(j+T) x(j) x(j+T) / Σ w(j) w(j+T) [x(j)² + x(j+T)²]

R never exceeds 1, and a periodic signal of power H in noise of power N gives
H/(H + N). Cycles whose amplitudes vary with a standard deviation s give 1/(1 +
s²), so the ratio expected from shimmer alone is 1/s². The program takes the
highest R between 0.8 and 1.2 of the tracked period, in a Hann window of 80 ms
cut at the ends of the voiced stretch, and averages the frames in decibels.

| Deviation from the expected ratio (dB), 8 to 96 kHz, 80 to 400 Hz | rc.6, median (range) | Praat, median (range) |
|---|---:|---:|
| Noise at 30 dB | 0.0 (0.0 to 0.1) | 0.2 (0.0 to 1.3) |
| Shimmer of 2% | 0.9 (0.4 to 1.7) | 0.4 (−4.8 to 4.0) |
| Jitter of 0.5% | 1.4 (0.5 to 3.6) | 1.5 (0.5 to 3.3) |

On the 360 public recordings openphon reads a median of 0.21 dB above Praat
(quartiles, −0.38 and 0.83 dB; range, −2.13 to 3.81 dB). In voices with almost
no noise openphon can read far lower, because it measures at one period, while
Praat takes whichever multiple of the period within its pitch range repeats
best. A constant synthetic vowel at 220 Hz reads 28.4 dB in openphon and
36.5 dB in Praat. Its pulses fall on whole samples, so that periods of 200 and
201 samples alternate, and the autocorrelation gives 28.6 dB at one period and
33.7 dB at two. When Praat's lowest pitch is raised from 100 to 120 Hz, which
leaves a single period within its range, Praat reads 28.6 dB as well. For the
same reason a vowel with 10% shimmer, where 20.0 dB are expected, reads 20.2 dB
in openphon and 22.2 dB in Praat.

## Voice report and spectral moments

The voice report was compared with Praat's on [eight sustained
vowels](../validation/release_voice_quality.txt) of known jitter and shimmer.
The harmonics-to-noise ratio (HNR) is scored on six of them, because the other
two are constant and leave no noise to measure: there openphon reads 59.1 and
28.4 dB, and Praat 116.0 and 36.5 dB.

| Eight synthetic vowels | Mean deviation from Praat | Target | Largest deviation | Target |
|---|---:|---:|---:|---:|
| HNR, six vowels (dB) | 0.80 | < 2 | 2.02 | < 3 |
| Jitter (local) | 0.00001 | < 0.002 | 0.00001 | < 0.0005 |
| Shimmer (local) | 0.00027 | < 0.010 | 0.00113 | < 0.005 |
| Median F0 (Hz) | 0.044 | < 2 | 0.092 | < 0.5 |

Centre of gravity, standard deviation, skewness and kurtosis agree with Praat's
to five decimals on [six constructed
spectra](../validation/release_spectral.txt).

## What is tested in the app

The app calls the library measured here. Its own tests cover corrections of F0,
exports, backups and similar functions, with results by device in the [release
record](RELEASE.md). The signal-to-noise ratio shown with a recording is an
estimate that no analysis uses, and in rc.6 it has no value when the quiet part
of the recording is voice. Of 687 healthy sustained vowels from the Saarbrücken
database, 99.9% carried a warning of low ratio in rc.5, and none does in rc.6.

## Limitations

Praat is read here in one version and at one set of parameters, and closeness
to it does not show accuracy. The public recordings are all Spanish and have
neither a laryngeal signal nor measured formants. The hand-edited formants are
English, include no child under 10 and come from linear prediction, which may
favour both programs.

The laryngeal references mark contact between the vocal folds, which can begin
after the voice is heard. They may therefore favour a tracker that voices less:
rc.6 voices 59.2% of the public frames, and Praat 62.1%. In the last three rows
of the table of voicing errors, the reference takes its voiced extent from
Praat's pitch of the laryngeal signal, which may favour Praat. The jitter of
the closures includes the error in placing them, whose size was not measured.

F0 can still be an octave off, and more often high than in rc.5. In rough
voices no rule decides the octave with certainty: PVQD recording PT065 reads
363.1 Hz in openphon and 185.9 Hz in Praat, and PT087, which Praat reads at
393.7 Hz, has no F0 in openphon, although rc.5 gave one. Such values have to be
corrected by hand.

F2 and F3 are unreliable in high voices, in openphon as in Praat, because
widely spaced harmonics define the resonances poorly and one extra or missing
pole shifts every higher formant by a slot. Among the girls of Hillenbrand et
al., 5% of the F2 errors at steady state exceed 1,247 Hz.

A frame needs three periods of voicing to give a harmonics-to-noise ratio, and
no pulse is found within half a period of either end of the signal, so that a
tone of 0.5 s counts 98 of its 99 periods. Jitter and shimmer read low, by the
amounts given above.

## Reproduction

[validation/README.md](../validation/README.md) gives the commands, the corpora
with their licences and the thresholds. The figures were computed with Python
3.14, NumPy 2.5.3 and Rust 1.97.1 on macOS. The checks that have targets also
run on Linux for every change to the analysis code, and fail when a target is
missed.

## References

Bagshaw, P. C., Hiller, S. M., and Jack, M. A. (1993). Enhanced pitch tracking
and the processing of F0 contours for computer aided intonation teaching.
Proceedings of Eurospeech, 1003–1006.

Boersma, P. (1993). Accurate short-term analysis of the fundamental frequency
and the harmonics-to-noise ratio of a sampled sound. Proceedings of the
Institute of Phonetic Sciences, University of Amsterdam 17, 97–110.

Boersma, P. (2004). Stemmen meten met Praat. Stem-, Spraak- en Taalpathologie
12, 237–251.

Boersma, P. (2009). Should jitter be measured by peak picking or by waveform
matching? Folia Phoniatrica et Logopaedica 61(5), 305–308.
doi:10.1159/000245159

de Cheveigné, A., and Kawahara, H. (2002). YIN, a fundamental frequency
estimator for speech and music. Journal of the Acoustical Society of America
111(4), 1917–1930. doi:10.1121/1.1458024

Hillenbrand, J., Getty, L. A., Clark, M. J., and Wheeler, K. (1995). Acoustic
characteristics of American English vowels. Journal of the Acoustical Society
of America 97(5), 3099–3111. doi:10.1121/1.411872

McLeod, P. (2008). Fast, accurate pitch detection tools for music analysis. PhD
thesis, University of Otago.

Plante, F., Meyer, G. F., and Ainsworth, W. A. (1995). A pitch extraction
reference database. Proceedings of Eurospeech, 837–840.
