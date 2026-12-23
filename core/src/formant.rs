//! Formant tracking by Burg LPC and polynomial roots, after the description of
//! "To Formant (burg)..." in Praat's manual. Clean-room implementation from
//! the manual and standard DSP texts.
//!
//! The signal is resampled to twice the formant ceiling, pre-emphasized and
//! cut into Gaussian windows. The poles of each Burg polynomial inside the
//! band are its formants.

use rustfft::num_complex::Complex64;

/// Limit of the optional bandwidth filter, for `FormantParams::max_bandwidth_hz`.
pub const MAX_BANDWIDTH_HZ: f64 = 400.0;

#[derive(Debug, Clone, Copy)]
pub struct FormantParams {
    /// Hop between frames in seconds.
    pub time_step_s: f64,
    /// Maximum number of formants returned per frame (LPC order is twice this).
    pub max_formants: usize,
    /// Formant ceiling. Formants are kept from 50 Hz to 50 Hz below it. Praat
    /// defaults: 5500 for female voices, 5000 for male.
    pub ceiling_hz: f64,
    /// Effective analysis window length in seconds.
    pub window_s: f64,
    /// 6 dB/oct pre-emphasis above this frequency.
    pub pre_emphasis_hz: f64,
    /// Poles with a wider bandwidth are dropped before the formants are
    /// numbered, and the ones above move down a slot. Infinite (no filter) by
    /// default; the filter uses `MAX_BANDWIDTH_HZ`.
    pub max_bandwidth_hz: f64,
    /// Take the frames of Praat's "To Formant (burg)...", without removing a
    /// mean level. A time step of zero or less is then a quarter of
    /// `window_s`. Rules: docs/PRAAT_GRID.md.
    pub praat_grid: bool,
}

impl Default for FormantParams {
    fn default() -> Self {
        FormantParams {
            time_step_s: 0.01,
            max_formants: 5,
            ceiling_hz: 5500.0,
            window_s: 0.025,
            pre_emphasis_hz: 50.0,
            max_bandwidth_hz: f64::INFINITY,
            praat_grid: false,
        }
    }
}

#[derive(Debug)]
pub struct FormantFrame {
    pub time_s: f64,
    /// Ascending formant frequencies, at most `max_formants` of them.
    pub formants_hz: Vec<f64>,
    /// Bandwidths matching `formants_hz` one-to-one.
    pub bandwidths_hz: Vec<f64>,
}

#[derive(Debug)]
pub struct FormantTrack {
    pub frames: Vec<FormantFrame>,
}

/// Upsampling kernel half-width in input samples.
const HALF_TAPS: i64 = 32;
/// Downsampling transition band, centred on the new Nyquist frequency.
const TRANSITION_HZ: f64 = 200.0;
/// Downsampling stopband attenuation.
const STOPBAND_DB: f64 = 60.0;

/// A windowed-sinc resampling kernel.
#[derive(Clone, Copy, Debug)]
struct Kernel {
    /// Sinc cutoff relative to the input Nyquist frequency.
    cutoff: f64,
    /// Half-width in input samples.
    half_taps: i64,
    window: Window,
}

#[derive(Clone, Copy, Debug)]
enum Window {
    Hann,
    /// Kaiser window of shape `beta`, with I0(beta) for its normalization.
    Kaiser {
        beta: f64,
        i0_beta: f64,
    },
}

impl Kernel {
    /// Downsampling: a Kaiser-windowed sinc, -6 dB at the new Nyquist
    /// frequency, of order (A - 8) / (2.285 dw) (Kaiser 1974), dw the
    /// transition width in radians per input sample. Upsampling: a
    /// Hann-windowed sinc with its cutoff at 0.95 of the input Nyquist
    /// frequency.
    fn for_rates(sr_in: f64, sr_out: f64) -> Self {
        if sr_out >= sr_in {
            return Kernel {
                cutoff: 0.95,
                half_taps: HALF_TAPS,
                window: Window::Hann,
            };
        }
        let beta = 0.1102 * (STOPBAND_DB - 8.7);
        let dw = 2.0 * std::f64::consts::PI * TRANSITION_HZ / sr_in;
        let order = (STOPBAND_DB - 8.0) / (2.285 * dw);
        Kernel {
            cutoff: sr_out / sr_in,
            half_taps: ((order + 1.0) / 2.0).ceil().max(1.0) as i64,
            window: Window::Kaiser {
                beta,
                i0_beta: bessel_i0(beta),
            },
        }
    }

    /// Coefficient at offset `x` input samples.
    fn at(&self, x: f64) -> f64 {
        let sinc = if x.abs() < 1e-12 {
            self.cutoff
        } else {
            (std::f64::consts::PI * self.cutoff * x).sin() / (std::f64::consts::PI * x)
        };
        let h = self.half_taps as f64;
        let w = match self.window {
            Window::Hann => 0.5 + 0.5 * (std::f64::consts::PI * x / h).cos(),
            Window::Kaiser { beta, i0_beta } => {
                let r = (x / h).abs();
                if r > 1.0 {
                    0.0
                } else {
                    bessel_i0(beta * (1.0 - r * r).sqrt()) / i0_beta
                }
            }
        };
        sinc * w
    }
}

/// Modified Bessel function of the first kind, order zero, by its series.
fn bessel_i0(x: f64) -> f64 {
    let (mut sum, mut term, mut k) = (1.0, 1.0, 1.0);
    loop {
        term *= (x / (2.0 * k)) * (x / (2.0 * k));
        sum += term;
        if term < 1e-17 * sum {
            return sum;
        }
        k += 1.0;
    }
}

/// Windowed-sinc resampling, anti-aliased by `Kernel::for_rates`. Samples
/// beyond the recording count as zero.
///
/// At rates of up to three decimals the output positions repeat, and the
/// coefficients of each phase are computed once.
pub fn resample(samples: &[f64], sr_in: f64, sr_out: f64) -> Vec<f64> {
    if (sr_in - sr_out).abs() < 1e-9 {
        return samples.to_vec();
    }
    let n_out = ((samples.len() as f64) * sr_out / sr_in).floor() as usize;
    resample_from(samples, sr_in, sr_out, 0.0, n_out)
}

/// `n_out` output samples, the first at input position `first`.
fn resample_from(samples: &[f64], sr_in: f64, sr_out: f64, first: f64, n_out: usize) -> Vec<f64> {
    let kernel = Kernel::for_rates(sr_in, sr_out);
    for scale in [1.0, 10.0, 100.0, 1000.0] {
        let (si, so) = ((sr_in * scale).round(), (sr_out * scale).round());
        if (sr_in * scale - si).abs() < 1e-6 && (sr_out * scale - so).abs() < 1e-6 && si >= 1.0 && so >= 1.0 {
            let g = gcd(si as u64, so as u64);
            let p = (so as u64 / g) as usize;
            let q = (si as u64 / g) as usize;
            return resample_polyphase(samples, p, q, &kernel, first, n_out);
        }
    }
    resample_generic(samples, sr_in, sr_out, &kernel, first, n_out)
}

fn gcd(mut a: u64, mut b: u64) -> u64 {
    while b != 0 {
        (a, b) = (b, a % b);
    }
    a
}

/// Largest coefficient table kept in memory, in coefficients (8 MB).
const MAX_TABLE: usize = 1_048_576;

fn resample_polyphase(
    samples: &[f64],
    p: usize,
    q: usize,
    kernel: &Kernel,
    first: f64,
    n_out: usize,
) -> Vec<f64> {
    // Output k sits at input position first + k*q/p = a*q + t, with a = k/p,
    // b = k%p and t = first + b*q/p: its fraction depends only on phase b.
    let half_taps = kernel.half_taps;
    let n_taps = (2 * half_taps) as usize;
    // First input sample of phase b at a = 0; its coefficients go to `row`.
    let fill = |b: usize, row: &mut [f64]| -> i64 {
        let t = first + (b * q) as f64 / p as f64;
        let j0 = t.floor();
        for (i, tap) in row.iter_mut().enumerate() {
            let m = i as i64 - half_taps + 1; // j = j0 + m
            *tap = kernel.at(t - (j0 + m as f64));
        }
        let gain = row.iter().sum::<f64>();
        for tap in row {
            *tap /= gain;
        }
        j0 as i64 - half_taps + 1
    };
    let n = samples.len() as i64;
    let output = |start: i64, row: &[f64]| -> f64 {
        let mut acc = 0.0;
        if start >= 0 && start + n_taps as i64 <= n {
            let seg = &samples[start as usize..start as usize + n_taps];
            // The taps sum to one, so y = anchor + sum(w * (x - anchor)),
            // which is exact on a constant segment. Roundoff there would let
            // Burg fit poles to a silent gap.
            let anchor = seg[0];
            for i in 0..n_taps {
                acc += (seg[i] - anchor) * row[i];
            }
            acc += anchor;
        } else {
            // Skip out-of-range taps, as the generic path does.
            for (i, c) in row.iter().enumerate() {
                let j = start + i as i64;
                if j >= 0 && j < n {
                    acc += samples[j as usize] * c;
                }
            }
        }
        acc
    };
    let mut out = vec![0.0; n_out];
    if p.checked_mul(n_taps).is_some_and(|size| size <= MAX_TABLE) {
        let mut table = vec![0.0f64; p * n_taps];
        let base: Vec<i64> = table
            .chunks_exact_mut(n_taps)
            .enumerate()
            .map(|(b, row)| fill(b, row))
            .collect();
        for (k, y) in out.iter_mut().enumerate() {
            let (a, b) = (k / p, k % p);
            let row = &table[b * n_taps..(b + 1) * n_taps];
            *y = output((a * q) as i64 + base[b], row);
        }
    } else {
        // Too many phases for a table: one at a time, over all its outputs.
        let mut row = vec![0.0f64; n_taps];
        for b in 0..p.min(n_out) {
            let base = fill(b, &mut row);
            for (a, y) in out[b..].iter_mut().step_by(p).enumerate() {
                *y = output((a * q) as i64 + base, &row);
            }
        }
    }
    out
}

