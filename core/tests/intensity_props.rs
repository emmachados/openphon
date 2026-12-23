//! Intensity against the module's definition: Hann-weighted mean square of
//! a window 3.2 / min_pitch long, in dB re (2e-5 Pa)^2, one frame per hop.

use openphon_core::intensity::{DB_FLOOR, IntensityParams, compute};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;
use std::f64::consts::PI;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_696e_7404),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

fn db_spl(rms: f64) -> f64 {
    20.0 * (rms / 2e-5).log10()
}

/// Window length in samples: 3.2 / min_pitch seconds.
fn window_n(min_pitch: f64, sr: u32) -> usize {
    (3.2 / min_pitch * sr as f64).round() as usize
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

proptest! {
    #![proptest_config(config(48))]

    #[test]
    fn sine_reads_its_rms_level_in_every_frame(
        sr in prop::sample::select(vec![8000u32, 16000, 22050, 44100, 48000]),
        min_pitch in 60.0..200.0f64,
        freq_factor in 1.0..8.0f64,
        amp in 1e-4..1.0f64,
        phase in 0.0..(2.0 * PI),
    ) {
        // For f >= min_pitch the mean square ripples by the Hann transform at
        // 2f, below 1/(pi k (k^2 - 1)) = 1.2e-3 at k = 6.4, or 0.005 dB.
        let f = (min_pitch * freq_factor).min(0.4 * sr as f64);
        let n = 3 * window_n(min_pitch, sr);
        let s: Vec<f64> = (0..n)
            .map(|i| amp * (2.0 * PI * f * i as f64 / sr as f64 + phase).sin())
            .collect();
        let t = compute(&s, sr, &IntensityParams { min_pitch_hz: min_pitch, time_step_s: 0.01 });
        let want = db_spl(amp / 2f64.sqrt());
        prop_assert!(!t.db.is_empty());
        for (k, &db) in t.db.iter().enumerate() {
            prop_assert!((db - want).abs() < 0.02, "frame {}: {} vs {}", k, db, want);
        }
    }

    #[test]
    fn constant_signal_keeps_its_mean_square(
        level in prop_oneof![-1.0..-1e-6f64, 1e-6..1.0f64],
        sr in prop::sample::select(vec![8000u32, 16000, 44100]),
    ) {
        let t = compute(&vec![level; sr as usize / 4], sr, &IntensityParams::default());
        for &db in &t.db {
            prop_assert!((db - db_spl(level.abs())).abs() < 1e-9, "{} vs {}", db, db_spl(level.abs()));
        }
    }

    #[test]
    fn frame_grid_follows_the_rounded_hop(
        sr in prop::sample::select(vec![8000u32, 11025, 16000, 22050, 44100, 48000]),
        min_pitch in 50.0..500.0f64,
        step in 0.001..0.05f64,
        extra in 0usize..5000,
    ) {
        let win = window_n(min_pitch, sr);
        let len = win + extra;
        let t = compute(&vec![0.1; len], sr, &IntensityParams { min_pitch_hz: min_pitch, time_step_s: step });
        let hop = (step * sr as f64).round() as usize;
        prop_assert_eq!(t.times_s.len(), t.db.len());
        prop_assert_eq!(t.times_s.len(), (len - win) / hop + 1);
        let dt = 1.0 / sr as f64;
        // First centre: the window's middle, to within half a sample.
        prop_assert!((t.times_s[0] - (win - 1) as f64 / 2.0 * dt).abs() <= 0.5 * dt + 1e-12);
        for w in t.times_s.windows(2) {
            prop_assert!((w[1] - w[0] - hop as f64 * dt).abs() < 1e-9);
        }
        prop_assert!((hop as f64 * dt - step).abs() <= 0.5 * dt + 1e-12);
    }

    #[test]
    fn symmetric_window_makes_reversal_mirror_the_contour(
        seed in any::<u64>(),
        frames in 1usize..6,
    ) {
        // On a grid that covers the signal exactly, frame j of the reversed
        // signal holds the reversed samples of frame n-1-j.
        let sr = 16000u32;
        let params = IntensityParams { min_pitch_hz: 100.0, time_step_s: 0.01 };
        let win = window_n(100.0, sr);
        let len = win + (frames - 1) * 160;
        let s = noise(seed, len);
        let r: Vec<f64> = s.iter().rev().copied().collect();
        let a = compute(&s, sr, &params);
        let b = compute(&r, sr, &params);
        prop_assert_eq!(a.db.len(), frames);
        for j in 0..frames {
            prop_assert!((a.db[j] - b.db[frames - 1 - j]).abs() < 1e-9);
        }
    }

    #[test]
    fn extreme_inputs_give_finite_levels_above_the_floor(
        s in prop::collection::vec(
            prop_oneof![
                -1e6..1e6f64,
                Just(0.0),
                Just(1.0),
                Just(-1.0),
                -1e-150..1e-150f64,
            ],
            0..2000,
        ),
        sr in prop::sample::select(vec![1u32, 100, 8000, 44100]),
        min_pitch in prop::sample::select(vec![1.0f64, 75.0, 100.0, 5000.0]),
        step in prop::sample::select(vec![1e-6f64, 0.001, 0.01, 1.0]),
    ) {
        let t = compute(&s, sr, &IntensityParams { min_pitch_hz: min_pitch, time_step_s: step });
        prop_assert_eq!(t.times_s.len(), t.db.len());
        prop_assert!(t.db.iter().all(|&v| v.is_finite() && v >= DB_FLOOR));
        prop_assert!(t.times_s.iter().all(|v| v.is_finite()));
        prop_assert!(t.times_s.windows(2).all(|w| w[1] > w[0]));
    }
}

/// Odd window length 321 at 10 kHz, so a centre sample exists.
fn single_frame_params() -> (u32, IntensityParams) {
    let sr = 10_000u32;
    let min_pitch = 3.2 * sr as f64 / 321.0;
    assert_eq!(window_n(min_pitch, sr), 321);
    (
        sr,
        IntensityParams {
            min_pitch_hz: min_pitch,
            time_step_s: 0.01,
        },
    )
}

#[test]
fn impulse_is_weighted_by_the_hann_window() {
    // One frame exactly. The symmetric N-point Hann sums to (N - 1) / 2,
    // is 1 at the centre and 0 at both ends.
    let (sr, params) = single_frame_params();
    let level = |at: usize| {
        let mut s = vec![0.0; 321];
        s[at] = 1.0;
        let t = compute(&s, sr, &params);
        assert_eq!(t.db.len(), 1);
        assert!((t.times_s[0] - 160.0 / sr as f64).abs() < 1e-12);
        t.db[0]
    };
    let centre = 10.0 * (1.0 / 160.0 / 4e-10f64).log10();
    assert!((level(160) - centre).abs() < 1e-9, "centre {}", level(160));
    // A quarter of the way in, the Hann weight is 0.5 - 0.5 cos(pi / 2) = 0.5.
    assert!((level(80) - (centre - 10.0 * 2f64.log10())).abs() < 1e-9);
    assert_eq!(level(0), DB_FLOOR);
    assert_eq!(level(320), DB_FLOOR);
}

#[test]
fn levels_below_the_floor_are_clamped_to_it() {
    // 1e-160 Pa is about -3100 dB; the contour never goes below DB_FLOOR.
    let t = compute(&vec![1e-160; 8000], 8000, &IntensityParams::default());
    assert!(!t.db.is_empty());
    assert!(t.db.iter().all(|&v| v == DB_FLOOR));
}

#[test]
fn louder_half_reads_louder() {
    let sr = 16000u32;
    let mut s = vec![0.01; 8000];
    s.extend(vec![0.1; 8000]);
    let t = compute(&s, sr, &IntensityParams::default());
    for (time, db) in t.times_s.iter().zip(&t.db) {
        if *time < 0.45 {
            assert!((db - db_spl(0.01)).abs() < 1e-9);
        }
        if *time > 0.55 {
            assert!((db - db_spl(0.1)).abs() < 1e-9);
        }
    }
}
