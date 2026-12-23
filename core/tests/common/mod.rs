//! Signals with known acoustic ground truth for the accuracy tests.
//!
//! The glottal source is a sum of harmonics of a continuous phase: pulse
//! times, periods and amplitudes are exact and band-limited at every sample
//! rate. Vowels pass it through second-order resonators of unity gain at 0 Hz.
#![allow(dead_code)]

pub const TAU: f64 = std::f64::consts::TAU;

/// Male /a/-like resonances (Hz, bandwidth Hz).
pub const VOWEL_A: [(f64, f64); 4] = [
    (700.0, 80.0),
    (1220.0, 90.0),
    (2600.0, 120.0),
    (3500.0, 160.0),
];

/// LCG with uniform and Gaussian draws.
pub struct Lcg(u64);

impl Lcg {
    pub fn new(seed: u64) -> Self {
        Lcg(seed ^ 0x9e37_79b9_7f4a_7c15)
    }

    pub fn uniform(&mut self) -> f64 {
        self.0 = self
            .0
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        ((self.0 >> 11) as f64 + 0.5) / (1u64 << 53) as f64
    }

    pub fn normal(&mut self) -> f64 {
        let (u, v) = (self.uniform(), self.uniform());
        (-2.0 * u.ln()).sqrt() * (TAU * v).cos()
    }
}

/// Glottal phase in cycles at each sample; cycle k lasts `periods_s[k]`.
pub fn glottal_phase(periods_s: &[f64], sr: f64, n: usize) -> Vec<f64> {
    let mut out = Vec::with_capacity(n);
    let (mut k, mut onset) = (0usize, 0.0f64);
    for i in 0..n {
        let t = i as f64 / sr;
        while k + 1 < periods_s.len() && t >= onset + periods_s[k] {
            onset += periods_s[k];
            k += 1;
        }
        out.push(k as f64 + (t - onset) / periods_s[k]);
    }
    out
}

/// Glottal phase of an F0 contour `f0(t)`, integrated sample by sample.
pub fn contour_phase(f0: impl Fn(f64) -> f64, sr: f64, n: usize) -> Vec<f64> {
    let mut acc = 0.0;
    (0..n)
        .map(|i| {
            let p = acc;
            acc += f0(i as f64 / sr) / sr;
            p
        })
        .collect()
}

/// Sum of cosine harmonics of `phase` with a spectral tilt in dB/octave, up to
/// 90% of Nyquist for an F0 as high as `f0_max`. Peaks fall on integer phase;
/// `cycle_amps[k]` scales cycle k between its neighbouring troughs.
pub fn harmonic_source(
    phase: &[f64],
    f0_max: f64,
    sr: f64,
    tilt_db_per_octave: f64,
    cycle_amps: Option<&[f64]>,
) -> Vec<f64> {
    let n_harm = ((0.9 * sr / 2.0) / f0_max).floor().max(1.0) as usize;
    let weights: Vec<f64> = (1..=n_harm)
        .map(|h| 10f64.powf(tilt_db_per_octave * (h as f64).log2() / 20.0))
        .collect();
    phase
        .iter()
        .map(|&p| {
            // Chebyshev recurrence: cos((h+1)x) = 2 cos(x) cos(hx) - cos((h-1)x).
            let c1 = (TAU * p.fract()).cos();
            let (mut prev, mut cur) = (1.0, c1);
            let mut v = 0.0;
            for w in &weights {
                v += w * cur;
                (prev, cur) = (cur, 2.0 * c1 * cur - prev);
            }
            match cycle_amps {
                Some(a) => v * a[((p + 0.5).floor() as usize).min(a.len() - 1)],
                None => v,
            }
        })
        .collect()
}

/// Second-order resonator with unity gain at 0 Hz.
pub fn resonate(x: &[f64], freq: f64, bw: f64, sr: f64) -> Vec<f64> {
    let r = (-std::f64::consts::PI * bw / sr).exp();
    let b1 = 2.0 * r * (TAU * freq / sr).cos();
    let b2 = -r * r;
    let g = 1.0 - b1 - b2;
    let (mut y1, mut y2) = (0.0, 0.0);
    x.iter()
        .map(|&v| {
            let y = g * v + b1 * y1 + b2 * y2;
            (y2, y1) = (y1, y);
            y
        })
        .collect()
}

pub fn filter_vowel(source: &[f64], formants: &[(f64, f64)], sr: f64) -> Vec<f64> {
    formants
        .iter()
        .fold(source.to_vec(), |x, &(f, b)| resonate(&x, f, b, sr))
}

pub fn scale_to_peak(x: &[f64], peak: f64) -> Vec<f64> {
    let m = x.iter().fold(0.0f64, |m, v| m.max(v.abs()));
    x.iter().map(|v| v / m * peak).collect()
}