fn resample_generic(
    samples: &[f64],
    sr_in: f64,
    sr_out: f64,
    kernel: &Kernel,
    first: f64,
    n_out: usize,
) -> Vec<f64> {
    let half_taps = kernel.half_taps;
    let mut out = Vec::with_capacity(n_out);
    for k in 0..n_out {
        let t = first + k as f64 * sr_in / sr_out; // position in input samples
        let j0 = t.floor() as i64;
        let mut acc = 0.0;
        let mut gain = 0.0;
        // As above; the file's ends keep the zero padding.
        let in_bounds = j0 - half_taps + 1 >= 0 && j0 + half_taps < samples.len() as i64;
        let anchor = if in_bounds { samples[j0 as usize] } else { 0.0 };
        for j in (j0 - half_taps + 1)..=(j0 + half_taps) {
            let weight = kernel.at(t - j as f64);
            gain += weight;
            if j < 0 || j >= samples.len() as i64 {
                continue;
            }
            acc += (samples[j as usize] - anchor) * weight;
        }
        out.push(if in_bounds {
            anchor + acc / gain
        } else {
            acc / gain
        });
    }
    out
}

/// Burg's method. Returns prediction coefficients a[1..=order] of
/// A(z) = 1 + a1 z^-1 + ... + a_p z^-p (error-minimizing sign convention).
pub fn burg(x: &[f64], order: usize) -> Vec<f64> {
    let n = x.len();
    assert!(order < n, "Burg order must be below the frame length");
    let mut a = vec![0.0f64; order + 1];
    a[0] = 1.0;
    let mut f = x.to_vec(); // forward errors
    let mut b = x.to_vec(); // backward errors
    for m in 0..order {
        let mut num = 0.0;
        let mut den = 0.0;
        for i in (m + 1)..n {
            num += f[i] * b[i - 1];
            den += f[i] * f[i] + b[i - 1] * b[i - 1];
        }
        let k = if den > 0.0 { -2.0 * num / den } else { 0.0 };
        // Levinson update of the coefficients.
        let prev = a.clone();
        for i in 1..=(m + 1) {
            a[i] = prev[i] + k * prev[m + 1 - i];
        }
        // Backwards over i: b[i-1] must be the value before the update.
        for i in ((m + 1)..n).rev() {
            let fi = f[i];
            f[i] = fi + k * b[i - 1];
            b[i] = b[i - 1] + k * fi;
        }
    }
    a[1..].to_vec()
}

