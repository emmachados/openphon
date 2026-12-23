//! Voice quality of sustained phonation: harmonics-to-noise ratio (HNR),
//! jitter and shimmer. Clean-room implementation from the published
//! descriptions.
//!
//! HNR is 10 log10(r / (1 - r)), with r the height of the autocorrelation peak
//! at the period (Boersma 1993), normalized as in McLeod (2008); see
//! `Periodicity`. Jitter and shimmer are Praat's "local" measures, over the
//! glottal pulses.

use crate::interp;
use crate::pitch::{self, F0Params};
use rustfft::FftPlanner;
use rustfft::num_complex::Complex;

/// Largest ratio between two neighbouring periods that count toward jitter and
/// shimmer: Praat's default "maximum period factor".
const MAX_PERIOD_FACTOR: f64 = 1.3;

/// Largest ratio between consecutive pulse amplitudes in shimmer: Praat's
/// default maximum amplitude factor.
const MAX_AMPLITUDE_FACTOR: f64 = 1.6;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VoiceReport {
    /// Mean harmonics-to-noise ratio over voiced frames, dB. `None` when
    /// no frame is voiced or none lies in three periods of voicing.
    pub mean_hnr_db: Option<f64>,
    /// Number of glottal periods detected (pulse count - 1).
    pub n_periods: usize,
    /// Jitter (local): mean absolute period difference over mean period.
    /// `None` without a usable period pair, as in Praat.
    pub jitter_local: Option<f64>,
    /// Shimmer (local): mean absolute amplitude difference over mean
    /// amplitude, on consecutive pulses. `None` if too few pulses.
    pub shimmer_local: Option<f64>,
    /// Median F0 over voiced frames, Hz. `None` when no frame is voiced.
    pub median_f0_hz: Option<f64>,
    /// Mean F0 over voiced frames, Hz.
    pub mean_f0_hz: Option<f64>,
    /// Population standard deviation of F0 over voiced frames, Hz.
    /// `None` with fewer than two voiced frames.
    pub sd_f0_hz: Option<f64>,
}

/// Median / mean / population SD over the voiced frames of a track.
fn f0_summary(f0_hz: &[f64]) -> (Option<f64>, Option<f64>, Option<f64>) {
    let mut voiced: Vec<f64> = f0_hz.iter().copied().filter(|&f| f > 0.0).collect();
    if voiced.is_empty() {
        return (None, None, None);
    }
    voiced.sort_by(|a, b| a.total_cmp(b));
    let n = voiced.len();
    let median = if n % 2 == 1 {
        voiced[n / 2]
    } else {
        (voiced[n / 2 - 1] + voiced[n / 2]) / 2.0
    };
    let mean = voiced.iter().sum::<f64>() / n as f64;
    let sd = (n >= 2).then(|| {
        (voiced.iter().map(|f| (f - mean).powi(2)).sum::<f64>() / n as f64).sqrt()
    });
    (Some(median), Some(mean), sd)
}

/// The windowed, specially normalised autocorrelation of McLeod (2008, "Fast,
/// accurate pitch detection tools for music analysis", eq. 4.22):
///
/// `R(t) = 2 S w_j w_{j+t} x_j x_{j+t} / S w_j w_{j+t} (x_j^2 + x_{j+t}^2)`
///
/// `|R| <= 1`. A periodic part of power H in noise of power N gives
/// `R = H / (H + N)` at the period.
struct Periodicity {
    planner: FftPlanner<f64>,
}

impl Periodicity {
    fn new() -> Self {
        Periodicity {
            planner: FftPlanner::new(),
        }
    }

    /// `R(t)` for `t` in `0..x.len()`, 0 where the window leaves no energy.
    fn at_lags(&mut self, x: &[f64], w: &[f64]) -> Vec<f64> {
        let n = x.len();
        let nfft = (2 * n).next_power_of_two();
        let fft = self.planner.plan_fft_forward(nfft);
        let spectrum = |v: &mut dyn Iterator<Item = f64>| {
            let mut buf: Vec<Complex<f64>> = v.map(|a| Complex::new(a, 0.0)).collect();
            buf.resize(nfft, Complex::default());
            fft.process(&mut buf);
            buf
        };
        let xw = spectrum(&mut x.iter().zip(w).map(|(x, w)| x * w));
        let xxw = spectrum(&mut x.iter().zip(w).map(|(x, w)| x * x * w));
        let w = spectrum(&mut w.iter().copied());
        // Numerator and denominator are even in the lag: their spectra are
        // real and one inverse transform gives both.
        let mut both: Vec<Complex<f64>> = (0..nfft)
            .map(|k| Complex::new(2.0 * xw[k].norm_sqr(), 2.0 * (xxw[k].conj() * w[k]).re))
            .collect();
        self.planner.plan_fft_inverse(nfft).process(&mut both);
        let least = 1e-9 * both[0].im;
        both[..n]
            .iter()
            .map(|c| if c.im > least { c.re / c.im } else { 0.0 })
            .collect()
    }
}

