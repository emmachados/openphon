//! F0 tracking with YIN (de Cheveigné & Kawahara, JASA 2002).
//!
//! Clean-room implementation from the published paper. [`track_f0`] chooses a
//! path through the candidates of all frames, with transition costs after
//! Boersma (1993). [`track_f0_per_frame`] applies YIN's absolute threshold to
//! each frame alone.
//!
//! The difference function adds YIN's form over the start of the frame and its
//! mirror over the end, which centres the compared samples on the frame time
//! at every lag. By FFT, `d(tau) = E1 + E2(tau) - 2 r(tau)`, with the energies
//! of the windows compared and their correlation `r`.

use crate::interp;
use rustfft::num_complex::Complex;
use rustfft::{Fft, FftPlanner};
use std::cell::OnceCell;
use std::sync::Arc;

#[derive(Debug, Clone, Copy)]
pub struct F0Params {
    /// Hop between frames in seconds.
    pub time_step_s: f64,
    pub f0_min_hz: f64,
    pub f0_max_hz: f64,
    /// CMNDF absolute threshold (paper suggests ~0.1).
    pub threshold: f64,
    /// Cost of the unvoiced candidate, in CMNDF units.
    pub unvoiced_cost: f64,
    /// Fraction of the recording's absolute peak about its mean below which a
    /// frame is probably silent. 0 disables the level term.
    pub silence_threshold: f64,
}

impl Default for F0Params {
    fn default() -> Self {
        F0Params {
            time_step_s: 0.01,
            f0_min_hz: 75.0,
            f0_max_hz: 600.0,
            threshold: 0.1,
            unvoiced_cost: DEFAULT_UNVOICED_COST,
            silence_threshold: DEFAULT_SILENCE_THRESHOLD,
        }
    }
}

#[derive(Debug)]
pub struct F0Track {
    /// Frame centre times, seconds.
    pub times_s: Vec<f64>,
    /// F0 in Hz; 0.0 marks an unvoiced frame.
    pub f0_hz: Vec<f64>,
}

/// Direct O(tau_max^2) form, the reference for the FFT path.
#[cfg(test)]
fn difference_naive(frame: &[f64], w: usize) -> Vec<f64> {
    let n = frame.len();
    let mut d = vec![0.0f64; n - w + 1];
    for (tau, out) in d.iter_mut().enumerate().skip(1) {
        for j in 0..w {
            let fwd = frame[j] - frame[j + tau];
            let bwd = frame[n - 1 - j] - frame[n - 1 - j - tau];
            *out += fwd * fwd + bwd * bwd;
        }
    }
    d
}

/// Reusable FFT plan and buffers for the per-frame difference function.
struct DiffScratch {
    n: usize,
    fft: Arc<dyn Fft<f64>>,
    ifft: Arc<dyn Fft<f64>>,
    a: Vec<Complex<f64>>,
    b: Vec<Complex<f64>>,
    c: Vec<Complex<f64>>,
    prefix_sq: Vec<f64>,
}

impl DiffScratch {
    fn new(frame_n: usize) -> Self {
        // j + tau < frame_n, so N >= frame_n avoids circular wrap.
        let n = frame_n.next_power_of_two();
        let mut planner = FftPlanner::new();
        DiffScratch {
            n,
            fft: planner.plan_fft_forward(n),
            ifft: planner.plan_fft_inverse(n),
            a: vec![Complex::default(); n],
            b: vec![Complex::default(); n],
            c: vec![Complex::default(); n],
            prefix_sq: vec![0.0; frame_n + 1],
        }
    }

    /// `d(tau)` for `tau in 0..=frame.len() - w`: YIN's difference over the
    /// first `w` samples plus its mirror over the last `w`.
    fn difference(&mut self, frame: &[f64], w: usize) -> Vec<f64> {
        let len = frame.len();
        let lag_hi = len - w;
        self.prefix_sq[0] = 0.0;
        for (j, &x) in frame.iter().enumerate() {
            self.prefix_sq[j + 1] = self.prefix_sq[j] + x * x;
        }
        let ps = &self.prefix_sq;
        let e1 = ps[w] + ps[len] - ps[len - w];

        // r(tau) = sum_{j < w} x[j] x[j + tau]
        //        + sum_{j >= len - w} x[j] x[j - tau]
        for i in 0..self.n {
            let x = frame.get(i).copied().unwrap_or(0.0);
            self.a[i] = Complex::new(x, 0.0);
            self.b[i] = Complex::new(if i < w { x } else { 0.0 }, 0.0);
            self.c[i] = Complex::new(if i >= len - w { x } else { 0.0 }, 0.0);
        }
        self.fft.process(&mut self.a);
        self.fft.process(&mut self.b);
        self.fft.process(&mut self.c);
        for i in 0..self.n {
            let a = self.a[i];
            self.a[i] = a * self.b[i].conj() + self.c[i] * a.conj();
        }
        self.ifft.process(&mut self.a);

        let scale = 1.0 / self.n as f64;
        // Bound on the rounding error, which grows with log2(n) and the
        // energy. Smaller values are zero, as in a constant frame.
        let dust = 16.0 * (self.n as f64).log2() * f64::EPSILON * ps[len];
        let mut d = vec![0.0f64; lag_hi + 1];
        for (tau, out) in d.iter_mut().enumerate().skip(1) {
            let e2 = ps[tau + w] - ps[tau] + ps[len - tau] - ps[len - w - tau];
            let r = self.a[tau].re * scale;
            let v = e1 + e2 - 2.0 * r;
            *out = if v > dust { v } else { 0.0 };
        }
        d
    }
}

/// Cumulative mean normalized difference (CMNDF).
fn cmndf_from_difference(d: &[f64]) -> Vec<f64> {
    let tau_max = d.len() - 1;
    let mut out = vec![1.0f64; tau_max + 1];
    let mut running = 0.0f64;
    for tau in 1..=tau_max {
        running += d[tau];
        // Digital silence has running == 0 and keeps 1.0, fully aperiodic.
        if running > 0.0 {
            out[tau] = d[tau] * tau as f64 / running;
        }
    }
    out
}

/// Parabolic interpolation of the minimum around integer lag `tau`.
fn refine_lag(dp: &[f64], tau: usize) -> f64 {
    if tau == 0 || tau + 1 >= dp.len() {
        return tau as f64;
    }
    let (a, b, c) = (dp[tau - 1], dp[tau], dp[tau + 1]);
    let denom = a - 2.0 * b + c;
    if denom.abs() < 1e-12 {
        return tau as f64;
    }
    let shift = 0.5 * (a - c) / denom;
    tau as f64 + shift.clamp(-1.0, 1.0)
}

/// Lags computed beyond the pitch floor. Odd, to centre the frame on a sample.
const LAG_MARGIN: usize = interp::SINC_DEPTH + 1;

/// Lag and depth of the CMNDF minimum next to integer lag `tau`, by sinc
/// interpolation. At whole lags, a period between two samples looks shallower
/// than a multiple of it that falls on a sample.
fn refine_minimum(dp: &[f64], tau: usize) -> (f64, f64) {
    // Lag 0, fixed at 1, stays out of the kernel.
    let (x, depth) = interp::refine_extremum(&dp[1..], tau - 1, 1.0);
    (x + 1.0, depth.min(dp[tau]))
}