/// Numerical checks on a complete root set. A small backward error does not
/// bound the root error of an ill-conditioned polynomial.
#[derive(Debug, Clone, Default)]
pub struct RootDiagnostics {
    pub iterations: usize,
    pub max_relative_step: Option<f64>,
    pub max_relative_residual: Option<f64>,
    pub max_conjugate_mismatch: Option<f64>,
    pub unpaired_nonreal_roots: usize,
    pub coefficient_backward_error: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RootFailureReason {
    NonFiniteCoefficients,
    SingularIteration,
    NonFiniteIteration,
    DidNotConverge,
    NonFiniteValidation,
    ResidualTooLarge,
    UnpairedConjugates,
    InconsistentPolynomial,
}

#[derive(Debug)]
pub struct RootFailure {
    pub reason: RootFailureReason,
    pub diagnostics: RootDiagnostics,
}

#[derive(Debug)]
pub struct RootSolution {
    pub roots: Vec<Complex64>,
    pub diagnostics: RootDiagnostics,
}

// Limits of the Durand–Kerner iteration.
const ROOT_ITERATIONS: usize = 200;
const ROOT_STEP_TOLERANCE: f64 = 1e-12;
const ROOT_CONJUGATE_TOLERANCE: f64 = 8.0 * ROOT_STEP_TOLERANCE;

fn complex_is_finite(z: Complex64) -> bool {
    z.re.is_finite() && z.im.is_finite() && z.norm().is_finite()
}

fn polynomial_value(coeffs: &[f64], z: Complex64) -> Complex64 {
    coeffs.iter().fold(Complex64::new(1.0, 0.0), |v, c| {
        v * z + Complex64::new(*c, 0.0)
    })
}

fn inspect_roots(coeffs: &[f64], roots: &[Complex64], diagnostics: &mut RootDiagnostics) {
    let mut residual = 0.0f64;
    for &root in roots {
        let scale = coeffs.iter().fold(1.0, |v, c| v * root.norm() + c.abs());
        let value = polynomial_value(coeffs, root).norm();
        let relative = if scale == 0.0 && value == 0.0 {
            0.0
        } else {
            value / scale
        };
        if !scale.is_finite() || !relative.is_finite() {
            diagnostics.max_relative_residual = Some(f64::INFINITY);
            return;
        }
        residual = residual.max(relative);
    }
    diagnostics.max_relative_residual = Some(residual);

    // The nonreal roots of a real polynomial come in conjugate pairs. Each
    // root is matched once, or one partner could serve two.
    let mut used = vec![false; roots.len()];
    let mut conjugate_error = 0.0f64;
    for (i, root) in roots.iter().enumerate() {
        if used[i] {
            continue;
        }
        used[i] = true;
        if root.im.abs() <= ROOT_CONJUGATE_TOLERANCE * root.norm().max(1.0) {
            continue;
        }
        let partner = roots
            .iter()
            .enumerate()
            .filter(|(j, other)| !used[*j] && root.im.signum() != other.im.signum())
            .map(|(j, other)| {
                (
                    j,
                    (root.conj() - other).norm() / root.norm().max(other.norm()).max(1.0),
                )
            })
            .min_by(|a, b| a.1.total_cmp(&b.1));
        if let Some((j, error)) = partner {
            used[j] = true;
            conjugate_error = conjugate_error.max(error);
        } else {
            diagnostics.unpaired_nonreal_roots += 1;
        }
    }
    diagnostics.max_conjugate_mismatch = Some(conjugate_error);

    // Rebuild prod(z - r) and compare coefficients in the infinity norm: a
    // duplicated root has zero residual too. Backward error as in De Teran,
    // Dopico and Perez (2014), sec. 3:
    // https://eprints.maths.manchester.ac.uk/2162/1/berr_rootfiedlers-mims.pdf
    let mut reconstructed = vec![Complex64::new(1.0, 0.0)];
    for root in roots {
        reconstructed.push(Complex64::new(0.0, 0.0));
        for i in (1..reconstructed.len()).rev() {
            let product = root * reconstructed[i - 1];
            reconstructed[i] -= product;
        }
    }
    let scale = coeffs.iter().fold(1.0f64, |v, c| v.max(c.abs()));
    let mut error = 0.0f64;
    for (got, expected) in reconstructed[1..].iter().zip(coeffs) {
        let difference = (got - Complex64::new(*expected, 0.0)).norm();
        if !difference.is_finite() {
            error = f64::INFINITY;
            break;
        }
        error = error.max(difference / scale);
    }
    diagnostics.coefficient_backward_error = Some(error);
}

fn root_validation_failure(
    degree: usize,
    diagnostics: &RootDiagnostics,
) -> Option<RootFailureReason> {
    let (Some(residual), Some(conjugate_mismatch), Some(coefficient_error)) = (
        diagnostics.max_relative_residual,
        diagnostics.max_conjugate_mismatch,
        diagnostics.coefficient_backward_error,
    ) else {
        return Some(RootFailureReason::NonFiniteValidation);
    };
    if !residual.is_finite() {
        return Some(RootFailureReason::NonFiniteValidation);
    }
    // Roundoff allowances: Horner evaluation is linear in the degree, the
    // reconstruction quadratic.
    let n = degree.max(1) as f64;
    if residual > 64.0 * n * f64::EPSILON {
        return Some(RootFailureReason::ResidualTooLarge);
    }
    if diagnostics.unpaired_nonreal_roots != 0
        || !conjugate_mismatch.is_finite()
        || conjugate_mismatch > ROOT_CONJUGATE_TOLERANCE
    {
        return Some(RootFailureReason::UnpairedConjugates);
    }
    if !coefficient_error.is_finite() {
        return Some(RootFailureReason::NonFiniteValidation);
    }
    if coefficient_error > 64.0 * n * n * f64::EPSILON {
        return Some(RootFailureReason::InconsistentPolynomial);
    }
    None
}

/// Durand–Kerner roots of `z^p + c[0] z^(p-1) + ... + c[p-1]`, checked for
/// residual, conjugacy and reconstruction. A set that fails is an error. The
/// diagnostics do not bound the error of a single root.
pub fn checked_poly_roots(coeffs: &[f64]) -> Result<RootSolution, RootFailure> {
    let p = coeffs.len();
    let mut diagnostics = RootDiagnostics::default();
    if coeffs.iter().any(|c| !c.is_finite()) {
        return Err(RootFailure {
            reason: RootFailureReason::NonFiniteCoefficients,
            diagnostics,
        });
    }
    if p == 0 {
        return Ok(RootSolution {
            roots: Vec::new(),
            diagnostics,
        });
    }
    // Standard initialization: powers of a non-real seed of modulus ≈ 1.
    let seed = Complex64::new(0.4, 0.9);
    let mut roots: Vec<Complex64> = (0..p).map(|k| seed.powu(k as u32 + 1)).collect();
    let mut converged = false;
    for iteration in 1..=ROOT_ITERATIONS {
        diagnostics.iterations = iteration;
        let mut max_step = 0.0f64;
        for i in 0..p {
            let mut denom = Complex64::new(1.0, 0.0);
            for j in 0..p {
                if i != j {
                    denom *= roots[i] - roots[j];
                }
            }
            if !complex_is_finite(denom) {
                return Err(RootFailure {
                    reason: RootFailureReason::NonFiniteIteration,
                    diagnostics,
                });
            }
            if denom.norm() < 1e-30 {
                return Err(RootFailure {
                    reason: RootFailureReason::SingularIteration,
                    diagnostics,
                });
            }
            let step = polynomial_value(coeffs, roots[i]) / denom;
            roots[i] -= step;
            if !complex_is_finite(step) || !complex_is_finite(roots[i]) {
                return Err(RootFailure {
                    reason: RootFailureReason::NonFiniteIteration,
                    diagnostics,
                });
            }
            max_step = max_step.max(step.norm() / roots[i].norm().max(1.0));
        }
        diagnostics.max_relative_step = Some(max_step);
        if max_step < ROOT_STEP_TOLERANCE {
            converged = true;
            break;
        }
    }
    inspect_roots(coeffs, &roots, &mut diagnostics);
    let reason = if !converged {
        Some(RootFailureReason::DidNotConverge)
    } else {
        root_validation_failure(p, &diagnostics)
    };
    if let Some(reason) = reason {
        Err(RootFailure {
            reason,
            diagnostics,
        })
    } else {
        Ok(RootSolution { roots, diagnostics })
    }
}

/// Roots of a real monic polynomial, or an empty vector if the solve is not
/// verified; `checked_poly_roots` gives the reason.
pub fn poly_roots(coeffs: &[f64]) -> Vec<Complex64> {
    checked_poly_roots(coeffs)
        .map(|solution| solution.roots)
        .unwrap_or_default()
}

fn gaussian_window(n: usize) -> Vec<f64> {
    let edge = (-12.0f64).exp();
    (0..n)
        .map(|i| {
            let x = 2.0 * i as f64 / (n - 1) as f64 - 1.0;
            ((-12.0 * x * x).exp() - edge) / (1.0 - edge)
        })
        .collect()
}

/// Frequency and bandwidth of a pole. A pole outside the unit circle is
/// reflected to 1/conj(z), which gives B = (sample_rate/pi) |ln r|:
/// https://www.fon.hum.uva.nl/praat/manual/LPC__To_Formant.html
fn formant_from_root(root: Complex64, sample_rate: f64) -> (f64, f64) {
    let frequency = root.arg() * sample_rate / (2.0 * std::f64::consts::PI);
    let bandwidth = (sample_rate / std::f64::consts::PI) * root.norm().ln().abs();
    (frequency, bandwidth)
}

/// Frames centred on the recording, by the rules of docs/PRAAT_GRID.md.
struct CentredGrid {
    /// Samples at the analysis rate, their period and the time of the first.
    n: usize,
    period_s: f64,
    origin_s: f64,
    /// Samples that a window spans.
    window_n: usize,
    count: usize,
    first_s: f64,
    step_s: f64,
}

impl CentredGrid {
    /// `None` where Praat refuses the analysis: no samples at the analysis
    /// rate, or a window that holds no more samples than the model order.
    fn new(n_in: usize, sr_in: f64, sr_work: f64, params: &FormantParams) -> Option<Self> {
        let period_s = 1.0 / sr_work;
        let duration_s = n_in as f64 / sr_in;
        let (n, origin_s) = if sr_in == sr_work {
            (n_in as f64, 0.5 * period_s)
        } else {
            let n = (duration_s * sr_work + 0.5).floor();
            (n, 0.5 * (duration_s - (n - 1.0) / sr_work))
        };
        let physical_s = 2.0 * params.window_s;
        let window_n = (physical_s / period_s) as usize;
        if n < 1.0 || window_n <= (2 * params.max_formants).max(1) {
            return None;
        }
        let step_s = if params.time_step_s > 0.0 {
            params.time_step_s
        } else {
            params.window_s / 4.0
        };
        // `mul_add` here and in `frame` leaves the products unrounded: they
        // decide which half of a frame gets a sample exactly at its centre.
        let length_s = n * period_s;
        let (count, first_s) = if length_s < physical_s {
            (1, 0.5 * duration_s + 0.5 * period_s)
        } else {
            let steps = ((length_s - physical_s) / step_s).floor();
            let spare_s = (-steps).mul_add(step_s, length_s - period_s);
            (steps as usize + 1, origin_s + 0.5 * spare_s)
        };
        Some(CentredGrid {
            n: n as usize,
            period_s,
            origin_s,
            window_n,
            count,
            first_s,
            step_s,
        })
    }