/// Height of the [`Periodicity`] peak within 0.8 to 1.2 of `period` samples.
/// `None` for a frame shorter than [`MIN_HNR_PERIODS`], constant or without a
/// positive peak.
fn frame_harmonicity(
    periodicity: &mut Periodicity,
    frame: &[f64],
    win: &[f64],
    period: f64,
) -> Option<f64> {
    let n = frame.len();
    if period < 2.0 || (n as f64) < MIN_HNR_PERIODS * period {
        return None;
    }
    // A DC offset is perfectly periodic and would raise the peak.
    let mean = frame.iter().sum::<f64>() / n as f64;
    let mean = mean + frame.iter().map(|x| x - mean).sum::<f64>() / n as f64;
    let centred: Vec<f64> = frame.iter().map(|x| x - mean).collect();
    // Energy below this is rounding, as in a constant frame.
    let dust = (64.0 * f64::EPSILON).powi(2) * frame.iter().map(|x| x * x).sum::<f64>();
    let energy = centred
        .iter()
        .zip(win)
        .map(|(x, w)| (x * w).powi(2))
        .sum::<f64>();
    if energy <= dust {
        return None;
    }
    let r = periodicity.at_lags(&centred, win);
    let lags = ((0.8 * period).floor() as usize).max(1)..=(1.2 * period).ceil() as usize;
    let peak = lags.max_by(|&a, &b| r[a].total_cmp(&r[b]))?;
    // The peak lies between whole lags (Boersma 1993). R is even in the lag,
    // which gives the kernel its left side at short periods.
    let reach = interp::SINC_DEPTH + 1;
    let around: Vec<f64> = (0..=2 * reach)
        .map(|k| r.get((peak + k).abs_diff(reach)).copied().unwrap_or(0.0))
        .collect();
    let best = r[peak].max(interp::refine_extremum(&around, reach, -1.0).1);
    // Interpolation error can pass 1; 60 dB is the most reported.
    (best > 0.0).then(|| best.min(0.999999))
}

/// Periods a frame must hold: two pairs of neighbours.
const MIN_HNR_PERIODS: f64 = 3.0;

/// Mean HNR in dB over the voiced frames of `f0`, each at its own period in a
/// Hann window of six floor periods (Boersma 1993), cut off at the ends of the
/// voiced stretch. `None` if no frame can be measured.
fn mean_hnr(samples: &[f64], sr: f64, params: &F0Params, f0: &pitch::F0Track) -> Option<f64> {
    let half = (3.0 * sr / params.f0_min_hz).round() as usize;
    let win: Vec<f64> = (0..=2 * half)
        .map(|i| 0.5 - 0.5 * (std::f64::consts::PI * i as f64 / half as f64).cos())
        .collect();
    let mut periodicity = Periodicity::new();
    let (mut sum, mut count) = (0.0, 0usize);
    for stretch in voiced_stretches(f0, sr, samples.len()) {
        let (first, last) = (stretch.start.ceil() as usize, stretch.end.floor() as usize);
        for k in stretch.frames {
            let centre = (f0.times_s[k] * sr).round() as usize;
            let (a, b) = (centre.saturating_sub(half).max(first), (centre + half).min(last));
            if a >= b {
                continue;
            }
            let win = &win[a + half - centre..=b + half - centre];
            if let Some(r) =
                frame_harmonicity(&mut periodicity, &samples[a..=b], win, sr / f0.f0_hz[k])
            {
                sum += 10.0 * (r / (1.0 - r)).log10();
                count += 1;
            }
        }
    }
    (count > 0).then(|| sum / count as f64)
}

/// A run of voiced frames of a track and the samples it spans.
struct VoicedStretch {
    frames: std::ops::RangeInclusive<usize>,
    start: f64,
    end: f64,
}

/// The voiced stretches of `f0`, each reaching half a step past its frames.
/// The track's first and last frames reach the ends of the signal.
fn voiced_stretches(f0: &pitch::F0Track, sr: f64, n: usize) -> Vec<VoicedStretch> {
    let (ts, fs) = (&f0.times_s, &f0.f0_hz);
    let mut stretches = Vec::new();
    if n == 0 {
        return stretches;
    }
    let step = if ts.len() > 1 { ts[1] - ts[0] } else { 0.01 };
    let mut k = 0;
    while k < ts.len() {
        if fs[k] <= 0.0 {
            k += 1;
            continue;
        }
        let first = k;
        while k < ts.len() && fs[k] > 0.0 {
            k += 1;
        }
        let last = k - 1;
        stretches.push(VoicedStretch {
            frames: first..=last,
            start: if first == 0 {
                0.0
            } else {
                ((ts[first] - step / 2.0) * sr).max(0.0)
            },
            end: if last == ts.len() - 1 {
                (n - 1) as f64
            } else {
                ((ts[last] + step / 2.0) * sr).min((n - 1) as f64)
            },
        });
    }
    stretches
}

/// A pulse whose window correlates below this with the previous one is
/// dropped, and no period spans it.
const MIN_PULSE_CORRELATION: f64 = 0.3;
/// One pulse past the edge of a voiced interval is kept above this.
const EDGE_PULSE_CORRELATION: f64 = 0.7;

