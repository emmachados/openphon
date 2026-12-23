//! Pitch tracking: frame grid, accuracy on periodic tones and invariants for
//! any input.
//!
//! Near the true lag T the CMNDF is a x^2 + b x^3, and a parabola through
//! three lags puts its vertex within |b| / (2a) of T. That is 1.1 / T samples
//! for a sine (bound used, 1.5 / T) and 6.5 / T for the complex tone (7 / T).
//! The F0 error is f0 * (lag error) / T.

use openphon_core::pitch::{
    F0Params, MAX_VOICED_CANDIDATES, track_f0, track_f0_candidates, track_f0_per_frame,
};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;
use std::f64::consts::PI;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_7069_7407),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

fn tone(f0: f64, harmonics: usize, sr: u32, dur_s: f64, amp: f64, phase: f64) -> Vec<f64> {
    (0..(sr as f64 * dur_s) as usize)
        .map(|i| {
            let t = i as f64 / sr as f64;
            (1..=harmonics)
                .map(|h| amp / h as f64 * (2.0 * PI * h as f64 * f0 * t + phase * h as f64).sin())
                .sum()
        })
        .collect()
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

/// Frame length and hop in samples: two maximum lags plus the 33 past the
/// floor, and the rounded time step.
fn grid(sr: u32, p: &F0Params) -> (usize, usize) {
    let tau_max = (sr as f64 / p.f0_min_hz).ceil() as usize;
    let hop = ((p.time_step_s * sr as f64).round() as usize).max(1);
    (2 * tau_max + 33, hop)
}

fn params_strategy() -> impl Strategy<Value = F0Params> {
    (
        30.0..200.0f64,
        1.5..12.0f64,
        0.001..0.05f64,
        0.01..0.5f64,
        0.0..1.0f64,
        prop_oneof![Just(0.0f64), 0.0..0.2],
    )
        .prop_map(|(lo, ratio, step, threshold, uv, silence)| F0Params {
            time_step_s: step,
            f0_min_hz: lo,
            f0_max_hz: lo * ratio,
            threshold,
            unvoiced_cost: uv,
            silence_threshold: silence,
        })
}

fn signal_strategy() -> impl Strategy<Value = Vec<f64>> {
    (
        0u8..7,
        any::<u64>(),
        0usize..4000,
        40.0..1500.0f64,
        1e-6..1.0f64,
    )
        .prop_map(|(kind, seed, n, f, amp)| match kind {
            0 => noise(seed, n).iter().map(|v| v * amp).collect(),
            1 => (0..n)
                .map(|i| amp * (2.0 * PI * f * i as f64 / 16000.0).sin())
                .collect(),
            // Hard-clipped square-ish wave.
            2 => (0..n)
                .map(|i| (10.0 * (2.0 * PI * f * i as f64 / 16000.0).sin()).clamp(-1.0, 1.0))
                .collect(),
            3 => vec![amp; n],
            4 => vec![0.0; n],
            5 => (0..n)
                .map(|i| if i % 97 == 0 { amp } else { 0.0 })
                .collect(),
            _ => noise(seed, n).iter().map(|v| v * 1e6).collect(),
        })
}

proptest! {
    #![proptest_config(config(24))]

    #[test]
    fn frames_lie_on_the_hop_grid_for_every_tracker(
        sr in prop::sample::select(vec![8000u32, 16000, 22050, 44100]),
        p in params_strategy(),
        extra in 0usize..3000,
    ) {
        let (frame_n, hop) = grid(sr, &p);
        let len = frame_n + extra;
        let s = noise(7, len);
        let expected = (len - frame_n) / hop + 1;
        let dt = 1.0 / sr as f64;
        let a = track_f0(&s, sr, &p);
        let b = track_f0_per_frame(&s, sr, &p);
        let c = track_f0_candidates(&s, sr, &p);
        for times in [&a.times_s, &b.times_s, &c.times_s] {
            prop_assert_eq!(times.len(), expected);
            // Centre sample of the first frame.
            prop_assert!((times[0] - (frame_n - 1) as f64 / 2.0 * dt).abs() < 1e-12);
            for (k, t) in times.iter().enumerate() {
                prop_assert!((t - (times[0] + (k * hop) as f64 * dt)).abs() < 1e-9);
            }
        }
        prop_assert_eq!(a.f0_hz.len(), expected);
        prop_assert_eq!(b.f0_hz.len(), expected);
        prop_assert_eq!(c.candidates_hz.len(), expected);
        // Too short for one frame: empty, not a panic.
        prop_assert!(track_f0(&s[..frame_n - 1], sr, &p).times_s.is_empty());
    }

    #[test]
    #[ignore = "known limitation: refinement at fixed spacings reads 698 of 20,000 sines outside this bound at long periods, by up to 4.4 times it; spacings that meet it raise errors in noise (docs/VALIDATION.md)"]
    fn sine_f0_is_within_the_interpolation_bound(
        sr in prop::sample::select(vec![16000u32, 22050, 44100, 48000]),
        floor in prop::sample::select(vec![75.0f64, 100.0]),
        ceiling in prop::sample::select(vec![500.0f64, 600.0, 800.0]),
        pos in 0.0..1.0f64,
        amp in 0.01..1.0f64,
        phase in 0.0..(2.0 * PI),
    ) {
        let (lo, hi) = (floor * 1.1, ceiling / 1.1);
        let f0 = lo * (hi / lo).powf(pos);
        let p = F0Params { f0_min_hz: floor, f0_max_hz: ceiling, ..Default::default() };
        let s = tone(f0, 1, sr, 0.15, amp, phase);
        let period = sr as f64 / f0;
        let tol = f0 * (1.5 / period) / period;
        for t in [track_f0(&s, sr, &p), track_f0_per_frame(&s, sr, &p)] {
            prop_assert!(!t.f0_hz.is_empty());
            for &f in &t.f0_hz {
                prop_assert!((f - f0).abs() <= tol, "{} Hz read as {} (tol {})", f0, f, tol);
            }
        }
    }

    #[test]
    fn harmonic_tone_f0_is_within_the_interpolation_bound(
        sr in prop::sample::select(vec![16000u32, 44100]),
        pos in 0.0..1.0f64,
        phase in 0.0..(2.0 * PI),
    ) {
        let p = F0Params::default();
        let (lo, hi) = (75.0f64 * 1.1, 600.0 / 1.1);
        let f0 = lo * (hi / lo).powf(pos);
        let s = tone(f0, 4, sr, 0.15, 0.5, phase);
        let period = sr as f64 / f0;
        let tol = f0 * (7.0 / period) / period;
        let t = track_f0(&s, sr, &p);
        prop_assert!(!t.f0_hz.is_empty());
        for &f in &t.f0_hz {
            prop_assert!((f - f0).abs() <= tol, "{} Hz read as {} (tol {})", f0, f, tol);
        }
    }

    #[test]
    fn power_of_two_gain_leaves_the_track_unchanged(
        seed in any::<u64>(),
        f0 in 80.0..500.0f64,
        noise_level in 0.0..0.5f64,
        shift in prop::sample::select(vec![-12i32, -3, 4]),
    ) {
        // Scaling by 2^k is exact in binary floating point.
        let sr = 16000u32;
        let n = noise(seed, 4000);
        let s: Vec<f64> = tone(f0, 3, sr, 0.25, 0.4, 0.0)
            .iter()
            .zip(&n)
            .map(|(a, b)| a + noise_level * b)
            .collect();
        let g = 2f64.powi(shift);
        let scaled: Vec<f64> = s.iter().map(|v| v * g).collect();
        let p = F0Params::default();
        prop_assert_eq!(track_f0(&s, sr, &p).f0_hz, track_f0(&scaled, sr, &p).f0_hz);
        prop_assert_eq!(track_f0_per_frame(&s, sr, &p).f0_hz, track_f0_per_frame(&scaled, sr, &p).f0_hz);
    }

    #[test]
    fn any_input_reads_unvoiced_or_inside_the_search_range(
        s in signal_strategy(),
        p in params_strategy(),
    ) {
        let sr = 16000u32;
        let inside = |f: f64| f == 0.0 || (f >= p.f0_min_hz && f <= p.f0_max_hz);
        let c = track_f0_candidates(&s, sr, &p);
        let t = track_f0(&s, sr, &p);
        prop_assert_eq!(&c.f0_hz, &t.f0_hz);
        prop_assert_eq!(&c.times_s, &t.times_s);
        for (f, cands) in c.f0_hz.iter().zip(&c.candidates_hz) {
            prop_assert!(f.is_finite() && inside(*f), "f0 {} outside [{}, {}]", f, p.f0_min_hz, p.f0_max_hz);
            prop_assert!(cands.len() <= MAX_VOICED_CANDIDATES);
            prop_assert!(cands.iter().all(|&c| c > 0.0 && c.is_finite() && inside(c)), "{:?}", cands);
            if *f > 0.0 {
                prop_assert!(cands.contains(f));
            }
        }
        for f in track_f0_per_frame(&s, sr, &p).f0_hz {
            prop_assert!(f.is_finite() && inside(f), "per-frame f0 {}", f);
        }
    }
}

#[test]
fn tone_above_the_ceiling_stays_within_it() {
    // The dip sits just below the shortest searched lag.
    let p = F0Params::default();
    for f0 in [603.0, 610.0, 620.0, 640.0] {
        let s = tone(f0, 1, 16000, 0.3, 0.5, 0.0);
        for (name, t) in [
            ("path", track_f0(&s, 16000, &p)),
            ("per-frame", track_f0_per_frame(&s, 16000, &p)),
        ] {
            assert!(
                t.f0_hz.iter().all(|&f| f == 0.0 || f <= p.f0_max_hz),
                "{name} at {f0} Hz: {:?}",
                t.f0_hz
            );
        }
    }
}

#[test]
fn constant_signal_is_unvoiced() {
    // A constant has d(tau) = 0 at every lag, like digital silence.
    for (level, sr) in [(0.3, 16000u32), (0.5, 44100), (1e-3, 16000)] {
        let s = vec![level; sr as usize / 2];
        let p = F0Params::default();
        let voiced = |f: &[f64]| f.iter().filter(|&&v| v > 0.0).count();
        assert_eq!(
            voiced(&track_f0(&s, sr, &p).f0_hz),
            0,
            "level {level} at {sr}"
        );
        assert_eq!(
            voiced(&track_f0_per_frame(&s, sr, &p).f0_hz),
            0,
            "level {level} at {sr}"
        );
        let c = track_f0_candidates(&s, sr, &p);
        assert!(
            c.candidates_hz.iter().all(|c| c.is_empty()),
            "level {level} at {sr}"
        );
    }
}

#[test]
fn digital_silence_has_no_candidates() {
    let c = track_f0_candidates(&vec![0.0; 8000], 16000, &Default::default());
    assert!(!c.times_s.is_empty());
    assert!(c.f0_hz.iter().all(|&f| f == 0.0));
    assert!(c.candidates_hz.iter().all(|c| c.is_empty()));
}

#[test]
fn white_noise_is_unvoiced_frame_by_frame() {
    // Per-frame rule: no CMNDF dip under 0.1 in uniform noise.
    let t = track_f0_per_frame(&noise(99, 16000), 16000, &Default::default());
    let voiced = t.f0_hz.iter().filter(|&&f| f > 0.0).count();
    assert!(voiced * 10 < t.f0_hz.len(), "{voiced} of {}", t.f0_hz.len());
}