/// F0 by YIN's absolute threshold, frame by frame. The app uses [`track_f0`].
pub fn track_f0_per_frame(samples: &[f64], sample_rate: u32, params: &F0Params) -> F0Track {
    let finite = crate::finite_samples(samples);
    let samples = &finite[..];
    let sr = sample_rate as f64;
    let tau_max = (sr / params.f0_min_hz).ceil() as usize;
    let tau_min = ((sr / params.f0_max_hz).floor() as usize).max(2);
    // Lags past the floor give a minimum at tau_max a right neighbour and the
    // interpolation its full kernel.
    let frame_n = 2 * tau_max + LAG_MARGIN;
    let hop = ((params.time_step_s * sr).round() as usize).max(1);

    let mut times_s = Vec::new();
    let mut f0_hz = Vec::new();
    let mut scratch = DiffScratch::new(frame_n);
    let mut start = 0usize;
    while start + frame_n <= samples.len() {
        let frame = &samples[start..start + frame_n];
        let dp = cmndf_from_difference(&scratch.difference(frame, tau_max));

        // First lag below threshold, then descend while still decreasing.
        let mut best: Option<usize> = None;
        let mut tau = tau_min;
        while tau <= tau_max {
            if dp[tau] < params.threshold {
                while tau + 1 <= tau_max && dp[tau + 1] < dp[tau] {
                    tau += 1;
                }
                best = Some(tau);
                break;
            }
            tau += 1;
        }
        let f0 = match best {
            Some(tau) => sr / refine_lag(&dp, tau),
            None => 0.0,
        };
        times_s.push((start + frame_n / 2) as f64 / sr);
        f0_hz.push(if f0 >= params.f0_min_hz && f0 <= params.f0_max_hz {
            f0
        } else {
            0.0
        });
        start += hop;
    }
    F0Track { times_s, f0_hz }
}

/// Voiced candidates per frame. An onset transient can leave the true one
/// fifth cheapest.
const MAX_CANDIDATES: usize = 8;
/// Fewest minima refined by interpolation. A wider search range refines one
/// per period it holds, because every multiple of the period is as deep.
const MIN_REFINED: usize = 8;
/// One cent, as a frequency ratio.
const EDGE_TOLERANCE: f64 = 1.000_577_789_506_554_9;
/// Per-octave bias toward shorter lags, in CMNDF units; breaks ties against
/// subharmonics.
const OCTAVE_COST: f64 = 0.01;
/// Cost per octave jumped between consecutive voiced frames, at a 10 ms step.
const OCTAVE_JUMP_COST: f64 = 0.35;
/// Cost of a voiced <-> unvoiced flip, at a 10 ms step.
const VOICED_UNVOICED_COST: f64 = 0.14;
/// Default cost of the unvoiced candidate, in CMNDF units, set for agreement
/// with Praat on the calibration subset (docs/VALIDATION.md).
pub const DEFAULT_UNVOICED_COST: f64 = 0.475;

/// Default silence threshold, as a fraction of the recording's absolute peak
/// below the pitch ceiling (Boersma 1993, eq. 23). Chosen on speech with
/// laryngograph references.
pub const DEFAULT_SILENCE_THRESHOLD: f64 = 0.04;

/// Reduction of the unvoiced cost for a frame with this local peak (Boersma
/// 1993, eq. 23, with cost = 1 - strength):
/// `max(0, 2 - (local / global) / (s / (1 + v)))`, `v = 1 - unvoiced_cost`.
fn silence_discount(local_peak: f64, global_peak: f64, params: &F0Params) -> f64 {
    if params.silence_threshold <= 0.0 || global_peak <= 0.0 {
        return 0.0;
    }
    let v = 1.0 - params.unvoiced_cost;
    let ratio = local_peak / global_peak;
    (2.0 - ratio / (params.silence_threshold / (1.0 + v))).max(0.0)
}

/// A frame's local peak for the level term: the signal less its mean over one
/// floor period either side, weighted by a Hann window of about three floor
/// periods, maximised over half a floor period either side. Fitted to the
/// output of Praat 6.1.38.
struct LocalPeak {
    mean_half: usize,
    /// Window weight at each offset from the centre, over the peak span.
    weights: Vec<f64>,
}

impl LocalPeak {
    fn new(sr: f64, f0_min_hz: f64) -> Self {
        let period = (sr / f0_min_hz).floor() as usize;
        let window_n = 2 * ((3.0 * sr / f0_min_hz).floor() as usize / 2).saturating_sub(1);
        let weights = (0..=period / 2 + 1)
            .map(|d| {
                0.5 + 0.5 * (2.0 * std::f64::consts::PI * d as f64 / (window_n + 1) as f64).cos()
            })
            .collect();
        LocalPeak {
            mean_half: period,
            weights,
        }
    }

    fn of(&self, frame: &[f64]) -> f64 {
        let c = frame.len() / 2;
        let last = frame.len() - 1;
        let (a, b) = (
            c.saturating_sub(self.mean_half),
            (c + self.mean_half).min(last),
        );
        let mean = frame[a..=b].iter().sum::<f64>() / (b - a + 1) as f64;
        let half = self.weights.len() - 1;
        (c.saturating_sub(half)..=(c + half).min(last)).fold(0.0f64, |m, i| {
            m.max(((frame[i] - mean) * self.weights[i.abs_diff(c)]).abs())
        })
    }
}

/// The recording about its mean below `cutoff_hz`: a fourth-order Butterworth
/// low-pass, run forwards and backwards for zero delay.
fn below(samples: &[f64], sr: f64, cutoff_hz: f64) -> Vec<f64> {
    let mean = samples.iter().sum::<f64>() / samples.len().max(1) as f64;
    let mut y: Vec<f64> = samples.iter().map(|x| x - mean).collect();
    if cutoff_hz >= 0.45 * sr {
        return y;
    }
    let k = (std::f64::consts::PI * cutoff_hz / sr).tan();
    // Pole pairs at 22.5 and 67.5 degrees: 1 / Q = 2 cos.
    let section = |angle: f64| {
        let damping = 2.0 * angle.cos() * k;
        let norm = 1.0 / (1.0 + damping + k * k);
        let a1 = 2.0 * (k * k - 1.0) * norm;
        (k * k * norm, a1, (1.0 - damping + k * k) * norm)
    };
    let (b, a1, a2) = section(std::f64::consts::PI / 8.0);
    let (c, d1, d2) = section(3.0 * std::f64::consts::PI / 8.0);
    for _ in 0..2 {
        let (mut s1, mut s2, mut t1, mut t2) = (0.0, 0.0, 0.0, 0.0);
        for v in &mut y {
            let x = b * *v;
            let mid = x + s1;
            s1 = 2.0 * x - a1 * mid + s2;
            s2 = x - a2 * mid;
            let z = c * mid;
            let out = z + t1;
            t1 = 2.0 * z - d1 * out + t2;
            t2 = z - d2 * out;
            *v = out;
        }
        y.reverse();
    }
    y
}

/// The recording's absolute peak about its mean.
fn peak_about_mean(samples: &[f64]) -> f64 {
    let mean = samples.iter().sum::<f64>() / samples.len().max(1) as f64;
    samples.iter().fold(0.0f64, |m, x| m.max((x - mean).abs()))
}

/// One frame's pitch hypothesis: `f0 == 0.0` is the unvoiced candidate.
#[derive(Clone, Copy)]
struct Candidate {
    f0: f64,
    cost: f64,
}