/// Glottal-pulse times and amplitudes, one train per voiced stretch, by the
/// waveform matching that the Praat manual describes for Sound & Pitch: To
/// PointProcess (cc). An amplitude is the RMS under a Gaussian of a sixteenth
/// of a period around the pulse. See docs/VALIDATION.md.
fn point_process(samples: &[f64], sr: f64, f0: &pitch::F0Track) -> Vec<(Vec<f64>, Vec<f64>)> {
    let (ts, fs) = (&f0.times_s, &f0.f0_hz);
    let n = samples.len();
    let mut stretches = Vec::new();
    if ts.is_empty() || n < 3 {
        return stretches;
    }
    let mean = samples.iter().sum::<f64>() / n as f64;
    let samples: Vec<f64> = samples.iter().map(|x| x - mean).collect();
    // Normalised correlation of the windows of half-width h around a and b.
    let correlation = |a: usize, b: usize, h: usize| -> f64 {
        let (mut ab, mut aa, mut bb) = (0.0, 0.0, 0.0);
        for d in 0..=2 * h {
            let (x, y) = (samples[a + d - h], samples[b + d - h]);
            ab += x * y;
            aa += x * x;
            bb += y * y;
        }
        if aa > 0.0 && bb > 0.0 {
            ab / (aa * bb).sqrt()
        } else {
            0.0
        }
    };
    let amplitude = |at: f64, period: f64| -> f64 {
        let sigma = period / 16.0;
        let reach = (3.0 * sigma).floor() as i64;
        let (mut energy, mut weight) = (0.0, 0.0);
        for j in -reach..=reach {
            let x = at + j as f64;
            if x < 0.0 || x > (n - 1) as f64 {
                continue;
            }
            let v = interp::sinc_at(&samples, x);
            let w = (-0.5 * (j as f64 / sigma).powi(2)).exp();
            energy += w * v * v;
            weight += w;
        }
        if weight > 0.0 {
            (energy / weight).sqrt()
        } else {
            0.0
        }
    };

    for VoicedStretch { frames, start, end } in voiced_stretches(f0, sr, n) {
        let (first_frame, last_frame) = frames.into_inner();
        // Period in samples at sample position x, F0 linear between frames.
        let frames = &ts[first_frame..=last_frame];
        let period = |x: f64| -> f64 {
            let t = x / sr;
            let j = first_frame + frames.partition_point(|&u| u < t);
            let f = if j <= first_frame {
                fs[first_frame]
            } else if j > last_frame {
                fs[last_frame]
            } else {
                let w = (t - ts[j - 1]) / (ts[j] - ts[j - 1]);
                fs[j - 1] + w * (fs[j] - fs[j - 1])
            };
            sr / f
        };
        let mid = 0.5 * (start + end);
        let t0 = period(mid);
        if end - start < t0 {
            continue;
        }
        let lo = (mid - t0 / 2.0).max(0.0) as usize;
        let hi = ((mid + t0 / 2.0) as usize).min(n - 1);
        let Some(first) = (lo..=hi).max_by(|&i, &j| samples[i].abs().total_cmp(&samples[j].abs()))
        else {
            continue;
        };
        // Pulses found from the first one outwards, with their correlations.
        let search = |forward: bool| -> Vec<(f64, f64)> {
            let mut found = Vec::new();
            let mut prev = first as f64;
            loop {
                let t = period(prev);
                let h = (t / 2.0).round() as usize;
                let anchor = prev.round() as usize;
                let (lo, hi) = if forward {
                    (prev + 0.8 * t, prev + 1.2 * t)
                } else {
                    (prev - 1.2 * t, prev - 0.8 * t)
                };
                if hi < 0.0 {
                    break;
                }
                let (c_lo, c_hi) = (lo.ceil().max(0.0) as usize, hi.floor() as usize);
                if anchor < h || anchor + h >= n || c_lo < h + 1 || c_hi + h + 1 >= n || c_lo > c_hi
                {
                    break;
                }
                // Correlations past the search range fill the sinc kernel.
                let e_lo = c_lo.saturating_sub(interp::SINC_DEPTH + 1).max(h + 1);
                let e_hi = (c_hi + interp::SINC_DEPTH + 1).min(n - h - 2);
                let rs: Vec<f64> = (e_lo..=e_hi).map(|c| correlation(c, anchor, h)).collect();
                let best = (c_lo - e_lo..=c_hi - e_lo)
                    .max_by(|&a, &b| rs[a].total_cmp(&rs[b]))
                    .unwrap();
                // Near the ends of the signal, where the kernel would be cut
                // short, a parabola through three correlations.
                let (lag, r) = if best >= interp::SINC_DEPTH && best + interp::SINC_DEPTH < rs.len()
                {
                    interp::refine_extremum(&rs, best, -1.0)
                } else {
                    parabolic_peak(&rs, best)
                };
                // The lag runs from the rounded previous pulse, whose fraction
                // is kept.
                let at = prev + (e_lo as f64 + lag - anchor as f64);
                // An edited F0 can be higher than the sampling rate.
                if (at - prev).abs() < 0.5 {
                    break;
                }
                if (forward && at > end) || (!forward && at < start) {
                    if r > EDGE_PULSE_CORRELATION {
                        found.push((at, r));
                    }
                    break;
                }
                found.push((at, r));
                prev = at;
            }
            found
        };
        let mut pulses: Vec<(f64, f64)> = search(false).into_iter().rev().collect();
        pulses.push((first as f64, 1.0));
        pulses.extend(search(true));

        let mut train: Vec<f64> = Vec::new();
        let mut close = |train: &mut Vec<f64>| {
            if train.is_empty() {
                return;
            }
            let amps = (0..train.len())
                .map(|i| {
                    let span = if train.len() == 1 {
                        period(train[0])
                    } else {
                        let (a, b) = (i.saturating_sub(1), (i + 1).min(train.len() - 1));
                        (train[b] - train[a]) / (b - a) as f64
                    };
                    amplitude(train[i], span)
                })
                .collect();
            let times = train.iter().map(|x| x / sr).collect();
            stretches.push((times, amps));
            train.clear();
        };
        for (at, r) in pulses {
            if r < MIN_PULSE_CORRELATION {
                close(&mut train);
            } else {
                train.push(at);
            }
        }
        close(&mut train);
    }
    stretches
}

