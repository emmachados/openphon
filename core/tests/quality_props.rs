//! Recording-quality report on signals whose 10 ms frame levels are set by
//! construction.

mod common;

use common::*;
use openphon_core::quality::assess;
use proptest::prelude::*;
use proptest::test_runner::RngSeed;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_7175_6109),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

const CLIP: f64 = 32766.0 / 32768.0;

/// One 10 ms constant frame per level at `sr`.
fn frames(levels: &[f64], sr: u32) -> Vec<f64> {
    let n = sr as usize / 100;
    levels
        .iter()
        .flat_map(|&l| std::iter::repeat_n(l, n))
        .collect()
}

proptest! {
    #![proptest_config(config(128))]

    #[test]
    fn peak_and_clipping_follow_their_definitions(
        s in prop::collection::vec(
            prop_oneof![-1.0..1.0f64, Just(CLIP), Just(-CLIP), Just(1.0), Just(-1.0), Just(CLIP - 1e-9)],
            1..500,
        ),
    ) {
        let r = assess(&s, 16000);
        let peak = s.iter().fold(0.0f64, |m, v| m.max(v.abs()));
        let want = if peak > 0.0 { (20.0 * peak.log10()).max(-120.0) } else { -120.0 };
        prop_assert!((r.peak_dbfs - want).abs() < 1e-12);
        prop_assert!(r.peak_dbfs <= 0.0);
        let clipped = s.iter().filter(|v| v.abs() >= CLIP).count();
        prop_assert!((r.clipped_pct - 100.0 * clipped as f64 / s.len() as f64).abs() < 1e-12);
    }

    #[test]
    fn snr_is_the_loud_to_quiet_ratio(
        speech in 0.05..0.9f64,
        floor_db in 6.0..90.0f64,
        n_frames in 20usize..120,
        sr in prop::sample::select(vec![8000u32, 16000, 44100, 48000]),
    ) {
        // Half the frames at each level put the 10th percentile at the floor
        // and the 90th at the speech level.
        let floor = speech / 10f64.powf(floor_db / 20.0);
        let levels: Vec<f64> = (0..n_frames).map(|k| if k % 2 == 0 { speech } else { -floor }).collect();
        let got = assess(&frames(&levels, sr), sr).est_snr_db.unwrap();
        prop_assert!((got - floor_db).abs() < 1e-9, "{} vs {}", got, floor_db);
    }
}

#[test]
fn percentiles_are_robust_to_a_few_outlier_frames() {
    // 3 near-silent frames, 47 at the floor, 47 at speech level and 3 louder:
    // both percentiles lie inside the plateaus.
    let mut levels = vec![1e-6; 3];
    levels.extend(vec![0.001; 47]);
    levels.extend(vec![0.1; 47]);
    levels.extend(vec![0.9; 3]);
    let got = assess(&frames(&levels, 16000), 16000).est_snr_db.unwrap();
    assert!((got - 40.0).abs() < 1e-9, "{got}");
}

#[test]
fn ten_frames_are_needed_for_an_estimate() {
    let nine = frames(&[0.5, 0.01, 0.5, 0.01, 0.5, 0.01, 0.5, 0.01, 0.5], 16000);
    assert_eq!(assess(&nine, 16000).est_snr_db, None);
    let mut ten = nine.clone();
    ten.extend(frames(&[0.01], 16000));
    assert!((assess(&ten, 16000).est_snr_db.unwrap() - 20.0 * 50f64.log10()).abs() < 1e-9);
    // A partial trailing frame does not count.
    let mut nine_and_a_bit = nine;
    nine_and_a_bit.extend(vec![0.01; 159]);
    assert_eq!(assess(&nine_and_a_bit, 16000).est_snr_db, None);
}

#[test]
fn estimate_is_capped_at_96_db() {
    let levels: Vec<f64> = (0..40)
        .map(|k| if k % 2 == 0 { 0.5 } else { 0.5e-6 })
        .collect();
    assert_eq!(
        assess(&frames(&levels, 16000), 16000).est_snr_db,
        Some(96.0)
    );
}

#[test]
fn empty_input_reports_floor_and_nothing_else() {
    let r = assess(&[], 16000);
    assert_eq!(r.peak_dbfs, -120.0);
    assert_eq!(r.clipped_pct, 0.0);
    assert_eq!(r.est_snr_db, None);
}

#[test]
fn clip_level_is_one_step_below_full_scale() {
    let s = [CLIP, -CLIP, CLIP - 1e-9, 0.0];
    assert_eq!(assess(&s, 16000).clipped_pct, 50.0);
}

#[test]
fn full_scale_frames_count_at_their_level() {
    // Frames held at full scale have RMS 1.
    let levels: Vec<f64> = (0..40)
        .map(|k| if k % 2 == 0 { 1.0 } else { -0.01 })
        .collect();
    let got = assess(&frames(&levels, 16000), 16000).est_snr_db.unwrap();
    assert!((got - 40.0).abs() < 1e-9, "{got}");
}

const VOWEL: [(f64, f64); 4] = [
    (700.0, 80.0),
    (1220.0, 90.0),
    (2600.0, 120.0),
    (3500.0, 160.0),
];