/// Local minima of the CMNDF in the search range, refined and biased, cheapest
/// first; the unvoiced candidate is last.
fn frame_candidates(
    dp: &[f64],
    tau_min: usize,
    tau_max: usize,
    sr: f64,
    params: &F0Params,
    unvoiced_cost: f64,
) -> Vec<Candidate> {
    // Ranked with the octave bias: in a periodic frame every subharmonic dip
    // is as deep as the true one and could crowd it out of the list.
    let cost = |depth: f64, lag: f64| depth + OCTAVE_COST * (params.f0_min_hz * lag / sr).log2();
    let mut minima: Vec<(usize, f64)> = (tau_min..=tau_max)
        .filter(|&tau| dp[tau] < dp[tau - 1] && dp[tau] <= dp[tau + 1])
        .map(|tau| (tau, cost(dp[tau], tau as f64)))
        .collect();
    minima.sort_by(|a, b| a.1.total_cmp(&b.1));
    minima.truncate(MIN_REFINED.max((params.f0_max_hz / params.f0_min_hz).ceil() as usize));
    let mut out: Vec<Candidate> = Vec::new();
    for (tau, _) in minima {
        let (lag, depth) = refine_minimum(dp, tau);
        // Interpolation can put an F0 at a range edge a few tenths of a cent
        // outside it.
        let f0 = sr / lag;
        if f0 < params.f0_min_hz / EDGE_TOLERANCE || f0 > params.f0_max_hz * EDGE_TOLERANCE {
            continue;
        }
        out.push(Candidate {
            f0: f0.clamp(params.f0_min_hz, params.f0_max_hz),
            cost: cost(depth.max(0.0), lag),
        });
    }
    out.sort_by(|a, b| a.cost.total_cmp(&b.cost));
    out.truncate(MAX_CANDIDATES);
    out.push(Candidate {
        f0: 0.0,
        cost: unvoiced_cost,
    });
    out
}

/// A pitch track with the voiced candidates the path was chosen from.
#[derive(Debug)]
pub struct F0Candidates {
    pub times_s: Vec<f64>,
    /// Selected path; 0.0 marks an unvoiced frame.
    pub f0_hz: Vec<f64>,
    /// Voiced candidates per frame, cheapest first, at most
    /// [`MAX_VOICED_CANDIDATES`] and always including the selected value.
    pub candidates_hz: Vec<Vec<f64>>,
}

/// Upper bound on [`F0Candidates::candidates_hz`] per frame.
pub const MAX_VOICED_CANDIDATES: usize = 4;

/// YIN with dynamic-programming path selection over per-frame candidates.
pub fn track_f0(samples: &[f64], sample_rate: u32, params: &F0Params) -> F0Track {
    let c = track_f0_candidates(samples, sample_rate, params);
    F0Track {
        times_s: c.times_s,
        f0_hz: c.f0_hz,
    }
}

/// [`track_f0`], also returning each frame's voiced candidates.
pub fn track_f0_candidates(samples: &[f64], sample_rate: u32, params: &F0Params) -> F0Candidates {
    let finite = crate::finite_samples(samples);
    let samples = &finite[..];
    let sr = sample_rate as f64;
    let tau_max = (sr / params.f0_min_hz).ceil() as usize;
    let tau_min = ((sr / params.f0_max_hz).floor() as usize).max(2);
    // Lags past the floor give a minimum at tau_max a right neighbour and the
    // interpolation its full kernel.
    let frame_n = 2 * tau_max + LAG_MARGIN;
    let hop = ((params.time_step_s * sr).round() as usize).max(1);

    // Levels first, to free the filtered copy before the slow part.
    let (levels, global_peak) = {
        let low = below(samples, sr, params.f0_max_hz);
        let local_peak = LocalPeak::new(sr, params.f0_min_hz);
        let levels: Vec<f64> = low
            .windows(frame_n)
            .step_by(hop)
            .map(|frame| local_peak.of(frame))
            .collect();
        (levels, peak_about_mean(&low))
    };
    let mut times_s = Vec::new();
    let mut frames: Vec<Vec<Candidate>> = Vec::new();
    let mut entry = Vec::new();
    let mut scratch = DiffScratch::new(frame_n);
    let mut start = 0usize;
    while start + frame_n <= samples.len() {
        let frame = &samples[start..start + frame_n];
        let dp = cmndf_from_difference(&scratch.difference(frame, tau_max));
        let level = levels[times_s.len()];
        let unvoiced = params.unvoiced_cost - silence_discount(level, global_peak, params);
        times_s.push((start + frame_n / 2) as f64 / sr);
        let candidates = frame_candidates(&dp, tau_min, tau_max, sr, params, unvoiced);
        entry.push(match candidates[0].f0 {
            f0 if f0 > 0.0 => entry_shift(frame, tau_max, (sr / f0).round() as usize),
            _ => 0.0,
        });
        frames.push(candidates);
        start += hop;
    }
    let mut f0_hz = select_path(&frames, &entry, params);
    raise_halved_frames(samples, sr, &times_s, &frames, &mut f0_hz);
    let candidates_hz = frames
        .iter()
        .zip(&f0_hz)
        .map(|(f, &chosen)| {
            let mut v: Vec<f64> = f.iter().filter(|c| c.f0 > 0.0).map(|c| c.f0).collect();
            v.truncate(MAX_VOICED_CANDIDATES);
            if chosen > 0.0 && !v.contains(&chosen) {
                v[MAX_VOICED_CANDIDATES - 1] = chosen;
            }
            v
        })
        .collect();
    F0Candidates {
        times_s,
        f0_hz,
        candidates_hz,
    }
}

/// Extra cost of becoming voiced: the mean of the two windows' squared
/// differences over their own energies, less the ratio of the sums. A loud
/// later window makes the frame before an onset look periodic.
fn entry_shift(frame: &[f64], w: usize, lag: usize) -> f64 {
    let pair = |start: usize| {
        let (a, b) = (&frame[start..start + w], &frame[start + lag..start + lag + w]);
        let (mut d, mut sum, mut e) = ([0.0f64; 8], [0.0f64; 8], [0.0f64; 8]);
        let mut add = |k: usize, x: f64, y: f64| {
            d[k] += (x - y) * (x - y);
            sum[k] += x + y;
            e[k] += x * x + y * y;
        };
        let (ca, cb) = (a.chunks_exact(8), b.chunks_exact(8));
        for (&x, &y) in ca.remainder().iter().zip(cb.remainder()) {
            add(0, x, y);
        }
        for (x, y) in ca.zip(cb) {
            for k in 0..8 {
                add(k, x[k], y[k]);
            }
        }
        let total = sum.iter().sum::<f64>();
        (d.iter().sum::<f64>(), e.iter().sum::<f64>() - total * total / (2 * w) as f64)
    };
    // A silent window counts as aperiodic.
    let ratio = |d: f64, e: f64| if e > 0.0 { d / e } else { 1.0 };
    let ((d1, e1), (d2, e2)) = (pair(0), pair(frame.len() - w - lag));
    0.5 * (ratio(d1, e1) + ratio(d2, e2)) - ratio(d1 + d2, e1 + e2)
}

/// Viterbi over the per-frame candidates; returns the chosen F0 per frame.
/// `entry` is added to the cost of becoming voiced at each frame.
fn select_path(frames: &[Vec<Candidate>], entry: &[f64], params: &F0Params) -> Vec<f64> {
    if frames.is_empty() {
        return Vec::new();
    }

    // Costs are calibrated for a 10 ms step; a longer step lowers them.
    let step_scale = 0.01 / params.time_step_s.max(1e-6);
    let transition = |a: &Candidate, b: &Candidate, entry: f64| -> f64 {
        let cost = match (a.f0 > 0.0, b.f0 > 0.0) {
            (true, true) => OCTAVE_JUMP_COST * (b.f0 / a.f0).log2().abs(),
            (false, false) => 0.0,
            (true, false) => VOICED_UNVOICED_COST,
            (false, true) => (VOICED_UNVOICED_COST + entry).max(0.0),
        };
        cost * step_scale
    };

    let mut cum: Vec<f64> = frames[0].iter().map(|c| c.cost).collect();
    let mut back: Vec<Vec<usize>> = Vec::with_capacity(frames.len());
    back.push(vec![0; frames[0].len()]);
    for i in 1..frames.len() {
        let (prev, cur) = (&frames[i - 1], &frames[i]);
        let mut next_cum = vec![f64::MAX; cur.len()];
        let mut next_back = vec![0usize; cur.len()];
        for (k, cand) in cur.iter().enumerate() {
            for (j, p) in prev.iter().enumerate() {
                let c = cum[j] + transition(p, cand, entry[i]);
                if c < next_cum[k] {
                    next_cum[k] = c;
                    next_back[k] = j;
                }
            }
            next_cum[k] += cand.cost;
        }
        cum = next_cum;
        back.push(next_back);
    }

    let mut idx = (0..cum.len())
        .min_by(|&a, &b| cum[a].total_cmp(&cum[b]))
        .unwrap_or(0);
    let mut f0_hz = vec![0.0f64; frames.len()];
    for i in (0..frames.len()).rev() {
        f0_hz[i] = frames[i][idx].f0;
        idx = back[i][idx];
    }
    f0_hz
}