/// Position and value of the maximum of the parabola through `y[i - 1]`,
/// `y[i]` and `y[i + 1]`; `i` itself at the ends or when the three do not bend
/// down.
fn parabolic_peak(y: &[f64], i: usize) -> (f64, f64) {
    if i == 0 || i + 1 >= y.len() {
        return (i as f64, y[i]);
    }
    let (a, b, c) = (y[i - 1], y[i], y[i + 1]);
    let den = a - 2.0 * b + c;
    if den >= 0.0 {
        return (i as f64, b);
    }
    let s = (0.5 * (a - c) / den).clamp(-0.5, 0.5);
    (i as f64 + s, b - 0.25 * (a - c) * s)
}

/// Praat's default period floor and ceiling for jitter and shimmer.
const PERIOD_FLOOR_S: f64 = 1e-4;
const PERIOD_CEILING_S: f64 = 0.02;

fn in_period_range(p: f64) -> bool {
    (PERIOD_FLOOR_S..=PERIOD_CEILING_S).contains(&p)
}

/// Jitter (local): mean |T_i - T_{i-1}| over mean T_i within each voiced
/// stretch, on period pairs within the floor, the ceiling and the maximum
/// period factor.
fn jitter_local(stretches: &[&[f64]]) -> Option<f64> {
    let mut abs_diff_sum = 0.0;
    let mut pair_count = 0usize;
    let mut period_sum = 0.0;
    let mut period_count = 0usize;
    for times in stretches {
        let periods: Vec<f64> = times.windows(2).map(|w| w[1] - w[0]).collect();
        for w in periods.windows(2) {
            let (a, b) = (w[0], w[1]);
            if !in_period_range(a) || !in_period_range(b) {
                continue;
            }
            let ratio = (a / b).max(b / a);
            if ratio > MAX_PERIOD_FACTOR {
                continue;
            }
            abs_diff_sum += (b - a).abs();
            pair_count += 1;
        }
        for &p in periods.iter().filter(|&&p| in_period_range(p)) {
            period_sum += p;
            period_count += 1;
        }
    }
    if pair_count == 0 || period_count == 0 {
        return None;
    }
    let mean_abs_diff = abs_diff_sum / pair_count as f64;
    let mean_period = period_sum / period_count as f64;
    Some(mean_abs_diff / mean_period)
}

/// Shimmer (local): mean |A_i - A_{i-1}| over mean A_i. As in Praat, a pulse
/// has an amplitude when its two periods would count for jitter. Pairs must
/// lie within the maximum amplitude factor; the mean is over all amplitudes.
fn shimmer_local(stretches: &[(&[f64], &[f64])]) -> Option<f64> {
    let (mut abs_diff_sum, mut pair_count, mut amp_sum, mut amp_count) = (0.0, 0usize, 0.0, 0usize);
    for (times, amps) in stretches {
        let n = times.len();
        let measured = |i: usize| -> bool {
            if i == 0 || i + 1 >= n {
                return false;
            }
            let (a, b) = (times[i] - times[i - 1], times[i + 1] - times[i]);
            in_period_range(a) && in_period_range(b) && (a / b).max(b / a) <= MAX_PERIOD_FACTOR
        };
        for i in 0..n {
            if !measured(i) {
                continue;
            }
            amp_sum += amps[i];
            amp_count += 1;
            if i > 0 && measured(i - 1) {
                let (a, b) = (amps[i - 1], amps[i]);
                if a > 0.0 && b > 0.0 && (a / b).max(b / a) <= MAX_AMPLITUDE_FACTOR {
                    abs_diff_sum += (b - a).abs();
                    pair_count += 1;
                }
            }
        }
    }
    if pair_count == 0 || amp_count == 0 || amp_sum <= 0.0 {
        return None;
    }
    Some((abs_diff_sum / pair_count as f64) / (amp_sum / amp_count as f64))
}