pub fn rms(x: &[f64]) -> f64 {
    (x.iter().map(|v| v * v).sum::<f64>() / x.len() as f64).sqrt()
}

/// Strictly periodic vowel, -6 dB/oct source (glottal flow plus lip
/// radiation), peak 0.5.
pub fn periodic_vowel(f0: f64, sr: u32, dur_s: f64, formants: &[(f64, f64)]) -> Vec<f64> {
    let sr = sr as f64;
    let n = (sr * dur_s) as usize;
    let periods = vec![1.0 / f0; (dur_s * f0) as usize + 2];
    let src = harmonic_source(&glottal_phase(&periods, sr, n), f0, sr, -6.0, None);
    scale_to_peak(&filter_vowel(&src, formants, sr), 0.5)
}

pub fn sine(freq: f64, amp: f64, sr: u32, dur_s: f64) -> Vec<f64> {
    let sr = sr as f64;
    (0..(sr * dur_s) as usize)
        .map(|i| amp * (TAU * freq * i as f64 / sr).sin())
        .collect()
}

/// Unit-variance white Gaussian noise.
pub fn white_noise(n: usize, seed: u64) -> Vec<f64> {
    let mut g = Lcg::new(seed);
    (0..n).map(|_| g.normal()).collect()
}

/// `x` plus white noise at `snr_db` relative to the RMS of `x`.
pub fn add_noise(x: &[f64], snr_db: f64, seed: u64) -> Vec<f64> {
    let level = rms(x) * 10f64.powf(-snr_db / 20.0);
    let noise = white_noise(x.len(), seed);
    let scale = level / rms(&noise);
    x.iter().zip(&noise).map(|(a, b)| a + b * scale).collect()
}

/// Perturbed cycle sequence: periods `(1 + jitter * N(0,1)) / f0` and
/// amplitudes `1 + shimmer * N(0,1)`.
pub struct Perturbed {
    pub periods_s: Vec<f64>,
    pub amps: Vec<f64>,
}

impl Perturbed {
    pub fn new(f0: f64, dur_s: f64, jitter: f64, shimmer: f64, seed: u64) -> Self {
        let mut g = Lcg::new(seed);
        let k = (dur_s * f0 * 1.5) as usize + 5;
        let periods_s = (0..k).map(|_| (1.0 + jitter * g.normal()) / f0).collect();
        let amps = (0..k).map(|_| 1.0 + shimmer * g.normal()).collect();
        Perturbed { periods_s, amps }
    }

    /// Number of cycles that start and end inside `dur_s`.
    pub fn complete_cycles(&self, dur_s: f64) -> usize {
        let mut t = 0.0;
        let mut k = 0;
        while k < self.periods_s.len() && t + self.periods_s[k] <= dur_s {
            t += self.periods_s[k];
            k += 1;
        }
        k
    }

    /// Jitter (local) of the complete cycles, period-factor 1.3 rule.
    pub fn true_jitter(&self, dur_s: f64) -> f64 {
        let t = &self.periods_s[..self.complete_cycles(dur_s)];
        let diffs: Vec<f64> = t
            .windows(2)
            .filter(|w| (w[0] / w[1]).max(w[1] / w[0]) <= 1.3)
            .map(|w| (w[1] - w[0]).abs())
            .collect();
        mean(&diffs) / mean(t)
    }

    /// Shimmer (local) of the pulse amplitudes inside the file.
    pub fn true_shimmer(&self, dur_s: f64) -> f64 {
        let a = &self.amps[..=self.complete_cycles(dur_s)];
        let diffs: Vec<f64> = a.windows(2).map(|w| (w[1] - w[0]).abs()).collect();
        mean(&diffs) / mean(a)
    }

    pub fn source(&self, sr: u32, dur_s: f64, f0_max: f64, tilt: f64) -> Vec<f64> {
        let sr = sr as f64;
        let phase = glottal_phase(&self.periods_s, sr, (sr * dur_s) as usize);
        harmonic_source(&phase, f0_max, sr, tilt, Some(&self.amps))
    }
}

pub fn mean(v: &[f64]) -> f64 {
    v.iter().sum::<f64>() / v.len() as f64
}

pub fn median(v: &[f64]) -> f64 {
    let mut s = v.to_vec();
    s.sort_by(|a, b| a.total_cmp(b));
    let n = s.len();
    if n % 2 == 1 {
        s[n / 2]
    } else {
        0.5 * (s[n / 2 - 1] + s[n / 2])
    }
}

pub fn cents(estimate: f64, truth: f64) -> f64 {
    1200.0 * (estimate / truth).log2()
}
