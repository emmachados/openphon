//! Sinc interpolation between samples, for pitch candidates and pulses.

use std::f64::consts::PI;

/// Half-width in samples of the windowed-sinc kernel.
pub(crate) const SINC_DEPTH: usize = 32;

/// `y` at fractional index `x`, by sinc interpolation with a raised cosine
/// window [`SINC_DEPTH`] samples a side, narrowed near the ends.
pub(crate) fn sinc_at(y: &[f64], x: f64) -> f64 {
    let i = x.floor() as usize;
    let frac = x - i as f64;
    if frac == 0.0 {
        return y[i];
    }
    let depth = SINC_DEPTH.min(i + 1).min(y.len() - 1 - i);
    let width = depth as f64 + 0.5;
    // sin(pi (x - k)) alternates in sign with k and the window's cosine
    // advances by a fixed angle, so both come from recurrences. The smaller of
    // f and 1 - f keeps the sine accurate just below a sample.
    let s0 = (PI * frac.min(1.0 - frac)).sin();
    let (step_c, step_s) = ((PI / width).cos(), (PI / width).sin());
    let mut acc = 0.0;
    for (dir, first, mut sign) in [(1.0f64, i, 1.0f64), (-1.0, i + 1, -1.0)] {
        let d0 = x - first as f64;
        let (mut c, mut s) = ((PI * d0 / width).cos(), (PI * d0 / width).sin());
        for j in 0..depth {
            let k = if dir > 0.0 { first - j } else { first + j };
            let d = x - k as f64;
            acc += y[k] * sign * s0 / (PI * d) * 0.5 * (1.0 + c);
            sign = -sign;
            // Angle pi * d / width grows by dir * pi / width per tap.
            (c, s) = (c * step_c - dir * s * step_s, s * step_c + dir * c * step_s);
        }
    }
    acc
}

/// Position and value of the extremum of `y` next to index `i`, a minimum for
/// `sign` 1 and a maximum for -1: a parabola through the samples, then two
/// through the interpolated curve. End samples are returned as they are.
pub(crate) fn refine_extremum(y: &[f64], i: usize, sign: f64) -> (f64, f64) {
    if i == 0 || i + 1 >= y.len() {
        return (i as f64, y[i]);
    }
    let (a, b, c) = (sign * y[i - 1], sign * y[i], sign * y[i + 1]);
    let denom = a - 2.0 * b + c;
    let mut x = i as f64;
    if denom > 1e-12 {
        x += (0.5 * (a - c) / denom).clamp(-0.5, 0.5);
    }
    let f = |x: f64| sign * sinc_at(y, x);
    for h in [0.1, 0.01] {
        let (a, b, c) = (f(x - h), f(x), f(x + h));
        let denom = a - 2.0 * b + c;
        if denom > 0.0 {
            x += (0.5 * h * (a - c) / denom).clamp(-h, h);
        }
    }
    (x, sinc_at(y, x))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interpolation_recovers_an_extremum_between_samples() {
        let y: Vec<f64> = (0..120)
            .map(|k| 1.0 - (2.0 * PI * (k as f64 - 50.3) / 20.0).cos())
            .collect();
        let x = 61.7;
        let truth = 1.0 - (2.0 * PI * (x - 50.3) / 20.0).cos();
        assert!((sinc_at(&y, x) - truth).abs() < 1e-4);
        let (at, value) = refine_extremum(&y, 50, 1.0);
        assert!((at - 50.3).abs() < 1e-3, "at {at}");
        assert!(value.abs() < 1e-4, "value {value}");
        let neg: Vec<f64> = y.iter().map(|v| -v).collect();
        let (at, value) = refine_extremum(&neg, 50, -1.0);
        assert!((at - 50.3).abs() < 1e-3 && value.abs() < 1e-4);
    }

    #[test]
    fn interpolation_next_to_a_sample_returns_the_sample() {
        let mut y = vec![0.0; 400];
        y[150] = 0.6;
        for x in [150.0 - 1e-13, 150.0 + 1e-13, 149.999_999_999_999_94] {
            assert!((sinc_at(&y, x) - 0.6).abs() < 1e-12, "{x}");
        }
        let (at, value) = refine_extremum(&y, 150, -1.0);
        assert!((at - 150.0).abs() < 1e-9 && (value - 0.6).abs() < 1e-12);
    }
}