/// Highest odd-minus-even harmonic level of a frame that repeats at half its
/// period: a factor of ten in energy (Titze 1995).
const HALF_PERIOD_LEVEL_DB: f64 = -10.0;
/// Largest drop in correlation from the period to half of it in such a frame.
const HALF_PERIOD_MARGIN: f64 = 0.10;

/// Moves a voiced frame at f to its candidate within 10 % of 2f when the
/// signal repeats at half the period T = 1/f: the odd harmonics lie
/// [`HALF_PERIOD_LEVEL_DB`] or lower against the even ones, and the
/// correlation over T/2 is within [`HALF_PERIOD_MARGIN`] of that over T.
fn raise_halved_frames(
    samples: &[f64],
    sr: f64,
    times_s: &[f64],
    frames: &[Vec<Candidate>],
    f0_hz: &mut [f64],
) {
    let mut levels = HarmonicLevels::new(samples, sr);
    for ((f0, frame), &t) in f0_hz.iter_mut().zip(frames).zip(times_s) {
        let f = *f0;
        if f <= 0.0 {
            continue;
        }
        let off = |c: &Candidate| (c.f0 / (2.0 * f) - 1.0).abs();
        let Some(up) = frame
            .iter()
            .filter(|c| c.f0 > 0.0 && off(c) < 0.1)
            .min_by(|a, b| off(a).total_cmp(&off(b)))
        else {
            continue;
        };
        // The correlations cost less than the spectrum.
        if repeats_at_half(samples, sr, t, f)
            && levels
                .odd_minus_even(t, f)
                .is_some_and(|d| d <= HALF_PERIOD_LEVEL_DB)
        {
            *f0 = up.f0;
        }
    }
}

/// Mean level of the odd harmonics of f less that of the even ones, D(f), in
/// dB, over at most 16 harmonics below 0.45 sr. A harmonic's level is the
/// spectral maximum within f / 4 of it, in a Hann window of 8 / f s.
struct HarmonicLevels<'a> {
    samples: &'a [f64],
    sr: f64,
    /// Samples in the 25 ms frames of the loudness check.
    w25: usize,
    /// RMS of the loudest 25 ms frame on a 5 ms grid.
    loudest: OnceCell<f64>,
    planner: FftPlanner<f64>,
}

impl<'a> HarmonicLevels<'a> {
    fn new(samples: &'a [f64], sr: f64) -> Self {
        HarmonicLevels {
            samples,
            sr,
            w25: (0.025 * sr).round() as usize,
            loudest: OnceCell::new(),
            planner: FftPlanner::new(),
        }
    }

    fn rms(&self, start: usize) -> f64 {
        let e = self.samples[start..start + self.w25]
            .iter()
            .map(|x| x * x)
            .sum::<f64>()
            / self.w25 as f64;
        e.sqrt()
    }

    /// Whether the 25 ms frame centred at `t` is within 35 dB of the
    /// loudest.
    fn loud_enough(&self, t: f64) -> bool {
        let n = self.samples.len();
        let Some(start) = start_inside((t * self.sr).round(), self.w25, n) else {
            return false;
        };
        let loudest = *self.loudest.get_or_init(|| {
            let hop = ((0.005 * self.sr).round() as usize).max(1);
            let last = n.saturating_sub(self.w25).max(1);
            let peak = (0..last)
                .step_by(hop)
                .filter(|i| i + self.w25 <= n)
                .fold(0.0f64, |m, i| m.max(self.rms(i)));
            if peak > 0.0 { peak } else { 1.0 }
        });
        20.0 * (self.rms(start) / loudest + 1e-12).log10() >= -35.0
    }

    /// D(f) at time `t`; None with fewer than four harmonics, in a signal
    /// shorter than the window, or more than 35 dB below the loudest frame.
    fn odd_minus_even(&mut self, t: f64, f: f64) -> Option<f64> {
        let harmonics = ((0.45 * self.sr / f).floor() as usize).min(16);
        if harmonics < 4 || !self.loud_enough(t) {
            return None;
        }
        let n = ((8.0 / f).clamp(0.04, 0.15) * self.sr).round() as usize;
        let start = start_inside((t * self.sr).round(), n, self.samples.len())?;
        let seg = &self.samples[start..start + n];
        let nfft = (8 * n).next_power_of_two();
        let mean = seg.iter().sum::<f64>() / n as f64;
        let mut buf = vec![Complex::new(0.0, 0.0); nfft];
        for (j, &x) in seg.iter().enumerate() {
            let w = 0.5 - 0.5 * (2.0 * std::f64::consts::PI * j as f64 / (n - 1) as f64).cos();
            buf[j] = Complex::new((x - mean) * w, 0.0);
        }
        self.planner.plan_fft_forward(nfft).process(&mut buf);
        let df = self.sr / nfft as f64;
        let (mut odd, mut n_odd, mut even, mut n_even) = (0.0, 0usize, 0.0, 0usize);
        for k in 1..=harmonics {
            let lo = (((k as f64 - 0.25) * f) / df).ceil() as usize;
            let hi = (((k as f64 + 0.25) * f) / df).floor() as usize;
            let m = buf
                .get(lo..=hi.min(nfft / 2))
                .map_or(0.0, |band| band.iter().fold(0.0f64, |m, c| m.max(c.norm())));
            let level = 20.0 * (m + 1e-12).log10();
            if k % 2 == 1 {
                odd += level;
                n_odd += 1;
            } else {
                even += level;
                n_even += 1;
            }
        }
        Some(odd / n_odd as f64 - even / n_even as f64)
    }
}

/// Start of the window of `w` samples centred at sample `c`, moved inside a
/// signal of `n`; None if it is longer than the signal.
fn start_inside(c: f64, w: usize, n: usize) -> Option<usize> {
    if w < 2 || w > n {
        return None;
    }
    Some(((c - (w / 2) as f64).max(0.0) as usize).min(n - w))
}

/// Normalised correlation, means removed, of the two windows of `w` samples
/// centred `lag_s / 2` before and after `t`; None when either leaves the
/// signal.
fn window_correlation(x: &[f64], sr: f64, t: f64, lag_s: f64, w: usize) -> Option<f64> {
    let c = t * sr;
    let a0 = (c - lag_s * sr / 2.0 - w as f64 / 2.0).round();
    let b0 = (c + lag_s * sr / 2.0 - w as f64 / 2.0).round();
    if w < 2 || a0 < 0.0 || b0 < 0.0 || a0 as usize + w > x.len() || b0 as usize + w > x.len() {
        return None;
    }
    let (a, b) = (&x[a0 as usize..][..w], &x[b0 as usize..][..w]);
    let (ma, mb) = (
        a.iter().sum::<f64>() / w as f64,
        b.iter().sum::<f64>() / w as f64,
    );
    let (mut ab, mut aa, mut bb) = (0.0, 0.0, 0.0);
    for (u, v) in a.iter().zip(b) {
        let (u, v) = (u - ma, v - mb);
        ab += u * v;
        aa += u * u;
        bb += v * v;
    }
    let den = (aa * bb).sqrt();
    (den > 0.0).then(|| ab / den)
}