/// A vowel held for `dur_s` whose level falls evenly by `fall_db`.
fn held_vowel(f0: f64, sr: u32, dur_s: f64, fall_db: f64) -> Vec<f64> {
    let x = periodic_vowel(f0, sr, dur_s, &VOWEL);
    let n = x.len() as f64;
    x.iter()
        .enumerate()
        .map(|(i, v)| v * 10f64.powf(-fall_db * i as f64 / n / 20.0))
        .collect()
}

/// Syllables of 0.25 s with pauses of 0.1 s between them.
fn speech(f0: f64, sr: u32) -> Vec<f64> {
    let mut x = Vec::new();
    for k in 0..12 {
        x.extend(held_vowel(f0 * (1.0 + 0.03 * k as f64), sr, 0.25, 6.0));
        x.extend(vec![0.0; sr as usize / 10]);
    }
    x
}

/// `x` plus `noise` at `snr_db` below the loud frames of `x`.
fn with_noise(x: &[f64], sr: u32, noise: &[f64], snr_db: f64) -> Vec<f64> {
    let mut levels: Vec<f64> = x.chunks_exact(sr as usize / 100).map(rms).collect();
    levels.sort_by(f64::total_cmp);
    let gain = levels[levels.len() * 9 / 10] / rms(noise) / 10f64.powf(snr_db / 20.0);
    x.iter().zip(noise).map(|(a, b)| a + gain * b).collect()
}

/// Mains hum: 50 Hz, its harmonics, and a little noise.
fn hum(n: usize, sr: u32) -> Vec<f64> {
    let noise = white_noise(n, 5);
    (0..n)
        .map(|i| {
            let t = 2.0 * std::f64::consts::PI * 50.0 * i as f64 / sr as f64;
            [(1.0, 1.0), (2.0, 0.6), (3.0, 0.5), (5.0, 0.3), (7.0, 0.2)]
                .iter()
                .map(|(k, a)| a * (k * t + k).sin())
                .sum::<f64>()
                + 0.1 * noise[i]
        })
        .collect()
}

/// Noise whose level falls 6 dB per octave above 60 Hz.
fn rumble(n: usize, sr: u32) -> Vec<f64> {
    let keep = (-2.0 * std::f64::consts::PI * 60.0 / sr as f64).exp();
    let mut y = 0.0;
    white_noise(n, 6)
        .iter()
        .map(|v| {
            y = keep * y + v;
            y
        })
        .collect()
}

#[test]
fn a_held_vowel_has_no_estimate() {
    for sr in [8000, 16000, 44100, 48000, 96000] {
        for f0 in [70.0, 110.0, 220.0, 440.0, 700.0] {
            for fall_db in [0.0, 4.0, 10.0] {
                let x = with_noise(
                    &held_vowel(f0, sr, 1.5, fall_db),
                    sr,
                    &white_noise(sr as usize * 3 / 2, 1),
                    40.0,
                );
                assert_eq!(
                    assess(&x, sr).est_snr_db,
                    None,
                    "{f0} Hz at {sr}, falling {fall_db} dB"
                );
            }
        }
    }
}

#[test]
fn quiet_edges_count_once_they_fill_a_tenth() {
    let sr = 16000;
    let vowel = held_vowel(150.0, sr, 2.0, 3.0);
    for (edge_s, estimate) in [(0.05, false), (0.2, true)] {
        let edge = vec![0.0; (edge_s * sr as f64) as usize];
        let x = [&edge[..], &vowel, &edge].concat();
        let x = with_noise(&x, sr, &white_noise(x.len(), 2), 30.0);
        let got = assess(&x, sr).est_snr_db;
        assert_eq!(got.is_some(), estimate, "{edge_s} s: {got:?}");
        if let Some(db) = got {
            assert!((db - 30.0).abs() < 3.0, "{db}");
        }
    }
}

#[test]
fn speech_with_pauses_keeps_its_estimate_in_any_noise() {
    for sr in [8000, 16000, 44100] {
        for f0 in [100.0, 210.0] {
            let x = speech(f0, sr);
            let n = x.len();
            for (kind, noise) in [
                ("white", white_noise(n, 3)),
                ("rumble", rumble(n, sr)),
                ("hum", hum(n, sr)),
            ] {
                for snr in [0.0, 5.0, 10.0, 30.0] {
                    let got = assess(&with_noise(&x, sr, &noise, snr), sr).est_snr_db;
                    let db = got.unwrap_or_else(|| panic!("{kind} at {snr} dB, {sr} Hz"));
                    // The app warns below 15 dB.
                    assert_eq!(db < 15.0, snr < 15.0, "{kind} at {snr} dB: {db}");
                }
            }
        }
    }
}

#[test]
fn noise_alone_keeps_its_low_estimate() {
    for sr in [8000, 16000, 44100] {
        let n = 3 * sr as usize;
        for (kind, noise) in [
            ("white", white_noise(n, 4)),
            ("rumble", rumble(n, sr)),
            ("hum", hum(n, sr)),
        ] {
            let got = assess(&with_noise(&noise, sr, &noise, 0.0), sr).est_snr_db;
            assert!(
                got.is_some_and(|db| db < 15.0),
                "{kind} at {sr} Hz: {got:?}"
            );
        }
    }
}

#[test]
fn vowel_as_loud_as_the_noise_keeps_its_warning() {
    let sr = 16000;
    let x = held_vowel(120.0, sr, 2.0, 3.0);
    let x = with_noise(&x, sr, &white_noise(x.len(), 8), 0.0);
    assert!(assess(&x, sr).est_snr_db.is_some_and(|db| db < 15.0));
}