    /// Start, length and centre time of frame `i`: half a window on each side
    /// of the centre, within the recording.
    fn frame(&self, i: usize) -> (usize, usize, f64) {
        let time_s = (i as f64).mul_add(self.step_s, self.first_s);
        let right = ((time_s - self.origin_s) / self.period_s + 1.0).floor() as usize;
        let half = self.window_n / 2;
        let start = right.saturating_sub(half);
        (start, (right + half).min(self.n) - start, time_s)
    }
}

pub fn track_formants(samples: &[f64], sample_rate: u32, params: &FormantParams) -> FormantTrack {
    // As `crate::finite_samples`, inline because the root-solver check
    // compiles this file alone.
    let finite: Vec<f64>;
    let samples = if samples.iter().all(|x| x.is_finite()) {
        samples
    } else {
        finite = samples
            .iter()
            .map(|&x| if x.is_finite() { x } else { 0.0 })
            .collect();
        &finite
    };
    let (sr_in, sr_work) = (sample_rate as f64, 2.0 * params.ceiling_hz);
    let mut grid = None;
    if params.praat_grid {
        grid = CentredGrid::new(samples.len(), sr_in, sr_work, params);
        if grid.is_none() {
            return FormantTrack { frames: Vec::new() };
        }
    }
    // Subtracting an anchor first makes a constant input exactly zero. Praat
    // keeps the level, here and in each frame.
    let keep_level = params.praat_grid;
    let anchor = match samples.first() {
        Some(&x) if !keep_level => x,
        _ => 0.0,
    };
    let mut centered: Vec<f64> = samples.iter().map(|s| s - anchor).collect();
    if !keep_level && !centered.is_empty() {
        let mean = centered.iter().sum::<f64>() / centered.len() as f64;
        for s in &mut centered {
            *s -= mean;
        }
    }
    let mut source = match &grid {
        Some(g) if sr_in != sr_work => {
            let first = g.origin_s * sr_in - 0.5;
            resample_from(&centered, sr_in, sr_work, first, g.n)
        }
        _ => resample(&centered, sr_in, sr_work),
    };
    drop(centered); // As large as the recording.
    crate::spectrogram::pre_emphasize(&mut source, sr_work, params.pre_emphasis_hz);

    let order = 2 * params.max_formants;
    // Window, and start, length and centre time of every frame.
    let (window, spans): (Vec<f64>, Vec<(usize, usize, f64)>) = if let Some(g) = &grid {
        // Without the zeros at both ends of `gaussian_window`.
        let window = gaussian_window(g.window_n.min(g.n) + 2)[1..].to_vec();
        (window, (0..g.count).map(|i| g.frame(i)).collect())
    } else {
        // The physical window is twice the effective length.
        let win_n = ((2.0 * params.window_s * sr_work).round() as usize).max(4);
        let hop = ((params.time_step_s * sr_work).round() as usize).max(1);
        let spans = (0..=source.len())
            .step_by(hop)
            .take_while(|start| start + win_n <= source.len())
            .map(|start| (start, win_n, (start + win_n / 2) as f64 / sr_work));
        (gaussian_window(win_n), spans.collect())
    };

    let mut frames = Vec::with_capacity(spans.len());
    for (start, len, time_s) in spans {
        // Centre before windowing: a windowed constant is not constant. The
        // anchor makes constant frames exactly zero.
        let anchor = if keep_level { 0.0 } else { source[start] };
        let mut frame: Vec<f64> = source[start..start + len]
            .iter()
            .map(|s| s - anchor)
            .collect();
        let mean = if keep_level {
            0.0
        } else {
            frame.iter().sum::<f64>() / frame.len() as f64
        };
        for (v, w) in frame.iter_mut().zip(&window) {
            *v = (*v - mean) * w;
        }

        // A frame no longer than the model order cannot be fitted.
        let energy: f64 = frame.iter().map(|v| v * v).sum();
        if energy <= 0.0 || len <= order {
            frames.push(FormantFrame {
                time_s,
                formants_hz: Vec::new(),
                bandwidths_hz: Vec::new(),
            });
            continue;
        }

        let a = burg(&frame, order);
        let roots = poly_roots(&a);
        let mut cands: Vec<(f64, f64)> = roots
            .iter()
            .filter(|z| z.im > 0.0)
            .map(|z| formant_from_root(*z, sr_work))
            .filter(|(f, b)| {
                *f > 50.0 && *f < params.ceiling_hz - 50.0 && *b <= params.max_bandwidth_hz
            })
            .collect();
        cands.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap());
        cands.truncate(params.max_formants);

        frames.push(FormantFrame {
            time_s,
            formants_hz: cands.iter().map(|c| c.0).collect(),
            bandwidths_hz: cands.iter().map(|c| c.1).collect(),
        });
    }
    FormantTrack { frames }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn polyphase_matches_generic_resampler() {
        let sr_in = 44100.0;
        let sr_out = 11000.0;
        let s: Vec<f64> = (0..8000)
            .map(|i| {
                (2.0 * std::f64::consts::PI * 700.0 * i as f64 / sr_in).sin()
                    + 0.3 * (2.0 * std::f64::consts::PI * 3100.0 * i as f64 / sr_in).cos()
            })
            .collect();
        let n_out = ((s.len() as f64) * sr_out / sr_in).floor() as usize;
        let fast = resample(&s, sr_in, sr_out);
        let slow = resample_generic(&s, sr_in, sr_out, &Kernel::for_rates(sr_in, sr_out), 0.0, n_out);
        assert_eq!(fast.len(), slow.len());
        for (i, (a, b)) in fast.iter().zip(&slow).enumerate() {
            assert!((a - b).abs() < 1e-9, "sample {i}: {a} vs {b}");
        }
    }

    #[test]
    fn awkward_ceilings_resample_as_fast_as_round_ones() {
        // 1811 phases of 870 taps, too many for the table.
        let (sr_in, sr_out) = (48000.0, 2.0 * 5433.0);
        let s: Vec<f64> = (0..5 * 48000)
            .map(|i| (2.0 * std::f64::consts::PI * 700.0 * i as f64 / sr_in).sin())
            .collect();
        let n_out = (s.len() as f64 * sr_out / sr_in).floor() as usize;
        let t = std::time::Instant::now();
        let fast = resample(&s, sr_in, sr_out);
        let fast_s = t.elapsed();
        let t = std::time::Instant::now();
        let slow = resample_generic(&s, sr_in, sr_out, &Kernel::for_rates(sr_in, sr_out), 0.0, n_out);
        let slow_s = t.elapsed();
        assert_eq!(fast.len(), slow.len());
        assert!(fast.iter().zip(&slow).all(|(a, b)| (a - b).abs() < 1e-9));
        assert!(3 * fast_s < slow_s, "{fast_s:?} against {slow_s:?}");
    }

    /// Largest |H - 1| below the passband edge and largest |H| above the
    /// stopband edge, over every polyphase row of the downsampling kernel.
    fn band_errors(sr_in: f64, sr_out: f64, step_hz: f64) -> (f64, f64) {
        let k = Kernel::for_rates(sr_in, sr_out);
        let g = gcd(sr_in as u64, sr_out as u64);
        let (p, q) = ((sr_out as u64 / g) as usize, (sr_in as u64 / g) as usize);
        let nyquist = sr_out / 2.0;
        let (pass_edge, stop_edge) = (nyquist - TRANSITION_HZ / 2.0, nyquist + TRANSITION_HZ / 2.0);
        let (mut pass, mut stop) = (0.0f64, 0.0f64);
        for b in 0..p {
            let t = (b * q) as f64 / p as f64;
            // Tap i sits at offset x0 - i, as in `resample_polyphase`.
            let x0 = t - t.floor() + (k.half_taps - 1) as f64;
            let taps: Vec<f64> = (0..2 * k.half_taps).map(|i| k.at(x0 - i as f64)).collect();
            let gain: f64 = taps.iter().sum();
            let response = |f: f64| {
                let w = 2.0 * std::f64::consts::PI * f / sr_in;
                let (cs, sn) = ((-w).cos(), (-w).sin());
                let (mut pr, mut pi) = ((w * x0).cos(), (w * x0).sin());
                let (mut re, mut im) = (0.0, 0.0);
                for c in &taps {
                    re += c * pr;
                    im += c * pi;
                    (pr, pi) = (pr * cs - pi * sn, pr * sn + pi * cs);
                }
                (re * re + im * im).sqrt() / gain
            };
            let mut f = 0.0;
            while f <= pass_edge {
                pass = pass.max((response(f) - 1.0).abs());
                f += step_hz;
            }
            let mut f = stop_edge;
            while f < sr_in / 2.0 {
                stop = stop.max(response(f));
                f += step_hz;
            }
        }
        (pass, stop)
    }

    #[test]
    fn downsampling_kernel_meets_its_design_bands() {
        // Passband to 100 Hz below the new Nyquist and stopband from 100 Hz
        // above it, both within 10^(-60 / 20). Kaiser's formulas are
        // approximate: 5 % allowance.
        let delta = 1.05 * 10f64.powf(-STOPBAND_DB / 20.0);
        for (sr_in, sr_out) in [
            (16000.0, 11000.0),
            (44100.0, 11000.0),
            (48000.0, 11000.0),
            (44100.0, 10000.0),
        ] {
            let (pass, stop) = band_errors(sr_in, sr_out, 5.0);
            assert!(
                pass <= delta && stop <= delta,
                "{sr_in} -> {sr_out}: passband {pass:e}, stopband {stop:e}"
            );
        }
    }

    #[test]
    fn resample_preserves_in_band_sine() {
        let sr_in = 44100.0;
        let s: Vec<f64> = (0..44100)
            .map(|i| (2.0 * std::f64::consts::PI * 1000.0 * i as f64 / sr_in).sin())
            .collect();
        let out = resample(&s, sr_in, 11000.0);
        assert!((out.len() as i64 - 11000).abs() <= 1);
        // RMS of a unit sine: 0.707.
        let mid = &out[2000..9000];
        let rms = (mid.iter().map(|v| v * v).sum::<f64>() / mid.len() as f64).sqrt();
        assert!((rms - 0.7071).abs() < 0.02, "rms {rms}");
    }

    #[test]
    fn resample_removes_out_of_band_energy() {
        let sr_in = 44100.0;
        // 8 kHz sine is above the 5.5 kHz Nyquist of the target rate.
        let s: Vec<f64> = (0..44100)
            .map(|i| (2.0 * std::f64::consts::PI * 8000.0 * i as f64 / sr_in).sin())
            .collect();
        let out = resample(&s, sr_in, 11000.0);
        let mid = &out[2000..9000];
        let rms = (mid.iter().map(|v| v * v).sum::<f64>() / mid.len() as f64).sqrt();
        assert!(rms < 0.02, "rms {rms}");
    }

    #[test]
    fn downsampling_preserves_passband_and_rejects_aliases_across_input_rates() {
        for sr in [16000, 44100, 48000, 96000, 192000] {
            for (frequency, wanted_rms, tolerance) in [
                (4500.0, std::f64::consts::FRAC_1_SQRT_2, 0.005),
                (5700.0, 0.0, 0.005),
            ] {
                let s: Vec<f64> = (0..sr / 4)
                    .map(|i| (2.0 * std::f64::consts::PI * frequency * i as f64 / sr as f64).sin())
                    .collect();
                let out = resample(&s, sr as f64, 11000.0);
                let interior = &out[200..out.len() - 200];
                let rms =
                    (interior.iter().map(|v| v * v).sum::<f64>() / interior.len() as f64).sqrt();
                assert!(
                    (rms - wanted_rms).abs() < tolerance,
                    "{frequency} Hz at {sr} samples/s: RMS {rms}"
                );
            }
        }
    }

