# Formant frames on Praat's grid

`FormantParams::praat_grid` (command line: `formants --praat-grid`) takes the frames that Praat's "To Formant (burg)..." takes, so that frame counts, times and values can be compared one to one. It is off by default. The rules below were worked out from the Praat manual and from the output of two versions, 6.1.38 (Parselmouth 0.4.7) and 7.0, both on Apple silicon. Praat's source code was not used.

## Rules

`D` is the duration, `r` twice the formant ceiling, `dx = 1/r`, `w` the window length as typed and `d` the time step.

1. Praat refuses the analysis when `floor(2w/dx)` samples are no more than twice the number of formants, or when no sample is left at the rate `r`. openphon then returns no frames.
2. A step of zero or less means `w/4`.
3. The recording is resampled to `m = floor(D r + 1/2)` samples centred on it. If its rate is already `r`, it is used as it is.
4. If `m dx < 2w`, there is one frame, half an analysis sample after the middle of the recording.
5. Otherwise there are `floor((m dx - 2w)/d) + 1` frames, centred on the recording.
6. A frame takes `floor(floor(2w/dx)/2)` samples on each side of its centre. A sample exactly at the centre belongs to the left half. Only the frame of rule 4 is cut by the ends of the recording.
7. The window is `exp(-12 x^2)` minus its value at the edge. No mean is subtracted from the recording or from the frame.

## Evidence

| Question | Conditions | Failures |
|---|---:|---:|
| Number of samples after resampling | 3,000 | 0 |
| Number of frames | 4,000 | 0 (next best of 45 rules: 175) |
| Recordings shorter than the window | 3,000 | 0 |
| Samples of each frame, centre exactly on a sample | 147,442 frames | 0 |
| All rules together, random conditions fixed after the rules | 4,000 | 0 in either version |
| openphon against the same rules | 5,181 | 0 |

The refusal without samples at the rate `r` was found after the random test, whose shortest recording was 1 ms. Times agree within 1e-14 s.

Formant values differ from Praat's only through the resampling filter, which is openphon's own. On recordings already at the rate `r`, all values agree within 0.0005 Hz. On 40 public recordings with three settings each, 86,536 frames, the median absolute difference is 0.36, 0.99 and 2.06 Hz for F1, F2 and F3, and the 95th percentile 36, 92 and 198 Hz. All frames count, voiced or not.

## Differences from Praat

- A frame with no more samples than the model order gets no formants. Praat returns poles with bandwidths above 13,000 Hz.
- On another processor, Praat may place a frame whose centre falls exactly on a sample one analysis sample earlier or later. Counts and times do not change.