/// Voice report of a sustained, voiced signal.
pub fn analyze(samples: &[f64], sample_rate: u32, params: &F0Params) -> VoiceReport {
    let f0 = pitch::track_f0(samples, sample_rate, params);
    analyze_with_track(samples, sample_rate, params, &f0)
}

/// As [`analyze`], over a given F0 track, such as one with manual corrections.
/// Its frame times are relative to `samples[0]`.
pub fn analyze_with_track(
    samples: &[f64],
    sample_rate: u32,
    params: &F0Params,
    f0: &pitch::F0Track,
) -> VoiceReport {
    let finite = crate::finite_samples(samples);
    let samples = &finite[..];
    let sr = sample_rate as f64;
    let stretches = point_process(samples, sr, f0);
    let times: Vec<&[f64]> = stretches.iter().map(|(t, _)| t.as_slice()).collect();
    let pulses: Vec<(&[f64], &[f64])> = stretches
        .iter()
        .map(|(t, a)| (t.as_slice(), a.as_slice()))
        .collect();
    let (median_f0_hz, mean_f0_hz, sd_f0_hz) = f0_summary(&f0.f0_hz);
    VoiceReport {
        mean_hnr_db: mean_hnr(samples, sr, params, f0),
        n_periods: times.iter().map(|t| t.len().saturating_sub(1)).sum(),
        jitter_local: jitter_local(&times),
        shimmer_local: shimmer_local(&pulses),
        median_f0_hz,
        mean_f0_hz,
        sd_f0_hz,
    }
}