/// The largest window correlation over whole-sample lags within 5 % of
/// `period_s`, at the vertex of a parabola through the best lag and its
/// neighbours.
fn best_correlation(x: &[f64], sr: f64, t: f64, period_s: f64, w: usize) -> Option<f64> {
    let lo = (0.95 * period_s * sr).floor() as i64;
    let hi = (1.05 * period_s * sr).ceil() as i64;
    let r: Vec<Option<f64>> = (lo..=hi)
        .map(|k| window_correlation(x, sr, t, k as f64 / sr, w))
        .collect();
    let mut best: Option<(usize, f64)> = None;
    for (j, v) in r.iter().enumerate().filter_map(|(j, v)| v.map(|v| (j, v))) {
        if best.is_none_or(|(_, b)| v > b) {
            best = Some((j, v));
        }
    }
    let (j, peak) = best?;
    let neighbours = (
        j.checked_sub(1).and_then(|i| r[i]),
        r.get(j + 1).copied().flatten(),
    );
    if let (Some(a), Some(c)) = neighbours {
        let den = a - 2.0 * peak + c;
        if den < 0.0 {
            let shift = 0.5 * (a - c) / den;
            return Some(peak - 0.25 * (a - c) * shift);
        }
    }
    Some(peak)
}

/// Whether the waveform repeats over T/2 within [`HALF_PERIOD_MARGIN`] of how
/// well it repeats over T = 1/f, in windows of 2T; false in a shorter signal.
fn repeats_at_half(x: &[f64], sr: f64, t: f64, f: f64) -> bool {
    let w = (2.0 * sr / f).round() as usize;
    // Half the span of two windows at the longest lag, and a sample.
    let reach = (w as f64 / 2.0 + 0.525 * sr / f + 2.0) / sr;
    let end = x.len() as f64 / sr - reach;
    if end < reach {
        return false;
    }
    let t = t.clamp(reach, end);
    match (
        best_correlation(x, sr, t, 1.0 / f, w),
        best_correlation(x, sr, t, 0.5 / f, w),
    ) {
        (Some(whole), Some(half)) => half >= whole - HALF_PERIOD_MARGIN,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(freq: f64, amp: f64, sr: f64, dur_s: f64) -> Vec<f64> {
        (0..(sr * dur_s) as usize)
            .map(|i| amp * (2.0 * std::f64::consts::PI * freq * i as f64 / sr).sin())
            .collect()
    }

    fn sawtooth(freq: f64, amp: f64, sr: f64, dur_s: f64) -> Vec<f64> {
        (0..(sr * dur_s) as usize)
            .map(|i| {
                let phase = (freq * i as f64 / sr).fract();
                amp * (2.0 * phase - 1.0)
            })
            .collect()
    }

    fn voiced(track: &F0Track) -> Vec<f64> {
        track.f0_hz.iter().copied().filter(|&f| f > 0.0).collect()
    }

    #[test]
    fn sine_220_is_tracked_within_half_hz() {
        let t = track_f0(&sine(220.0, 0.5, 44100.0, 1.0), 44100, &Default::default());
        let v = voiced(&t);
        assert!(v.len() as f64 / t.f0_hz.len() as f64 > 0.95);
        for f in &v {
            assert!((f - 220.0).abs() < 0.5, "got {f}");
        }
    }

    #[test]
    fn sawtooth_110_is_tracked() {
        let t = track_f0(
            &sawtooth(110.0, 0.5, 44100.0, 1.0),
            44100,
            &Default::default(),
        );
        let v = voiced(&t);
        assert!(v.len() as f64 / t.f0_hz.len() as f64 > 0.95);
        for f in &v {
            assert!((f - 110.0).abs() < 1.0, "got {f}");
        }
    }

    #[test]
    fn low_pitch_edge_of_range() {
        let t = track_f0(&sine(80.0, 0.5, 44100.0, 1.0), 44100, &Default::default());
        let v = voiced(&t);
        assert!(!v.is_empty());
        for f in &v {
            assert!((f - 80.0).abs() < 1.0, "got {f}");
        }
    }

    #[test]
    fn white_noise_is_mostly_unvoiced() {
        // LCG noise.
        let mut state = 0x12345678u64;
        let noise: Vec<f64> = (0..44100)
            .map(|_| {
                state = state
                    .wrapping_mul(6364136223846793005)
                    .wrapping_add(1442695040888963407);
                (state >> 33) as f64 / (1u64 << 31) as f64 - 1.0
            })
            .collect();
        let t = track_f0(&noise, 44100, &Default::default());
        let voiced_ratio = voiced(&t).len() as f64 / t.f0_hz.len() as f64;
        assert!(voiced_ratio < 0.2, "voiced ratio {voiced_ratio}");
    }

    #[test]
    fn silence_is_unvoiced() {
        let t = track_f0(&vec![0.0; 44100], 44100, &Default::default());
        assert!(t.f0_hz.iter().all(|&f| f == 0.0));
    }

    #[test]
    fn pitch_step_is_followed() {
        let mut s = sine(150.0, 0.5, 44100.0, 0.5);
        s.extend(sine(300.0, 0.5, 44100.0, 0.5));
        let t = track_f0(&s, 44100, &Default::default());
        // Away from the discontinuity.
        for (i, &time) in t.times_s.iter().enumerate() {
            let f = t.f0_hz[i];
            if time > 0.1 && time < 0.4 {
                assert!((f - 150.0).abs() < 1.0, "at {time}: {f}");
            }
            if time > 0.6 && time < 0.9 {
                assert!((f - 300.0).abs() < 1.0, "at {time}: {f}");
            }
        }
    }

    #[test]
    fn fft_difference_matches_naive() {
        // Harmonics and noise.
        let sr = 44100.0;
        let mut state = 0xdeadbeefu64;
        let frame: Vec<f64> = (0..1176)
            .map(|i| {
                state = state
                    .wrapping_mul(6364136223846793005)
                    .wrapping_add(1442695040888963407);
                let noise = (state >> 33) as f64 / (1u64 << 31) as f64 - 1.0;
                0.6 * (2.0 * std::f64::consts::PI * 173.0 * i as f64 / sr).sin() + 0.05 * noise
            })
            .collect();
        let tau_max = frame.len() / 2;
        let naive = difference_naive(&frame, tau_max);
        let fft = DiffScratch::new(frame.len()).difference(&frame, tau_max);
        for tau in 1..=tau_max {
            let tol = 1e-9 * naive[tau].max(1.0);
            assert!(
                (naive[tau] - fft[tau]).abs() < tol,
                "tau {tau}: naive {} vs fft {}",
                naive[tau],
                fft[tau]
            );
        }
    }

    /// Pulse train; `jitter` perturbs each period length.
    fn pulse_train(freq: f64, sr: f64, dur_s: f64, jitter: f64) -> Vec<f64> {
        let n = (sr * dur_s) as usize;
        let mut x = vec![0.0f64; n];
        let mut state = 0x2545f4914f6cdd1du64;
        let mut phase = 0.0f64;
        let mut factor = 1.0f64;
        for (i, s) in x.iter_mut().enumerate() {
            let _ = i;
            phase += freq * factor / sr;
            if phase >= 1.0 {
                phase -= 1.0;
                *s = 1.0;
                state = state
                    .wrapping_mul(6364136223846793005)
                    .wrapping_add(1442695040888963407);
                let u = (state >> 33) as f64 / (1u64 << 31) as f64 - 1.0;
                factor = (1.0 + jitter * u).max(0.5);
            }
        }
        x
    }

    #[test]
    fn per_frame_rule_remains_available() {
        let t = track_f0_per_frame(&sine(220.0, 0.5, 44100.0, 1.0), 44100, &Default::default());
        let v = voiced(&t);
        assert!(v.len() as f64 / t.f0_hz.len() as f64 > 0.95);
        for f in &v {
            assert!((f - 220.0).abs() < 0.5, "got {f}");
        }
    }

    #[test]
    fn periodic_pulses_do_not_octave_drop() {
        // Every multiple of the period dips as deep as the period itself.
        let t = track_f0(
            &pulse_train(450.0, 44100.0, 1.0, 0.0),
            44100,
            &Default::default(),
        );
        let v = voiced(&t);
        assert!(v.len() as f64 / t.f0_hz.len() as f64 > 0.9);
        for f in &v {
            assert!((f - 450.0).abs() < 5.0, "got {f}");
        }
    }

    #[test]
    fn path_selection_beats_per_frame_on_jittered_pulses() {
        // 2% jitter near the pitch floor, where the per-frame rule drops
        // frames.
        let x = pulse_train(80.0, 44100.0, 1.5, 0.02);
        let params = F0Params::default();
        let dp = track_f0(&x, 44100, &params);
        let pf = track_f0_per_frame(&x, 44100, &params);
        let dp_voiced = voiced(&dp).len();
        let pf_voiced = voiced(&pf).len();
        assert!(
            dp_voiced >= pf_voiced,
            "path {dp_voiced} < per-frame {pf_voiced}"
        );
        assert!(
            dp_voiced as f64 / dp.f0_hz.len() as f64 > 0.8,
            "voiced only {dp_voiced}/{}",
            dp.f0_hz.len()
        );
        for f in voiced(&dp) {
            assert!((f - 80.0).abs() < 8.0, "gross error: {f}");
        }
    }

    #[test]
    fn candidates_include_the_selected_value() {
        let x = pulse_train(150.0, 44100.0, 0.5, 0.0);
        let c = track_f0_candidates(&x, 44100, &Default::default());
        let t = track_f0(&x, 44100, &Default::default());
        assert_eq!(c.f0_hz, t.f0_hz);
        for (f, cands) in c.f0_hz.iter().zip(&c.candidates_hz) {
            assert!(cands.len() <= MAX_VOICED_CANDIDATES);
            if *f > 0.0 {
                assert!(cands.contains(f));
            }
        }
        // A pulse train offers its subharmonic as an alternative.
        assert!(c.candidates_hz.iter().any(|cs| cs.iter().any(|&f| (f - 75.0).abs() < 2.0)));
    }

    #[test]
    fn silence_threshold_unvoices_faint_periodic_frames() {
        // The same tone 40 dB down is below the silence threshold.
        let mut x = sine(200.0, 0.5, 44100.0, 1.0);
        x.extend(sine(200.0, 0.005, 44100.0, 1.0));
        let on = track_f0(&x, 44100, &Default::default());
        let off = track_f0(
            &x,
            44100,
            &F0Params {
                silence_threshold: 0.0,
                ..Default::default()
            },
        );
        let faint = |t: &F0Track| {
            t.times_s
                .iter()
                .zip(&t.f0_hz)
                .filter(|(time, f)| **time > 1.1 && **time < 1.9 && **f > 0.0)
                .count()
        };
        assert_eq!(faint(&on), 0);
        assert!(faint(&off) > 50);
    }

    #[test]
    fn respects_search_range() {
        // 50 Hz is below f0_min: unvoiced, without octave folding.
        let t = track_f0(&sine(50.0, 0.5, 44100.0, 1.0), 44100, &Default::default());
        for &f in &t.f0_hz {
            assert!(f == 0.0 || (f - 100.0).abs() < 2.0, "got {f}");
        }
    }

    #[test]
    fn cmndf_matches_the_paper_definition() {
        // d'(tau) = d(tau) tau / sum_{j=1..tau} d(j), d'(0) = 1.
        let out = cmndf_from_difference(&[0.0, 2.0, 4.0, 2.0]);
        assert_eq!(out[0], 1.0);
        assert!((out[1] - 1.0).abs() < 1e-15);
        assert!((out[2] - 8.0 / 6.0).abs() < 1e-15);
        assert!((out[3] - 0.75).abs() < 1e-15);
        // No energy yet: 1.0.
        assert_eq!(
            cmndf_from_difference(&[0.0, 0.0, 3.0, 1.0]),
            vec![1.0, 1.0, 2.0, 0.75]
        );
    }

    #[test]
    fn refine_lag_finds_the_vertex_of_a_parabola() {
        let dp: Vec<f64> = (0..11).map(|x| (x as f64 - 5.3).powi(2) + 0.1).collect();
        assert!((refine_lag(&dp, 5) - 5.3).abs() < 1e-12);
        assert!((refine_lag(&dp, 6) - 5.3).abs() < 1e-12);
        let dp: Vec<f64> = (0..11).map(|x| 2.0 * (x as f64 - 7.8).powi(2)).collect();
        assert!((refine_lag(&dp, 8) - 7.8).abs() < 1e-12);
        // No neighbours, or no curvature: the integer lag.
        assert_eq!(refine_lag(&dp, 0), 0.0);
        assert_eq!(refine_lag(&dp, 10), 10.0);
        assert_eq!(refine_lag(&[0.5, 0.5, 0.5], 1), 1.0);
        // A vertex more than one lag away is clamped to one lag.
        assert_eq!(refine_lag(&[3.0, 1.0, 0.0], 1), 2.0);
        assert_eq!(refine_lag(&[0.0, 1.0, 3.0], 1), 0.0);
    }

    #[test]
    fn silence_discount_follows_boersma_eq_23() {
        // max(0, 2 - (local/global) / (s / (1 + v))), v = 1 - unvoiced_cost.
        // s = 0.03, v = 0.525.
        let p = F0Params {
            silence_threshold: 0.03,
            ..Default::default()
        };
        let d = |local: f64, global: f64, p: &F0Params| silence_discount(local, global, p);
        assert!((d(0.01, 1.0, &p) - (2.0 - 0.01 * 1.525 / 0.03)).abs() < 1e-12);
        assert!((d(0.2, 10.0, &p) - (2.0 - 0.02 * 1.525 / 0.03)).abs() < 1e-12);
        assert_eq!(d(0.0, 1.0, &p), 2.0);
        assert_eq!(d(0.05, 1.0, &p), 0.0);
        assert_eq!(d(0.5, 0.5, &p), 0.0);
        let p2 = F0Params {
            unvoiced_cost: 0.3,
            silence_threshold: 0.1,
            ..Default::default()
        };
        assert!((d(0.05, 1.0, &p2) - (2.0 - 0.05 * 1.7 / 0.1)).abs() < 1e-12);
        let off = F0Params {
            silence_threshold: 0.0,
            ..Default::default()
        };
        assert_eq!(d(0.0, 1.0, &off), 0.0);
        assert_eq!(d(0.0, 0.0, &p), 0.0);
    }

    fn candidate_params() -> F0Params {
        F0Params {
            f0_min_hz: 100.0,
            f0_max_hz: 500.0,
            ..Default::default()
        }
    }

    /// Voiced candidates as (integer lag, cost), each within 0.1 of its lag.
    fn lags_and_costs(c: &[Candidate], sr: f64) -> Vec<(usize, f64)> {
        c.iter()
            .filter(|c| c.f0 > 0.0)
            .map(|c| {
                let lag = sr / c.f0;
                assert!((lag - lag.round()).abs() < 0.1, "lag {lag}");
                (lag.round() as usize, c.cost)
            })
            .collect()
    }

    #[test]
    fn candidates_are_local_minima_ranked_by_octave_biased_cost() {
        // At 1000 Hz, lag 10 is the 100 Hz floor. Minima at lags 3, 7 and 10;
        // lag 11 lies past the floor.
        let mut dp = [
            1.0, 1.0, 0.9, 0.5, 0.9, 0.85, 0.8, 0.3, 0.8, 0.95, 0.2, 0.95,
        ];
        let c = frame_candidates(&dp, 2, 10, 1000.0, &candidate_params(), 0.6);
        let want = [
            (10, 0.2),
            (7, 0.3 + 0.01 * 0.7f64.log2()),
            (3, 0.5 + 0.01 * 0.3f64.log2()),
        ];
        let got = lags_and_costs(&c, 1000.0);
        assert_eq!(got.len(), want.len(), "{got:?}");
        for ((lag, cost), (wl, wc)) in got.iter().zip(want) {
            assert!(*lag == wl && (cost - wc).abs() < 0.005, "{got:?}");
        }
        let last = c.last().unwrap();
        assert!(last.f0 == 0.0 && last.cost == 0.6);
        // A CMNDF still falling past the floor has no minimum at the floor.
        dp[11] = 0.1;
        let c = frame_candidates(&dp, 2, 10, 1000.0, &candidate_params(), 0.6);
        let lags: Vec<usize> = lags_and_costs(&c, 1000.0).iter().map(|l| l.0).collect();
        assert_eq!(lags, [7, 3]);
    }

    #[test]
    fn candidates_respect_the_search_range_inclusively() {
        // Lag 2 is 500 Hz: kept at a 500 Hz ceiling, dropped at 300. Up to a
        // cent above the ceiling counts as the ceiling.
        let dp = [1.0, 0.9, 0.1, 0.9, 0.2, 0.9, 1.0, 1.0];
        let all = frame_candidates(&dp, 2, 6, 1000.0, &candidate_params(), 0.5);
        let est = all[0].f0;
        assert!((est / 500.0).log2().abs() * 1200.0 < 5.0, "{est}");
        let ceiling = |hz: f64| F0Params {
            f0_max_hz: hz,
            ..candidate_params()
        };
        let near = est / EDGE_TOLERANCE.sqrt();
        let c = frame_candidates(&dp, 2, 6, 1000.0, &ceiling(near), 0.5);
        assert_eq!(c[0].f0, near);
        let below = ceiling(est / EDGE_TOLERANCE.powi(2));
        let c = frame_candidates(&dp, 2, 6, 1000.0, &below, 0.5);
        assert_eq!(lags_and_costs(&c, 1000.0)[0].0, 4);
        let c = frame_candidates(&dp, 2, 6, 1000.0, &ceiling(300.0), 0.5);
        let lags: Vec<usize> = lags_and_costs(&c, 1000.0).iter().map(|l| l.0).collect();
        assert_eq!(lags, [4]);
        assert_eq!(c.last().unwrap().f0, 0.0);
    }

    #[test]
    fn flat_bottomed_dip_yields_one_candidate() {
        let dp = [1.0, 1.0, 0.9, 0.4, 0.4, 0.9, 1.0];
        let c = frame_candidates(&dp, 2, 6, 1000.0, &candidate_params(), 0.5);
        assert_eq!(c.iter().filter(|c| c.f0 > 0.0).count(), 1);
    }

    #[test]
    fn shortlist_keeps_the_cheapest_and_the_unvoiced_last() {
        // Eleven equal-depth minima: the octave bias ranks shorter lags first.
        let mut dp = vec![1.0; 36];
        for lag in (3..=33).step_by(3) {
            dp[lag] = 0.2;
        }
        let p = F0Params {
            f0_min_hz: 30.0,
            f0_max_hz: 500.0,
            ..Default::default()
        };
        let c = frame_candidates(&dp, 2, 34, 1000.0, &p, 0.7);
        let lags: Vec<usize> = lags_and_costs(&c, 1000.0).iter().map(|l| l.0).collect();
        let want: Vec<usize> = (1..=MAX_CANDIDATES).map(|k| 3 * k).collect();
        assert_eq!(lags, want);
        assert_eq!(c.len(), MAX_CANDIDATES + 1);
        let last = c.last().unwrap();
        assert!(last.f0 == 0.0 && last.cost == 0.7);
    }

    fn cand(f0: f64, cost: f64) -> Candidate {
        Candidate { f0, cost }
    }

    fn step(s: f64) -> F0Params {
        F0Params {
            time_step_s: s,
            ..Default::default()
        }
    }

    /// The path with nothing added to the cost of becoming voiced.
    fn select_path(frames: &[Vec<Candidate>], params: &F0Params) -> Vec<f64> {
        super::select_path(frames, &vec![0.0; frames.len()], params)
    }

    #[test]
    fn becoming_voiced_costs_the_flip_plus_the_shift() {
        let frames = vec![
            vec![cand(100.0, 0.9), cand(0.0, 0.0)],
            vec![cand(100.0, 0.3), cand(0.0, 0.475)],
            vec![cand(100.0, 0.0), cand(0.0, 0.475)],
        ];
        let at = |e: f64| super::select_path(&frames, &[0.0, e, 0.0], &step(0.01));
        assert_eq!(at(0.0), vec![0.0, 100.0, 100.0]);
        assert_eq!(at(0.17), vec![0.0, 100.0, 100.0]);
        // 0.3 + 0.18 costs more than one more unvoiced frame.
        assert_eq!(at(0.18), vec![0.0, 0.0, 100.0]);
    }

    #[test]
    fn entry_shift_weighs_the_two_windows_alike() {
        // Noise, then a tone twenty times louder, over 2 * 80 + 1 samples.
        let mut seed = 1u64;
        let mut noise = || {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (seed >> 33) as f64 / (1u64 << 30) as f64 - 1.0
        };
        let tone = |i: usize| (2.0 * std::f64::consts::PI * i as f64 / 40.0).sin();
        let onset: Vec<f64> = (0..161)
            .map(|i| if i < 80 { 0.05 * noise() } else { tone(i) })
            .collect();
        assert!((entry_shift(&onset, 60, 40) - 0.336).abs() < 0.001);
        // Even windows and a periodic frame leave the cost as it is.
        let steady: Vec<f64> = (0..161).map(tone).collect();
        assert!(entry_shift(&steady, 60, 40).abs() < 1e-12);
        assert_eq!(entry_shift(&[0.0; 161], 60, 40), 0.0);
    }

    #[test]
    fn path_pays_octave_jumps_scaled_by_the_time_step() {
        // 100 -> 200 Hz costs 0.2 + 0.35 * (0.01 / step); staying costs 0.4.
        let frames = vec![
            vec![cand(100.0, 0.2), cand(0.0, 0.475)],
            vec![cand(200.0, 0.0), cand(100.0, 0.2), cand(0.0, 0.475)],
        ];
        assert_eq!(select_path(&frames, &step(0.01)), vec![100.0, 100.0]);
        assert_eq!(select_path(&frames, &step(0.02)), vec![100.0, 200.0]);
    }

    #[test]
    fn unvoiced_frames_are_free_and_flips_cost() {
        // Three cheap voiced frames (0.27 in all) against free unvoiced ones.
        let frames = vec![vec![cand(100.0, 0.09), cand(0.0, 0.0)]; 3];
        assert_eq!(select_path(&frames, &step(0.01)), vec![0.0; 3]);
        // A flip (0.14, halved at a 20 ms step) beats a 0.2 voiced frame.
        let frames = vec![
            vec![cand(100.0, 0.0), cand(0.0, 0.475)],
            vec![cand(100.0, 0.2), cand(0.0, 0.0)],
        ];
        assert_eq!(select_path(&frames, &step(0.02)), vec![100.0, 0.0]);
        // At 10 ms the flip costs 0.14 + 0 against staying at 0.2.
        assert_eq!(select_path(&frames, &step(0.01)), vec![100.0, 0.0]);
        let costly = vec![
            vec![cand(100.0, 0.0), cand(0.0, 0.475)],
            vec![cand(100.0, 0.1), cand(0.0, 0.0)],
        ];
        assert_eq!(select_path(&costly, &step(0.01)), vec![100.0, 100.0]);
        assert!(select_path(&[], &step(0.01)).is_empty());
    }

    #[test]
    fn level_band_response_and_delay() {
        let sr = 16000.0;
        let mid = |x: &[f64]| x[4000..12000].iter().fold(0.0f64, |m, v| m.max(v.abs()));
        assert!((mid(&below(&sine(150.0, 0.5, sr, 1.0), sr, 600.0)) - 0.5).abs() < 0.002);
        // Two passes: 6 dB down at the corner.
        assert!((mid(&below(&sine(600.0, 0.5, sr, 1.0), sr, 600.0)) - 0.25).abs() < 0.002);
        assert!(mid(&below(&sine(3000.0, 0.5, sr, 1.0), sr, 600.0)) < 1e-4);
        let mut x = vec![0.0; 2001];
        x[1000] = 1.0;
        let y = below(&x, sr, 600.0);
        let top = (0..y.len()).max_by(|&a, &b| y[a].total_cmp(&y[b])).unwrap();
        assert_eq!(top, 1000);
    }

    #[test]
    fn local_peak_is_hann_weighted_about_the_local_mean() {
        // sr 1000, floor 100 Hz: mean over 10 samples either side of the
        // centre, peak over 6, Hann window of 2 * (30 / 2 - 1) = 28 samples.
        let level = LocalPeak::new(1000.0, 100.0);
        let w = |d: f64| 0.5 + 0.5 * (2.0 * std::f64::consts::PI * d / 29.0).cos();
        let mut frame = vec![0.0; 41];
        frame[20 + 4] = 1.0;
        let mean = 1.0 / 21.0;
        assert!((level.of(&frame) - (1.0 - mean) * w(4.0)).abs() < 1e-12);
        // Outside the peak span a spike only shifts the mean.
        frame[20 + 4] = 0.0;
        frame[20 + 8] = 1.0;
        assert!((level.of(&frame) - mean).abs() < 1e-12);
        frame[20 + 8] = 0.0;
        frame[20 + 12] = 1.0;
        assert_eq!(level.of(&frame), 0.0);
        assert!((peak_about_mean(&[1.0, 3.0]) - 1.0).abs() < 1e-12);
    }

    #[test]
    fn quiet_frame_beside_a_louder_stretch_is_not_voiced() {
        // A 200 Hz tone decaying at 1 dB/ms after 0.3 s. A whole-frame peak
        // would come from the louder first samples.
        let sr = 16000.0;
        let x: Vec<f64> = (0..9600)
            .map(|i| {
                let t = i as f64 / sr;
                let db = if t < 0.3 { 0.0 } else { -1000.0 * (t - 0.3) };
                0.9 * 10f64.powf(db / 20.0) * (2.0 * std::f64::consts::PI * 200.0 * t).sin()
            })
            .collect();
        let p = F0Params::default();
        let t = track_f0(&x, 16000, &p);
        let no_level = track_f0(
            &x,
            16000,
            &F0Params {
                silence_threshold: 0.0,
                ..p
            },
        );
        let half_frame = (sr / p.f0_min_hz).ceil() as usize + LAG_MARGIN / 2;
        let global = peak_about_mean(&x);
        let level = LocalPeak::new(sr, p.f0_min_hz);
        let quiet: Vec<usize> = (0..t.times_s.len())
            .filter(|&i| {
                let c = (t.times_s[i] * sr).round() as usize;
                let frame = &x[c - half_frame..=c + half_frame];
                let whole = frame.iter().fold(0.0f64, |m, v| m.max(v.abs()));
                silence_discount(whole, global, &p) == 0.0
                    && silence_discount(level.of(frame), global, &p) > 0.0
                    && no_level.f0_hz[i] > 0.0
            })
            .collect();
        assert!(!quiet.is_empty());
        for i in quiet {
            assert_eq!(t.f0_hz[i], 0.0, "voiced at {} s", t.times_s[i]);
        }
    }

    /// Harmonics 1 to 20 of `f`, the even ones at unit amplitude and the odd
    /// ones `odd_db` below: period 1 / (2f), with a weak component at f.
    fn doubled(f: f64, odd_db: f64, sr: f64, dur_s: f64) -> Vec<f64> {
        let g = 10f64.powf(odd_db / 20.0);
        let x: Vec<f64> = (0..(sr * dur_s) as usize)
            .map(|i| {
                let t = i as f64 / sr;
                (1..=20)
                    .map(|k| {
                        let a = if k % 2 == 0 { 1.0 } else { g };
                        let phase = 0.7 * (k * k) as f64;
                        a * (2.0 * std::f64::consts::PI * k as f64 * f * t + phase).sin()
                    })
                    .sum()
            })
            .collect();
        let peak = x.iter().fold(0.0f64, |m, v| m.max(v.abs()));
        x.iter().map(|v| 0.5 * v / peak).collect()
    }

    /// Frame times where both measures stay inside the signal.
    fn inner_times() -> Vec<f64> {
        (5..=55).map(|k| k as f64 / 100.0).collect()
    }

    #[test]
    fn halved_frames_move_up_an_octave() {
        // Odd harmonics 16 dB down meet both conditions: 110 Hz becomes
        // 220 Hz.
        let sr = 16000.0;
        let x = doubled(110.0, -16.0, sr, 0.6);
        let times = inner_times();
        let mut levels = HarmonicLevels::new(&x, sr);
        for &t in &times {
            assert!(levels.odd_minus_even(t, 110.0).unwrap() <= HALF_PERIOD_LEVEL_DB);
            assert!(repeats_at_half(&x, sr, t, 110.0), "at {t} s");
        }
        let frames = vec![vec![cand(110.0, 0.0), cand(219.0, 0.02), cand(0.0, 0.475)]; times.len()];
        let mut f0 = vec![110.0; times.len()];
        raise_halved_frames(&x, sr, &times, &frames, &mut f0);
        assert!(f0.iter().all(|&f| f == 219.0), "{f0:?}");
        let c = track_f0_candidates(&x, 16000, &Default::default());
        for ((&t, &f), cands) in c.times_s.iter().zip(&c.f0_hz).zip(&c.candidates_hz) {
            if (0.05..=0.55).contains(&t) {
                assert!((f - 220.0).abs() < 1.0, "{f} Hz at {t} s");
                assert!(cands.iter().any(|&c| (c - 110.0).abs() < 1.0), "{cands:?}");
            }
        }
    }

    #[test]
    fn guard_keeps_frames_that_repeat_better_over_the_period() {
        // Odd harmonics 11 dB down: D(110 Hz) is below -10 dB, but the
        // correlation over half the period is more than 0.10 lower.
        let sr = 16000.0;
        let x = doubled(110.0, -11.0, sr, 0.6);
        let times = inner_times();
        let mut levels = HarmonicLevels::new(&x, sr);
        for &t in &times {
            assert!(levels.odd_minus_even(t, 110.0).unwrap() <= HALF_PERIOD_LEVEL_DB);
            assert!(!repeats_at_half(&x, sr, t, 110.0), "at {t} s");
        }
        let frames = vec![vec![cand(110.0, 0.0), cand(219.0, 0.02), cand(0.0, 0.475)]; times.len()];
        let mut f0 = vec![110.0; times.len()];
        raise_halved_frames(&x, sr, &times, &frames, &mut f0);
        assert!(f0.iter().all(|&f| f == 110.0), "{f0:?}");
        let t = track_f0(&x, 16000, &Default::default());
        assert!(voiced(&t).iter().all(|f| (f - 110.0).abs() < 1.0));
    }
}