    #[test]
    fn resampling_preserves_constant_interiors_exactly_across_phases() {
        // 44,101 Hz has too many phases for a table; 8 kHz interpolates.
        for sr in [8000, 11000, 16000, 44100, 44101, 48000, 96000, 192000] {
            for level in [0.375, 0.1, -0.12345678, 1e-12] {
                let out = resample(&vec![level; sr / 10], sr as f64, 11000.0);
                assert!(
                    out[100..out.len() - 100].iter().all(|v| *v == level),
                    "constant {level} at {sr} samples/s acquired variation"
                );
            }
        }
    }

    #[test]
    fn resampling_boundaries_retain_zero_padding() {
        for sr in [16000, 44100, 44101] {
            let signal = vec![0.375; sr / 50];
            let original = resample(&signal, sr as f64, 11000.0);
            // A one-second shift of the input is 11,000 output samples.
            let mut padded = vec![0.0; sr];
            padded.extend_from_slice(&signal);
            padded.resize(padded.len() + sr, 0.0);
            let reference = resample(&padded, sr as f64, 11000.0);
            for (a, b) in original.iter().zip(&reference[11000..]) {
                assert!((a - b).abs() < 1e-10, "boundary at {sr}: {a} vs {b}");
            }
            assert!(
                original[0] < signal[0],
                "boundary must not extend the constant level"
            );
        }
    }

    #[test]
    fn silent_interval_after_nonzero_audio_has_no_formant_candidates() {
        let params = FormantParams {
            max_bandwidth_hz: f64::INFINITY,
            ..Default::default()
        };
        for sr in [11000, 16000, 44100, 44101, 48000, 96000, 192000] {
            let mut signal = vec![0.0; sr as usize / 2];
            signal[sr as usize / 10..sr as usize / 5].fill(0.25);
            let track = track_formants(&signal, sr, &params);
            // Frames wholly in the zeros, beyond the window and the resampling
            // kernel. The last 60 ms are left out for their transients.
            let interior: Vec<_> = track
                .frames
                .iter()
                .filter(|frame| (0.30..=0.44).contains(&frame.time_s))
                .collect();
            assert!(!interior.is_empty());
            assert!(
                interior.iter().all(|frame| frame.formants_hz.is_empty()),
                "silent interval at {sr} samples/s produced candidates"
            );
        }
    }

    #[test]
    fn dc_input_does_not_turn_resampling_roundoff_into_formants() {
        for sr in [16000, 44100, 48000, 96000, 192000] {
            let track = track_formants(&vec![0.1; sr as usize / 5], sr, &Default::default());
            assert!(!track.frames.is_empty());
            assert!(
                track
                    .frames
                    .iter()
                    .all(|frame| frame.formants_hz.is_empty()),
                "constant signal at {sr} samples/s produced formants"
            );
        }
    }

    #[test]
    fn burg_recovers_ar2_coefficients() {
        // AR(2): x[n] = 1.5 x[n-1] - 0.9 x[n-2] + e[n], e = unit impulse.
        let mut x = vec![0.0f64; 2048];
        x[2] = 1.0;
        for n in 3..x.len() {
            x[n] = 1.5 * x[n - 1] - 0.9 * x[n - 2];
        }
        let a = burg(&x, 2);
        // Prediction polynomial 1 + a1 z^-1 + a2 z^-2 should be 1 - 1.5 + 0.9.
        assert!((a[0] + 1.5).abs() < 0.01, "a1 = {}", a[0]);
        assert!((a[1] - 0.9).abs() < 0.01, "a2 = {}", a[1]);
    }