/// The glottal-pulse times, in seconds, that [`analyze`] measures jitter and
/// shimmer on: one train per voiced stretch, in time order.
pub fn pulse_trains(samples: &[f64], sample_rate: u32, params: &F0Params) -> Vec<Vec<f64>> {
    let f0 = pitch::track_f0(samples, sample_rate, params);
    let finite = crate::finite_samples(samples);
    point_process(&finite, sample_rate as f64, &f0)
        .into_iter()
        .map(|(t, _)| t)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn jit(times: &[f64]) -> Option<f64> {
        jitter_local(&[times])
    }

    fn shim(times: &[f64], amps: &[f64]) -> Option<f64> {
        shimmer_local(&[(times, amps)])
    }

    fn single(mut stretches: Vec<(Vec<f64>, Vec<f64>)>) -> (Vec<f64>, Vec<f64>) {
        assert_eq!(stretches.len(), 1, "expected one voiced stretch");
        stretches.remove(0)
    }

    const SR: u32 = 44100;

    fn sine(freq: f64, amp: f64, dur_s: f64) -> Vec<f64> {
        (0..(SR as f64 * dur_s) as usize)
            .map(|i| amp * (2.0 * std::f64::consts::PI * freq * i as f64 / SR as f64).sin())
            .collect()
    }

    #[test]
    fn pure_tone_has_high_hnr_and_no_perturbation() {
        let r = analyze(&sine(150.0, 0.5, 0.7), SR, &Default::default());
        // Perfectly periodic.
        assert!(r.mean_hnr_db.unwrap() > 40.0, "hnr {:?}", r.mean_hnr_db);
        assert!(r.n_periods > 80, "periods {}", r.n_periods);
        assert!(r.jitter_local.unwrap() < 0.01, "jitter {:?}", r.jitter_local);
        assert!(r.shimmer_local.unwrap() < 0.02, "shimmer {:?}", r.shimmer_local);
        assert!((r.median_f0_hz.unwrap() - 150.0).abs() < 1.0);
        assert!((r.mean_f0_hz.unwrap() - 150.0).abs() < 1.0);
        assert!(r.sd_f0_hz.unwrap() < 1.0, "sd {:?}", r.sd_f0_hz);
    }

    #[test]
    fn f0_summary_math() {
        assert_eq!(f0_summary(&[]), (None, None, None));
        assert_eq!(f0_summary(&[0.0, 0.0]), (None, None, None));
        // Single voiced frame: median = mean, no SD.
        assert_eq!(f0_summary(&[0.0, 200.0]), (Some(200.0), Some(200.0), None));
        // Even count: median averages the middle pair; unvoiced skipped.
        let (med, mean, sd) = f0_summary(&[100.0, 0.0, 300.0, 200.0, 400.0]);
        assert_eq!(med, Some(250.0));
        assert_eq!(mean, Some(250.0));
        assert!((sd.unwrap() - 111.803398875).abs() < 1e-6);
    }

    #[test]
    fn additive_noise_lowers_hnr() {
        // LCG noise.
        let mut state = 0x1234_5678_9abc_def0u64;
        let mut s = sine(150.0, 0.5, 0.7);
        for v in &mut s {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            let n = (state >> 11) as f64 / (1u64 << 53) as f64 * 2.0 - 1.0;
            *v += 0.15 * n;
        }
        let hnr = analyze(&s, SR, &Default::default()).mean_hnr_db.unwrap();
        // About 10 dB expected.
        assert!(hnr > 3.0 && hnr < 25.0, "hnr {hnr}");
    }

    #[test]
    fn amplitude_modulation_raises_shimmer() {
        // 6% amplitude modulation.
        let f0 = 150.0;
        let s: Vec<f64> = (0..(SR as f64 * 0.7) as usize)
            .map(|i| {
                let t = i as f64 / SR as f64;
                let am = 1.0 + 0.06 * (2.0 * std::f64::consts::PI * f0 * t).sin().signum()
                    * (i as f64 * 0.7).fract();
                0.5 * am * (2.0 * std::f64::consts::PI * f0 * t).sin()
            })
            .collect();
        let clean = analyze(&sine(f0, 0.5, 0.7), SR, &Default::default())
            .shimmer_local
            .unwrap();
        let wobbly = analyze(&s, SR, &Default::default()).shimmer_local.unwrap();
        assert!(wobbly > clean, "wobbly {wobbly} vs clean {clean}");
    }

    #[test]
    fn an_f0_above_the_sampling_rate_ends_the_pulse_search() {
        let params = F0Params::default();
        let s: Vec<f64> = (0..8000)
            .map(|i| (146.77 * i as f64 / 8000.0).fract() - 0.5)
            .collect();
        let mut track = pitch::track_f0(&s, 8000, &params);
        for k in 0..track.f0_hz.len() {
            let normal = std::mem::replace(&mut track.f0_hz[k], 54000.0);
            assert!(analyze_with_track(&s, 8000, &params, &track).n_periods < 150, "frame {k}");
            track.f0_hz[k] = normal;
        }
    }

    #[test]
    fn given_track_drives_pulses_and_f0_summary() {
        let s = sine(150.0, 0.5, 1.0);
        let params = F0Params::default();
        let mut f0 = pitch::track_f0(&s, SR, &params);
        assert_eq!(
            analyze_with_track(&s, SR, &params, &f0),
            analyze(&s, SR, &params)
        );
        let whole = analyze(&s, SR, &params);
        // Unvoicing the second half halves the pulses.
        let half = f0.times_s.len() / 2;
        f0.f0_hz[half..].fill(0.0);
        let r = analyze_with_track(&s, SR, &params, &f0);
        let ratio = r.n_periods as f64 / whole.n_periods as f64;
        assert!(
            (0.4..0.6).contains(&ratio),
            "periods {} of {}",
            r.n_periods,
            whole.n_periods
        );
        // An octave error left in the track shows in the F0 summary.
        f0.f0_hz[half..].fill(75.0);
        let r = analyze_with_track(&s, SR, &params, &f0);
        assert!(r.median_f0_hz.unwrap() < 150.0 && r.sd_f0_hz.unwrap() > 30.0);
    }

    #[test]
    fn silence_reports_nothing() {
        let r = analyze(&vec![0.0; SR as usize / 2], SR, &Default::default());
        assert_eq!(r.mean_hnr_db, None);
        assert_eq!(r.jitter_local, None);
        assert_eq!(r.shimmer_local, None);
    }

    fn times_from(periods: &[f64]) -> Vec<f64> {
        let mut t = vec![0.0];
        for p in periods {
            t.push(t.last().unwrap() + p);
        }
        t
    }

    #[test]
    fn jitter_local_is_mean_period_difference_over_mean_period() {
        let t = times_from(&[0.010, 0.011, 0.010, 0.011, 0.010]);
        let want = 0.001 / (0.052 / 5.0);
        assert!((jit(&t).unwrap() - want).abs() < 1e-9);
        let steady = times_from(&[0.005; 6]);
        assert!(jit(&steady).unwrap().abs() < 1e-12);
    }

    #[test]
    fn jitter_skips_pairs_beyond_the_period_factor() {
        // Pairs (10, 20) and (20, 10.5) ms differ by more than 1.3x. The
        // others differ by 0.5 ms; the mean period is 10.17 to 12.2 ms.
        let t = times_from(&[0.010, 0.0105, 0.010, 0.020, 0.0105]);
        let j = jit(&t).unwrap();
        assert!(
            (0.0005 / 0.0122 - 1e-9..=0.0005 / 0.0101667 + 1e-9).contains(&j),
            "{j}"
        );
        // Every pair skipped: nothing to report.
        assert_eq!(jit(&times_from(&[0.01, 0.02, 0.01])), None);
        assert_eq!(jit(&[0.0, 0.01]), None);
        assert_eq!(jit(&[]), None);
    }

    #[test]
    fn jitter_needs_one_usable_period_pair() {
        let j = jit(&times_from(&[0.010, 0.0105])).unwrap();
        assert!((j - 0.0005 / 0.01025).abs() < 1e-9, "{j}");
        // 30 ms is past the longest period; Praat gives 0.04918.
        let j = jit(&times_from(&[0.010, 0.0105, 0.030, 0.010])).unwrap();
        assert!((j - 0.0005 / (0.0305 / 3.0)).abs() < 1e-9, "{j}");
        assert_eq!(jit(&times_from(&[0.010])), None);
    }

    #[test]
    fn shimmer_local_is_mean_amplitude_difference_over_mean_amplitude() {
        // Pulses 1 to 3 lie between two periods and carry amplitudes: two
        // 0.2 steps over a mean of (0.8 + 1.0 + 0.8) / 3.
        let t = times_from(&[0.01; 4]);
        let a = [1.0, 0.8, 1.0, 0.8, 1.0];
        assert!((shim(&t, &a).unwrap() - 0.2 / (2.6 / 3.0)).abs() < 1e-12);
        assert!(shim(&t, &[0.5; 5]).unwrap().abs() < 1e-12);
        assert_eq!(shim(&t[..2], &a[..2]), None);
        // All-zero amplitudes have no relative perturbation.
        assert_eq!(shim(&t, &[0.0; 5]), None);
    }

    #[test]
    fn shimmer_measures_only_pulses_between_comparable_periods() {
        // Pulses 3 and 4 sit next to the 20 ms period and carry no amplitude:
        // one 0.1 step over a mean of (0.9 + 1.0 + 0.8) / 3.
        let t = times_from(&[0.01, 0.01, 0.01, 0.02, 0.01, 0.01]);
        let s = shim(&t, &[1.0, 0.9, 1.0, 0.5, 1.0, 0.8, 0.9]).unwrap();
        assert!((s - 0.1 / 0.9).abs() < 1e-12, "{s}");
    }

    #[test]
    fn shimmer_leaves_out_amplitude_ratios_above_the_factor() {
        // The steps into and out of 1.8 exceed 1.6 and are left out; the 1.8
        // still counts toward the mean.
        let t = times_from(&[0.01; 6]);
        let s = shim(&t, &[1.0, 1.0, 1.8, 1.0, 1.0, 1.1, 1.0]).unwrap();
        assert!((s - 0.05 / 1.18).abs() < 1e-12, "{s}");
    }

    fn noise(seed: u64, n: usize) -> Vec<f64> {
        let mut state = seed;
        (0..n)
            .map(|_| {
                state = state
                    .wrapping_mul(6364136223846793005)
                    .wrapping_add(1442695040888963407);
                (state >> 11) as f64 / (1u64 << 53) as f64 * 2.0 - 1.0
            })
            .collect()
    }

    /// Sine of amplitude 0.5 plus uniform noise at the given SNR (dB).
    fn noisy_sine(f0: f64, snr_db: f64, sr: f64, n: usize, seed: u64) -> Vec<f64> {
        let a = (3.0 * 0.125 / 10f64.powf(snr_db / 10.0)).sqrt();
        noise(seed, n)
            .iter()
            .enumerate()
            .map(|(i, v)| 0.5 * (2.0 * std::f64::consts::PI * f0 * i as f64 / sr).sin() + a * v)
            .collect()
    }

    #[test]
    fn periodicity_follows_its_definition_and_stays_within_one() {
        // Growing amplitude, where the quotient of autocorrelations passes 1.
        let x: Vec<f64> = noise(4, 300)
            .iter()
            .enumerate()
            .map(|(i, v)| (i as f64 / 60.0).exp() * ((i as f64 / 5.0).sin() + 0.1 * v))
            .collect();
        let w: Vec<f64> = noise(5, 300).iter().map(|v| 0.5 + 0.5 * v).collect();
        let r = Periodicity::new().at_lags(&x, &w);
        for t in 0..290 {
            let (mut num, mut den) = (0.0, 0.0);
            for j in 0..x.len() - t {
                let ww = w[j] * w[j + t];
                num += 2.0 * ww * x[j] * x[j + t];
                den += ww * (x[j] * x[j] + x[j + t] * x[j + t]);
            }
            assert!((r[t] - num / den).abs() < 1e-9, "lag {t}: {}", r[t]);
            assert!(r[t].abs() <= 1.0 + 1e-12, "lag {t}: {}", r[t]);
        }
    }

    /// Harmonicity of `x` under a Hann window over all of it.
    fn harmonicity(x: &[f64], period: f64) -> Option<f64> {
        let win: Vec<f64> = (0..x.len())
            .map(|i| {
                0.5 - 0.5 * (2.0 * std::f64::consts::PI * i as f64 / (x.len() - 1) as f64).cos()
            })
            .collect();
        frame_harmonicity(&mut Periodicity::new(), x, &win, period)
    }

    #[test]
    fn harmonicity_peak_is_interpolated_between_lags() {
        // Lag 26 is 0.37 samples off the peak and loses 3.9e-3 of correlation,
        // four times the noise share at 30 dB.
        let sr = 16000.0;
        let frame = noisy_sine(sr / 26.37, 30.0, sr, 4096, 3);
        let r = harmonicity(&frame, 26.37).unwrap();
        let hnr = 10.0 * (r / (1.0 - r)).log10();
        assert!((hnr - 30.0).abs() < 1.5, "{hnr}");
    }

    #[test]
    fn harmonicity_needs_energy_and_three_periods() {
        assert_eq!(harmonicity(&vec![0.0; 2048], 80.0), None);
        assert_eq!(harmonicity(&vec![0.3; 2048], 80.0), None);
        let tone = noisy_sine(200.0, 200.0, 16000.0, 1280, 1);
        let r = harmonicity(&tone, 80.0).unwrap();
        assert!(r > 0.9999 && r <= 0.999999, "{r}");
        assert!(harmonicity(&tone[..240], 80.0).is_some());
        assert_eq!(harmonicity(&tone[..239], 80.0), None);
        // A period below two samples is not one.
        assert_eq!(harmonicity(&tone, 1.0), None);
    }

    #[test]
    fn mean_hnr_averages_frame_values_in_db() {
        // 0.5 s at 20 dB and 1.5 s at 5 dB: the frames average 8.75 dB. One
        // frame over the whole signal would read 6.2 dB.
        let sr = 16000.0;
        let mut s = noisy_sine(150.0, 20.0, sr, 8000, 21);
        s.extend(noisy_sine(150.0, 5.0, sr, 24000, 22));
        let p = F0Params::default();
        let f0 = pitch::F0Track {
            times_s: (0..200).map(|k| 0.005 + 0.01 * k as f64).collect(),
            f0_hz: vec![150.0; 200],
        };
        let hnr = mean_hnr(&s, sr, &p, &f0).unwrap();
        assert!((hnr - 8.6).abs() < 0.8, "{hnr}");
        assert_eq!(mean_hnr(&[], sr, &p, &f0), None);
        assert_eq!(mean_hnr(&[0.5], sr, &p, &f0), None);
    }

    #[test]
    fn pulses_start_where_the_track_becomes_voiced() {
        // The voiced interval starts at 0.095 * 44100 = 4189.5. The impulse at
        // 4100 is the one pulse kept past that edge.
        let n = SR as usize / 2;
        let mut s = vec![0.0; n];
        let positions: Vec<usize> = (100..n).step_by(200).collect();
        for &p in &positions {
            s[p] = 0.8;
        }
        let frames = n / 441 + 1;
        let f0 = pitch::F0Track {
            times_s: (0..frames).map(|k| k as f64 * 0.01).collect(),
            f0_hz: (0..frames)
                .map(|k| if k < 10 { 0.0 } else { SR as f64 / 200.0 })
                .collect(),
        };
        let (times, amps) = single(point_process(&s, SR as f64, &f0));
        let expected: Vec<f64> = positions
            .iter()
            .filter(|&&p| p >= 4100)
            .map(|&p| p as f64 / SR as f64)
            .collect();
        assert_eq!(times.len(), expected.len());
        for (a, b) in times.iter().zip(&expected) {
            assert!((a - b).abs() < 1e-12);
        }
        assert!(amps.iter().all(|&a| a == amps[0]), "{amps:?}");
    }

    #[test]
    fn pulse_periods_are_interpolated_between_samples() {
        // Gaussian pulses at p + d, SD 3 samples. The parabola through three
        // correlations is biased by up to 0.0027 samples.
        let offsets = [0.0, 0.3, -0.2, 0.45, -0.4, 0.1, -0.05, 0.25];
        let mut s = vec![0.0; 200 * offsets.len() + 250];
        let mut want = Vec::new();
        for (k, d) in offsets.iter().enumerate() {
            let c = (200 + 200 * k) as f64 + d;
            for (x, v) in s.iter_mut().enumerate() {
                *v += (-(x as f64 - c).powi(2) / 18.0).exp();
            }
            want.push(c);
        }
        let frames = s.len() / 441 + 2;
        let f0 = pitch::F0Track {
            times_s: (0..frames).map(|k| k as f64 * 0.01).collect(),
            f0_hz: vec![SR as f64 / 200.0; frames],
        };
        let (times, amps) = single(point_process(&s, SR as f64, &f0));
        assert_eq!(times.len(), want.len());
        for (a, b) in times.windows(2).zip(want.windows(2)) {
            let (got, truth) = ((a[1] - a[0]) * SR as f64, b[1] - b[0]);
            assert!((got - truth).abs() < 0.01, "{got} vs {truth}");
        }
        // The amplitude window is sampled at each pulse's own offset.
        let mean = amps.iter().sum::<f64>() / amps.len() as f64;
        assert!(
            amps.iter().all(|&a| (a / mean - 1.0).abs() < 1e-3),
            "{amps:?}"
        );
    }

    #[test]
    fn pulses_resume_after_an_unvoiced_gap() {
        // Voiced, 30 ms unvoiced at 0.40-0.42 s, voiced again: pulses before
        // 0.395 s give 86 periods, those after 0.425 s give 125.
        let n = SR as usize;
        let mut s = vec![0.0; n];
        for p in (100..n - 100).step_by(200) {
            s[p] = 0.8;
        }
        let frames = n / 441 + 1;
        let mut f0_hz = vec![SR as f64 / 200.0; frames];
        f0_hz[40..43].fill(0.0);
        let f0 = pitch::F0Track {
            times_s: (0..frames).map(|k| k as f64 * 0.01).collect(),
            f0_hz,
        };
        let r = analyze_with_track(&s, SR, &F0Params::default(), &f0);
        assert!(r.n_periods >= 86 + 125, "{} periods", r.n_periods);
    }
}