    #[test]
    fn poly_roots_solves_known_quartic() {
        // (z^2 + 1)(z - 2)(z + 3) = z^4 + z^3 - 5 z^2 + z - 6
        let roots = poly_roots(&[1.0, -5.0, 1.0, -6.0]);
        let mut mods: Vec<(f64, f64)> = roots.iter().map(|z| (z.re, z.im)).collect();
        mods.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap());
        let near =
            |z: (f64, f64), re: f64, im: f64| (z.0 - re).abs() < 1e-6 && (z.1 - im).abs() < 1e-6;
        assert!(near(mods[0], -3.0, 0.0));
        assert!(near(mods[3], 2.0, 0.0));
        assert!(mods[1].1.abs() > 0.999 && mods[1].0.abs() < 1e-6);
    }

    fn polynomial_from_resonances(
        frequencies: &[f64],
        bandwidth: f64,
    ) -> (Vec<f64>, Vec<Complex64>) {
        let radius = (-std::f64::consts::PI * bandwidth / 11000.0).exp();
        let mut coefficients = vec![1.0];
        let mut roots = Vec::new();
        for &frequency in frequencies {
            let root =
                Complex64::from_polar(radius, 2.0 * std::f64::consts::PI * frequency / 11000.0);
            roots.extend([root, root.conj()]);
            let quadratic = [1.0, -2.0 * root.re, radius * radius];
            let mut product = vec![0.0; coefficients.len() + 2];
            for (i, a) in coefficients.iter().enumerate() {
                for (j, b) in quadratic.iter().enumerate() {
                    product[i + j] += a * b;
                }
            }
            coefficients = product;
        }
        (coefficients[1..].to_vec(), roots)
    }

    #[test]
    fn checked_roots_recover_separated_and_close_resonance_controls() {
        for (frequencies, bandwidth) in [
            ([500.0, 1500.0, 2500.0, 3500.0, 4500.0], 100.0),
            ([500.0, 510.0, 2500.0, 2510.0, 4500.0], 20.0),
        ] {
            let (coefficients, expected) = polynomial_from_resonances(&frequencies, bandwidth);
            let result = checked_poly_roots(&coefficients).unwrap();
            assert_eq!(result.roots.len(), 10);
            assert_eq!(result.roots.iter().filter(|z| z.im > 0.0).count(), 5);
            for root in expected {
                let distance = result
                    .roots
                    .iter()
                    .map(|got| (got - root).norm())
                    .fold(f64::INFINITY, f64::min);
                assert!(distance < 1e-10, "root distance {distance}");
            }
            assert_eq!(result.diagnostics.unpaired_nonreal_roots, 0);
            assert!(result.diagnostics.iterations < ROOT_ITERATIONS);
        }
    }

    #[test]
    fn unresolved_low_frequency_cluster_is_rejected() {
        let (coefficients, _) = polynomial_from_resonances(&[50.0, 70.0, 90.0, 110.0, 130.0], 10.0);
        let failure = checked_poly_roots(&coefficients).unwrap_err();
        assert_eq!(failure.reason, RootFailureReason::DidNotConverge);
        assert_eq!(failure.diagnostics.iterations, ROOT_ITERATIONS);
        assert!(failure.diagnostics.max_relative_step.unwrap() > ROOT_STEP_TOLERANCE);
        // Small residuals do not make the set valid.
        assert!(failure.diagnostics.max_relative_residual.unwrap() < 1e-10);
        assert!(poly_roots(&coefficients).is_empty());
    }

    #[test]
    fn checked_roots_reject_nonfinite_coefficients() {
        for value in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
            let failure = checked_poly_roots(&[value, 1.0]).unwrap_err();
            assert_eq!(failure.reason, RootFailureReason::NonFiniteCoefficients);
            assert_eq!(failure.diagnostics.iterations, 0);
            assert!(poly_roots(&[value, 1.0]).is_empty());
        }
    }

    #[test]
    fn finite_coefficients_that_overflow_iteration_are_rejected() {
        let failure = checked_poly_roots(&[f64::MAX, f64::MAX]).unwrap_err();
        assert_eq!(failure.reason, RootFailureReason::NonFiniteIteration);
        assert!(poly_roots(&[f64::MAX, f64::MAX]).is_empty());
    }

    #[test]
    fn checked_roots_handle_constant_and_linear_polynomials() {
        assert!(checked_poly_roots(&[]).unwrap().roots.is_empty());
        assert_eq!(
            checked_poly_roots(&[0.0]).unwrap().roots,
            [Complex64::new(0.0, 0.0)]
        );
        assert_eq!(
            checked_poly_roots(&[-2.0]).unwrap().roots,
            [Complex64::new(2.0, 0.0)]
        );
    }

    #[test]
    fn zero_residual_duplicate_roots_do_not_represent_the_polynomial() {
        let mut diagnostics = RootDiagnostics::default();
        inspect_roots(
            &[0.0, -1.0],
            &[Complex64::new(1.0, 0.0); 2],
            &mut diagnostics,
        );
        assert_eq!(diagnostics.max_relative_residual, Some(0.0));
        assert_eq!(diagnostics.max_conjugate_mismatch, Some(0.0));
        assert_eq!(
            root_validation_failure(2, &diagnostics),
            Some(RootFailureReason::InconsistentPolynomial)
        );
    }

    #[test]
    fn conjugate_matching_cannot_reuse_a_partner() {
        let i = Complex64::new(0.0, 1.0);
        let mut diagnostics = RootDiagnostics::default();
        inspect_roots(&[0.0, 2.0, 0.0, 1.0], &[i, i, i, -i], &mut diagnostics);
        assert_eq!(diagnostics.max_relative_residual, Some(0.0));
        assert_eq!(diagnostics.unpaired_nonreal_roots, 2);
        assert_eq!(
            root_validation_failure(4, &diagnostics),
            Some(RootFailureReason::UnpairedConjugates)
        );
    }

    #[test]
    fn residual_check_rejects_inexact_roots() {
        let mut diagnostics = RootDiagnostics::default();
        inspect_roots(
            &[0.0, -1.0],
            &[Complex64::new(1.01, 0.0), Complex64::new(-1.01, 0.0)],
            &mut diagnostics,
        );
        assert_eq!(
            root_validation_failure(2, &diagnostics),
            Some(RootFailureReason::ResidualTooLarge)
        );
        assert_eq!(
            root_validation_failure(2, &RootDiagnostics::default()),
            Some(RootFailureReason::NonFiniteValidation)
        );
    }

    /// Impulse train through second-order resonators.
    fn synth_vowel(f0: f64, formants: &[(f64, f64)], sr: f64, dur_s: f64) -> Vec<f64> {
        let n = (sr * dur_s) as usize;
        let period = (sr / f0).round() as usize;
        let mut x: Vec<f64> = (0..n)
            .map(|i| if i % period == 0 { 1.0 } else { 0.0 })
            .collect();
        for &(freq, bw) in formants {
            let r = (-std::f64::consts::PI * bw / sr).exp();
            let theta = 2.0 * std::f64::consts::PI * freq / sr;
            let (b1, b2) = (2.0 * r * theta.cos(), -r * r);
            let mut y = vec![0.0f64; n];
            for i in 0..n {
                let mut v = x[i];
                if i >= 1 {
                    v += b1 * y[i - 1];
                }
                if i >= 2 {
                    v += b2 * y[i - 2];
                }
                y[i] = v;
            }
            x = y;
        }
        // Speech-like level.
        let peak = x.iter().fold(0.0f64, |m, v| m.max(v.abs()));
        x.iter().map(|v| v / peak * 0.3).collect()
    }

    fn median(mut v: Vec<f64>) -> f64 {
        v.sort_by(|a, b| a.partial_cmp(b).unwrap());
        v[v.len() / 2]
    }

    /// Five formants asked of three resonances give wide poles between them,
    /// which the filter drops.
    fn filtered() -> FormantParams {
        FormantParams {
            max_bandwidth_hz: MAX_BANDWIDTH_HZ,
            ..Default::default()
        }
    }

    #[test]
    fn recovers_formants_of_synthetic_vowel_a() {
        // /a/ at F0 120.
        let truth = [(700.0, 80.0), (1220.0, 90.0), (2600.0, 120.0)];
        let s = synth_vowel(120.0, &truth, 16000.0, 0.5);
        let t = track_formants(&s, 16000, &filtered());
        assert!(t.frames.len() > 30);
        for (fi, &(truth_f, _)) in truth.iter().enumerate() {
            let got: Vec<f64> = t
                .frames
                .iter()
                .filter(|fr| fr.formants_hz.len() > fi)
                .map(|fr| fr.formants_hz[fi])
                .collect();
            assert!(got.len() > 30, "formant {} missing", fi + 1);
            let med = median(got);
            assert!(
                (med - truth_f).abs() < 50.0,
                "F{}: median {med}, truth {truth_f}",
                fi + 1
            );
        }
    }

    #[test]
    fn recovers_formants_of_synthetic_vowel_i_female() {
        // /i/ at F0 220.
        let truth = [(310.0, 60.0), (2790.0, 100.0), (3310.0, 140.0)];
        let s = synth_vowel(220.0, &truth, 44100.0, 0.5);
        let t = track_formants(&s, 44100, &filtered());
        let mut ok = [0usize; 3];
        let mut total = 0usize;
        for fr in &t.frames {
            if fr.formants_hz.len() < 3 {
                continue;
            }
            total += 1;
            for (fi, &(truth_f, _)) in truth.iter().enumerate() {
                // Wider for F1: LPC pulls it toward the nearest harmonic.
                let tol = if fi == 0 { 120.0 } else { 75.0 };
                if (fr.formants_hz[fi] - truth_f).abs() < tol {
                    ok[fi] += 1;
                }
            }
        }
        assert!(total > 30);
        for (fi, &n) in ok.iter().enumerate() {
            assert!(
                n as f64 / total as f64 > 0.8,
                "F{} within tolerance on only {n}/{total} frames",
                fi + 1
            );
        }
    }

    #[test]
    #[ignore]
    fn dump_candidates() {
        for (name, f0, truth, sr) in [
            (
                "a",
                120.0,
                [(700.0, 80.0), (1220.0, 90.0), (2600.0, 120.0)],
                16000.0,
            ),
            (
                "i",
                220.0,
                [(310.0, 60.0), (2790.0, 100.0), (3310.0, 140.0)],
                44100.0,
            ),
        ] {
            let s = synth_vowel(f0, &truth, sr, 0.5);
            let t = track_formants(&s, sr as u32, &Default::default());
            for fr in t.frames.iter().skip(20).take(3) {
                let pairs: Vec<String> = fr
                    .formants_hz
                    .iter()
                    .zip(&fr.bandwidths_hz)
                    .map(|(f, b)| format!("{f:.0}/{b:.0}"))
                    .collect();
                println!("{name}: t={:.3}: {}", fr.time_s, pairs.join("  "));
            }
        }
    }

    #[test]
    fn silence_yields_empty_frames() {
        let t = track_formants(&vec![0.0; 16000], 16000, &Default::default());
        assert!(!t.frames.is_empty());
        assert!(t.frames.iter().all(|f| f.formants_hz.is_empty()));
    }

    #[test]
    fn constant_nonzero_signal_yields_empty_interior_frames() {
        // At the analysis rate, without resampling. Pre-emphasis keeps the
        // first sample, so the first frame is left out.
        for level in [-0.375, 0.1, 0.5] {
            let t = track_formants(&vec![level; 11000], 11000, &Default::default());
            assert!(t.frames.len() > 1);
            assert!(
                t.frames.iter().skip(1).all(|f| f.formants_hz.is_empty()),
                "constant level {level} produced formants"
            );
        }
    }

    #[test]
    fn constant_nonzero_signal_without_preemphasis_yields_empty_frames() {
        let params = FormantParams {
            pre_emphasis_hz: 0.0,
            ..Default::default()
        };
        let t = track_formants(&vec![0.1; 11000], 11000, &params);
        assert!(!t.frames.is_empty());
        assert!(t.frames.iter().all(|f| f.formants_hz.is_empty()));
    }

    #[test]
    fn formants_are_invariant_to_constant_offset_after_startup() {
        let truth = [(700.0, 80.0), (1220.0, 90.0), (2600.0, 120.0)];
        let signal = synth_vowel(120.0, &truth, 11000.0, 0.5);
        let shifted: Vec<f64> = signal.iter().map(|v| v + 0.375).collect();
        let original = track_formants(&signal, 11000, &Default::default());
        let offset = track_formants(&shifted, 11000, &Default::default());
        assert_eq!(original.frames.len(), offset.frames.len());
        for (a, b) in original.frames.iter().zip(&offset.frames).skip(1) {
            assert_eq!(a.time_s, b.time_s);
            assert_eq!(a.formants_hz.len(), b.formants_hz.len());
            assert!(!a.formants_hz.is_empty());
            for (x, y) in a.formants_hz.iter().zip(&b.formants_hz) {
                assert!((x - y).abs() < 1e-5, "frequency {x} vs {y}");
            }
            for (x, y) in a.bandwidths_hz.iter().zip(&b.bandwidths_hz) {
                assert!((x - y).abs() < 1e-5, "bandwidth {x} vs {y}");
            }
        }
    }

    #[test]
    fn very_quiet_vowel_retains_formant_candidates() {
        let truth = [(700.0, 80.0), (1220.0, 90.0), (2600.0, 120.0)];
        let params = FormantParams {
            max_bandwidth_hz: f64::INFINITY,
            ..Default::default()
        };
        for sr in [44100, 44101] {
            let signal = synth_vowel(120.0, &truth, sr as f64, 0.5);
            let quiet: Vec<f64> = signal.iter().map(|value| value * 1e-12).collect();
            let original = track_formants(&signal, sr, &params);
            let attenuated = track_formants(&quiet, sr, &params);
            assert_eq!(original.frames.len(), attenuated.frames.len());
            let mut compared = 0;
            for (a, b) in original.frames.iter().zip(&attenuated.frames) {
                if !(0.1..=0.4).contains(&a.time_s) {
                    continue;
                }
                compared += 1;
                assert!(a.formants_hz.len() >= 3);
                assert_eq!(a.formants_hz.len(), b.formants_hz.len());
                for (x, y) in a.formants_hz.iter().zip(&b.formants_hz) {
                    assert!((x - y).abs() < 1e-6, "frequency {x} vs {y} at {sr}");
                }
                for (x, y) in a.bandwidths_hz.iter().zip(&b.bandwidths_hz) {
                    assert!((x - y).abs() < 1e-6, "bandwidth {x} vs {y} at {sr}");
                }
            }
            assert!(compared >= 25);
        }
    }

    #[test]
    fn reciprocal_pole_radii_have_equal_positive_bandwidths() {
        let sample_rate = 11000.0;
        let frequency = 1700.0;
        let bandwidth = 250.0;
        let angle = 2.0 * std::f64::consts::PI * frequency / sample_rate;
        let radius = (-std::f64::consts::PI * bandwidth / sample_rate).exp();
        for r in [radius, 1.0 / radius] {
            let (f, b) = formant_from_root(Complex64::from_polar(r, angle), sample_rate);
            assert!((f - frequency).abs() < 1e-9, "frequency {f}");
            assert!((b - bandwidth).abs() < 1e-9, "bandwidth {b}");
            assert!(b > 0.0);
        }
    }

    #[test]
    fn unit_circle_pole_has_zero_bandwidth() {
        let (frequency, bandwidth) = formant_from_root(Complex64::new(0.0, 1.0), 11000.0);
        assert!((frequency - 2750.0).abs() < 1e-9);
        assert_eq!(bandwidth, 0.0);
    }

    #[test]
    fn default_grid_is_unchanged() {
        // Hop rounded to 69 samples at 11 kHz; first centre half a 50 ms window in.
        let params = FormantParams {
            time_step_s: 0.00625,
            ..Default::default()
        };
        let signal: Vec<f64> = (0..192000).map(|i| ((i * 7919) % 1013) as f64 / 1013.0 - 0.5).collect();
        let track = track_formants(&signal, 48000, &params);
        assert_eq!(track.frames.len(), 630);
        assert!((track.frames[0].time_s - 0.025).abs() < 1e-12);
        assert!((track.frames[1].time_s - track.frames[0].time_s - 69.0 / 11000.0).abs() < 1e-12);
    }

    fn hash_noise(n: usize) -> Vec<f64> {
        (0..n)
            .map(|i| ((i * 7919) % 1013) as f64 / 1013.0 - 0.5)
            .collect()
    }

    fn praat_params(time_step_s: f64, ceiling_hz: f64, window_s: f64) -> FormantParams {
        FormantParams {
            time_step_s,
            ceiling_hz,
            window_s,
            praat_grid: true,
            ..Default::default()
        }
    }

    #[test]
    fn default_grid_values_are_pinned() {
        assert!(!FormantParams::default().praat_grid);
        let t = track_formants(&hash_noise(8000), 16000, &Default::default());
        assert_eq!(t.frames.len(), 46);
        for (k, time, f1, f3, b1) in [
            (0, 0.025, 1442.2359909842794, 2921.081983304894, 96.94643202338122),
            (20, 0.225, 1440.8879622453003, 2921.9334780237605, 105.53625597815662),
            (45, 0.475, 1440.3880415392057, 2922.2213506201288, 108.74227865396618),
        ] {
            let f = &t.frames[k];
            assert!((f.time_s - time).abs() < 1e-12);
            assert!((f.formants_hz[0] - f1).abs() < 1e-6);
            assert!((f.formants_hz[2] - f3).abs() < 1e-6);
            assert!((f.bandwidths_hz[0] - b1).abs() < 1e-6);
        }
    }

    #[test]
    fn praat_grid_has_the_frames_measured_in_praat() {
        // Praat 6.1.38 and 7.0: frames, first time, step. The last five
        // recordings are about as long as the window or shorter.
        for (n, sr, step, ceiling, window, count, first, dx) in [
            (11000, 11000, 0.01, 5500.0, 0.025, 95, 0.030000000000, 0.01),
            (22000, 11000, 0.01, 5500.0, 0.025, 195, 0.030000000000, 0.01),
            (44100, 44100, 0.01, 5000.0, 0.025, 96, 0.025000000000, 0.01),
            (44100, 44100, 0.01, 5500.0, 0.025, 95, 0.030000000000, 0.01),
            (16013, 16000, 0.0, 5500.0, 0.025, 153, 0.025406250000, 0.00625),
            (8000, 8000, 0.005, 5500.0, 0.02, 192, 0.022500000000, 0.005),
            (48000, 48000, 0.0001, 5433.5, 0.03, 9400, 0.030050000000, 0.0001),
            (96123, 96000, 0.0071, 8000.0, 0.0123, 138, 0.014290625000, 0.0071),
            (11007, 11000, 2.0, 5500.0, 0.025, 1, 0.500318181818, 2.0),
            (551, 11000, 0.01, 5500.0, 0.025, 1, 0.025045454545, 0.01),
            (550, 11000, 0.01, 5500.0, 0.025, 1, 0.025045454545, 0.01),
            (549, 11000, 0.01, 5500.0, 0.025, 1, 0.025000000000, 0.01),
            (1000, 44100, 0.01, 5000.0, 0.025, 1, 0.011387868481, 0.01),
            (3, 44100, 0.01, 5500.0, 0.025, 1, 0.000079468151, 0.01),
        ] {
            let t = track_formants(&vec![0.0; n], sr, &praat_params(step, ceiling, window));
            assert_eq!(t.frames.len(), count, "{n} samples at {sr} Hz, step {step}");
            for (i, f) in t.frames.iter().enumerate() {
                assert!((f.time_s - first - i as f64 * dx).abs() < 1e-9, "{n} at {sr}");
            }
        }
    }

    #[test]
    fn praat_grid_values_match_praat() {
        // Praat 6.1.38 at the analysis rate: samples, window, frame, F1, F2,
        // B1. The second window spans an odd number of samples; the last two
        // recordings are not longer than it.
        for (n, window, k, f1, f2, b1) in [
            (1201, 0.025, 0, 997.924705, 2008.837099, 78.442542),
            (1201, 0.025, 1, 998.068278, 2008.541140, 76.348936),
            (1201, 0.025, 5, 998.502851, 2007.764573, 70.776260),
            (1201, 0.02505, 0, 997.903529, 2008.859124, 78.546223),
            (1201, 0.02505, 3, 998.033710, 2008.600374, 76.704896),
            (1201, 0.02505, 5, 998.467038, 2007.808174, 71.036961),
            (400, 0.025, 0, 1000.996650, 2008.067153, 85.762314),
            (550, 0.025, 0, 999.576973, 2006.309190, 60.127823),
        ] {
            let t = track_formants(&hash_noise(n), 11000, &praat_params(0.01, 5500.0, window));
            assert_eq!(t.frames.len(), if n == 1201 { 6 } else { 1 });
            let f = &t.frames[k];
            for (got, want) in [
                (f.formants_hz[0], f1),
                (f.formants_hz[1], f2),
                (f.bandwidths_hz[0], b1),
            ] {
                assert!((got - want).abs() < 2e-6, "{n} {window} {k}: {got} vs {want}");
            }
        }
    }

    #[test]
    fn praat_grid_cuts_only_short_recordings() {
        // 550-sample windows, 110-sample steps.
        let grid = |n| CentredGrid::new(n, 11000.0, 11000.0, &praat_params(0.01, 5500.0, 0.025)).unwrap();
        let g = grid(550 + 3 * 110);
        assert_eq!(g.count, 4);
        assert_eq!((g.frame(0).0, g.frame(0).1), (0, 550));
        assert_eq!((g.frame(3).0, g.frame(3).1), (330, 550));
        let g = grid(400);
        assert_eq!((g.count, g.frame(0).0, g.frame(0).1), (1, 0, 400));
    }

    #[test]
    fn praat_grid_frames_too_short_for_the_model() {
        // Praat refuses a window of 10 samples for 10 coefficients.
        let s = hash_noise(3000);
        let window = |samples: f64| praat_params(0.01, 5500.0, samples / 22000.0);
        assert!(track_formants(&s, 11000, &window(10.5)).frames.is_empty());
        assert!(!track_formants(&s, 11000, &window(11.5)).frames.is_empty());
        // Ten samples: a frame, but no fit. Eleven: Praat's four formants.
        let p = praat_params(0.01, 5500.0, 0.025);
        let t = track_formants(&s[..10], 11000, &p);
        assert_eq!(t.frames.len(), 1);
        assert!(t.frames[0].formants_hz.is_empty());
        let t = track_formants(&s[..11], 11000, &p);
        assert_eq!(t.frames[0].formants_hz.len(), 4);
        assert!((t.frames[0].formants_hz[0] - 1562.319344).abs() < 2e-6);
        // No sample left at the analysis rate, or none to begin with.
        assert!(track_formants(&s[..2], 44100, &p).frames.is_empty());
        assert!(track_formants(&[], 44100, &p).frames.is_empty());
    }

    #[test]
    fn complex_finiteness_covers_both_parts_and_the_modulus() {
        assert!(complex_is_finite(Complex64::new(1.0, -2.0)));
        assert!(!complex_is_finite(Complex64::new(1.0, f64::INFINITY)));
        assert!(!complex_is_finite(Complex64::new(f64::NAN, 0.0)));
        // Finite parts whose modulus overflows.
        assert!(!complex_is_finite(Complex64::new(1.5e308, 1.5e308)));
    }

    #[test]
    fn residual_is_relative_to_the_absolute_value_horner_sum() {
        // |p(z)| / sum |c_i| |z|^i for p = z^2 - 1 at z = +-1.01.
        let mut d = RootDiagnostics::default();
        inspect_roots(
            &[0.0, -1.0],
            &[Complex64::new(1.01, 0.0), Complex64::new(-1.01, 0.0)],
            &mut d,
        );
        let want = (1.01f64 * 1.01 - 1.0) / (1.01 * 1.01 + 1.0);
        assert!((d.max_relative_residual.unwrap() - want).abs() < 1e-15);
    }

    #[test]
    fn backward_error_compares_reconstructed_coefficients_relative_to_the_largest() {
        // Roots +-2.01 rebuild z^2 - 4.0401 against z^2 - 4.
        let mut d = RootDiagnostics::default();
        inspect_roots(
            &[0.0, -4.0],
            &[Complex64::new(2.01, 0.0), Complex64::new(-2.01, 0.0)],
            &mut d,
        );
        assert!((d.coefficient_backward_error.unwrap() - 0.0401 / 4.0).abs() < 1e-12);
    }

    #[test]
    fn conjugate_mismatch_is_relative_to_the_larger_modulus() {
        let mut d = RootDiagnostics::default();
        let roots = [Complex64::new(1.0, 1.0), Complex64::new(1.0, -1.0001)];
        inspect_roots(&[-2.0, 2.0], &roots, &mut d);
        let want = 1e-4 / roots[1].norm();
        assert!((d.max_conjugate_mismatch.unwrap() - want).abs() < 1e-12);
        assert_eq!(d.unpaired_nonreal_roots, 0);
    }

    #[test]
    fn real_root_test_scales_with_the_root_modulus() {
        // 1e-11 imaginary dust on a root of modulus 10 is within 8e-12 * 10.
        let mut d = RootDiagnostics::default();
        inspect_roots(&[-10.0], &[Complex64::new(10.0, 1e-11)], &mut d);
        assert_eq!(d.unpaired_nonreal_roots, 0);
    }

    #[test]
    fn overflowing_residual_scale_is_reported_as_nonfinite() {
        // z (z - 2e200): the Horner scale at z = 2e200 overflows.
        let mut d = RootDiagnostics::default();
        inspect_roots(
            &[-2e200, 0.0],
            &[Complex64::new(0.0, 0.0), Complex64::new(2e200, 0.0)],
            &mut d,
        );
        assert_eq!(d.max_relative_residual, Some(f64::INFINITY));
        assert_eq!(
            root_validation_failure(2, &d),
            Some(RootFailureReason::NonFiniteValidation)
        );
    }

    #[test]
    fn validation_allowances_scale_with_degree() {
        let eps = f64::EPSILON;
        let diag = |residual: f64, conj: f64, unpaired: usize, coeff: f64| RootDiagnostics {
            max_relative_residual: Some(residual),
            max_conjugate_mismatch: Some(conj),
            unpaired_nonreal_roots: unpaired,
            coefficient_backward_error: Some(coeff),
            ..Default::default()
        };
        // Half of the 64 n eps and 64 n^2 eps allowances passes at degree 10.
        assert_eq!(
            root_validation_failure(10, &diag(320.0 * eps, 0.0, 0, 3200.0 * eps)),
            None
        );
        assert_eq!(
            root_validation_failure(10, &diag(1e-9, 0.0, 0, 0.0)),
            Some(RootFailureReason::ResidualTooLarge)
        );
        assert_eq!(
            root_validation_failure(10, &diag(0.0, 0.0, 0, 1e-9)),
            Some(RootFailureReason::InconsistentPolynomial)
        );
        let tol = ROOT_CONJUGATE_TOLERANCE;
        assert_eq!(
            root_validation_failure(10, &diag(0.0, 0.5 * tol, 0, 0.0)),
            None
        );
        for (conj, unpaired) in [(2.0 * tol, 0), (0.0, 1), (f64::NAN, 0)] {
            assert_eq!(
                root_validation_failure(10, &diag(0.0, conj, unpaired, 0.0)),
                Some(RootFailureReason::UnpairedConjugates),
                "{conj} {unpaired}"
            );
        }
        assert_eq!(
            root_validation_failure(10, &diag(0.0, 0.0, 0, f64::INFINITY)),
            Some(RootFailureReason::NonFiniteValidation)
        );
    }

    #[test]
    fn gaussian_window_values() {
        // ((exp(-12 x^2) - e^-12) / (1 - e^-12)) over x in [-1, 1].
        let w = gaussian_window(101);
        assert_eq!(w[0], 0.0);
        assert_eq!(w[100], 0.0);
        assert_eq!(w[50], 1.0);
        let e12 = (-12.0f64).exp();
        let quarter = ((-3.0f64).exp() - e12) / (1.0 - e12);
        assert!((w[25] - quarter).abs() < 1e-15 && (w[75] - quarter).abs() < 1e-15);
        for i in 0..101 {
            assert!((w[i] - w[100 - i]).abs() < 1e-15);
        }
    }

    #[test]
    fn burg_of_a_constant_is_the_first_difference_predictor() {
        // x[n] = x[n-1] exactly: A(z) = 1 - z^-1, and the order-2 stage
        // meets zero error energy.
        let a = burg(&[0.3; 32], 2);
        assert_eq!(a, vec![-1.0, 0.0]);
        assert_eq!(burg(&[0.0; 16], 3), vec![0.0; 3]);
        assert!(burg(&[1.0, 2.0], 0).is_empty());
    }

    #[test]
    fn resampling_at_equal_rates_is_the_identity() {
        let x: Vec<f64> = (0..500)
            .map(|i| ((i * 7919) % 1013) as f64 / 1013.0 - 0.5)
            .collect();
        assert_eq!(resample(&x, 11000.0, 11000.0), x);
        assert_eq!(resample(&x, 16000.0, 16000.0), x);
    }

    #[test]
    fn decimal_rates_place_samples_as_the_generic_resampler() {
        // A 0.6 Hz rate offset adds 4 ns per output sample.
        let x: Vec<f64> = (0..20000)
            .map(|i| (2.0 * std::f64::consts::PI * 1000.0 * i as f64 / 44100.0).sin())
            .collect();
        for (sr_in, sr_out) in [(44100.0, 11000.6), (44100.6, 11000.0)] {
            let n_out = ((x.len() as f64) * sr_out / sr_in).floor() as usize;
            let want =
                resample_generic(&x, sr_in, sr_out, &Kernel::for_rates(sr_in, sr_out), 0.0, n_out);
            let got = resample(&x, sr_in, sr_out);
            assert_eq!(got.len(), want.len());
            for (a, b) in got.iter().zip(&want) {
                assert!((a - b).abs() < 1e-9, "{sr_in} -> {sr_out}: {a} vs {b}");
            }
        }
    }

    #[test]
    fn resampling_can_start_between_input_samples() {
        // Polyphase and generic path, up and down, before and after sample 0.
        let tone = |i: f64| (2.0 * std::f64::consts::PI * 0.02 * i).sin();
        let x: Vec<f64> = (0..6000).map(|i| tone(i as f64)).collect();
        for (sr_in, sr_out) in [(44100.0, 11000.0), (44100.0, 11000.6), (8000.0, 11000.0)] {
            for first in [-0.3, 1.7] {
                let y = resample_from(&x, sr_in, sr_out, first, 1000);
                for (k, v) in y.iter().enumerate().skip(400) {
                    let want = tone(first + k as f64 * sr_in / sr_out);
                    assert!((v - want).abs() < 2e-3, "{sr_out} {first} {k}: {v} vs {want}");
                }
            }
        }
    }

    #[test]
    fn short_frames_on_the_default_grid_do_not_panic() {
        // 0.4 ms window at 11 kHz: 9-sample frames against LPC order 10.
        let s: Vec<f64> = (0..16000)
            .map(|i| ((i * 7919) % 1013) as f64 / 1013.0 - 0.5)
            .collect();
        for params in [
            FormantParams {
                window_s: 0.0004,
                ..Default::default()
            },
            FormantParams {
                max_formants: 300,
                ..Default::default()
            },
        ] {
            let t = track_formants(&s, 16000, &params);
            assert!(t.frames.iter().all(|f| f.formants_hz.is_empty()));
        }
    }
}
